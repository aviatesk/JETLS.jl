module test_diagnostics

include("setup.jl")
include("jsjl-utils.jl")

using Test
using JETLSCore
using JETLSCore: JL, JS
using JETLSCore.LSP
using JETLSCore.URIs2
using JETLSCore.Glob

const BYTE_PRECISE_LOCATIONS = isdefined(JETLSCore.CC, :source_location) &&
    isdefinedglobal(Base, :JuliaLowering) && Core._lower === Base.JuliaLowering.core_lowering_hook

chars_range(line, char1, char2) =
    Range(; start = Position(; line, character=char1), var"end" = Position(; line, character=char2))

@testset "syntax error diagnostics" begin
    # Test with code that has syntax errors
    script_code = """
    function foo()
        x = 1
        if x > 0
            println("Positive")
        # Missing end
    end
    """

    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server, writereadmsg, readmsg)
            # full-analysis does not report syntax errors as `JETLS/save` diagnostics
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            @test !any(raw_res.params.diagnostics) do d
                d.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
            end

            # the live scan pushes them for the open file, tagged with its version
            params = scan_live_diagnostics!(server, readmsg)[uri]
            @test params.version == 1
            @test any(d -> d.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE, params.diagnostics)
            @test all(d -> d.code == JETLSCore.SYNTAX_PARSE_ERROR_CODE, params.diagnostics)
        end
    end

    # nor the syntax errors from lowering the code recovered from them
    let script_code = """
        x = 1
        )
        y = sin(x)
        """
        withscript(script_code) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; writereadmsg)
                (; raw_res) = writereadmsg(
                    make_DidOpenTextDocumentNotification(uri, script_code))
                @test raw_res isa PublishDiagnosticsNotification
                @test !any(raw_res.params.diagnostics) do d
                    d.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                end
            end
        end
    end

    # but the syntax errors from lowering code without parse errors are still reported
    let script_code = """
        f(x, x) = x
        y = 1
        )
        """
        withscript(script_code) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; writereadmsg)
                (; raw_res) = writereadmsg(
                    make_DidOpenTextDocumentNotification(uri, script_code))
                @test raw_res isa PublishDiagnosticsNotification
                @test any(raw_res.params.diagnostics) do d
                    d.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                        d.code == JETLSCore.CODE_LOADING_ERROR_CODE && d.range.start.line == 0
                end
            end
        end
    end
end

@testset "syntax warning diagnostics" begin
    script_code = """
    x = 1e-400
    function foo()
        y = 1
        return nothing
    end
    """

    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server, writereadmsg, readmsg)
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification

            params = scan_live_diagnostics!(server, readmsg)[uri]
            let diag = only(filter(d -> d.code == JETLSCore.SYNTAX_PARSE_WARNING_CODE, params.diagnostics))
                @test diag.severity == DiagnosticSeverity.Warning
                @test diag.range.start.line == 0
            end
            @test !any(d -> d.code == JETLSCore.SYNTAX_PARSE_ERROR_CODE, params.diagnostics)
            # parse warnings don't short-circuit the lowering-based analyses
            @test any(d -> d.code == JETLSCore.BINDING_UNUSED_LOCAL_CODE, params.diagnostics)
        end
    end
end

@testset "top-level error diagnostic" begin
    # Test with code that has syntax errors
    scriptcode = """
    include("nonexistent.jl")
    """

    # Use withscript to create a temporary file and run the test
    withscript(scriptcode) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, scriptcode))

            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri

            found_diagnostic = false
            for diag in raw_res.params.diagnostics
                if (diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                    diag.range.start.line == 0)
                    found_diagnostic = true
                    break
                end
            end
            @test found_diagnostic
        end
    end
end

function analyze_concretization(
        code::String, filename::String;
        mode::Symbol = :script,
        timeout::Union{Float64,String} = JETLSCore.JET.DEFAULT_CONCRETIZATION_TIMEOUT,
        pattern::Union{Nothing,String} = nothing
    )
    server = JETLSCore.Server()
    uri = filepath2uri(filename)
    entry = mode === :script ? JETLSCore.ScriptAnalysisEntry(uri) :
        JETLSCore.PackageSourceAnalysisEntry(dirname(filename), uri, Base.PkgId(@__MODULE__))
    request = JETLSCore.AnalysisRequest(
        entry, uri, #=generation=#1, #=token=#nothing, #=notify=#false)
    execution = JETLSCore.AnalysisExecution(request, #=prev_result=#nothing)
    interp = JETLSCore.LSInterpreter(server, execution)
    try
        @test JETLSCore.getjetconfigs(server, entry)[:concretization_timeout] == JETLSCore.JET.DEFAULT_CONCRETIZATION_TIMEOUT
        full_analysis = Dict{String,Any}("concretization_timeout" => timeout)
        if pattern !== nothing
            server.state.root_path = dirname(filename)
            full_analysis["concretization_patterns"] = Any[
                Dict{String,Any}("pattern" => pattern)]
        end
        settings = Dict{String,Any}("full_analysis" => full_analysis)
        JETLSCore.store_lsp_config!(JETLSCore.ConfigChangeTracker(), server, settings, "test")
        jetconfigs = JETLSCore.getjetconfigs(server, entry)
        @test jetconfigs[:concretization_timeout] == (timeout == "inf" ? Inf : timeout)
        context = Module(gensym(:ConcretizationTimeout))
        result = JETLSCore.JET.analyze_and_report_text!(interp, code, filename;
            jetconfigs...,
            context,
            virtualize = false,
            analyze_from_definitions = false)
        return (; result, context)
    finally
        close(server.endpoint)
        close(server.message_queue)
    end
end

@testset HierarchicalTestSet "concretization timeout diagnostic" begin
    for mode in (:script, :package), timeout in (0.1, "inf")
        filename = joinpath(@__DIR__, "concretization-timeout.jl")
        # Each iteration exceeds the timeout, but the loop also terminates if
        # timeout handling regresses. `@eval` forces the sleep to run concretely.
        code = """
            for _ in 1:3
                @eval begin
                    sleep(0.2)
                    timeout_fixture() = nothing
                end
            end
            """
        (; result) = suppress_overwrite_warnings() do
            analyze_concretization(code, filename; mode, timeout)
        end
        if timeout == "inf"
            @test isnothing(result.res.toplevel_error_report)
            continue
        end
        report = result.res.toplevel_error_report
        @test report isa JETLSCore.JET.ConcretizationTimeoutErrorReport
        @test report.timeout == timeout
        if mode === :script
            # the `@eval`ed code is interpreted, so the timeout stops inside `sleep`
            @test any(sf -> sf.func === :sleep, report.st)
            @test any(sf -> sf.func === Symbol("top-level scope"), report.st)
        else
            @test isempty(report.st)
        end
        @test report.file == filename
        @test report.line == 1
        @test isempty(result.res.inference_error_reports)

        uri = filepath2uri(filename)
        postprocessor = JETLSCore.JET.PostProcessor(result.res.actual2virtual)
        for markdown_rendering in (false, true)
            uri2diagnostics = JETLSCore.URI2Diagnostics(uri => Diagnostic[])
            JETLSCore.jet_result_to_diagnostics!(uri2diagnostics, result,
                Base.get_world_counter(), postprocessor; markdown_rendering)
            diag = only(uri2diagnostics[uri])
            @test diag.code == JETLSCore.CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE
            @test diag.severity == DiagnosticSeverity.Error
            @test diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
            @test diag.range == JETLSCore.line_range(report.line)
            @test occursin(string(timeout), diag.message)
            @test occursin("`concretization_timeout`", first(eachsplit(diag.message, '\n')))
            mode === :script && @test occursin("sleep", diag.message)
        end
    end

    @testset "caught error in interpreted callee" begin
        code = """
            function guarded()
                local callee
                try
                    callee(1, 2, 3)
                catch err
                    err isa UndefVarError || rethrow()
                    return Any
                end
            end
            struct Guarded <: guarded() end
            """
        filename = joinpath(@__DIR__, "concretization-guarded.jl")
        (; result, context) = analyze_concretization(code, filename)
        @test isnothing(result.res.toplevel_error_report)
        @test isdefined(context, :Guarded)
    end

    @testset "callee timeout stack" begin
        for (mode, pattern) in ((:script, nothing), (:package, nothing),
                                (:script, "struct Timed <: drive() end")),
            timeout in (0.1, "inf")

            filename = joinpath(@__DIR__, "concretization-callee-timeout.jl")
            # Interpreted `Core.eval` can stop inside `sleep` before the marker.
            # Pattern-selected and package-mode calls run natively and must finish
            # before timing out.
            code = """
                function inner()
                    Core.eval(@__MODULE__, :(sleep(0.2)))
                    Core.eval(@__MODULE__, :(completed = true))
                    return Any
                end
                drive() = inner()
                struct Timed <: drive() end
                """
            (; result, context) = analyze_concretization(code, filename; mode, timeout, pattern)
            native = mode === :package || pattern !== nothing
            @test Base.invokelatest(isdefined, context, :completed) == (native || timeout == "inf")
            @test isempty(result.res.inference_error_reports)
            if timeout == "inf"
                @test isnothing(result.res.toplevel_error_report)
                @test isdefined(context, :Timed)
                continue
            end
            report = result.res.toplevel_error_report
            @test report isa JETLSCore.JET.ConcretizationTimeoutErrorReport
            @test report.timeout == timeout
            @test report.file == filename
            @test report.line == 7
            if native
                @test isempty(report.st)
            else
                @test any(frame -> frame.func === :inner && String(frame.file) == filename, report.st)
                @test any(frame -> frame.func === :drive && String(frame.file) == filename, report.st)
            end

            uri = filepath2uri(filename)
            uri2diagnostics = JETLSCore.URI2Diagnostics(uri => Diagnostic[])
            postprocessor = JETLSCore.JET.PostProcessor(result.res.actual2virtual)
            JETLSCore.jet_result_to_diagnostics!(uri2diagnostics, result, Base.get_world_counter(), postprocessor)
            diag = only(uri2diagnostics[uri])
            @test diag.code == JETLSCore.CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE
            @test diag.severity == DiagnosticSeverity.Error
            @test diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
            @test diag.range == JETLSCore.line_range(report.line)
            @test occursin(string(timeout), diag.message)
            @test !occursin("```", diag.message)
            if !native
                @test occursin("inner", diag.message)
                @test occursin("drive", diag.message)
                @test occursin(basename(filename), diag.message)
            end
        end
    end
end

is_live_undef_global(diagnostic::Diagnostic) =
    diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE &&
    diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
is_saved_undef_global(diagnostic::Diagnostic) =
    diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE &&
    diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE

function get_open_diagnostics(
        root_path::AbstractString, script_path::AbstractString, code::AbstractString;
        settings = nothing
    )
    uri = filepath2uri(script_path)
    rootUri = filepath2uri(root_path)
    diagnostics = Diagnostic[]
    withserver(; rootUri, settings) do (; writereadmsg)
        (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, code))
        @test raw_res isa PublishDiagnosticsNotification
        append!(diagnostics, raw_res.params.diagnostics)
    end
    return diagnostics
end

# Modified version of the MRE for aviatesk/JETLS.jl#464
# Type definitions require the branch condition's concrete value, unlike global assignments.
const missing_concretization_code = """
USE_PULSE = false

if USE_PULSE
    struct Pulse end
else
    struct NoPulse end
end
"""

function get_included_diagnostics(
        root_path::AbstractString, main_path::AbstractString,
        included_path::AbstractString, settings
    )
    main_uri = filepath2uri(main_path)
    included_uri = filepath2uri(included_path)
    rootUri = filepath2uri(root_path)
    diagnostics = Diagnostic[]
    withserver(; rootUri, settings) do (; writereadmsg)
        (; raw_res) = writereadmsg(
            make_DidOpenTextDocumentNotification(main_uri, read(main_path, String));
            read=2)
        included_response = only(filter(raw_res) do response
            return response isa PublishDiagnosticsNotification &&
                response.params.uri == included_uri
        end)
        append!(diagnostics, included_response.params.diagnostics)
    end
    return diagnostics
end

unwrapped_message(diag::Diagnostic) = join(split(diag.message), ' ')

function concretization_settings(path::Union{Nothing,String} = nothing)
    pattern = Dict{String,Any}("pattern" => "USE_PULSE = x_")
    path === nothing || (pattern["path"] = path)
    return Dict{String,Any}(
        "full_analysis" => Dict{String,Any}(
            "concretization_patterns" => Any[pattern]))
end

@testset HierarchicalTestSet "missing concretization diagnostic" begin
    @testset "`missing_concretization_data` preserves assignment syntax" begin
        for (expression, expected) in (
                (:(RandomType::DataType = rand((Bool, Int))), "RandomType::DataType = x_"),
                (:(global RandomType = rand((Bool, Int))), "global RandomType = x_"),
                (:(const RandomType = rand((Bool, Int))), "const RandomType = x_"),
                (:(outer = RandomType = rand((Bool, Int))), "outer = (RandomType = x_)"),
                # non-standard names need `var"..."` quoting to stay parseable
                (Expr(:(=), Symbol("USE PULSE"), :(rand(Bool))), "var\"USE PULSE\" = x_"),
            )
            assignment = JETLSCore.JET.toplevel_assignment(expression, "config.jl", 1)
            report = JETLSCore.JET.MissingConcretizationErrorReport(
                false, GlobalRef(Main, :RandomType), assignment, "use.jl", 1)
            data = JETLSCore.missing_concretization_data(report)
            @test data.pattern == expected
            # JET strips line numbers off configured patterns before matching
            @test JETLSCore.JET.striplines(Meta.parse(data.pattern)) == assignment.pattern
            @test data.assignment_file == "config.jl"
        end
        # no pattern could be derived: no `data`, hence no quick fix
        let assignment = JETLSCore.JET.toplevel_assignment(
                :(let; global RandomType = rand(Bool); end), "config.jl", 1)
            @test assignment.pattern === nothing
            report = JETLSCore.JET.MissingConcretizationErrorReport(
                false, GlobalRef(Main, :RandomType), assignment, "use.jl", 1)
            @test JETLSCore.missing_concretization_data(report) === nothing
        end
        let report = JETLSCore.JET.MissingConcretizationErrorReport(
                false, GlobalRef(Main, :RandomType), nothing, "use.jl", 1)
            @test JETLSCore.missing_concretization_data(report) === nothing
        end
    end

    @testset "conditional global assignments do not require concretization" begin
        for code in (
                # # aviatesk/JETLS.jl#464
                """
                USE_PULSE = false

                if USE_PULSE
                    SIMULATE = false
                else
                    SIMULATE = true
                end
                """,
                """
                let
                    global USE_PULSE = rand(Bool)
                end

                if USE_PULSE
                    SIMULATE = false
                else
                    SIMULATE = true
                end
                """,
            )
            mktempdir() do dir
                script_path = joinpath(dir, "issue464.jl")
                write(script_path, code)
                diagnostics = get_open_diagnostics(dir, script_path, code)
                @test !any(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics)
            end
        end
    end

    @testset "diagnostic reported for unconcretized global" begin
        mktempdir() do dir
            script_path = joinpath(dir, "conditional-types.jl")
            expected_path = uri2filename(filepath2uri(script_path))
            write(script_path, missing_concretization_code)
            diagnostics = get_open_diagnostics(dir, script_path, missing_concretization_code)
            diag = only(filter(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics))
            @test diag.data isa MissingConcretizationData
            @test diag.data.name == "USE_PULSE"
            @test diag.data.pattern == "USE_PULSE = x_"
            @test JETLSCore.paths_equal(diag.data.assignment_file, script_path)
            summary, _ = split(diag.message, "\n\n"; limit=2)
            @test endswith(summary, "must have a concrete value for JETLS top-level analysis.")
            @test !occursin('\n', summary)
            message = unwrapped_message(diag)
            @test occursin("assignment at `$expected_path:1`", message)
            @test occursin("`full_analysis.concretization_patterns`", message)
            @test occursin("`.JETLSConfig.toml`", message)
            @test occursin("preferred quick fix", message)
            @test occursin("derived pattern `USE_PULSE = x_`", message)
            @test !occursin("report_file", message)
        end
    end

    # writing a pattern that covers the enclosing statement is left to the user, so no
    # `data` is attached and no quick fix is offered; the message still locates it
    @testset "no `data` when no pattern can be derived" begin
        mktempdir() do dir
            script_path = joinpath(dir, "nested.jl")
            expected_path = uri2filename(filepath2uri(script_path))
            code = """
                let
                    global USE_PULSE = rand(Bool)
                end

                if USE_PULSE
                    struct Pulse end
                else
                    struct NoPulse end
                end
                """
            write(script_path, code)
            diagnostics = get_open_diagnostics(dir, script_path, code)
            diag = only(filter(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics))
            @test diag.data === nothing
            message = unwrapped_message(diag)
            @test occursin("`.JETLSConfig.toml` manually", message)
            @test occursin("could not derive a safe pattern", message)
            # the `let` statement, while the diagnostic is anchored at the use site
            @test occursin("assignment at `$expected_path:1`", message)
            @test diag.range.start.line == 4
        end
    end

    @testset "suppressed by `.JETLSConfig.toml`" begin
        mktempdir() do dir
            script_path = joinpath(dir, "conditional-types.jl")
            write(script_path, missing_concretization_code)
            write(joinpath(dir, ".JETLSConfig.toml"), """
                [[full_analysis.concretization_patterns]]
                pattern = "USE_PULSE = x_"
                """)
            diagnostics = get_open_diagnostics(dir, script_path, missing_concretization_code)
            @test !any(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics)
        end
    end

    @testset "suppressed by LSP settings" begin
        mktempdir() do dir
            script_path = joinpath(dir, "conditional-types.jl")
            write(script_path, missing_concretization_code)
            settings = concretization_settings("conditional-types.jl")
            diagnostics = get_open_diagnostics(dir, script_path, missing_concretization_code; settings)
            @test !any(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics)
        end
    end

    @testset "pattern `path` scoping with `include`" begin
        mktempdir() do dir
            main_path = joinpath(dir, "main.jl")
            included_path = joinpath(dir, "config.jl")
            write(main_path, "include(\"config.jl\")\n")
            write(included_path, missing_concretization_code)

            @testset "path of the includer does not match" begin
                diagnostics = get_included_diagnostics(dir, main_path, included_path, concretization_settings("main.jl"))
                @test any(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics)
            end

            @testset "path of the included file matches" begin
                diagnostics = get_included_diagnostics(dir, main_path, included_path, concretization_settings("config.jl"))
                @test !any(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics)
            end
        end
    end

    @testset "configured patterns do not apply outside the workspace" begin
        mktempdir() do dir
            workspace = joinpath(dir, "workspace")
            mkpath(workspace)
            main_path = joinpath(workspace, "main.jl")
            included_path = joinpath(dir, "config.jl")
            write(main_path, "include($(repr(included_path)))\n")
            write(included_path, missing_concretization_code)
            for settings in (
                    concretization_settings(),
                    concretization_settings(replace(included_path, '\\' => '/')),
                )
                diagnostics = get_included_diagnostics(workspace, main_path, included_path, settings)
                @test any(d -> d.code == JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE, diagnostics)
            end
        end
    end
end

@testset "inference diagnostic (script analysis)" begin
    scriptcode = """
    struct MyStruct
        property::Int
    end
    function field_error()
        x = MyStruct(42)
        return x.propert  # FieldError: type `MyStruct` has no field `propert`, available fields: `property` (JETLS field/read/missing)
    end
    mutable struct MyMutableStruct
        property::Int
    end
    function field_write_error()
        x = MyMutableStruct(42)
        x.propert = 0  # FieldError: type `MyMutableStruct` has no field `propert`, available fields: `property` (JETLS field/write/missing)
        return x
    end
    function readonly_field_write_error()
        x = MyStruct(42)
        x.property = 0  # immutable struct of type `MyStruct` cannot be changed (JETLS field/write/readonly)
        return x
    end

    f32(x::Float32) = sin(x) + cos(x)
    call_f32(x) = f32(x)
    function main32()
        x = rand()
        @show call_f32(x) # no matching method found `f32(::Float64)` (JETLS call/no-method)
    end
    """

    # Use withscript to create a temporary file and run the test
    withscript(scriptcode) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, scriptcode))

            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri

            found_diagnostic1 = found_diagnostic2 = found_diagnostic3 = found_diagnostic4 = false
            for diag in raw_res.params.diagnostics
                if diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                    if diag.code == JETLSCore.FIELD_READ_MISSING_CODE && occursin("type `MyStruct` has no field `propert`, available fields: `property`", diag.message)
                        found_diagnostic1 = true
                    elseif diag.code == JETLSCore.FIELD_WRITE_MISSING_CODE && occursin("type `MyMutableStruct` has no field `propert`, available fields: `property`", diag.message)
                        found_diagnostic3 = diag.range.start.line == 12
                    elseif diag.code == JETLSCore.FIELD_WRITE_READONLY_CODE && occursin("immutable struct of type `MyStruct` cannot be changed", diag.message)
                        found_diagnostic4 = diag.range.start.line == 17
                    elseif diag.code == JETLSCore.CALL_NO_METHOD_CODE && occursin("no matching method found `f32(::Float64)`", diag.message)
                        related2 = something(diag.relatedInformation, DiagnosticRelatedInformation[])
                        related_messages2 = map(info -> info.message, related2)
                        found_diagnostic2 = only(related_messages2) == "entry: main32()"
                    end
                end
            end
            @test found_diagnostic1
            @test found_diagnostic2
            @test found_diagnostic3
            @test found_diagnostic4
        end
    end
end

@testset "`jet_frame_to_range`" begin
    path = abspath("script.jl")
    uri = filepath2uri(path)
    text = "f(x) = x\ng(x) = sin(x, 1)\n"
    fi = JETLSCore.FileInfo(0, text, path)
    frame = (; file = Symbol(path), line = 2, span = JETLSCore.JET.SourceSpan(8, 17, 25), linfo = (; def = nothing))
    @test JETLSCore.jet_frame_to_range(frame, u -> u == uri ? fi : nothing) == chars_range(1, 7, 16)
    @test JETLSCore.jet_frame_to_range(frame) == JETLSCore.line_range(2)
    @test JETLSCore.jet_frame_to_range((; frame..., span = nothing), Returns(fi)) == JETLSCore.line_range(2)
    @test JETLSCore.jet_frame_to_range(frame, Returns(JETLSCore.FileInfo(0, "\n" * text, path))) == JETLSCore.line_range(2)
    @test JETLSCore.jet_frame_to_code_range(frame, Returns(fi)) == chars_range(1, 7, 16)
    @test JETLSCore.jet_frame_to_code_range(frame) === nothing
    @test JETLSCore.jet_frame_to_code_range((; frame..., span = nothing), Returns(fi)) === nothing
end

@testset "byte-precise inference diagnostic ranges" begin
    scriptcode = """
    struct MyStruct
        property::Int
    end
    field_error(x::MyStruct) = ("😀"; sin(x.property) + x.propert)
    \"\"\"
        documented_field_error(x::MyStruct)
    \"\"\"
    documented_field_error(x::MyStruct) = x.propert
    f32(x::Float32) = sin(x)
    call_f32(x) = f32(x)
    main32() = (y = "😀"; call_f32(rand()))
    """
    withscript(scriptcode) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, scriptcode))
            @test raw_res isa PublishDiagnosticsNotification
            diagnostics = raw_res.params.diagnostics
            ranges = sort!([diag.range for diag in diagnostics
                            if diag.code == JETLSCore.FIELD_READ_MISSING_CODE];
                           by = range -> range.start.line)
            diag = only(filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics))
            related = only(something(diag.relatedInformation, DiagnosticRelatedInformation[]))
            @test related.message == "entry: main32()"
            @test related.location.uri == uri
            if BYTE_PRECISE_LOCATIONS
                @test ranges == [chars_range(3, 52, 61), chars_range(7, 38, 47)]
                @test diag.range == chars_range(9, 14, 20)
                @test related.location.range == chars_range(10, 22, 38)
            else
                @test ranges == [JETLSCore.line_range(4), JETLSCore.line_range(8)]
                @test diag.range == JETLSCore.line_range(10)
                @test related.location.range == JETLSCore.line_range(11)
            end
        end
    end

    # code within a macro call over multiple lines is highlighted by its line, and code
    # within one on a single line may be highlighted as the whole macro call
    let scriptcode = """
        function sync_for(xs::Nothing)
            @sync for x in xs
                println(x)
            end
        end
        time1(x::Float64) = @time sin(x, "a")
        """
        withscript(scriptcode) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; writereadmsg)
                (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, scriptcode))
                @test raw_res isa PublishDiagnosticsNotification
                ranges = sort!([diag.range for diag in raw_res.params.diagnostics
                                if diag.code == JETLSCore.CALL_NO_METHOD_CODE];
                               by = range -> range.start.line)
                if BYTE_PRECISE_LOCATIONS
                    @test ranges == [JETLSCore.line_range(2), chars_range(5, 20, 37)]
                else
                    @test ranges == [JETLSCore.line_range(2), JETLSCore.line_range(6)]
                end
            end
        end
    end

    # the ranges are computed from the text of each file, including a file read from disk
    mktempdir() do dir
        main_path = joinpath(dir, "main.jl")
        included_path = joinpath(dir, "callee.jl")
        write(included_path, """
            f32(x::Float32) = sin(x)
            call_f32(x) = ("😀"; f32(x))
            """)
        write(main_path, """
            include("callee.jl")
            main32() = (y = "😀"; call_f32(rand()))
            """)
        diagnostics = get_included_diagnostics(dir, main_path, included_path, nothing)
        diag = only(filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics))
        related = only(something(diag.relatedInformation, DiagnosticRelatedInformation[]))
        @test related.location.uri == filepath2uri(main_path)
        if BYTE_PRECISE_LOCATIONS
            @test diag.range == chars_range(1, 21, 27)
            @test related.location.range == chars_range(1, 22, 38)
        else
            @test diag.range == JETLSCore.line_range(2)
            @test related.location.range == JETLSCore.line_range(2)
        end
    end

    mktempdir() do dir
        main_path = joinpath(dir, "main.jl")
        included_path = joinpath(dir, "callee.jl")
        included_uri = filepath2uri(included_path)
        write(included_path, """
            f32(x::Float32) = sin(x)
            call_f32(x) = (label = "ok"; f32(x))
            """)
        write(main_path, """
            include("callee.jl")
            main32() = call_f32(rand())
            """)
        withserver() do (; server)
            uri = filepath2uri(main_path)
            request = JETLSCore.AnalysisRequest(JETLSCore.ScriptAnalysisEntry(uri), uri,
                #=generation=#1, #=token=#nothing, #=notify=#false)
            execution = JETLSCore.AnalysisExecution(request, #=prev_result=#nothing)
            interp, result = JETLSCore.analyze_parsed_if_exist(server, execution)
            write(included_path, """
                f32(x::Float32) = sin(x)
                call_f32(x) = (label = "👍"; f32(x))
                """)
            (; uri2diagnostics) = first(JETLSCore.new_analysis_result(interp, result))
            diag = only(filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, uri2diagnostics[included_uri]))
            @test diag.range == (BYTE_PRECISE_LOCATIONS ? chars_range(1, 29, 35) : JETLSCore.line_range(2))
            @test !haskey(JETLSCore.load(server.state.unsynced_file_cache), included_uri)
        end
    end
end

@testset "inference diagnostic for possibly `missing` call results" begin
    scriptcode = """
    check_flag(x) = x == :flag ? 1 : 2
    check_zero(xs::Vector{Union{Missing,Int}}, i::Int) = xs[i] == 0 ? 1 : 2
    """
    withscript(scriptcode) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, scriptcode))
            @test raw_res isa PublishDiagnosticsNotification
            diags = filter(raw_res.params.diagnostics) do diag
                diag.code == JETLSCore.CONTROL_NON_BOOL_COND_CODE
            end
            # only the comparison of a value that may actually be `missing` is reported
            @test only(diags).range.start.line == 1
        end
    end
end

@testset "inference diagnostic (package analysis)" begin
    withpackage("TestPackageAnalysis", """
        module TestPackageAnalysis

        struct Hello
            who::String
        end
        function hello(x::Hello)
            return "Hello, \$(x.who)!"
        end

        module BadModule
            using ..TestPackageAnalysis: Hello
            function badhello1(x::Hello)
                return "Hello, \$(BadModule.y.who)"  # `TestPackageAnalysis.BadModule.y` is not defined (JETLS binding/undef/global)
            end
            function badhello2(x::Hello)
                return _badhello2(x.who)  # no matching method found `_badhello2(::String)` (JETLS call/no-method)
            end
            _badhello2(x::Hello) = "Hello, \$(x.who)"
            function badhello3(x::Hello)
                return "Hello, \$(z.who)"  # `TestPackageAnalysis.BadModule.z` is not defined (JETLS binding/undef/global)
            end
        end

        end # module TestPackageAnalysis
        """) do pkg_path
        rootUri = filepath2uri(pkg_path)
        src_path = normpath(pkg_path, "src", "TestPackageAnalysis.jl")
        uri = filepath2uri(src_path)
        withserver(; rootUri) do (; server, writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, read(src_path, String)))

            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri

            # `binding/undef/global` of full analysis is not published for the unqualified
            # reference that lowering analysis reports
            let message = "`TestPackageAnalysis.BadModule.z` is not defined"
                analysis_result = JETLSCore.get_analysis_info(server.state.analysis_manager, uri)
                @test any(analysis_result.uri2diagnostics[uri]) do diag
                    diag.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE && diag.message == message
                end
                @test !any(diag -> diag.message == message, raw_res.params.diagnostics)
            end

            found_diagnostic1 = found_diagnostic2 = false
            for diag in raw_res.params.diagnostics
                if diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                    if diag.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE &&
                        occursin("`TestPackageAnalysis.BadModule.y` is not defined", diag.message)
                        # this also tests that JETLS doesn't show the nonsensical `var"..."`
                        # string caused by JET's internal details
                        found_diagnostic1 = true
                    end
                    if diag.code == JETLSCore.CALL_NO_METHOD_CODE &&
                        occursin("no matching method found `_badhello2(::String)`", diag.message)
                        found_diagnostic2 = true
                    end
                end
            end
            @test found_diagnostic1
            @test found_diagnostic2
        end
    end
end

@testset "`binding/undef/global` of full analysis hidden by that of lowering analysis" begin
    script_code = """
    function multi_line()
        x = sin(
            undefined_a)
        return x
    end
    qualified() = Base.undefined_b
    """
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server, writemsg, writereadmsg, readmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            let diagnostic = only(filter(is_saved_undef_global, raw_res.params.diagnostics))
                @test occursin("Base.undefined_b", diagnostic.message)
            end
            let diagnostics = scan_live_diagnostics!(server, readmsg)[uri].diagnostics
                diagnostic = only(filter(is_live_undef_global, diagnostics))
                @test occursin("undefined_a", diagnostic.message)
                @test diagnostic.range.start.line == 2
                @test count(is_saved_undef_global, diagnostics) == 1
            end

            # fixing the code without saving it does not bring the hidden diagnostic back
            fixed_code = replace(script_code, "undefined_a" => "1.0")
            writemsg(make_DidChangeTextDocumentNotification(uri, fixed_code, #=version=#2))
            wait_for_file_cache_version(server.state, uri, 2)
            let diagnostics = scan_live_diagnostics!(server, readmsg)[uri].diagnostics
                @test !any(d -> occursin("undefined_a", d.message), diagnostics)
                @test count(is_saved_undef_global, diagnostics) == 1
            end
        end
    end

    # unless the configuration turns the legacy `lowering/undef-global-var`, which matches only
    # lowering analysis, off or makes it less severe
    # (`nmessages` counts the `ShowMessageNotification`s for the configuration change and for
    # the legacy code used literally)
    for (pattern, match_type, severity, nmessages) in (
            ("lowering/undef-global-var", "literal", "off", 2),
            ("lowering/.*", "regex", "hint", 1))
        withscript(script_code) do script_path
            settings = Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => pattern,
                            "match_by" => "code",
                            "match_type" => match_type,
                            "severity" => severity)
                    ]))
            uri = filepath2uri(script_path)
            withserver(; rootUri = filepath2uri(dirname(script_path))) do (; writereadmsg)
                writereadmsg(DidChangeConfigurationNotification(;
                    params = DidChangeConfigurationParams(; settings)); read = nmessages)
                (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
                @test raw_res isa PublishDiagnosticsNotification
                @test count(is_saved_undef_global, raw_res.params.diagnostics) == 2
            end
        end
    end
end

@testset "`binding/undef/global` of full analysis hidden for an imported name" begin
    script_code = """
    using Base: undefined_imported
    imported() = undefined_imported
    """
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server, writereadmsg, readmsg)
            # Julia warns about the undefined name when full analysis runs the import
            (; raw_res) = redirect_stderr(devnull) do
                writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            end
            @test raw_res isa PublishDiagnosticsNotification
            diagnostics = scan_live_diagnostics!(server, readmsg)[uri].diagnostics
            diagnostic = only(filter(d -> d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE, diagnostics))
            @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
            @test diagnostic.message == "`Base.undefined_imported` is not defined"
            @test diagnostic.range.start.line == 1
        end
    end
end

# aviatesk/JETLS.jl#1035
@testset "module docstring interpolation" begin
    script_code = """
    \"\"\"
    \$(VAR) \$(catalan)
    \"\"\"
    module Documented
    using Base.MathConstants: catalan, golden
    const VAR = 1
    end
    """
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        rootUri = filepath2uri(dirname(script_path))
        withserver(; rootUri) do (; server, writereadmsg, readmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            diagnostics = scan_live_diagnostics!(server, readmsg)[uri].diagnostics
            @test !any(d -> d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE, diagnostics)
            diagnostic = only(filter(diagnostics) do d
                d.code == JETLSCore.IMPORT_UNUSED_CODE
            end)
            @test occursin("golden", diagnostic.message)
        end
    end
end

@testset "methods defined by `@eval`" begin
    let code = """
        @eval f(x::Int) = x + undefined_in_eval
        @eval struct EvalStruct
            x::Integer
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            let diag = only(filter(is_saved_undef_global, diagnostics))
                @test diag.range.start.line == 0
                @test occursin("undefined_in_eval", diag.message)
            end
            let diag = only(filter(diag -> diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE, diagnostics))
                @test diag.range.start.line == 2
            end
        end
    end

    let code = """
        for name in (:EvalA, :EvalB)
            @eval struct \$name
                x::Integer
            end
        end
        for (name, field) in ((:EvalC, :y),)
            @eval struct \$name
                \$field::Integer
            end
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            abstract_fields = filter(diag -> diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE, diagnostics)
            @test length(abstract_fields) == 3
            for (name, line) in (("EvalA", 2), ("EvalB", 2), ("EvalC", 7))
                diag = only(filter(diag -> occursin(name, diag.message), abstract_fields))
                @test diag.range.start.line == line
            end
        end
    end

    let code = """
        for name in (:EvalD,)
            @eval struct \$name
                "documented"
                x::Integer
            end
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE, diagnostics))
            BYTE_PRECISE_LOCATIONS && @test diag.range.start.line == diag.range.var"end".line == 3
        end
    end

    let code = """
        for name in (:EvalE,)
            prefix = (:(id::Int), :(body::AbstractVector))
            suffix = ()
            @eval struct \$name
                \$(prefix...)
                checksum::UInt
                \$(suffix...)
            end
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE, diagnostics))
            @test occursin("body", diag.message)
            @test diag.range.start.line == (BYTE_PRECISE_LOCATIONS ? 3 : 4)
        end
    end
end

@testset "malformed module expression from macro" begin
    let code = """
        macro badmodule()
            esc(Expr(:module, true, :M, :(x = 1)))
        end
        @badmodule
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics))
            @test diag.range.start.line == 3
            @test occursin("module expression third argument must be a block", diag.message)
        end
    end
end

@testset "top-level error stops full analysis" begin
    let code = """
        sin("before")
        using UnexistingPkg
        sin("after")
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics))
            @test diag.range.start.line == 1
            @test occursin("UnexistingPkg", first(eachsplit(diag.message, '\n')))
            # diagnostics from statements processed before the error are kept
            diag = only(filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics))
            @test diag.range.start.line == 0
        end
    end
end

@testset "lowering and macro expansion errors from JET are reported as top-level errors" begin
    let code = """
        sin("before")
        '*' -> 1
        sin("after")
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics))
            @test diag.range.start.line == 1
            diag = only(filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics))
            @test diag.range.start.line == 0
        end
    end

    let code = """
        macro failing()
            error("failing macro")
        end
        sin("before")
        @failing
        sin("after")
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics))
            @test diag.range.start.line == 4
            @test occursin("failing macro", diag.message)
            diag = only(filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics))
            @test diag.range.start.line == 3
        end
    end
end

@testset "diagnostics in Test.jl macros are reported on their lines" begin
    let code = """
        using Test
        f(x::Int) = x
        @testset "outer" begin
            @testset "inner" begin
                f("julia")
            end
            @test begin
                y = "julia"
                f(y) == 1
            end
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diags = filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics)
            @test sort!([diag.range.start.line for diag in diags]) == [4, 8]
        end
    end
end

@testset "failing test diagnostic" begin
    let code = """
        using Test
        @testset "failing" begin
            v = [1, 2, 3]
            @test length(v)
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.TEST_ALWAYS_FAILING_CODE, diagnostics))
            @test diag.range.start.line == 3
            @test diag.severity == DiagnosticSeverity.Warning
            @test diag.message == "this test always fails since its expression evaluates to non-boolean `$Int`"
        end
    end
end

@testset "deprecated call diagnostic" begin
    let code = """
        unit(i::CartesianIndex) = one(i)
        permute(a, p) = Base.permute!!(a, p)
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diagnostics) do diag
                diag.code == JETLSCore.DEPRECATION_METHOD_CODE &&
                    diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
            end)
            @test diag.severity == DiagnosticSeverity.Information
            @test diag.message == "`one(i::CartesianIndex)` is deprecated, use `oneunit(i)` instead."
            if BYTE_PRECISE_LOCATIONS
                @test diag.range == chars_range(0, 26, 32)
                @test diag.tags == [DiagnosticTag.Deprecated]
            else
                @test diag.range == JETLSCore.line_range(1)
                @test diag.tags === nothing
            end
        end
    end
end

@testset "closures are analyzed where they are called or constructed" begin
    let code = """
        struct HasX
            x::Int
        end
        struct NoX
            y::Int
        end
        ready(h::HasX) = h.x > 0
        ready(n::NoX) = n.y > 0
        apply(f) = f(HasX(1))
        apply() do v::HasX
            foreach(1:1) do _
                ready(v) && v.x == 1
            end
        end
        function foreach_ready(hs::Vector{HasX})
            foreach(hs) do h
                ready(h) && h.x > 0
            end
        end
        function make_closure()
            s = "julia"
            return () -> sin(s)
        end
        make_noncapturing_closure() = () -> cos("julia")
        function make_safe(x::String)
            enabled = true
            return () -> enabled ? nothing : sin(x)
        end
        make_typed_noncapturing_closure() = (n::Integer) -> tan("julia")
        make_untyped_noncapturing_closure() = n -> atan("julia")
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            # neither the captured `v` nor the argument `h` is analyzed as `Any`, which `ready`
            # would refine to `Union{HasX,NoX}`
            @test !any(diag -> diag.code == JETLSCore.FIELD_READ_MISSING_CODE, diagnostics)
            # a closure with undeclared argument types, which the analyzed code never calls,
            # is not analyzed
            diags = filter(diag -> diag.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics)
            @test sort!([diag.range.start.line for diag in diags]) == [21, 23, 28]
        end
    end
end

@testset "failures to read included files are reported on the `include` calls" begin
    let code = """
        begin
            x = 1
            include("jetls_nonexistent_file.jl")
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics))
            @test diag.range.start.line == 2
            @test occursin("jetls_nonexistent_file.jl", diag.message)
        end
    end

    let code = """
        using Test
        @testset "include" begin
            x = 1
            include("jetls_nonexistent_file.jl")
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            diag = only(filter(diag -> diag.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics))
            @test diag.range.start.line == 3
            @test occursin("jetls_nonexistent_file.jl", diag.message)
        end
    end
end

@testset "parser warnings do not block reanalysis" begin
    code = """
        x = 1e-400
        sin("first")
        """
    withscript(code) do script_path
        uri = filepath2uri(script_path)
        is_method_error(diag) = diag.code == JETLSCore.CALL_NO_METHOD_CODE
        withserver() do (; writereadmsg)
            let (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, code))
                @test raw_res isa PublishDiagnosticsNotification
                @test only(filter(is_method_error, raw_res.params.diagnostics)).range.start.line == 1
            end
            new_code = """
                x = 1e-400

                sin("second")
                """
            let (; raw_res) = writereadmsg(DidSaveTextDocumentNotification(;
                    params = DidSaveTextDocumentParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        text = new_code)))
                @test raw_res isa PublishDiagnosticsNotification
                @test only(filter(is_method_error, raw_res.params.diagnostics)).range.start.line == 2
            end
        end
    end
end

@testset "unsupported feature diagnostic" begin
    mktempdir() do root_path
        main_path = joinpath(root_path, "main.jl")
        write(joinpath(root_path, "included.jl"), "sin(\"included\")\n")
        code = """
            include(identity, "included.jl")
            """
        write(main_path, code)
        main_uri = filepath2uri(main_path)
        withserver(; rootUri = filepath2uri(root_path)) do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(main_uri, code); read=2)
            main_response = only(filter(raw_res) do response
                return response isa PublishDiagnosticsNotification &&
                    response.params.uri == main_uri
            end)
            diag = only(main_response.params.diagnostics)
            @test diag.code == JETLSCore.CODE_LOADING_UNSUPPORTED_FEATURE_CODE
            @test diag.severity == DiagnosticSeverity.Warning
            @test diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
            @test diag.range.start.line == 0
            @test occursin("mapexpr", diag.message)
        end
    end
end

@testset "analysis skipped diagnostic for package extensions" begin
    mktempdir() do root_path
        write(joinpath(root_path, "Project.toml"), "name = \"TestAnalysisSkipped\"\n")
        mkpath(joinpath(root_path, "ext"))
        ext_path = joinpath(root_path, "ext", "TestAnalysisSkippedExt.jl")
        code = """
            module TestAnalysisSkippedExt
            using TestAnalysisSkipped: TestAnalysisSkipped
            using WeakDep: WeakDep
            TestAnalysisSkipped.f(x::WeakDep.T) = x
            end
            """
        write(ext_path, code)
        ext_uri = filepath2uri(ext_path)
        withserver(; rootUri = filepath2uri(root_path)) do (; server, writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(ext_uri, code))
            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == ext_uri
            diag = only(raw_res.params.diagnostics)
            @test diag.code == JETLSCore.CODE_LOADING_SKIPPED_CODE
            @test diag.severity == DiagnosticSeverity.Warning
            @test diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
            @test diag.range.start.line == 0
            analysis_info = JETLSCore.get_analysis_info(server.state.analysis_manager, ext_uri)
            @test analysis_info.entry isa JETLSCore.PackageExtensionAnalysisEntry
            @test !JETLSCore.has_analyzed_context(server.state, ext_uri)
            @test JETLSCore.get_context_module(server.state, ext_uri, Position(; line=0, character=0)) === JETLSCore.FallbackAnalysisContext
        end
    end
end

@testset "analysis skipped diagnostic for files excluded by `analysis_overrides`" begin
    mktempdir() do root_path
        write(joinpath(root_path, "Project.toml"), "name = \"TestAnalysisExcluded\"\n")
        write(joinpath(root_path, ".JETLSConfig.toml"), """
            [[initialization_options.analysis_overrides]]
            path = "src/TestAnalysisExcluded.jl"
            """)
        mkpath(joinpath(root_path, "src"))
        pkgfile = joinpath(root_path, "src", "TestAnalysisExcluded.jl")
        otherfile = joinpath(root_path, "src", "other.jl")
        write(pkgfile, """
            module TestAnalysisExcluded
            include("other.jl")
            end
            """)
        # directives do not suppress the diagnostic at the top of a skipped file
        write(otherfile, "other() = undefined_other()  # jetls: disable-line=code-loading/skipped\n")
        withserver(; rootUri = filepath2uri(root_path)) do (; server, writereadmsg)
            for (path, named) in ((pkgfile, "`src/TestAnalysisExcluded.jl`"),
                                  (otherfile, "`$(uri2filename(filepath2uri(pkgfile)))`"))
                uri = filepath2uri(path)
                (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, read(path, String)))
                @test raw_res isa PublishDiagnosticsNotification
                @test raw_res.params.uri == uri
                diag = only(raw_res.params.diagnostics)
                @test diag.code == JETLSCore.CODE_LOADING_SKIPPED_CODE
                @test diag.severity == DiagnosticSeverity.Information
                @test diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                @test diag.range.start.line == 0
                @test occursin(named, diag.message)
                analysis_info = JETLSCore.get_analysis_info(server.state.analysis_manager, uri)
                @test analysis_info isa JETLSCore.OutOfScope
                @test analysis_info.skip_reason.excluded_uri == filepath2uri(pkgfile)
                @test !JETLSCore.has_analyzed_context(server.state, uri)
            end
        end
    end
end

@testset "method overwrite diagnostic" begin
    # bodies that only return a constant, as in `f() = 1`, carry no line information
    let code = """
        duplicate(x::Int) = 1
        duplicate(x::Int) = 2
        for i in 1:2
            @eval duplicate_eval() = \$i
        end
        """
        withscript(code) do script_path
            diagnostics = suppress_overwrite_warnings() do
                get_open_diagnostics(dirname(script_path), script_path, code)
            end
            overwrites = filter(diag -> diag.code == JETLSCore.DEFINITION_METHOD_OVERWRITE_CODE, diagnostics)
            @test length(overwrites) == 2
            let diag = only(filter(diag -> occursin("duplicate(::$Int)", diag.message), overwrites))
                @test diag.range == JETLSCore.lines_range(2 => 2)
                @test only(diag.relatedInformation).location.range == JETLSCore.lines_range(1 => 1)
            end
            let diag = only(filter(diag -> occursin("duplicate_eval()", diag.message), overwrites))
                @test diag.range == JETLSCore.lines_range(4 => 4)
                @test only(diag.relatedInformation).location.range == JETLSCore.lines_range(4 => 4)
            end
        end
    end

    withpackage("TestMethodOverwrite", """
        module TestMethodOverwrite

        function duplicate(x::Int)
            return x + 1
        end

        function duplicate(x::Int, y::Int=2)
            return x + y
        end

        end # module TestMethodOverwrite
        """) do pkg_path
        rootUri = filepath2uri(pkg_path)
        src_path = normpath(pkg_path, "src", "TestMethodOverwrite.jl")
        uri = filepath2uri(src_path)
        withserver(; rootUri) do (; writereadmsg)
            (; raw_res) = suppress_overwrite_warnings() do
                writereadmsg(make_DidOpenTextDocumentNotification(uri, read(src_path, String)))
            end

            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri

            found_diagnostic = false
            for diag in raw_res.params.diagnostics
                if (diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                    diag.code == JETLSCore.DEFINITION_METHOD_OVERWRITE_CODE &&
                    occursin("duplicate(::$Int)", diag.message) &&
                    occursin("overwritten", diag.message))
                    found_diagnostic = true
                    @test !isempty(diag.relatedInformation)
                    if !isempty(diag.relatedInformation)
                        related = first(diag.relatedInformation)
                        @test related.location.uri == uri
                        @test related.message == "The first method definition `duplicate(::$Int)`"
                    end
                    break
                end
            end
            @test found_diagnostic
        end
    end
end

@testset "abstract field diagnostic" begin
    withpackage("TestAbstractField", """
        module TestAbstractField

        struct BadStruct1
            xs::Vector{Integer}
        end

        struct BadStruct2
            xs::Vector{<:Integer}
        end

        struct BadStruct3
            x::Ref{Int}
        end

        const AbstractRefAlias = Ref{Int}
        struct BadStruct4
            x::AbstractRefAlias
        end

        end # module TestAbstractField
        """) do pkg_path
        rootUri = filepath2uri(pkg_path)
        src_path = normpath(pkg_path, "src", "TestAbstractField.jl")
        uri = filepath2uri(src_path)
        withserver(; rootUri) do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, read(src_path, String)))

            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri

            found_diagnostic1 = false
            for diag in raw_res.params.diagnostics
                if (diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                    diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE &&
                    occursin("BadStruct1", diag.message) &&
                    occursin("xs::Vector{Integer}", diag.message))
                    found_diagnostic1 = true
                    break
                end
            end
            @test found_diagnostic1

            found_diagnostic2 = false
            for diag in raw_res.params.diagnostics
                if (diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                    diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE &&
                    occursin("BadStruct2", diag.message) &&
                    occursin("xs::Vector{<:Integer}", diag.message))
                    found_diagnostic2 = true
                    break
                end
            end
            @test found_diagnostic2

            found_diagnostic3 = false
            for diag in raw_res.params.diagnostics
                if (diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                    diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE &&
                    occursin("BadStruct3", diag.message) &&
                    occursin("x::Ref{$Int}", diag.message))
                    found_diagnostic3 = true
                    data = diag.data
                    @test data isa AbstractRefFieldData
                    if data isa AbstractRefFieldData
                        @test data.ref_name_range.start.line == diag.range.start.line
                        @test data.ref_name_range.var"end".line == diag.range.var"end".line
                        @test data.ref_name_range.var"end".character -
                            data.ref_name_range.start.character == 3
                    end
                    break
                end
            end
            @test found_diagnostic3

            found_diagnostic4 = false
            for diag in raw_res.params.diagnostics
                if (diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE &&
                    diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE &&
                    occursin("BadStruct4", diag.message) &&
                    occursin("x::Ref{$Int}", diag.message))
                    found_diagnostic4 = true
                    @test diag.data === nothing
                    break
                end
            end
            @test found_diagnostic4
        end
    end
end

@testset "abstract field diagnostic for closures" begin
    let code = """
        function capture(@nospecialize x)
            return () -> x
        end
        function capture_in_do_block(xs)
            filter(xs) do @nospecialize x
                any(1:3) do i
                    x == i
                end
            end
        end
        generator(@nospecialize(x), xs) = (x + y for y in xs)
        function capture_with_param(@nospecialize(x), y)
            return () -> (x, y)
        end
        struct AbstractFieldStruct
            x::Any
        end
        """
        withscript(code) do script_path
            diagnostics = get_open_diagnostics(dirname(script_path), script_path, code)
            let diag = only(filter(diag -> diag.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE, diagnostics))
                @test occursin("AbstractFieldStruct", diag.message)
            end
        end
    end
end

@testset "Empty package analysis" begin
    withpackage("TestEmptyPackageAnalysis", "module TestEmptyPackageAnalysis end") do pkg_path
        rootUri = filepath2uri(pkg_path)
        src_path = normpath(pkg_path, "src", "TestEmptyPackageAnalysis.jl")
        uri = filepath2uri(src_path)
        withserver(; rootUri) do (; writereadmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, read(src_path, String)))
            @test raw_res isa PublishDiagnosticsNotification
        end
    end
end

@testset "live diagnostics push cycle" begin
    script_code = "func(x) = nothing\n"
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server, writemsg, writereadmsg, readmsg, initialize_response)
            # `textDocument/diagnostic` is offered only on request
            @test initialize_response.result.capabilities.diagnosticProvider === nothing
            published = server.state.workspace_diagnostics_worker.published
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification

            # `func(x) = nothing` has an unused argument, pushed with the document version
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 1
                @test length(params.diagnostics) == 1
                @test params.diagnostics[1].code == "binding/unused/argument"
            end

            # nothing changed → the scan neither recomputes nor republishes
            let fingerprint = JETLSCore.load(published)[uri].fingerprint
                @test isempty(scan_live_diagnostics!(server, readmsg))
                @test JETLSCore.load(published)[uri].fingerprint == fingerprint
            end

            # editing the document bumps the version; renaming to `_x` makes the
            # unused-argument diagnostic disappear under the default
            # `allow_unused_underscore=true` config
            writemsg(make_DidChangeTextDocumentNotification(uri, "func(_x) = nothing\n", #=version=#2))
            wait_for_file_cache_version(server.state, uri, 2)
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 2
                @test isempty(params.diagnostics)
            end
            @test isempty(scan_live_diagnostics!(server, readmsg))

            # an edit that leaves the diagnostics as they are still republishes under the
            # new version: the client may have discarded the previous publish as stale
            writemsg(make_DidChangeTextDocumentNotification(
                uri, "func(_x) = nothing # edited\n", #=version=#3))
            wait_for_file_cache_version(server.state, uri, 3)
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 3
                @test isempty(params.diagnostics)
            end

            # a `[diagnostic]` config change recomputes the file: flipping
            # `allow_unused_underscore` to `false` brings the `_x` diagnostic back
            let settings = Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}("allow_unused_underscore" => false))
                (; raw_res) = writereadmsg(DidChangeConfigurationNotification(;
                        params = DidChangeConfigurationParams(; settings));
                    read = 2)
                @test count(msg -> msg isa ShowMessageNotification, raw_res) == 1
                @test count(msg -> msg isa PublishDiagnosticsNotification, raw_res) == 1
            end
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 3
                @test length(params.diagnostics) == 1
                @test params.diagnostics[1].code == "binding/unused/argument"
            end
        end
    end
end

@testset "File cache error handling" begin
    # Test requesting diagnostics for a file whose cache has not been populated yet
    withscript("# some code") do script_path
        uri = filepath2uri(script_path)
        withserver(; pull_diagnostics = true) do (; writereadmsg, id_counter)
            # Don't send DidOpenTextDocument notification, so no file cache is created
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri)
                    )))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                @test isempty(raw_res.result.items)
            end
        end
    end
end

@testset "textDocument/diagnostic snapshot ordering" begin
    with_manual_dispatch_server() do server, recorder
        uri = filepath2uri(@__FILE__)
        JETLSCore.cache_file_info!(server, uri, 1, "func(x) = nothing\n")
        make_request(id::Int) = DocumentDiagnosticRequest(;
            id,
            params = DocumentDiagnosticParams(;
                textDocument = TextDocumentIdentifier(; uri)))
        request = make_request(1)
        @test JETLSCore.is_sequential_msg(request)
        prepared = queued_snapshot_requests(server, [
            make_DidChangeTextDocumentNotification(uri, "func(_x) = nothing\n", 2), request,
            make_DidChangeTextDocumentNotification(uri, "func(x, y) = x\n", 3), make_request(2)])
        @test length(prepared) == 2
        @test prepared[1].msg === request
        @test prepared[1].snapshot.fi.version == 2
        @test prepared[2].snapshot.fi.version == 3

        current_result_id = JETLSCore.compute_live_diagnostics_fingerprint(server, uri)
        response = dispatch_snapshot_request(server, recorder, prepared[1])
        @test response isa DocumentDiagnosticResponse
        @test response.result isa RelatedFullDocumentDiagnosticReport
        @test isempty(response.result.items)
        @test response.result.resultId != current_result_id
        response = dispatch_snapshot_request(server, recorder, prepared[2])
        @test response.result isa RelatedFullDocumentDiagnosticReport
        diagnostic = only(response.result.items)
        @test diagnostic.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE
        @test diagnostic.range.start == Position(; line = 0, character = 8)
        @test response.result.resultId == current_result_id
    end
end

@testset "live diagnostics fingerprints of collected texts" begin
    with_manual_dispatch_server() do server, _
        uri = filepath2uri(@__FILE__)
        # Earlier `FileInfo`s are collected while the fingerprints computed from them are
        # still held, as by the workspace diagnostics worker or as a client's
        # `previousResultId`.
        fingerprints = map(1:5) do version
            JETLSCore.cache_file_info!(server, uri, version, "func(x) = $version\n")
            GC.gc()
            return JETLSCore.compute_live_diagnostics_fingerprint(server, uri)
        end
        @test allunique(fingerprints)
    end
end

@testset "textDocument/diagnostic binding occurrence cache snapshot isolation" begin
    for unused_first in (true, false)
        with_manual_dispatch_server() do server, recorder
            uri = filepath2uri(@__FILE__)
            JETLSCore.cache_out_of_scope!(
                server.state.analysis_manager, uri, JETLSCore.OutOfScope(@__MODULE__))
            old_text = unused_first ? "using Base: sin\ncos(1)\n" : "using Base: sin\nsin(1)\n"
            new_text = unused_first ? "using Base: sin\nsin(1)\n" : "using Base: sin\ncos(1)\n"
            JETLSCore.cache_file_info!(server, uri, 1, old_text)
            make_request(id::Int; previousResultId::Union{Nothing,String} = nothing) =
                DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri), previousResultId))
            prepared = queued_snapshot_requests(server, [
                make_request(1),
                make_DidChangeTextDocumentNotification(uri, new_text, 2),
                make_request(2)])
            @test length(prepared) == 2
            @test prepared[1].snapshot.fi.version == 1
            @test prepared[2].snapshot.fi.version == 2

            response = dispatch_snapshot_request(server, recorder, prepared[1])
            @test response isa DocumentDiagnosticResponse
            @test response.result isa RelatedFullDocumentDiagnosticReport
            if unused_first
                @test only(response.result.items).code == JETLSCore.IMPORT_UNUSED_CODE
            else
                @test isempty(response.result.items)
            end
            first_result_id = response.result.resultId

            response = dispatch_snapshot_request(server, recorder, prepared[2])
            @test response isa DocumentDiagnosticResponse
            @test response.result isa RelatedFullDocumentDiagnosticReport
            if unused_first
                @test isempty(response.result.items)
            else
                @test only(response.result.items).code == JETLSCore.IMPORT_UNUSED_CODE
            end
            second_result_id = response.result.resultId
            @test second_result_id isa String
            @test second_result_id != first_result_id

            repeated = only(queued_snapshot_requests(server, [
                make_request(3; previousResultId = second_result_id)]))
            response = dispatch_snapshot_request(server, recorder, repeated)
            @test response isa DocumentDiagnosticResponse
            @test response.result isa RelatedUnchangedDocumentDiagnosticReport
            @test response.result.resultId == second_result_id
        end
    end
end

@testset "textDocument/diagnostic message cycle" begin
    script_code = "func(x) = nothing\n"
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver(; pull_diagnostics = true) do (;
                server, writemsg, writereadmsg, id_counter, initialize_response)
            @test initialize_response.result.capabilities.diagnosticProvider !== nothing
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification

            # initial pull: no `previousResultId` → full report carrying a `resultId`;
            # `func(x) = nothing` has an unused argument, so one diagnostic is reported
            local first_result_id::String
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri))))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                @test raw_res.result.resultId isa String
                @test length(raw_res.result.items) == 1
                @test raw_res.result.items[1].code == "binding/unused/argument"
                first_result_id = raw_res.result.resultId
            end

            # repeat pull with matching `previousResultId` → unchanged report
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        previousResultId = first_result_id)))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedUnchangedDocumentDiagnosticReport
                @test raw_res.result.resultId == first_result_id
            end

            # editing the document bumps the version → `resultId` changes; renaming to
            # `_x` makes the unused-argument diagnostic disappear under the default
            # `allow_unused_underscore=true` config
            writemsg(make_DidChangeTextDocumentNotification(uri, "func(_x) = nothing\n", #=version=#2))
            wait_for_file_cache_version(server.state, uri, 2)

            local second_result_id::String
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        previousResultId = first_result_id)))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                @test raw_res.result.resultId isa String
                @test raw_res.result.resultId != first_result_id
                @test isempty(raw_res.result.items)
                second_result_id = raw_res.result.resultId
            end

            # repeat pull after edit with new `resultId` → unchanged
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        previousResultId = second_result_id)))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedUnchangedDocumentDiagnosticReport
                @test raw_res.result.resultId == second_result_id
            end

            # mismatched `previousResultId` → full report (does not crash)
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        previousResultId = "not-a-real-id")))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                @test raw_res.result.resultId == second_result_id
                @test isempty(raw_res.result.items)
            end

            # `:diagnostic` config change → `resultId` changes so the client-side cached
            # `Unchanged` response is invalidated when the server's `request_diagnostic_refresh!`
            # prompts the client to re-pull. Flipping `allow_unused_underscore` to `false`
            # also brings the `_x` unused-argument diagnostic back.
            let settings = Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}("allow_unused_underscore" => false))
                (; raw_res) = writereadmsg(DidChangeConfigurationNotification(;
                        params = DidChangeConfigurationParams(; settings));
                    read = 2)
                @test count(msg -> msg isa ShowMessageNotification, raw_res) == 1
                @test count(msg -> msg isa PublishDiagnosticsNotification, raw_res) == 1
            end

            local third_result_id::String
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        previousResultId = second_result_id)))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                @test raw_res.result.resultId != second_result_id
                @test length(raw_res.result.items) == 1
                @test raw_res.result.items[1].code == "binding/unused/argument"
                third_result_id = raw_res.result.resultId
            end
            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri),
                        previousResultId = third_result_id)))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedUnchangedDocumentDiagnosticReport
                @test raw_res.result.resultId == third_result_id
            end
        end
    end
end

@testset "workspace diagnostics push with pull diagnostics" begin
    pkg_code = """
    module TestWorkspaceDiagnosticPull
    using Base: sum
    bad() = sin("x")
    include("util.jl")
    end # module TestWorkspaceDiagnosticPull
    """
    pkg_setup = function ()
        write(normpath(dirname(Pkg.project().path), "src", "util.jl"), "")
    end
    withpackage("TestWorkspaceDiagnosticPull", pkg_code; pkg_setup) do pkg_path
        util_uri = filepath2uri(normpath(pkg_path, "src", "util.jl"))
        main_path = normpath(pkg_path, "src", "TestWorkspaceDiagnosticPull.jl")
        main_uri = filepath2uri(main_path)
        main_code = read(main_path, String)
        rootUri = filepath2uri(pkg_path)
        has_unused_import(params) =
            any(d -> d.code == JETLSCore.IMPORT_UNUSED_CODE, params.diagnostics)
        withserver(; rootUri, pull_diagnostics = true) do (; server, writereadmsg, readmsg)
            published = server.state.workspace_diagnostics_worker.published
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(util_uri, ""); read = 2)
            @test all(msg -> msg isa PublishDiagnosticsNotification, raw_res)

            # Only the unopened main.jl is pushed; the open util.jl is left to the pull.
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test keys(scanned) == Set((main_uri,))
                @test has_unused_import(scanned[main_uri])
            end
            @test !haskey(JETLSCore.load(published), util_uri)

            # Opening main.jl hands it over to `textDocument/diagnostic`: the pushed live
            # diagnostics are forgotten and cleared on the client right away.
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(main_uri, main_code))
            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == main_uri
            @test !has_unused_import(raw_res.params)
            @test any(d -> d.code == "call/no-method", raw_res.params.diagnostics)
            @test !haskey(JETLSCore.load(published), main_uri)
            @test isempty(scan_live_diagnostics!(server, readmsg))

            # Closing it brings the push back with the next scan.
            writereadmsg(make_DidCloseTextDocumentNotification(main_uri); read = 2)
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test keys(scanned) == Set((main_uri,))
                @test has_unused_import(scanned[main_uri])
                @test scanned[main_uri].version === nothing
            end
        end
    end
end

@testset "live diagnostics of closed files are cleared by the scan" begin
    script_code = "func(x) = nothing\n"
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        settings = Dict{String,Any}("diagnostic" => Dict{String,Any}("all_files" => false))
        withserver(; settings) do (; server, writereadmsg, readmsg)
            published = server.state.workspace_diagnostics_worker.published
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 1
                @test length(params.diagnostics) == 1
            end

            # `didClose` clears the file and forgets its entry, so the scan has nothing
            # left to clear.
            (; raw_res) = writereadmsg(make_DidCloseTextDocumentNotification(uri))
            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri
            @test isempty(raw_res.params.diagnostics)
            @test !haskey(JETLSCore.load(published), uri)
            @test isempty(scan_live_diagnostics!(server, readmsg))

            # A scan publish that raced with the close re-adds the entry; the next scan
            # forgets it and clears the file once more.
            JETLSCore.store!(published) do data
                live = JETLSCore.WorkspaceLiveDiagnostics("stale", 1, JETLSCore.Diagnostic[])
                JETLSCore.WorkspaceLiveDiagnosticsData(data, uri => live), nothing
            end
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version === nothing
                @test isempty(params.diagnostics)
            end
            @test !haskey(JETLSCore.load(published), uri)
        end
    end
end

@testset "live diagnostics fingerprint follows the module context of the analysis" begin
    script = "func(x) = x\n"
    withscript(script) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server)
            @test JETLSCore.get_analysis_info(server.state.analysis_manager, uri) === nothing
            no_context = JETLSCore.compute_live_diagnostics_fingerprint(server, uri)

            JETLSCore.cache_file_info!(server, uri, 1, script)
            JETLSCore.cache_saved_file_info!(server.state, uri, script)
            JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)
            result = JETLSCore.get_analysis_info(server.state.analysis_manager, uri)::JETLSCore.AnalysisResult
            fingerprint = JETLSCore.compute_live_diagnostics_fingerprint(server, uri)
            @test fingerprint != no_context

            # A new result keeping the module context, like the final result following an
            # intermediate one, does not move the fingerprint.
            let same_context = JETLSCore.AnalysisResult(result.entry,
                    copy(result.uri2diagnostics), result.analyzer,
                    copy(result.analyzed_file_infos), result.actual2virtual,
                    Base.get_world_counter(), result.complete)
                JETLSCore.update_analysis_cache!(server.state, same_context)
                @test JETLSCore.compute_live_diagnostics_fingerprint(server, uri) == fingerprint
            end

            # A change in the completeness of the unit, which `binding/unused/global`
            # requires, moves it.
            let other_completeness = JETLSCore.AnalysisResult(result.entry,
                    copy(result.uri2diagnostics), result.analyzer,
                    copy(result.analyzed_file_infos), result.actual2virtual,
                    Base.get_world_counter(), !result.complete)
                JETLSCore.update_analysis_cache!(server.state, other_completeness)
                @test JETLSCore.compute_live_diagnostics_fingerprint(server, uri) != fingerprint
                JETLSCore.update_analysis_cache!(server.state, result)
            end

            # A new module context, as every script reanalysis mints, moves it.
            let newmod = Module()
                analyzed_file_infos = Dict{URI,JETLSCore.JET.AnalyzedFileInfo}(
                    analyzed_uri => JETLSCore.JET.AnalyzedFileInfo(
                        [range => newmod for (range, _) in afi.module_range_infos])
                    for (analyzed_uri, afi) in result.analyzed_file_infos)
                new_context = JETLSCore.AnalysisResult(result.entry,
                    copy(result.uri2diagnostics), result.analyzer, analyzed_file_infos,
                    result.actual2virtual, Base.get_world_counter(), result.complete)
                JETLSCore.update_analysis_cache!(server.state, new_context)
                @test JETLSCore.compute_live_diagnostics_fingerprint(server, uri) != fingerprint
            end
        end
    end
end

@testset "a cancelled scan keeps the results that are still current" begin
    withscript("func(x, y) = x\n") do script_path1; withscript("g(a, b) = a\n") do script_path2
        uri1 = filepath2uri(script_path1)
        uri2 = filepath2uri(script_path2)
        withserver() do (; server)
            fingerprint1 = JETLSCore.compute_live_diagnostics_fingerprint(server, uri1)
            updates = Dict{URI,JETLSCore.WorkspaceLiveDiagnostics}(
                uri1 => JETLSCore.WorkspaceLiveDiagnostics(fingerprint1, nothing, Diagnostic[]),
                # computed from inputs that moved before the cancellation
                uri2 => JETLSCore.WorkspaceLiveDiagnostics("stale", nothing, Diagnostic[]))
            changed = Set((uri1, uri2))
            JETLSCore.retain_current_live_diagnostics!(updates, changed, server)
            @test keys(updates) == Set((uri1,))
            @test changed == Set((uri1,))
        end
    end end
end

@testset "a cancelled unit aggregation is not memoized" begin
    withscript("func(x) = x\n") do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server)
            search_uris = Set((uri,))
            cache = JETLSCore.DefUsedNamesCache()
            cancel_flag = JETLSCore.CancelFlag(false)
            JETLSCore.cancel!(cancel_flag)
            JETLSCore.compute_def_used_names!(cache, server, search_uris, #=snapshot=#nothing;
                cancel_flag, skip_context_check = true)
            @test isempty(JETLSCore.load(cache))
            JETLSCore.compute_def_used_names!(cache, server, search_uris, #=snapshot=#nothing;
                skip_context_check = true)
            @test !isempty(JETLSCore.load(cache))
        end
    end
end

@testset "analysis setting changes leave the refresh to the reanalysis" begin
    capabilities = ClientCapabilities(;
        workspace = WorkspaceClientCapabilities(;
            diagnostics = DiagnosticWorkspaceClientCapabilities(; refreshSupport = true)))
    withserver(; capabilities, pull_diagnostics = true) do (; writereadmsg)
        # a `[diagnostic]` change moves the live diagnostics, so it asks for a re-pull
        let settings = Dict{String,Any}("diagnostic" => Dict{String,Any}("all_files" => false))
            (; raw_res) = writereadmsg(DidChangeConfigurationNotification(;
                params = DidChangeConfigurationParams(; settings)); read = 2)
            @test count(msg -> msg isa ShowMessageNotification, raw_res) == 1
            @test count(msg -> msg isa WorkspaceDiagnosticRefreshRequest, raw_res) == 1
        end
        # an analysis setting only matters once the reanalysis stores its result
        let settings = Dict{String,Any}(
                "diagnostic" => Dict{String,Any}("all_files" => false),
                "full_analysis" => Dict{String,Any}("concretization_timeout" => 5))
            (; raw_res) = writereadmsg(DidChangeConfigurationNotification(;
                params = DidChangeConfigurationParams(; settings)))
            @test raw_res isa ShowMessageNotification
        end
    end
end

@testset "per-file diagnostics computed from an outdated version are not reused" begin
    withscript("func(x, y) = x\n") do script_path
        uri = filepath2uri(script_path)
        withserver(; pull_diagnostics = true) do (; server, writemsg, writereadmsg, id_counter)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, "func(x, y) = x\n"))
            @test raw_res isa PublishDiagnosticsNotification
            fi1 = JETLSCore.get_file_info(server.state, uri)
            writemsg(make_DidChangeTextDocumentNotification(uri, "func(x) = x\n", 2))
            wait_for_file_cache_version(server.state, uri, 2)

            # A pull that read the text before the edit stores its result after the
            # edit's invalidation.
            stale = JETLSCore.get_per_file_diagnostics!(server, uri, fi1, JETLSCore.DUMMY_CANCEL_FLAG)
            @test any(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, stale.diagnostics)

            let id = id_counter[] += 1
                (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                    id,
                    params = DocumentDiagnosticParams(;
                        textDocument = TextDocumentIdentifier(; uri))))
                @test raw_res isa DocumentDiagnosticResponse
                @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, raw_res.result.items)
            end
        end
    end
end

@testset "opening a file with cached full-analysis diagnostics" begin
    pkg_code = """
    module TestCachedDiagnosticOpen
    export bad
    bad() = sin("x")
    end
    """
    withpackage("TestCachedDiagnosticOpen", pkg_code) do pkg_path
        uri = filepath2uri(joinpath(pkg_path, "src", "TestCachedDiagnosticOpen.jl"))
        rootUri = filepath2uri(pkg_path)
        settings = Dict{String,Any}("diagnostic" => Dict{String,Any}("all_files" => false))
        @testset "pull_diagnostics=$pull_diagnostics" for pull_diagnostics in (false, true)
            withserver(; rootUri, settings, pull_diagnostics) do (;
                    server, readmsg, writereadmsg, id_counter)
                # Analyze the package while the file is closed
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait = true)
                manager = server.state.analysis_manager
                result = JETLSCore.get_analysis_info(manager, uri)
                @test result isa JETLSCore.AnalysisResult
                @test any(d -> d.code == "call/no-method", result.uri2diagnostics[uri])
                generation = JETLSCore.get_generation(manager, result.entry)
                @test !isready(server.callback.sent_queue)
                @test isempty(scan_live_diagnostics!(server, readmsg))

                for _ in 1:2
                    # Call the handler synchronously so a missing publish fails without
                    # waiting for a message that will never arrive.
                    JETLSCore.handle_DidOpenTextDocumentNotification(
                        server, make_DidOpenTextDocumentNotification(uri, pkg_code))
                    JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait = true)
                    msgs = Any[]
                    while isready(server.callback.sent_queue)
                        push!(msgs, readmsg(; check = false).raw_msg)
                    end
                    @test length(msgs) == 1
                    for msg in msgs
                        @test msg isa PublishDiagnosticsNotification
                        @test msg.params.uri == uri
                        @test msg.params.version === nothing
                        @test any(msg.params.diagnostics) do d
                            d.code == "call/no-method" &&
                                d.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                        end
                    end
                    @test JETLSCore.get_analysis_info(manager, uri) === result
                    @test JETLSCore.get_generation(manager, result.entry) == generation

                    if pull_diagnostics
                        let id = id_counter[] += 1
                            (; raw_res) = writereadmsg(DocumentDiagnosticRequest(;
                                id,
                                params = DocumentDiagnosticParams(;
                                    textDocument = TextDocumentIdentifier(; uri))))
                            @test raw_res isa DocumentDiagnosticResponse
                            @test raw_res.result isa RelatedFullDocumentDiagnosticReport
                            @test isempty(raw_res.result.items)
                        end
                        @test isempty(scan_live_diagnostics!(server, readmsg))
                    end

                    (; raw_res) = writereadmsg(make_DidCloseTextDocumentNotification(uri))
                    @test raw_res isa PublishDiagnosticsNotification
                    @test raw_res.params.uri == uri
                    @test isempty(raw_res.params.diagnostics)
                end
            end
        end
    end
end

@testset "reopening a file closed with `all_files=false` republishes it" begin
    script_code = "func(x) = nothing\n"
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        settings = Dict{String,Any}("diagnostic" => Dict{String,Any}("all_files" => false))
        withserver(; settings) do (; server, writereadmsg, readmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 1
                @test length(params.diagnostics) == 1
            end

            (; raw_res) = writereadmsg(make_DidCloseTextDocumentNotification(uri))
            @test raw_res isa PublishDiagnosticsNotification
            @test isempty(raw_res.params.diagnostics)

            # Reopening restores the cached full-analysis diagnostics before the live
            # scan republishes the unused argument, even at the same document version.
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            @test raw_res.params.uri == uri
            @test isempty(raw_res.params.diagnostics)
            let params = scan_live_diagnostics!(server, readmsg)[uri]
                @test params.version == 1
                @test length(params.diagnostics) == 1
            end
        end
    end
end

@testset "workspace diagnostics push publishes open files first" begin
    pkg_code = """
    module TestWorkspaceDiagnosticOrder
    using Base: sum
    include("util.jl")
    end # module TestWorkspaceDiagnosticOrder
    """
    util_code = "f(x, y) = x\n"
    pkg_setup = function ()
        write(normpath(dirname(Pkg.project().path), "src", "util.jl"), util_code)
    end
    withpackage("TestWorkspaceDiagnosticOrder", pkg_code; pkg_setup) do pkg_path
        util_uri = filepath2uri(normpath(pkg_path, "src", "util.jl"))
        main_uri = filepath2uri(normpath(pkg_path, "src", "TestWorkspaceDiagnosticOrder.jl"))
        rootUri = filepath2uri(pkg_path)
        withserver(; rootUri) do (; server, writereadmsg, readmsg)
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(util_uri, util_code); read = 2)
            @test all(msg -> msg isa PublishDiagnosticsNotification, raw_res)

            # `JETLS/extra` diagnostics of util.jl's testset may land in other files too
            extra = Diagnostic(;
                range = Range(;
                    start = Position(; line = 0, character = 0),
                    var"end" = Position(; line = 0, character = 1)),
                code = JETLSCore.TEST_FAILURE_CODE,
                message = "extra")
            key = JETLSCore.TestsetDiagnosticsKey(util_uri, "testset", 1)
            JETLSCore.store!(server.state.extra_diagnostics) do data
                val = JETLSCore.URI2Diagnostics(util_uri => [extra], main_uri => [extra])
                JETLSCore.ExtraDiagnosticsData(data, key => val), nothing
            end

            JETLSCore.publish_workspace_diagnostics!(server, JETLSCore.DUMMY_CANCEL_FLAG)
            msgs = Any[]
            while isready(server.callback.sent_queue)
                push!(msgs, readmsg(; check = false).raw_msg)
            end
            @test all(msg -> msg isa PublishDiagnosticsNotification, msgs)
            @test [msg.params.uri for msg in msgs] == [util_uri, main_uri]
            for msg in msgs
                @test any(d -> d.message == "extra", msg.params.diagnostics)
            end

            let uris = Set((util_uri, main_uri))
                selected = JETLSCore.get_full_diagnostics(server, uris)
                full = JETLSCore.get_full_diagnostics(server)
                for uri in uris
                    @test selected[uri] == full[uri]
                end
            end
        end
    end
end

@testset "workspace diagnostics push" begin
    pkg_code = """
    module TestWorkspaceDiagnosticPush
    using Base: sum
    include("util.jl")
    end # module TestWorkspaceDiagnosticPush
    """
    util_code_initial = ""

    pkg_setup = function ()
        pkg_dir = dirname(Pkg.project().path)
        write(normpath(pkg_dir, "src", "util.jl"), util_code_initial)
    end
    withpackage("TestWorkspaceDiagnosticPush", pkg_code; pkg_setup) do pkg_path
        util_uri = filepath2uri(normpath(pkg_path, "src", "util.jl"))
        main_path = normpath(pkg_path, "src", "TestWorkspaceDiagnosticPush.jl")
        main_uri = filepath2uri(main_path)
        main_code = read(main_path, String)
        rootUri = filepath2uri(pkg_path)
        has_unused_import(params) =
            any(d -> d.code == JETLSCore.IMPORT_UNUSED_CODE, params.diagnostics)
        withserver(; rootUri) do (; server, writemsg, writereadmsg, readmsg)
            published = server.state.workspace_diagnostics_worker.published

            # Opening util.jl (not main.jl) analyzes the package, which publishes the
            # `JETLS/save` diagnostics of both files.
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(util_uri, util_code_initial); read = 2)
            @test all(msg -> msg isa PublishDiagnosticsNotification, raw_res)

            # The scan then pushes the unused-import on `sum` for the unopened main.jl,
            # and the live diagnostics of the open util.jl tagged with its version.
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test has_unused_import(scanned[main_uri])
                @test scanned[main_uri].version === nothing
                @test isempty(scanned[util_uri].diagnostics)
                @test scanned[util_uri].version == 1
            end
            @test isempty(scan_live_diagnostics!(server, readmsg))

            # Opening main.jl keeps it pushed, now tagged with the document version
            # (the package is already analyzed, so no `JETLS/save` publish happens).
            writemsg(make_DidOpenTextDocumentNotification(main_uri, main_code))
            wait_for_file_cache_version(server.state, main_uri, 1)
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test keys(scanned) == Set((main_uri,))
                @test has_unused_import(scanned[main_uri])
                @test scanned[main_uri].version == 1
            end

            # Closing it drops the version again; the diagnostics stay. (`didClose`
            # republishes everything so that `all_files=false` clients see it cleared.)
            (; raw_res) = writereadmsg(
                make_DidCloseTextDocumentNotification(main_uri); read = 2)
            let closed = only(filter(msg -> msg.params.uri == main_uri, raw_res))
                @test has_unused_import(closed.params)
            end
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test keys(scanned) == Set((main_uri,))
                @test has_unused_import(scanned[main_uri])
                @test scanned[main_uri].version === nothing
            end

            # Disabling `diagnostic.all_files` clears the unopened main.jl and makes the
            # scan forget it (clearing it once more); the open util.jl is still scanned
            # (and unchanged).
            settings_off = Dict{String,Any}(
                "diagnostic" => Dict{String,Any}("all_files" => false))
            (; raw_res) = writereadmsg(DidChangeConfigurationNotification(;
                params = DidChangeConfigurationParams(; settings = settings_off)); read = 3)
            @test count(msg -> msg isa ShowMessageNotification, raw_res) == 1
            let cleared = filter(msg -> msg isa PublishDiagnosticsNotification, raw_res)
                @test Set(msg.params.uri for msg in cleared) == Set((main_uri, util_uri))
                @test all(msg -> isempty(msg.params.diagnostics), cleared)
            end
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test keys(scanned) == Set((main_uri,))
                @test isempty(scanned[main_uri].diagnostics)
            end
            @test !haskey(JETLSCore.load(published), main_uri)
            @test haskey(JETLSCore.load(published), util_uri)

            # Re-enabling it pushes main.jl again.
            settings_on = Dict{String,Any}(
                "diagnostic" => Dict{String,Any}("all_files" => true))
            (; raw_res) = writereadmsg(DidChangeConfigurationNotification(;
                params = DidChangeConfigurationParams(; settings = settings_on)); read = 3)
            @test count(msg -> msg isa ShowMessageNotification, raw_res) == 1
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test has_unused_import(scanned[main_uri])
            end

            # Editing the open sibling so that `sum` is used republishes main.jl without
            # re-running full-analysis.
            writemsg(make_DidChangeTextDocumentNotification(
                util_uri, "y = sum([1, 2, 3])\n", #=version=#2))
            wait_for_file_cache_version(server.state, util_uri, 2)
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test isempty(scanned[main_uri].diagnostics)
                @test scanned[util_uri].version == 2
            end

            # A sibling edit that leaves main.jl's diagnostics as they are moves its
            # fingerprint (so the scan recomputes it) but does not republish it.
            main_fingerprint = JETLSCore.load(published)[main_uri].fingerprint
            writemsg(make_DidChangeTextDocumentNotification(
                util_uri, "y = sum([1, 2, 3]) # edited\n", #=version=#3))
            wait_for_file_cache_version(server.state, util_uri, 3)
            let scanned = scan_live_diagnostics!(server, readmsg)
                @test keys(scanned) == Set((util_uri,))
                @test JETLSCore.load(published)[main_uri].fingerprint != main_fingerprint
            end
        end
    end
end

@testset "workspace diagnostics scan cancellation" begin
    server = JETLSCore.Server()
    worker = server.state.workspace_diagnostics_worker
    cancel_flag = JETLSCore.CancelFlag(false)
    @atomic worker.cancel_flag = cancel_flag
    # a change point abandons the scan in progress without stopping the worker
    JETLSCore.schedule_workspace_diagnostics!(server)
    @test JETLSCore.is_cancelled(cancel_flag)
    @test !JETLSCore.is_cancelled(worker.shutdown_flag)
    # an abandoned scan leaves the cache untouched
    @test JETLSCore.publish_workspace_diagnostics!(server, cancel_flag) === nothing
    @test isempty(JETLSCore.load(worker.published))
end

@testset "workspace diagnostics worker" begin
    pkg_code = """
    module TestWorkspaceDiagnosticWorker
    using Base: sum
    include("util.jl")
    end # module TestWorkspaceDiagnosticWorker
    """
    pkg_setup = function ()
        write(normpath(dirname(Pkg.project().path), "src", "util.jl"), "")
    end
    withpackage("TestWorkspaceDiagnosticWorker", pkg_code; pkg_setup) do pkg_path
        util_uri = filepath2uri(normpath(pkg_path, "src", "util.jl"))
        main_path = normpath(pkg_path, "src", "TestWorkspaceDiagnosticWorker.jl")
        main_uri = filepath2uri(main_path)
        rootUri = filepath2uri(pkg_path)
        is_main_publish(msg) =
            msg isa PublishDiagnosticsNotification && msg.params.uri == main_uri
        has_unused_import(msg) =
            any(d -> d.code == JETLSCore.IMPORT_UNUSED_CODE, msg.params.diagnostics)
        # The worker runs on its own here: every change point wakes it, and it publishes
        # once module contexts are known and again when a sibling edit changes the result.
        withserver(; rootUri, live_diagnostics = true) do (; server, writemsg, readmsg)
            writemsg(make_DidOpenTextDocumentNotification(util_uri, ""); check = false)
            msg = read_until(msg -> is_main_publish(msg) && has_unused_import(msg), readmsg)
            @test msg.params.version === nothing

            writemsg(make_DidChangeTextDocumentNotification(
                util_uri, "y = sum([1, 2, 3])\n", #=version=#2); check = false)
            read_until(readmsg) do msg
                is_main_publish(msg) && isempty(msg.params.diagnostics)
            end
            @test isempty(JETLSCore.load(
                server.state.workspace_diagnostics_worker.published)[main_uri].diagnostics)

            settle_live_diagnostics!(server, readmsg)
        end
    end
end

function make_test_diagnostic(;
        code::String,
        severity::DiagnosticSeverity.Ty,
        message::String = "Test diagnostic",
        source::String = JETLSCore.DIAGNOSTIC_SOURCE_LIVE
    )
    return Diagnostic(;
        range = Range(;
            start = Position(; line=0, character=0),
            var"end" = Position(; line=0, character=10)),
        severity,
        message,
        source,
        code,
        codeDescription = JETLSCore.diagnostic_code_description(code))
end

function make_test_manager(config_dict::Dict{String,Any})
    lsp_config = JETLSCore.parse_config_from_dict(JETLSCore.JETLSConfig, config_dict)
    data = JETLSCore.ConfigManagerData(JETLSCore.EMPTY_CONFIG, lsp_config, nothing, true)
    return JETLSCore.ConfigManager(data)
end

function is_hidden_by_lowering(patterns::Vector{Dict{String,Any}})
    state = JETLSCore.ServerState()
    manager = make_test_manager(Dict{String,Any}("diagnostic" => Dict{String,Any}("patterns" => patterns)))
    JETLSCore.store!(state.config_manager) do _
        JETLSCore.load(manager), nothing
    end
    uri = filepath2uri("/tmp/test.jl")
    message = "`Main.undefined_x` is not defined"
    diagnostic = make_test_diagnostic(;
        code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE,
        severity = DiagnosticSeverity.Warning,
        message,
        source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE)
    lowering_undef_globals = JETLSCore.LoweringUndefGlobalsData(
        JETLSCore.LoweringUndefGlobalsData(), uri => Set([message]))
    diagnostics = JETLSCore.append_full_diagnostics!(
        Diagnostic[], state, uri, [diagnostic], lowering_undef_globals)
    return isempty(diagnostics)
end

@testset "`binding/undef/global` of full analysis hidden according to configured severities" begin
    code_pattern(pattern, severity; match_type = "literal") = Dict{String,Any}(
        "pattern" => pattern,
        "match_by" => "code",
        "match_type" => match_type,
        "severity" => severity)
    @test is_hidden_by_lowering(Dict{String,Any}[])
    @test !is_hidden_by_lowering([code_pattern("lowering/undef-global-var", "off")])
    @test !is_hidden_by_lowering([code_pattern("lowering/.*", "hint"; match_type = "regex")])
    @test is_hidden_by_lowering([code_pattern("lowering/undef-global-var", "error")])
    @test is_hidden_by_lowering([code_pattern("inference/.*", "info"; match_type = "regex")])
    @test !is_hidden_by_lowering([code_pattern("inference/undef-global-var", "error")])
    @test is_hidden_by_lowering([code_pattern(".*", "hint"; match_type = "regex")])
    @test is_hidden_by_lowering([code_pattern("binding/undef/global", "hint")])
end

@testset HierarchicalTestSet "diagnostic configuration" begin
    @testset "DiagnosticConfig parsing/validation" begin
        @testset "valid patterns" begin
            let config_raw = Dict{String,Any}()
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                @test config.enabled === nothing
                @test config.patterns === nothing
            end
            let config_raw = Dict{String,Any}("enabled" => false)
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                @test config.enabled === false
                @test config.patterns === nothing
            end

            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "binding/unused/argument",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "hint")
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                @test config.enabled === nothing
                @test config.patterns !== nothing
                @test length(config.patterns) == 1
                pattern = only(config.patterns)
                @test pattern.match_by == "code"
                @test pattern.pattern == "binding/unused/argument"
                @test pattern.severity == DiagnosticSeverity.Hint
                @test pattern.match_type == "literal"
                @test pattern.path === nothing
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "binding/unused/argument",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => 4)
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                pattern = only(config.patterns)
                @test pattern.severity == DiagnosticSeverity.Hint
            end

            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "call/.*",
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "off")
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                pattern = only(config.patterns)
                @test pattern.match_type == "regex"
                @test pattern.pattern isa Regex
                @test pattern.pattern.pattern == "call/.*"
                @test pattern.severity == 0
            end

            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "Macro name `@namespace` not found",
                            "match_by" => "message",
                            "match_type" => "literal",
                            "severity" => "info")
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                pattern = only(config.patterns)
                @test pattern.match_by == "message"
                @test pattern.pattern == "Macro name `@namespace` not found"
                @test pattern.match_type == "literal"
            end

            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "Macro name `.*` not found",
                            "match_by" => "message",
                            "match_type" => "regex",
                            "severity" => "hint")
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                pattern = only(config.patterns)
                @test pattern.match_by == "message"
                @test pattern.pattern isa Regex
                @test pattern.pattern.pattern == "Macro name `.*` not found"
                @test pattern.severity == DiagnosticSeverity.Hint
                @test pattern.match_type == "regex"
            end

            let config_raw = Dict{String,Any}(
                    "enabled" => true,
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test1",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "info"),
                        Dict{String,Any}(
                            "pattern" => "test2",
                            "match_by" => "message",
                            "match_type" => "literal",
                            "severity" => "hint")
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                @test config.enabled === true
                @test config.patterns !== nothing
                @test length(config.patterns) == 2
            end

            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "binding/unused/argument",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "hint",
                            "path" => "test/**/*.jl")
                    ])
                config = JETLSCore.parse_config_from_dict(JETLSCore.DiagnosticConfig, config_raw)
                pattern = only(config.patterns)
                @test pattern.path !== nothing
                @test pattern.path isa Glob.FilenameMatch
                @test occursin(pattern.path, "test/dir/testfile.jl")
                # `**` should also match empty path segments (requires the `d = PATHNAME` flag)
                @test occursin(pattern.path, "test/testfile.jl")
                # `*` and `**` should not match leading dots in path segments (requires the `p = PERIOD` flag)
                @test !occursin(pattern.path, "test/.hidden/testfile.jl")
            end
        end

        @testset "invalid patterns" begin
            let config_raw = Dict{String,Any}(
                    "invalid" => [])
                @test_throws JETLSCore.InvalidKeyError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}( # missing `pattern`
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "info")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}( # missing `match_by`
                            "pattern" => "test",
                            "match_type" => "literal",
                            "severity" => "info")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}( # missing `match_type`
                            "pattern" => "test",
                            "match_by" => "code",
                            "severity" => "info")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}( # missing `severity`
                            "pattern" => "test",
                            "match_by" => "code",
                            "match_type" => "literal",)
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "invalid",
                            "severity" => "info",
                            "match_type" => "literal")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => Dict{String,Any}(),
                            "severity" => "info",
                            "match_type" => "literal")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "severity" => "invalid",
                            "match_type" => "literal")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "severity" => 5,
                            "match_type" => "literal")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "severity" => Dict{String,Any}(),
                            "match_type" => "literal")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "match_type" => "invalid",
                            "severity" => "info")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "match_type" => Dict{String,Any}(),
                            "severity" => "info")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "[invalid", # regex parse failure
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "info")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "info",
                            "invalid_key" => "value")
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
            let config_raw = Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "test",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "hint",
                            "path" => 123)
                    ])
                @test_throws JETLSCore.DiagnosticConfigError JETLSCore.parse_config_from_dict(
                    JETLSCore.DiagnosticConfig, config_raw)
            end
        end
    end

    @testset "apply_diagnostic_config!" begin
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE,
                    severity = DiagnosticSeverity.Information),
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE,
                    severity = DiagnosticSeverity.Warning),
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "binding/unused/argument",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "hint"),
                        Dict{String,Any}(
                            "pattern" => "binding/undef/.*",
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "off"),
                    ])))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test length(diagnostics) == 1
            @test only(diagnostics).code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE
            @test only(diagnostics).severity == DiagnosticSeverity.Hint
        end

        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_LIVE),
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE),
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "binding/undef/global",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "off"),
                    ])))
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, filepath2uri("/tmp/test.jl"), nothing)
            @test isempty(diagnostics)
        end

        # a legacy code matches only the diagnostics from the source that reported it
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_LIVE),
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE),
                make_test_diagnostic(;
                    code = JETLSCore.CALL_AMBIGUOUS_METHOD_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE),
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE,
                    severity = DiagnosticSeverity.Information),
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "lowering/undef-global-var",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "off"),
                        Dict{String,Any}(
                            "pattern" => "inference/.*",
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "hint"),
                    ])))
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, filepath2uri("/tmp/test.jl"), nothing)
            @test [(d.code, d.source, d.severity) for d in diagnostics] == [
                (JETLSCore.BINDING_UNDEF_GLOBAL_CODE, JETLSCore.DIAGNOSTIC_SOURCE_SAVE, DiagnosticSeverity.Hint),
                (JETLSCore.CALL_AMBIGUOUS_METHOD_CODE, JETLSCore.DIAGNOSTIC_SOURCE_SAVE, DiagnosticSeverity.Hint),
                (JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, JETLSCore.DIAGNOSTIC_SOURCE_LIVE, DiagnosticSeverity.Information)]
        end

        # a regex that matches the current codes is not matched against the legacy codes
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.CODE_LOADING_SKIPPED_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE),
                make_test_diagnostic(;
                    code = JETLSCore.CALL_NO_METHOD_CODE,
                    severity = DiagnosticSeverity.Warning,
                    source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE),
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "^(?!code-loading/skipped\$).*",
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "off"),
                    ])))
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, filepath2uri("/tmp/test.jl"), nothing)
            @test [d.code for d in diagnostics] == [JETLSCore.CODE_LOADING_SKIPPED_CODE]
        end

        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE,
                    severity = DiagnosticSeverity.Error,
                    message = "Macro name `@namespace` not found")
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "Macro name `@namespace` not found",
                            "match_by" => "message",
                            "match_type" => "literal",
                            "severity" => "info"),
                    ])))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test length(diagnostics) == 1
            @test only(diagnostics).severity == DiagnosticSeverity.Information
        end

        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE,
                    severity = DiagnosticSeverity.Error,
                    message = "Macro name `@interface` not found")
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "Macro name `.*` not found",
                            "match_by" => "message",
                            "match_type" => "regex",
                            "severity" => "hint"),
                    ])))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test length(diagnostics) == 1
            @test only(diagnostics).severity == DiagnosticSeverity.Hint
        end

        let method_error_message = """
                MethodError: no matching method found `sin(::Char)`

                The function `sin` exists, but no method is defined for this combination of argument types.

                Closest candidates are:
                - `sin(!Matched::Float64)`
                  @ Base.Math special/trig.jl:29"""
            let diagnostics = [
                    make_test_diagnostic(;
                        code = JETLSCore.CALL_NO_METHOD_CODE,
                        severity = DiagnosticSeverity.Warning,
                        message = method_error_message)
                ]
                manager = make_test_manager(Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}(
                        "patterns" => [
                            Dict{String,Any}(
                                "pattern" => "MethodError: no matching method found `sin(::Char)`",
                                "match_by" => "message",
                                "match_type" => "literal",
                                "severity" => "off"),
                        ])))
                uri = filepath2uri("/tmp/test.jl")
                JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
                @test isempty(diagnostics)
            end
            let diagnostics = [
                    make_test_diagnostic(;
                        code = JETLSCore.CALL_NO_METHOD_CODE,
                        severity = DiagnosticSeverity.Warning,
                        message = method_error_message)
                ]
                manager = make_test_manager(Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}(
                        "patterns" => [
                            Dict{String,Any}(
                                "pattern" => "^MethodError: .*`sin\\(::Char\\)`\$",
                                "match_by" => "message",
                                "match_type" => "regex",
                                "severity" => "hint"),
                        ])))
                uri = filepath2uri("/tmp/test.jl")
                JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
                @test length(diagnostics) == 1
                @test only(diagnostics).severity == DiagnosticSeverity.Hint
            end
            let diagnostics = [
                    make_test_diagnostic(;
                        code = JETLSCore.CALL_NO_METHOD_CODE,
                        severity = DiagnosticSeverity.Warning,
                        message = method_error_message)
                ]
                manager = make_test_manager(Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}(
                        "patterns" => [
                            Dict{String,Any}(
                                "pattern" => method_error_message,
                                "match_by" => "message",
                                "match_type" => "literal",
                                "severity" => "off"),
                            Dict{String,Any}(
                                "pattern" => "Closest candidates are:",
                                "match_by" => "message",
                                "match_type" => "regex",
                                "severity" => "off"),
                        ])))
                uri = filepath2uri("/tmp/test.jl")
                JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
                @test length(diagnostics) == 1
                @test only(diagnostics).severity == DiagnosticSeverity.Warning
            end
        end

        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE,
                    severity = DiagnosticSeverity.Information)
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "enabled" => false)))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test isempty(diagnostics)
        end

        # message-based patterns should have higher priority than code-based patterns
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE,
                    severity = DiagnosticSeverity.Error,
                    message = "Macro name `@interface` not found")
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "lowering/macro-expansion-error",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "hint"),
                        Dict{String,Any}(
                            "pattern" => "Macro name `@interface` not found",
                            "match_by" => "message",
                            "match_type" => "literal",
                            "severity" => "info"),
                    ])))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test length(diagnostics) == 1
            @test only(diagnostics).severity == DiagnosticSeverity.Information
        end

        # Later rules win when patterns have the same priority.
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE,
                    severity = DiagnosticSeverity.Error)
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "lowering/.*",
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "warn"),
                        Dict{String,Any}(
                            "pattern" => "binding/unused/argument",
                            "match_by" => "code",
                            "match_type" => "regex",
                            "severity" => "hint"),
                    ])))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test length(diagnostics) == 1
            @test only(diagnostics).severity == DiagnosticSeverity.Hint
        end

        @testset "path matching" begin
            let diagnostics = [
                    make_test_diagnostic(;
                        code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE,
                        severity = DiagnosticSeverity.Error,
                        message = "Macro name `@namespace` not found")
                ]
                manager = make_test_manager(Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}(
                        "patterns" => [
                            Dict{String,Any}(
                                "pattern" => "Macro name `@namespace` not found",
                                "match_by" => "message",
                                "match_type" => "literal",
                                "severity" => "info",
                                "path" => "LSP/src/**/*.jl")
                        ])))
                uri = filepath2uri("/path/to/LSP/src/subdir/protocol.jl")
                root_path = Sys.iswindows() ? "/PATH/TO" : "/path/to"
                JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, root_path)
                @test length(diagnostics) == 1
                @test only(diagnostics).severity == DiagnosticSeverity.Information
            end

            let diagnostics = [
                    make_test_diagnostic(;
                        code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE,
                        severity = DiagnosticSeverity.Error,
                        message = "Macro name `@namespace` not found")
                ]
                manager = make_test_manager(Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}(
                        "patterns" => [
                            Dict{String,Any}(
                                "pattern" => "Macro name `@namespace` not found",
                                "match_by" => "message",
                                "match_type" => "literal",
                                "severity" => "info",
                                "path" => "LSP/src/**/*.jl")
                        ])))
                uri = filepath2uri("/path/to/other/src/protocol.jl")
                JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, "/path/to")
                @test length(diagnostics) == 1
                @test only(diagnostics).severity == DiagnosticSeverity.Error
            end

            let diagnostics = [
                    make_test_diagnostic(;
                        code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE,
                        severity = DiagnosticSeverity.Information)
                ]
                manager = make_test_manager(Dict{String,Any}(
                    "diagnostic" => Dict{String,Any}(
                        "patterns" => [
                            Dict{String,Any}(
                                "pattern" => ".*",
                                "match_by" => "code",
                                "match_type" => "regex",
                                "severity" => "off",
                                "path" => "test/**/*.jl")
                        ])))
                uri = filepath2uri("/path/to/test/foo/bar.jl")
                root_path = Sys.iswindows() ? "/PATH/TO" : "/path/to"
                JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, root_path)
                @test isempty(diagnostics)
            end
        end

        # diagnostics with severity=0 are filtered out when no pattern enables them
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.IMPORT_UNSORTED_NAMES_CODE,
                    severity = 0)
            ]
            manager = make_test_manager(Dict{String,Any}())
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test isempty(diagnostics)
        end

        # diagnostics with severity=0 can be enabled via patterns
        let diagnostics = [
                make_test_diagnostic(;
                    code = JETLSCore.IMPORT_UNSORTED_NAMES_CODE,
                    severity = 0)
            ]
            manager = make_test_manager(Dict{String,Any}(
                "diagnostic" => Dict{String,Any}(
                    "patterns" => [
                        Dict{String,Any}(
                            "pattern" => "import/unsorted-names",
                            "match_by" => "code",
                            "match_type" => "literal",
                            "severity" => "hint")
                    ])))
            uri = filepath2uri("/tmp/test.jl")
            JETLSCore.apply_diagnostic_config!(diagnostics, manager, uri, nothing)
            @test length(diagnostics) == 1
            @test only(diagnostics).severity == DiagnosticSeverity.Hint
        end
    end
end

end # module test_diagnostics
