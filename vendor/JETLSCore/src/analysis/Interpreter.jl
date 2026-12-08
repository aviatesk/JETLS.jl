module Interpreter

export LSInterpreter

using JuliaSyntax: JuliaSyntax as JS
using Compiler: Compiler as CC
using JET: JET, JuliaInterpreter
using ..JETLSCore: AnalysisExecution, JETLSCore, JETLS_DEV_MODE, Server,
    get_init_option, get_source_text, is_cancelled, locked_showerror, send_progress, yield_to_endpoint
using ..JETLSCore.URIs2
using ..JETLSCore.LSP
using ..JETLSCore.Analyzer

mutable struct Counter
    count::Int
end
Counter() = Counter(0)
increment!(counter::Counter) = counter.count += 1
Base.getindex(counter::Counter) = counter.count

const AnalyzedTexts = Dict{URI,Union{String,JETLSCore.FileInfo,JETLSCore.SavedFileInfo}}

struct LSInterpreter{S<:Server} <: JET.ConcreteInterpreter
    server::S
    execution::AnalysisExecution
    analyzer::LSAnalyzer
    counter::Counter
    activation_done::Union{Nothing,Base.Event}
    warning_reports::Vector{JETLSCore.ToplevelWarningReport}
    current_node::Base.RefValue{JS.SyntaxNode}
    # the texts of the files that the analysis reads
    analyzed_texts::AnalyzedTexts
    state::JET.InterpretationState
    function LSInterpreter(
            server::S, execution::AnalysisExecution, analyzer::LSAnalyzer, counter::Counter,
            activation_done::Union{Nothing,Base.Event}
        ) where S<:Server
        return new{S}(server, execution, analyzer, counter, activation_done,
            JETLSCore.ToplevelWarningReport[], Base.RefValue{JS.SyntaxNode}(), AnalyzedTexts())
    end
    function LSInterpreter(
            server::S, execution::AnalysisExecution, analyzer::LSAnalyzer, counter::Counter,
            activation_done::Union{Nothing,Base.Event},
            warning_reports::Vector{JETLSCore.ToplevelWarningReport},
            current_node::Base.RefValue{JS.SyntaxNode},
            analyzed_texts::AnalyzedTexts,
            state::JET.InterpretationState,
        ) where S<:Server
        return new{S}(server, execution, analyzer, counter, activation_done,
            warning_reports, current_node, analyzed_texts, state)
    end
end

# The main constructor
function LSInterpreter(
        server::Server, execution::AnalysisExecution;
        activation_done::Union{Nothing,Base.Event} = nothing
    )
    request = execution.request
    reuse_native_inference =
        get_init_option(server.state.init_options, :reuse_native_inference)
    analyzer = LSAnalyzer(request.entry; reuse_native_inference)
    return LSInterpreter(server, execution, analyzer, Counter(), activation_done)
end

# `JET.ConcreteInterpreter` interface
JET.InterpretationState(interp::LSInterpreter) = interp.state
function JET.ConcreteInterpreter(interp::LSInterpreter, state::JET.InterpretationState)
    return LSInterpreter(
        interp.server, interp.execution, interp.analyzer, interp.counter,
        interp.activation_done, interp.warning_reports, interp.current_node,
        interp.analyzed_texts, state)
end
JET.ToplevelAbstractAnalyzer(interp::LSInterpreter) = interp.analyzer
function JET.concretization_patterns(interp::LSInterpreter, filename::AbstractString)
    base_patterns = @invoke JET.concretization_patterns(
        interp::JET.ConcreteInterpreter, filename::AbstractString)
    configured_patterns = configured_concretization_patterns(interp.server, filename)
    isempty(configured_patterns) && return base_patterns
    return Any[base_patterns...; configured_patterns...]
end
function JET.ToplevelAbstractAnalyzer(
        interp::LSInterpreter, concretized::BitVector;
        current_toplevel_assignment::Union{Nothing,JET.ToplevelAssignment} = nothing,
        reset_report_target_modules::Bool = true, # LSInterpreter specific option
    )
    if reset_report_target_modules
        reset_report_target_modules!(interp.analyzer, JET.InterpretationState(interp).res.analyzed_files)
    end
    return @invoke JET.ToplevelAbstractAnalyzer(
        interp::JET.ConcreteInterpreter, concretized::BitVector;
        current_toplevel_assignment)
end

function configured_concretization_patterns(
        server::Server, filename::AbstractString
    )
    configured = JETLSCore.get_config(server, :full_analysis, :concretization_patterns)
    isempty(configured) && return Any[]
    path_for_glob = @something JETLSCore.relative_workspace_path_for_config(server, filename) return Any[]
    patterns = Any[]
    for pattern_config in configured
        JETLSCore.concretization_glob_matches(pattern_config.path, path_for_glob) || continue
        push!(patterns, pattern_config.pattern)
    end
    return patterns
end

# overloads
# =========

mutable struct SignatureAnalysisProgress
    const reports::Vector{JET.InferenceErrorReport}
    const reports_lock::ReentrantLock
    @atomic done::Int
    const interval::Int
    @atomic next_interval::Int
    function SignatureAnalysisProgress(n_sigs::Int)
        interval = max(n_sigs ÷ 25, 1)
        new(JET.InferenceErrorReport[], ReentrantLock(), 0, interval, interval)
    end
end

struct InterpreterSignatureAnalysisJob <: JETLSCore.AbstractSignatureAnalysisJob
    interp::LSInterpreter
    res::JET.VirtualProcessResult
    progress::SignatureAnalysisProgress
    index::Int
    entrypoint::Union{Bool,Symbol}
    cancellable_token::Union{Nothing,JETLSCore.CancellableToken}
    n_sigs::Int
    completion::Base.Event
end

function (job::InterpreterSignatureAnalysisJob)(server::Server)
    (; interp, res, progress, index, entrypoint, cancellable_token, n_sigs) = job
    try
        if cancellable_token !== nothing && is_cancelled(cancellable_token.cancel_flag)
            return
        end
        (; tt) = res.signature_infos[index]
        # Create a new analyzer with fresh local caches (`inf_cache` and `analysis_results`)
        # to avoid data races between concurrent signature analysis tasks
        analyzer = JET.ToplevelAbstractAnalyzer(interp, JET.non_toplevel_concretized;
            reset_report_target_modules = false)
        inf_world = CC.get_inference_world(analyzer)
        match = Base._which(tt;
            # NOTE use the latest world counter with `method_table(analyzer)` unwrapped,
            # otherwise it may use a world counter when this method isn't defined yet
            method_table = CC.method_table(analyzer),
            world = inf_world,
            raise = false)
        if (match !== nothing &&
            (!(entrypoint isa Symbol) || # implies `analyze_from_definitions===true`
             match.method.name === entrypoint))
            # redirect keyword-slurping forwarders to the abstract keyword sorter,
            # but only after the `entrypoint` check above sees the original method name
            match = JETLSCore.redirect_keyword_slurp_match(analyzer, match, inf_world)
            result = JET.analyze_method_signature!(analyzer,
                match.method, match.spec_types, match.sparams)
            reports = JET.get_reports(analyzer, result)
            isempty(reports) || @lock progress.reports_lock append!(
                progress.reports, reports)
        else
            @static JETLS_DEV_MODE && @warn "Couldn't find a single method matching the signature" tt
        end
        done = (@atomic progress.done += 1)
        if cancellable_token !== nothing
            current_next = @atomic progress.next_interval
            if done >= current_next
                # Try to update next_interval (may race with other tasks)
                @atomicreplace progress.next_interval current_next =>
                    current_next + progress.interval
                percentage = compute_percentage(done, n_sigs, 50) + 50
                send_progress(server, cancellable_token.token,
                    WorkDoneProgressReport(;
                        cancellable = true,
                        message = "$done / $n_sigs [signature analysis]",
                        percentage))
            end
        end
    catch err
        @error "Error during signature analysis"
        locked_showerror(stderr, err, catch_backtrace())
    end
end

function compute_percentage(count, total, max=100)
    return min(round(Int, (count / total) * max), max)
end

function cache_intermediate_analysis_result!(interp::LSInterpreter)
    result = JET.JETToplevelResult(interp.analyzer, interp.state.res, "LSInterpreter (intermediate result)", ())
    intermediate_result, _ = JETLSCore.new_analysis_result(interp, result; intermediate=true)
    pruned_uris = JETLSCore.update_analysis_cache!(interp.server.state, intermediate_result)
    JETLSCore.notify_pruned_uris!(interp.server, interp.execution.request, pruned_uris)
    # Module contexts are complete at this point, which is all live diagnostics need,
    # so refresh them now rather than after signature analysis.
    JETLSCore.request_diagnostic_refresh!(interp.server)
    JETLSCore.request_codelens_refresh!(interp.server)
    interp.execution.context_refreshed = true
    nothing
end

function definition_lines(signature_info::JET.SignatureInfo)
    (; filename, src, linenode) = signature_info
    if src isa Core.CodeInfo
        lines = JETLSCore.get_lines_in_src(filename, src)
        lines == JETLSCore.empty_lines_range || return lines
        # e.g. the body of `f() = 1` carries no line information
        file = linenode.file
        file isa Symbol && JETLSCore.paths_equal(filename, String(file)) || return lines
        return linenode.line => linenode.line
    elseif src isa Expr
        return JETLSCore.get_lines_in_ex(filename, src)
    end
    return nothing
end

function JET.analyze_from_definitions!(interp::LSInterpreter, config::JET.ToplevelConfig)
    activation_done = interp.activation_done
    if activation_done !== nothing
        # The phase that requires code loading has finished, so this environment is no
        # longer needed, so let's release the `ACTIVATION_LOCK`
        notify(activation_done)
    end

    # Cache intermediate analysis results after file analysis completes
    # This makes module context information available immediately for LS features
    cache_intermediate_analysis_result!(interp)

    res = JET.InterpretationState(interp).res
    reset_report_target_modules!(interp.analyzer, res.analyzed_files)

    # Detect method overwrites
    seen_sigs = IdDict{Type,JET.SignatureInfo}()
    for signature_info in res.signature_infos
        (; filename, mod, tt, src) = signature_info
        if haskey(seen_sigs, tt)
            lines = @something definition_lines(signature_info) begin
                @warn "Unsupported source type found" filename mod tt typeof(src)
                continue
            end
            original_definition = seen_sigs[tt]
            original_filename = original_definition.filename
            original_lines = @something definition_lines(original_definition) begin
                @warn "Unsupported source type found" original_filename typeof(original_definition.src)
                continue
            end
            push!(interp.warning_reports, JETLSCore.MethodOverwriteReport(mod, tt, filename, lines, original_filename, original_lines))
        else
            seen_sigs[tt] = signature_info
        end
    end

    entrypoint = config.analyze_from_definitions
    indices = filter(eachindex(res.signature_infos)) do i::Int
        JETLSCore.should_analyze_signature(res.signature_infos[i].tt)
    end
    n_sigs = length(indices)
    n_sigs == 0 && return
    cancellable_token = interp.execution.request.cancellable_token
    if cancellable_token !== nothing
        if is_cancelled(cancellable_token.cancel_flag)
            return
        end
        send_progress(interp.server, cancellable_token.token,
            WorkDoneProgressReport(;
                cancellable = true,
                message = "0 / $n_sigs [signature analysis]",
                percentage = 50))
        yield_to_endpoint()
    end

    progress = SignatureAnalysisProgress(n_sigs)

    jobs = InterpreterSignatureAnalysisJob[]
    for i in indices
        push!(jobs, InterpreterSignatureAnalysisJob(
            interp, res, progress, i, entrypoint,
            cancellable_token, n_sigs, Base.Event()))
    end

    JETLSCore.run_signature_analysis_jobs!(interp.server, jobs)

    append!(res.inference_error_reports, progress.reports)
end

function JET.virtual_process!(interp::LSInterpreter,
                              x::Union{AbstractString,JS.SyntaxNode},
                              overrideex::Union{Nothing,Expr})
    cancellable_token = interp.execution.request.cancellable_token
    if cancellable_token !== nothing
        filename = JET.InterpretationState(interp).filename
        shortpath = let state = interp.server.state
            isdefined(state, :root_path) ? relpath(filename, state.root_path) : basename(filename)
        end
        percentage = let prev_result = interp.execution.prev_result
            n_files = isnothing(prev_result) ? 0 : length(prev_result.analyzed_file_infos)
            analyze_from_definitions = JET.InterpretationState(interp).config.analyze_from_definitions
            analyze_from_definitions = analyze_from_definitions isa Symbol || analyze_from_definitions
            iszero(n_files) ? 0 : compute_percentage(interp.counter[], n_files,
                analyze_from_definitions ? 50 : 100)
        end
        send_progress(interp.server, cancellable_token.token,
            WorkDoneProgressReport(;
                cancellable = true,
                message = shortpath * " [file analysis]",
                percentage))
        yield_to_endpoint()
    end
    res = @invoke JET.virtual_process!(interp::JET.ConcreteInterpreter,
                                       x::Union{AbstractString,JS.SyntaxNode},
                                       overrideex::Union{Nothing,Expr})
    increment!(interp.counter)
    return res
end

function JET.try_read_file(interp::LSInterpreter, include_context::Module, filename::AbstractString)
    uri = filename2uri(filename)
    override = JETLSCore.find_analysis_override(interp.server.state, uri)
    if override !== nothing && !override.full_analysis
        state = JET.InterpretationState(interp)
        if override.on_include == "skip"
            push!(interp.warning_reports,
                JETLSCore.IncludeSkippedReport(state.filename, state.curline, String(filename)))
            return nothing
        end
        JET.abort_toplevel_analysis!(state,
            JETLSCore.AnalysisStoppedReport(state.filename, state.curline, String(filename)))
    end
    fi = JETLSCore.get_saved_file_info(interp.server.state, uri)
    if !isnothing(fi)
        interp.analyzed_texts[uri] = fi
        parsed_stream = fi.parsed_stream
        if !JS.any_error(parsed_stream)
            return fi.syntax_node
        else
            return String(get_source_text(parsed_stream))
        end
    end
    # fallback to the default file-system-based include
    text = @invoke JET.try_read_file(
        interp::JET.ConcreteInterpreter, include_context::Module, filename::AbstractString)
    text isa String && (interp.analyzed_texts[uri] = text)
    return text
end

# XXX This is an ad-hoc overload to make `node` available in the following `JuliaInterpreter.step_expr!`
function JET.lower_with_err_handling(interp::LSInterpreter, node::JS.SyntaxNode, xblk::Expr, st)
    interp.current_node[] = node
    @invoke JET.lower_with_err_handling(interp::JET.ConcreteInterpreter, node::JS.SyntaxNode, xblk::Expr, st::Any)
end

function JuliaInterpreter.step_expr!(
        interp::LSInterpreter, frame::JuliaInterpreter.Frame, @nospecialize(node),
        istoplevel::Bool
    )
    func = istoplevel && Meta.isexpr(node, :call) && length(node.args) ≥ 4 ?
        JuliaInterpreter.lookup(frame, node.args[1]) : nothing
    if func === Core._typebody!
        structtyp = JuliaInterpreter.lookup(frame, node.args[3])
        ftypes = JuliaInterpreter.lookup(frame, node.args[4])::Core.SimpleVector
        report_abstract_fields!(interp, frame, frame.pc, structtyp, ftypes)
    end
    pc = frame.pc
    ret = @invoke JuliaInterpreter.step_expr!(
        interp::JET.ConcreteInterpreter, frame::JuliaInterpreter.Frame, node::Any,
        istoplevel::Bool)
    # Julia 1.14 and later lowers type definitions to `Core.resolve_typegroup`, which
    # returns the defined types
    if is_resolve_typegroup(func) && ret isa Int && JuliaInterpreter.isassign(frame, pc)
        for structtyp in frame.framedata.ssavalues[pc]
            structtyp isa Type || continue
            ftypes = (Base.unwrap_unionall(structtyp)::DataType).types
            report_abstract_fields!(interp, frame, pc, structtyp, ftypes)
        end
    end
    return ret
end

@static if isdefinedglobal(Core, :resolve_typegroup)
is_resolve_typegroup(@nospecialize func) = func === Core.resolve_typegroup
else
is_resolve_typegroup(@nospecialize func) = false
end

function report_abstract_fields!(
        interp::LSInterpreter, frame::JuliaInterpreter.Frame, pc::Int, @nospecialize(structtyp),
        ftypes::Core.SimpleVector
    )
    # Field types of closure types are determined by lowering and can't be annotated
    # by users, e.g. capturing a `@nospecialize`d argument results in an `Any` field
    structtyp isa Type && structtyp !== Union{} && !JETLSCore.is_closure_type(structtyp) ||
        return nothing
    fnames = fieldnames(structtyp)
    fnames isa Tuple{Vararg{Symbol}} && length(ftypes) == length(fnames) || return nothing
    for i = 1:length(ftypes)
        ft, fname = ftypes[i], fnames[i]
        if JETLSCore.is_abstract_fieldtype(ft)
            filename = JET.InterpretationState(interp).filename
            fieldline = @something extract_field_line(
                interp, frame, pc, nameof(structtyp), fname, i, length(ftypes)) continue
            push!(interp.warning_reports, JETLSCore.AbstractFieldReport(filename, fieldline, structtyp, fname, ft))
        end
    end
    return nothing
end

# TODO Use lowered `SyntaxTree` for finding field line for macro-generated structs
function extract_field_line(
        interp::LSInterpreter, frame::JuliaInterpreter.Frame, pc::Int, structname::Symbol,
        fname::Symbol, fieldidx::Int, nfields::Int
    )
    node = isassigned(interp.current_node) ? interp.current_node[] : nothing
    filename = JET.InterpretationState(interp).filename
    if node !== nothing
        fieldline = JETLSCore.try_extract_field_line(node, structname, fname)
        fieldline === nothing || return fieldline
        # e.g. the struct that `@eval` defines with an interpolated name
        rng = frame_byte_range(frame, pc, filename)
        if rng !== nothing
            fieldline = JETLSCore.find_struct_field_node(node, rng, structname, fieldidx, nfields)
            fieldline === nothing || return fieldline
        end
    end
    line = JuliaInterpreter.linenumber(frame, pc)
    line === nothing || return line
    # e.g. the frame defining a struct in `Core.eval`ed code carries no line information
    if node !== nothing
        fieldline = JETLSCore.try_extract_field_line(node, structname, fname; interpolated=true)
        fieldline === nothing || return fieldline
    end
    return caller_line(frame, filename)
end

# The byte range of the code in `filename` of the statement at `pc` of `frame`, which
# JuliaLowering records for code lowered from source text
function frame_byte_range(frame::JuliaInterpreter.Frame, pc::Int, filename::String)
    @static if isdefined(CC, :source_location)
        di = frame.framecode.src.debuginfo
        while CC.has_prev_debuginfo(di, pc)
            di, pc = CC.prev_debuginfo(di, pc)
        end
        JETLSCore.paths_equal(String(CC.IRShow.debuginfo_file1(di)), filename) || return nothing
        loc = CC.source_location(di, pc)
        loc.col > 0 && return loc.byte:loc.byte_end
    end
    return nothing
end

# the line of the innermost caller in `filename`, e.g. that of `@eval`
function caller_line(frame::JuliaInterpreter.Frame, filename::String)
    caller = frame.caller
    while caller !== nothing
        file = JuliaInterpreter.getfile(caller)
        if file !== nothing && JETLSCore.paths_equal(file, filename)
            line = JuliaInterpreter.linenumber(caller)
            line === nothing || return line
        end
        caller = caller.caller
    end
    return nothing
end

end # module Interpreter
