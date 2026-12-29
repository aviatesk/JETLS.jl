# configuration
# =============

# parse and validation
# --------------------

struct DiagnosticConfigError <: Exception
    msg::AbstractString
end
Base.showerror(io::IO, e::DiagnosticConfigError) = print(io, "DiagnosticConfigError: ", e.msg)

function parse_diagnostic_severity(
        @nospecialize(severity_value), pattern::AbstractString
    )
    if severity_value isa Int
        if 0 ≤ severity_value ≤ 4
            return severity_value
        else
            throw(DiagnosticConfigError(
                lazy"Invalid severity value \"$severity_value\" for diagnostic pattern \"$pattern\". Valid integer values are: 0 (off), 1 (error), 2 (warning), 3 (information), 4 (hint)"))
        end
    elseif severity_value isa String
        severity_str = lowercase(severity_value)
        if severity_str == "off"
            return 0
        elseif severity_str == "error"
            return DiagnosticSeverity.Error
        elseif severity_str == "warning" || severity_str == "warn"
            return DiagnosticSeverity.Warning
        elseif severity_str == "information" || severity_str == "info"
            return DiagnosticSeverity.Information
        elseif severity_str == "hint"
            return DiagnosticSeverity.Hint
        else
            throw(DiagnosticConfigError(
                lazy"Invalid severity value \"$severity_value\" for diagnostic pattern \"$pattern\". Valid string values are: \"off\", \"error\", \"warning\"/\"warn\", \"information\"/\"info\", \"hint\""))
        end
    else
        throw(DiagnosticConfigError(
            lazy"Invalid severity value \"$severity_value\" for diagnostic pattern \"$pattern\". Severity must be an integer (0-4) or string"))
    end
end

function parse_diagnostic_pattern(x::Dict{String,Any})
    if !haskey(x, "pattern")
        throw(DiagnosticConfigError("Missing required field `pattern` in diagnostic pattern"))
    end
    pattern_value = x["pattern"]
    if !(pattern_value isa String)
        throw(DiagnosticConfigError(
            lazy"Invalid `pattern` value. Must be a string, got $(typeof(pattern_value))"))
    end

    for key in keys(x)
        if key ∉ ("pattern", "match_by", "match_type", "severity", "path")
            throw(DiagnosticConfigError(
                lazy"Unknown field \"$key\" in diagnostic pattern for pattern \"$pattern_value\". Valid fields are: pattern, match_by, match_type, severity, path"))
        end
    end

    if !haskey(x, "match_by")
        throw(DiagnosticConfigError(
            lazy"Missing required field `match_by` in diagnostic pattern for pattern \"$pattern_value\""))
    end
    match_by = x["match_by"]
    if !(match_by isa String)
        throw(DiagnosticConfigError(
            lazy"Invalid `match_by` value for pattern \"$pattern_value\". Must be a string, got $(typeof(match_by))"))
    end
    if !(match_by in ("code", "message"))
        throw(DiagnosticConfigError(
            lazy"Invalid `match_by` value \"$match_by\" for pattern \"$pattern_value\". Must be \"code\" or \"message\""))
    end

    if !haskey(x, "match_type")
        throw(DiagnosticConfigError(
            lazy"Missing required field `match_type` in diagnostic pattern for pattern \"$pattern_value\""))
    end
    match_type = x["match_type"]
    if !(match_type isa String)
        throw(DiagnosticConfigError(
            lazy"Invalid `match_type` value for pattern \"$pattern_value\". Must be a string, got $(typeof(match_type))"))
    end
    if !(match_type in ("literal", "regex"))
        throw(DiagnosticConfigError(
            lazy"Invalid `match_type` value \"$match_type\" for pattern \"$pattern_value\". Must be \"literal\" or \"regex\""))
    end

    pattern = if match_type == "regex"
        try
            Regex(pattern_value)
        catch e
            throw(DiagnosticConfigError(
                lazy"Invalid regex pattern \"$pattern_value\": $(sprint(locked_showerror, e))"))
        end
    else
        pattern_value
    end

    if !haskey(x, "severity")
        throw(DiagnosticConfigError(
            lazy"Missing required field `severity` in diagnostic pattern for pattern \"$pattern_value\""))
    end
    severity = parse_diagnostic_severity(x["severity"], pattern_value)

    path_glob = if haskey(x, "path")
        path_value = x["path"]
        if !(path_value isa String)
            throw(DiagnosticConfigError(
                lazy"Invalid `path` value for pattern \"$pattern_value\". Must be a string, got $(typeof(path_value))"))
        end
        try
            Glob.FilenameMatch(path_value, "dp")
        catch e
            throw(DiagnosticConfigError(
                lazy"Invalid glob pattern \"$path_value\" for pattern \"$pattern_value\": $(sprint(locked_showerror, e))"))
        end
    else
        nothing
    end

    return DiagnosticPattern(pattern, match_by, match_type, severity, path_glob, pattern_value)
end

# application
# -----------

"""
    calculate_match_specificity(pattern, target, is_message_match) -> UInt

Calculate the specificity score for a diagnostic pattern match.

# Priority Strategy
Higher specificity scores indicate more specific matches that should take precedence.
The scoring follows this priority order (highest to lowest):

1. **Message literal match**: `4`
2. **Message regex match**: `3`
3. **Code literal match**: `2`
4. **Code regex match**: `1`

Message-based patterns receive a priority bonus because they allow more fine-grained
control over specific diagnostic instances, whereas code-based patterns are more
categorical.

# Returns
- `0` if the pattern does not match the target
- An unsigned integer representing the match specificity if the pattern matches
"""
function calculate_match_specificity(
        pattern::Union{Regex,String},
        target::String,
        is_message_match::Bool
    )
    local specificity::UInt8
    if pattern isa String
        specificity = pattern == target ? 2 : 0
    else
        specificity = occursin(pattern, target) ? 1 : 0
    end
    specificity == 0 && return specificity
    if is_message_match
        specificity += 2
    end
    return specificity
end

function diagnostic_code_match_specificity(
        pattern::Union{Regex,String}, code::String, source::Union{Nothing,String}
    )
    specificity = calculate_match_specificity(pattern, code, #=is_message_match=#false)
    (specificity == 0 && source !== nothing) || return specificity
    for alias in get(DIAGNOSTIC_CODE_ALIASES, (source, code), String[])
        specificity = calculate_match_specificity(pattern, alias, #=is_message_match=#false)
        specificity == 0 && continue
        # A regex that matches the current codes is written for them, so it is not matched
        # against the legacy codes: e.g. `^(?!code-loading/skipped$).*` must not apply to
        # `code-loading/skipped` through `toplevel/analysis-skipped`
        if pattern isa Regex && any(c::String -> occursin(pattern, c), RENAMED_DIAGNOSTIC_CODES)
            return zero(specificity)
        end
        return specificity
    end
    return specificity
end

function _apply_diagnostic_config(
        diagnostic::Diagnostic, manager::ConfigManager, uri::URI,
        root_path::Union{Nothing,String}
    )
    code = diagnostic.code
    if !(code isa String)
        @static if JETLS_DEV_MODE
            @warn "Diagnostic code must be a string" code code_type = typeof(code)
        elseif JETLS_TEST_MODE
            error(lazy"Diagnostic code must be a string, got $(typeof(code)): $code")
        end
        return diagnostic
    elseif code ∉ ALL_DIAGNOSTIC_CODES
        @static if JETLS_DEV_MODE
            @warn "Diagnostic code is not registered" code
        elseif JETLS_TEST_MODE
            error(lazy"Diagnostic code is not registered: $code")
        end
        return diagnostic
    end

    patterns = get_config(manager, :diagnostic, :patterns)
    if isempty(patterns)
        # Diagnostics with severity=0 are off by default; filter them out
        return diagnostic.severity == 0 ? missing : diagnostic
    end

    filepath = uri2filename(uri)
    path_for_glob = glob_candidate_path(filepath, root_path)
    severity = nothing
    best_specificity = 0
    for pattern_config in patterns
        globpath = pattern_config.path
        if globpath !== nothing && !occursin(globpath, path_for_glob)
            continue
        end
        is_message_match = pattern_config.match_by == "message"
        specificity = if is_message_match
            target = get_message_summary(diagnostic)
            calculate_match_specificity(pattern_config.pattern, target, is_message_match)
        else
            diagnostic_code_match_specificity(pattern_config.pattern, code, diagnostic.source)
        end
        if specificity != 0 && specificity >= best_specificity
            best_specificity = specificity
            severity = pattern_config.severity
        end
    end

    if severity === nothing
        return diagnostic.severity == 0 ? missing : diagnostic
    elseif severity == 0
        return missing
    elseif severity == diagnostic.severity
        return nothing
    else
        return Diagnostic(diagnostic; severity)
    end
end

function apply_diagnostic_config!(
        diagnostics::Vector{Diagnostic}, manager::ConfigManager, uri::URI,
        root_path::Union{Nothing,String}
    )
    get_config(manager, :diagnostic, :enabled) || return empty!(diagnostics)
    i = 1
    while i <= length(diagnostics)
        applied = _apply_diagnostic_config(diagnostics[i], manager, uri, root_path)
        if applied === missing
            deleteat!(diagnostics, i)
            continue
        end
        if applied !== nothing
            diagnostics[i] = applied
        end
        i += 1
    end
    return diagnostics
end

function diagnostic_code_description(code::AbstractString)
    return CodeDescription(;
        href = URI("https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/$code"))
end

function apply_markdown_message!(diagnostics::Vector{Diagnostic})
    for i = 1:length(diagnostics)
        diagnostic = diagnostics[i]
        message = diagnostic.message
        if message isa String
            diagnostics[i] = Diagnostic(diagnostic;
                message = MarkupContent(;
                    kind = MarkupKind.Markdown,
                    value = message))
        end
    end
end

# utilities
# =========

# TODO Move this logic to `filename2uri`?
function to_valid_uri(filename::AbstractString)
    if isunsavedfile(filename)
        return filename2uri(filename)
    else
        return filepath2uri(to_full_path(filename))
    end
end

# Stack frames prepend `./` (`.\` on Windows) to relative file names, e.g. `./Untitled-1`
# for the methods defined in an unsaved buffer and `./none` for those without location
# information
stackframe_filename(file::AbstractString) = chopprefix(file, "." * Base.Filesystem.path_separator)

# The file of code without location information, e.g. a method defined by evaluating an `Expr`
# without line numbers, is `none` when lowered by flisp and empty when lowered by JuliaLowering
is_unknown_file(file::Symbol) = file === :none || file === Symbol("")
is_unknown_file(filename::AbstractString) = filename == "none" || isempty(filename)

function jet_frame_to_location(frame, lookup_file_info = Returns(nothing))
    uri = @something jet_frame_to_uri(frame) return nothing
    return Location(; uri, range = jet_frame_to_range(frame, lookup_file_info))
end

function jet_frame_to_uri(frame)
    is_unknown_file(frame.file) && return nothing
    return to_valid_uri(String(frame.file))
end

"""
    jet_frame_to_range(frame::JET.VirtualFrame, lookup_file_info = Returns(nothing)) -> Range

Return the range of the code that `frame` locates: the range that
[`jet_frame_to_code_range`](@ref) returns, or the whole line when it returns `nothing`.
"""
jet_frame_to_range(frame, lookup_file_info = Returns(nothing)) =
    @something jet_frame_to_code_range(frame, lookup_file_info) line_range(JET.fixed_line_number(frame))

"""
    jet_frame_to_code_range(
            frame::JET.VirtualFrame, lookup_file_info = Returns(nothing)
        ) -> Union{Nothing,Range}

Return the range of the code that `frame` locates by its byte range, when `frame` records
one and `lookup_file_info(uri)` returns the file info of the analyzed text of `frame.file`,
or `nothing` otherwise.
"""
function jet_frame_to_code_range(frame, lookup_file_info = Returns(nothing))
    line = JET.fixed_line_number(frame)
    span = frame.span
    line == frame.line && span !== nothing || return nothing
    uri = @something jet_frame_to_uri(frame) return nothing
    fi = @something lookup_file_info(uri)::Union{Nothing,FileInfo,SavedFileInfo} return nothing
    range = byte_range_to_range(JET.byte_range(span), fi)
    # the text of `fi` may have been changed since the analysis
    return range.start.line == line - 1 ? range : nothing
end

# 1 based line to LSP-compatible line range
function line_range(line::Int)
    line = line < 1 ? 0 : line - 1
    start = Position(; line, character=0)
    var"end" = Position(; line, character=Int(typemax(Int32)))
    return Range(; start, var"end")
end
function lines_range((start_line, end_line)::Pair{Int,Int})
    start_line = start_line < 1 ? 0 : start_line - 1
    end_line = end_line < 1 ? 0 : end_line - 1
    start = Position(; line=start_line, character=0)
    var"end" = Position(; line=end_line, character=Int(typemax(Int32)))
    return Range(; start, var"end")
end

get_raw_message(diagnostic::Diagnostic) = diagnostic.message isa String ? diagnostic.message : diagnostic.message.value

function get_message_summary(message::String)
    nl = findfirst('\n', message)
    return nl === nothing ? message : message[1:prevind(message, nl)]
end
get_message_summary(diagnostic::Diagnostic) = get_message_summary(get_raw_message(diagnostic))

# syntax diagnostics
# ==================

function parsed_stream_to_diagnostics(fi::FileInfo)
    diagnostics = Diagnostic[]
    for diagnostic in fi.parsed_stream.diagnostics
        push!(diagnostics, jsdiag_to_lspdiag(diagnostic, fi))
    end
    return diagnostics
end

function jsdiag_to_lspdiag(diagnostic::JS.Diagnostic, fi::FileInfo)
    code = diagnostic.level === :error ? SYNTAX_PARSE_ERROR_CODE : SYNTAX_PARSE_WARNING_CODE
    return Diagnostic(;
        range = jsobj_to_range(diagnostic, fi),
        severity =
            diagnostic.level === :error ? DiagnosticSeverity.Error :
            diagnostic.level === :warning ? DiagnosticSeverity.Warning :
            diagnostic.level === :note ? DiagnosticSeverity.Information :
            DiagnosticSeverity.Hint,
        message = diagnostic.message,
        source = DIAGNOSTIC_SOURCE_LIVE,
        code,
        codeDescription = diagnostic_code_description(code))
end

# JET diagnostics
# ===============

function jet_result_to_diagnostics!(
        uri2diagnostics::URI2Diagnostics, result::JET.JETToplevelResult,
        world::UInt, postprocessor::JET.PostProcessor;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing,
        ignore_toplevel_error_report::Bool = false,
        lookup_file_info = Returns(nothing)
    )
    report = result.res.toplevel_error_report
    if report !== nothing && report.file != "none" && !ignore_toplevel_error_report
        diagnostic = jet_toplevel_error_report_to_diagnostic(report, world, postprocessor;
            markdown_rendering, displaysize)
        diagnostic === nothing || push!(uri2diagnostics[to_valid_uri(report.file)], diagnostic)
    end
    for report in result.res.toplevel_warning_reports
        diagnostic = @something jet_toplevel_warning_report_to_diagnostic(report, postprocessor;
            markdown_rendering, displaysize) continue
        uri = to_valid_uri(report.file)
        haskey(uri2diagnostics, uri) || continue
        push!(uri2diagnostics[uri], diagnostic)
    end
    displayable_reports = collect_displayable_reports(result.res.inference_error_reports, keys(uri2diagnostics))
    jet_inference_error_reports_to_diagnostics!(uri2diagnostics, displayable_reports, world, postprocessor; lookup_file_info)
    return uri2diagnostics
end

# toplevel diagnostic
# -------------------

function toplevel_report_message(
        f, postprocessor::JET.PostProcessor;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    buf = IOBuffer()
    io = IOContext(buf,
        :limit=>true, :summary_line=>true, :markdown_rendering=>markdown_rendering)
    if displaysize !== nothing
        io = IOContext(io, :displaysize=>displaysize)
    end
    f(io)
    return postprocessor(String(take!(buf)))
end

# A fatal JET report stops the unit even though its diagnostic is a warning.
struct AnalysisStoppedReport <: JET.ToplevelErrorReport
    file::String
    line::Int
    excluded_file::String
end

function JET.print_report(io::IO, report::AnalysisStoppedReport)
    JET.print_summary(io, "Full analysis of this unit stopped because a file is excluded by `analysis_overrides`.")
    JET.print_wrapped(io, "The excluded file `$(report.excluded_file)` was not analyzed. " *
        "Code after this point and method bodies are not analyzed.")
    return nothing
end

excluded_file_related_information(excluded_file::AbstractString) =
    DiagnosticRelatedInformation[
        DiagnosticRelatedInformation(;
            location = Location(;
                uri = to_valid_uri(excluded_file),
                range = line_range(1)),
            message = "The excluded file")]

function jet_toplevel_error_report_to_diagnostic(
        @nospecialize(report::JET.ToplevelErrorReport), world::UInt,
        postprocessor::JET.PostProcessor;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    report isa JET.ParseErrorReport && return nothing # reported as `JETLS/live` diagnostics
    if report isa JET.MissingConcretizationErrorReport
        data = missing_concretization_data(report)
        message = missing_concretization_message(report, data, postprocessor; markdown_rendering, displaysize)
        code = CODE_LOADING_MISSING_CONCRETIZATION_CODE
    else
        data = nothing
        message = toplevel_report_message(postprocessor; markdown_rendering, displaysize) do io
            with_base_render_lock(Base.invoke_in_world, world, JET.print_report, io, report)
        end
        code = report isa AnalysisStoppedReport ? CODE_LOADING_STOPPED_CODE :
            report isa JET.ConcretizationTimeoutErrorReport ?
            CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE : CODE_LOADING_ERROR_CODE
    end
    return Diagnostic(;
        message,
        range = line_range(report.line),
        severity = report isa AnalysisStoppedReport ?
            DiagnosticSeverity.Warning : DiagnosticSeverity.Error,
        code,
        codeDescription = diagnostic_code_description(code),
        source = DIAGNOSTIC_SOURCE_SAVE,
        relatedInformation = report isa AnalysisStoppedReport ?
            excluded_file_related_information(report.excluded_file) : nothing,
        data)
end

function jet_toplevel_warning_report_to_diagnostic(
        @nospecialize(report::JET.ToplevelWarningReport), postprocessor::JET.PostProcessor;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    report isa JET.ParseWarningReport && return nothing # reported as `JETLS/live` diagnostics
    report isa JET.UnsupportedFeatureReport ||
        error(lazy"No diagnostic code is defined for report: $report")
    message = toplevel_report_message(postprocessor; markdown_rendering, displaysize) do io
        with_base_render_lock(JET.print_report, io, report)
    end
    return Diagnostic(;
        range = line_range(report.line),
        severity = DiagnosticSeverity.Warning,
        message,
        source = DIAGNOSTIC_SOURCE_SAVE,
        code = CODE_LOADING_UNSUPPORTED_FEATURE_CODE,
        codeDescription = diagnostic_code_description(CODE_LOADING_UNSUPPORTED_FEATURE_CODE))
end

function package_extension_analysis_skipped_diagnostic(;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    message = toplevel_report_message(JET.PostProcessor(); markdown_rendering, displaysize) do io
        JET.print_summary(io, "JETLS does not support full analysis of package extensions yet.")
        JET.print_wrapped(io,
            "This file is not analyzed, so diagnostics that require full analysis " *
            "are not reported for it.")
    end
    return _analysis_skipped_diagnostic(message, DiagnosticSeverity.Warning)
end

function analysis_exclusion_diagnostic(
        uri::URI, exclusion::AnalysisExclusion;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    (; excluded_uri, pattern) = exclusion
    message = toplevel_report_message(JET.PostProcessor(); markdown_rendering, displaysize) do io
        if excluded_uri == uri
            JET.print_summary(io,
                "Full analysis of this file is disabled by `analysis_overrides`.")
            JET.print_wrapped(io,
                "This file matches the path pattern `$pattern`, so diagnostics that " *
                "require full analysis are not reported for it.")
        else
            JET.print_summary(io,
                "Full analysis of this file is disabled because the entry file of its " *
                "analysis unit is excluded by `analysis_overrides`.")
            JET.print_wrapped(io,
                "The entry file `$(uri2filename(excluded_uri))` matches the path pattern " *
                "`$pattern`, so diagnostics that require full analysis are not reported " *
                "for this file.")
        end
    end
    return _analysis_skipped_diagnostic(message, DiagnosticSeverity.Information)
end

function unincluded_file_diagnostic(
        unincluded::UnincludedFile;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    entryfile = uri2filename(unincluded.entry_uri)
    message = toplevel_report_message(JET.PostProcessor(); markdown_rendering, displaysize) do io
        JET.print_summary(io,
            "Full analysis does not cover this file, which is not `include`d by its " *
            "analysis unit.")
        JET.print_wrapped(io,
            "No `include` from the entry file `$entryfile` reaches this file, so " *
            "diagnostics that require full analysis are not reported for it. `include` " *
            "the file, or remove it if it is no longer used.")
    end
    return _analysis_skipped_diagnostic(message, DiagnosticSeverity.Information)
end

function analysis_skipped_diagnostic(server::Server, uri::URI, reason::AnalysisSkipReason)
    markdown_rendering = supports(server, :textDocument, :diagnostic, :markupMessageSupport)
    displaysize = server.state.cli_mode ? cli_message_displaysize() : nothing
    if reason isa AnalysisExclusion
        return analysis_exclusion_diagnostic(uri, reason; markdown_rendering, displaysize)
    else
        return unincluded_file_diagnostic(reason; markdown_rendering, displaysize)
    end
end

_analysis_skipped_diagnostic(message::String, severity::DiagnosticSeverity.Ty) = Diagnostic(;
    range = line_range(1),
    severity,
    message,
    source = DIAGNOSTIC_SOURCE_SAVE,
    code = CODE_LOADING_SKIPPED_CODE,
    codeDescription = diagnostic_code_description(CODE_LOADING_SKIPPED_CODE))

# `nothing` when JET could not derive a pattern for the assignment: any pattern guessed
# here would be one that never matches, so no quick fix is offered
function missing_concretization_data(report::JET.MissingConcretizationErrorReport)
    assignment = @something report.assignment return nothing
    pattern = @something assignment.pattern return nothing
    return MissingConcretizationData(
        String(report.var.name), sprint(Base.show_unquoted, pattern), assignment.file)
end

function missing_concretization_message(
        report::JET.MissingConcretizationErrorReport,
        data::Union{Nothing,MissingConcretizationData},
        postprocessor::JET.PostProcessor;
        markdown_rendering::Bool = false,
        displaysize::Union{Nothing,Tuple{Int,Int}} = nothing
    )
    return toplevel_report_message(postprocessor; markdown_rendering, displaysize) do io
        (; isconst, var, assignment) = report
        (; mod, name) = var
        JET.print_summary(io, "`$mod.$name` must have a concrete value for JETLS top-level analysis.")
        if assignment === nothing
            JET.println_wrapped(io, "JETLS could not identify the assignment that defines this binding.")
        else
            JET.println_wrapped(io,
                "JETLS did not evaluate the assignment at " *
                "`$(assignment.file):$(assignment.line)` that defines this binding.")
        end
        if !isconst
            println(io)
            JET.println_wrapped(io,
                "Declaring `$name` as `const` may fix this when JETLS can infer " *
                "the concrete value of its right-hand side without evaluating it.")
        end
        println(io)
        if data === nothing
            JET.print_wrapped(io,
                "Configure `full_analysis.concretization_patterns` in `.JETLSConfig.toml` " *
                "manually to evaluate the relevant top-level statement. JETLS could not " *
                "derive a safe pattern for this assignment.")
        else
            JET.print_wrapped(io,
                "Configure `full_analysis.concretization_patterns` in `.JETLSConfig.toml` " *
                "to evaluate this assignment. The preferred quick fix can add the derived " *
                "pattern `$(data.pattern)`.")
        end
    end
end

# inference diagnostic
# --------------------

function jet_inference_error_reports_to_diagnostics!(
        uri2diagnostics::URI2Diagnostics, reports::Vector{JET.InferenceErrorReport},
        world::UInt, postprocessor::JET.PostProcessor;
        lookup_file_info = Returns(nothing)
    )
    for report in reports
        diagnostic = jet_inference_error_report_to_diagnostic(report, world, postprocessor; lookup_file_info)
        topframeidx = first(inference_error_report_stack(report))
        topframe = report.vst[topframeidx]
        is_unknown_file(topframe.file) && continue # TODO Figure out why this is necessary
        uri = jet_frame_to_uri(topframe)
        push!(uri2diagnostics[uri], diagnostic) # collect_displayable_reports asserts that this `uri` key exists for `uri2diagnostics`
    end
    return uri2diagnostics
end

"""
    jet_inference_error_report_to_diagnostic(
            report::JET.InferenceErrorReport, world::UInt, postprocessor::JET.PostProcessor;
            lookup_file_info = Returns(nothing)
        ) -> Diagnostic

Convert `report` into a diagnostic. `lookup_file_info(uri)` returns the file info of the text of
`uri` that the analysis analyzed, which makes the ranges of the code located with byte
ranges precise, or `nothing`, which makes them cover the whole lines.
"""
function jet_inference_error_report_to_diagnostic(
        @nospecialize(report::JET.InferenceErrorReport),
        world::UInt, postprocessor::JET.PostProcessor;
        lookup_file_info = Returns(nothing)
    )
    rstack = inference_error_report_stack(report)
    topframe = report.vst[first(rstack)]
    message = JET.with_bufferring(:limit=>true) do io
        with_base_render_lock(Base.invoke_in_world, world, JET.print_report_message, io, report)
    end |> postprocessor
    relatedInformation = DiagnosticRelatedInformation[]
    for related_frame in inference_error_report_related_frames(report)
        frame = report.vst[related_frame.idx]
        location = @something jet_frame_to_location(frame, lookup_file_info) continue
        sig = Base.invoke_in_world(world,
            sprint, JET.print_frame_sig, frame, JET.PrintConfig())::String
        label = related_frame_label(related_frame.kind)
        local message = postprocessor(label * ": " * sig)
        push!(relatedInformation, DiagnosticRelatedInformation(; location, message))
    end
    code = inference_error_report_code(report)
    code_range = jet_frame_to_code_range(topframe, lookup_file_info)
    # Clients strike through the code tagged as deprecated, so a diagnostic that falls back
    # to the whole line is not tagged
    tags = report isa DeprecatedCallReport && code_range !== nothing ?
        DiagnosticTag.Ty[DiagnosticTag.Deprecated] : nothing
    return Diagnostic(;
        range = @something(code_range, line_range(JET.fixed_line_number(topframe))),
        severity = inference_error_report_severity(report),
        message,
        source = DIAGNOSTIC_SOURCE_SAVE,
        code,
        codeDescription = diagnostic_code_description(code),
        tags,
        relatedInformation)
end

function related_frame_label(kind::RelatedFrameKind)
    kind === RelatedOriginFrame && return "origin"
    kind === RelatedViaFrame && return "via"
    kind === RelatedEntryFrame && return "entry"
    error(lazy"unknown related frame kind: $kind")
end

function inference_error_report_code(@nospecialize report::JET.InferenceErrorReport)
    if report isa UndefVarErrorReport
        if report.var isa GlobalRef
            return BINDING_UNDEF_GLOBAL_CODE
        else
            return BINDING_UNDEF_STATIC_PARAM_CODE
        end
    elseif report isa FieldErrorReport
        return report.write ? FIELD_WRITE_MISSING_CODE : FIELD_READ_MISSING_CODE
    elseif report isa ImmutableFieldWriteReport || report isa ConstFieldWriteReport
        return FIELD_WRITE_READONLY_CODE
    elseif report isa BoundsErrorReport
        return INDEX_READ_BOUNDS_CODE
    elseif report isa NoMethodMatchReport
        return CALL_NO_METHOD_CODE
    elseif report isa AmbiguousMethodReport
        return CALL_AMBIGUOUS_METHOD_CODE
    elseif report isa UnsupportedKeywordArgReport
        return CALL_KEYWORD_UNSUPPORTED_CODE
    elseif report isa UndefKeywordErrorReport
        return CALL_KEYWORD_MISSING_CODE
    elseif report isa TypeAssertErrorReport
        return TYPE_ASSERTION_FAILURE_CODE
    elseif report isa KeywordTypeErrorReport
        return CALL_KEYWORD_TYPE_MISMATCH_CODE
    elseif report isa InvokeTypeErrorReport
        return CALL_INVALID_INVOKE_CODE
    elseif report isa NonBooleanCondErrorReport
        return CONTROL_NON_BOOL_COND_CODE
    elseif report isa FailingTestReport
        return TEST_ALWAYS_FAILING_CODE
    elseif report isa DeprecatedCallReport
        return DEPRECATION_METHOD_CODE
    end
    error(lazy"No diagnostic code is defined for report: $report")
end

# toplevel warning diagnostic
# ===========================

abstract type ToplevelWarningReport end

toplevel_warning_report_to_uri(report::ToplevelWarningReport) = toplevel_warning_report_to_uri_impl(report)::URI
toplevel_warning_report_to_uri_impl(::ToplevelWarningReport) =
    error("Missing `toplevel_warning_report_to_uri_impl(::ToplevelWarningReport)` interface")

toplevel_warning_report_to_diagnostic(report::ToplevelWarningReport, fi::Union{FileInfo,SavedFileInfo}, postprocessor::JET.PostProcessor) =
    toplevel_warning_report_to_diagnostic_impl(report, fi, postprocessor)::Diagnostic
toplevel_warning_report_to_diagnostic_impl(::ToplevelWarningReport, ::Union{FileInfo,SavedFileInfo}, ::JET.PostProcessor) =
    error("Missing `toplevel_warning_report_to_diagnostic_impl(::ToplevelWarningReport, ::Union{FileInfo,SavedFileInfo}, ::JET.PostProcessor)` interface")

function toplevel_warning_reports_to_diagnostics!(
        uri2diagnostics::URI2Diagnostics, reports::Vector{ToplevelWarningReport},
        server::Server, postprocessor::JET.PostProcessor;
        lookup_file_info = Returns(nothing)
    )
    for report in reports
        uri = toplevel_warning_report_to_uri(report)
        haskey(uri2diagnostics, uri) || continue
        # Positions in reports refer to the text full-analysis read, which
        # `lookup_file_info(uri)` returns: the live content for unsaved buffers, whose saved
        # cache keeps the content at opening, the saved content for other synced files, and
        # the on-disk content otherwise
        fi = @something(lookup_file_info(uri)::Union{Nothing,FileInfo,SavedFileInfo},
                get_saved_file_info(server.state, uri),
                get_unsynced_file_info!(server.state, uri), continue)
        diagnostic = toplevel_warning_report_to_diagnostic(report, fi, postprocessor)
        push!(uri2diagnostics[uri], diagnostic)
    end
    return uri2diagnostics
end

struct MethodOverwriteReport <: ToplevelWarningReport
    mod::Module
    sig::Type
    filepath::String
    lines::Pair{Int,Int}
    original_filepath::String
    original_lines::Pair{Int,Int}
    MethodOverwriteReport(
        mod::Module, @nospecialize(sig::Type), filepath::AbstractString, lines::Pair{Int,Int},
        original_filepath::AbstractString, original_lines::Pair{Int,Int}
    ) = new(mod, sig, filepath, lines, original_filepath, original_lines)
end

toplevel_warning_report_to_uri_impl(report::MethodOverwriteReport) = to_valid_uri(report.filepath)

function toplevel_warning_report_to_diagnostic_impl(report::MethodOverwriteReport, ::Union{FileInfo,SavedFileInfo}, postprocessor::JET.PostProcessor)
    sig_str = postprocessor(@invokelatest sprint(Base.show_tuple_as_call, Symbol(""), report.sig))
    mod_str = postprocessor(sprint(show, report.mod))
    message = "Method definition $sig_str in module $mod_str overwritten"
    relatedInformation = DiagnosticRelatedInformation[
        DiagnosticRelatedInformation(;
            location = Location(;
                uri = to_valid_uri(report.original_filepath),
                range = lines_range(report.original_lines)),
            message = "The first method definition `$sig_str`")
    ]
    return Diagnostic(;
        range = lines_range(report.lines),
        severity = DiagnosticSeverity.Warning,
        message,
        source = DIAGNOSTIC_SOURCE_SAVE,
        code = DEFINITION_METHOD_OVERWRITE_CODE,
        codeDescription = diagnostic_code_description(DEFINITION_METHOD_OVERWRITE_CODE),
        relatedInformation)
end

struct AbstractFieldReport <: ToplevelWarningReport
    filepath::String
    fieldline::Union{Int,JS.SyntaxNode}
    typ::Type
    fname::Symbol
    ft
    AbstractFieldReport(
        filepath::AbstractString, fieldline::Union{Int,JS.SyntaxNode}, @nospecialize(typ::Type), fname::Symbol, @nospecialize(ft)
    ) = new(filepath, fieldline, typ, fname, ft)
end

toplevel_warning_report_to_uri_impl(report::AbstractFieldReport) = to_valid_uri(report.filepath)

function abstract_ref_field_data(report::AbstractFieldReport, fi::Union{FileInfo,SavedFileInfo})
    fieldline = report.fieldline
    fieldline isa JS.SyntaxNode || return nothing
    report.ft isa DataType || return nothing
    report.ft.name === Base.typename(Ref) || return nothing

    field = fieldline
    if JS.kind(field) === JS.K"const" && JS.numchildren(field) >= 1
        field = field[1]
    end
    JS.kind(field) === JS.K"::" && JS.numchildren(field) >= 2 || return nothing
    fieldtype_node = field[2]
    JS.kind(fieldtype_node) === JS.K"curly" || return nothing
    JS.numchildren(fieldtype_node) == 2 || return nothing
    ref_name = fieldtype_node[1]
    JS.kind(ref_name) === JS.K"Identifier" || return nothing
    ref_name_data = ref_name.data
    ref_name_data !== nothing && ref_name_data.val === :Ref || return nothing
    return AbstractRefFieldData(jsobj_to_range(ref_name, fi))
end

function toplevel_warning_report_to_diagnostic_impl(report::AbstractFieldReport, fi::Union{FileInfo,SavedFileInfo}, postprocessor::JET.PostProcessor)
    typ_str = postprocessor(sprint(show, report.typ))
    ft_str = postprocessor(sprint(show, report.ft))
    message = "`$typ_str` has abstract field `$(report.fname)::$ft_str`"
    fieldline = report.fieldline
    range = fieldline isa Int ? line_range(fieldline) : jsobj_to_range(fieldline, fi)
    return Diagnostic(;
        range,
        severity = DiagnosticSeverity.Hint,
        message,
        source = DIAGNOSTIC_SOURCE_SAVE,
        code = DEFINITION_ABSTRACT_FIELD_CODE,
        codeDescription = diagnostic_code_description(DEFINITION_ABSTRACT_FIELD_CODE),
        data = abstract_ref_field_data(report, fi))
end

struct IncludeSkippedReport <: ToplevelWarningReport
    filepath::String
    line::Int
    excluded_file::String
end

toplevel_warning_report_to_uri_impl(report::IncludeSkippedReport) = to_valid_uri(report.filepath)

function toplevel_warning_report_to_diagnostic_impl(report::IncludeSkippedReport, ::Union{FileInfo,SavedFileInfo}, postprocessor::JET.PostProcessor)
    message = toplevel_report_message(postprocessor) do io
        JET.print_summary(io, "Full analysis skipped this `include` because the file is excluded by `analysis_overrides`.")
        JET.print_wrapped(io, "The definitions in the excluded file `$(report.excluded_file)` " *
            "are not available to the code after this point.")
    end
    return Diagnostic(;
        message,
        range = line_range(report.line),
        severity = DiagnosticSeverity.Information,
        code = CODE_LOADING_SKIPPED_CODE,
        codeDescription = diagnostic_code_description(CODE_LOADING_SKIPPED_CODE),
        source = DIAGNOSTIC_SOURCE_SAVE,
        relatedInformation = excluded_file_related_information(report.excluded_file))
end

# lowering diagnostic
# ===================

const JL_MACRO_FILE = only(methods(JL.expand_macro, (JL.MacroExpansionContext, SyntaxTree))).file
const JL_SCRIPT_ENTRY_MACRO_FILE = only(methods(JL.__script_entry_macro)).file

# Like `stacktrace(bt)`, but only the frames of the macro expansion that threw (all frames
# if there is none). Frames are looked up lazily since symbolizing a whole backtrace takes
# milliseconds.
function macro_expansion_stacktrace(bt::Vector{<:Union{Base.InterpreterIP,Ptr{Cvoid}}})
    stack = Base.StackTraces.StackFrame[]
    for ip in bt, frame in Base.StackTraces.lookup(ip)
        # the macro, which `JL.expand_macro` calls through `JL.__script_entry_macro`, threw
        frame.func === :__script_entry_macro && frame.file === JL_SCRIPT_ENTRY_MACRO_FILE && return stack
        # `JL.expand_macro` itself threw, e.g. for a macro name that is not found
        frame.func === :expand_macro && frame.file === JL_MACRO_FILE && return stack
        frame.from_c || push!(stack, with_codeinst_linfo(frame))
    end
    return stack
end

# Julia 1.14 compiles macros without inference, and `StackTraces.lookup` leaves `linfo`
# unset for the frames of such code, so take it from the `CodeInstance` of the frame.
function with_codeinst_linfo(frame::Base.StackTraces.StackFrame)
    (frame.linfo === nothing && !frame.inlined && frame.pointer ≠ 0) || return frame
    infos = @ccall jl_lookup_code_address(
        Ptr{Cvoid}(frame.pointer)::Ptr{Cvoid}, false::Cint)::Core.SimpleVector
    isempty(infos) && return frame
    ci = (infos[end]::Core.SimpleVector)[4]
    ci isa Core.CodeInstance || return frame
    mi = ci.def
    mi isa Core.MethodInstance && mi.def isa Method || return frame
    return Base.StackTraces.StackFrame(frame.func, frame.file, frame.line, ci,
        frame.from_c, frame.inlined, frame.pointer)
end

# The signatures are shown in `world`, where the macro was expanded, since the server world
# predates the definitions of the analyzed code, and showing them looks up their bindings
function stacktrace_to_related_information(
        stacktrace::Vector{Base.StackTraces.StackFrame}, world::UInt,
        postprocessor::LSPostProcessor
    )
    relatedInformation = DiagnosticRelatedInformation[]
    for stackframe in stacktrace
        filename = stackframe_filename(String(stackframe.file))
        is_unknown_file(filename) && continue
        uri = to_valid_uri(filename)
        range = line_range(stackframe.line)
        location = Location(; uri, range)
        sig = let linfo = stackframe.linfo
            linfo isa Core.CodeInstance && (linfo = linfo.def)
            if linfo isa Core.MethodInstance
                Base.invoke_in_world(world,
                    sprint, Base.show_tuple_as_call, Symbol(""), linfo.specTypes)::String
            else
                String(stackframe.func)
            end
        end
        message = postprocessor(sig)
        push!(relatedInformation, DiagnosticRelatedInformation(; location, message))
    end
    return relatedInformation
end

function emit_macro_diagnostics!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, macro_diags::Vector{MacroDiagnostic},
        postprocessor::LSPostProcessor
    )
    isempty(macro_diags) && return diagnostics
    for d in macro_diags
        message = postprocessor(d.msg)
        provs = BS.flattened_provenance(d.node)
        call_site = first(provs)
        in_file = JS.filename(d.node) == JS.filename(call_site)
        if d.code == CONTROL_INACTIVE_CODE
            # Nodes from old-style macro expansions only carry the line of the preceding
            # `LineNumberNode`, which may well be in the active branch, while anchoring
            # at the macro call would gray out active code.
            (in_file && BS.sourceref(d.node) isa BS.SourceRef) || continue
        end
        if in_file
            range = jsobj_to_range(d.node, fi)
            relatedInformation = nothing
        else
            range = jsobj_to_range(call_site, fi)
            relatedInformation = provenances_to_related_information!(
                DiagnosticRelatedInformation[], @view(provs[2:end]), message)
        end
        push!(diagnostics, Diagnostic(;
            range,
            severity = d.severity,
            message,
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = d.code,
            codeDescription = diagnostic_code_description(d.code),
            tags = d.code == CONTROL_INACTIVE_CODE ?
                DiagnosticTag.Ty[DiagnosticTag.Unnecessary] : nothing,
            relatedInformation))
    end
    return diagnostics
end

# TODO Use actual file cache (with proper character encoding)
function provenances_to_related_information!(
        relatedInformation::Vector{DiagnosticRelatedInformation},
        provs::AbstractVector{<:SyntaxTree}, msg::AbstractString
    )
    for prov in provs
        filename = JS.filename(prov)
        uri = to_valid_uri(filename)
        sr = BS.sourceref(prov)
        if sr isa BS.SourceRef
            # use precise location information if available
            sf = JS.sourcefile(sr)
            code = JS.sourcetext(sf)
            location = Location(;
                uri,
                range = Range(;
                    start = offset_to_xy(code, JS.first_byte(sr), filename),
                    var"end" = offset_to_xy(code, JS.last_byte(sr) + 1, filename)))
            message = JS.sourcetext(sr)
        else
            location = Location(;
                uri,
                range = line_range(first(JS.source_location(prov))))
            message = msg
        end
        push!(relatedInformation, DiagnosticRelatedInformation(; location, message))
    end
    return relatedInformation
end

# Compute the source locations of keyword arguments (`x`, `x::T`, `x=v` and `x::T=v` in
# `f(; ...)`), and a mapping from those locations to the set of identifier names found in
# their type annotations.
# `:kw` nodes are produced by JuliaSyntax for both true keyword arguments
# (`f(; y=1)`) and positional arguments with default values (`f(y=1)`); only the former
# sit under a `:parameters` node, so we track that during the walk.
# `:parameters` also holds the keyword arguments of calls and the fields of property
# destructuring (`(; x, y) = row`); these declare no arguments, so their locations are
# never looked up.
# An explicit stack is used (instead of recursion) so we don't risk overflowing
# the C stack on pathologically deep user input.
function compute_kwarg_type_annotation_names(st0::SyntaxTree)
    type_names = Dict{Tuple{Int,Int},Set{String}}()
    locations = Set{Tuple{Int,Int}}()
    stack = Tuple{SyntaxTree,Bool}[(st0, false)]
    while !isempty(stack)
        (node, in_parameters) = pop!(stack)
        k = JS.head(node)
        if in_parameters && is_nospecialize_or_specialize_macrocall0(node) &&
                JS.numchildren(node) == 2
            push!(stack, (node[2], true))
            continue
        end
        # `@nospecialize(x=v)` has `=` instead of `:kw`
        if in_parameters && k in (:kw, :(=), :(::), :identifier)
            if k === :kw || k === :(=)
                JS.numchildren(node) >= 1 || continue
                kwarg = node[1]
                for i = JS.numchildren(node):-1:2
                    push!(stack, (node[i], false))
                end
            else
                kwarg = node
            end
            # The `::` node of `var"x"::T` starts before the identifier
            name = JS.head(kwarg) === :(::) && JS.numchildren(kwarg) >= 2 ? kwarg[1] : kwarg
            location = JS.source_location(name)
            push!(locations, location)
            if JS.head(kwarg) === :(::) && JS.numchildren(kwarg) >= 2
                names = Set{String}()
                collect_identifier_names!(names, kwarg[2])
                isempty(names) || (type_names[location] = names)
            end
            continue
        end
        # `(x; y) -> x` has `block(x, y)` instead of `tuple(x, parameters(y))`
        if k === :(->) && JS.numchildren(node) >= 2 && JS.head(node[1]) === :block
            sig = node[1]
            for i = 1:JS.numchildren(sig)
                push!(stack, (sig[i], i > 1))
            end
            for i = 2:JS.numchildren(node)
                push!(stack, (node[i], false))
            end
            continue
        end
        next_in_parameters = k === :parameters
        for i = JS.numchildren(node):-1:1
            push!(stack, (node[i], next_in_parameters))
        end
    end
    return type_names, locations
end

# Check if a keyword argument's type annotation constrains a `where`-clause static parameter
# that is actually used in the function body.
# For example, in `f(; dtype::Type{T}=Float32) where {T} = T.(xs)`, `dtype` is not directly
# used in the body but it constrains `T` which is used, so `dtype` should not be reported.
# NOTE: This exception is only for keyword arguments. Positional arguments can be replaced with
# `_::Type{T}` or `::Type{T}` to suppress the unused warning.
function is_kwarg_constraining_used_sparam(
        kwarg_type_names::Dict{Tuple{Int,Int},Set{String}},
        prov_loc::Tuple{Int,Int},
        ctx3::JL.VariableAnalysisContext
    )
    names = @something get(kwarg_type_names, prov_loc, nothing) return false
    for binfo in ctx3.bindings.info
        binfo.kind === :static_parameter || continue
        binfo.is_read || continue
        binfo.name in names && return true
    end
    return false
end

function has_matching_argument_binding(
        binding_occurrences::Dict{JL.BindingInfo,Set{BindingOccurrence}},
        name::String, range::Range, fi::FileInfo, ctx3::JL.VariableAnalysisContext
    )
    for (binfo2, _) in binding_occurrences
        binfo2.kind === :argument || continue
        binfo2.name == name || continue
        provs2 = BS.flattened_provenance(JL.binding_ex(ctx3, binfo2.id))
        is_from_user_ast(provs2) || continue
        jsobj_to_range(last(provs2), fi) == range && return true
    end
    return false
end

is_assignment_expression(st::SyntaxTree) =
    JS.head(st) === :(=) || is_compound_assignment(st)

same_syntax_range(a::SyntaxTree, b::SyntaxTree) =
    JS.head(a) === JS.head(b) && JS.byte_range(a) == JS.byte_range(b)

function is_last_child(parent::SyntaxTree, child::SyntaxTree)
    n = JS.numchildren(parent)
    n == 0 && return false
    return same_syntax_range(parent[n], child)
end

function is_tail_branch_child(parent::SyntaxTree, child::SyntaxTree)
    for i in 2:JS.numchildren(parent)
        same_syntax_range(parent[i], child) && return true
    end
    return false
end

function assignment_expression_for_prov(st0::SyntaxTree, prov::SyntaxTree)
    ancestors = byte_ancestors(st0, JS.byte_range(prov))
    i = @something findfirst(is_assignment_expression, ancestors) return nothing
    assignment = ancestors[i]
    # e.g. `local x` in `f() = begin local x; ... end`
    JS.numchildren(assignment) ≥ 1 && JS.byte_range(prov) ⊆ JS.byte_range(assignment[1]) ||
        return nothing
    # e.g. `a` in `f((a, b)) = b`
    is_short_form_method_definition(assignment) && return nothing
    is_iteration_spec(ancestors, i) && return nothing
    return assignment
end

# Whether `assignment` is `f(x) = ...`, possibly with `::T` or `where T` after `f(x)`
function is_short_form_method_definition(assignment::SyntaxTree)
    JS.head(assignment) === :(=) || return false
    sig = assignment[1]
    while JS.head(sig) in (:where, :(::)) && JS.numchildren(sig) ≥ 1
        sig = sig[1]
    end
    return JS.head(sig) === :call
end

# Whether `ancestors[i]` is `x in xs` of `for x in xs`, `for x in xs, y in ys` or a generator
function is_iteration_spec(ancestors::SyntaxList, i::Int)
    i < length(ancestors) || return false
    parent = ancestors[i+1]
    JS.head(parent) in (:for, :generator, :filter) && return true
    JS.head(parent) === :block && i+1 < length(ancestors) || return false
    grandparent = ancestors[i+2]
    return JS.head(grandparent) === :for && same_syntax_range(grandparent[1], parent)
end

function is_struct_type_parameter_declaration(st0::SyntaxTree, prov::SyntaxTree)
    ancestors = byte_ancestors(st0, JS.byte_range(prov))
    for i = 2:length(ancestors)
        curly = ancestors[i]
        JS.head(curly) === :curly || continue
        is_type_parameter = false
        for j = 2:JS.numchildren(curly)
            param = curly[j]
            pk = JS.head(param)
            if (pk === :<: || pk === :>:) && JS.numchildren(param) >= 1
                param = param[1]
            end
            if JS.byte_range(prov) ⊆ JS.byte_range(param)
                is_type_parameter = true
                break
            end
        end
        is_type_parameter || continue
        for j = i+1:length(ancestors)
            parent = ancestors[j]
            JS.head(parent) === :struct || continue
            JS.numchildren(parent) >= 2 || continue
            sig = parent[2]
            if JS.head(sig) === :<: && JS.numchildren(sig) >= 1
                sig = sig[1]
            end
            same_syntax_range(sig, curly) && return true
        end
    end
    return false
end

function tail_returned_assignment_kind(
        st0::SyntaxTree, assignment::Union{Nothing,SyntaxTree}
    )
    isnothing(assignment) && return :none
    ancestors = byte_ancestors(st0, JS.byte_range(assignment))
    simple = true
    for i in 1:length(ancestors)-1
        child = ancestors[i]
        parent = ancestors[i+1]
        pk = JS.head(parent)
        if pk === :return
            return :tail
        elseif pk === :block
            is_last_child(parent, child) || return :none
        elseif pk === :local
            JS.numchildren(parent) == 1 || return :none
        elseif pk === :function
            is_last_child(parent, child) || return :none
            return simple ? :simple : :tail
        elseif pk === :if || pk === :elseif || pk === :?
            is_tail_branch_child(parent, child) || return :none
            simple = false
        else
            return :none
        end
    end
    return :none
end

function unused_local_binding_message(bn::String, tail_kind::Symbol)
    if tail_kind !== :none
        return "Local binding `$bn` is not read; consider `return $bn` to return it explicitly"
    end
    return "Unused local binding `$bn`"
end

function unused_assignment_message(bn::String, tail_kind::Symbol)
    if tail_kind !== :none
        return "Value assigned to `$bn` is returned implicitly; consider `return $bn` to return the binding explicitly"
    end
    return "Value assigned to `$bn` is never used"
end

# `return bn` returns the value converted to the declared type of `bn`, or a part of the
# destructured value, rather than the value of the tail assignment
function explicit_return_kind(
        assignment::Union{Nothing,SyntaxTree}, tail_kind::Symbol, is_typed::Bool
    )
    is_typed && return :none
    if assignment !== nothing && JS.numchildren(assignment) ≥ 1 &&
            JS.head(assignment[1]) === :tuple
        return :none
    end
    return tail_kind
end

function return_insert_data(
        statement::SyntaxTree, fi::FileInfo, bn::String, tail_kind::Symbol
    )
    tail_kind === :simple || return nothing, nothing
    range = jsobj_to_range(statement, fi)
    indent = get_line_indent(fi, range.start.line)
    return range.var"end", "\n$(indent)return $bn"
end

function collect_binding_ids!(ids::Set{JL.IdTag}, st::SyntaxTree)
    traverse(st) do node
        JS.head(node) === :bindingid && push!(ids, JL.syntax_id(node))
        return nothing
    end
    return ids
end

function method_typevars(ctx3::JL.VariableAnalysisContext, method::SyntaxTree)
    JS.head(method) === :method && JS.numchildren(method) == 3 || return nothing
    arg_types = method[2]
    is_core_svec_call(arg_types) || return nothing
    lambda = method[3]
    JS.head(lambda) === :lambda && JS.numchildren(lambda) >= 3 || return nothing
    sparams = lambda[3]
    JS.head(sparams) === :block || return nothing
    typevar_ids = JL.IdTag[]
    for sparam in JS.children(sparams)
        JS.head(sparam) === :bindingid || continue
        sp_id = JL.syntax_id(sparam)
        typevar_id = get(ctx3.sp_typevars, sp_id, nothing)
        typevar_id === nothing || push!(typevar_ids, typevar_id)
    end
    isempty(typevar_ids) && return nothing
    return arg_types, typevar_ids
end

function analyze_unconstrained_static_parameters!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, ctx3::JL.VariableAnalysisContext,
        st3::SyntaxTree, reported::Set{LoweringDiagnosticKey}
    )
    methods = Tuple{SyntaxTree,Vector{JL.IdTag}}[]
    traverse(st3) do node
        result = method_typevars(ctx3, node)
        result === nothing || push!(methods, result)
        return nothing
    end
    for (arg_types, typevar_ids) in methods
        arg_type_ids = collect_binding_ids!(Set{JL.IdTag}(), arg_types)
        constrained = Bool[id in arg_type_ids for id in typevar_ids]
        # A constrained type variable's bounds also constrain the type variables they
        # reference, but only those declared earlier: in `f(::T) where {T<:S, S}` the
        # `S` bound of `T` resolves to the later declaration without constraining it
        # (mirroring `JL.select_used_typevars`)
        todo = findall(constrained)
        while !isempty(todo)
            i = pop!(todo)
            deps = @something get(ctx3.tv_deps, typevar_ids[i], nothing) continue
            for j = 1:i-1
                constrained[j] && continue
                typevar_ids[j] in deps || continue
                constrained[j] = true
                push!(todo, j)
            end
        end
        for i = eachindex(typevar_ids)
            constrained[i] && continue
            binfo = JL.get_binding(ctx3, typevar_ids[i])
            binfo.is_internal && continue
            bn = binfo.name
            startswith(bn, "#") && continue
            provs = BS.flattened_provenance(JL.binding_ex(ctx3, binfo.id))
            is_from_user_ast(provs) || continue
            source = last(provs)
            JS.sourcetext(source) == "_" && continue
            range = jsobj_to_range(source, fi)
            key = LoweringDiagnosticKey(range, :static_parameter, bn)
            key in reported ? continue : push!(reported, key)
            push!(diagnostics, Diagnostic(;
                range,
                severity = DiagnosticSeverity.Warning,
                message = "Method definition declares type variable `$bn` but does not use it in the type of any function parameter",
                source = DIAGNOSTIC_SOURCE_LIVE,
                code = BINDING_STATIC_PARAM_UNCONSTRAINED_CODE,
                codeDescription = diagnostic_code_description(
                    BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)))
        end
    end
    return diagnostics
end

function analyze_unused_bindings!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree, ctx3::JL.VariableAnalysisContext,
        binding_occurrences::Dict{JL.BindingInfo,Set{BindingOccurrence}},
        has_implicit_args::Bool, reported::Set{LoweringDiagnosticKey},
        kwarg_type_names::Dict{Tuple{Int,Int},Set{String}},
        kwarg_locations::Set{Tuple{Int,Int}};
        allow_unused_underscore::Bool,
        inactive_branch_names::Set{String} = Set{String}()
    )
    for (binfo, occurrences) in binding_occurrences
        bk = binfo.kind
        bk === :global && continue
        if any(occurrence -> occurrence.kind === :use, occurrences)
            continue
        end
        bn = binfo.name
        # A use in a `@static` branch dropped on this platform is absent from the lowered
        # tree, so the binding looks unused here; don't report it (see
        # `collect_inactive_branch_names`).
        bn in inactive_branch_names && continue
        if has_implicit_args && bn in _IMPLICIT_BINDING_NAMES
            continue
        end
        if allow_unused_underscore && startswith(bn, '_')
            continue
        end
        provs = BS.flattened_provenance(JL.binding_ex(ctx3, binfo.id))
        is_from_user_ast(provs) || continue
        prov = last(provs)
        is_argument = bk === :argument
        if is_argument
            prov_loc = JS.source_location(prov)
            if is_kwarg_constraining_used_sparam(kwarg_type_names, prov_loc, ctx3)
                continue
            end
        end
        range = jsobj_to_range(prov, fi)
        key = LoweringDiagnosticKey(range, bk, bn)
        key in reported ? continue : push!(reported, key)
        if bk === :local && has_matching_argument_binding(binding_occurrences, bn, range, fi, ctx3)
            # When `:argument` and `:local` bindings are merged at the same
            # location (keyword dependent defaults), only the `:argument`
            # diagnostic should be reported.
            continue
        end
        if is_argument
            message = "Unused argument `$bn`"
            code = BINDING_UNUSED_ARGUMENT_CODE
            data = UnusedArgumentData(prov_loc in kwarg_locations)
        else
            assignment = assignment_expression_for_prov(st0, prov)
            tail_kind = tail_returned_assignment_kind(st0, assignment)
            is_typed = binfo.type !== nothing
            message = unused_local_binding_message(
                bn, explicit_return_kind(assignment, tail_kind, is_typed))
            code = BINDING_UNUSED_LOCAL_CODE
            rename_ranges, renamable = unused_binding_rename_ranges(st0, occurrences, fi, range)
            data = compute_unused_variable_data(st0, prov, assignment, fi, bn, tail_kind;
                is_typed, is_only_write = length(rename_ranges) == 1,
                rename_ranges = renamable ? rename_ranges : Range[])
        end
        push!(diagnostics, Diagnostic(;
            range,
            severity = DiagnosticSeverity.Information,
            message,
            source = DIAGNOSTIC_SOURCE_LIVE,
            code,
            codeDescription = diagnostic_code_description(code),
            tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary],
            data))
    end
end

function analyze_unused_assignments!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree,
        dead_store_info::Dict{JL.BindingInfo, DeadStoreInfo},
        reported::Set{LoweringDiagnosticKey};
        allow_unused_underscore::Bool,
        inactive_branch_names::Set{String} = Set{String}()
    )
    for (binfo, dsinfo) in dead_store_info
        binfo.kind === :local || continue
        binfo.is_internal && continue
        startswith(binfo.name, '#') && continue
        bn = binfo.name
        # See `analyze_unused_bindings!`: a value read only in a `@static` branch dropped
        # on this platform looks dead here, but isn't on the platform taking that branch.
        bn in inactive_branch_names && continue
        if allow_unused_underscore && startswith(bn, '_')
            continue
        end
        for dead_def_tree in dsinfo.dead_defs
            provs = BS.flattened_provenance(dead_def_tree)
            is_from_user_ast(provs) || continue
            prov = last(provs)
            assignment = assignment_expression_for_prov(st0, prov)
            if assignment === nothing && is_struct_type_parameter_declaration(st0, prov)
                continue
            end
            range = jsobj_to_range(prov, fi)
            key = LoweringDiagnosticKey(range, binfo.kind, bn)
            key in reported ? continue : push!(reported, key)
            tail_kind = tail_returned_assignment_kind(st0, assignment)
            is_typed = binfo.type !== nothing
            push!(diagnostics, Diagnostic(;
                range,
                severity = DiagnosticSeverity.Information,
                message = unused_assignment_message(
                    bn, explicit_return_kind(assignment, tail_kind, is_typed)),
                source = DIAGNOSTIC_SOURCE_LIVE,
                code = BINDING_UNUSED_ASSIGNMENT_CODE,
                codeDescription = diagnostic_code_description(
                    BINDING_UNUSED_ASSIGNMENT_CODE),
                tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary],
                data = compute_unused_variable_data(
                    st0, prov, assignment, fi, bn, tail_kind; is_typed)))
        end
    end
end

const DefUsedNamesCacheData = Base.PersistentDict{UInt,Dict{Module,DefUsedNames}}
const DefUsedNamesCache = LWContainer{DefUsedNamesCacheData, LWStats}

# This analysis reports `binding/undef/global` on a change basis, utilizing an already
# analyzed analysis context. Full-analysis also reports similar diagnostics with the same
# code. These two kinds of diagnostics have the following differences:
# - Full-analysis (`JETLS/save`): Triggered on a save basis. Since it's not
#   integrated with JuliaLowering, position information can only be reported on a line basis.
#   On the other hand, it can also report cases like `Base.undefvar` and generally is more correct.
# - Lowering analysis (`JETLS/live`): Triggered on a change basis, so feedback is
#   faster. Since it's based on JuliaLowering, position information is accurate. However, it
#   cannot analyze cases like `Base.undefvar`, so it basically detects a subset of what
#   full-analysis reports.
# Per-file phase: collect undef-global candidates while `ctx3` is alive. Filters
# against `world`/`analyzer` here so the cached candidates need no link back to
# the lowering context. The cross-file phase consumes these via
# `emit_undef_global_diagnostics!` with a unit-wide def-name set.
function collect_undef_global_candidates!(
        candidates::Vector{UndefGlobalCandidate}, fi::FileInfo, st3::SyntaxTree,
        binding_occurrences::Dict{JL.BindingInfo,Set{BindingOccurrence}},
        world::UInt, analyzer::Union{Nothing,LSAnalyzer}, postprocessor::LSPostProcessor,
        reported::Set{LoweringDiagnosticKey}
    )
    excluded_ranges = nothing
    for (binfo, occurrences) in binding_occurrences
        bk = binfo.kind
        bk === :global || continue
        binfo.is_internal && continue
        startswith(binfo.name, '#') && continue
        any(is_definition_occurrence, occurrences) && continue
        # Lowering may create global bindings without source-level uses, such as
        # struct names. Only actual reads can be undefined-global candidates.
        any(o -> o.kind === :use, occurrences) || continue
        bmod = @something binfo.mod continue
        bn = binfo.name
        is_undefined_global(bmod, bn, world, analyzer) || continue
        # As in full analysis, whose report on the same use is hidden when the
        # messages match, an imported name is reported as the binding it is imported from,
        # e.g. `Base.typo` after `using Base: typo`
        owner = leaf_binding(convert(Core.Binding, GlobalRef(bmod, Symbol(bn))), world).first.globalref
        message = postprocessor("`$(owner.mod).$(owner.name)` is not defined")
        for occ in sort!(collect(occurrences); by = o -> JS.first_byte(o.tree))
            occ.kind === :use || continue
            provs = BS.flattened_provenance(occ.tree)
            is_from_user_ast(provs) || continue
            byte_range = JS.byte_range(last(provs))
            excluded_ranges = @something excluded_ranges test_exception_ranges(st3)
            any(r -> byte_range ⊆ r, excluded_ranges) && continue
            range = jsobj_to_range(last(provs), fi)
            key = LoweringDiagnosticKey(range, bk, bn)
            key in reported ? continue : push!(reported, key)
            push!(candidates, UndefGlobalCandidate(
                BINDING_UNDEF_GLOBAL_CODE, bmod, bn, owner, range, message, nothing))
        end
    end
end

# Whether the global `bmod.name` is neither defined in `world` nor known to full analysis,
# which may leave a global undefined without concretizing its definition
function is_undefined_global(
        bmod::Module, name::String, world::UInt, analyzer::Union{Nothing,LSAnalyzer}
    )
    Base.invoke_in_world(world, isdefinedglobal, bmod, Symbol(name))::Bool && return false
    if !isnothing(analyzer)
        b = convert(Core.Binding, GlobalRef(bmod, Symbol(name)))
        # JET records the state of an imported global on the partition of its owner
        bp = leaf_binding(b, world).second
        haskey(JET.AnalyzerState(analyzer).binding_states, bp) && return false
    end
    return true
end

# This analysis reports `binding/undef/export` for the names that `export`/`public`
# statements list but `context_module` doesn't define. Lowering doesn't leave bindings for
# these names, so they are taken from `st0`. As with `binding/undef/global`, the
# candidates are dropped later when the analysis unit defines them elsewhere. A statement
# nested in another expression, e.g. in a branch of `if` or `@static if` or in a macro
# argument, may not run, so its names are reported only when full analysis has run it,
# i.e. made them exported or public.
function collect_undef_export_candidates!(
        candidates::Vector{UndefGlobalCandidate}, fi::FileInfo, st0::SyntaxTree,
        context_module::Module, world::UInt, analyzer::Union{Nothing,LSAnalyzer},
        postprocessor::LSPostProcessor
    )
    nested = JS.head(st0) ∉ (:export, :public)
    traverse(st0) do st0′
        kind = JS.head(st0′)
        if kind === :quote || kind === :module
            return traversal_no_recurse
        end
        kind === :export || kind === :public || return nothing
        for i = 1:JS.numchildren(st0′)
            name_st = st0′[i]
            JS.head(name_st) === :identifier || continue
            name = @something get_name_val(name_st) continue
            startswith(name, '#') && continue
            if nested
                isvisible = kind === :export ? Base.isexported : Base.ispublic
                Base.invoke_in_world(world, isvisible, context_module, Symbol(name))::Bool ||
                    continue
            end
            is_undefined_global(context_module, name, world, analyzer) || continue
            message = postprocessor(kind === :export ?
                "`$(context_module).$(name)` is exported but not defined" :
                "`$(context_module).$(name)` is declared public but not defined")
            names = UnitRange{Int}[name_byte_range(fi, st0′[k]) for k = 1:JS.numchildren(st0′)]
            delete_range = list_item_delete_range(fi, st0′, names, i, nested)
            data = delete_range === nothing ? nothing :
                DeleteRangeData(kind === :export ? :undef_export : :undef_public, delete_range)
            push!(candidates, UndefGlobalCandidate(
                BINDING_UNDEF_EXPORT_CODE, context_module, name,
                GlobalRef(context_module, Symbol(name)), jsobj_to_range(name_st, fi), message,
                data))
        end
        return traversal_no_recurse
    end
    return candidates
end

# The range that deletes the `i`-th of the items at the byte ranges `items` that the
# statement `st0` lists, e.g. the names of an `export` statement, or the whole statement
# when it lists only that item. Other items are deleted with the comma that separates them
# from the next item, or from the previous item for the last one, and the whitespace around
# it, or with their whole line when it has nothing else. An item that ends a line it does
# not start is deleted up to the next item, and one whitespace is kept after a token right
# before the item, such as `:` in `using M:x, y`. An item is deleted with the parentheses
# around it, e.g. `(==)`. It is `nothing` when the deletion would remove something else,
# such as a comment or other parentheses, e.g. those of `Base.:(==)`, or would leave the
# expression containing a `nested` statement, e.g. `@eval`, without its argument.
function list_item_delete_range(
        fi::FileInfo, st0::SyntaxTree, items::Vector{UnitRange{Int}}, i::Int, nested::Bool
    )
    n = length(items)
    buf = fi.parsed_stream.textbuf
    isblank(b::UInt8) = b == UInt8(' ') || b == UInt8('\t')
    name = items[i]
    while (first(name) > 1 && last(name) < length(buf) &&
           buf[first(name)-1] == UInt8('(') && buf[last(name)+1] == UInt8(')'))
        name = first(name)-1:last(name)+1
    end
    if n == 1
        UInt8('#') in view(buf, JS.first_byte(st0):first(name)-1) && return nothing
        if nested
            line_start = JS.first_byte(st0)
            while line_start > 1 && isblank(buf[line_start-1]); line_start -= 1; end
            line_start == 1 || buf[line_start-1] == UInt8('\n') || return nothing
        end
        return line_absorbing_delete_range(st0, fi)
    elseif i < n
        comma = last(name) + 1
        while comma ≤ length(buf) && isblank(buf[comma]); comma += 1; end
        comma ≤ length(buf) && buf[comma] == UInt8(',') || return nothing
        first_byte, last_byte = first(name), comma
        while last_byte < length(buf) && isblank(buf[last_byte+1]); last_byte += 1; end
        line_start = first_byte
        while line_start > 1 && isblank(buf[line_start-1]); line_start -= 1; end
        line_end = last_byte + 1
        line_end ≤ length(buf) && buf[line_end] == UInt8('\r') && (line_end += 1)
        if line_end ≤ length(buf) && buf[line_end] == UInt8('\n')
            if line_start == 1 || buf[line_start-1] == UInt8('\n')
                first_byte, last_byte = line_start, line_end
            elseif all(b -> b == UInt8('\n') || b == UInt8('\r') || isblank(b),
                       view(buf, line_end+1:first(items[i+1])-1))
                last_byte = first(items[i+1]) - 1
            end
        end
        prev = buf[first_byte-1]
        if !isblank(prev) && prev != UInt8('\n') && last_byte > comma
            last_byte -= 1
        end
    else
        last(name) < length(buf) && buf[last(name)+1] == UInt8(')') && return nothing
        first_byte, last_byte = last(items[i-1]) + 1, last(name)
        while first_byte < first(name) && buf[first_byte] == UInt8(')'); first_byte += 1; end
        separator = view(buf, first_byte:first(name)-1)
        count(==(UInt8(',')), separator) == 1 || return nothing
        all(b -> b == UInt8(',') || b == UInt8('\n') || b == UInt8('\r') || isblank(b),
            separator) || return nothing
    end
    return Range(;
        start = offset_to_xy(fi, first_byte),
        var"end" = offset_to_xy(fi, last_byte + 1))
end

# The byte range of the name `name_st`, including the `var"` and `"` around it if any
function name_byte_range(fi::FileInfo, name_st::SyntaxTree)
    fb, lb = JS.first_byte(name_st), JS.last_byte(name_st)
    buf = fi.parsed_stream.textbuf
    if fb > 4 && lb < length(buf) && view(buf, fb-4:fb-1) == b"var\"" && buf[lb+1] == UInt8('"')
        return fb-4:lb+1
    end
    return fb:lb
end

# This analysis reports `binding/undef/import` for the names that `import`/`using`
# statements import from a module where they are undeclared, i.e. where Julia warns when
# it runs such a statement. The uses of the name throw an `UndefVarError`, which
# `binding/undef/global` reports. As with `binding/undef/export`, the candidates are
# dropped later when the analysis unit defines the names, and a statement nested in another
# expression is reported only when full analysis has run it, i.e. made the name an explicit
# import of the binding.
function collect_undef_import_candidates!(
        candidates::Vector{UndefGlobalCandidate}, fi::FileInfo, st0::SyntaxTree,
        context_module::Module, world::UInt, analyzer::Union{Nothing,LSAnalyzer},
        postprocessor::LSPostProcessor
    )
    nested = JS.head(st0) ∉ (:import, :using)
    traverse(st0) do st0′
        kind = JS.head(st0′)
        if kind === :quote || kind === :module
            return traversal_no_recurse
        end
        kind === :import || kind === :using || return nothing
        foreach_imported_name(st0′, context_module, world) do name_st, local_st, mod, i
            name = @something get_name_val(name_st) return
            local_name = @something get_name_val(local_st) return
            if nested
                is_explicit_import_of(context_module, local_name, mod, name, world) || return
            end
            owner = @something undeclared_global_owner(mod, name, world, analyzer) return
            message = postprocessor("`$(mod).$(name)` is imported but not defined")
            delete_range = list_item_delete_range(fi, st0′, import_item_byte_ranges(fi, st0′), i, nested)
            data = delete_range === nothing ? nothing : DeleteRangeData(:undef_import, delete_range)
            push!(candidates, UndefGlobalCandidate(
                BINDING_UNDEF_IMPORT_CODE, mod, name, owner, jsobj_to_range(name_st, fi),
                message, data))
        end
        return traversal_no_recurse
    end
    return candidates
end

# The binding that the global `mod.name` resolves to in `world` when it is undeclared there,
# as Julia checks when importing it, unless full analysis knows it; `nothing` otherwise
function undeclared_global_owner(
        mod::Module, name::String, world::UInt, analyzer::Union{Nothing,LSAnalyzer}
    )
    (owner, bpart) = leaf_binding(convert(Core.Binding, GlobalRef(mod, Symbol(name))), world)
    Base.is_some_guard(Base.binding_kind(bpart)) || return nothing
    if analyzer !== nothing && haskey(JET.AnalyzerState(analyzer).binding_states, bpart)
        return nothing
    end
    return owner.globalref
end

# The byte ranges of the items that the `import`/`using` statement `st0` lists, i.e. the
# names after `:` or the paths without it, from their first name to their last name or alias
function import_item_byte_ranges(fi::FileInfo, st0::SyntaxTree)
    is_colon = JS.numchildren(st0) == 1 && JS.head(st0[1]) === :(:)
    items = is_colon ? st0[1] : st0
    ranges = UnitRange{Int}[]
    for k = (is_colon ? 2 : 1):JS.numchildren(items)
        item = items[k]
        path = JS.head(item) === :as ? item[1] : item
        first_st = JS.head(path) === :. ? path[1] : path
        last_st = JS.head(item) === :as ? item[2] :
            JS.head(path) === :. ? path[JS.numchildren(path)] : path
        push!(ranges, first(name_byte_range(fi, first_st)):last(name_byte_range(fi, last_st)))
    end
    return ranges
end

# Whether `context_module` binds `local_name` as an explicit import of `mod.name` in `world`
function is_explicit_import_of(
        context_module::Module, local_name::String, mod::Module, name::String, world::UInt
    )
    bpart = Base.lookup_binding_partition(world, GlobalRef(context_module, Symbol(local_name)))
    Base.is_some_explicit_imported(Base.binding_kind(bpart)) || return false
    return Base.partition_restriction(bpart) === convert(Core.Binding, GlobalRef(mod, Symbol(name)))
end

function leaf_binding(b::Core.Binding, world::UInt)
    partition = Base.lookup_binding_partition(world, b)
    @static if isdefinedglobal(CC, :LeafAccess)
        leaf = CC.walk_binding_partition(b, partition, world, #=write=#false).second
        return leaf.binding => leaf.partition
    else
        return CC.walk_binding_partition(b, partition, world).second
    end
end

# Byte ranges of the test expressions of `@test_throws`, which the stub evaluates in a `try`
# block starting with a call to `JET.enter_test_exception`. As in full analysis, errors are
# not reported in them, since they are expected to throw, e.g.
# `@test_throws UndefVarError x`.
function test_exception_ranges(st3::SyntaxTree)
    ranges = UnitRange{Int}[]
    traverse(st3) do node
        JS.head(node) === :block && JS.numchildren(node) ≥ 1 || return nothing
        is_enter_test_exception(node[1]) || return nothing
        for i in 2:JS.numchildren(node)
            push!(ranges, JS.byte_range(last(BS.flattened_provenance(node[i]))))
        end
        return nothing
    end
    return ranges
end

is_enter_test_exception(st::SyntaxTree) =
    JS.head(st) === :call && JS.numchildren(st) == 1 && JS.head(st[1]) === :value &&
    st[1].value === JET.enter_test_exception

# Cross-file phase: emit a `Diagnostic` for each candidate whose name isn't defined
# elsewhere in the analysis unit. Pure Set lookup — no re-lowering.
function emit_undef_global_diagnostics!(
        diagnostics::Vector{Diagnostic}, candidates::Vector{UndefGlobalCandidate},
        mod_def_used_names::Dict{Module,DefUsedNames},
    )
    function is_defined(mod::Module, name::String)
        def_used_names = get(mod_def_used_names, mod, nothing)
        return def_used_names !== nothing && name in def_used_names.def
    end
    for c in candidates
        is_defined(c.bmod, c.name) && continue
        is_defined(c.owner.mod, String(c.owner.name)) && continue
        push!(diagnostics, Diagnostic(;
            range = c.range,
            severity = DiagnosticSeverity.Warning,
            message = c.message,
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = c.code,
            codeDescription = diagnostic_code_description(c.code),
            data = c.data))
    end
end

# This analysis reports `binding/unused/global` for the globals that a package defines but
# never uses, i.e. those whose references within the analysis unit are only definitions.
# Like `binding/undef/global`, the per-file phase collects the definition sites, and
# the cross-file phase reports those whose names the unit does not use. `export`/`public`
# count as uses, and so do the names that full analysis made public, e.g. with
# `@eval export $name`. Explicitly imported bindings, which a definition extends rather
# than defines, are not reported, and neither are the definitions in the macro arguments
# that occurrence analysis resolves only approximately, which the macros may turn into
# anything, e.g. the field declarations `x::Int = 1` of a DSL, nor those that
# `excluded_definition_ranges` covers.
function collect_unused_global_candidates!(
        candidates::Vector{UnusedGlobalCandidate}, fi::FileInfo, st0::SyntaxTree,
        binding_occurrences::BindingOccurrencesResult, context_module::Module, world::UInt
    )
    excluded = nothing
    textbuf = fi.parsed_stream.textbuf
    for (binfo_key, occurrences) in binding_occurrences
        binfo_key.kind === :global || continue
        mod = @something binfo_key.mod continue
        name = binfo_key.name
        (startswith(name, '#') || startswith(name, "@#")) && continue
        name == "__init__" && continue
        def_trees = Dict{UnitRange{Int},CachedSyntaxTree}()
        method_def_trees = Dict{UnitRange{Int},CachedSyntaxTree}()
        decl_trees = Dict{UnitRange{Int},CachedSyntaxTree}()
        for occ in occurrences
            if occ.kind === :def
                trees = def_trees
            elseif occ.kind === :method_def
                trees = method_def_trees
            elseif occ.kind === :decl
                trees = decl_trees
            else
                continue
            end
            occ.approximate && continue
            byte_range = JS.byte_range(occ.tree)
            checkbounds(Bool, textbuf, byte_range) || continue
            excluded = @something excluded excluded_definition_ranges(
                context_module, world, st0)
            any(r -> byte_range ⊆ r, excluded) && continue
            trees[byte_range] = occ.tree
        end
        # a definition also declares the binding at its name, so this leaves the declarations
        # without a definition, e.g. `function f end` and `global x`
        foreach(byte_range -> delete!(decl_trees, byte_range), keys(def_trees))
        foreach(byte_range -> delete!(decl_trees, byte_range), keys(method_def_trees))
        # the constructors of a type are reported with the type
        isempty(def_trees) && (def_trees = method_def_trees)
        merge!(def_trees, decl_trees)
        isempty(def_trees) && continue
        sym = Symbol(name)
        Base.invoke_in_world(world, Base.ispublic, mod, sym)::Bool && continue
        bpart = Base.lookup_binding_partition(world, GlobalRef(mod, sym))
        Base.is_some_imported(Base.binding_kind(bpart)) && continue
        for byte_range in sort!(collect(keys(def_trees)); by = first)
            push!(candidates, UnusedGlobalCandidate(
                mod, name, jsobj_to_range(def_trees[byte_range], fi)))
        end
    end
    return candidates
end

# The byte ranges of `st0` whose definitions are not reported: quoted code, which may not be
# evaluated as written, e.g. `:(f(x) = x)` passed to `Meta.lower`, and the entry points
# called from outside the package, i.e. `main` of `(@main)(args) = ...` and the functions
# defined with `Base.@ccallable`
function excluded_definition_ranges(context_module::Module, world::UInt, st0::SyntaxTree)
    ranges = UnitRange{Int}[]
    traverse(st0) do node
        head = JS.head(node)
        if head === :macrocall
            (is_mainfunc0(node) ||
             is_macrocall_binding0(context_module, world, node, Base, Symbol("@ccallable"))) ||
                return nothing
        elseif !(head === :quote || head === :inert)
            return nothing
        end
        push!(ranges, JS.byte_range(node))
        return traversal_no_recurse
    end
    return ranges
end

# Usages outside the analysis unit, e.g. in tests, are not visible, so only the complete
# unit of a package is reported.
function reports_unused_globals(server::Server, uri::URI, search_uris::Set{URI})
    state = server.state
    analysis_info = get_analysis_info(state.analysis_manager, canonical_cache_uri(state, uri))
    analysis_info isa AnalysisResult || return false
    entry = analysis_info.entry
    if entry isa PackageSourceAnalysisEntry
        analysis_info.complete || return false
    elseif !(entry isa NewAnalysisEntry)
        return false
    end
    return all(search_uri::URI -> has_analyzed_context(state, search_uri), search_uris)
end

function emit_unused_global_diagnostics!(
        diagnostics::Vector{Diagnostic}, candidates::Vector{UnusedGlobalCandidate},
        mod_def_used_names::Dict{Module,DefUsedNames},
    )
    for c in candidates
        def_used_names = get(mod_def_used_names, c.mod, nothing)
        if def_used_names !== nothing
            c.name in def_used_names.used && continue
            c.name in def_used_names.imported && continue
        end
        # a qualified use in an unresolved statement may refer to a global of another module
        any(names::DefUsedNames -> c.name in names.unresolved, values(mod_def_used_names)) &&
            continue
        push!(diagnostics, Diagnostic(;
            range = c.range,
            severity = DiagnosticSeverity.Information,
            message = "Unused global binding `$(c.name)`",
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = BINDING_UNUSED_GLOBAL_CODE,
            codeDescription = diagnostic_code_description(BINDING_UNUSED_GLOBAL_CODE),
            tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary]))
    end
    return diagnostics
end

# This analysis reports `deprecation/binding` for accesses to bindings deprecated by
# `Base.deprecate` (e.g. through `@deprecate_binding`), both by name and as `Mod.name`.
# As with Julia's deprecation warning, a binding accessed through an explicit import is
# reported at the import instead, by `analyze_deprecated_bindings0!`. The analysis also
# reports `deprecation/method` for uses of functions whose methods are all
# deprecated by `@deprecate`, at the uses even through an explicit import, since Julia warns
# when they are called.
function analyze_deprecated_bindings!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, ctx3::JL.VariableAnalysisContext,
        st3::SyntaxTree, binding_occurrences::Dict{JL.BindingInfo,Set{BindingOccurrence}},
        world::UInt, postprocessor::LSPostProcessor, cache::DeprecatedBindingCache
    )
    reported = Set{Range}()
    for (binfo, occurrences) in binding_occurrences
        binfo.kind === :global || continue
        bmod = @something binfo.mod continue
        all(o -> o.kind === :use, occurrences) || continue
        (code, message) = @something deprecated_use(cache, bmod, Symbol(binfo.name), world, postprocessor) continue
        for occ in occurrences
            report_deprecated_use!(diagnostics, reported, fi, occ.tree, code, message)
        end
    end
    traverse(st3) do st
        is_getproperty_call3(st) || return nothing
        mod = @something resolve_lowered_module(ctx3, st[2], world) return nothing
        (code, message) = @something deprecated_use(cache, mod, Symbol(name_val(st[3])), world, postprocessor) return nothing
        report_deprecated_use!(diagnostics, reported, fi, st[3], code, message)
        return nothing
    end
    return diagnostics
end

# The code and message of the diagnostic for a use of the global `mod.name`, or `nothing`
function deprecated_use(
        cache::DeprecatedBindingCache, mod::Module, name::Symbol, world::UInt,
        postprocessor::LSPostProcessor
    )
    deprecated = find_deprecated_global!(cache, mod, name, world)
    if deprecated !== nothing
        message = deprecated_binding_message(deprecated, world, postprocessor)
        return DEPRECATION_BINDING_CODE, message
    end
    message = @something find_deprecated_function!(cache, mod, name, world) return nothing
    return DEPRECATION_METHOD_CODE, postprocessor(message)
end

function is_deprecated_global!(
        cache::DeprecatedBindingCache, mod::Module, name::Symbol, world::UInt
    )
    return find_deprecated_global!(cache, mod, name, world) !== nothing ||
        find_deprecated_function!(cache, mod, name, world) !== nothing
end

# The worlds kept in a `DeprecatedBindingCache`. Contexts without an analysis use the latest
# world, so the cache would otherwise grow with every world while no analysis completes.
const DEPRECATED_BINDING_CACHE_MAX_WORLDS = 8

function find_deprecated_global!(
        cache::DeprecatedBindingCache, mod::Module, name::Symbol, world::UInt
    )
    return cached_deprecation!(wc -> wc.bindings, cache, (mod, name), world) do
        find_deprecated_global(mod, name, world)
    end
end

function find_deprecated_function!(
        cache::DeprecatedBindingCache, mod::Module, name::Symbol, world::UInt
    )
    return cached_deprecation!(wc -> wc.functions, cache, (mod, name), world) do
        find_deprecated_function(mod, name, world)
    end
end

function cached_deprecation!(
        compute, entries, cache::DeprecatedBindingCache, key::Tuple{Module,Symbol},
        world::UInt
    )
    cached = @lock cache.lock begin
        world_cache = get(cache.worlds, world, nothing)
        world_cache === nothing ? missing : get(entries(world_cache), key, missing)
    end
    cached === missing || return cached
    deprecation = compute()
    @lock cache.lock begin
        world_cache = get(cache.worlds, world, nothing)
        if world_cache === nothing
            if length(cache.worlds) ≥ DEPRECATED_BINDING_CACHE_MAX_WORLDS
                delete!(cache.worlds, minimum(keys(cache.worlds)))
            end
            world_cache = cache.worlds[world] = DeprecatedBindingWorldCache()
        end
        entries(world_cache)[key] = deprecation
    end
    return deprecation
end

function clear_deprecated_binding_cache!(state::ServerState)
    cache = state.deprecated_binding_cache
    @lock cache.lock empty!(cache.worlds)
    return nothing
end

# The deprecated binding that the global `mod.name` resolves to in `world`, or `nothing`
function find_deprecated_global(mod::Module, name::Symbol, world::UInt)
    Base.invoke_in_world(world, isdefinedglobal, mod, name)::Bool || return nothing
    return find_deprecated_binding(convert(Core.Binding, GlobalRef(mod, name)), world)
end

# The deprecated binding that `b` resolves to in `world`, or `nothing`. As with Julia's
# deprecation warning, the resolution is not followed through an explicit import, whose
# deprecation is reported at the import instead.
function find_deprecated_binding(b::Core.Binding, world::UInt)
    deprecated = visited = nothing
    while true
        bpart = Base.lookup_binding_partition(world, b)
        if bpart.kind & Base.PARTITION_FLAG_DEPRECATED ≠ 0
            deprecated = b
        end
        kind = Base.binding_kind(bpart)
        if kind == Base.PARTITION_KIND_IMPLICIT_GLOBAL
            b = Base.partition_restriction(bpart)::Core.Binding
        elseif kind == Base.PARTITION_KIND_IMPLICIT_CONST
            # Since Julia 1.14 `bpart` carries the deprecation of its source as well, so the
            # source only needs to be found for the message of a deprecated binding
            @static if isdefinedglobal(Base, :PARTITION_FLAG_IMPLICITLY_DEPRECATED)
                bpart.kind & Base.PARTITION_FLAG_DEPRECATED == 0 && return deprecated
            end
            visited = @something visited Core.Binding[]
            push!(visited, b)
            b = @something implicit_const_source(b, bpart, world, visited) return deprecated
        else
            return deprecated
        end
    end
end

# The message of the deprecation of the function bound to the global `mod.name` in `world`
# when all of its methods are defined by `@deprecate`, or `nothing`
function find_deprecated_function(mod::Module, name::Symbol, world::UInt)
    Base.invoke_in_world(world, isdefinedglobal, mod, name)::Bool || return nothing
    f = global_const_value(convert(Core.Binding, GlobalRef(mod, name)), world)
    f isa Function || return nothing
    return deprecated_function_message(f, world)
end

# Reports the deprecated bindings that `st0` refers to through syntax that lowering does not
# leave: `import`/`using` statements and macro names. Quoted code is not executed, and thus
# skipped.
function analyze_deprecated_bindings0!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree,
        context_module::Module, world::UInt, postprocessor::LSPostProcessor,
        cache::DeprecatedBindingCache
    )
    traverse(st0) do st0′
        kind = JS.head(st0′)
        if kind === :quote
            return traversal_no_recurse
        elseif kind === :import || kind === :using
            analyze_deprecated_import!(diagnostics, fi, st0′, context_module, world,
                postprocessor, cache)
            return traversal_no_recurse
        elseif (kind === :macrocall && JS.numchildren(st0′) ≥ 1 &&
                !is_synthesized_macro_name(st0′[1]))
            analyze_deprecated_macro_name!(diagnostics, fi, st0′[1], context_module, world,
                postprocessor, cache)
        end
        return nothing
    end
    return diagnostics
end

# Reports both the names that the `import`/`using` statement `st0` imports and the modules
# on its paths. The statement is checked against the modules its paths resolve to in
# `world`, rather than against the bindings it introduced, since a name imported by multiple
# statements keeps the binding of the first one.
function analyze_deprecated_import!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree,
        context_module::Module, world::UInt, postprocessor::LSPostProcessor,
        cache::DeprecatedBindingCache
    )
    foreach_import_reference(st0, context_module, world) do name_st, mod
        report_deprecated_global!(diagnostics, fi, name_st, mod, world, postprocessor, cache)
    end
    return diagnostics
end

# Calls `callback(name_st, mod)` for each name `name_st` in the `import`/`using` statement
# `st0` that refers to a binding in the module `mod`, i.e. the names it imports and the
# modules on its paths, with the paths resolved in `world`
function foreach_import_reference(
        callback, st0::SyntaxTree, context_module::Module, world::UInt
    )
    local_names = import_local_names(st0)
    if JS.numchildren(st0) == 1 && JS.head(st0[1]) === :(:)
        colon = st0[1]
        mod = @something resolve_import_path(callback, colon[1], context_module,
            local_names, world) return nothing
        for i = 2:JS.numchildren(colon)
            item = colon[i]
            path = JS.head(item) === :as ? item[1] : item
            name_st = @something get_local_import_identifier(path) continue
            callback(name_st, mod)
        end
    else
        for i = 1:JS.numchildren(st0)
            item = st0[i]
            path = JS.head(item) === :as ? item[1] : item
            resolve_import_path(callback, path, context_module, local_names, world)
        end
    end
    return nothing
end

# Calls `callback(name_st, local_st, mod, i)` for each name `name_st` that the `i`-th item of
# the `import`/`using` statement `st0` imports from the module `mod` and binds as
# `local_st`, with the paths resolved in `world`. The last name of a path without `:` is
# imported only by `import`, since `using` requires it to name a module.
function foreach_imported_name(
        callback, st0::SyntaxTree, context_module::Module, world::UInt
    )
    local_names = import_local_names(st0)
    if JS.numchildren(st0) == 1 && JS.head(st0[1]) === :(:)
        colon = st0[1]
        mod = @something resolve_import_path(Returns(nothing), colon[1], context_module,
            local_names, world) return nothing
        for i = 2:JS.numchildren(colon)
            item = colon[i]
            path = JS.head(item) === :as ? item[1] : item
            # e.g. `Tokens` in `Tokenize` for `using CSTParser: Tokenize.Tokens`
            (name_st, item_mod) = @something resolve_import_item(path, mod, world) continue
            local_st = @something get_local_import_identifier(item) continue
            callback(name_st, local_st, item_mod, i - 1)
        end
    elseif JS.head(st0) === :import
        for i = 1:JS.numchildren(st0)
            item = st0[i]
            path = JS.head(item) === :as ? item[1] : item
            JS.head(path) === :. && JS.numchildren(path) ≥ 1 || continue
            name_st = path[JS.numchildren(path)]
            local_st = @something get_local_import_identifier(item) continue
            resolve_import_path(path, context_module, local_names, world) do id, mod
                id === name_st && callback(name_st, local_st, mod, i)
            end
        end
    end
    return nothing
end

# The last name of the path `path` of an item after `:` in an `import`/`using` statement,
# together with the module it is looked up in, where the path starts from `mod`
function resolve_import_item(path::SyntaxTree, mod::Module, world::UInt)
    JS.head(path) === :identifier && return path, mod
    JS.head(path) === :. || return nothing
    n = JS.numchildren(path)
    n ≥ 1 || return nothing
    for j = 1:n-1
        id = path[j]
        JS.head(id) === :identifier || return nothing
        mod = @something global_module(mod, Symbol(name_val(id)), world) return nothing
    end
    name_st = path[n]
    return JS.head(name_st) === :identifier ? (name_st, mod) : nothing
end

# The names that the `import`/`using` statement `st0` binds in the importing module
function import_local_names(st0::SyntaxTree)
    names = Symbol[]
    is_colon = JS.numchildren(st0) == 1 && JS.head(st0[1]) === :(:)
    items = is_colon ? st0[1] : st0
    for i = (is_colon ? 2 : 1):JS.numchildren(items)
        id = @something get_local_import_identifier(items[i]) continue
        push!(names, Symbol(name_val(id)))
    end
    return names
end

# Resolve the module path `path` of an `import`/`using` statement in `world`, calling
# `callback(id, mod)` for each name `id` it looks up in a module `mod`, or return `nothing`
# if it cannot be resolved.
function resolve_import_path(
        @specialize(callback), path::SyntaxTree, context_module::Module,
        local_names::Vector{Symbol}, world::UInt
    )
    JS.head(path) === :. || return nothing
    mod = nothing
    for i = 1:JS.numchildren(path)
        id = path[i]
        JS.head(id) === :identifier || return nothing
        name = name_val(id)
        if name == "."
            mod = mod === nothing ? context_module : parentmodule(mod)
        elseif mod === nothing
            # the root of an absolute path names a package rather than a binding
            mod = @something resolve_import_root(context_module, Symbol(name), local_names,
                world) return nothing
        else
            callback(id, mod)
            mod = @something global_module(mod, Symbol(name), world) return nothing
        end
    end
    return mod
end

# The root module that an absolute path starting with `name` refers to. The importing
# module does not bind it after e.g. `using Foo: x`, so the root is also looked up from the
# modules that the bindings introduced by the statement were imported from. `Base.require`
# and `Base.loaded_modules` are not used, since they take the lock held during package
# loading.
function resolve_import_root(
        context_module::Module, name::Symbol, local_names::Vector{Symbol}, world::UInt
    )
    mod = global_module(context_module, name, world)
    # `Base` is a root module, although its parent module is `Main`
    mod !== nothing && Base.is_root_module(mod) && return mod
    for local_name in local_names
        bpart = Base.lookup_binding_partition(world, GlobalRef(context_module, local_name))
        kind = Base.binding_kind(bpart)
        imported = if Base.is_some_explicit_imported(kind)
            (Base.partition_restriction(bpart)::Core.Binding).globalref.mod
        elseif Base.is_defined_const_binding(kind)
            Base.partition_restriction(bpart)
        else
            continue
        end
        imported isa Module || continue
        root = Base.moduleroot(imported)
        nameof(root) === name && return root
    end
    return nothing
end

# Reports the macro name `st0` of a macro call, and the modules it is qualified with, as in
# `Mod.@name`
function analyze_deprecated_macro_name!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree,
        context_module::Module, world::UInt, postprocessor::LSPostProcessor,
        cache::DeprecatedBindingCache
    )
    if JS.head(st0) === :identifier
        mod, name_st = context_module, st0
    elseif JS.head(st0) === :. && JS.numchildren(st0) == 2
        mod = @something resolve_macro_prefix!(diagnostics, fi, st0[1], context_module, world,
            postprocessor, cache) return diagnostics
        name_st = @something inert_identifier(st0[2]) return diagnostics
    else
        return diagnostics
    end
    return report_deprecated_global!(diagnostics, fi, name_st, mod, world, postprocessor, cache)
end

# Resolve the module that the prefix `st0` of a qualified macro name refers to, reporting the
# deprecated bindings it goes through
function resolve_macro_prefix!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree,
        context_module::Module, world::UInt, postprocessor::LSPostProcessor,
        cache::DeprecatedBindingCache
    )
    if JS.head(st0) === :identifier
        mod, name_st = context_module, st0
    elseif JS.head(st0) === :. && JS.numchildren(st0) == 2
        mod = @something resolve_macro_prefix!(diagnostics, fi, st0[1], context_module, world,
            postprocessor, cache) return nothing
        name_st = @something inert_identifier(st0[2]) return nothing
    else
        return nothing
    end
    report_deprecated_global!(diagnostics, fi, name_st, mod, world, postprocessor, cache)
    return global_module(mod, Symbol(name_val(name_st)), world)
end

# The names after `.` in qualified macro names are wrapped in `:inert`
function inert_identifier(st0::SyntaxTree)
    if JS.head(st0) === :inert && JS.numchildren(st0) == 1
        st0 = st0[1]
    end
    return JS.head(st0) === :identifier ? st0 : nothing
end

function report_deprecated_global!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, name_st::SyntaxTree, mod::Module,
        world::UInt, postprocessor::LSPostProcessor, cache::DeprecatedBindingCache
    )
    deprecated = @something find_deprecated_global!(cache, mod, Symbol(name_val(name_st)),
        world) return diagnostics
    message = deprecated_binding_message(deprecated, world, postprocessor)
    range = jsobj_to_range(name_st, fi)
    return push!(diagnostics,
        deprecation_diagnostic(range, DEPRECATION_BINDING_CODE, message))
end

# The partition of a constant implicitly imported through `using` holds only the constant,
# and up to Julia 1.13 not its deprecation either, so find the binding it was imported from
# among the exports of the used modules. `Base.binding_module` is not used for this, since
# it follows explicit imports of the exporting module as well. The exports in `visited` are
# skipped, since modules that re-export each other's implicit imports form a cycle.
function implicit_const_source(
        b::Core.Binding, bpart::Core.BindingPartition, world::UInt,
        visited::Vector{Core.Binding}
    )
    (; mod, name) = b.globalref
    val = Base.partition_restriction(bpart)
    source = nothing
    for used in @ccall(jl_module_usings(mod::Any)::Any)::Vector{Any}
        Base.invoke_in_world(world, Base.isexported, used, name)::Bool || continue
        exported = convert(Core.Binding, GlobalRef(used, name))
        exported in visited && continue
        global_const_value(exported, world) === val || continue
        # As in Julia's implicit import resolution, a deprecated export loses to the others
        exported_bpart = Base.lookup_binding_partition(world, exported)
        exported_bpart.kind & Base.PARTITION_FLAG_DEPRECATED == 0 && return exported
        source = exported
    end
    return source
end

function deprecated_binding_message(
        b::Core.Binding, world::UInt, postprocessor::LSPostProcessor
    )
    (; mod, name) = b.globalref
    message = "`$mod.$name` is deprecated"
    # `@deprecate_binding` defines the rest of the message of Julia's deprecation warning
    depmsg_name = Symbol("_dep_message_", name)
    if Base.invoke_in_world(world, isdefinedglobal, mod, depmsg_name)::Bool
        depmsg = Base.invoke_in_world(world, getglobal, mod, depmsg_name)
        depmsg isa String && (message *= depmsg)
    end
    return postprocessor(message)
end

function report_deprecated_use!(
        diagnostics::Vector{Diagnostic}, reported::Set{Range}, fi::FileInfo,
        st::SyntaxTree, code::String, message::String
    )
    provs = BS.flattened_provenance(st)
    is_from_user_ast(provs) || return diagnostics
    range = jsobj_to_range(last(provs), fi)
    range in reported && return diagnostics
    push!(reported, range)
    return push!(diagnostics, deprecation_diagnostic(range, code, message))
end

deprecation_diagnostic(range::Range, code::String, message::String) = Diagnostic(;
    range,
    severity = DiagnosticSeverity.Information,
    message,
    source = DIAGNOSTIC_SOURCE_LIVE,
    code,
    codeDescription = diagnostic_code_description(code),
    tags = DiagnosticTag.Ty[DiagnosticTag.Deprecated])

# This analysis reports `binding/undef/local` on a change basis, based on
# `analyze_all_lambdas`, which analyzes local binding definedness with the event
# based binding assignment reachability analysis.
# Severity levels (encoded in each entry of `UndefInfo.undef_uses`):
# - Warning: `true => tree` → strict undef (guaranteed UndefVarError on some path)
# - Information: `false => tree` → maybe undef (possible UndefVarError)
function analyze_undefined_local_bindings!(
        diagnostics::Vector{Diagnostic}, uri::URI, fi::FileInfo,
        undef_info::Dict{JL.BindingInfo, UndefInfo},
        reported::Set{LoweringDiagnosticKey}
    )
    for (binfo, uinfo) in undef_info
        binfo.kind === :local || continue # defensive check (already filtered in analyze_undef)
        binfo.is_read || continue # optimization: skip expensive checks below if not read
        binfo.is_internal && continue
        startswith(binfo.name, '#') && continue
        isempty(uinfo.undef_uses) && continue
        # Compute relatedInformation once per variable (shared across all undef uses)
        relatedInformation = DiagnosticRelatedInformation[]
        for def_tree in uinfo.defs
            def_provs = BS.flattened_provenance(def_tree)
            isempty(def_provs) && continue
            innermost = last(def_provs)
            uri2filename(uri) == JS.filename(innermost) || continue
            def_range = jsobj_to_range(innermost, fi)
            push!(relatedInformation, DiagnosticRelatedInformation(;
                location = Location(uri, def_range),
                message = "`$(binfo.name)` is defined here"))
        end
        related = @somereal relatedInformation Some(nothing)
        for (is_strict_undef, undef_use_tree) in uinfo.undef_uses
            provs = BS.flattened_provenance(undef_use_tree)
            is_from_user_ast(provs) || continue
            range = jsobj_to_range(last(provs), fi)
            key = LoweringDiagnosticKey(range, binfo.kind, binfo.name)
            key in reported ? continue : push!(reported, key)
            push!(diagnostics, Diagnostic(;
                range,
                severity = is_strict_undef ?
                    DiagnosticSeverity.Warning :
                    DiagnosticSeverity.Information,
                message = is_strict_undef ?
                    "Variable `$(binfo.name)` is used before it is defined" :
                    "Variable `$(binfo.name)` may be used before it is defined",
                source = DIAGNOSTIC_SOURCE_LIVE,
                code = BINDING_UNDEF_LOCAL_CODE,
                codeDescription = diagnostic_code_description(
                    BINDING_UNDEF_LOCAL_CODE),
                relatedInformation = related))
        end
    end
end

# - `is_only_write`: whether `assignment` is the only write to `bn`; otherwise deleting
#   `bn::T = v` or `local bn = v` deletes the declaration that the other writes rely on
# - `rename_ranges`: the ranges where renaming `bn` renames all of its writes; none for a
#   binding that is deleted rather than renamed (see `binding_list_deletion`)
function compute_unused_variable_data(
        st0::SyntaxTree, prov::SyntaxTree, assignment::Union{Nothing,SyntaxTree},
        fi::FileInfo, bn::String, tail_kind::Symbol;
        is_typed::Bool = false, is_only_write::Bool = false,
        rename_ranges::Union{Nothing,Vector{Range}} = nothing
    )
    kind, binding_delete_range = binding_list_deletion(st0, prov, assignment, fi, is_only_write)
    if kind === :property || kind === :let
        return UnusedVariableData(
            kind === :property, nothing, nothing, nothing, nothing, Range[], is_typed,
            binding_delete_range)
    elseif kind === :statement
        rename_ranges = Range[]
    end
    if assignment === nothing || JS.numchildren(assignment) < 2
        rename_ranges === nothing && return nothing
        return UnusedVariableData(
            false, nothing, nothing, nothing, nothing, rename_ranges, is_typed, nothing)
    end

    lhs = assignment[1]

    # Check for destructuring patterns (tuple unpacking)
    if JS.head(lhs) === :tuple && kind !== :statement
        return UnusedVariableData(
            true, nothing, nothing, nothing, nothing, rename_ranges, is_typed, nothing)
    end

    statement = assignment_statement(st0, assignment)
    can_delete = is_only_write || (JS.head(lhs) !== :(::) && statement === assignment)
    # Deleting the statement would change the implicit return value, or leave the expression
    # using its value broken, e.g. `y = ` of `y = x = v`
    assignment_range = can_delete && tail_kind !== :simple && is_block_statement(st0, statement) ?
        jsobj_to_range(statement, fi) : nothing
    # lhs_eq_range: from LHS start to actual RHS start in source (exclusive).
    # We scan forward from after the LHS to find the `=` sign and any
    # following whitespace.  This is needed because some nodes (e.g. character
    # literals) have a byte range that excludes delimiters, so
    # `first_byte(rhs)` may point past the opening delimiter.
    lhs_eq_range = nothing
    if can_delete && JS.head(assignment) === :(=)
        textbuf = fi.parsed_stream.textbuf
        eq_byte = findnext(==(UInt8('=')), textbuf, JS.last_byte(lhs) + 1)
        if eq_byte !== nothing
            rhs_byte = eq_byte + 1
            while rhs_byte ≤ length(textbuf) && textbuf[rhs_byte] in (UInt8(' '), UInt8('\t'))
                rhs_byte += 1
            end
            lhs_start = offset_to_xy(fi,
                JS.first_byte(statement === assignment ? lhs : statement))
            lhs_eq_range = Range(; start=lhs_start, var"end"=offset_to_xy(fi, rhs_byte))
        end
    end
    return_insert_position, return_insert_text = return_insert_data(
        statement, fi, bn, explicit_return_kind(assignment, tail_kind, is_typed))
    return UnusedVariableData(
        false, assignment_range, lhs_eq_range, return_insert_position, return_insert_text,
        rename_ranges, is_typed, nothing)
end

# A field of `(; x, y)` names the property it reads, and a binding of `let` exists only for
# its block, so an unused one is deleted rather than renamed. Returns `:property` or `:let`
# for such a binding along with the range that deletes it, if any, or `:statement` for the
# only field of `(; x) = v`, which is deleted along with the assignment. It is deleted only
# if `is_only_write`: the other writes may rely on it to declare the binding, e.g. for
# `let x = 1` and `for (; x, y) in rows`, or to assign it outside of a nested scope, e.g. for
# `(; x, y) = row` followed by `x` assigned in `try`.
function binding_list_deletion(
        st0::SyntaxTree, prov::SyntaxTree, assignment::Union{Nothing,SyntaxTree},
        fi::FileInfo, is_only_write::Bool
    )
    ancestors = byte_ancestors(st0, JS.byte_range(prov))
    n = length(ancestors)
    i = declaration_index(ancestors)
    is_property = is_property_field(ancestors, i)
    if is_property
        fields = ancestors[i+1]
        if JS.numchildren(fields) ≥ 2
            is_only_write || return :property, nothing
            return :property, binding_list_item_delete_range(fi, fields, ancestors[i])
        end
        i += 2
    end
    j = i
    if j < n && JS.head(ancestors[j+1]) === :(=) &&
            same_syntax_range(ancestors[j+1][1], ancestors[j])
        j += 1
    end
    if j < n && is_let_bindings(ancestors, j)
        is_only_write || return :let, nothing
        return :let, binding_list_item_delete_range(fi, ancestors[j+1], ancestors[j])
    elseif j+1 < n && JS.head(ancestors[j+1]) === :block && is_let_bindings(ancestors, j+1)
        is_only_write || return :let, nothing
        return :let, binding_list_item_delete_range(fi, ancestors[j+1], ancestors[j])
    end
    is_property || return :none, nothing
    if is_only_write && assignment !== nothing &&
            JS.numchildren(assignment) ≥ 1 && same_syntax_range(assignment[1], ancestors[i])
        return :statement, nothing
    end
    return :property, nothing
end

# The index in `ancestors`, the ancestors of a binding `x`, of `x::T` that declares it, or of
# `x` itself
function declaration_index(ancestors::SyntaxList)
    if length(ancestors) ≥ 2 && JS.head(ancestors[2]) === :(::) &&
            same_syntax_range(ancestors[2][1], ancestors[1])
        return 2
    end
    return 1
end

# Whether `ancestors[i]` is `x` or `x::T` in `(; x, y)` that destructures properties
is_property_field(ancestors::SyntaxList, i::Int) =
    i+2 ≤ length(ancestors) && JS.head(ancestors[i+1]) === :parameters &&
    is_property_destructuring(ancestors, i+2)

# Whether `ancestors[i]` is `(; x, y)` that destructures properties, rather than the keyword
# arguments of `(; x, y) -> ...` or `function (; x, y) ... end`
function is_property_destructuring(ancestors::SyntaxList, i::Int)
    tuple = ancestors[i]
    JS.head(tuple) === :tuple && JS.numchildren(tuple) == 1 &&
        JS.head(tuple[1]) === :parameters || return false
    while i < length(ancestors) && JS.head(ancestors[i+1]) in (:(::), :where) &&
            same_syntax_range(ancestors[i+1][1], ancestors[i])
        i += 1
    end
    i < length(ancestors) || return true
    parent = ancestors[i+1]
    return !(JS.head(parent) in (:->, :function) && same_syntax_range(parent[1], ancestors[i]))
end

# Whether `ancestors[i]` is the bindings of `let`, i.e. the block listing them, or the only
# binding of `let x = v`, which is not listed in a block
is_let_bindings(ancestors::SyntaxList, i::Int) =
    i < length(ancestors) && JS.head(ancestors[i+1]) === :let &&
    same_syntax_range(ancestors[i+1][1], ancestors[i])

# The range that deletes `item` from the comma-separated items of `list`, i.e. the fields
# of `(; x, y)` or the bindings of `let`, along with the comma that separates it from the
# next item, or from the previous one for the last item, or `nothing` when the deletion
# would delete a comment. `list` is `let` itself for its only binding.
function binding_list_item_delete_range(fi::FileInfo, list::SyntaxTree, item::SyntaxTree)
    buf = fi.parsed_stream.textbuf
    isblank(b::UInt8) = b == UInt8(' ') || b == UInt8('\t')
    iswhitespace(b::UInt8) = isblank(b) || b == UInt8('\n') || b == UInt8('\r')
    # The node of an item may start with the whitespace before it, e.g. ` y = 2` in
    # `let x = 1, y = 2`
    function item_bytes(st::SyntaxTree)
        JS.head(st) === :identifier && return name_byte_range(fi, st)
        fb = JS.first_byte(st)
        while fb < JS.last_byte(st) && iswhitespace(buf[fb]); fb += 1; end
        return fb:JS.last_byte(st)
    end
    if JS.head(list) === :let
        n, k = 1, 1
        items = UnitRange{Int}[item_bytes(item)]
    else
        n = JS.numchildren(list)
        k = @something findfirst(m -> same_syntax_range(list[m], item), 1:n) return nothing
        items = UnitRange{Int}[item_bytes(list[m]) for m = 1:n]
    end
    buf[first(items[k])] == UInt8('#') && return nothing
    if n == 1
        first_byte, last_byte = first(items[k]), last(items[k])
        while first_byte > 1 && isblank(buf[first_byte-1]); first_byte -= 1; end
        first_byte > 3 && view(buf, first_byte-3:first_byte-1) == b"let" || return nothing
    else
        if k < n
            # e.g. deleting `x` from `let x = 1, # comment` followed by `y = 2` on the next
            # line would leave `y = 2` in the body
            buf[first(items[k+1])] == UInt8('#') && return nothing
            separator = last(items[k])+1:first(items[k+1])-1
            first_byte, last_byte = first(items[k]), first(items[k+1]) - 1
        else
            separator = last(items[k-1])+1:first(items[k])-1
            first_byte, last_byte = last(items[k-1]) + 1, last(items[k])
        end
        separator_bytes = view(buf, separator)
        count(==(UInt8(',')), separator_bytes) == 1 || return nothing
        all(b -> b == UInt8(',') || iswhitespace(b), separator_bytes) || return nothing
    end
    return Range(;
        start = offset_to_xy(fi, first_byte),
        var"end" = offset_to_xy(fi, last_byte + 1))
end

# `local x = v` declares `x` along with the assignment, so deleting the assignment deletes
# the declaration as well, unless it declares other bindings
function assignment_statement(st0::SyntaxTree, assignment::SyntaxTree)
    ancestors = byte_ancestors(st0, JS.byte_range(assignment))
    for i = 1:length(ancestors)-1
        same_syntax_range(ancestors[i], assignment) || continue
        parent = ancestors[i+1]
        if JS.head(parent) === :local && JS.numchildren(parent) == 1
            return parent
        end
        break
    end
    return assignment
end

function is_block_statement(st0::SyntaxTree, statement::SyntaxTree)
    ancestors = byte_ancestors(st0, JS.byte_range(statement))
    for i = 1:length(ancestors)-1
        same_syntax_range(ancestors[i], statement) || continue
        return JS.head(ancestors[i+1]) in (:block, :toplevel)
    end
    return false
end

# Every occurrence of an unused binding writes it, and renaming the binding at some of them
# would leave the others writing another binding. Returns the ranges of the occurrences
# along with whether renaming the others than `range` is valid: renaming a field of
# `(; x, y)` changes the property it reads.
function unused_binding_rename_ranges(
        st0::SyntaxTree, occurrences::Set{BindingOccurrence}, fi::FileInfo, range::Range
    )
    ranges = Range[range]
    renamable = true
    for occurrence in occurrences
        provs = BS.flattened_provenance(occurrence.tree)
        is_from_user_ast(provs) || continue
        prov = last(provs)
        occurrence_range = jsobj_to_range(prov, fi)
        occurrence_range in ranges && continue
        push!(ranges, occurrence_range)
        ancestors = byte_ancestors(st0, JS.byte_range(prov))
        renamable &= !is_property_field(ancestors, declaration_index(ancestors))
    end
    return sort!(ranges; by = r -> r.start), renamable
end

function analyze_captured_boxes!(
        diagnostics::Vector{Diagnostic}, uri::URI, fi::FileInfo,
        ctx4::JL.ClosureConversionCtx, st3::SyntaxTree,
        binding_occurrences::Dict{JL.BindingInfo,Set{BindingOccurrence}},
        reported::Set{LoweringDiagnosticKey}
    )
    for binfo in ctx4.bindings.info
        JL.is_boxed(binfo) || continue
        binfo.is_internal && continue
        startswith(binfo.name, '#') && continue
        is_captured_binding(binfo, ctx4) || continue
        bn = binfo.name
        provs = BS.flattened_provenance(JL.binding_ex(ctx4, binfo.id))
        is_from_user_ast(provs) || continue
        range = jsobj_to_range(last(provs), fi)
        key = LoweringDiagnosticKey(range, :boxed, bn)
        key in reported ? continue : push!(reported, key)
        code = BINDING_CAPTURED_BOX_CODE
        relatedInformation = captured_box_related_information(
            st3, binfo, ctx4, binding_occurrences, range, uri, fi)
        push!(diagnostics, Diagnostic(;
            range,
            severity = DiagnosticSeverity.Information,
            message = "`$bn` is captured and boxed",
            source = DIAGNOSTIC_SOURCE_LIVE,
            code,
            codeDescription = diagnostic_code_description(code),
            relatedInformation))
    end
end

# Normally JuliaLowering only applies binding analysis to variables that are actually captured,
# but currently there are some edge cases where incorrect bindings are introduced, resulting
# in false positive captured boxes being reported.
# This check is basically a band-aid, and the fundamental issue should be resolved on the
# JuliaLowering side.
function is_captured_binding(binfo::JL.BindingInfo, ctx4::JL.ClosureConversionCtx)
    for (_, closure_bindings) in ctx4.closure_bindings
        for lambda in closure_bindings.lambdas
            haskey(lambda.locals_capt, binfo.id) && return true
        end
    end
    return false
end

function captured_box_related_information(
        st3::SyntaxTree, binfo::JL.BindingInfo, ctx4::JL.ClosureConversionCtx,
        binding_occurrences::Dict{JL.BindingInfo,Set{BindingOccurrence}},
        binding_range::Range, uri::URI, fi::FileInfo
    )
    capture_ranges = find_capture_sites(st3, binfo, ctx4, fi)
    assignment_ranges = Set{Range}()
    for occurrence in get(binding_occurrences, binfo, ())
        occurrence.kind === :def || continue
        provs = BS.flattened_provenance(occurrence.tree)
        is_from_user_ast(provs) || continue
        push!(assignment_ranges, jsobj_to_range(last(provs), fi))
    end
    related = Pair{Range,String}[]
    for range in capture_ranges
        message = range in assignment_ranges ? "Assigned in closure" : "Captured by closure"
        push!(related, range => message)
    end
    for range in assignment_ranges
        (range == binding_range || range in capture_ranges) && continue
        push!(related, range => "Assigned here")
    end
    isempty(related) && return nothing
    sort!(related; by = p->p.first.start)
    return DiagnosticRelatedInformation[
        DiagnosticRelatedInformation(; location = Location(; uri, range), message)
        for (range, message) in related]
end

function find_capture_sites(
        st3::SyntaxTree, binfo::JL.BindingInfo, ctx4::JL.ClosureConversionCtx,
        fi::FileInfo
    )
    capture_ranges = Set{Range}()
    for (_, closure_bindings) in ctx4.closure_bindings
        for lambda in closure_bindings.lambdas
            haskey(lambda.locals_capt, binfo.id) || continue
            lambda.locals_capt[binfo.id] || continue
            # Find the lambda in st3 that has matching lambda_bindings.self
            traverse(st3) do node3
                JS.head(node3) === :lambda || return nothing
                JS.numchildren(node3) >= 1 || return nothing
                lbnode = node3[1]
                JS.head(lbnode) === :lambdabindings || return nothing
                lambda_bindings = JL.lambda_bindings(lbnode)
                lambda_bindings.self == lambda.self || return nothing
                # Find references to binfo.id inside this lambda
                traverse(node3) do inner
                    if JS.head(inner) === :bindingid && JL.syntax_id(inner) == binfo.id
                        varprov = last(BS.flattened_provenance(inner))
                        push!(capture_ranges, jsobj_to_range(varprov, fi))
                    end
                end
                return traversal_no_recurse
            end
        end
    end
    return capture_ranges
end

function analyze_ambiguous_soft_scope!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, ctx3::JL.VariableAnalysisContext,
        reported::Set{LoweringDiagnosticKey}
    )
    for binfo in ctx3.bindings.info
        binfo.is_ambiguous_local || continue
        binfo.is_internal && continue
        bn = binfo.name
        startswith(bn, '#') && continue
        provs = BS.flattened_provenance(JL.binding_ex(ctx3, binfo.id))
        is_from_user_ast(provs) || continue
        prov = last(provs)
        range = jsobj_to_range(prov, fi)
        key = LoweringDiagnosticKey(range, :ambiguous, bn)
        key in reported ? continue : push!(reported, key)
        indent = get_line_indent(fi, range.start.line)
        push!(diagnostics, Diagnostic(;
            range,
            severity = DiagnosticSeverity.Warning,
            message = "Assignment to `$bn` in soft scope is ambiguous " *
                      "because a global variable by the same name exists: " *
                      "`$bn` will be treated as a new local. " *
                      "Disambiguate by using `local $bn` to suppress this " *
                      "warning or `global $bn` to assign to the existing " *
                      "global variable.",
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = BINDING_AMBIGUOUS_SOFT_SCOPE_CODE,
            codeDescription = diagnostic_code_description(BINDING_AMBIGUOUS_SOFT_SCOPE_CODE),
            data = AmbiguousSoftScopeData(bn, indent)))
    end
end

const SORT_IMPORTS_MAX_LINE_LENGTH = 92
const SORT_IMPORTS_INDENT = "    "

function analyze_unsorted_imports!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree
    )
    traverse(st0) do st0′
        kind = JS.head(st0′)
        if kind ∉ (:import, :using, :export, :public)
            return nothing
        end
        name_keys = collect_import_names(st0′)
        if !issorted(name_keys; by=last)
            range = jsobj_to_range(st0′, fi)
            sorted_name_keys = sort!(name_keys; by=last)
            base_indent = get_line_indent(fi, range.start.line)
            new_text = generate_sorted_import_text(st0′, sorted_name_keys, base_indent)
            push!(diagnostics, Diagnostic(;
                range,
                severity = DiagnosticSeverity.Hint,
                message = "Names are not sorted alphabetically",
                source = DIAGNOSTIC_SOURCE_LIVE,
                code = IMPORT_UNSORTED_NAMES_CODE,
                codeDescription = diagnostic_code_description(IMPORT_UNSORTED_NAMES_CODE),
                data = UnsortedImportData(new_text)))
        end
        return traversal_no_recurse
    end
    return diagnostics
end

function generate_sorted_import_text(
        node::SyntaxTree, sorted_name_keys::Vector{Pair{SyntaxTree,String}},
        base_indent::String
    )
    kind = JS.head(node)
    keyword = kind === :import ? "import" :
              kind === :using ? "using" :
              kind === :export ? "export" : "public"
    if kind in (:import, :using)
        nchildren = JS.numchildren(node)
        if nchildren == 1 && JS.head(node[1]) === :(:)
            module_path = lstrip(JS.sourcetext(node[1][1]))
            prefix = "$keyword $module_path: "
        else
            prefix = "$keyword "
        end
    else
        prefix = "$keyword "
    end
    name_texts = String[lstrip(JS.sourcetext(n)) for (n,_) in sorted_name_keys]
    single_line = prefix * join(name_texts, ", ")
    if length(base_indent) + length(single_line) <= SORT_IMPORTS_MAX_LINE_LENGTH
        return single_line
    end
    continuation_indent = base_indent * SORT_IMPORTS_INDENT
    lines = String[prefix * name_texts[1]]
    current_line_idx = 1
    for i = 2:length(name_texts)
        name = name_texts[i]
        current_indent = current_line_idx == 1 ? base_indent : continuation_indent
        potential_line = lines[current_line_idx] * ", " * name
        if length(current_indent) + length(potential_line) <= SORT_IMPORTS_MAX_LINE_LENGTH
            lines[current_line_idx] = potential_line
        else
            lines[current_line_idx] *= ","
            push!(lines, continuation_indent * name)
            current_line_idx += 1
        end
    end
    return join(lines, "\n")
end

# JuliaSyntax attaches a string literal as a docstring only inside top-level, `module`,
# `begin`/`quote` and `struct` bodies, and only when the documented expression starts on
# the next line. Field docstrings in `struct` bodies are the exception: `@doc` attaches
# them to the next field even across blank lines and comments. A string literal
# anywhere else in a position whose value is discarded documents nothing. `raw"..."`
# strings are never attached without `@doc`.
# Strings in `begin` blocks passed to macros are not reported, since macros like
# `ArgParse.@add_arg_table!` give them a meaning.
function analyze_orphaned_docstrings!(
        diagnostics::Vector{Diagnostic}, uri::URI, fi::FileInfo, st0_top::SyntaxTree;
        check_toplevel::Bool = true
    )
    check_toplevel && check_orphaned_docstrings!(diagnostics, fi, st0_top,
        JS.numchildren(st0_top), :docstring; fix_first = false)
    for child in JS.children(st0_top)
        walk_orphaned_docstrings!(diagnostics, uri, fi, child, :toplevel, true,
            :undocumented)
    end
    return diagnostics
end

# `doc_target` tracks whether `st0` is (part of) the expression documented by `@doc`:
# `:documented`, `:undocumented`, or `:unknown` when it is wrapped by a macro that may
# handle field docstrings itself.
function walk_orphaned_docstrings!(
        diagnostics::Vector{Diagnostic}, uri::URI, fi::FileInfo, st0::SyntaxTree,
        parent_kind::Symbol, global_scope::Bool, doc_target::Symbol
    )
    JS.is_leaf(st0) && return diagnostics
    kind = JS.head(st0)
    kind === :quote && return diagnostics
    if kind === :macrocall
        is_string_macrocall0(st0) && return diagnostics
        is_doc = is_doc0_any(st0)
        transparent = is_doc || is_macrocall_st0(st0, "@static", "Base.@static")
        child_doc_target = is_doc ? :documented :
            doc_target === :documented || is_macrocall_st0(st0, "@kwdef", "Base.@kwdef") ?
            doc_target : :unknown
        for i = 2:JS.numchildren(st0)
            child = st0[i]
            transparent || JS.head(child) !== :block || continue
            walk_orphaned_docstrings!(diagnostics, uri, fi, child, kind,
                global_scope & transparent, child_doc_target)
        end
        return diagnostics
    elseif kind === :toplevel
        check_orphaned_docstrings!(diagnostics, fi, st0, JS.numchildren(st0),
            global_scope ? :docstring : :local)
    elseif kind === :struct
        doc_target === :undocumented &&
            check_undocumented_struct_fields!(diagnostics, uri, fi, st0)
    elseif kind === :block
        if parent_kind === :module
            check_orphaned_docstrings!(diagnostics, fi, st0, JS.numchildren(st0), :docstring;
                fix_first = false)
        elseif parent_kind === :struct
            check_orphaned_docstrings!(diagnostics, fi, st0, JS.numchildren(st0), :struct)
        else
            context = !global_scope ? :local :
                startswith(JS.sourcetext(st0), "begin") ? :docstring : :block
            check_orphaned_docstrings!(diagnostics, fi, st0, JS.numchildren(st0)-1, context)
        end
    end
    child_global_scope = kind === :module ||
        (global_scope && kind in (:toplevel, :block, :if, :elseif))
    for child in JS.children(st0)
        walk_orphaned_docstrings!(diagnostics, uri, fi, child, kind, child_global_scope,
            :undocumented)
    end
    return diagnostics
end

function is_string_macrocall0(st0::SyntaxTree)
    JS.head(st0) === :macrocall || return false
    JS.numchildren(st0) >= 1 || return false
    macro_name = st0[1]
    return has_name_val(macro_name) && endswith(name_val(macro_name), "_str")
end

# `context` is one of:
# - `:docstring`: a global-scope body where adjacent docstrings are attached
# - `:block`: a global-scope body where docstrings are attached only with `@doc`
#   (e.g. `if` blocks)
# - `:struct`: a struct body, where attached field docstrings remain plain strings
# - `:local`: a local-scope body, where docstrings are never attached
# A string opening a file or module is usually a header describing the whole file rather
# than the following definition, so `fix_first = false` offers no fix for it.
function check_orphaned_docstrings!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, stmts::SyntaxTree, nchecked::Int,
        context::Symbol; fix_first::Bool = true
    )
    for i = 1:nchecked
        st0 = stmts[i]
        is_raw = is_macrocall_st0(st0, "@raw_str")
        is_string_literal(st0) || JS.head(st0) === :string || is_raw || continue
        next = i < JS.numchildren(stmts) ? stmts[i+1] : nothing
        context === :struct && !is_raw && next !== nothing && continue
        reason = context === :local ? "docstrings are not recognized in local scope" :
            next === nothing ? "no expression follows it" :
            is_raw ? "`raw` strings are recognized as docstrings only with `@doc`" :
            context === :block ? "docstrings in this block are recognized only with `@doc`" :
            "the documented expression must start on the next line"
        attach_edits = nothing
        fixable = context === :docstring || context === :block
        if fixable && (i > 1 || fix_first) && next !== nothing && is_documentable0(next)
            attach_edits = orphaned_docstring_attach_edits(fi, st0, next;
                insert_doc = is_raw || context === :block)
        end
        push!(diagnostics, Diagnostic(;
            range = jsobj_to_range(st0, fi),
            severity = DiagnosticSeverity.Information,
            message = "Docstring is not attached to any definition: $reason",
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = DOCSTRING_ORPHANED_CODE,
            codeDescription = diagnostic_code_description(DOCSTRING_ORPHANED_CODE),
            data = attach_edits === nothing ? nothing : OrphanedDocstringData(attach_edits)))
    end
    return diagnostics
end

function is_documentable0(st0::SyntaxTree)
    kind = JS.head(st0)
    if kind === :macrocall
        return !is_doc0_any(st0) && !is_string_macrocall0(st0)
    end
    return kind in (:function, :macro, :struct, :abstract, :primitive, :module, :const,
        :global, :(=), :(::), :., :identifier)
end

# Attach the docstring by prefixing it with `@doc` when the context requires it, and by
# deleting the blank lines before `next`. Comments or other code in between make the
# intended target unclear, so no edits are offered then.
function orphaned_docstring_attach_edits(
        fi::FileInfo, st0::SyntaxTree, next::SyntaxTree; insert_doc::Bool
    )
    textbuf = fi.parsed_stream.textbuf
    first_newline = last_newline = 0
    for i = JS.last_byte(st0)+1:JS.first_byte(next)-1
        b = textbuf[i]
        if b == UInt8('\n')
            first_newline == 0 && (first_newline = i)
            last_newline = i
        elseif !(b == UInt8(' ') || b == UInt8('\t') || b == UInt8('\r'))
            return nothing
        end
    end
    first_newline == 0 && return nothing
    edits = TextEdit[]
    if insert_doc
        pos = offset_to_xy(fi, JS.first_byte(st0))
        push!(edits, TextEdit(;
            range = Range(; start = pos, var"end" = pos),
            newText = "@doc "))
    end
    if first_newline != last_newline
        push!(edits, TextEdit(;
            range = byte_range_to_range(first_newline+1:last_newline, fi),
            newText = ""))
    end
    return isempty(edits) ? nothing : edits
end

# Field docstrings are collected only by the `@doc` call documenting the struct itself, so
# they are discarded when the struct has no docstring (JuliaLang/julia#39825).
function check_undocumented_struct_fields!(
        diagnostics::Vector{Diagnostic}, uri::URI, fi::FileInfo, st0::SyntaxTree
    )
    name = @something struct_name_node(st0) return diagnostics
    body = st0[JS.numchildren(st0)]
    JS.head(body) === :block || return diagnostics
    relatedInformation = DiagnosticRelatedInformation[]
    for i = 1:JS.numchildren(body)-1
        doc = body[i]
        is_string_literal(doc) || JS.head(doc) === :string || continue
        field_name = @something struct_field_name_node(body[i+1]) continue
        push!(relatedInformation, DiagnosticRelatedInformation(;
            location = Location(uri, jsobj_to_range(doc, fi)),
            message = "Discarded docstring of field `$(JS.sourcetext(field_name))`"))
    end
    isempty(relatedInformation) && return diagnostics
    struct_name = JS.sourcetext(name)
    push!(diagnostics, Diagnostic(;
        range = jsobj_to_range(name, fi),
        severity = DiagnosticSeverity.Information,
        message = "Field docstrings of `$struct_name` are discarded because " *
                  "`$struct_name` has no docstring",
        source = DIAGNOSTIC_SOURCE_LIVE,
        code = DOCSTRING_ORPHANED_CODE,
        codeDescription = diagnostic_code_description(DOCSTRING_ORPHANED_CODE),
        relatedInformation))
    return diagnostics
end

function struct_field_name_node(st0::SyntaxTree)
    kind = JS.head(st0)
    if kind in (:const, :(=), :(::)) && JS.numchildren(st0) >= 1
        return struct_field_name_node(st0[1])
    elseif is_macrocall_st0(st0, "@atomic", "Base.@atomic") && JS.numchildren(st0) == 2
        return struct_field_name_node(st0[2])
    end
    return kind === :identifier ? st0 : nothing
end

# Reachability-based unreachable-code detection. `unreachable_statements`
# is the set of `:block` children that the per-lambda CFG built in
# `analyze_all_lambdas` determined to be in unreachable blocks.
#
# Walking `:block` nodes here only serves to (a) locate consecutive runs
# of unreachable statements that came from the same source position and
# (b) recover the "transition point" — the last reachable sibling — to
# anchor the auto-fix delete range. The reachability decision itself is
# entirely the CFG's, which means cases like
# `return f(@goto label); @label label; ...` are correctly recognized as
# reachable via the goto edge.
function analyze_unreachable_code!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st3::SyntaxTree,
        unreachable_statements::Set{SyntaxTree}
    )
    isempty(unreachable_statements) && return
    traverse(st3) do st3′
        if JS.head(st3′) === :trycatchelse
            analyze_unreachable_else!(diagnostics, fi, st3′, unreachable_statements)
            return nothing
        end
        JS.head(st3′) === :block || return nothing
        nchildren = JS.numchildren(st3′)
        first_unreach_idx = 0
        for i in 1:nchildren
            if st3′[i] in unreachable_statements
                first_unreach_idx = i
                break
            end
        end
        first_unreach_idx == 0 && return nothing
        # When the entire block is unreachable from its first child, the block itself is
        # unreachable in the parent's iteration; let the parent handle the report so we do
        # not double-count.
        first_unreach_idx == 1 && return nothing
        terminator = st3′[first_unreach_idx - 1]
        terminator_end = last(JS.byte_range(terminator))

        first_range = last_range = nothing
        for j in first_unreach_idx:nchildren
            child = st3′[j]
            # `break` (not `continue`): a reachable sibling marks the end of the unreachable
            # run; subsequent unreachable runs in the same block are intentionally not
            # folded into this diagnostic's range.
            child in unreachable_statements || break
            # `continue` (not `break`): filter out lowering-introduced sibling statements
            # whose source position is not strictly after the terminator (e.g. a loop's
            # iterate-step assignment whose source provenance points back to the loop
            # header, or a macro-introduced wrapper whose range encompasses the user-written
            # terminator-bearing argument), but keep iterating — genuine user-visible
            # unreachable code may still follow the artifact.
            first(JS.byte_range(child)) > terminator_end || continue
            provs = BS.flattened_provenance(child)
            is_from_user_ast(provs) || continue
            range = jsobj_to_range(last(provs), fi)
            if isnothing(first_range)
                first_range = range
            end
            last_range = range
        end
        if !isnothing(first_range) && !isnothing(last_range)
            merged_range = Range(;
                start = first_range.start,
                var"end" = last_range.var"end")
            terminator_lsp_range = jsobj_to_range(terminator, fi)
            delete_range = Range(;
                start = terminator_lsp_range.var"end",
                var"end" = last_range.var"end")
            push!(diagnostics, unreachable_code_diagnostic(merged_range, delete_range))
        end
        return nothing
    end
end

# An `else` block is unreachable as a whole when the try body always terminates, and the
# per-block walk above never reports it since its parent is not a `:block`. Report the
# statements of the `else` block in that case, with a delete range covering the whole
# `else` clause up to the `finally` or `end` keyword that closes it, unless the `try`
# itself is unreachable (its `catch` block is reachable whenever the `try` is) and thus
# reported by an enclosing block.
function analyze_unreachable_else!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st3::SyntaxTree,
        unreachable_statements::Set{SyntaxTree}
    )
    JS.numchildren(st3) >= 3 || return nothing
    is_unreachable_block(st3[2], unreachable_statements) && return nothing
    is_unreachable_block(st3[3], unreachable_statements) || return nothing
    provs = BS.flattened_provenance(st3[3])
    is_from_user_ast(provs) || return nothing
    else_block = last(provs)
    ps = fi.parsed_stream
    else_tc = @something prev_nontrivia(ps, JS.first_byte(else_block) - 1;
        pass_newlines=true) return nothing
    JS.kind(else_tc) === JS.K"else" || return nothing
    last_tc = @something prev_nontrivia(ps, JS.last_byte(else_block);
        pass_newlines=true) return nothing
    # Nothing to report for an empty `else` block.
    JS.first_byte(last_tc) > JS.last_byte(else_tc) || return nothing
    first_tc = @something next_nontrivia(ps, JS.first_byte(else_block);
        pass_newlines=true) return nothing
    close_tc = @something next_nontrivia(ps, JS.last_byte(else_block) + 1;
        pass_newlines=true) return nothing
    JS.kind(close_tc) in (JS.K"finally", JS.K"end") || return nothing
    range = byte_range_to_range(JS.first_byte(first_tc):JS.last_byte(last_tc), fi)
    delete_range = byte_range_to_range(
        JS.first_byte(else_tc):JS.first_byte(close_tc)-1, fi)
    push!(diagnostics, unreachable_code_diagnostic(range, delete_range))
    return nothing
end

is_unreachable_block(st3::SyntaxTree, unreachable_statements::Set{SyntaxTree}) =
    JS.head(st3) === :block && JS.numchildren(st3) >= 1 &&
    all(in(unreachable_statements), JS.children(st3))

unreachable_code_diagnostic(range::Range, delete_range::Range) = Diagnostic(;
    range,
    severity = DiagnosticSeverity.Information,
    message = "Unreachable code",
    source = DIAGNOSTIC_SOURCE_LIVE,
    code = CONTROL_UNREACHABLE_CODE,
    codeDescription = diagnostic_code_description(CONTROL_UNREACHABLE_CODE),
    tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary],
    data = DeleteRangeData(:unreachable_code, delete_range))

# `@goto`/`@label` resolution is normally validated by JuliaLowering's
# `compile_body` (linear IR pass), which JETLS doesn't run. Mirror that
# check against `st3` so unresolved gotos still surface as diagnostics.
function analyze_unresolved_gotos!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree, st3::SyntaxTree
    )
    traverse(st3) do st3′
        JS.head(st3′) in (:lambda, :toplevel_lambda) || return nothing
        JS.numchildren(st3′) >= 4 || return nothing
        check_lambda_gotos!(diagnostics, fi, st0, st3′[4])
        return nothing
    end
end

function check_lambda_gotos!(
        diagnostics::Vector{Diagnostic}, fi::FileInfo, st0::SyntaxTree, body3::SyntaxTree
    )
    gotos, labels = collect_gotos_labels(body3)
    label_names = Set{String}(name for (name, _) in labels)
    referenced = Set{String}()
    for (name, st) in gotos
        if name in label_names
            push!(referenced, name)
            continue
        end
        push!(diagnostics, Diagnostic(;
            range = jsobj_to_range(st, fi),
            severity = DiagnosticSeverity.Error,
            message = "label `$name` referenced but not defined",
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = LOWERING_ERROR_CODE,
            codeDescription = diagnostic_code_description(LOWERING_ERROR_CODE)))
    end
    for (name, st) in labels
        name in referenced && continue
        # Skip macro-generated labels — only report user-written ones.
        provs = BS.flattened_provenance(st)
        is_from_user_ast(provs) || continue
        label_calls = byte_ancestors(st0, JS.byte_range(st)) do st0′
            JS.head(st0′) === :macrocall && get_macrocall_name(st0′) == "@label"
        end
        isempty(label_calls) && continue
        label_call = first(label_calls)
        JS.numchildren(label_call) >= 2 || continue
        delete_range = line_absorbing_delete_range(label_call, fi)
        push!(diagnostics, Diagnostic(;
            range = jsobj_to_range(label_call[end], fi),
            severity = DiagnosticSeverity.Information,
            message = "Unused label `$name`",
            source = DIAGNOSTIC_SOURCE_LIVE,
            code = CONTROL_UNUSED_LABEL_CODE,
            codeDescription = diagnostic_code_description(CONTROL_UNUSED_LABEL_CODE),
            tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary],
            data = DeleteRangeData(:unused_label, delete_range)))
    end
end

function collect_gotos_labels(st3::SyntaxTree)
    gotos = Tuple{String,SyntaxTree}[]
    labels = Tuple{String,SyntaxTree}[]
    collect_gotos_labels!(gotos, labels, st3)
    return gotos, labels
end
function collect_gotos_labels!(
        gotos::Vector{Tuple{String,SyntaxTree}}, labels::Vector{Tuple{String,SyntaxTree}},
        st3::SyntaxTree
    )
    traverse(st3) do node
        k = JS.head(node)
        if k === :lambda
            # Nested lambdas have their own goto/label scope; handled separately.
            return traversal_no_recurse
        elseif k === :symboliclabel
            push!(labels, (name_val(node), node))
            return traversal_no_recurse
        elseif k === :symbolicgoto
            push!(gotos, (name_val(node), node))
            return traversal_no_recurse
        elseif k === :symbolicblock || k === :break
            # `:symbolicblock`'s first child is a lowering-internal label
            # (e.g. `loop-exit`) used by `:break`, not reachable via `@goto`;
            # `:break`'s first child is a label name reference, not a declaration.
            # In both cases recurse only into the body (the second child).
            if JS.numchildren(node) >= 2
                collect_gotos_labels!(gotos, labels, node[2])
            end
            return traversal_no_recurse
        end
        return
    end
    return
end

function analyze_lowered_code!(
        diagnostics::Vector{Diagnostic}, candidates::Vector{UndefGlobalCandidate},
        uri::URI, fi::FileInfo, res::NamedTuple, world::UInt,
        analyzer::Union{Nothing,LSAnalyzer}, postprocessor::LSPostProcessor;
        skip_analysis_requiring_context::Bool = false,
        allow_unused_underscore::Bool = true,
        allow_noreturn_optimization::Vector{Symbol} = Symbol[],
        inactive_branch_names::Set{String} = Set{String}(),
        deprecated_binding_cache::DeprecatedBindingCache = DeprecatedBindingCache()
    )
    (; ctx3, ctx4, st0, st3) = res
    binding_occurrences = compute_binding_occurrences(ctx3, st3, st0, world;
        include_global_bindings=true)

    reported = Set{LoweringDiagnosticKey}() # to prevent duplicate reports for unused default or keyword arguments
    (kwarg_type_names, kwarg_locations) = compute_kwarg_type_annotation_names(st0)

    analyze_unconstrained_static_parameters!(diagnostics, fi, ctx3, st3, reported)

    has_implicit_args = is_macro0(st0) || !isempty(generated_method_ids(ctx3, st3))
    analyze_unused_bindings!(
        diagnostics, fi, st0, ctx3, binding_occurrences, has_implicit_args, reported,
        kwarg_type_names, kwarg_locations;
        allow_unused_underscore, inactive_branch_names)

    (; undef_info, dead_store_info, unreachable_statements) =
        analyze_all_lambdas(ctx3, st3; allow_noreturn_optimization)
    analyze_undefined_local_bindings!(diagnostics, uri, fi, undef_info, reported)
    analyze_unused_assignments!(diagnostics, fi, st0, dead_store_info, reported;
        allow_unused_underscore, inactive_branch_names)

    analyze_captured_boxes!(diagnostics, uri, fi, ctx4, st3, binding_occurrences, reported)
    analyze_unreachable_code!(diagnostics, fi, st3, unreachable_statements)
    analyze_unresolved_gotos!(diagnostics, fi, st0, st3)

    if !skip_analysis_requiring_context
        collect_undef_global_candidates!(candidates, fi, st3, binding_occurrences,
            world, analyzer, postprocessor, reported)
        analyze_deprecated_bindings!(diagnostics, fi, ctx3, st3, binding_occurrences,
            world, postprocessor, deprecated_binding_cache)
        analyze_ambiguous_soft_scope!(diagnostics, fi, ctx3, reported)
    end

    return diagnostics
end

"""
    lowering_internal_error_diagnostic(
        fi::FileInfo, st0::SyntaxTree, err, postprocessor::LSPostProcessor;
        markdown_rendering::Bool = false) -> Diagnostic

Create a `lowering/internal-error` diagnostic for `err`, an error that is not
[`is_user_lowering_error`](@ref) thrown while lowering `st0`. Such an error indicates a bug
in JuliaLowering or JETLS, but it often comes from invalid code that JuliaLowering does not
reject properly, so it is reported rather than silently dropping the diagnostics of `st0`.

The message asks to report the bug. With `markdown_rendering`, it is followed by the full
`showerror` output of `err` in a code block, which includes e.g. the provenance of the
reported trees and helps to report the bug.
"""
function lowering_internal_error_diagnostic(
        fi::FileInfo, st0::SyntaxTree, @nospecialize(err), postprocessor::LSPostProcessor;
        markdown_rendering::Bool = false
    )
    err isa LoadError && (err = err.error)
    full_detail = markdown_rendering ?
        try; rstrip(sprint(locked_showerror, err)); catch; nothing; end : nothing
    range_node = nothing
    detail = ""
    if err isa JL.MacroExpansionError
        call_site = macro_call_site(err, st0)
        is_within_source(call_site, st0) && (range_node = call_site)
        err = innermost_macro_expansion_error(err)
        detail = err.msg * "\n"
        err = err.err
    end
    if err isa JL.LoweringError
        detail *= err.msg
        if !isempty(err.sts)
            prov = provenance_within(first(err.sts), st0)
            prov === nothing || (range_node = prov)
        end
    else
        detail *= try
            first(split(sprint(locked_showerror, err), '\n'))
        catch
            "`$(nameof(typeof(err)))` (`showerror` threw while displaying this error)"
        end
    end
    issues_url = "https://github.com/aviatesk/JETLS.jl/issues"
    message = "Lowering failed with an internal error; diagnostics for this code may be incomplete\n" *
        postprocessor(detail) * "\n\n" *
        "This is a bug in JuliaLowering.jl or JETLS even if the code is invalid; please report it at " *
        (markdown_rendering ? "<$issues_url>" : issues_url)
    # a single-line error has nothing more than the summary
    if full_detail !== nothing && occursin('\n', full_detail)
        message = let message=message
            sprint() do io
                print(io, message, "\n\n")
                JET.print_markdown_codeblock(io, postprocessor(full_detail))
            end
        end
    end
    return Diagnostic(;
        range = range_node === nothing ? first_line_range(st0, fi) : jsobj_to_range(range_node, fi),
        severity = DiagnosticSeverity.Information,
        message,
        source = DIAGNOSTIC_SOURCE_LIVE,
        code = LOWERING_INTERNAL_ERROR_CODE,
        codeDescription = diagnostic_code_description(LOWERING_INTERNAL_ERROR_CODE))
end

# The innermost provenance of `st` written in `st0`, e.g. the call of the macro that
# generated `st`
function provenance_within(st::SyntaxTree, st0::SyntaxTree)
    for prov in Iterators.reverse(BS.flattened_provenance(st))
        is_within_source(prov, st0) && return prov
    end
    return nothing
end

"""
    macro_call_site(err::JL.MacroExpansionError, st0::SyntaxTree) -> SyntaxTree

Return the call site in `st0` of the innermost macro expansion in the chain of nested
`JL.MacroExpansionError`s from `err`, or the call site of the outermost expansion when none
lies within `st0`. A nested expansion may come from a tree outside of `st0`, e.g. a template
that a macro expands with `JL.macroexpand`.
"""
function macro_call_site(err::JL.MacroExpansionError, st0::SyntaxTree)
    call_site = first(BS.flattened_provenance(err.ex))
    while true
        prov = provenance_within(err.ex, st0)
        prov === nothing || (call_site = prov)
        inner = err.err
        inner isa JL.MacroExpansionError || return call_site
        err = inner
    end
end

function per_stmt_diagnostics!(
        diagnostics::Vector{Diagnostic}, candidates::Vector{UndefGlobalCandidate},
        uri::URI, fi::FileInfo, st0::SyntaxTree, context_module::Module, world::UInt,
        analyzer::Union{Nothing,LSAnalyzer}, postprocessor::LSPostProcessor;
        skip_analysis_requiring_context::Bool = false,
        allow_unused_underscore::Bool = true,
        soft_scope::Bool = false,
        deprecated_binding_cache::DeprecatedBindingCache = DeprecatedBindingCache(),
        markdown_rendering::Bool = false
    )
    @assert JS.head(st0) ∉ (:toplevel, :module)

    analyze_unsorted_imports!(diagnostics, fi, st0)
    if !skip_analysis_requiring_context
        analyze_deprecated_bindings0!(diagnostics, fi, st0, context_module, world, postprocessor, deprecated_binding_cache)
        collect_undef_export_candidates!(candidates, fi, st0, context_module, world, analyzer, postprocessor)
        collect_undef_import_candidates!(candidates, fi, st0, context_module, world, analyzer, postprocessor)
    end

    (st0, _) = desugar_main_macrocall(st0)
    macro_diags = MacroDiagnostic[]
    res = Base.ScopedValues.@with MACRO_DIAGNOSTIC_SINK => macro_diags try
        jl_lower_for_scope_resolution(context_module, world, st0;
            recover_from_macro_errors=false, convert_closures=true, soft_scope)
    catch err
        # JL wraps old-style macro invocation failures in `LoadError` (JuliaLang/julia#62862)
        if err isa LoadError && err.error isa JL.MacroExpansionError
            err = err.error
        end
        if err isa JL.LoweringError && !err.internal
            for (st, note) in zip(err.sts, err.msgs)
                push!(diagnostics, Diagnostic(;
                    range = jsobj_to_range(st, fi),
                    severity = DiagnosticSeverity.Error,
                    message = note === nothing ? err.msg : err.msg * "\n" * note,
                    source = DIAGNOSTIC_SOURCE_LIVE,
                    code = LOWERING_ERROR_CODE,
                    codeDescription = diagnostic_code_description(LOWERING_ERROR_CODE)))
            end
        elseif err isa JL.MacroExpansionError && is_user_lowering_error(err)
            if !skip_analysis_requiring_context
                st = macro_expansion_stacktrace(catch_backtrace())
                call_site = macro_call_site(err, st0)
                err = innermost_macro_expansion_error(err)
                msg = err.msg
                inner = err.err
                provs = BS.flattened_provenance(err.ex)
                range_node = call_site
                if msg == "Macro not found" && inner isa UndefVarError
                    msg = "Macro name `$(inner.var)` not found"
                    relatedInformation = nothing
                else
                    if inner isa JL.LoweringError
                        errmsg = inner.msg
                        # the reported tree may come from a macro definition instead of the call
                        if !isempty(inner.sts) && is_within_source(first(inner.sts), call_site)
                            range_node = first(inner.sts)
                        end
                    else
                        errmsg = try
                            # in `world`, which has e.g. the `showerror` methods of the analyzed code
                            sprint() do io
                                with_base_render_lock(Base.invoke_in_world, world, showerror, io, inner)
                            end
                        catch
                            "`$(nameof(typeof(inner)))` (`showerror` threw while displaying this error)"
                        end
                    end
                    msg *= "\n" * postprocessor(errmsg)
                    relatedInformation = stacktrace_to_related_information(st, world, postprocessor)
                end
                # the first provenance is usually the call site reported as the range, but
                # not when the expansion comes from outside of `st0`
                provs′ = is_within_source(first(provs), call_site) ? @view(provs[2:end]) : provs
                if !isempty(provs′)
                    relatedInformation = @something relatedInformation DiagnosticRelatedInformation[]
                    provenances_to_related_information!(relatedInformation, provs′, msg)
                end
                push!(diagnostics, Diagnostic(;
                    range = jsobj_to_range(range_node, fi),
                    severity = DiagnosticSeverity.Error,
                    message = msg,
                    source = DIAGNOSTIC_SOURCE_LIVE,
                    code = LOWERING_MACRO_EXPANSION_ERROR_CODE,
                    codeDescription = diagnostic_code_description(LOWERING_MACRO_EXPANSION_ERROR_CODE),
                    relatedInformation))
            end
        else
            # macros are resolved reliably only with the context, which is also why
            # `lowering/macro-expansion-error` is reported only then
            if !(skip_analysis_requiring_context && err isa JL.MacroExpansionError)
                push!(diagnostics, lowering_internal_error_diagnostic(
                    fi, st0, err, postprocessor; markdown_rendering))
            end
            report_lowering_bug(err)
        end
        nothing # signal primary-attempt failure to the fallback path
    end
    skip_analysis_requiring_context ||
        emit_macro_diagnostics!(diagnostics, fi, macro_diags, postprocessor)
    inactive_branch_names = collect_inactive_branch_names(macro_diags)

    if res === nothing
        # Fallback expansion runs *outside* the sink scope: `remove_macrocalls`
        # only strips old-style macrocalls, so any new-style stub that reported via
        # the sink during the primary attempt would push the same entry again here
        # — emitting twice. With the sink unbound, those `push_macro_*!` calls
        # become no-ops, and stubs that genuinely throw simply re-throw and we bail.
        st0 = remove_macrocalls(context_module, world, st0)
        res = try
            jl_lower_for_scope_resolution(context_module, world, st0;
                recover_from_macro_errors=false, convert_closures=true, soft_scope)
        catch err
            # errors of this approximation of the macro expansions are not reported, e.g. an
            # internal error on code that a stripped macro would have transformed
            is_user_lowering_error(err) || report_lowering_bug(err)
            return diagnostics
        end
    end

    allow_noreturn_optimization = Symbol[]
    noreturn_globals = (
        (:throw, Core.throw),
        (:error, Base.error),
        (:rethrow, Base.rethrow),
        (:exit,  Base.exit),
    )
    for (name, expected) in noreturn_globals
        if (Base.invoke_in_world(world, isdefinedglobal, context_module, name)::Bool &&
            Base.invoke_in_world(world, getglobal, context_module, name) === expected)
            push!(allow_noreturn_optimization, name)
        end
    end

    return analyze_lowered_code!(
        diagnostics, candidates, uri, fi, res, world, analyzer, postprocessor;
        skip_analysis_requiring_context, allow_unused_underscore, allow_noreturn_optimization,
        inactive_branch_names, deprecated_binding_cache)
end

# Names of identifiers appearing in `@static` branches dropped at expansion time — the
# regions reported as `control/inactive` via the macro-diagnostic sink. A local
# binding or argument whose only use lives in such a dropped branch is absent from the
# lowered tree and would otherwise be misreported as unused. The unused-binding /
# unused-assignment analyses skip any binding whose name is in this set. Suppressing by
# name is conservative: it can only hide a genuinely unused warning when the same name
# happens to recur in a dropped branch, never introduce a false one.
#
# Only the dropped branches are walked — uses in the branch taken on this platform
# survive into the lowered tree, so those bindings are never misreported and need no
# suppression. `@static` reports *every* dropped branch via `push_inactive_code!`
# (each arm of an `if`/`elseif`/`else` chain or short-circuit `&&`/`||`, including a
# dropped `elseif`'s condition), so walking the inactive nodes misses no vanished use.
let empty_names = Set{String}()
    global function collect_inactive_branch_names(macro_diags::Vector{MacroDiagnostic})
        any(d->d.code == CONTROL_INACTIVE_CODE, macro_diags) || return empty_names
        names = Set{String}()
        for d in macro_diags
            d.code == CONTROL_INACTIVE_CODE || continue
            traverse(d.node) do s
                if JS.head(s) === :identifier
                    nv = get_name_val(s)
                    nv === nothing || push!(names, nv)
                end
                return nothing
            end
        end
        return names
    end
end

function compute_unit_def_used_names(
        server::Server, search_uris::Set{URI}, snapshot::Union{Nothing,DocumentSnapshot},
        cancel_flag::CancelFlag, skip_context_check::Bool
    )
    state = server.state
    mod_def_used_names = Dict{Module,DefUsedNames}()
    for search_uri in search_uris
        is_cancelled(cancel_flag) && break
        skip_context_check || has_analyzed_context(state, search_uri) || continue
        search_fi = @something begin
            snapshot !== nothing && search_uri == snapshot.cache_uri ? snapshot.fi : nothing
        end begin
            get_file_info(state, search_uri)
        end begin
            get_unsynced_file_info!(state, search_uri)
        end continue
        cached = get(load(state.per_file_diagnostics_cache),
            canonical_cache_uri(state, search_uri), nothing)
        if cached !== nothing && cached.file_identity == search_fi.identity
            merge_def_used_names!(mod_def_used_names, cached.result.def_used_names)
            continue
        end
        search_st0_top = build_syntax_tree(search_fi)

        iterate_toplevel_tree(search_st0_top) do st0
            is_cancelled(cancel_flag) && return traversal_terminator
            binding_occurrences = @something get_binding_occurrences!(
                state, search_uri, search_fi, st0) return
            update_def_used_names!(mod_def_used_names, binding_occurrences)
            (; context_module, world) = get_context_info(
                state, search_uri, offset_to_xy(search_fi, JS.first_byte(st0)))
            update_unresolved_names!(
                mod_def_used_names, context_module, world, st0, binding_occurrences)
        end
        update_import_used_names!(
            mod_def_used_names, state, search_uri, search_fi, search_st0_top)
    end
    return mod_def_used_names
end

function merge_def_used_names!(
        dst::Dict{Module,DefUsedNames}, src::Dict{Module,DefUsedNames}
    )
    for (context_module, names) in src
        dst_names = get!(DefUsedNames, dst, context_module)
        union!(dst_names.def, names.def)
        union!(dst_names.used, names.used)
        union!(dst_names.method_def, names.method_def)
        union!(dst_names.qualified_method_def, names.qualified_method_def)
        union!(dst_names.imported, names.imported)
        union!(dst_names.unresolved, names.unresolved)
    end
    return dst
end

function update_def_used_names!(
        mod_def_used_names::Dict{Module,DefUsedNames},
        binding_occurrences::BindingOccurrencesResult
    )
    for (binfo_key, occurrences) in binding_occurrences
        binfo_key.kind === :global || continue
        mod = @something binfo_key.mod continue
        is_used = any(o -> o.kind === :use, occurrences)
        is_def = any(o -> o.kind === :def || o.kind === :method_def, occurrences)
        has_method_def = any(o -> o.kind === :method_def, occurrences)
        has_qualified_method_def = any(o -> o.kind === :qualified_method_def, occurrences)
        is_used || is_def || has_qualified_method_def || continue
        def_used_names = get!(DefUsedNames, mod_def_used_names, mod)
        is_used && push!(def_used_names.used, binfo_key.name)
        is_def && push!(def_used_names.def, binfo_key.name)
        has_method_def && push!(def_used_names.method_def, binfo_key.name)
        has_qualified_method_def &&
            push!(def_used_names.qualified_method_def, binfo_key.name)
    end
    return mod_def_used_names
end

# Occurrence analysis gives no occurrences for a statement that fails to lower even after
# relaxing the macro arguments that are not valid code on their own, e.g. one using `_` as a
# value outside of them, and doesn't see what the macros whose arguments it resolves only
# approximately make of them, e.g. the field types of a DSL, nor which bindings the quoted
# code that `inert_resolution_policy` leaves unresolved refers to, e.g. the escaped output
# `esc(:(helper($x)))` of a macro and a `Symbol` like `:helper` passed to `getfield`. Nor does
# it resolve quoted code that fails to lower on its own, e.g. `continue` outside of a loop, or
# `const` and `struct` in the code that a macro returns, which is lowered in a hard scope.
# The names that these may use are taken from their identifiers.
function update_unresolved_names!(
        mod_def_used_names::Dict{Module,DefUsedNames}, context_module::Module, world::UInt,
        st0::SyntaxTree, binding_occurrences::BindingOccurrencesResult
    )
    unresolved = get!(DefUsedNames, mod_def_used_names, context_module).unresolved
    if isempty(binding_occurrences)
        collect_unresolved_names!(unresolved, st0)
        return mod_def_used_names
    end
    traverse(st0) do node
        JS.head(node) === :macrocall || return nothing
        if (is_new_style_macrocall0(context_module, world, node) ||
            ordinary_argument_macro_name0(context_module, world, node) !== nothing)
            return nothing
        end
        collect_unresolved_names!(unresolved, node)
        return traversal_no_recurse
    end
    foreach_quoted_code(context_module, world, st0) do content, ancestors
        policy = inert_resolution_policy(context_module, world, ancestors, JS.byte_range(content))
        policy === :unresolved && collect_unresolved_names!(unresolved, content)
        return nothing
    end
    # Occurrence analysis resolves the quoted code of the statement without its macrocalls
    st0′ = remove_macrocalls(context_module, world, st0; strip_static = true)
    foreach_quoted_code(context_module, world, st0′) do content, ancestors
        policy = inert_resolution_policy(context_module, world, ancestors, JS.byte_range(content))
        policy === :unresolved && return nothing
        hard_scope = policy === :macro
        resolution = resolve_inert_tree(context_module, world, content; hard_scope)
        resolution === nothing || return nothing
        # leaves out the interpolated code, which is resolved where it is evaluated
        template, _ = prepare_inert_template(content)
        collect_unresolved_names!(unresolved, template)
        return nothing
    end
    collect_quoted_symbol_names!(unresolved, st0)
    return mod_def_used_names
end

# Collects the names of atomic quotes like `:helper` at any depth, e.g. also in the code
# that a macro returns, but not the field names of `lhs.rhs`, except those of `$x.name` and
# `$x.y.name` in quoted code, which may access a global of the package, e.g. `$Mod.helper`
function collect_quoted_symbol_names!(names::Set{String}, st0::SyntaxTree)
    JS.is_leaf(st0) && return names
    head = JS.head(st0)
    nchildren = JS.numchildren(st0)
    if head === :. && nchildren == 2 && JS.head(st0[2]) === :inert
        root = st0[1]
        while JS.head(root) === :. && JS.numchildren(root) == 2
            root = root[1]
        end
        JS.head(root) === :$ && collect_quoted_symbol_names!(names, st0[2])
        return collect_quoted_symbol_names!(names, st0[1])
    elseif (head === :quote || head === :inert) && nchildren == 1 &&
            JS.head(st0[1]) === :identifier
        name = get_name_val(st0[1])
        name === nothing || push!(names, name)
        return names
    end
    for i = 1:nchildren
        collect_quoted_symbol_names!(names, st0[i])
    end
    return names
end

function collect_unresolved_names!(unresolved::Set{String}, st0::SyntaxTree)
    traverse(st0) do node
        head = JS.head(node)
        if head === :macro_name
            id_st = @something name_identifier(node) return traversal_no_recurse
            name = @something get_name_val(id_st) return traversal_no_recurse
            push!(unresolved, "@" * name)
            return traversal_no_recurse
        elseif head === :identifier
            name = @something get_name_val(node) return nothing
            push!(unresolved, name)
        end
        return nothing
    end
    return unresolved
end

# Memoizes `compute_unit_def_used_names` per analysis-unit key. Lock-serialized writes
# from `LWContainer` make the cache safe to share across worker threads (e.g.
# `run_per_file_diagnostics!` in cli-check).
function compute_def_used_names!(
        cache::DefUsedNamesCache, server::Server, search_uris::Set{URI},
        snapshot::Union{Nothing,DocumentSnapshot};
        cancel_flag::CancelFlag = DUMMY_CANCEL_FLAG,
        skip_context_check::Bool = false # used by tests only
    )
    # `Base.PersistentDict` uses `===` to compare keys (HAMT looks up via object identity),
    # so a `Set{URI}` key would never hit the cache across calls even when the elements
    # match. Hash the URI set up-front to get an immutable key that `===`-equates by value.
    key = snapshot === nothing ? hash(search_uris) :
        hash((search_uris, snapshot.cache_uri, snapshot.fi.identity))
    return store!(cache) do data
        if haskey(data, key)
            return data, data[key]
        end
        result = compute_unit_def_used_names(
            server, search_uris, snapshot, cancel_flag, skip_context_check)
        # a cancelled aggregation is partial, and must not be reused by later files
        is_cancelled(cancel_flag) && return data, result
        return DefUsedNamesCacheData(data, key => result), result
    end
end

# Detects unused imports by scanning all workspace files for usages of imported names.
# This analysis can be slow if implemented naively, but achieves practical performance through:
# - Early return for files without import/using statements (~1ms depending on file size)
# - Per-file diagnostic summaries for cached files
# - Binding occurrences caching (see `BindingOccurrencesCache`)
# - Per-unit used-name memoization via `used_names_cache`, which lets a single
#   workspace diagnostics scan reuse the expensive `mod_used_names` aggregation
#   across every import-bearing file in the same analysis unit
# - Unchanged file skipping in the workspace diagnostics worker
function analyze_unused_imports!(
        diagnostics::Vector{Diagnostic}, def_used_names_cache::DefUsedNamesCache,
        server::Server, uri::URI, snapshot::Union{Nothing,DocumentSnapshot},
        mod_imported_names::Dict{Module,Dict{String,Vector{ImportInfo}}};
        cancel_flag::CancelFlag = DUMMY_CANCEL_FLAG,
        skip_context_check::Bool = false # used by tests only
    )
    isempty(mod_imported_names) && return diagnostics

    search_uris = collect_search_uris(server, uri)
    mod_def_used_names = compute_def_used_names!(
        def_used_names_cache, server, search_uris, snapshot;
        cancel_flag, skip_context_check)
    is_cancelled(cancel_flag) && return diagnostics

    for (context_module, imported_names) in mod_imported_names
        def_used_names = get(mod_def_used_names, context_module, nothing)
        for (name, infos) in imported_names
            if def_used_names !== nothing
                name in def_used_names.used && continue
                name in def_used_names.qualified_method_def && continue
            end
            for info in infos
                if (def_used_names !== nothing && info.import_kind === :import &&
                    name in def_used_names.method_def)
                    continue
                end
                push!(diagnostics, Diagnostic(;
                    range = info.name_range,
                    severity = DiagnosticSeverity.Information,
                    message = "Unused import `$name`",
                    source = DIAGNOSTIC_SOURCE_LIVE,
                    code = IMPORT_UNUSED_CODE,
                    codeDescription = diagnostic_code_description(IMPORT_UNUSED_CODE),
                    tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary],
                    data = info.delete_range === nothing ? nothing :
                        DeleteRangeData(:unused_import, info.delete_range)))
            end
        end
    end

    return diagnostics
end

function collect_explicit_imports_by_module(
        state::ServerState, uri::URI, fi::FileInfo, st0_top::SyntaxTree
    )
    mod_imported_names = Dict{Module,Dict{String,Vector{ImportInfo}}}()
    toplevel_first_bytes = Set{Int}()
    iterate_toplevel_tree(st0_top) do st0
        push!(toplevel_first_bytes, JS.first_byte(st0))
        return nothing
    end
    foreach_effective_import(state, uri, fi, st0_top) do st0, context_module, _
        import_kind = JS.head(st0) === :import ? :import : :using
        nested = JS.first_byte(st0) ∉ toplevel_first_bytes
        for (name, name_range, delete_range) in collect_explicit_import_names(st0, fi, nested)
            imported_names =
                get!(Dict{String,Vector{ImportInfo}}, mod_imported_names, context_module)
            push!(get!(Vector{ImportInfo}, imported_names, name),
                ImportInfo(uri, name_range, delete_range, import_kind))
        end
    end
    return mod_imported_names
end

# An import refers to the bindings it imports from, e.g. `using ..Parent: x` refers to
# `Parent.x`, which may itself be imported by `Parent`. Count these as uses in the modules
# the import paths resolve to.
function update_import_used_names!(
        mod_def_used_names::Dict{Module,DefUsedNames}, state::ServerState, uri::URI,
        fi::FileInfo, st0_top::SyntaxTree
    )
    foreach_effective_import(state, uri, fi, st0_top) do st0, context_module, world
        foreach_import_reference(st0, context_module, world) do name_st, mod
            push!(get!(DefUsedNames, mod_def_used_names, mod).used, name_val(name_st))
        end
        foreach_local_import_identifier(st0) do id_st
            name = @something get_name_val(id_st) return
            push!(get!(DefUsedNames, mod_def_used_names, context_module).imported, name)
        end
    end
    return mod_def_used_names
end

# Calls `callback(st0, context_module, world)` for each `import`/`using` statement `st0` in
# `st0_top` that takes effect in the module containing it
function foreach_effective_import(
        @specialize(callback), state::ServerState, uri::URI, fi::FileInfo,
        st0_top::SyntaxTree
    )
    traverse(st0_top) do st0
        kind = JS.head(st0)
        # Quoted imports and two-argument `@eval` input take effect in a module chosen
        # at runtime, not in the module containing the source text.
        if kind === :quote
            return traversal_no_recurse
        elseif kind === :macrocall && JS.numchildren(st0) ≥ 3
            (; context_module, world) =
                get_context_info(state, uri, offset_to_xy(fi, JS.first_byte(st0)))
            is_ateval0(context_module, world, st0) && return traversal_no_recurse
            return nothing
        end
        kind ∈ (:import, :using) || return nothing
        (; context_module, world) =
            get_context_info(state, uri, offset_to_xy(fi, JS.first_byte(st0)))
        callback(st0, context_module, world)
        return traversal_no_recurse
    end
    return nothing
end

# Returns tuples of (name, name_range, delete_range), where `delete_range` deletes the name
# from the statement, or the whole statement when it imports only that name, and is
# `nothing` when the deletion would remove something else (see `list_item_delete_range`).
function collect_explicit_import_names(st0::SyntaxTree, fi::FileInfo, nested::Bool)
    kind = JS.head(st0)
    names = Tuple{String,Range,Union{Nothing,Range}}[]
    kind ∈ (:import, :using) || return names
    if JS.numchildren(st0) == 1
        child = st0[1]
        ckind = JS.head(child)
        if ckind === :(:)
            # `using M: a, b` or `import M: a, b`
            items = import_item_byte_ranges(fi, st0)
            for i = 2:JS.numchildren(child)
                id_st = @something get_local_import_identifier(child[i]) continue
                name = JS.sourcetext(id_st)
                name_range = jsobj_to_range(id_st, fi)
                delete_range = list_item_delete_range(fi, st0, items, i - 1, nested)
                push!(names, (name, name_range, delete_range))
            end
        elseif ckind === :. && kind === :import
            # `import M.a` or `import M.a.b` - last component is the imported name
            # Note: `using M.a` brings all exports from module M.a, so it's not explicit
            npath = JS.numchildren(child)
            if npath >= 2
                last_st = child[npath]
                if JS.head(last_st) === :identifier
                    name_range = jsobj_to_range(last_st, fi)
                    delete_range = list_item_delete_range(
                        fi, st0, import_item_byte_ranges(fi, st0), 1, nested)
                    push!(names, (JS.sourcetext(last_st), name_range, delete_range))
                end
            end
            # `import M` (single identifier) - skip (no explicit names)
        end
    end
    return names
end

# Runs `per_stmt_diagnostics!` over every top-level statement of `file_info`, returning
# the per-file diagnostics together with the undef-global candidates collected while
# `ctx3` is alive and the unused-global candidates. `analyze_unused_imports!` and the
# cross-file emit steps run later in `toplevel_lowering_diagnostics!` because they depend
# on sibling files in the unit.
function compute_per_file_diagnostics(
        server::Server, uri::URI, file_info::FileInfo, st0_top::SyntaxTree,
        cancel_flag::CancelFlag;
        lookup_func = nothing
    )
    diagnostics = Diagnostic[]
    candidates = UndefGlobalCandidate[]
    unused_global_candidates = UnusedGlobalCandidate[]
    skip_analysis_requiring_context = !has_analyzed_context(server.state, uri; lookup_func)
    def_used_names = Dict{Module,DefUsedNames}()
    explicit_imports = skip_analysis_requiring_context ?
        Dict{Module,Dict{String,Vector{ImportInfo}}}() :
        collect_explicit_imports_by_module(server.state, uri, file_info, st0_top)
    allow_unused_underscore = get_config(server, :diagnostic, :allow_unused_underscore)
    soft_scope = is_notebook_cell_uri(server.state, uri) ||
        # the workspace diagnostics worker computes notebooks on the notebook URI
        is_notebook_uri(server.state, uri)
    # the last expression of a notebook cell is displayed, so top-level strings are not
    # necessarily orphaned there
    analyze_orphaned_docstrings!(diagnostics, uri, file_info, st0_top; check_toplevel = !soft_scope)
    parse_diagnostic_directives(file_info; diagnostics)
    (; deprecated_binding_cache) = server.state
    markdown_rendering = supports(server, :textDocument, :diagnostic, :markupMessageSupport)
    iterate_toplevel_tree(st0_top) do st0
        is_cancelled(cancel_flag) && return traversal_terminator
        pos = offset_to_xy(file_info, JS.first_byte(st0))
        (; context_module, world, analyzer, postprocessor) =
            get_context_info(server.state, uri, pos; lookup_func)
        per_stmt_diagnostics!(diagnostics, candidates, uri, file_info, st0,
            context_module, world, analyzer, postprocessor;
            skip_analysis_requiring_context, allow_unused_underscore, soft_scope,
            deprecated_binding_cache, markdown_rendering)
        if !skip_analysis_requiring_context
            binding_occurrences = if lookup_func === nothing
                get_binding_occurrences!(server.state, uri, file_info, st0)
            else
                get_binding_occurrences!(server.state, uri, file_info, st0; lookup_func)
            end
            if binding_occurrences !== nothing
                update_def_used_names!(def_used_names, binding_occurrences)
                update_unresolved_names!(
                    def_used_names, context_module, world, st0, binding_occurrences)
                collect_unused_global_candidates!(unused_global_candidates, file_info,
                    st0, binding_occurrences, context_module, world)
            end
        end
    end
    skip_analysis_requiring_context ||
        update_import_used_names!(def_used_names, server.state, uri, file_info, st0_top)
    return PerFileDiagnosticsResult(
        diagnostics, candidates, unused_global_candidates, def_used_names, explicit_imports)
end

# Cached accessor for the per-file `PerFileDiagnosticsResult`. The cached `diagnostics`
# vector is treated as read-only; callers must copy before mutating (e.g. before appending
# cross-file diagnostics). The cached `undef_global_candidates` and
# `unused_global_candidates` are pre-filtered against the lowering-time world (+ analyzer
# state), so the cross-file phase only needs to filter them against the unit's
# `DefUsedNames` set. Cache misses and cancelled computations
# both return without caching; only a fully computed result is stored.
function get_per_file_diagnostics!(
        server::Server, uri::URI, file_info::FileInfo, cancel_flag::CancelFlag;
        lookup_func = nothing
    )
    cache_uri = canonical_cache_uri(server.state, uri)
    return store!(server.state.per_file_diagnostics_cache) do cache
        cached = get(cache, cache_uri, nothing)
        if cached !== nothing && cached.file_identity == file_info.identity
            return cache, cached.result
        end
        st0_top = build_syntax_tree(file_info)
        result = compute_per_file_diagnostics(
            server, uri, file_info, st0_top, cancel_flag; lookup_func)
        if is_cancelled(cancel_flag)
            return cache, result
        end
        entry = PerFileDiagnosticsCacheEntry(file_info.identity, result)
        return PerFileDiagnosticsCacheData(cache, cache_uri => entry), result
    end
end

function get_per_file_diagnostics!(
        server::Server, uri::URI, file_info::FileInfo, st0_top::SyntaxTree,
        cancel_flag::CancelFlag;
        lookup_func = nothing
    )
    cache_uri = canonical_cache_uri(server.state, uri)
    return store!(server.state.per_file_diagnostics_cache) do cache
        cached = get(cache, cache_uri, nothing)
        if cached !== nothing && cached.file_identity == file_info.identity
            return cache, cached.result
        end
        result = compute_per_file_diagnostics(
            server, uri, file_info, st0_top, cancel_flag; lookup_func)
        if is_cancelled(cancel_flag)
            return cache, result
        end
        entry = PerFileDiagnosticsCacheEntry(file_info.identity, result)
        return PerFileDiagnosticsCacheData(cache, cache_uri => entry), result
    end
end

function invalidate_per_file_diagnostics_cache!(state::ServerState, uri::URI)
    cache_uri = canonical_cache_uri(state, uri)
    store!(state.per_file_diagnostics_cache) do cache
        if haskey(cache, cache_uri)
            Base.delete(cache, cache_uri), nothing
        else
            cache, nothing
        end
    end
end

function clear_per_file_diagnostics_cache!(state::ServerState)
    store!(state.per_file_diagnostics_cache) do _
        PerFileDiagnosticsCacheData(), nothing
    end
end

# Runs the cross-file phase of lowering diagnostics: emits undef-global and unused-global
# diagnostics from cached candidates filtered against the unit's def and used names, and
# detects unused imports against the unit's used names. All consult
# `compute_def_used_names!` which is memoized per-unit on `def_used_names_cache`.
function cross_file_diagnostics!(
        diagnostics::Vector{Diagnostic}, def_used_names_cache::DefUsedNamesCache,
        server::Server, uri::URI, snapshot::Union{Nothing,DocumentSnapshot},
        per_file::PerFileDiagnosticsResult;
        cancel_flag::CancelFlag = DUMMY_CANCEL_FLAG,
        skip_context_check::Bool = false # used by tests only
    )
    search_uris = collect_search_uris(server, uri)
    mod_def_used_names = compute_def_used_names!(def_used_names_cache, server, search_uris, snapshot; cancel_flag, skip_context_check)
    is_cancelled(cancel_flag) && return diagnostics
    emit_undef_global_diagnostics!(diagnostics, per_file.undef_global_candidates, mod_def_used_names)
    if !isempty(per_file.unused_global_candidates) && reports_unused_globals(server, uri, search_uris)
        emit_unused_global_diagnostics!(
            diagnostics, per_file.unused_global_candidates, mod_def_used_names)
    end
    analyze_unused_imports!(diagnostics, def_used_names_cache, server, uri, snapshot, per_file.explicit_imports; cancel_flag, skip_context_check)
    return diagnostics
end

function toplevel_lowering_diagnostics!(
        def_used_names_cache::DefUsedNamesCache, server::Server, uri::URI,
        file_info::FileInfo, snapshot::Union{Nothing,DocumentSnapshot}, cancel_flag::CancelFlag;
        lookup_func = nothing
    )
    per_file = get_per_file_diagnostics!(server, uri, file_info, cancel_flag; lookup_func)
    is_cancelled(cancel_flag) && return per_file.diagnostics
    diagnostics = copy(per_file.diagnostics)
    if has_analyzed_context(server.state, uri; lookup_func)
        cross_file_diagnostics!(diagnostics, def_used_names_cache, server, uri, snapshot, per_file; cancel_flag)
    end
    return diagnostics
end

# The live `binding/undef/global` diagnostics report what those of full analysis report at
# exact ranges, so `get_full_diagnostics` hides the latter when the live diagnostics of the
# file had the same message as the full analysis completed, unless the configuration, which
# can tell them apart by their legacy codes, turns the former off or makes it less severe
# than the latter. Unlike the current live diagnostics, these messages keep hiding
# diagnostics fixed before the next save, and also serve clients that pull live diagnostics.
# The live diagnostics that diagnostic directives suppress still hide their duplicates, as
# the two may start on different lines, e.g. the full analysis on Julia 1.13 reports the
# line of the statement rather than that of the name.
function update_lowering_undef_globals!(server::Server, analysis_result::AnalysisResult)
    state = server.state
    def_used_names_cache = DefUsedNamesCache()
    updates = Pair{URI,Set{String}}[]
    for (uri, diagnostics) in analysis_result.uri2diagnostics
        messages = Set{String}()
        if any(d -> d.code == BINDING_UNDEF_GLOBAL_CODE, diagnostics)
            fi = @something (is_synchronized(state, uri) ? get_file_info(state, uri) :
                get_unsynced_file_info!(state, uri)) continue
            for diagnostic in compute_live_diagnostics!(def_used_names_cache, server, uri,
                    fi, #=snapshot=#nothing, DUMMY_CANCEL_FLAG; apply_directives = false)
                diagnostic.code == BINDING_UNDEF_GLOBAL_CODE || continue
                push!(messages, get_raw_message(diagnostic))
            end
        end
        push!(updates, uri => messages)
    end
    analysis_cache = load(state.analysis_manager.cache)
    store!(state.lowering_undef_globals) do data
        for (uri, messages) in updates
            data = LoweringUndefGlobalsData(data, uri => messages)
        end
        new_data = data
        for (uri, messages) in data
            if isempty(messages) || !(get(analysis_cache, uri, nothing) isa AnalysisResult)
                new_data = Base.delete(new_data, uri)
            end
        end
        return new_data, nothing
    end
end

function append_full_diagnostics!(
        diagnostics::Vector{Diagnostic}, state::ServerState, uri::URI,
        full_diagnostics::Vector{Diagnostic}, lowering_undef_globals::LoweringUndefGlobalsData
    )
    messages = get(lowering_undef_globals, uri, nothing)
    messages === nothing && return append!(diagnostics, full_diagnostics)
    root_path = isdefined(state, :root_path) ? state.root_path : nothing
    for diagnostic in full_diagnostics
        if diagnostic.code == BINDING_UNDEF_GLOBAL_CODE && get_raw_message(diagnostic) in messages
            lowering_diagnostic = Diagnostic(diagnostic; source = DIAGNOSTIC_SOURCE_LIVE)
            lowering_severity = configured_severity(lowering_diagnostic, state.config_manager, uri, root_path)
            inference_severity = configured_severity(diagnostic, state.config_manager, uri, root_path)
            if (lowering_severity !== nothing &&
                (inference_severity === nothing || lowering_severity <= inference_severity))
                continue
            end
        end
        push!(diagnostics, diagnostic)
    end
    return diagnostics
end

function configured_severity(
        diagnostic::Diagnostic, manager::ConfigManager, uri::URI, root_path::Union{Nothing,String}
    )
    applied = _apply_diagnostic_config(diagnostic, manager, uri, root_path)
    applied === missing && return nothing
    return something(applied, diagnostic).severity::DiagnosticSeverity.Ty
end

# textDocument/publishDiagnostics
# ===============================

function get_full_diagnostics(server::Server; ensure_cleared::Union{Bool,URI} = false)
    state = server.state
    uri2diagnostics = URI2Diagnostics()
    lowering_undef_globals = load(state.lowering_undef_globals)
    for (uri, analysis_info) in load(state.analysis_manager.cache)
        if analysis_info isa OutOfScope
            reason = @something analysis_info.skip_reason continue
            push!(get!(Vector{Diagnostic}, uri2diagnostics, uri),
                analysis_skipped_diagnostic(server, uri, reason))
            continue
        end
        diagnostics = get!(Vector{Diagnostic}, uri2diagnostics, uri)
        analysis_result = analysis_info
        full_diagnostics = get(analysis_result.uri2diagnostics, uri, nothing)
        if full_diagnostics !== nothing
            append_full_diagnostics!(diagnostics, state, uri, full_diagnostics, lowering_undef_globals)
        end
    end
    merge_extra_diagnostics!(uri2diagnostics, server)
    merge_workspace_live_diagnostics!(uri2diagnostics, server)
    if ensure_cleared isa URI && !haskey(uri2diagnostics, ensure_cleared)
        uri2diagnostics[ensure_cleared] = Diagnostic[]
    end
    localize_notebook_diagnostics!(uri2diagnostics, state)
    return uri2diagnostics
end

# `get_full_diagnostics` restricted to `uris` and the code cells of the notebooks among
# them, for `notify_diagnostics!(server, uris)`, which publishes nothing else.
function get_full_diagnostics(server::Server, uris::Set{URI})
    state = server.state
    target_uris = Set{URI}()
    for uri in uris
        push!(target_uris, uri)
        notebook_info = @something get_notebook_info(state, uri) continue
        for cell in notebook_info.cells
            cell.kind == NotebookCellKind.Code && push!(target_uris, cell.uri)
        end
    end
    analysis_cache = load(state.analysis_manager.cache)
    lowering_undef_globals = load(state.lowering_undef_globals)
    extra_diagnostics = load(state.extra_diagnostics)
    published = load(state.workspace_diagnostics_worker.published)
    pull = pull_diagnostics_enabled(server)
    uri2diagnostics = URI2Diagnostics()
    for uri in target_uris
        diagnostics = Diagnostic[]
        analysis_info = get(analysis_cache, uri, nothing)
        if analysis_info isa AnalysisResult
            full_diagnostics = get(analysis_info.uri2diagnostics, uri, nothing)
            full_diagnostics === nothing ||
                append_full_diagnostics!(diagnostics, state, uri, full_diagnostics, lowering_undef_globals)
        elseif analysis_info isa OutOfScope
            reason = analysis_info.skip_reason
            if reason !== nothing
                push!(diagnostics, analysis_skipped_diagnostic(server, uri, reason))
            end
        end
        for (_, extra_uri2diagnostics) in extra_diagnostics
            extra = get(extra_uri2diagnostics, uri, nothing)
            extra === nothing || append!(diagnostics, extra)
        end
        live = get(published, uri, nothing)
        if live !== nothing && !(pull && is_synchronized(state, uri))
            append!(diagnostics, live.diagnostics)
        end
        uri2diagnostics[uri] = diagnostics
    end
    localize_notebook_diagnostics!(uri2diagnostics, state)
    return uri2diagnostics
end

function merge_extra_diagnostics!(uri2diagnostics::URI2Diagnostics, server::Server)
    for (_, extra_uri2diagnostics) in load(server.state.extra_diagnostics)
        merge_diagnostics!(uri2diagnostics, extra_uri2diagnostics)
    end
    return uri2diagnostics
end

# Live diagnostics travel with the rest of the push set, since `publishDiagnostics`
# replaces everything the server reported for a URI. Open files are left out for a
# client that pulls them (see `pull_diagnostics_enabled`).
function merge_workspace_live_diagnostics!(uri2diagnostics::URI2Diagnostics, server::Server)
    state = server.state
    pull = pull_diagnostics_enabled(server)
    for (uri, live) in load(state.workspace_diagnostics_worker.published)
        pull && is_synchronized(state, uri) && continue
        append!(get!(Vector{Diagnostic}, uri2diagnostics, uri), live.diagnostics)
    end
    return uri2diagnostics
end

# The document version lets the client discard or re-anchor a publish that raced with an
# edit. It is the version the live diagnostics were computed from, never the current one:
# the other parts of a publish (`JETLS/save`, `JETLS/extra`) are not tied to a version,
# and claiming a newer text than the live part was computed for would defeat the check.
# Notebook cells get no version: their live diagnostics are computed on the notebook.
function pushed_document_version(server::Server, uri::URI)
    pull_diagnostics_enabled(server) && return nothing
    is_synchronized(server.state, uri) || return nothing
    published = load(server.state.workspace_diagnostics_worker.published)
    live = @something get(published, uri, nothing) return nothing
    return live.version
end

function merge_diagnostics!(uri2diagnostics::URI2Diagnostics, other_uri2diagnostics::URI2Diagnostics)
    for (uri, diagnostics) in other_uri2diagnostics
        append!(get!(Vector{Diagnostic}, uri2diagnostics, uri), diagnostics)
    end
    return uri2diagnostics
end

const empty_diagnostics = Diagnostic[]

"""
    notify_diagnostics!(server::Server; ensure_cleared::Union{Bool,URI} = false)

Send `textDocument/publishDiagnostics` notifications to the client. This combines
diagnostics from full-analysis with extra diagnostics provided by sources like the
test runner.

When `ensure_cleared` is a URI, guarantees that a notification is sent for that URI
even if it no longer has any diagnostics, ensuring the client clears any previously
displayed diagnostics for that URI. With `ensure_cleared=true`, also clears diagnostics
for unopened files suppressed by `diagnostic.all_files=false`, but skips files whose
cached diagnostics are empty.
"""
function notify_diagnostics!(server::Server; ensure_cleared::Union{Bool,URI} = false)
    notify_diagnostics!(server, get_full_diagnostics(server; ensure_cleared); ensure_cleared)
end

# Publishes only `uris`, each with its complete diagnostic set (empty when nothing is left).
# A notebook URI stands for its code cells, which is what the client knows.
function notify_diagnostics!(server::Server, uris::Set{URI})
    state = server.state
    uri2diagnostics = get_full_diagnostics(server, uris)
    selected = URI2Diagnostics()
    for uri in uris
        notebook_info = get_notebook_info(state, uri)
        if notebook_info === nothing
            selected[uri] = get(uri2diagnostics, uri, empty_diagnostics)
            continue
        end
        for cell in notebook_info.cells
            cell.kind == NotebookCellKind.Code || continue
            selected[cell.uri] = get(uri2diagnostics, cell.uri, empty_diagnostics)
        end
    end
    notify_diagnostics!(server, selected)
end

function notify_diagnostics!(server::Server, uri2diagnostics::URI2Diagnostics; ensure_cleared::Union{Bool,URI} = false)
    state = server.state
    all_files = get_config(state, :diagnostic, :all_files)
    root_path = isdefined(state, :root_path) ? state.root_path : nothing
    for (uri, diagnostics) in uri2diagnostics
        if !all_files && !is_synchronized(state, canonical_cache_uri(state, uri)) &&
                get_config_document(state, uri) === nothing
            if (ensure_cleared isa URI && uri == ensure_cleared) ||
                (ensure_cleared === true && !isempty(diagnostics))
                send(server, PublishDiagnosticsNotification(;
                    params = PublishDiagnosticsParams(;
                        uri,
                        diagnostics = empty_diagnostics)))
            end
            continue
        end
        apply_diagnostic_config!(diagnostics, state.config_manager, uri, root_path)
        if supports(server, :textDocument, :diagnostic, :markupMessageSupport)
            apply_markdown_message!(diagnostics)
        end
        send(server, PublishDiagnosticsNotification(;
            params = PublishDiagnosticsParams(;
                uri,
                version = pushed_document_version(server, uri),
                diagnostics)))
    end
end

function notify_temporary_diagnostics!(server::Server, temp_uri2diagnostics::URI2Diagnostics)
    uri2diagnostics = get_full_diagnostics(server)
    merge_diagnostics!(uri2diagnostics, temp_uri2diagnostics)
    notify_diagnostics!(server, uri2diagnostics)
end

clear_extra_diagnostics!(server::Server, args...) = clear_extra_diagnostics!(server.state, args...)
clear_extra_diagnostics!(state::ServerState, args...) = clear_extra_diagnostics!(state.extra_diagnostics, args...)
function clear_extra_diagnostics!(extra_diagnostics::ExtraDiagnostics, key::ExtraDiagnosticsKey)
    return store!(extra_diagnostics) do data
        if haskey(data, key)
            new_data = copy(data)
            delete!(new_data, key)
            return new_data, true
        end
        return data, false
    end
end
function clear_extra_diagnostics!(extra_diagnostics::ExtraDiagnostics, uri::URI) # bulk deletion
    return store!(extra_diagnostics) do data
        any_deleted = false
        new_data = nothing
        for key in keys(data)
            if to_uri(key) == uri
                if new_data === nothing
                    new_data = copy(data)
                end
                delete!(new_data, key)
                any_deleted |= true
            end
        end
        return something(new_data, data), any_deleted
    end
end

# Workspace diagnostics (`JETLS/live` push)
# =========================================
#
# `JETLS/live` diagnostics are pushed via `textDocument/publishDiagnostics` for open and
# unopened workspace files alike, by the worker below, unless the client pulls those of
# open files (see `textDocument/diagnostic` below).

# Scans are spaced by at least this many seconds: every keystroke in an open file is a
# change point for the file and its unit siblings, and a scan that turns out to change
# nothing still costs a walk over the workspace.
const WORKSPACE_DIAGNOSTICS_MIN_INTERVAL = 1.0

function start_workspace_diagnostics_worker!(server::Server)
    @static JETLS_DEV_MODE && @info "Starting workspace diagnostics worker"
    worker_task = server.state.workspace_diagnostics_worker.worker_task
    isassigned(worker_task) &&
        error("The server has already started a workspace diagnostics worker")
    task = Threads.@spawn :default try
        workspace_diagnostics_worker(server)
    catch err
        @error "Critical error happened in workspace diagnostics worker"
        locked_display_error(stderr, err, catch_backtrace())
    end
    worker_task[] = task
    return task
end

# A change arriving during a scan cancels it (see `schedule_workspace_diagnostics!`); the
# abandoned scan counts as a run, so the redo is spaced like any other and continuous
# typing does not keep the worker spinning. Open files are published before the rest of
# the workspace is swept (see `publish_workspace_diagnostics!`), so a cancellation mostly
# cuts that sweep short. What it computed for files whose inputs did not move is still
# published, and per-file results stay cached, so the redo only repeats the cross-file
# checks of the files the change affected.
function workspace_diagnostics_worker(server::Server)
    worker = server.state.workspace_diagnostics_worker
    last_run_time = 0.0
    while true
        wait(worker.wakeup)
        is_cancelled(worker.shutdown_flag) && break
        remaining = WORKSPACE_DIAGNOSTICS_MIN_INTERVAL - (time() - last_run_time)
        remaining > 0 && sleep(remaining)
        is_cancelled(worker.shutdown_flag) && break
        cancel_flag = CancelFlag(false)
        @atomic :release worker.cancel_flag = cancel_flag
        @tryinvokelatest publish_workspace_diagnostics!(server, cancel_flag)
        last_run_time = time()
        GC.safepoint()
    end
end

function stop_workspace_diagnostics_worker(server::Server)
    worker = server.state.workspace_diagnostics_worker
    isassigned(worker.worker_task) || return nothing
    cancel!(worker.shutdown_flag)
    cancel!(@atomic :acquire worker.cancel_flag)
    notify(worker.wakeup)
    wait(worker.worker_task[])
    return nothing
end

# The `Event` keeps the wake-up until the worker gets to it, so a change made during a
# scan is never lost.
function schedule_workspace_diagnostics!(server::Server)
    worker = server.state.workspace_diagnostics_worker
    cancel!(@atomic :acquire worker.cancel_flag)
    notify(worker.wakeup)
    return nothing
end

# Fingerprints the inputs of a file's live diagnostics: the worker skips files whose
# fingerprint did not move, and `textDocument/diagnostic` returns it as the `resultId`.
# Every unit member's text identity is folded in so a sibling edit invalidates this file's
# cached diagnostics and the cross-file analyses
# (`emit_undef_global_diagnostics!`, `emit_unused_global_diagnostics!`,
# `analyze_unused_imports!`) rerun; so are
# the `[diagnostic]` config, so a config change recomputes every file, and the module
# context of the unit (`analysis_context_hash`), so a file computed before full-analysis
# resolved its module context is recomputed once the context is known, as is a file whose
# unit is found complete or incomplete (see `reports_unused_globals`).
const LiveDiagnosticsFingerprintCache = IdDict{Dict{URI,JET.AnalyzedFileInfo},String}

function compute_live_diagnostics_fingerprint(
        server::Server, uri::URI,
        fingerprint_cache::LiveDiagnosticsFingerprintCache = LiveDiagnosticsFingerprintCache()
    )
    state = server.state
    this_uri = canonical_cache_uri(state, uri)
    analysis_info = get_analysis_info(state.analysis_manager, this_uri)
    # the files of a unit share the fingerprint, except those missing in `analyzed_file_infos`
    cache_key = analysis_info isa AnalysisResult && haskey(analysis_info.analyzed_file_infos, this_uri) ?
        analysis_info.analyzed_file_infos : nothing
    if cache_key !== nothing
        cached = get(fingerprint_cache, cache_key, nothing)
        cached !== nothing && return cached
    end
    fingerprint = compute_live_diagnostics_fingerprint(
        state, this_uri, analysis_info, #=this_fi=#nothing)
    if cache_key !== nothing
        fingerprint_cache[cache_key] = fingerprint
    end
    return fingerprint
end

function compute_live_diagnostics_fingerprint(
        state::ServerState, this_uri::URI, analysis_info::Union{Nothing,AnalysisInfo},
        this_fi::Union{Nothing,FileInfo}
    )
    search_uris = collect_search_uris(this_uri, analysis_info)
    config_hash = hash(get_config(state, :diagnostic))
    context_hash = analysis_context_hash(analysis_info)
    file_hash = zero(UInt)
    for search_uri in search_uris
        search_fi = @something begin
            search_uri == this_uri ? this_fi : nothing
        end begin
            get_file_info(state, search_uri)
        end begin
            get_unsynced_file_info!(state, search_uri)
        end continue
        file_hash ⊻= hash((search_uri, search_fi.identity))
    end
    return string(hash((file_hash, config_hash, context_hash)))
end

# Live diagnostics take only the module context and the completeness of the unit from
# full-analysis, so an analysis result that keeps them for every unit member (e.g. the
# final result following an intermediate one) leaves the fingerprint alone, just as
# `update_analysis_cache!` keeps the per-file caches then.
function analysis_context_hash(analysis_info::Union{Nothing,AnalysisInfo})
    if analysis_info isa AnalysisResult
        context_hash = hash(analysis_info.complete)
        for (analyzed_uri, analyzed_file_info) in analysis_info.analyzed_file_infos
            context_hash ⊻= hash((analyzed_uri, analyzed_file_info.module_range_infos))
        end
        return context_hash
    elseif analysis_info isa OutOfScope
        return hash(analysis_info.module_context)
    else
        return zero(UInt)
    end
end

# Computes the raw live diagnostics of a file. Falls back to parsed-stream diagnostics
# when the file has parse errors, otherwise runs the lowering-based analyses and reports
# any parse warnings alongside them, without those that diagnostic directives suppress and
# with the unfulfilled expectations of the directives unless `apply_directives=false`.
function compute_live_diagnostics!(
        def_used_names_cache::DefUsedNamesCache, server::Server, uri::URI, fi::FileInfo,
        snapshot::Union{Nothing,DocumentSnapshot}, cancel_flag::CancelFlag;
        lookup_func = nothing, apply_directives::Bool = true
    )
    JS.any_error(fi.parsed_stream) && return parsed_stream_to_diagnostics(fi)
    diagnostics = toplevel_lowering_diagnostics!(
        def_used_names_cache, server, uri, fi, snapshot, cancel_flag; lookup_func)
    if !isempty(fi.parsed_stream.diagnostics)
        # `diagnostics` may be the per-file cache's own vector
        diagnostics = append!(parsed_stream_to_diagnostics(fi), diagnostics)
    end
    apply_directives || return diagnostics
    # without the module context of full analysis, live analysis skips the analyses that
    # need it and cannot expand macros, so its diagnostics do not tell what it would report
    judged = !is_cancelled(cancel_flag) && has_analyzed_context(server.state, uri; lookup_func)
    judged || return apply_diagnostic_directives(diagnostics, fi)
    judged_source = DIAGNOSTIC_SOURCE_LIVE
    judged_codes = LIVE_JUDGED_CODES
    if !(isnothing(findfirst(codeunits(BINDING_UNUSED_GLOBAL_CODE), fi.parsed_stream.textbuf)) ||
         reports_unused_globals(server, uri, collect_search_uris(server, uri)))
        judged_codes = LIVE_JUDGED_CODES_WITHOUT_UNUSED_GLOBAL
    end
    return apply_diagnostic_directives(diagnostics, fi; judged_source, judged_codes)
end

# Rescans the workspace, recomputes the files whose fingerprint moved, and republishes
# those whose diagnostics actually changed, plus the files whose diagnostics have to go
# away (deleted, closed with `all_files=false`, or out of every analysis unit). A sibling
# edit moves the fingerprint of every file in its unit, so most recomputations reproduce
# the previous diagnostics; the `Diagnostic` equality is far cheaper than serializing the
# publish and having the client re-merge it. An open file is republished whenever its
# document version moved, even with the same diagnostics: the client may have discarded
# the previous publish as out of date, and the suppression would otherwise never retry
# it. Each publish carries the file's complete diagnostic set, since `publishDiagnostics`
# replaces everything the server reported for a URI.
#
# Open files are recomputed, stored and published before the rest of the workspace. The
# next keystroke then cancels only the sweep over the unopened files, and the file being
# edited is not held back by a sweep that grows with the workspace. A cancelled phase
# still stores and publishes the results that the change did not make stale
# (`retain_current_live_diagnostics!`).
function publish_workspace_diagnostics!(server::Server, cancel_flag::CancelFlag)
    state = server.state
    worker = state.workspace_diagnostics_worker
    published = load(worker.published)
    pull = pull_diagnostics_enabled(server)
    # `all_files=false` silences unopened files only; the scan forgets them (and clears
    # them once more after `handle_lsp_config_change!` did).
    all_files = get_config(state, :diagnostic, :all_files)
    uris_to_search = all_files ? collect_workspace_uris(server) : Set{URI}()
    if !pull
        # open files outside every analysis unit still get their syntax diagnostics;
        # notebooks are keyed by the notebook URI, and `notify_diagnostics!` localizes them
        union!(uris_to_search, keys(load(state.file_cache)))
    end
    open_uris = Set{URI}()
    unopened_uris = Set{URI}()
    for uri in uris_to_search
        if !is_synchronized(state, uri)
            push!(unopened_uris, uri)
        elseif !pull # otherwise served by `textDocument/diagnostic`
            push!(open_uris, uri)
        end
    end
    fingerprint_cache = LiveDiagnosticsFingerprintCache()
    def_used_names_cache = DefUsedNamesCache()
    for uris in (open_uris, unopened_uris)
        updates = Dict{URI,WorkspaceLiveDiagnostics}()
        changed = Set{URI}()
        completed = recompute_live_diagnostics!(updates, changed, server, uris, published,
            fingerprint_cache, def_used_names_cache, cancel_flag)
        if !completed
            is_cancelled(worker.shutdown_flag) && return nothing
            retain_current_live_diagnostics!(updates, changed, server)
        end
        if !isempty(updates)
            store!(worker.published) do current
                for (uri, live) in updates
                    current = WorkspaceLiveDiagnosticsData(current, uri => live)
                end
                current, nothing
            end
            isempty(changed) || notify_diagnostics!(server, changed)
        end
        completed || return nothing
    end
    removals = Set{URI}()
    for uri in keys(published)
        gone = if is_synchronized(state, uri)
            pull || get_file_info(state, uri) === nothing
        else
            get_unsynced_file_info!(state, uri) === nothing
        end
        (!(uri in uris_to_search) || gone) && push!(removals, uri)
    end
    isempty(removals) && return nothing
    store!(worker.published) do current
        for uri in removals
            haskey(current, uri) && (current = Base.delete(current, uri))
        end
        current, nothing
    end
    # A removed entry of a file that `all_files=false` silences is cleared on the client
    # all the same: a publish of the scan that raced with `didClose` may have landed after
    # the clearing publish of the close. Any other removal republishes what is left of the
    # file (`JETLS/save` and `JETLS/extra`), as a file handed over to the client's pull
    # must keep those.
    changed = Set{URI}()
    for uri in removals
        if all_files || is_synchronized(state, canonical_cache_uri(state, uri))
            push!(changed, uri)
        else
            send(server, PublishDiagnosticsNotification(;
                params = PublishDiagnosticsParams(; uri, diagnostics = empty_diagnostics)))
        end
    end
    isempty(changed) || notify_diagnostics!(server, changed)
    nothing
end

# After a cancellation, keeps only the results whose inputs did not move since they were
# computed, typically those of analysis units other than the one being edited: they are
# not stale, so they are stored and published rather than recomputed by the redo. The
# fingerprints are taken afresh, since the scan's `LiveDiagnosticsFingerprintCache` still
# holds the ones from before the change that cancelled it.
function retain_current_live_diagnostics!(
        updates::Dict{URI,WorkspaceLiveDiagnostics}, changed::Set{URI}, server::Server
    )
    fingerprint_cache = LiveDiagnosticsFingerprintCache()
    for uri in collect(keys(updates))
        fingerprint = compute_live_diagnostics_fingerprint(server, uri, fingerprint_cache)
        fingerprint == updates[uri].fingerprint && continue
        delete!(updates, uri)
        delete!(changed, uri)
    end
    return updates
end

# Recomputes the files of `uris` whose fingerprint moved into `updates`, and collects into
# `changed` those to republish. Returns `false` when cancelled; `updates` then holds the
# files fully computed before the cancellation.
function recompute_live_diagnostics!(
        updates::Dict{URI,WorkspaceLiveDiagnostics}, changed::Set{URI},
        server::Server, uris::Set{URI}, published::WorkspaceLiveDiagnosticsData,
        fingerprint_cache::LiveDiagnosticsFingerprintCache,
        def_used_names_cache::DefUsedNamesCache, cancel_flag::CancelFlag
    )
    state = server.state
    for uri in uris
        is_cancelled(cancel_flag) && return false
        synchronized = is_synchronized(state, uri)
        # The fingerprint is taken before the inputs it covers. An edit landing in
        # between then leaves the stored fingerprint behind the text, and the next scan
        # (already scheduled by that edit) recomputes the file; a fingerprint taken after
        # the inputs could instead match that scan and pin the stale diagnostics.
        fingerprint = compute_live_diagnostics_fingerprint(server, uri, fingerprint_cache)
        prev = get(published, uri, nothing)
        prev !== nothing && prev.fingerprint == fingerprint && continue
        fi = @something if synchronized
            get_file_info(state, uri)
        else
            get_unsynced_file_info!(state, uri)
        end continue # cleaned up by the caller with the other stale entries
        diagnostics = compute_live_diagnostics!(
            def_used_names_cache, server, uri, fi, #=snapshot=#nothing, cancel_flag)
        is_cancelled(cancel_flag) && return false
        version = synchronized ? fi.version : nothing
        updates[uri] = WorkspaceLiveDiagnostics(fingerprint, version, diagnostics)
        if prev !== nothing && prev.version == version && prev.diagnostics == diagnostics
            continue
        end
        push!(changed, uri)
    end
    return true
end

# Hand live diagnostics over to the client's pull, and restore cached full-analysis
# diagnostics suppressed while the file was closed: a generation cache hit will not
# publish them again. Combine both changes into a single publish for this file only.
function notify_diagnostics_on_open!(server::Server, uri::URI)
    state = server.state
    cleared = pull_diagnostics_enabled(server) && forget_workspace_live_diagnostics!(state, uri)
    cached = !get_config(state, :diagnostic, :all_files) &&
        get_analysis_info(state.analysis_manager, uri) isa AnalysisResult
    (cleared || cached) && notify_diagnostics!(server, Set{URI}((uri,)))
    nothing
end

function forget_workspace_live_diagnostics!(state::ServerState, uri::URI)
    return store!(state.workspace_diagnostics_worker.published) do data
        haskey(data, uri) || return data, false
        Base.delete(data, uri), true
    end
end

# textDocument/diagnostic
# =======================
#
# Offered only when the `pull_diagnostics` initialization option is set. Pulling splits
# the same diagnostics between a client-managed set (open files) and a server-managed one
# (unopened files), which cannot be kept consistent across clients in general; a client
# integration opts in when it is known to manage the pulled set by its editor state,
# which the VSCode extension does by clearing it when a tab closes, something the server
# cannot tell from `textDocument/didClose`. The worker above then leaves open files out,
# handing a file over on open (`notify_diagnostics_on_open!`) and back on close (the
# next scan), and change points ask the client to re-pull (`request_diagnostic_refresh!`).

pull_diagnostics_enabled(server::Server) =
    get_init_option(server.state.init_options, :pull_diagnostics) &&
    getcapability(server, :textDocument, :diagnostic) !== nothing

const DIAGNOSTIC_REGISTRATION_ID = "jetls-diagnostic"
const DIAGNOSTIC_REGISTRATION_METHOD = "textDocument/diagnostic"

function diagnostic_options()
    return DiagnosticOptions(;
        identifier = "JETLS/diagnostic",
        interFileDependencies = true,
        workspaceDiagnostics = false)
end

function diagnostic_registration()
    (; identifier, interFileDependencies, workspaceDiagnostics) = diagnostic_options()
    return Registration(;
        id = DIAGNOSTIC_REGISTRATION_ID,
        method = DIAGNOSTIC_REGISTRATION_METHOD,
        registerOptions = DiagnosticRegistrationOptions(;
            documentSelector = DEFAULT_DOCUMENT_SELECTOR,
            identifier,
            interFileDependencies,
            workspaceDiagnostics)
    )
end

function handle_DocumentDiagnosticRequest(
        server::Server, msg::DocumentDiagnosticRequest,
        snapshot::Union{Nothing,DocumentSnapshot}, cancel_flag::CancelFlag
    )
    if snapshot === nothing
        return send(server, DocumentDiagnosticResponse(;
            id = msg.id,
            result = RelatedFullDocumentDiagnosticReport(; items = empty_diagnostics)))
    end
    uri = msg.params.textDocument.uri
    resultId = compute_live_diagnostics_fingerprint(server, snapshot)
    if msg.params.previousResultId == resultId
        return send(server,
            DocumentDiagnosticResponse(;
                id = msg.id,
                result = RelatedUnchangedDocumentDiagnosticReport(; resultId)))
    end
    if is_cancelled(cancel_flag)
        return send(server, DocumentDiagnosticResponse(; id = msg.id, result = nothing, error = request_cancelled_error()))
    end
    def_used_names_cache = DefUsedNamesCache()
    diagnostics = compute_live_diagnostics!(
        def_used_names_cache, server, snapshot.cache_uri, snapshot.fi, snapshot, cancel_flag)
    if is_cancelled(cancel_flag)
        return send(server, DocumentDiagnosticResponse(; id = msg.id, result = nothing, error = request_cancelled_error()))
    end
    root_path = isdefined(server.state, :root_path) ? server.state.root_path : nothing
    diagnostics = postprocess_pull_diagnostics(server, uri, snapshot, diagnostics, root_path)
    return send(server,
        DocumentDiagnosticResponse(;
            id = msg.id,
            result = RelatedFullDocumentDiagnosticReport(;
                resultId,
                items = diagnostics)))
end

# `textDocument/diagnostic` computes the requested document from its snapshot, so the
# snapshot's identity stands for the document in place of the current one.
function compute_live_diagnostics_fingerprint(server::Server, snapshot::DocumentSnapshot)
    state = server.state
    this_uri = snapshot.cache_uri
    analysis_info = get_analysis_info(state.analysis_manager, this_uri)
    return compute_live_diagnostics_fingerprint(state, this_uri, analysis_info, snapshot.fi)
end

# Applies config-based filtering, notebook localization, and markdown rendering for
# `textDocument/diagnostic` (`notify_diagnostics!` does the same for pushed diagnostics).
function postprocess_pull_diagnostics(
        server::Server, uri::URI, snapshot::DocumentSnapshot, diagnostics::Vector{Diagnostic},
        root_path::Union{Nothing,String},
    )
    state = server.state
    apply_diagnostic_config!(diagnostics, state.config_manager, uri, root_path)
    notebook = snapshot.notebook
    if notebook !== nothing && uri != snapshot.cache_uri
        diagnostics = localize_notebook_diagnostics(state, notebook, uri, diagnostics)
    end
    if supports(server, :textDocument, :diagnostic, :markupMessageSupport)
        apply_markdown_message!(diagnostics)
    end
    return diagnostics
end

# workspace/diagnostic/refresh
# ============================

struct DiagnosticRefreshRequestCaller <: RequestCaller end

# Reschedules the push and, for a client that pulls open files, asks it to re-pull them.
function request_diagnostic_refresh!(server::Server)
    schedule_workspace_diagnostics!(server)
    pull_diagnostics_enabled(server) || return nothing
    supports(server, :workspace, :diagnostics, :refreshSupport) || return nothing
    id = unique_id("WorkspaceDiagnosticRefreshRequest")
    addrequest!(server, id=>DiagnosticRefreshRequestCaller())
    return send(server, WorkspaceDiagnosticRefreshRequest(; id))
end

function handle_diagnostic_refresh_response(
        server::Server, msg::Dict{Symbol,Any}, ::DiagnosticRefreshRequestCaller
    )
    if handle_response_error(server, msg, "refresh diagnostics")
    else
        # just valid request response cycle
    end
end
