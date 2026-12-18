module test_diagnostic_directives

using Test
using JETLSCore
using JETLSCore.LSP
using JETLSCore.LSP.URIs2

include("setup.jl")
include("lowering-diagnostic-utils.jl")

module lowering_module end

function directive_lines(text::AbstractString)
    fi = JETLSCore.FileInfo(#=version=#0, text, joinpath(@__DIR__, "testfile_directives.jl"))
    directives = JETLSCore.parse_diagnostic_directives(fi)
    directives === nothing && return Pair{Vector{String},UnitRange{Int}}[]
    return Pair{Vector{String},UnitRange{Int}}[d.codes => d.lines for d in directives]
end

@testset "`parse_diagnostic_directives`" begin
    # `disable-next` covers the lines of the node starting after it
    @test directive_lines("""
        # jetls: disable-next=call/no-method
        f() = println(1,
                      sin(1, 2))
        """) == [["call/no-method"] => 1:2]
    @test directive_lines("""
        f() = println(1,
                      # jetls: disable-next=call/no-method
                      sin(1, 2))
        """) == [["call/no-method"] => 2:2]
    @test directive_lines("""
        # jetls: disable-next=binding/unused/argument,call/no-method
        function f(x, y)
            return sin(x, "a")
        end
        """) == [["binding/unused/argument", "call/no-method"] => 1:3]
    @test directive_lines("""
        # jetls: disable-next=binding/undef/global
        f() = \"\"\"
            \$(undefined_name)
            \"\"\"
        """) == [["binding/undef/global"] => 1:3]
    @test directive_lines("""
        function f(x)
            # jetls: disable-next=binding/unused/local
            y = x

            return x
        end
        """) == [["binding/unused/local"] => 2:2]

    # the node of an element after a `,` holds the comment, but still starts at the token
    @test directive_lines("""
        const DEFAULTS = Dict(
            :timeout => 30,
            # jetls: disable-next=binding/undef/global
            :backend => something(
                EXT_BACKEND, :default),
        )
        """) == [["binding/undef/global"] => 3:4]
    @test directive_lines("""
        f(a,
          # jetls: disable-next=call/no-method
          label = string("n = ",
                         length(xs, 1)))
        """) == [["call/no-method"] => 2:3]

    # the node of a row of a matrix ends with the indentation of the next row
    @test directive_lines("""
        J = [
            # jetls: disable-next=call/no-method
            fx(x, y) fy(x, y)
            gx(x, y) gy(x, y)
        ]
        """) == [["call/no-method"] => 2:2]
    @test directive_lines("""
        J = [
            fx(x, y) fy(x, y)
            # jetls: disable-next=call/no-method
            gx(x, y) gy(x, y)
            hx(x, y) hy(x, y)
        ]
        """) == [["call/no-method"] => 3:3]

    # stacked directives apply to the same node
    @test directive_lines("""
        # jetls: disable-next=binding/unused/argument
        # jetls: disable-next=call/no-method
        function f(x, y)
            return sin(x, "a")
        end
        """) == [["binding/unused/argument"] => 2:4, ["call/no-method"] => 2:4]

    # `disable-line` covers its own line
    @test directive_lines("""
        function f(x, y)  # jetls: disable-line=binding/unused/argument
            return x
        end
        """) == [["binding/unused/argument"] => 0:0]

    # spaces, reasons, and an empty code
    @test directive_lines("""
        #jetls:disable-next=call/no-method
        f() = sin(1, 2)
        """) == [["call/no-method"] => 1:1]
    @test directive_lines("""
        # jetls: disable-next = call/no-method, binding/unused/argument -- required by the interface
        f(x) = sin(1, 2)
        """) == [["call/no-method", "binding/unused/argument"] => 1:1]
    @test directive_lines("""
        # jetls: disable-next=call/no-method,
        f() = sin(1, 2)
        """) == [["call/no-method"] => 1:1]

    # the codes that a directive cannot suppress are dropped
    @test directive_lines("""
        f(x) = 1  # jetls: disable-line=directive/invalid,binding/unused/argument,call/nomethod
        """) == [["binding/unused/argument"] => 0:0]
    @test isempty(directive_lines("""
        # jetls: disable-next=lowering/unused-argument
        f(x) = 1
        """))

    # `expect-*` directives apply to the same lines as `disable-*` ones
    let fi = JETLSCore.FileInfo(#=version=#0, """
            # jetls: expect-next=call/no-method
            f() = sin(1, 2)
            g(x) = 1  # jetls: expect-line=binding/unused/argument
            h(x) = 1  # jetls: disable-line=binding/unused/argument
            """, joinpath(@__DIR__, "testfile_directives.jl"))
        directives = JETLSCore.parse_diagnostic_directives(fi)
        @test [(d.codes, d.lines, d.expect) for d in directives] == [
            (["call/no-method"], 1:1, true),
            (["binding/unused/argument"], 2:2, true),
            (["binding/unused/argument"], 3:3, false)]
    end

    # a file may start with a UTF-8 byte order mark
    @test directive_lines("\ufeff# jetls: disable-next=binding/unused/argument\nf(x, y) = x\n") ==
        [["binding/unused/argument"] => 1:1]

    # not directives
    for text in (
            "#= jetls: disable-next=call/no-method =#\nf() = sin(1, 2)\n",
            "s = \"\"\"\n# jetls: disable-next=call/no-method\n\"\"\"\nf() = sin(1, 2)\n",
            "# JETLS: disable-next=call/no-method\nf() = sin(1, 2)\n",
            "# jetls: disable=call/no-method\nf() = sin(1, 2)\n",
            "# jetls: disable-next=\nf() = sin(1, 2)\n",
            "# jetls: disable-next=call/no-method -- a reason\n",
            "function f()\n    return sin(1, 2)\n    # jetls: disable-next=call/no-method\nend\n",
            "f(x) = 1  # jetls: disable-next=binding/unused/argument\ng(y) = 2\n")
        @test isempty(directive_lines(text))
    end
end

function directive_diagnostics(text::AbstractString)
    fi = JETLSCore.FileInfo(#=version=#0, text, joinpath(@__DIR__, "testfile_directives.jl"))
    diagnostics = Diagnostic[]
    JETLSCore.parse_diagnostic_directives(fi; diagnostics)
    return diagnostics
end

# `marked_text` marks the range of the only diagnostic with `│`
function test_directive_diagnostic(
        marked_text::AbstractString, message::String;
        replacement::Union{Nothing,String} = nothing
    )
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    diagnostic = only(directive_diagnostics(text))
    @test diagnostic.code == JETLSCore.DIRECTIVE_INVALID_CODE
    @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
    @test diagnostic.severity == DiagnosticSeverity.Warning
    @test diagnostic.range == Range(; start = positions[1], var"end" = positions[2])
    @test diagnostic.message == message
    if replacement === nothing
        @test diagnostic.data === nothing
    else
        @test diagnostic.data == InvalidDirectiveData(replacement)
    end
end

@testset "`directive/invalid`" begin
    # malformed directives
    for marked_text in (
            "│# jetls: disable=call/no-method│\nf() = sin(1, 2)\n",
            "│# jetls: disable-nxt=call/no-method│\nf() = sin(1, 2)\n",
            "│# jetls: disable-next call/no-method│\nf() = sin(1, 2)\n",
            "│# jetls: expect=call/no-method│\nf() = sin(1, 2)\n",
            "f() = 1  │# jetls:│\n")
        test_directive_diagnostic(marked_text,
            "Invalid diagnostic directive; expected `disable-next=<codes>`, `disable-line=<codes>`, `expect-next=<codes>`, or `expect-line=<codes>`")
    end
    for marked_text in (
            "│# jetls: disable-next=│\nf() = sin(1, 2)\n",
            "│# jetls: disable-next= -- a reason│\nf() = sin(1, 2)\n",
            "│# jetls: disable-next= , -- a reason│\nf() = sin(1, 2)\n")
        test_directive_diagnostic(marked_text, "This diagnostic directive lists no diagnostic codes")
    end

    # codes
    test_directive_diagnostic("""
        # jetls: disable-next=│call/nomethod│
        f() = sin(1, 2)
        """, "Unknown diagnostic code `call/nomethod`")
    # without whitespace before `--`, the reason is a part of the code
    test_directive_diagnostic("""
        # jetls: disable-next=│call/no-method-- a reason│
        f() = sin(1, 2)
        """, "Unknown diagnostic code `call/no-method-- a reason`")
    test_directive_diagnostic("""
        f(x) = 1  # jetls: disable-line=binding/unused/argument, │syntax/parse-error│
        """, "Diagnostic directives cannot suppress `syntax/parse-error` diagnostics")
    test_directive_diagnostic("""
        # jetls: disable-next=│directive/invalid│ -- a reason
        f() = 1
        """, "Diagnostic directives cannot suppress `directive/invalid` diagnostics")
    test_directive_diagnostic("""
        # jetls: disable-next=│lowering/unused-argument│
        f(x) = 1
        """, "Legacy diagnostic code `lowering/unused-argument` is not supported; use `binding/unused/argument` instead";
        replacement = "binding/unused/argument")
    test_directive_diagnostic("""
        # jetls: disable-next=│inference/method-error│
        f() = sin(1, 2)
        """, "Legacy diagnostic code `inference/method-error` is not supported; its diagnostics are now reported as `call/no-method`, `call/ambiguous-method`, and `call/keyword/unsupported`")
    let diagnostics = directive_diagnostics("""
            # jetls: disable-next=call/nomethod, binding/unused/argument ,lowering/unused-local
            f(x) = 1
            """)
        @test length(diagnostics) == 2
        @test diagnostics[1].message == "Unknown diagnostic code `call/nomethod`"
        @test diagnostics[2].data == InvalidDirectiveData("binding/unused/local")
    end

    # placement
    test_directive_diagnostic("""
        f(x) = 1  # jetls: │disable-next│=binding/unused/argument
        g(y) = 2
        """, "`disable-next` after code has no effect; use `disable-line` to suppress diagnostics on this line";
        replacement = "disable-line")
    test_directive_diagnostic("""
        # jetls: │disable-line│=binding/unused/argument
        f(x) = 1
        """, "`disable-line` on a line of its own has no effect; use `disable-next` to suppress diagnostics in the code that follows";
        replacement = "disable-next")
    test_directive_diagnostic("""
        f(x) = 1  # jetls: │expect-next│=binding/unused/argument
        g(y) = 2
        """, "`expect-next` after code has no effect; use `expect-line` to expect diagnostics on this line";
        replacement = "expect-line")
    test_directive_diagnostic("""
        # jetls:│expect-line│ = binding/unused/argument
        f(x) = 1
        """, "`expect-line` on a line of its own has no effect; use `expect-next` to expect diagnostics in the code that follows";
        replacement = "expect-next")
    test_directive_diagnostic("""
        f() = 1
        │# jetls: disable-next=call/no-method -- a reason│
        """, "No statement or expression follows this `disable-next` directive")
    test_directive_diagnostic("""
        function f()
            return sin(1, 2)
            │# jetls: disable-next=call/no-method│
        end
        """, "No statement or expression follows this `disable-next` directive")
    test_directive_diagnostic("""
        f() = 1
        │# jetls: expect-next=call/no-method│
        """, "No statement or expression follows this `expect-next` directive")

    # valid directives and other comments
    for text in (
            "# jetls: disable-next=call/no-method -- a reason\nf() = sin(1, 2)\n",
            "f(x, y) = 1  # jetls: disable-line=binding/unused/argument,call/no-method\n",
            "# jetls: expect-next=call/no-method\nf() = sin(1, 2)\n",
            "#= jetls: disable=call/no-method =#\nf() = sin(1, 2)\n",
            "# JETLS: a note\nf() = sin(1, 2)\n",
            "s = \"\"\"\n# jetls: disable=call/no-method\n\"\"\"\n")
        @test isempty(directive_diagnostics(text))
    end
end

function get_live_diagnostics(
        text::AbstractString; apply_directives::Bool = true, context::Bool = true
    )
    uri = LOWERING_DIAGNOSTICS_URI
    server = JETLSCore.Server()
    fi = JETLSCore.cache_file_info!(server, uri, 1, text)
    context && JETLSCore.cache_out_of_scope!(
        server.state.analysis_manager, uri, JETLSCore.OutOfScope(lowering_module))
    diagnostics = JETLSCore.compute_live_diagnostics!(
        JETLSCore.DefUsedNamesCache(), server, uri, fi, #=snapshot=#nothing,
        JETLSCore.DUMMY_CANCEL_FLAG; apply_directives)
    JETLSCore.check_syntax_tree0(fi)
    return diagnostics
end

@testset "live diagnostics" begin
    text = """
    function f(x, y)
        # jetls: disable-next=binding/unused/local
        a = 1
        b = 2  # jetls: disable-line=call/no-method
        return x
    end
    """
    let diagnostics = get_live_diagnostics(text)
        @test count(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, diagnostics) == 1
        unused_local = only(filter(d -> d.code == JETLSCore.BINDING_UNUSED_LOCAL_CODE, diagnostics))
        @test unused_local.range.start.line == 3
    end
    let diagnostics = get_live_diagnostics(text; apply_directives = false)
        @test count(d -> d.code == JETLSCore.BINDING_UNUSED_LOCAL_CODE, diagnostics) == 2
        # the diagnostics given, which may be the vector of the per-file cache, stay as they are
        original = copy(diagnostics)
        fi = JETLSCore.FileInfo(#=version=#0, text, joinpath(@__DIR__, "testfile_directives.jl"))
        @test length(JETLSCore.apply_diagnostic_directives(diagnostics, fi)) == length(original) - 1
        @test diagnostics == original
    end

    # `directive/invalid` is reported, but not suppressed by the directive it is reported on
    let diagnostics = get_live_diagnostics("""
            f(x) = x  # jetls: disable-line=directive/invalid,call/nomethod
            """)
        @test count(d -> d.code == JETLSCore.DIRECTIVE_INVALID_CODE, diagnostics) == 2
    end
end

@testset "full-analysis diagnostics" begin
    script_code = """
    function f()
        # jetls: disable-next=call/no-method
        a = sin(1, "a")
        return a
    end
    g() = sin(1, "b")
    function h()
        return println(1,
            # jetls: disable-next=binding/undef/global
            undefined_name)
    end
    """
    withscript(script_code) do script_path
        uri = filepath2uri(script_path)
        withserver() do (; server, writereadmsg, readmsg)
            (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
            @test raw_res isa PublishDiagnosticsNotification
            let diagnostics = raw_res.params.diagnostics
                no_method = only(filter(d -> d.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics))
                @test no_method.range.start.line == 5
                @test !any(d -> d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE, diagnostics)
            end
            # the full analysis on Julia 1.13 reports `undefined_name` on the line of the
            # `return` statement, which the directive does not cover; the live diagnostic
            # that the directive suppresses still hides it
            let diagnostics = scan_live_diagnostics!(server, readmsg)[uri].diagnostics
                @test !any(d -> d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE, diagnostics)
                @test count(d -> d.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics) == 1
            end
        end
    end
end

@testset "the codes whose directives are judged" begin
    judged = union(JETLSCore.LIVE_JUDGED_CODES, JETLSCore.SAVE_JUDGED_CODES)
    @test isempty(intersect(JETLSCore.LIVE_JUDGED_CODES, JETLSCore.SAVE_JUDGED_CODES))
    @test isempty(intersect(judged, JETLSCore.DIRECTIVE_UNSUPPRESSIBLE_CODES))
    @test setdiff(JETLSCore.ALL_DIAGNOSTIC_CODES,
        judged, JETLSCore.DIRECTIVE_UNSUPPRESSIBLE_CODES) ==
        Set([JETLSCore.BINDING_UNDEF_GLOBAL_CODE, JETLSCore.DEPRECATION_METHOD_CODE])
end

unfulfilled_diagnostics(diagnostics::Vector{Diagnostic}) =
    filter(d -> d.code == JETLSCore.DIRECTIVE_UNFULFILLED_CODE, diagnostics)
unused_diagnostics(diagnostics::Vector{Diagnostic}) =
    filter(d -> d.code == JETLSCore.DIRECTIVE_UNUSED_CODE, diagnostics)

@testset "`directive/unfulfilled` of live diagnostics" begin
    let (text, positions) = JETLSCore.get_text_and_positions("""
            # jetls: expect-next=binding/unused/argument
            f(x) = 1
            # jetls: expect-next=│binding/unused/argument│ -- a reason
            g(x) = x
            h(x) = 1  # jetls: expect-line=binding/unused/argument, │binding/unused/local│
            """)
        diagnostics = get_live_diagnostics(text)
        @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, diagnostics)
        unfulfilled = unfulfilled_diagnostics(diagnostics)
        @test length(unfulfilled) == 2
        @test all(unfulfilled) do d
            d.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE &&
                d.severity == DiagnosticSeverity.Warning
        end
        @test unfulfilled[1].range == Range(; start = positions[1], var"end" = positions[2])
        @test unfulfilled[1].message ==
            "No `binding/unused/argument` diagnostic is reported where this directive expects one"
        @test unfulfilled[2].range == Range(; start = positions[3], var"end" = positions[4])
        @test unfulfilled[2].message ==
            "No `binding/unused/local` diagnostic is reported where this directive expects one"
    end

    # the codes that full analysis reports are not judged by live analysis
    @test isempty(unfulfilled_diagnostics(get_live_diagnostics("""
        # jetls: expect-next=call/no-method, binding/undef/global, deprecation/method
        f(x) = x
        """)))

    # nor are any codes without the module context of full analysis
    let text = """
        # jetls: expect-next=binding/unused/argument
        f(x) = x
        """
        @test length(unfulfilled_diagnostics(get_live_diagnostics(text))) == 1
        @test isempty(unfulfilled_diagnostics(get_live_diagnostics(text; context = false)))
    end

    # directives cannot suppress `directive/unfulfilled`
    let diagnostics = get_live_diagnostics("""
            f(x) = x  # jetls: expect-line=binding/unused/argument, directive/unfulfilled
            """)
        @test length(unfulfilled_diagnostics(diagnostics)) == 1
        @test count(d -> d.code == JETLSCore.DIRECTIVE_INVALID_CODE, diagnostics) == 1
    end
end

@testset "`directive/unused` of live diagnostics" begin
    let (text, positions) = JETLSCore.get_text_and_positions("""
            # jetls: disable-next=binding/unused/argument
            f(x) = 1
            # jetls: disable-next=│binding/unused/argument│, call/no-method -- a reason
            g(x) = x
            """)
        diagnostics = get_live_diagnostics(text)
        @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, diagnostics)
        @test isempty(unfulfilled_diagnostics(diagnostics))
        unused = only(unused_diagnostics(diagnostics))
        @test unused.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test unused.severity == DiagnosticSeverity.Information
        @test unused.tags == [DiagnosticTag.Unnecessary]
        @test unused.range == Range(; start = positions[1], var"end" = positions[2])
        @test unused.message == "This directive suppresses no `binding/unused/argument` diagnostic"
    end

    # not judged without the module context of full analysis
    let text = """
        # jetls: disable-next=binding/unused/argument
        f(x) = x
        """
        @test length(unused_diagnostics(get_live_diagnostics(text))) == 1
        @test isempty(unused_diagnostics(get_live_diagnostics(text; context = false)))
    end
end

function get_package_live_diagnostics(text::AbstractString; complete::Bool)
    uri = LOWERING_DIAGNOSTICS_URI
    server = JETLSCore.Server()
    fi = JETLSCore.cache_file_info!(server, uri, 1, text)
    context_module = Module(:DirectivesPkg)
    entry = JETLSCore.PackageSourceAnalysisEntry(@__DIR__, uri, Base.PkgId(context_module))
    cache_analysis_result!(server, entry, [uri], context_module; complete)
    diagnostics = JETLSCore.compute_live_diagnostics!(JETLSCore.DefUsedNamesCache(),
        server, uri, fi, #=snapshot=#nothing, JETLSCore.DUMMY_CANCEL_FLAG)
    JETLSCore.check_syntax_tree0(fi)
    return diagnostics
end

@testset "`binding/unused/global` is judged only where it is reported" begin
    text = """
    export api
    # jetls: disable-next=binding/unused/global, binding/unused/argument
    api() = helper()
    # jetls: expect-next=binding/unused/global
    helper() = 1
    # jetls: disable-next=binding/unused/global
    dead() = 1
    """
    let diagnostics = get_package_live_diagnostics(text; complete = true)
        @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_GLOBAL_CODE, diagnostics)
        unused = unused_diagnostics(diagnostics)
        @test all(d -> d.range.start.line == 1, unused)
        @test Set(d.message for d in unused) == Set((
            "This directive suppresses no `binding/unused/global` diagnostic",
            "This directive suppresses no `binding/unused/argument` diagnostic"))
        unfulfilled = only(unfulfilled_diagnostics(diagnostics))
        @test unfulfilled.range.start.line == 3
        @test unfulfilled.message == "No `binding/unused/global` diagnostic is reported where this directive expects one"
    end
    # e.g. full analysis stopped at a top-level error
    let diagnostics = get_package_live_diagnostics(text; complete = false)
        @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_GLOBAL_CODE, diagnostics)
        @test only(unused_diagnostics(diagnostics)).message == "This directive suppresses no `binding/unused/argument` diagnostic"
        @test isempty(unfulfilled_diagnostics(diagnostics))
    end
end

@testset "directives on `@static` code are not judged" begin
    diagnostics = get_live_diagnostics("""
        @static if Sys.iswindows()
            # jetls: disable-next=binding/unused/argument
            f(x) = x
        else
            # jetls: expect-next=binding/unused/argument
            f(x) = x
        end
        # jetls: expect-next=binding/unused/argument
        Base.@static if true
            g(x) = x
        end
        @Base.static if Sys.iswindows()
            k(x) = x  # jetls: disable-line=binding/unused/argument
        end
        @inline function m(x)
            @static if VERSION < v"1.0"
                # jetls: disable-next=binding/unused/local
                y = x
            end
            return x  # jetls: disable-line=binding/unused/argument
        end
        h(x) = x  # jetls: disable-line=binding/unused/argument
        """)
    @test isempty(unfulfilled_diagnostics(diagnostics))
    @test sort!([d.range.start.line for d in unused_diagnostics(diagnostics)]) == [19, 21]
end

@testset "judged directives of full-analysis diagnostics" begin
    let script_code = """
        function f()
            # jetls: expect-next=call/no-method
            return sin(1, "a")
        end
        # jetls: expect-next=call/no-method, binding/unused/argument
        g(x) = sin(1)
        # jetls: disable-next=call/no-method
        h() = sin(1)
        """
        withscript(script_code) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; server, writereadmsg, readmsg)
                (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
                @test raw_res isa PublishDiagnosticsNotification
                let diagnostics = raw_res.params.diagnostics
                    @test !any(d -> d.code == JETLSCore.CALL_NO_METHOD_CODE, diagnostics)
                    unfulfilled = only(unfulfilled_diagnostics(diagnostics))
                    @test unfulfilled.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                    @test unfulfilled.range.start == Position(; line = 4, character = 21)
                    @test unfulfilled.message ==
                        "No `call/no-method` diagnostic is reported where this directive expects one"
                    unused = only(unused_diagnostics(diagnostics))
                    @test unused.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                    @test unused.range.start == Position(; line = 6, character = 22)
                end
                # live analysis judges `binding/unused/argument`, which it reports
                let diagnostics = scan_live_diagnostics!(server, readmsg)[uri].diagnostics
                    @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, diagnostics)
                    @test only(unfulfilled_diagnostics(diagnostics)).source ==
                        JETLSCore.DIAGNOSTIC_SOURCE_SAVE
                end
            end
        end
    end

    # an analysis that stops at a top-level error does not judge
    let script_code = """
        # jetls: expect-next=call/no-method
        f() = sin(1)
        struct ToplevelError
            x::Unexisting
        end
        """
        withscript(script_code) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; server, writereadmsg, readmsg)
                (; raw_res) = writereadmsg(make_DidOpenTextDocumentNotification(uri, script_code))
                @test raw_res isa PublishDiagnosticsNotification
                let diagnostics = raw_res.params.diagnostics
                    @test any(d -> d.code == JETLSCore.CODE_LOADING_ERROR_CODE, diagnostics)
                    @test isempty(unfulfilled_diagnostics(diagnostics))
                end
                settle_live_diagnostics!(server, readmsg)
            end
        end
    end
end

function wait_for_new_analysis_result(
        manager::JETLSCore.AnalysisManager, uri::URI, prev_result; timeout::Float64 = 60.0
    )
    # an analysis caches an intermediate result, with the diagnostics of the previous
    # result, before signature analysis, and leaves `pending_analyses` only after caching
    # the final one
    settled() = isempty(JETLSCore.load(manager.debounced)) &&
        isempty(JETLSCore.load(manager.pending_analyses))
    deadline = time() + timeout
    while time() < deadline
        if settled()
            result = JETLSCore.get_analysis_info(manager, uri)
            result isa JETLSCore.AnalysisResult && result !== prev_result && return result
        end
        sleep(0.05)
    end
    error("Timed out waiting for a new analysis result of $uri")
end

@testset "full-analysis diagnostics of unsaved buffers" begin
    uri = filename2uri("Untitled-directives")
    withserver() do (; server, writemsg, writereadmsg, readmsg)
        manager = server.state.analysis_manager
        writereadmsg(make_DidOpenTextDocumentNotification(uri, """

            struct S
                a::Integer
                b::Real
            end
            """))
        result = wait_for_new_analysis_result(manager, uri, nothing)
        # the saved cache of an unsaved buffer keeps the text at opening, while full
        # analysis reads the current one
        writemsg(make_DidChangeTextDocumentNotification(uri, """
            struct S
                a::Integer
                b::Real # jetls: disable-line=definition/abstract-field
            end
            """, 2); check = false)
        result = wait_for_new_analysis_result(manager, uri, result)
        diagnostic = only(filter(result.uri2diagnostics[uri]) do d
            d.code == JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE
        end)
        @test diagnostic.range.start.line == 1
        settle_live_diagnostics!(server, readmsg)
    end
end

end # module test_diagnostic_directives
