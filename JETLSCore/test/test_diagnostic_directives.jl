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

function get_live_diagnostics(text::AbstractString; apply_directives::Bool = true)
    uri = LOWERING_DIAGNOSTICS_URI
    server = JETLSCore.Server()
    fi = JETLSCore.cache_file_info!(server, uri, 1, text)
    JETLSCore.cache_out_of_scope!(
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
