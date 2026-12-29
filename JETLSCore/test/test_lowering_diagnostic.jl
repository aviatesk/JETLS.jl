module test_lowering_diagnostics

using Test
using JETLSCore
using JETLSCore: JL, JS
using JETLSCore.LSP
using JETLSCore.LSP.URIs2

include("setup.jl")
include("jsjl-utils.jl")
include("lowering-diagnostic-utils.jl")

module lowering_module
const B = Base
macro generated_label()
    return :(@label generated)
end
end # lowering_module

macro gen_unused(x)
    quote
        unused = nothing
        $(esc(x))
    end
end

macro expect_symbol(x)
    x isa Symbol || error("expected a Symbol")
    return x
end

macro just_return(x)
    :($(esc(x)))
end

length_utf16(s::AbstractString) = sum(c::Char -> codepoint(c) < 0x10000 ? 1 : 2, collect(s); init=0)

# A context module where `@static` conditions referencing `DEV_MODE` can be evaluated.
module static_dev_mode_module
    const DEV_MODE = false
end

@testset HierarchicalTestSet "unused binding detection" begin
    let diagnostics = get_lowering_diagnostics("""
        y = let x = 42
            sin(42)
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused local binding `x`"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("y = let ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("y = let x")
    end

    let diagnostics = get_lowering_diagnostics("""
        function foo(x, y)
            return x
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused argument `y`"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.var"end".line == 0
    end

    @testset "generated quote-local shadowing" begin
        for src in (
                """
                @generated function foo(x)
                    return :(let x = 1
                        x
                    end)
                end
                """,
                """
                Base.@generated function foo(x)
                    return :(let x = 1
                        x
                    end)
                end
                """,
                """
                @generated function foo(x)
                    return :(function inner(x)
                        x
                    end)
                end
                """,
                """
                @generated function foo(x)
                    return :(map(1:2) do x
                        x
                    end)
                end
                """,
                """
                @generated function foo(x)
                    return :([x + 1 for x in 1:2])
                end
                """)
            diagnostics = get_lowering_diagnostics(src; code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `x`"
        end
    end

    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            local y
            return x
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused local binding `y`"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.var"end".line == 1
    end

    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            str = "(\$x)"
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNUSED_LOCAL_CODE
        @test diagnostic.message ==
            "Local binding `str` is not read; consider `return str` to return it explicitly"
        @test diagnostic.severity == DiagnosticSeverity.Information
    end
    # `return x` returns a part of the destructured value rather than the value itself
    let diagnostics = get_lowering_diagnostics("""
        function foo(row)
            (; x) = row
        end
        """)
        @test length(diagnostics) == 1
        @test only(diagnostics).message == "Unused local binding `x`"
    end
    let diagnostics = get_lowering_diagnostics("""
        function foo(t)
            x, y = t
        end
        """)
        @test length(diagnostics) == 2
        @test all(diagnostic -> startswith(diagnostic.message, "Unused local binding"), diagnostics)
    end

    let diagnostics = get_lowering_diagnostics("""
        function foo(x; y=nothing)
            return x
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused argument `y`"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.var"end".line == 0
    end

    let diagnostics = get_lowering_diagnostics("""
        \"\"\"Docstring\"\"\"
        function foo(x, y)
            return x
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused argument `y`"
    end

    let diagnostics = get_lowering_diagnostics("""
        function foo(x; y)
            return x, y
        end
        """)
        @test isempty(diagnostics)
    end

    let diagnostics = get_lowering_diagnostics("""
        let x = collect(1:10)
            ys = [x for (i, x) in enumerate(x)]
            ys
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused local binding `i`"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.var"end".line == 1
    end

    @testset "typed local" begin
        for text in ("""
                function f(io)
                    local │x│::UInt8 = read(io, UInt8)
                    return nothing
                end
                """, """
                function f(n)
                    │x│::Int = n
                    return nothing
                end
                """, """
                function f(n)
                    local │x│::Int
                    x = n
                    return nothing
                end
                """, """
                function f()
                    local │x│::Int
                    return nothing
                end
                """, """
                let
                    │x│::Int = 1
                    nothing
                end
                """)
            clean_text, positions = JETLSCore.get_text_and_positions(text)
            diagnostics = get_lowering_diagnostics(clean_text;
                code = JETLSCore.BINDING_UNUSED_LOCAL_CODE)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused local binding `x`"
            @test diagnostic.range.start == positions[1]
            @test diagnostic.range.var"end" == positions[2]
        end

        for text in ("""
                function f(io)
                    local x::UInt8 = read(io, UInt8)
                    return x
                end
                """, """
                function f(n)
                    x::Int = n
                    return x
                end
                """, """
                function f(n)
                    local x::Int
                    x = n
                    return x
                end
                """, """
                function f(n)
                    x::Int = n
                    return () -> x
                end
                """)
            @test isempty(get_lowering_diagnostics(text;
                code = JETLSCore.BINDING_UNUSED_LOCAL_CODE))
        end

        # `return x` would return `n` converted to `Float64`, not the value of the
        # assignment
        let diagnostic = only(get_lowering_diagnostics("""
                function f(n)
                    x::Float64 = n
                end
                """; code = JETLSCore.BINDING_UNUSED_LOCAL_CODE))
            @test diagnostic.message == "Unused local binding `x`"
            data = diagnostic.data
            @test data isa JETLSCore.UnusedVariableData
            @test data.is_typed
            @test data.return_insert_position === nothing
        end
    end

    @testset "Arguments that are only used within argument list" begin
        @test isempty(get_lowering_diagnostics("hasmatch(x::RegexMatch, y::Bool=isempty(x.matches)) = y"))
        @test """
        function CompletionItem(item::CompletionItem; label::String=item.label, kind::Union{Nothing,Int}=item.kind)
            return CompletionItem(; label, kind)
        end
        """ |> get_lowering_diagnostics |> isempty
        let diagnostics = get_lowering_diagnostics("""
            hasmatch(x::RegexMatch, y::Bool=isempty(x.matches)) = nothing
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `y`"
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.var"end".line == 0
        end
        let diagnostics = get_lowering_diagnostics("""
            hasmatch(x::RegexMatch, y::Bool=false) = nothing
            """)
            @test length(diagnostics) == 2
            @test any(diagnostics) do diagnostic
                diagnostic.message == "Unused argument `x`" &&
                diagnostic.range.start.line == 0 &&
                diagnostic.range.var"end".line == 0
            end
            @test any(diagnostics) do diagnostic
                diagnostic.message == "Unused argument `y`" &&
                diagnostic.range.start.line == 0 &&
                diagnostic.range.var"end".line == 0
            end
        end
        let diagnostics = get_lowering_diagnostics("""
            hasmatch(x::RegexMatch, y::Bool=false) = x
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `y`"
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.var"end".line == 0
        end
        let diagnostics = get_lowering_diagnostics("""
            hasmatch(x::RegexMatch, y::Bool=false) = y
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `x`"
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.var"end".line == 0
        end
    end

    # aviatesk/JETLS.jl#1002
    @testset "Bindings used directly as default values" begin
        @test isempty(get_lowering_diagnostics("f(x, y = x) = y"))
        @test isempty(get_lowering_diagnostics("f(x, y = x, z = y) = z"))
        @test isempty(get_lowering_diagnostics("""
            function g(J)
                sens = J .+ 1
                Pf(s, sn = sens) = s * sn[1]
                return Pf(1.0)
            end
            """))
        @test isempty(get_lowering_diagnostics("""
            function g(J)
                Pf(s, sn = J) = s * sn[1]
                return Pf(1.0)
            end
            """))
        @test isempty(get_lowering_diagnostics("""
            let sens = 1
                Pf(s, sn = sens) = s * sn
                Pf(1.0)
            end
            """))
        @test isempty(get_lowering_diagnostics("""
            function h(xs)
                for x in xs
                    Pf(s, sn = x) = s * sn
                    Pf(1.0)
                end
            end
            """))
        @test isempty(get_lowering_diagnostics("""
            function g(J)
                sens = J .+ 1
                Pf(s; sn = sens) = s * sn[1]
                return Pf(1.0)
            end
            """))
        @test isempty(get_lowering_diagnostics("""
            function g(J)
                Pf(s; sn = J) = s * sn[1]
                return Pf(1.0)
            end
            """))
        @test isempty(get_lowering_diagnostics("f(x, y = 1; k = y) = k + x"))
        let diagnostics = get_lowering_diagnostics("f(x, y = 1, z = 2) = x + z")
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `y`"
        end
        let diagnostics = get_lowering_diagnostics("f(; a = 1, d = a) = a")
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `d`"
        end
        let diagnostics = get_lowering_diagnostics("""
            function g(J)
                sens = J .+ 1
                Pf(s, sn = sens) = s
                return Pf(1.0)
            end
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `sn`"
        end
        let diagnostics = get_lowering_diagnostics("""
            function g(J)
                sens = J .+ 1
                Pf(s; sn = sens) = s
                return Pf(1.0)
            end
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `sn`"
        end
    end

    @testset "tolerate bad syntax, broken macros" begin
        let diagnostics = get_lowering_diagnostics("""
            function foo(x)
                local y
                @i_do_not_exist
                return x
            # no end
            """)
            @test length(diagnostics) == 2
            @test any(diagnostics) do diagnostic
                diagnostic.message == "Unused local binding `y`" &&
                diagnostic.range.start.line == 1 &&
                diagnostic.range.var"end".line == 1
            end
        end

        let diagnostics = get_lowering_diagnostics("""
            function foo(x)
                local y = x
                @r_str 1 2 3 4 # methoderror
            end
            """)
            @test length(diagnostics) == 2
            @test any(diagnostics) do diagnostic
                diagnostic.message == "Unused local binding `y`" &&
                diagnostic.range.start.line == 1 &&
                diagnostic.range.var"end".line == 1
            end
        end
    end

    @testset "use in dropped @static branch" begin
        # `@static` expands to only the platform-selected branch, so a binding whose only
        # use lives in a branch not taken here is absent from the lowered tree and would
        # otherwise look unused. It must not be flagged — the use is real on the platform
        # that takes the branch.
        let diagnostics = get_lowering_diagnostics("""
                function f(cond)
                    x = compute()
                    @static if Sys.iswindows()
                        return g(x)
                    end
                    return h(cond)
                end
                """;
                code = JETLSCore.BINDING_UNUSED_LOCAL_CODE)
            @test isempty(diagnostics)
        end
        # Same for an argument used only in a dropped branch.
        let diagnostics = get_lowering_diagnostics("""
                function f(x)
                    @static if Sys.iswindows()
                        return use(x)
                    end
                    return nothing
                end
                """;
                code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE)
            @test isempty(diagnostics)
        end
        # A debug-only `@warn` guarded by `@static DEV_MODE` (short-circuit `&&` form):
        # when `DEV_MODE` is `false` the `@warn` is dropped, so the caught `e` — used only
        # there — must not be flagged unused.
        let diagnostics = get_lowering_diagnostics("""
                function f(x)
                    try
                        op(x)
                    catch e
                        @static DEV_MODE && @warn "error in op" e
                    end
                end
                """;
                code = JETLSCore.BINDING_UNUSED_LOCAL_CODE,
                context_module = static_dev_mode_module)
            @test isempty(diagnostics)
        end
        # Guard against over-suppression: a genuinely unused binding is still reported even
        # when the statement also contains a `@static` (its name isn't in any dropped branch).
        let diagnostics = get_lowering_diagnostics("""
                function f(cond)
                    y = 1
                    @static if Sys.iswindows()
                        return g()
                    end
                    return h(cond)
                end
                """;
                code = JETLSCore.BINDING_UNUSED_LOCAL_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused local binding `y`"
        end
    end

    @testset "unused inner function" begin
        diagnostics = get_lowering_diagnostics("""
        function foo(x)
            function inner(y)
                x + y
            end
            return 2x
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused local binding `inner`"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.var"end".line == 1
    end

    @testset "unused inner function (nested)" begin
        diagnostics = get_lowering_diagnostics("""
        function foo(x)
            function inner(y)
                function innernested()
                    x + y
                end
            end
            return 2x
        end
        """)
        @test length(diagnostics) == 2
        @test any(diagnostics) do diagnostic
            diagnostic.message == "Unused local binding `inner`" &&
            diagnostic.range.start.line == 1 &&
            diagnostic.range.var"end".line == 1
        end
        @test any(diagnostics) do diagnostic
            diagnostic.message == "Unused local binding `innernested`" &&
            diagnostic.range.start.line == 2 &&
            diagnostic.range.var"end".line == 2
        end
    end

    @testset "used inner function" begin
        diagnostics = get_lowering_diagnostics("""
        function foo(x)
            function inner(y)
                x + y
            end
            return 2inner(x)
        end
        """)
        @test isempty(diagnostics)
    end

    @testset "keyword function" begin
        # https://github.com/aviatesk/JETLS.jl/issues/390
        @test isempty(get_lowering_diagnostics("func(a; kw) = a, kw"))
        @test isempty(get_lowering_diagnostics("func(a; kw=a) = kw"))
        @test isempty(get_lowering_diagnostics("func(a; kw1, kw2) = a, kw1, kw2"))
        @test isempty(get_lowering_diagnostics("func(a; kws...) = a, kws"))
        @test isempty(get_lowering_diagnostics("func(a; kw, kws...) = a, kw, kws"))
        let diagnostics = get_lowering_diagnostics("func(a; kw) = a")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `kw`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("func(a; kw) = kw")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `a`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("func(a; kws...) = a")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `kws`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("func(a; kw1, kw2) = kw1, kw2")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `a`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("func(a; kw1, kw2) = a, kw2")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `kw1`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("func(a; kw, kws...) = a, kw")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `kws`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("func(a; kw) = nothing")
            @test length(diagnostics) == 2
            @test any(diagnostics) do diagnostic
                diagnostic.message == "Unused argument `a`" &&
                diagnostic.range.start.line == 0
            end
            @test any(diagnostics) do diagnostic
                diagnostic.message == "Unused argument `kw`" &&
                diagnostic.range.start.line == 0
            end
        end
        # JuliaLowering marks local `#kw_body#f#N` bindings as internal, so
        # they must not be reported as unused
        @test isempty(get_lowering_diagnostics("""
            function outer()
                g(; kw = 1) = kw
                return g()
            end
            """))
    end

    @testset "var-string binding with '#' prefix" begin
        # User-authored `var"#..."` bindings must keep unused reports
        let diagnostics = get_lowering_diagnostics("""
            function fx()
                var"#x" = 1
                return 2
            end
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused local binding `#x`"
        end
        let diagnostics = get_lowering_diagnostics("fz(var\"#z\") = 1")
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `#z`"
        end
    end

    @testset "macro definition" begin
        @test isempty(get_lowering_diagnostics("macro mymacro() end"))
        @test isempty(get_lowering_diagnostics("macro mymacro(x) x end"))
        let diagnostics = get_lowering_diagnostics("macro mymacro(x, y) x end")
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `y`"
            @test diagnostic.range.start.line == 0
        end
        let diagnostics = get_lowering_diagnostics("""
            function foo(__module__, name)
                getglobal(@__MODULE__, name)
            end
            """; allow_unused_underscore=false)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `__module__`"
            @test diagnostic.range.start.line == 0
        end
    end

    @testset "struct definition" begin
        @test isempty(get_lowering_diagnostics("struct A end"))
        @test isempty(get_lowering_diagnostics("struct A; x::Int; end"))
        @test isempty(get_lowering_diagnostics("struct A{T}; x::T; end"))
        @test isempty(get_lowering_diagnostics("struct Phantom{T} end"))
        @test isempty(get_lowering_diagnostics("struct Phantom{T<:Number} end"))
        @test isempty(get_lowering_diagnostics("struct Phantom{T,S}; x::T; end"))
        @test isempty(get_lowering_diagnostics("mutable struct Phantom{T} end"))
        let diagnostics = get_lowering_diagnostics("""
            struct A
                x::Int
                A(x::Int, y::Int) = new(x)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `y`"
            @test diagnostic.range.start.line == 2
        end
        let diagnostics = get_lowering_diagnostics("""
            struct A{T}
                x::T
                A(x::T, y::Int) where T = new{T}(x)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `y`"
            @test diagnostic.range.start.line == 2
        end
        # constructor definition with keyword arguments
        let diagnostics = get_lowering_diagnostics("""
            struct A{T}
                x::T
                A(x::T; override::Union{Nothing,T}) where T = new{T}(@something override x)
            end
            """)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            struct A{T}
                x::T
                A(x::T; override::Bool) where T = new{T}(x)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `override`"
            @test diagnostic.range.start.line == 2
        end
        let diagnostics = get_lowering_diagnostics("""
            struct Test722
                x::Int
                @generated function Test722(x)
                    return Expr(:new, :(Test722), :x)
                end
            end
            """)
            @test isempty(diagnostics)
        end
    end

    # https://github.com/aviatesk/JETLS.jl/issues/481
    @testset "keyword argument constraining used static parameter" begin
        # keyword arg constraining a used static parameter should not be reported
        let diagnostics = get_lowering_diagnostics("""
            f(; dtype::Type{T}=Float32) where {T} = T
            """)
            @test isempty(diagnostics)
        end
        # also without a default value
        let diagnostics = get_lowering_diagnostics("""
            f(; dtype::Type{T}) where {T} = T
            """)
            @test isempty(diagnostics)
        end
        # keyword arg constraining an unused static parameter should still be reported
        let diagnostics = get_lowering_diagnostics("""
            f(; dtype::Type{T}=Float32) where {T} = 1
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `dtype`"
        end
        # positional arg constraining a used static parameter should still be reported
        let diagnostics = get_lowering_diagnostics("""
            f(x::Type{T}) where {T} = T
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `x`"
        end
        # positional arg with default value constraining a used static parameter
        # should still be reported (the kwarg-sparam exception must not apply here)
        let diagnostics = get_lowering_diagnostics("""
            f(x::Type{T}=Float32) where {T} = T
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `x`"
        end
        # keyword arg with multiple type parameters, at least one used
        let diagnostics = get_lowering_diagnostics("""
            f(; x::Pair{S,T}=1=>2) where {S,T} = S
            """)
            @test isempty(diagnostics)
        end
        # full example from the issue
        let diagnostics = get_lowering_diagnostics("""
            function compute_rotary_embedding_params(
                head_dim::Integer,
                max_sequence_length::Integer;
                base::Number,
                dtype::Type{T}=Float32,
                low_memory_variant::Bool=true,
            ) where {T}
                θ = inv.(T.(base .^ (range(0, head_dim - 1; step=2)[1:(head_dim ÷ 2)] ./ head_dim)))
                seq_idx = collect(T, 0:(max_sequence_length - 1))
                angles = reshape(θ, :, 1) .* reshape(seq_idx, 1, :)
                low_memory_variant || (angles = vcat(angles, angles))
                return (; cos_cache=cos.(angles), sin_cache=sin.(angles))
            end
            """)
            @test isempty(diagnostics)
        end

        # aviatesk/JETLS.jl#592
        let diagnostics = get_lowering_diagnostics("""
            function group(
                by,
                f,
                itr;
                T::Type = eltype(itr),
                By::Type = only(Base.return_types(by, (T,))),
                F::Type = only(Base.return_types(f, (T,))),
            )::Dict{By, Vector{F}}
                return foldl(itr; init = Dict{By, Vector{F}}()) do acc, x
                    push!(get!(acc, by(x), F[]), f(x))
                    return acc
                end
            end
            """)
            @test isempty(diagnostics)
        end
    end

    @testset "unconstrained static parameter" begin
        expected_message(n) = "Method definition declares type variable `$n` but does not use it in the type of any function parameter"
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {T,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.severity == DiagnosticSeverity.Warning
            @test diagnostic.message == expected_message("S")
            # anchored at the `S` declaration in the `where` clause
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == 16
        end
        let diagnostics = get_lowering_diagnostics("""
            f(::T, ::S) where {T,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {S,T<:S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {T,S<:T} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        # bounds constrain transitively
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {R,S<:R,T<:S} = R
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        # a bound reference does not constrain a later declaration
        # (Julia itself warns on this definition)
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {T<:S,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        # a type variable referenced only as a lower bound is treated as constrained,
        # mirroring `JL.select_used_typevars` (and Julia's warning behavior)
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {S,T>:S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            function f(x::T)::S where {T,S}
                return x
            end
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        let diagnostics = get_lowering_diagnostics("""
            struct Box{T}
                Box{T}() where T = new{T}()
            end
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            struct Callable{T} end
            function (::Callable{T})(x) where {T,S}
                S
            end
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        # anonymous functions define methods too
        let diagnostics = get_lowering_diagnostics("""
            function (x::T) where {T,S}
                S
            end
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        # the analysis runs post-macro-expansion
        let diagnostics = get_lowering_diagnostics("""
            f(@nospecialize(x::T)) where T = x
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            @inline f(::T) where {T,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        # a qualified name does not constrain a same-named type variable
        let diagnostics = get_lowering_diagnostics("""
            f(x::Base.RefValue) where {RefValue} = RefValue
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("RefValue")
        end
        # quoted method definitions are data, not methods
        let diagnostics = get_lowering_diagnostics("""
            ex = :(f(::T) where {T,S} = S)
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            @eval f(::T) where {T,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        # a keyword argument type constrains the static parameter (via the body method)
        let diagnostics = get_lowering_diagnostics("""
            f(; x::T) where T = x
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        # lowering generates multiple methods here; the report is deduplicated
        let diagnostics = get_lowering_diagnostics("""
            f(::T; kw=1) where {T,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        let diagnostics = get_lowering_diagnostics("""
            f(x::T, y=1) where {T,S} = S
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("S")
        end
        let diagnostics = get_lowering_diagnostics("""
            f(::T) where {T,_} = T
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test isempty(diagnostics)
        end
        # the inner `where`'s `T` is a different type variable from the outer one
        let diagnostics = get_lowering_diagnostics("""
            function f(x::(Vector{T} where T)) where T
                T
            end
            """; code = JETLSCore.BINDING_STATIC_PARAM_UNCONSTRAINED_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == expected_message("T")
        end
    end

    @testset "module splitter" begin
        script = """
        module TestModuleSplit
        global y::Float64 = let x = 42
            sin(42)
        end
        end # module TestModuleSplit
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)

                params = scan_live_diagnostics!(server, readmsg)[uri]
                @test length(params.diagnostics) == 1
                diagnostic = only(params.diagnostics)
                @test diagnostic.message == "Unused local binding `x`"
                @test diagnostic.range.start.line == 1
                @test diagnostic.range.var"end".line == 1
            end
        end
    end

    @testset "string macro support" begin
        diagnostics = get_lowering_diagnostics("""
        let s = rand(Int)
            lazy"s = \$s"
        end
        """)
        @test isempty(diagnostics)
    end

    @testset "cmdstring macro support" begin
        diagnostics = get_lowering_diagnostics("""
        function testrunner_cmd(filepath::String, tcl::Int, test_env_path::Union{Nothing,String})
            testrunner_exe = Sys.which("testrunner")
            if isnothing(test_env_path)
                return `\$testrunner_exe --verbose --json \$filepath L\$tcl`
            else
                return `\$testrunner_exe --verbose --project=\$test_env_path --json \$filepath L\$tcl`
            end
        end
        """)
        @test isempty(diagnostics)

        let (text, positions) = JETLSCore.get_text_and_positions("""
                func(xxx) = `echo \$xxx \$│yyy│`
                """)
            diagnostic = only(get_lowering_diagnostics(text))
            @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
            @test diagnostic.range == Range(; start=positions[1], var"end"=positions[2])
        end
    end

    @testset "Unused bindings within macro code" begin
        diagnostics = get_lowering_diagnostics("""
        function func(x)
            return @gen_unused x
        end
        """; context_module=@__MODULE__)
        @test isempty(diagnostics)
    end

    @testset "@testset description using loop variable" begin
        let diagnostics = get_lowering_diagnostics("""
            @testset "case: \$(i)" for (i, x) in ((1, 2), (3, 4))
                @test x > 0
            end
            """; context_module=Test, code=JETLSCore.BINDING_UNUSED_LOCAL_CODE)
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("""
            @testset "case" for (i, x) in ((1, 2), (3, 4))
                @test x > 0
            end
            """; context_module=Test, code=JETLSCore.BINDING_UNUSED_LOCAL_CODE)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused local binding `i`"
        end
    end

    @testset "@nospecialize macro" begin
        diagnostics = get_lowering_diagnostics("""
        function kwargs_dict(@nospecialize configs)
            return ()
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused argument `configs`"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.var"end".line == 0
    end

    # # This should be reported ideally, but currently JuliaLowering cannot track
    # # precise provenance for code expanded from old macros, so it gets caught by the check in analyze_unused_bindings!
    @testset "argument decl with macro" begin
        diagnostics = get_lowering_diagnostics("""
        func(@just_return x) = nothing
        """; context_module=@__MODULE__)
        res = length(diagnostics) == 1
        @test_broken res
        if res
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `x`"
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == length("func(")
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == length("func(@just_return x")
        end
    end

    @testset "Handle position encoding" begin
        diagnostics = get_lowering_diagnostics("""
        f(😀, x) = 😀
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == length_utf16("f(😀, ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == length_utf16("f(😀, x")
    end

    @testset "comprehension" begin
        let diagnostics = get_lowering_diagnostics("""
            func(xs) = [x for x in xs]
            """)
            @test isempty(diagnostics)
        end

        let diagnostics = get_lowering_diagnostics("""
            func(xs) = [x for (i, x) in enumerate(xs)]
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == length_utf16("func(xs) = [x for (")
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == length_utf16("func(xs) = [x for (i")
        end

        # aviatesk/JETLS.jl#360
        let diagnostics = get_lowering_diagnostics("""
            func(xs) = [x for (i, x) in enumerate(xs) if isodd(i)]
            """)
            @test isempty(diagnostics)
        end

        let diagnostics = get_lowering_diagnostics("""
            func(xs) = [x for (i, x) in xs if true]
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == length_utf16("func(xs) = [x for (")
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == length_utf16("func(xs) = [x for (i")
        end

        let diagnostics = get_lowering_diagnostics("""
            function func(ys)
                a = [x for j in ys if j != 1 for x in j]
                b = [x for j in ys if j != 2 for x in j]
                return a, b
            end
            """)
            @test isempty(diagnostics)
        end

        let diagnostics = get_lowering_diagnostics("""
            func(ys, flag) = [x for (i, j) in ys if flag for x in j]
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused local binding `i`"
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == length_utf16("func(ys, flag) = [x for (")
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == length_utf16("func(ys, flag) = [x for (i")
        end
    end

    @testset "for loop with multiple iteration specs" begin
        let diagnostics = get_lowering_diagnostics("""
            function func(xs)
                for i in xs, j in xs
                    println(j)
                end
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused local binding `i`"
            @test diagnostic.range.start.line == 1
            @test diagnostic.range.start.character == sizeof("    for ")
            @test diagnostic.range.var"end".line == 1
            @test diagnostic.range.var"end".character == sizeof("    for i")
        end

        let diagnostics = get_lowering_diagnostics("""
            function func(xs)
                for (i, k) in xs, j in xs
                    println(k, j)
                end
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused local binding `i`"
            @test diagnostic.range.start.line == 1
            @test diagnostic.range.start.character == sizeof("    for (")
        end

        let diagnostics = get_lowering_diagnostics("""
            function func(xs)
                for i in xs, j in xs, k in xs
                    println(i, k)
                end
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused local binding `j`"
            @test diagnostic.range.start.line == 1
            @test diagnostic.range.start.character == sizeof("    for i in xs, ")
        end

        let diagnostics = get_lowering_diagnostics("""
            function func(xs)
                for i in xs, j in xs
                    println(i, j)
                end
            end
            """)
            @test isempty(diagnostics)
        end
    end

    @testset "allow_unused_underscore" begin
        let diagnostics = get_lowering_diagnostics("""
            function foo(_x, y)
                return y
            end
            """)
            @test isempty(diagnostics)
        end

        let diagnostics = get_lowering_diagnostics("""
            function foo(_x, y)
                return y
            end
            """; allow_unused_underscore=false)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused argument `_x`"
        end

        let diagnostics = get_lowering_diagnostics("""
            y = let _x = 42
                sin(42)
            end
            """)
            @test isempty(diagnostics)
        end

        let diagnostics = get_lowering_diagnostics("""
            y = let _x = 42
                sin(42)
            end
            """; allow_unused_underscore=false)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Unused local binding `_x`"
        end
    end

    # aviatesk/JETLS.jl#480
    @testset "@generated function" begin
        let diagnostics = get_lowering_diagnostics("""
            @generated function replicate(rng::T) where {T}
                hasmethod(copy, (T,)) && return :(copy(rng))
                return :(deepcopy(rng))
            end
            """)
            @test isempty(diagnostics)
        end

        for generated_macro in ("@generated", "B.@generated")
            diagnostics = get_lowering_diagnostics("""
                $generated_macro function foo(x, unused)
                    return :(x + 1)
                end
                """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "Unused argument `unused`"
        end

        # Nested interpolation uses the argument in the generated output scope.
        let diagnostics = get_lowering_diagnostics("""
            @generated function foo(x)
                return :( :(\$x) )
            end
            """; code = JETLSCore.BINDING_UNUSED_ARGUMENT_CODE)
            @test isempty(diagnostics)
        end
    end

    @testset "before full-analysis" begin
        # `@sprintf` is not available yet before full-analysis completes
        # https://github.com/aviatesk/JETLS.jl/issues/522
        let diagnostics = get_lowering_diagnostics("""
                let
                    OLR = SW_in = 0.0
                    @info @sprintf("OLR: %.1f W/m², SW_in: %.1f W/m², net: %.1f W/m²",
                                    OLR, SW_in, SW_in - OLR)
                end
                """; context_module=nothing)
            @test isempty(diagnostics)
        end

        # The file-local constant has not been loaded yet, so `@static`
        # cannot evaluate it during pre-analysis lowering. Suppress that transient error
        # until full analysis establishes the file context.
        let diagnostics = get_lowering_diagnostics("""
                const DEV_MODE = false
                @static if DEV_MODE
                    inactive_call()
                end
                """; context_module=nothing)
            @test isempty(diagnostics)
        end
    end
end

macro m_throw(_)
    throw("show this error message")
end
macro m_gen_invalid(n)
    :([return i for i in 1:$n])
end

macro m_inner_error(_)
    error("Error in foo")
end
macro m_outer_error(x)
    :(@m_inner_error( $x ), @m_inner_error( $nothing ))
end

macro m_static_error()
    return esc(quote
        @static if undefined_static_cond
            nothing
        end
    end)
end

@static if isdefinedglobal(Core, :define_method)
    let code = """
        using JETLSCore: JL
        macro m_inner_error_JL(_)
            error("Error in foo")
        end
        macro m_outer_error_JL(x)
            JL.@legacy_quote_to_syntax(:(@m_inner_error_JL(\$x), @m_inner_error_JL(\$nothing)))
        end
        """
        JL.include_string(@__MODULE__, code)
    end
end

module internal_lowering_error_module
using JETLSCore: BS, JL, SyntaxTree
var"@m_internal_error"(::BS.MacroContext, ex::SyntaxTree) =
    throw(JL.LoweringError("invariant broken", SyntaxTree[ex], [nothing], true))
macro m_gen_internal_error()
    :(@m_internal_error 1)
end
struct BrokenShowError <: Exception end
Base.showerror(::IO, ::BrokenShowError) = error("broken `showerror`")
Base.show(::IO, ::Type{BrokenShowError}) = error("broken `show`")
macro ignore(_) nothing end
end

module macro_template_module
using JETLSCore: BS, JL, JS, SyntaxTree
function parse_template(code::String)
    stream = JS.ParseStream(code)
    JS.parse!(stream; rule=:statement)
    return JS.build_tree(SyntaxTree, stream; filename="template.jl")
end
const PRESERVE_TEMPLATE = parse_template("GC.@preserve 1 y")
const MISSING_MACRO_TEMPLATE = parse_template("@missing_template_macro x")
var"@m_expand_template"(::BS.MacroContext) = JL.macroexpand(@__MODULE__, PRESERVE_TEMPLATE)
var"@m_expand_missing_macro_template"(::BS.MacroContext) =
    JL.macroexpand(@__MODULE__, MISSING_MACRO_TEMPLATE)
end

@testset HierarchicalTestSet "JuliaLowering error diagnostics" begin
    @testset "lowering error diagnostics" begin
        diagnostics = get_lowering_diagnostics("macro foo(x, y) \$(x) end"; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "`\$` expression outside string or quote"
    end

    @testset "toplevel lowering error diagnostics" begin
        let diagnostics = get_lowering_diagnostics("""
            macro foo(x, y) \$(x) end
            macro bar(x, y) \$(x) end
            """)
            @test length(diagnostics) == 2
            @test count(diagnostics) do diagnostic
                diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE &&
                diagnostic.message == "`\$` expression outside string or quote" &&
                diagnostic.range.start.line == 0 &&
                diagnostic.range.var"end".line == 0
            end == 1
            @test count(diagnostics) do diagnostic
                diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE &&
                diagnostic.message == "`\$` expression outside string or quote" &&
                diagnostic.range.start.line == 1 &&
                diagnostic.range.var"end".line == 1
            end == 1
        end
    end

    @testset "docstring signature target" begin
        diagnostics = get_lowering_diagnostics("""
            function someinterface end

            someinterface(::Type) = :generic
            someinterface(::Type{T}) where T<:Integer = :integer

            \"\"\"
                someinterface(::Type{<:Integer})
            \"\"\"
            someinterface(::Type{<:Integer})
            """; code = JETLSCore.LOWERING_ERROR_CODE)
        @test isempty(diagnostics)

        # The argument types of a documented signature are analyzed, but its argument names
        # are not.
        diagnostics = get_lowering_diagnostics("""
            \"\"\"
                sin(x::Undefined)
            \"\"\"
            sin(x::Undefined)
            """; code = JETLSCore.BINDING_UNDEF_GLOBAL_CODE)
        @test length(diagnostics) == 1
        @test occursin("Undefined", only(diagnostics).message)
    end

    @testset "macro not found error diagnostics" begin
        diagnostics = get_lowering_diagnostics("x = @notexisting 42"; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "Macro name `@notexisting` not found"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("x = ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("x = @notexisting")
    end

    @testset "@. macro (aviatesk/JETLS.jl#409)" begin
        diagnostics = get_lowering_diagnostics("""
        function foo()
            x = rand(10)
            y = rand(10)
            @views @. muladd(x[1:end], y[1], y[1:end])
        end
        """; context_module=@__MODULE__)
        @test isempty(diagnostics)
    end

    @testset "string macro not found error diagnostics" begin
        diagnostics = get_lowering_diagnostics("x = notexisting\"string\""; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "Macro name `@notexisting_str` not found"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("x = ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("x = notexisting")
    end

    @testset "old-style macro nested in new-style macro (JuliaLowering.jl#108)" begin
        diagnostics = get_lowering_diagnostics("""
            function preserve_symbol_argument()
                some_data = []
                GC.@preserve some_data begin
                    @expect_symbol nothing
                end
            end
            """; context_module=@__MODULE__)
        @test isempty(diagnostics)
    end

    @testset "old-style macro nested in new-style macro (Base.Broadcast example)" begin
        diagnostics = get_lowering_diagnostics("""
            @inline function copyto!(dest::AbstractArray, bc::Broadcasted{Nothing})
                axes(dest) == axes(bc) || throwdm(axes(dest), axes(bc))
                # Performance optimization: broadcast!(identity, dest, A) is equivalent to copyto!(dest, A) if indices match
                if bc.f === identity && bc.args isa Tuple{AbstractArray} # only a single input argument to broadcast!
                    A = bc.args[1]
                    if axes(dest) == axes(A)
                        return copyto!(dest, A)
                    end
                end
                bc′ = preprocess(dest, bc)
                # Performance may vary depending on whether `@inbounds` is placed outside the
                # for loop or not. (cf. https://github.com/JuliaLang/julia/issues/38086)
                @inbounds @simd for I in eachindex(bc′)
                    dest[I] = bc′[I]
                end
                return dest
            end
            """; context_module=Base.Broadcast)
        @test isempty(diagnostics)
    end

    @testset "macro expansion error diagnostics" begin
        diagnostics = get_lowering_diagnostics("x = @m_throw 42"; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "Error expanding macro\n\"show this error message\""
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("x = ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("x = @m_throw 42")
        # only the frame of the macro, not the JuliaLowering frame that invokes it
        info = only(something(diagnostic.relatedInformation))
        @test info.message == "var\"@m_throw\"(::LineNumberNode, ::Module, ::Any)"
        @test info.location.uri == filepath2uri(@__FILE__)
    end

    @testset "macro expansion error diagnostics for a macro in an unsaved buffer" begin
        mod = Module()
        include_string(mod, """
            macro m_unsaved_error(_)
                error("Error in unsaved buffer")
            end
            """, "Untitled-1")
        diagnostics = get_lowering_diagnostics("@m_unsaved_error 42"; context_module=mod)
        relatedInformation = something(only(diagnostics).relatedInformation)
        @test any(relatedInformation) do info
            info.location.uri == filename2uri("Untitled-1") &&
                info.message == "var\"@m_unsaved_error\"(::LineNumberNode, ::Module, ::Any)"
        end
    end

    @testset "macro expansion error diagnostics for a macro without location information" begin
        mod = Module()
        Core.eval(mod, Expr(:macro, Expr(:call, :m_none_error, :_),
            Expr(:block, Expr(:call, :error, "Error without location information"))))
        diagnostics = get_lowering_diagnostics("@m_none_error 42"; context_module=mod)
        info = only(something(only(diagnostics).relatedInformation))
        @test info.message == "error(::String)"
    end

    @testset "macro expansion error diagnostics shown in the world of the expansion" begin
        # the server runs in a world that predates the definitions of the analyzed code
        server_world = Base.get_world_counter()
        mod = Module()
        include_string(mod, """
            struct MacroCheckError <: Exception
                msg::String
            end
            Base.showerror(io::IO, err::MacroCheckError) = print(io, "MacroCheckError: ", err.msg)
            macro m_custom_error(_)
                throw(MacroCheckError("custom message"))
            end
            """, "Untitled-1")
        diagnostics = Base.invoke_in_world(server_world,
            get_lowering_diagnostics, "@m_custom_error 42"; context_module=mod)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Error expanding macro\nMacroCheckError: custom message"
        info = only(something(diagnostic.relatedInformation))
        @test info.message == "var\"@m_custom_error\"(::LineNumberNode, ::Module, ::Any)"
    end

    @testset "macro expansion error diagnostics for a lowering error thrown by a macro" begin
        diagnostics = get_lowering_diagnostics("x = GC.@preserve 1 y";
            code=JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE, context_module=@__MODULE__)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Error expanding macro\npreserved variable must be a symbol"
        # narrowed down to the tree reported by the lowering error
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("x = GC.@preserve ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("x = GC.@preserve 1")
    end

    @testset "macro expansion error diagnostics for a lowering error about macro-generated code" begin
        mod = Module()
        include_string(mod, """
            macro m_preserve_literal()
                :(GC.@preserve 1 y)
            end
            """, "Untitled-1")
        diagnostics = get_lowering_diagnostics("x = @m_preserve_literal";
            code=JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE, context_module=mod)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Error expanding macro\npreserved variable must be a symbol"
        # the reported tree is outside of this file, so the whole macro call is reported
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("x = ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("x = @m_preserve_literal")
    end

    @testset "macro expansion error diagnostics for an error whose `showerror` throws" begin
        mod = Module()
        include_string(mod, """
            struct BrokenShowError <: Exception end
            Base.showerror(::IO, ::BrokenShowError) = error("broken `showerror`")
            Base.show(::IO, ::Type{BrokenShowError}) = error("broken `show`")
            macro m_broken_show_error(_)
                throw(BrokenShowError())
            end
            """, "Untitled-1")
        diagnostics = get_lowering_diagnostics("@m_broken_show_error 42"; context_module=mod)
        diagnostic = only(diagnostics)
        @test startswith(diagnostic.message, "Error expanding macro\n")
        @test endswith(diagnostic.message,
            "\n`BrokenShowError` (`showerror` threw while displaying this error)")
    end

    @testset "provenances_to_related_information!" begin
        st0 = jlparse("foo(bar)"; rule=:statement, filename="provenance.jl")
        info = only(JETLSCore.provenances_to_related_information!(
            DiagnosticRelatedInformation[], [st0[2]], "message"))
        @test info.message == "bar"
        @test info.location.range.start.line == 0
        @test info.location.range.start.character == sizeof("foo(")
        @test info.location.range.var"end".line == 0
        @test info.location.range.var"end".character == sizeof("foo(bar")
    end

    @testset "internal lowering error diagnostics" begin
        function internal_error_diagnostic(make_error, code::AbstractString; kwargs...)
            server = JETLSCore.Server()
            fi = JETLSCore.cache_file_info!(server, LOWERING_DIAGNOSTICS_URI, 1, code)
            st0 = only(JS.children(JETLSCore.build_syntax_tree(fi)))
            return JETLSCore.lowering_internal_error_diagnostic(
                fi, st0, make_error(st0), JETLSCore.LSPostProcessor(); kwargs...)
        end
        let diagnostic = internal_error_diagnostic("f(x) = g(x)") do st0
                JL.LoweringError("invariant broken", [st0[2]], [nothing], true)
            end
            @test diagnostic.code == JETLSCore.LOWERING_INTERNAL_ERROR_CODE
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test startswith(diagnostic.message, "Lowering failed with an internal error")
            @test occursin("\ninvariant broken\n", diagnostic.message)
            @test occursin("https://github.com/aviatesk/JETLS.jl/issues", diagnostic.message)
            @test !occursin("```", diagnostic.message)
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == sizeof("f(x) = ")
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == sizeof("f(x) = g(x)")
        end

        # an error without a tree is reported at the first line of the statement
        for code in ("function f(x)\n    x\nend", "function f(x)\r\n    x\r\nend")
            diagnostic = internal_error_diagnostic(code) do _
                ErrorException("No match found\nfor the tree")
            end
            @test occursin("\nNo match found\n", diagnostic.message)
            @test !occursin("for the tree", diagnostic.message)
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == 0
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == sizeof("function f(x)")
        end

        let diagnostic = internal_error_diagnostic("x = 1") do _
                internal_lowering_error_module.BrokenShowError()
            end
            @test occursin("\n`BrokenShowError` (`showerror` threw while displaying this error)\n",
                diagnostic.message)
        end

        # with Markdown rendering, the full error follows in a code block
        let diagnostic = internal_error_diagnostic("f(x) = g(x)"; markdown_rendering=true) do st0
                JL.LoweringError("invariant broken", [st0[2]], [nothing], true)
            end
            @test occursin("\ninvariant broken\n", diagnostic.message)
            @test occursin("\n```\nsyntax: invariant broken (internal lowering bug)\n",
                diagnostic.message)
        end
        let diagnostic = internal_error_diagnostic("x = 1"; markdown_rendering=true) do _
                ErrorException("No match found")
            end
            @test occursin("\nNo match found\n", diagnostic.message)
            @test !occursin("```", diagnostic.message)
        end
        let diagnostic = internal_error_diagnostic("x = 1"; markdown_rendering=true) do _
                internal_lowering_error_module.BrokenShowError()
            end
            @test occursin("\n`BrokenShowError` (`showerror` threw while displaying this error)\n",
                diagnostic.message)
            @test !occursin("```", diagnostic.message)
        end

        let diagnostic = internal_error_diagnostic("x = @m_internal_error 42") do st0
                try
                    JETLSCore.jl_lower_for_scope_resolution(internal_lowering_error_module,
                        Base.get_world_counter(), st0; recover_from_macro_errors=false)
                catch err
                    return err
                end
            end
            @test occursin("\nError expanding macro\ninvariant broken\n", diagnostic.message)
            @test diagnostic.range.start.line == 0
            @test diagnostic.range.start.character == sizeof("x = @m_internal_error ")
            @test diagnostic.range.var"end".line == 0
            @test diagnostic.range.var"end".character == sizeof("x = @m_internal_error 42")
        end

        # not reported as `lowering/macro-expansion-error` but passed to `report_lowering_bug`,
        # which rethrows in `JETLS_TEST_MODE`
        @test_throws JL.MacroExpansionError get_lowering_diagnostics(
            "x = @m_internal_error 42"; context_module=internal_lowering_error_module)

        get_diagnostics(code) = Base.ScopedValues.@with JETLSCore.__RETHROW_LOWERING_BUGS__ => false begin
            get_lowering_diagnostics(code; context_module=internal_lowering_error_module)
        end

        # The fallback lowering strips most macrocalls, so the following two cases rely on
        # JuliaLowering failing internally on a method named `_` to make the fallback fail

        # reported from the primary lowering only
        let diagnostics = get_diagnostics("@m_internal_error (_(x) = x)")
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.LOWERING_INTERNAL_ERROR_CODE
            @test occursin("\nError expanding macro\ninvariant broken\n", diagnostic.message)
        end

        # not reported from the fallback lowering, which also strips `@ignore` here
        let diagnostics = get_diagnostics("""
                function f()
                    @undefined_macro
                    @ignore (_(x) = x)
                end""")
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE
        end

        # without the context, internal errors during macro expansion are not reported, since
        # the macro may be resolved to a wrong one; this relies on `@goto 1` failing internally
        let diagnostics = Base.ScopedValues.@with JETLSCore.__RETHROW_LOWERING_BUGS__ => false begin
                get_lowering_diagnostics("@goto 1"; context_module=nothing)
            end
            @test isempty(diagnostics)
        end

        # `@inline` wraps the error of the expansion of its argument in another `MacroExpansionError`
        let diagnostics = get_diagnostics("@inline function f()\n    @m_internal_error 1\nend")
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.LOWERING_INTERNAL_ERROR_CODE
            @test occursin("\nError expanding macro\ninvariant broken\n", diagnostic.message)
            @test diagnostic.range.start.line == 1
            @test diagnostic.range.start.character == sizeof("    @m_internal_error ")
            @test diagnostic.range.var"end".character == sizeof("    @m_internal_error 1")
        end

        # code generated by a macro is reported at the macro call
        let diagnostics = get_diagnostics("function g()\n    x = 1\n    @m_gen_internal_error\nend")
            diagnostic = only(filter(d -> d.code == JETLSCore.LOWERING_INTERNAL_ERROR_CODE, diagnostics))
            @test diagnostic.range.start.line == 2
            @test diagnostic.range.start.character == sizeof("    ")
            @test diagnostic.range.var"end".line == 2
            @test diagnostic.range.var"end".character == sizeof("    @m_gen_internal_error")
        end
    end

    @testset "nested macro expansion error diagnostics for a template from another file" begin
        diagnostics = get_lowering_diagnostics("x = @m_expand_template\nz = 111111111";
            code=JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE, context_module=macro_template_module)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Error expanding macro\npreserved variable must be a symbol"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("x = ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("x = @m_expand_template")

        # the related information leads to the code in the template
        diagnostics = get_lowering_diagnostics("x = @m_expand_missing_macro_template";
            code=JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE, context_module=macro_template_module)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Macro name `@missing_template_macro` not found"
        @test diagnostic.range.start.character == sizeof("x = ")
        @test diagnostic.range.var"end".character == sizeof("x = @m_expand_missing_macro_template")
        info = only(diagnostic.relatedInformation)
        @test info.message == "@missing_template_macro"
        @test endswith(info.location.uri.path, "template.jl")
        @test info.location.range.start.line == 0
        @test info.location.range.start.character == 0
        @test info.location.range.var"end".line == 0
        @test info.location.range.var"end".character == sizeof("@missing_template_macro")
    end

    @testset "nested macro expansion error diagnostics" begin
        diagnostics = get_lowering_diagnostics("""let
            @m_outer_error missing
        end"""; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "Error expanding macro\nError in foo"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.start.character == 4
        @test diagnostic.range.var"end".line == 1
        @test diagnostic.range.var"end".character == sizeof("    @m_outer_error missing")
    end

    @static if isdefinedglobal(Core, :define_method)
        @testset "nested macro expansion error diagnostics (with JL provenance)" begin
            diagnostics = get_lowering_diagnostics("""let
                @m_outer_error_JL missing
            end"""; context_module=@__MODULE__)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
            @test diagnostic.message == "Error expanding macro\nError in foo"
            @test diagnostic.range.start.line == 1
            @test diagnostic.range.start.character == 4
            @test diagnostic.range.var"end".line == 1
            @test diagnostic.range.var"end".character == sizeof("    @m_outer_error_JL missing")
        end
    end

    @testset "lowering error within macro expanded code" begin
        diagnostics = get_lowering_diagnostics("""let x = 42
            println(x)
            @m_gen_invalid x
        end
        """; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "`return` not allowed inside comprehension or generator"
        @test diagnostic.range.start.line == 2
        @test diagnostic.range.var"end".line == 2
    end

    @testset "macro expansion warning diagnostics" begin
        # `@testset` with multiple descriptions should surface as a Warning
        # diagnostic (mirroring Base's `depwarn`), not abort the expansion.
        # Reuses the macro-expansion-error code with `Warning` severity.
        # Use `Test` as the context so `@testset` resolves.
        diagnostics = get_lowering_diagnostics(
            """@testset "a" "b" begin end""";
            context_module = Test,
            code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.severity == LSP.DiagnosticSeverity.Warning
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test occursin("Multiple descriptions provided to `@testset`", diagnostic.message)
        # The diagnostic covers the redundant `"b"` argument, including quotes.
        @test diagnostic.range.start.character == sizeof("@testset \"a\" ")
        @test diagnostic.range.var"end".character == sizeof("@testset \"a\" \"b\"")
    end

    # A macro-expansion-error reported via the sink (here: `Threads.@spawn` with an
    # unsupported threadpool literal) must not suppress other lowering diagnostics in
    # the same top-level form.
    @testset "macro expansion error does not suppress sibling lowering diagnostics" begin
        diagnostics = get_lowering_diagnostics("""
            function f()
                Threads.@spawn :badname undef_a
                undef_b
            end
            """; context_module = @__MODULE__)
        @test count(diagnostics) do d
            d.code == JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE &&
                d.severity == LSP.DiagnosticSeverity.Error
        end == 1
        undef_msgs = String[d.message for d in diagnostics
                            if d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE]
        @test length(undef_msgs) == 2
        @test any(m -> occursin("undef_a", m), undef_msgs)
        @test any(m -> occursin("undef_b", m), undef_msgs)
    end

    @testset "quoted code in `Threads.@spawn`" begin
        @test isempty(get_lowering_diagnostics("""
            function f()
                x = 1
                return Threads.@spawn identity(:(g(\$x)))
            end
            """; context_module = @__MODULE__))
    end

    @testset "`\$` in `@atomic` does not suppress sibling lowering diagnostics" begin
        for code in ("""
                function f(x)
                    @atomic \$x
                    undef_a
                end
                """, """
                function f(a, v)
                    @atomic a.x = \$v
                    undef_a
                end
                """, """
                function f(a, v)
                    @atomic a.x = :(\$\$v)
                    undef_a
                end
                """, """
                mutable struct S
                    @atomic x::\$Int
                    y::undef_a
                end
                """)
            diagnostics = get_lowering_diagnostics(code; context_module = @__MODULE__)
            @test any(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
            @test any(diagnostics) do d
                d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE && occursin("undef_a", d.message)
            end
        end
    end

    # e.g. `@atomic x` while typing `@atomic x.f`
    @testset "misplaced `@atomic` field declaration does not suppress sibling lowering diagnostics" begin
        diagnostics = get_lowering_diagnostics("""
            function f(x)
                @atomic x
                undef_a
            end
            """; context_module = @__MODULE__)
        @test count(diagnostics) do d
            d.code == JETLSCore.LOWERING_ERROR_CODE &&
                d.range.start == Position(; line = 1, character = 4) &&
                d.range.var"end" == Position(; line = 1, character = 13)
        end == 1
        @test any(diagnostics) do d
            d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE && occursin("undef_a", d.message)
        end
    end

    # The sink-reported node only has a line in the file defining `@m_static_error`.
    @testset "macro expansion error reported in an old-style macro from another file" begin
        diagnostics = get_lowering_diagnostics("""
            x = 1
            @m_static_error
            """; context_module = @__MODULE__,
            code = JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE)
        diagnostic = only(diagnostics)
        @test occursin("failed to evaluate condition", diagnostic.message)
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.start.character == 0
        @test diagnostic.range.var"end".line == 1
        @test diagnostic.range.var"end".character == sizeof("@m_static_error")
        info = only(something(diagnostic.relatedInformation))
        @test info.location.uri == filepath2uri(@__FILE__)
    end

    @testset "macro expansion error messages in the analyzed module" begin
        script = """
        x = @static if undefined_static_cond
            1
        end
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)

                params = scan_live_diagnostics!(server, readmsg)[uri]
                diagnostic = only(filter(params.diagnostics) do d
                    d.code == JETLSCore.LOWERING_MACRO_EXPANSION_ERROR_CODE
                end)
                @test occursin("`undefined_static_cond` not defined in `Main`", diagnostic.message)
                @test !occursin("JETVirtualModule", diagnostic.message)
            end
        end
    end
end

module TestLoweringUndefGlobalBinding
const myfunc = (x) -> x
end

# Julia warns about the undefined name when it runs the import
redirect_stderr(devnull) do
    @eval module TestLoweringUndefImportedGlobal
    using Base: undef_imported
    end
end

@testset HierarchicalTestSet "Undefined global binding report" begin
    @test isempty(get_lowering_diagnostics("let x = 42; println(sin(x)); end"; context_module=@__MODULE__))
    let diagnostics = get_lowering_diagnostics("""let x = 42
            undeffunc(x)
        end
        """; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message == "`$(@__MODULE__).undeffunc` is not defined"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.start.character == 4
        @test diagnostic.range.var"end".line == 1
        @test diagnostic.range.var"end".character == 13
    end

    @test isempty(get_lowering_diagnostics("let x = 42; println(myfunc(x)); end"; context_module=TestLoweringUndefGlobalBinding))
    let diagnostics = get_lowering_diagnostics("""let x = 42
            undeffunc(x)
        end
        """; context_module=TestLoweringUndefGlobalBinding)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.message == "`$(TestLoweringUndefGlobalBinding).undeffunc` is not defined"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.start.character == 4
        @test diagnostic.range.var"end".line == 1
        @test diagnostic.range.var"end".character == 13
    end

    # An imported name is reported as the binding it is imported from
    let diagnostics = get_lowering_diagnostics("f() = undef_imported";
            context_module=TestLoweringUndefImportedGlobal)
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message == "`Base.undef_imported` is not defined"
    end

    @test isempty(get_lowering_diagnostics("""
        struct Issue492
            global function make_issue492()
                new()
            end
        end
    """; context_module=@__MODULE__))

    # Macro definitions have the implicit `__source__` and `__module__` arguments.
    @test isempty(get_lowering_diagnostics("""
        macro implicit_macro_args(ex)
            return Expr(:block, __source__, __module__, esc(ex))
        end
        """; context_module=@__MODULE__, code=JETLSCore.BINDING_UNDEF_GLOBAL_CODE))

    # Globals defined by another top-level statement count as defined.
    @test isempty(get_lowering_diagnostics("""
        defined_in_other_statement() = "Hello, world"
        let res = defined_in_other_statement()
            println(res)
        end
        """; context_module=@__MODULE__))

    # Also when the definition uses the global itself
    @test isempty(get_lowering_diagnostics("""
        use_recursive() = recursive(1)
        recursive(x) = x > 0 ? recursive(x - 1) : x
        use_self_referential() = SelfReferential(nothing)
        struct SelfReferential
            next::Union{Nothing,SelfReferential}
        end
        """; context_module=@__MODULE__))

    # `Mod.f(x) = x` doesn't define `Mod.f`, but throws an `UndefVarError` unless it exists
    let diagnostics = get_lowering_diagnostics("""
        use_qualified_def() = qualified_def()
        TestLoweringUndefGlobalBinding.qualified_def() = nothing
        """; context_module=TestLoweringUndefGlobalBinding)
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message ==
            "`$(TestLoweringUndefGlobalBinding).qualified_def` is not defined"
        @test diagnostic.range.start.line == 0
    end

    # Undefined identifiers used as docstring interpolations should be reported
    let diagnostics = get_lowering_diagnostics("""
        \"\"\"
        \$(undef_doc_interp)
        \"\"\"
        issue699_undef(x) = x
        """; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message == "`$(@__MODULE__).undef_doc_interp` is not defined"
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.start.character == 2
        @test diagnostic.range.var"end".line == 1
        @test diagnostic.range.var"end".character == 2 + length("undef_doc_interp")
    end

    let diagnostics = get_lowering_diagnostics(
            "lazy\"interpolated: \$(undef_lazy_interp)\"";
            context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message == "`$(@__MODULE__).undef_lazy_interp` is not defined"
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == length("lazy\"interpolated: \$(")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character ==
            length("lazy\"interpolated: \$(") + length("undef_lazy_interp")
    end

    # The test expression of `@test_throws` is expected to throw, e.g. to test that a name
    # is not defined, unlike the expected exception.
    let diagnostics = get_lowering_diagnostics("""
        @testset "undefined" begin
            @test_throws UndefVarError undef_in_test_throws
            @test_throws UndefTestThrowsError sin(1)
        end
        """; context_module=@__MODULE__, code=JETLSCore.BINDING_UNDEF_GLOBAL_CODE)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`$(@__MODULE__).UndefTestThrowsError` is not defined"
    end

    let code = join((
            "let",
            "    lazy\"\"\"",
            "    This is",
            "        \$undef_lazy_triple_interp",
            "    \"\"\"",
            "end",
        ), '\n')
        diagnostics = get_lowering_diagnostics(code; context_module=@__MODULE__)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message ==
            "`$(@__MODULE__).undef_lazy_triple_interp` is not defined"
        @test diagnostic.range.start.line == 3
        @test diagnostic.range.start.character == length("        \$")
        @test diagnostic.range.var"end".line == 3
        @test diagnostic.range.var"end".character ==
            length("        \$") + length("undef_lazy_triple_interp")
    end

    @testset "non-constant globals imported from a script module" begin
        script = """
        module Config
        export settings
        global settings = Dict{String,Int}()
        end

        module ExplicitConfig
        global explicit_settings = Dict{String,Int}()
        end

        using .Config
        using .ExplicitConfig: explicit_settings

        f() = settings
        g() = explicit_settings
        h() = undefined_settings
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)

                params = scan_live_diagnostics!(server, readmsg)[uri]
                undef_global_diags = filter(params.diagnostics) do d
                    d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
                end
                @test length(undef_global_diags) == 1
                diagnostic = only(undef_global_diags)
                @test diagnostic.message == "`undefined_settings` is not defined"
                @test diagnostic.range.start.line == 14
            end
        end
    end

    @testset "names defined later in the module they are imported from" begin
        script = """
        module ImportedGlobalScript
        module Sub
        end
        using .Sub: later_func
        use_later() = later_func()
        end
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                # Julia warns about the undefined name when full analysis runs the import
                redirect_stderr(devnull) do
                    JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)
                end
                undef_global_diagnostics() =
                    filter(scan_live_diagnostics!(server, readmsg)[uri].diagnostics) do d
                        d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
                    end
                diagnostic = only(undef_global_diagnostics())
                @test diagnostic.message == "`ImportedGlobalScript.Sub.later_func` is not defined"
                @test diagnostic.range.start.line == 4

                # Defining the name fixes the use without waiting for the next full analysis,
                # whether it is defined in the module it is imported from
                fixed = replace(script, "module Sub\n" => "module Sub\nlater_func() = nothing\n")
                JETLSCore.cache_file_info!(server, uri, 2, fixed)
                @test isempty(undef_global_diagnostics())
                # or replaces the import
                fixed = replace(script, "using .Sub: later_func" => "later_func() = nothing")
                JETLSCore.cache_file_info!(server, uri, 3, fixed)
                @test isempty(undef_global_diagnostics())
            end
        end
    end
end

module TestLoweringUndefGlobalMacroFirst
macro use_undeffunc()
    return :(undeffunc())
end
end

@testset HierarchicalTestSet "Undefined global binding report at user-written reads" begin
    # The same-module macro expansion creates the shared `undeffunc` binding
    # first, so the report must be anchored at the user-written read.
    let diagnostics = get_lowering_diagnostics("""
            function f(x)
                @use_undeffunc()
                undeffunc(x)
            end
            """; context_module=TestLoweringUndefGlobalMacroFirst)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE
        @test diagnostic.message == "`$(TestLoweringUndefGlobalMacroFirst).undeffunc` is not defined"
        @test diagnostic.range.start.line == 2
        @test diagnostic.range.start.character == 4
        @test diagnostic.range.var"end".line == 2
        @test diagnostic.range.var"end".character == 13
    end

    # Each user-written read is reported
    let diagnostics = get_lowering_diagnostics("""
            function f(x)
                undeffunc(x)
                undeffunc(x)
            end
            """; context_module=TestLoweringUndefGlobalMacroFirst)
        @test length(diagnostics) == 2
        @test all(d -> d.code == JETLSCore.BINDING_UNDEF_GLOBAL_CODE, diagnostics)
        @test [d.range.start.line for d in diagnostics] == [1, 2]
    end
end

module TestUndefExport
module Sub
export sub_exported
sub_exported() = nothing
end
using .Sub
defined_func() = nothing
macro defined_macro() end
# the nested statements that full analysis runs in the test case of nested statements
begin
    export undef_in_block
end
@static if false
else
    export undef_in_active_branch
end
end

@testset HierarchicalTestSet "Undefined export report" begin
    let (text, positions) = JETLSCore.get_text_and_positions("""
            export defined_func, │undef_func│, @defined_macro, │@undef_macro│
            public sin, sub_exported, │undef_public│
            """)
        diagnostics = get_lowering_diagnostics(text;
            context_module=TestUndefExport, code=JETLSCore.BINDING_UNDEF_EXPORT_CODE)
        @test length(diagnostics) == 3
        @test all(diagnostics) do diagnostic
            diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE &&
            diagnostic.severity == DiagnosticSeverity.Warning
        end
        @test diagnostics[1].message == "`$(TestUndefExport).undef_func` is exported but not defined"
        @test diagnostics[1].range == Range(; start=positions[1], var"end"=positions[2])
        @test diagnostics[2].message == "`$(TestUndefExport).@undef_macro` is exported but not defined"
        @test diagnostics[2].range == Range(; start=positions[3], var"end"=positions[4])
        @test diagnostics[3].message == "`$(TestUndefExport).undef_public` is declared public but not defined"
        @test diagnostics[3].range == Range(; start=positions[5], var"end"=positions[6])
    end

    # Names defined elsewhere in the analysis unit count as defined
    @test isempty(get_lowering_diagnostics("""
        export later_func, @later_macro, LaterType, later_const
        later_func() = nothing
        macro later_macro() end
        struct LaterType end
        const later_const = 1
        """; context_module=TestUndefExport, code=JETLSCore.BINDING_UNDEF_EXPORT_CODE))

    # Nested statements are reported only when full analysis has run them
    let diagnostics = get_lowering_diagnostics("""
            begin
                export undef_in_block
            end
            @static if false
                using Base: undef_in_active_branch
            else
                export undef_in_active_branch
            end
            if false
                export undef_in_untaken_branch
            end
            const lowered = Meta.@lower export undef_in_macro_arg
            quote
                export undef_in_quote
            end
            """; context_module=TestUndefExport, code=JETLSCore.BINDING_UNDEF_EXPORT_CODE)
        @test length(diagnostics) == 2
        @test diagnostics[1].message == "`$(TestUndefExport).undef_in_block` is exported but not defined"
        @test diagnostics[2].message == "`$(TestUndefExport).undef_in_active_branch` is exported but not defined"
    end

    # Reported only once full analysis establishes the module context
    @test isempty(get_lowering_diagnostics("export undef_func";
        context_module=nothing, code=JETLSCore.BINDING_UNDEF_EXPORT_CODE))

    @testset "nested statements run by full analysis" begin
        script = """
        module ExportScript
        export toplevel_undef
        begin
            export nested_undef
        end
        if false
            export untaken_undef
        end
        end
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)

                params = scan_live_diagnostics!(server, readmsg)[uri]
                diagnostics = filter(params.diagnostics) do d
                    d.code == JETLSCore.BINDING_UNDEF_EXPORT_CODE
                end
                @test length(diagnostics) == 2
                @test [d.range.start.line for d in diagnostics] == [1, 3]
            end
        end
    end
end

# Julia warns about the undefined names when it runs the imports
redirect_stderr(devnull) do
    @eval module TestUndefImport
    module Src
    defined_func() = nothing
    macro defined_macro() end
    global declared_global::Int
    end
    # the nested statements that full analysis runs in the test case of nested statements
    begin
        using .Src: undef_in_block
    end
    @static if false
    else
        import .Src.undef_in_active_branch
    end
    @eval using .Src: undef_in_eval
    end
end

@testset HierarchicalTestSet "Undefined import report" begin
    let (text, positions) = JETLSCore.get_text_and_positions("""
            using .Src: defined_func, │undef_func│, @defined_macro, │@undef_macro│, declared_global
            import .Src: │undef_aliased│ as aliased, defined_func as defined_alias
            import .Src.│undef_dotted│, Base.sin
            using Base: │undef_base│
            import Base: Docs.Binding, Docs.│undef_docs│
            """)
        diagnostics = get_lowering_diagnostics(text;
            context_module=TestUndefImport, code=JETLSCore.BINDING_UNDEF_IMPORT_CODE)
        @test length(diagnostics) == 6
        @test all(diagnostics) do diagnostic
            diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE &&
            diagnostic.severity == DiagnosticSeverity.Warning
        end
        Src = TestUndefImport.Src
        @test diagnostics[1].message == "`$(Src).undef_func` is imported but not defined"
        @test diagnostics[1].range == Range(; start=positions[1], var"end"=positions[2])
        @test diagnostics[2].message == "`$(Src).@undef_macro` is imported but not defined"
        @test diagnostics[2].range == Range(; start=positions[3], var"end"=positions[4])
        @test diagnostics[3].message == "`$(Src).undef_aliased` is imported but not defined"
        @test diagnostics[3].range == Range(; start=positions[5], var"end"=positions[6])
        @test diagnostics[4].message == "`$(Src).undef_dotted` is imported but not defined"
        @test diagnostics[4].range == Range(; start=positions[7], var"end"=positions[8])
        @test diagnostics[5].message == "`Base.undef_base` is imported but not defined"
        @test diagnostics[5].range == Range(; start=positions[9], var"end"=positions[10])
        @test diagnostics[6].message == "`Base.Docs.undef_docs` is imported but not defined"
        @test diagnostics[6].range == Range(; start=positions[11], var"end"=positions[12])
    end

    # Nested statements are reported only when full analysis has run them
    let diagnostics = get_lowering_diagnostics("""
            begin
                using .Src: undef_in_block
            end
            @static if false
                using Base: undef_in_active_branch
            else
                import .Src.undef_in_active_branch
            end
            if false
                using .Src: undef_in_untaken_branch
            end
            const lowered = Meta.@lower using .Src: undef_in_macro_arg
            quote
                using .Src: undef_in_quote
            end
            @eval using .Src: undef_in_eval
            """; context_module=TestUndefImport, code=JETLSCore.BINDING_UNDEF_IMPORT_CODE)
        @test length(diagnostics) == 3
        @test diagnostics[1].message == "`$(TestUndefImport.Src).undef_in_block` is imported but not defined"
        @test diagnostics[2].message == "`$(TestUndefImport.Src).undef_in_active_branch` is imported but not defined"
        @test diagnostics[2].range.start.line == 6
        @test diagnostics[3].message == "`$(TestUndefImport.Src).undef_in_eval` is imported but not defined"
        # Deleting the statement would leave `@eval` without its argument
        @test diagnostics[1].data !== nothing
        @test diagnostics[3].data === nothing
    end

    # Reported only once full analysis establishes the module context
    @test isempty(get_lowering_diagnostics("using Base: undef_base";
        context_module=nothing, code=JETLSCore.BINDING_UNDEF_IMPORT_CODE))

    @testset "statements run by full analysis" begin
        script = """
        module ImportScript
        module Impl
        end
        module API
        using ..Impl: later_func
        end
        using .API: later_func
        begin
            using Base: nested_undef
        end
        if false
            using Base: untaken_undef
        end
        using Test: undef_test_name
        end
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                # Julia warns about the undefined names when full analysis runs the imports
                redirect_stderr(devnull) do
                    JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)
                end
                undef_import_diagnostics() =
                    filter(scan_live_diagnostics!(server, readmsg)[uri].diagnostics) do d
                        d.code == JETLSCore.BINDING_UNDEF_IMPORT_CODE
                    end
                diagnostics = undef_import_diagnostics()
                @test [d.range.start.line for d in diagnostics] == [4, 6, 8, 13]
                @test diagnostics[1].message == "`ImportScript.Impl.later_func` is imported but not defined"
                @test diagnostics[2].message == "`ImportScript.API.later_func` is imported but not defined"
                @test diagnostics[3].message == "`Base.nested_undef` is imported but not defined"
                @test diagnostics[4].message == "`Test.undef_test_name` is imported but not defined"

                # Defining the name fixes the imports without waiting for the next full analysis
                fixed = replace(script, "module Impl\n" => "module Impl\nlater_func() = nothing\n")
                JETLSCore.cache_file_info!(server, uri, 2, fixed)
                @test [d.range.start.line for d in undef_import_diagnostics()] == [9, 14]
            end
        end
    end
end

module TestDeprecatedBindingOwner
export new_global, new_value
const new_value = 1
Base.@deprecate_binding old_value new_value
global new_global = 2
Base.@deprecate_binding old_global new_global true nothing false
struct NewType end
Base.@deprecate_binding OldType NewType true ", use `NewType` instead."
module NewSub
const x = 1
macro submacro(x) esc(x) end
end
Base.@deprecate_binding OldSub NewSub
macro newmacro(x) esc(x) end
Base.@deprecate_binding var"@oldmacro" var"@newmacro"
end

module TestDeprecatedBindingUser
using ..TestDeprecatedBindingOwner
end

module TestDeprecatedCmdOwner
macro newcmd(x) esc(x) end
Base.@deprecate_binding var"@cmd" var"@newcmd"
end

module TestDeprecatedBindingImportOwner
const new_value = 1
const old_value = new_value
const _dep_message_old_value = ", use new_value instead."
struct NewType end
const OldType = NewType
end

module TestDeprecatedBindingImporter
import ..TestDeprecatedBindingImportOwner: old_value
using ..TestDeprecatedBindingImportOwner: OldType as Renamed
end

module TestDeprecatedBindingReexporter
import ..TestDeprecatedBindingImportOwner: old_value
using ..TestDeprecatedBindingImportOwner: OldType as Renamed
export old_value, Renamed
end

module TestDeprecatedBindingReexportUser
using ..TestDeprecatedBindingReexporter
end

# Deprecated after the imports, which warn with `--depwarn=yes` otherwise
Base.deprecate(TestDeprecatedBindingImportOwner, :old_value)
Base.deprecate(TestDeprecatedBindingImportOwner, :OldType)

module TestDeprecatedBindingCycleOwner
export cycled
const cycled = 1
end

module TestDeprecatedBindingCycleA
using ..TestDeprecatedBindingCycleOwner
export cycled
end

module TestDeprecatedBindingCycleB
using ..TestDeprecatedBindingCycleA
export cycled
end

# `TestDeprecatedBindingCycleA` and `TestDeprecatedBindingCycleB` re-export each other's `cycled`
Core.eval(TestDeprecatedBindingCycleA, :(using ..TestDeprecatedBindingCycleB))

module TestDeprecatedBindingCycleUser
using ..TestDeprecatedBindingCycleA, ..TestDeprecatedBindingCycleB
end

module TestDeprecatedBindingDeprecatedCycleOwner
export cycled
const new_cycled = 1
Base.@deprecate_binding cycled new_cycled
end

module TestDeprecatedBindingDeprecatedCycleA
using ..TestDeprecatedBindingDeprecatedCycleOwner
export cycled
end

module TestDeprecatedBindingDeprecatedCycleB
using ..TestDeprecatedBindingDeprecatedCycleA
export cycled
end

Core.eval(TestDeprecatedBindingDeprecatedCycleA, :(using ..TestDeprecatedBindingDeprecatedCycleB))

module TestDeprecatedBindingDeprecatedCycleUser
using ..TestDeprecatedBindingDeprecatedCycleA, ..TestDeprecatedBindingDeprecatedCycleB
end

module TestDeprecatedBindingAltOwner
const old_value = 1 # the same value as `TestDeprecatedBindingImportOwner.old_value`
end

module TestDeprecatedFunctionOwner
new_func(x) = x
@deprecate old_func(x) new_func(x)
@deprecate renamed_func new_func
@deprecate partial_func(x::Int) new_func(x)
partial_func(x::String) = x
@deprecate multi_func(x::Int) new_func(x)
@deprecate multi_func(x::String) new_func(x)
@deprecate default_func(x, y = 1; z = 2) new_func(x)
export conditional_func, noinline_func
@noinline noinline_func(x) = x
@noinline function conditional_func(x; old::Bool = false)
    old && Base.depwarn("`old` is deprecated", :conditional_func)
    return x
end
end

module TestDeprecatedFunctionUser
using ..TestDeprecatedFunctionOwner
end

module TestDeprecatedFunctionImporter
using ..TestDeprecatedFunctionOwner: old_func
end

get_deprecated_binding_diagnostics(text::AbstractString, context_module::Module) =
    get_lowering_diagnostics(text;
        code = JETLSCore.DEPRECATION_BINDING_CODE, context_module)

# Resolving a deprecated macro binding warns with `--depwarn=yes`, both when the macro is
# expanded and when JETLS looks up the macro object, which it does in quoted code as well
get_deprecated_macro_diagnostics(text::AbstractString, context_module::Module) =
    redirect_stderr(devnull) do
        get_deprecated_binding_diagnostics(text, context_module)
    end

@testset HierarchicalTestSet "deprecated binding detection" begin
    @testset "binding imported with `using`" begin
        diagnostics = get_deprecated_binding_diagnostics("""
            function f()
                return old_value
            end
            """, TestDeprecatedBindingUser)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
        @test diagnostic.severity == DiagnosticSeverity.Information
        @test DiagnosticTag.Deprecated in diagnostic.tags
        @test diagnostic.message == "`$(TestDeprecatedBindingOwner).old_value` is deprecated, use new_value instead."
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.start.character == sizeof("    return ")
        @test diagnostic.range.var"end".line == 1
        @test diagnostic.range.var"end".character == sizeof("    return old_value")
    end

    @testset "non-constant binding" begin
        diagnostics = get_deprecated_binding_diagnostics("f() = old_global", TestDeprecatedBindingUser)
        @test length(diagnostics) == 1
        @test only(diagnostics).message == "`$(TestDeprecatedBindingOwner).old_global` is deprecated, use new_global instead."
    end

    @testset "custom message" begin
        diagnostics = get_deprecated_binding_diagnostics("f() = OldType()", TestDeprecatedBindingUser)
        @test length(diagnostics) == 1
        @test only(diagnostics).message == "`$(TestDeprecatedBindingOwner).OldType` is deprecated, use `NewType` instead."
    end

    @testset "binding of the context module" begin
        diagnostics = get_deprecated_binding_diagnostics("f() = old_value", TestDeprecatedBindingOwner)
        @test length(diagnostics) == 1
    end

    @testset "qualified access" begin
        diagnostics = get_deprecated_binding_diagnostics("f() = TestDeprecatedBindingOwner.old_value", TestDeprecatedBindingUser)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`$(TestDeprecatedBindingOwner).old_value` is deprecated, use new_value instead."
        @test diagnostic.range.start.character == sizeof("f() = TestDeprecatedBindingOwner.")
        @test diagnostic.range.var"end".character == sizeof("f() = TestDeprecatedBindingOwner.old_value")
    end

    @testset "deprecated module in a qualified access" begin
        diagnostics = get_deprecated_binding_diagnostics("f() = TestDeprecatedBindingOwner.OldSub.x", TestDeprecatedBindingUser)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`$(TestDeprecatedBindingOwner).OldSub` is deprecated, use NewSub instead."
        @test diagnostic.range.start.character == sizeof("f() = TestDeprecatedBindingOwner.")
        @test diagnostic.range.var"end".character == sizeof("f() = TestDeprecatedBindingOwner.OldSub")
    end

    @testset "local binding named like the module" begin
        @test isempty(get_deprecated_binding_diagnostics("""
            let TestDeprecatedBindingOwner = (; old_value = 1)
                TestDeprecatedBindingOwner.old_value
            end
            """, TestDeprecatedBindingUser))
    end

    @testset "not deprecated or not a use" begin
        @test isempty(get_deprecated_binding_diagnostics("f() = new_value", TestDeprecatedBindingUser))
        @test isempty(get_deprecated_binding_diagnostics("old_value = 1", TestDeprecatedBindingUser))
    end

    @testset "explicit import" begin
        diagnostics = get_deprecated_binding_diagnostics("import ..TestDeprecatedBindingImportOwner: old_value", TestDeprecatedBindingImporter)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`$(TestDeprecatedBindingImportOwner).old_value` is deprecated, use new_value instead."
        @test diagnostic.range.start.character == sizeof("import ..TestDeprecatedBindingImportOwner: ")
        @test diagnostic.range.var"end".character == sizeof("import ..TestDeprecatedBindingImportOwner: old_value")

        # reported at the import rather than at the uses
        @test isempty(get_deprecated_binding_diagnostics("f() = old_value", TestDeprecatedBindingImporter))
    end

    @testset "explicit import with `as`" begin
        diagnostics = get_deprecated_binding_diagnostics("using ..TestDeprecatedBindingImportOwner: OldType as Renamed", TestDeprecatedBindingImporter)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`$(TestDeprecatedBindingImportOwner).OldType` is deprecated"
        @test diagnostic.range.start.character == sizeof("using ..TestDeprecatedBindingImportOwner: ")
        @test diagnostic.range.var"end".character == sizeof("using ..TestDeprecatedBindingImportOwner: OldType")
    end

    @testset "quoted import" begin
        @test isempty(get_deprecated_binding_diagnostics("ex = :(using ..TestDeprecatedBindingImportOwner: old_value)", TestDeprecatedBindingImporter))
        @test isempty(get_deprecated_binding_diagnostics("""
            ex = quote
                using ..TestDeprecatedBindingImportOwner: old_value
            end
            """, TestDeprecatedBindingImporter))
    end

    @testset "same name imported from multiple modules" begin
        # each statement is checked against the module it names, in either order
        let diagnostics = get_deprecated_binding_diagnostics("""
                using ..TestDeprecatedBindingImportOwner: old_value
                using ..TestDeprecatedBindingAltOwner: old_value
                """, TestDeprecatedBindingImporter)
            @test length(diagnostics) == 1
            @test only(diagnostics).range.start.line == 0
        end
        let diagnostics = get_deprecated_binding_diagnostics("""
                using ..TestDeprecatedBindingAltOwner: old_value
                using ..TestDeprecatedBindingImportOwner: old_value
                """, TestDeprecatedBindingImporter)
            @test length(diagnostics) == 1
            @test only(diagnostics).range.start.line == 1
        end
    end

    @testset "macro name" begin
        for (text, name) in (("f() = @oldmacro 1", "@oldmacro"),
                             ("f() = TestDeprecatedBindingOwner.@oldmacro 1", "@oldmacro"),
                             ("f() = @TestDeprecatedBindingOwner.oldmacro 1", "oldmacro"))
            diagnostics = get_deprecated_macro_diagnostics(text, TestDeprecatedBindingUser)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "`$(TestDeprecatedBindingOwner).@oldmacro` is deprecated, use @newmacro instead."
            @test diagnostic.range.start.character == findlast(name, text).start - 1
            @test diagnostic.range.var"end".character == findlast(name, text).stop
        end
        let text = "f() = TestDeprecatedBindingOwner.OldSub.@submacro 1"
            diagnostics = get_deprecated_macro_diagnostics(text, TestDeprecatedBindingUser)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "`$(TestDeprecatedBindingOwner).OldSub` is deprecated, use NewSub instead."
        end
        @test isempty(get_deprecated_macro_diagnostics("ex = :(@oldmacro 1)", TestDeprecatedBindingUser))
        @test isempty(get_deprecated_binding_diagnostics("f() = TestDeprecatedBindingOwner.@newmacro 1", TestDeprecatedBindingUser))
        # A cmd literal calls `Core.@cmd` rather than the `@cmd` of the module
        @test isempty(get_deprecated_macro_diagnostics("f() = `echo hello`", TestDeprecatedCmdOwner))
        @test length(get_deprecated_macro_diagnostics("f() = @cmd \"echo hello\"", TestDeprecatedCmdOwner)) == 1
    end

    @testset "deprecated module in an import path" begin
        for text in ("using ..TestDeprecatedBindingOwner.OldSub",
                     "using ..TestDeprecatedBindingOwner.OldSub: x",
                     "import ..TestDeprecatedBindingOwner.OldSub.x")
            diagnostics = get_deprecated_binding_diagnostics(text, TestDeprecatedBindingUser)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "`$(TestDeprecatedBindingOwner).OldSub` is deprecated, use NewSub instead."
            @test diagnostic.range.start.character == findfirst("OldSub", text).start - 1
            @test diagnostic.range.var"end".character == findfirst("OldSub", text).stop
        end
    end

    @testset "re-exported explicit import" begin
        # reported at the import of the re-exporting module rather than at the uses
        @test isempty(get_deprecated_binding_diagnostics("f() = old_value", TestDeprecatedBindingReexportUser))
        @test isempty(get_deprecated_binding_diagnostics("f() = Renamed()", TestDeprecatedBindingReexportUser))
    end

    @testset "cyclic re-exports" begin
        @test isempty(get_deprecated_binding_diagnostics("f() = cycled", TestDeprecatedBindingCycleUser))
        diagnostics = get_deprecated_binding_diagnostics("f() = cycled", TestDeprecatedBindingDeprecatedCycleUser)
        @test length(diagnostics) == 1
        @test only(diagnostics).message ==
            "`$(TestDeprecatedBindingDeprecatedCycleOwner).cycled` is deprecated, use new_cycled instead."
    end

    @testset "before full-analysis" begin
        @test isempty(get_lowering_diagnostics("f() = old_value"; code = JETLSCore.DEPRECATION_BINDING_CODE, context_module = nothing))
    end
end

get_deprecated_function_diagnostics(text::AbstractString, context_module::Module) =
    get_lowering_diagnostics(text;
        code = JETLSCore.DEPRECATION_METHOD_CODE, context_module)

@testset HierarchicalTestSet "deprecated function detection" begin
    @testset "function whose methods are all deprecated" begin
        let diagnostics = get_deprecated_function_diagnostics("f(x) = old_func(x)", TestDeprecatedFunctionUser)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.source == JETLSCore.DIAGNOSTIC_SOURCE_LIVE
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test DiagnosticTag.Deprecated in diagnostic.tags
            @test diagnostic.message == "`old_func(x)` is deprecated, use `new_func(x)` instead."
            @test diagnostic.range.start.character == sizeof("f(x) = ")
            @test diagnostic.range.var"end".character == sizeof("f(x) = old_func")
        end
        # `@deprecate` without a signature
        let diagnostics = get_deprecated_function_diagnostics("f(x) = renamed_func(x)", TestDeprecatedFunctionUser)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "`renamed_func` is deprecated, use `new_func` instead."
        end
        # the methods for default arguments call the deprecated one
        let diagnostics = get_deprecated_function_diagnostics("f(x) = default_func(x)", TestDeprecatedFunctionUser)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == "`default_func(x, y = 1; z = 2)` is deprecated, use `new_func(x)` instead."
        end
        let diagnostics = get_deprecated_function_diagnostics("f(x) = multi_func(x)", TestDeprecatedFunctionUser)
            @test length(diagnostics) == 1
            message = only(diagnostics).message
            @test startswith(message, "All methods of `$(TestDeprecatedFunctionOwner).multi_func` are deprecated:\n")
            @test occursin("`multi_func(x::Int)` is deprecated, use `new_func(x)` instead.", message)
            @test occursin("`multi_func(x::String)` is deprecated, use `new_func(x)` instead.", message)
        end
        @test length(get_deprecated_function_diagnostics("f(xs) = map(old_func, xs)", TestDeprecatedFunctionUser)) == 1
        @test length(get_deprecated_function_diagnostics("f(x) = TestDeprecatedFunctionOwner.old_func(x)", TestDeprecatedFunctionUser)) == 1
        @test length(get_deprecated_function_diagnostics("f(a, p) = Base.permute!!(a, p)", TestDeprecatedFunctionUser)) == 1
        @test isempty(get_deprecated_binding_diagnostics("f(x) = old_func(x)", TestDeprecatedFunctionUser))
    end

    @testset "function with methods that are not deprecated" begin
        @test isempty(get_deprecated_function_diagnostics("f(x) = partial_func(x)", TestDeprecatedFunctionUser))
        @test isempty(get_deprecated_function_diagnostics("f(x) = conditional_func(x)", TestDeprecatedFunctionUser))
        @test isempty(get_deprecated_function_diagnostics("f(x) = noinline_func(x)", TestDeprecatedFunctionUser))
        @test isempty(get_deprecated_function_diagnostics("f(x) = TestDeprecatedFunctionOwner.new_func(x)", TestDeprecatedFunctionUser))
    end

    @testset "roots of the methods defined by `@deprecate`" begin
        # The roots are checked so that the code of other `@noinline` methods is not decompressed
        @test JETLSCore.has_depwarn_root(only(methods(TestDeprecatedFunctionOwner.old_func)))
        @test !JETLSCore.has_depwarn_root(only(methods(TestDeprecatedFunctionOwner.noinline_func)))
        let m = only(methods(TestDeprecatedFunctionOwner.renamed_func))
            @test !JETLSCore.has_depwarn_root(m)
            @test JETLSCore.kwbody_depwarn_message(m, Base.get_world_counter()) == "`renamed_func` is deprecated, use `new_func` instead."
        end
    end

    @testset "explicitly imported function whose methods are all deprecated" begin
        # reported at the uses, where Julia warns, rather than at the import
        @test isempty(get_deprecated_function_diagnostics("using ..TestDeprecatedFunctionOwner: old_func", TestDeprecatedFunctionImporter))
        @test isempty(get_deprecated_binding_diagnostics("using ..TestDeprecatedFunctionOwner: old_func", TestDeprecatedFunctionImporter))
        @test length(get_deprecated_function_diagnostics("f(x) = old_func(x)", TestDeprecatedFunctionImporter)) == 1
    end
end

@testset HierarchicalTestSet "Undefined local binding report" begin
    @testset "sequential assignment then use - no diagnostic" begin
        @test isempty(get_lowering_diagnostics("""
            function f()
                y = 1
                println(y)
            end
            """))
    end

    @testset "use before assignment - strict undef (Warning)" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                println(y)
                y = 1
            end
            """)
            @test length(diagnostics) == 2
            undef_diag = diagnostics[findfirst(
                d -> d.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE,
                diagnostics)]
            @test undef_diag.severity == DiagnosticSeverity.Warning
            @test undef_diag.message == "Variable `y` is used before it is defined"
            @test undef_diag.range.start.line == 1
            dead_store_diag = diagnostics[findfirst(
                d -> d.code == JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE,
                diagnostics)]
            @test dead_store_diag.severity == DiagnosticSeverity.Information
            @test dead_store_diag.message ==
                "Value assigned to `y` is returned implicitly; consider `return y` to return the binding explicitly"
            @test dead_store_diag.range.start.line == 2
        end
    end

    @testset "if-else both branches assign - no diagnostic" begin
        @test isempty(get_lowering_diagnostics("""
            function f()
                if rand() > 0.5
                    y = 1
                else
                    y = 2
                end
                println(y)
            end
            """))
    end

    @testset "if-else one branch assigns - maybe undef (Information)" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                if rand() > 0.5
                    y = 1
                else
                    nothing
                end
                println(y)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test diagnostic.message == "Variable `y` may be used before it is defined"
        end
    end

    @testset "while loop - maybe undef" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                local y
                while rand() > 0.5
                    y = 1
                end
                println(y)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE
            @test diagnostic.severity == DiagnosticSeverity.Information
        end
    end

    @testset "@isdefined guard - no diagnostic" begin
        @test isempty(get_lowering_diagnostics("""
            function f(x)
                if x > 0
                    y = 42
                end
                if @isdefined(y)
                    return sin(y)
                end
            end
            """))
    end

    @testset "@isdefined in && chain - no diagnostic" begin
        @test isempty(get_lowering_diagnostics("""
            function f(x)
                if x > 0
                    y = 42
                end
                if x > 0 && @isdefined(y)
                    return sin(y)
                end
            end
            """))
    end

    @testset "!@isdefined guard - no diagnostic" begin
        @test isempty(get_lowering_diagnostics("""
            function f(xs)
                local y
                for x in xs
                    y = x
                end
                if !(@isdefined(y))
                    y = 42
                end
                return y
            end
            """))
        @test isempty(get_lowering_diagnostics("""
            function f(xs, cnd)
                local y
                for x in xs
                    y = x
                end
                if cnd || !(@isdefined(y))
                    y = 42
                end
                return y
            end
            """))
    end

    @testset "@assert @isdefined hint" begin
        @test isempty(get_lowering_diagnostics("""
            function f(x)
                if x > 0
                    y = x
                end
                if x > 0
                    @assert @isdefined(y) "compiler hint to tell the definedness of this variable"
                    return sin(y)
                end
            end
            """))
    end

    @testset "closure assigns to captured variable - maybe undef" begin
        # When a closure assigns to a captured variable, we don't know when/if
        # the closure is called, so report "may be undefined" instead of
        # "must be undefined"
        let diagnostics = get_lowering_diagnostics("""
            function func(a)
                local x
                function inner(y)
                    x = y
                end
                f = inner
                f(a)
                return x
            end
            """)
            undef_diags = filter(d -> d.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE, diagnostics)
            @test length(undef_diags) == 1
            diagnostic = only(undef_diags)
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test diagnostic.message == "Variable `x` may be used before it is defined"
        end
    end

    @testset "relatedInformation shows definition locations" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                if rand() > 0.5
                    y = 1
                end
                println(y)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.relatedInformation !== nothing
            @test length(diagnostic.relatedInformation) == 1
            ri = only(diagnostic.relatedInformation)
            @test ri.message == "`y` is defined here"
            @test ri.location.range.start.line == 2  # y = 1 is on line 2
        end
    end

    @testset "diagnostic points to the use on undef path, not the defined use" begin
        let diagnostics = get_lowering_diagnostics("""
            function f(x::Bool, y::Bool)
                if x
                    z = "Hi"
                    println(z)
                end
                if y
                    println(z)
                end
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test diagnostic.range.start.line == 6  # println(z) in the second if block
        end
    end

    @testset "multiple undef uses each get their own diagnostic" begin
        let diagnostics = get_lowering_diagnostics("""
            function f(x::Bool)
                if x
                    z = 1
                end
                println(z)
                println(z)
            end
            """)
            undef_diags = filter(
                d -> d.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE, diagnostics)
            @test length(undef_diags) == 2
            @test undef_diags[1].range.start.line == 4
            @test undef_diags[2].range.start.line == 5
            @test all(d -> d.severity == DiagnosticSeverity.Information, undef_diags)
        end
    end

    @testset "multiple definitions show multiple relatedInformation" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                if rand() > 0.5
                    y = 1
                elseif rand() > 0.5
                    y = 2
                end
                println(y)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.relatedInformation !== nothing
            @test length(diagnostic.relatedInformation) == 2
        end
    end

    @testset "try-finally - use after the statement (aviatesk/JETLS.jl#1073)" begin
        @test isempty(get_lowering_diagnostics("""
            function f(g)
                local x
                try
                    x = g()
                finally
                    println("cleanup")
                end
                return x
            end
            """))
    end

    @testset "try-finally - definition in the finally body is shown once" begin
        let diagnostics = get_lowering_diagnostics("""
            function f(g)
                local x
                try
                    g()
                finally
                    if rand() > 0.5
                        x = 1
                    end
                end
                return x
            end
            """)
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE
            @test diagnostic.severity == DiagnosticSeverity.Information
            ri = only(something(diagnostic.relatedInformation))
            @test ri.location.range.start.line == 6
        end
    end

    @testset "`@with` - use in the dynamic scope" begin
        let diagnostics = get_lowering_diagnostics("""
            function f(sv, c)
                if c
                    v = 1
                end
                Base.ScopedValues.@with sv => v begin
                    sv[]
                end
            end
            """)
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNDEF_LOCAL_CODE
            @test diagnostic.message == "Variable `v` may be used before it is defined"
            @test diagnostic.range.start.line == 4
        end
    end
end

@testset HierarchicalTestSet "dead store detection" begin
    @testset "assignment at end of function is dead" begin
        let diagnostics = get_lowering_diagnostics("""
            function foo(x::Bool)
                if x
                    z = "Hi"
                    println(z)
                end
                if x
                    z = "Hey"
                end
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test diagnostic.message ==
                "Value assigned to `z` is returned implicitly; consider `return z` to return the binding explicitly"
            @test diagnostic.range.start.line == 6
        end
    end

    @testset "unconditional overwrite" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                z = "initial"
                z = "overwrite"
                println(z)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.code == JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE
            @test diagnostic.message == "Value assigned to `z` is never used"
            @test diagnostic.range.start.line == 1
            data = diagnostic.data
            @test data isa JETLSCore.UnusedVariableData
            @test !data.is_tuple_unpacking
            @test data.assignment_range !== nothing
            @test data.lhs_eq_range !== nothing
        end
    end

    @testset "conditional overwrite - no dead store" begin
        @test isempty(get_lowering_diagnostics("""
            function f(x::Bool)
                z = "initial"
                if x
                    z = "updated"
                end
                println(z)
            end
            """))
    end

    @testset "value read only in dropped @static branch" begin
        # The assignment looks dead here because its only read is in a `@static` branch
        # not taken on this platform, but it isn't dead on the platform taking the branch.
        @test isempty(get_lowering_diagnostics("""
            function f()
                z = compute()
                @static if Sys.iswindows()
                    println(z)
                end
                return nothing
            end
            """; code = JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE))
    end

    @testset "multiple dead stores" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                z = 1
                z = 2
                z = 3
                println(z)
            end
            """)
            dead_stores = filter(d -> d.message == "Value assigned to `z` is never used", diagnostics)
            @test length(dead_stores) == 2
        end
    end

    @testset "dead store after last use" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                z = 1
                println(z)
                z = 2
                return
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Value assigned to `z` is never used"
            @test diagnostic.range.start.line == 3
        end
    end

    @testset "tail assignment value returned" begin
        let diagnostics = get_lowering_diagnostics("""
            function f(xs)
                str = "("
                for x in xs
                    str *= x
                    str *= ","
                end
                str *= ")"
            end
            """; code=JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message ==
                "Value assigned to `str` is returned implicitly; consider `return str` to return the binding explicitly"
            @test diagnostic.severity == DiagnosticSeverity.Information
            @test diagnostic.range.start.line == 6
        end
    end

    @testset "tail assignment to typed local" begin
        # `return x` would return `2n` converted to `Float64`
        let diagnostics = get_lowering_diagnostics("""
            function f(n)
                x::Float64 = n
                println(x)
                x = 2n
            end
            """; code=JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            @test diagnostic.message == "Value assigned to `x` is never used"
            @test diagnostic.range.start.line == 3
            @test diagnostic.data.return_insert_position === nothing
        end
    end

    @testset "lhs_eq_range for string RHS includes delimiter" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                z = "initial"
                z = "overwrite"
                println(z)
            end
            """)
            @test length(diagnostics) == 1
            diagnostic = only(diagnostics)
            data = diagnostic.data
            @test data isa JETLSCore.UnusedVariableData
            # "Delete assignment" should remove `z = ` and keep `"initial"`
            # lhs_eq_range end character should point to `"`, not past it
            lhs_eq = data.lhs_eq_range
            @test lhs_eq.start.character == 4  # start of `z`
            @test lhs_eq.var"end".character == 8  # start of `"` in `"initial"`
        end
    end

    @testset "underscore prefix suppresses dead store" begin
        @test isempty(get_lowering_diagnostics("""
            function f()
                _z = 1
                _z = 2
                println(_z)
            end
            """))
    end

    @testset "closure capture - no dead store" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                x = 1
                f = () -> x
                x = 2
                return f
            end
            """)
            # x is captured by a closure, so dead store analysis skips it.
            # The only diagnostic should be the captured-boxed-variable one.
            @test all(d -> d.code != JETLSCore.BINDING_UNUSED_ASSIGNMENT_CODE, diagnostics)
        end
    end

    @testset "assignment in unreachable code" begin
        let diagnostics = get_lowering_diagnostics("""
            function f()
                error("x")
                y = 1
                error("z")
                return y
            end
            """)
            @test length(diagnostics) == 1
            @test only(diagnostics).code == JETLSCore.CONTROL_UNREACHABLE_CODE
        end
    end

    @testset "required keywords followed by a dependent default" begin
        @test isempty(get_lowering_diagnostics("""
            function f(; a, b, c, d = "x", e = string(d))
                return (a, b, c, d, e)
            end
            """))
    end
end

@testset HierarchicalTestSet "captured boxed variable detection" begin
    # Variable modified after capture -> boxed
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            x = 1
            f = () -> x
            x = 2
            return f
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        @test diagnostic.code == JETLSCore.BINDING_CAPTURED_BOX_CODE
        @test diagnostic.severity == DiagnosticSeverity.Information
        @test diagnostic.range.start.line == 1
        @test diagnostic.range.var"end".line == 1
        @test length(diagnostic.relatedInformation) == 2
        ri1, ri2 = diagnostic.relatedInformation
        @test ri1.message == "Captured by closure"
        @test ri1.location.range.start.line == 2
        @test ri1.location.range.start.character == length("    f = () -> ") # points to `x`, not `() -> x`
        @test ri2.message == "Assigned here"
        @test ri2.location.range.start.line == 3
        @test ri2.location.range.start.character == length("    ")
    end

    # Multiple captured variables
    let diagnostics = get_lowering_diagnostics("""
        function bar()
            a = b = 1
            f = () -> (a, b)
            a = b = 2
            return f
        end
        """)
        @test length(diagnostics) == 2
        @test all(d -> d.code == JETLSCore.BINDING_CAPTURED_BOX_CODE, diagnostics)
        names = Set(match(r"`(\w+)`", d.message).captures[1] for d in diagnostics)
        @test names == Set(["a", "b"])
    end

    # No capture, no modification -> no diagnostic
    @test isempty(get_lowering_diagnostics("""
        function baz(x)
            y = x
            return sin(y)
        end
        """))

    # Multiple closures capturing same variable
    let diagnostics = get_lowering_diagnostics("""
        function multi()
            x = 1
            f = () -> x
            g = () -> x + 1
            x = 2
            return f, g
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        @test [(ri.message, ri.location.range.start.line) for ri in diagnostic.relatedInformation] ==
            [("Captured by closure", 2), ("Captured by closure", 3), ("Assigned here", 4)]
    end

    # Nested closure
    let diagnostics = get_lowering_diagnostics("""
        function nested()
            x = 1
            f = () -> begin
                g = () -> x
                g
            end
            x = 2
            return f
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        @test [(ri.message, ri.location.range.start.line) for ri in diagnostic.relatedInformation] ==
            [("Captured by closure", 3), ("Assigned here", 6)]
    end

    # do block capture
    let diagnostics = get_lowering_diagnostics("""
        function with_do()
            x = 1
            result = map([1,2,3]) do i
                i + x
            end
            x = 2
            return result
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
    end

    # Assignments in different branches are reported without implying an order
    let diagnostics = get_lowering_diagnostics("""
        function branches(c)
            if c
                x = 1
            else
                x = 2
            end
            return () -> x
        end
        """)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        @test diagnostic.range.start.line == 2
        @test [(ri.message, ri.location.range.start.line) for ri in diagnostic.relatedInformation] ==
            [("Assigned here", 4), ("Captured by closure", 6)]
    end

    # Assignment inside the closure is reported once, not as a separate capture
    let diagnostics = get_lowering_diagnostics("""
        function counter()
            x = 0
            inc! = () -> (x += 1)
            inc!()
            return x
        end
        """)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        ri = only(diagnostic.relatedInformation)
        @test ri.message == "Assigned in closure"
        @test ri.location.range.start.line == 2
        @test ri.location.range.start.character == length("    inc! = () -> (")
    end
    let diagnostics = get_lowering_diagnostics("""
        function assign_in_closure_first()
            g = () -> (x = 1)
            x = 2
            g()
            return x
        end
        """)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        @test diagnostic.range.start.line == 2
        ri = only(diagnostic.relatedInformation)
        @test ri.message == "Assigned in closure"
        @test ri.location.range.start.line == 1
    end

    # A single assignment boxed for other reasons has no other assignment to report
    let diagnostics = get_lowering_diagnostics("""
        function capture_before_assign()
            f = () -> x
            x = 1
            return f
        end
        """; code = JETLSCore.BINDING_CAPTURED_BOX_CODE)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`x` is captured and boxed"
        @test diagnostic.range.start.line == 2
        ri = only(diagnostic.relatedInformation)
        @test ri.message == "Captured by closure"
        @test ri.location.range.start.line == 1
    end

    # From performance tips
    let diagnostics = get_lowering_diagnostics("""
        function abmult1(r::Int)
            if r < 0
                r = -r
            end
            f = x -> x * r
            return f
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`r` is captured and boxed"
        @test diagnostic.range.start.line == 0
        @test [(ri.message, ri.location.range.start.line) for ri in diagnostic.relatedInformation] ==
            [("Assigned here", 2), ("Captured by closure", 4)]
    end
    let diagnostics = get_lowering_diagnostics("""
        function abmult2(r::Int)
            if r < 0
                r = -r
            end
            f = let r = r
                x -> x * r
            end
            return f
        end
        """)
        @test isempty(diagnostics)
    end
    let diagnostics = get_lowering_diagnostics("""
        function abmult3(r0::Int)
            r::Int = r0
            if r < 0
                r = -r
            end
            f = x -> x * r
            return f
        end
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "`r` is captured and boxed"
    end
    let diagnostics = get_lowering_diagnostics("""
        function abmult4(r0::Int)
            r = Ref(r0)
            if r0 < 0
                r[] = -r0
            end
            f = x -> x * r[]
            return f
        end
        """)
        @test isempty(diagnostics)
    end

    # https://github.com/aviatesk/JETLS.jl/issues/508
    let diagnostics = get_lowering_diagnostics("""
        struct Foo{T}
            x::T
            function Foo(x)
                T = typeof(x)
                return new{T}(x)
            end
        end
        """)
        @test isempty(diagnostics)
    end

    # Regression: when a captured-binding's reference lives inside a macro expansion
    # (e.g. a `@testset` body), the related-information range must point at the actual
    # identifier — not the entire enclosing macrocall, which for macro-expanded references
    # picks the outermost source = `@testset begin ... end` instead of `walk`).
    let diagnostics = get_lowering_diagnostics("""
        @testset "outer" begin
            walk(st) = walk(st-1)
            walk(5)
        end
        """; context_module=Test)
        ds = filter(d -> d.code == JETLSCore.BINDING_CAPTURED_BOX_CODE, diagnostics)
        @test length(ds) == 1
        d = only(ds)
        @test d.message == "`walk` is captured and boxed"
        @test !isnothing(d.relatedInformation)
        for ri in d.relatedInformation
            @test ri.message == "Captured by closure"
            # Each related range must cover only the `walk` identifier,
            # not span the whole `@testset begin ... end` macrocall.
            r = ri.location.range
            @test r.start.line == r.var"end".line
            @test r.var"end".character - r.start.character == length("walk")
        end
    end
end

is_unsorted_import_names_diagnostic(diagnostic) =
    diagnostic.message == "Names are not sorted alphabetically" &&
    diagnostic.code == JETLSCore.IMPORT_UNSORTED_NAMES_CODE &&
    diagnostic.severity == JETLSCore.DiagnosticSeverity.Hint &&
    diagnostic.data isa UnsortedImportData

function get_unsorted_import_diagnostics(text::AbstractString)
    return get_lowering_diagnostics(text;
        code = JETLSCore.IMPORT_UNSORTED_NAMES_CODE)
end

@testset "unsorted import names" begin
    let diagnostics = get_unsorted_import_diagnostics("""
        import Foo: c, a, b
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test is_unsorted_import_names_diagnostic(diagnostic)
        @test diagnostic.data.new_text == "import Foo: a, b, c"
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        using Bar: x, y, z
        """)
        @test isempty(diagnostics)
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        export c, a, b
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        public z, y
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        using Foo: bar as baz, alpha as a
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        using Foo: alpha as a, bar as baz
        """)
        @test isempty(diagnostics)
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        using ..Parent: b, a
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        export foo, bar
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        import Core, ..Base, Base
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_unsorted_import_diagnostics("""
        using Core, Base
        """)
        @test length(diagnostics) == 1
        @test is_unsorted_import_names_diagnostic(only(diagnostics))
    end

    let diagnostics = get_lowering_diagnostics("""
        import Base, Core
        """)
        @test isempty(diagnostics)
    end
end

function get_unused_import_diagnostics(text::AbstractString)
    return get_lowering_diagnostics(text;
        code = JETLSCore.IMPORT_UNUSED_CODE)
end

@testset HierarchicalTestSet "unused imports detection" begin
    let diagnostics = get_unused_import_diagnostics("""
        using Base: sin, cos
        sin(1.0)
        """)
        @test length(diagnostics) == 1
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused import `cos`"
        @test DiagnosticTag.Unnecessary in diagnostic.tags
        @test diagnostic.range.start.line == 0
        @test diagnostic.range.start.character == sizeof("using Base: sin, ")
        @test diagnostic.range.var"end".line == 0
        @test diagnostic.range.var"end".character == sizeof("using Base: sin, cos")
    end

    # Unqualified method extension needs `import`, so it counts as using the import.
    let diagnostics = get_unused_import_diagnostics("""
        import Base: show

        struct IssueUnusedImportShow
            x::Int
        end

        show(io::IO, a::IssueUnusedImportShow) = print(io, "A with ", a.x)
        """)
        @test isempty(diagnostics)
    end

    let diagnostics = get_unused_import_diagnostics("""
        using Base: show

        struct IssueUnusedImportQShow
            x::Int
        end

        Base.show(io::IO, a::IssueUnusedImportQShow) = print(io, "A with ", a.x)
        """)
        @test length(diagnostics) == 1
        @test only(diagnostics).message == "Unused import `show`"
    end

    # Macro imports should not be reported as unused when the macro is used
    # + Qualified macro calls (Module.@macro) should track module usage
    let diagnostics = get_unused_import_diagnostics("""
        using Base: @nospecialize
        function f(@nospecialize x)
            x
        end

        using Preferences: Preferences
        const DEV_MODE = Preferences.@load_preference("DEV_MODE", false)
        """)
        @test isempty(diagnostics)
    end

    # `using M.Submodule` should not be tracked (imports all exports, not explicit)
    let diagnostics = get_unused_import_diagnostics("""
        using Core.IR
        """)
        @test isempty(diagnostics)
    end

    # Re-exported names should not be reported as unused
    let diagnostics = get_unused_import_diagnostics("""
        using Base: sin
        export sin
        """)
        @test isempty(diagnostics)
    end
    # `public` statement also counts as usage
    let diagnostics = get_unused_import_diagnostics("""
        using Base: cos
        public cos
        """)
        @test isempty(diagnostics)
    end

    # Imports used only in @generated function body should not be reported as unused
    let diagnostics = get_unused_import_diagnostics("""
        using Base.Iterators: flatten
        @generated foo(x) = :(flatten(x))
        """)
        @test isempty(diagnostics)
    end

    # Imports used only inside a `@static` condition should not be reported as unused:
    # `@static` expands to only the platform-selected branch, dropping the condition.
    let diagnostics = get_unused_import_diagnostics("""
        using Base: VERSION
        @static if VERSION >= v"1.11"
            nothing
        end
        """)
        @test isempty(diagnostics)
    end

    # Imports used only inside a `@static` branch not taken on this platform should not be
    # reported as unused: removing the import would break the platform where it is taken.
    let diagnostics = get_unused_import_diagnostics("""
        using Base: VERSION
        @static if Sys.iswindows()
            println(VERSION)
        end
        """)
        @test isempty(diagnostics)
    end

    # Imports used in definitions containing macro calls with parameters after `;`,
    # splatted arguments, or a `do` block
    let diagnostics = get_unused_import_diagnostics("""
        using Base: cos, sin, tan
        f(x) = @m(x; k=cos(x))
        g(xs) = @m(sin(xs)...)
        h(x) = @m() do y
            tan(x + y)
        end
        """)
        @test isempty(diagnostics)
    end

    # Imports used only in macro arguments that are not valid code on their own
    let diagnostics = get_unused_import_diagnostics("""
        using Base: cos, sin
        @trigger '*' ->
        function f(x)
            cos(x)
        end
        @match x begin
            _ => sin(x)
        end
        """)
        @test isempty(diagnostics)
    end

    # Imports used inside macro body quoted expressions should not be reported as unused
    let diagnostics = get_unused_import_diagnostics("""
        using Base.Iterators: flatten
        macro myflatten(xs) :(flatten(\$(esc(xs)))) end
        """)
        @test isempty(diagnostics)
    end

    # A code-shaped helper quote uses construction-site globals without requiring
    # interprocedural proof that the expression reaches macro output.
    let diagnostics = get_unused_import_diagnostics("""
        using Base.Iterators: flatten
        genfunc(xs) = :(flatten(\$(esc(xs))))
        macro myflatten(xs) genfunc(xs) end
        """)
        @test isempty(diagnostics)
    end

    # Atomic quoted identifiers remain Symbol data without a syntax-use context.
    let diagnostics = get_unused_import_diagnostics("""
        import Base: sin
        names = (:sin, :cos)
        """)
        @test length(diagnostics) == 1
    end

    # Following Symbol values into an interpolated `@eval` name requires constant
    # propagation and syntax-provenance analysis.
    let diagnostics = get_unused_import_diagnostics("""
        import Base: sin
        struct MyType end
        for name in (:sin, :cos)
            @eval \$name(x::MyType) = nothing
        end
        """)
        @test_broken isempty(diagnostics)
    end

    # Imports used in @generated function with interpolation in dot expression
    let diagnostics = get_unused_import_diagnostics("""
        using Base.Iterators: flatten
        @generated function issue594(x)
            name = Symbol("field_name")
            return :(flatten(x.\$name))
        end
        """)
        @test isempty(diagnostics)
    end

    let diagnostics = get_unused_import_diagnostics("""
        \"\"\"
        Docstring for `module Issue586`
        \"\"\"
        module Issue586
        using Base: sin
        export sin
        issue586(x) = sin(x)
        end
        """)
        @test isempty(diagnostics)
    end

    # Imports used only as identifier interpolations inside docstrings should
    # not be reported as unused (aviatesk/JETLS.jl#699)
    let diagnostics = get_unused_import_diagnostics("""
        using DocStringExtensions: TYPEDEF, TYPEDSIGNATURES
        \"\"\"
        \$(TYPEDEF)
        \"\"\"
        struct Issue699 end
        \"\"\"
        \$(TYPEDSIGNATURES)
        \"\"\"
        issue699(x) = x
        """)
        @test isempty(diagnostics)
    end

    # Quoted imports take effect in the module that evaluates them (aviatesk/JETLS.jl#999)
    let diagnostics = get_unused_import_diagnostics("""
        function sandbox_eval(ex)
            m = Module()
            Core.eval(m, :(using Base: cos, sin))
            return Core.eval(m, ex)
        end
        """)
        @test isempty(diagnostics)
    end
    let diagnostics = get_unused_import_diagnostics("""
        macro import_cos()
            quote
                using Base: cos
            end
        end
        """)
        @test isempty(diagnostics)
    end

    # Two-argument `@eval` imports into the given module, while one-argument `@eval`
    # imports into the current module
    let diagnostics = get_unused_import_diagnostics("""
        @eval Main using Base: cos
        """)
        @test isempty(diagnostics)
    end
    let diagnostics = get_unused_import_diagnostics("""
        @eval using Base: cos
        """)
        @test length(diagnostics) == 1
        @test only(diagnostics).message == "Unused import `cos`"
    end

    # Import used in nested module should not suppress warning for top-level import
    @testset "module context tracking" begin
        script = """
        module A
        using Base: sin
        func(x) = sin(x)
        export func
        end

        using Base: sin
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)

                params = scan_live_diagnostics!(server, readmsg)[uri]
                unused_import_diags = filter(params.diagnostics) do d
                    d.code == JETLSCore.IMPORT_UNUSED_CODE
                end
                @test length(unused_import_diags) == 1
                diagnostic = only(unused_import_diags)
                @test diagnostic.message == "Unused import `sin`"
                @test diagnostic.range.start.line == 6
            end
        end
    end

    @testset "uses from other modules" begin
        script = """
        module Parent
        module Impl
        const a = 1
        const b = 1
        const c = 1
        const d = 1
        const e = 1
        const f = 1
        g(x) = x
        h(x) = x
        macro m() :(1) end
        macro n() :(1) end
        end
        using .Impl: a
        using .Impl: b
        using .Impl: c
        using .Impl: d
        using .Impl: e
        using .Impl: f
        using .Impl: g
        using .Impl: h
        using .Impl: @m
        using .Impl: @n
        usec() = Parent.c
        Parent.h(x::Int) = x
        module Child
        using ..Parent: Parent, a, @n
        import ..Parent.d
        usage() = (a, Parent.b, d, Parent.@m(), @n())
        shadowed(Parent) = Parent.e
        Parent.g(x::Int) = x
        end
        end # module Parent
        """
        withscript(script) do script_path
            uri = filepath2uri(script_path)
            withserver() do (; readmsg, server)
                JETLSCore.cache_file_info!(server, uri, 1, script)
                JETLSCore.cache_saved_file_info!(server.state, uri, script)
                JETLSCore.request_analysis!(server, uri, #=invalidate=#false; wait=true, notify_diagnostics=false)
                parent = JETLSCore.get_context_module(server.state, uri, Position(; line=13, character=0))

                # without the per-file diagnostics cache, the unit aggregation collects the
                # used names from the binding occurrences itself
                @test !haskey(JETLSCore.load(server.state.per_file_diagnostics_cache), uri)
                uncached = JETLSCore.compute_def_used_names!(
                    JETLSCore.DefUsedNamesCache(), server, Set((uri,)), #=snapshot=#nothing)
                @test issubset(("a", "b", "c", "d", "@m", "@n"), uncached[parent].used)
                @test uncached[parent].qualified_method_def == Set(("g", "h"))
                @test "e" ∉ uncached[parent].used
                @test "f" ∉ uncached[parent].used

                params = scan_live_diagnostics!(server, readmsg)[uri]
                unused_import_diags = filter(params.diagnostics) do d
                    d.code == JETLSCore.IMPORT_UNUSED_CODE
                end
                @test length(unused_import_diags) == 2
                @test Set((d.range.start.line, d.message) for d in unused_import_diags) ==
                    Set(((17, "Unused import `e`"), (18, "Unused import `f`")))

                @test haskey(JETLSCore.load(server.state.per_file_diagnostics_cache), uri)
                cached = JETLSCore.compute_def_used_names!(
                    JETLSCore.DefUsedNamesCache(), server, Set((uri,)), #=snapshot=#nothing)
                @test cached[parent].used == uncached[parent].used
                @test cached[parent].qualified_method_def == uncached[parent].qualified_method_def
            end
        end
    end
end

const UNUSED_GLOBAL_TEST_DIR = joinpath(@__DIR__, "unused_global_pkg")

# Compute the `binding/unused/global` diagnostics of `files` (`filename => text`) as the
# files of an analysis unit of `entry`, whose module is `context_module`. The unit is a
# complete package source unit by default.
function get_unused_global_diagnostics(
        files::Vector{Pair{String,String}};
        context_module::Module = Module(:UnusedGlobalPkg),
        entry::Union{Nothing,JETLSCore.AnalysisEntry} = nothing,
        complete::Bool = true
    )
    server = JETLSCore.Server()
    uris = URI[filepath2uri(joinpath(UNUSED_GLOBAL_TEST_DIR, filename)) for (filename, _) in files]
    fis = JETLSCore.FileInfo[JETLSCore.cache_file_info!(server, uri, 1, text)
        for (uri, (_, text)) in zip(uris, files)]
    entry = @something entry JETLSCore.PackageSourceAnalysisEntry(
        UNUSED_GLOBAL_TEST_DIR, first(uris), Base.PkgId(context_module))
    cache_analysis_result!(server, entry, uris, context_module; complete)
    def_used_names_cache = JETLSCore.DefUsedNamesCache()
    return map(zip(uris, fis)) do (uri, fi)
        diagnostics = JETLSCore.toplevel_lowering_diagnostics!(def_used_names_cache,
            server, uri, fi, #=snapshot=#nothing, JETLSCore.DUMMY_CANCEL_FLAG)
        return filter!(d -> d.code == JETLSCore.BINDING_UNUSED_GLOBAL_CODE, diagnostics)
    end
end
get_unused_global_diagnostics(text::AbstractString; kwargs...) =
    only(get_unused_global_diagnostics(["src.jl" => text]; kwargs...))

@testset HierarchicalTestSet "unused globals detection" begin
    let diagnostics = get_unused_global_diagnostics("""
        export api
        api(x) = helper(x) + 1
        helper(x) = x * 2
        dead(x) = x + 100
        """)
        diagnostic = only(diagnostics)
        @test diagnostic.message == "Unused global binding `dead`"
        @test diagnostic.severity == DiagnosticSeverity.Information
        @test DiagnosticTag.Unnecessary in diagnostic.tags
        @test diagnostic.range.start.line == 3
        @test diagnostic.range.start.character == 0
        @test diagnostic.range.var"end".line == 3
        @test diagnostic.range.var"end".character == sizeof("dead")
    end

    @testset "definition kinds" begin
        let diagnostics = get_unused_global_diagnostics("""
            const C = 1
            struct S; x::Int; S(x) = new(x); end
            abstract type A end
            primitive type P 8 end
            macro m(x) x end
            g = 1
            t::Int = 1
            export init
            init() = (global G = 1)
            Base.@kwdef struct K; a::Int = 1; end
            @inline h(x) = x
            "doc"
            d(x) = x
            begin b(x) = x end
            """)
            @test length(diagnostics) == 12
            @test Set((d.range.start.line, d.message) for d in diagnostics) == Set([
                (0, "Unused global binding `C`"),
                (1, "Unused global binding `S`"),
                (2, "Unused global binding `A`"),
                (3, "Unused global binding `P`"),
                (4, "Unused global binding `@m`"),
                (5, "Unused global binding `g`"),
                (6, "Unused global binding `t`"),
                (8, "Unused global binding `G`"),
                (9, "Unused global binding `K`"),
                (10, "Unused global binding `h`"),
                (12, "Unused global binding `d`"),
                (13, "Unused global binding `b`"),
            ])
        end

        # every definition site is reported
        let diagnostics = get_unused_global_diagnostics("""
            dead(x) = x
            dead(x::Int) = x
            counter = 0
            export bump
            bump() = (global counter = 1)
            """)
            @test [(d.range.start.line, d.message) for d in diagnostics] == [
                (0, "Unused global binding `dead`"),
                (1, "Unused global binding `dead`"),
                (2, "Unused global binding `counter`"),
                (4, "Unused global binding `counter`"),
            ]
        end

        let diagnostics = get_unused_global_diagnostics("""
            function stub end
            global declared
            "doc"
            function documented_stub end
            function area end
            area(x::Int) = x
            global total::Int
            total = 0
            """)
            @test [(d.range.start.line, d.message) for d in diagnostics] == [
                (0, "Unused global binding `stub`"),
                (1, "Unused global binding `declared`"),
                (3, "Unused global binding `documented_stub`"),
                (4, "Unused global binding `area`"),
                (5, "Unused global binding `area`"),
                (6, "Unused global binding `total`"),
                (7, "Unused global binding `total`"),
            ]
        end

        # an outer constructor is a definition site of the type
        let diagnostics = get_unused_global_diagnostics("""
            struct Wrapper; x::Int; end
            Wrapper(x::Float64) = 1
            """)
            @test [(d.range.start.line, d.message) for d in diagnostics] == [
                (0, "Unused global binding `Wrapper`"),
                (1, "Unused global binding `Wrapper`"),
            ]
        end
        let diagnostics = get_unused_global_diagnostics("""
            begin
                struct Boxed; x::Int; end
                Boxed(x::Float64) = 1
            end
            """)
            @test [(d.range.start.line, d.message) for d in diagnostics] == [
                (1, "Unused global binding `Boxed`"),
            ]
        end
    end

    @testset "uses" begin
        let diagnostics = get_unused_global_diagnostics("""
            export api
            public pub
            pub() = 1
            macro used_macro(x) x end
            struct UsedType end
            api(x::UsedType) = (@used_macro(1); kw())
            kw(; k = default_k()) = k
            default_k() = 1
            """)
            @test isempty(diagnostics)
        end

        # names in quoted code that may refer to any binding
        let diagnostics = get_unused_global_diagnostics("""
            export api, call_by_symbol
            macro apply_helper(x)
                esc(:(helper(\$x)))
            end
            api() = @apply_helper(41)
            helper(x) = x + 1
            call_by_symbol() = getglobal(@__MODULE__, :by_symbol)()
            by_symbol() = 1
            """)
            @test isempty(diagnostics)
        end
        let diagnostics = get_unused_global_diagnostics("""
            export api
            macro call_hook(x)
                :(getfield(\$__module__, :hook)(\$(esc(x))))
            end
            api() = @call_hook(41)
            hook(x) = x + 1
            """)
            @test isempty(diagnostics)
        end
        # the field name of `lhs.rhs` is not a use
        let diagnostics = get_unused_global_diagnostics("""
            export api
            api(x) = x.field
            field() = 1
            """)
            @test only(diagnostics).message == "Unused global binding `field`"
        end

        let context_module = Module(:QualifiedPkg)
            diagnostics = get_unused_global_diagnostics("""
                export api
                api(x) = QualifiedPkg.helper(x)
                helper(x) = x
                """; context_module)
            @test isempty(diagnostics)
        end
        # a qualified method definition adds a method rather than using the function
        let context_module = Module(:QualifiedPkg)
            diagnostics = get_unused_global_diagnostics("""
                export Circle
                struct Circle; r::Float64; end
                function area end
                QualifiedPkg.area(c::Circle) = c.r^2
                """; context_module)
            @test [(d.range.start.line, d.message) for d in diagnostics] == [
                (2, "Unused global binding `area`"),
            ]
        end

        let (main_diagnostics, other_diagnostics) = get_unused_global_diagnostics([
                "main.jl" => """
                export api
                api() = helper()
                """,
                "other.jl" => """
                helper() = 1
                dead() = 1
                """])
            @test isempty(main_diagnostics)
            @test only(other_diagnostics).message == "Unused global binding `dead`"
            @test only(other_diagnostics).range.start.line == 1
        end
    end

    @testset "quoted code" begin
        # `$x.name` in quoted code may access a global of the package
        let diagnostics = get_unused_global_diagnostics("""
            export make, @m
            make(ex) = :(\$UnusedGlobalPkg.helper1(\$ex))
            macro m(ex)
                :(\$(@__MODULE__).helper2(\$(esc(ex))))
            end
            helper1(x) = x
            helper2(x) = x
            dead(x) = x
            """)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end
        let diagnostics = get_unused_global_diagnostics("""
            export @m
            macro m(ex)
                :(\$UnusedGlobalPkg.Sub.helper(\$(esc(ex))))
            end
            module Sub
            helper(x) = x
            dead(x) = x
            end
            """)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end

        # code that is valid only within the loop it is spliced into
        let diagnostics = get_unused_global_diagnostics("""
            export make, @m
            make(ex) = quote
                helper1(\$ex) && continue
            end
            macro m(ex)
                :(helper2(\$(esc(ex))) && break)
            end
            helper1(x) = x
            helper2(x) = x
            dead(x) = x
            """)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end

        # the code that a macro returns may hold the forms allowed only at top level
        let diagnostics = get_unused_global_diagnostics("""
            export @defconst, @defstruct, @defshow, @defcallable, @import_backends
            macro defconst(name, dead)
                quote
                    const \$(esc(name)) = helper1(\$dead)
                end
            end
            macro defstruct(name)
                quote
                    struct \$(esc(name))
                        x::Helper2
                    end
                end
            end
            macro defshow(T)
                quote
                    Base.show(io::IO, x::\$(esc(T))) = helper3(io, x)
                end
            end
            macro defcallable(name)
                quote
                    function (::\$(esc(:typeof))(\$(esc(name))))(x)
                        return helper4(x)
                    end
                end
            end
            macro import_backends()
                quote
                    @static if \$helper5()
                        import Foo
                    end
                end
            end
            helper1(x) = x
            struct Helper2 end
            helper3(io, x) = nothing
            helper4(x) = x
            helper5() = false
            dead() = 1
            """)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end
        let diagnostics = get_unused_global_diagnostics("""
            export @defmacro, @defshow
            macro defmacro(name)
                quote
                    macro \$(esc(name))(x)
                        :(\$helper1(\$(esc(x))))
                    end
                end
            end
            @static if VERSION >= v"1.6"
                macro defshow(T)
                    :(Base.show(io::IO, x::\$(esc(T))) = \$helper2(io, x))
                end
            end
            helper1(x) = x
            helper2(io, x) = nothing
            dead() = 1
            """)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end

        # locals and field names in quoted code that lowers are not uses
        let diagnostics = get_unused_global_diagnostics("""
            export make, @m
            make(ex) = :(obj.dead1 + \$ex)
            macro m(ex)
                quote
                    dead2 = \$(esc(ex))
                    dead2 + 1
                end
            end
            dead1() = 1
            dead2() = 1
            """)
            @test [d.message for d in diagnostics] ==
                ["Unused global binding `dead1`", "Unused global binding `dead2`"]
        end
    end

    @testset "exclusions" begin
        let diagnostics = get_unused_global_diagnostics([
                "main.jl" => """
                import Base: show
                import Base.Iterators
                using Base: Fix1
                export Foo
                struct Foo end
                Base.length(::Foo) = 0
                __init__() = nothing
                (@main)(args) = 0
                function (@main)(args::Vector{String})::Cint
                    return 0
                end
                Base.@ccallable c_entry()::Cint = 0
                """,
                "show.jl" => """
                show(io::IO, ::Foo) = print(io, "Foo")
                """])
            @test all(isempty, diagnostics)
        end

        # names that full analysis made public, e.g. with `@eval public $name`
        let context_module = Module()
            Core.eval(context_module, Expr(:public, :runtime_public))
            diagnostics = get_unused_global_diagnostics("""
                runtime_public() = 1
                """; context_module)
            @test isempty(diagnostics)
        end

        # quoted code may never be evaluated
        let diagnostics = get_unused_global_diagnostics("""
            const LOWERED = Meta.lower(@__MODULE__, :(quoted(x) = x))
            export LOWERED
            """)
            @test isempty(diagnostics)
        end

        # a macro may turn its arguments into anything, e.g. the fields of a DSL
        let context_module = Module()
            Core.eval(context_module, :(macro interface(args...) nothing end))
            diagnostics = get_unused_global_diagnostics("""
                const Selector = Vector{String}
                @interface Options begin
                    "doc"
                    field::Union{Selector, Nothing} = nothing
                end
                """; context_module)
            @test isempty(diagnostics)
        end
    end

    @testset "macro arguments" begin
        # the arguments that are not valid code on their own are relaxed, and the definitions
        # outside of them are reported
        let context_module = Module()
            Core.eval(context_module, :(macro dsl(args...) nothing end))
            diagnostics = get_unused_global_diagnostics("""
                export api
                api(x) = @dsl x begin
                    _ => helper()
                end
                helper() = 1
                function dead(x)
                    @dsl x begin
                        _ => 0
                    end
                end
                """; context_module)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end

        # names that relaxation drops, e.g. the default values of fields, may be used
        let context_module = Module()
            Core.eval(context_module, :(macro with_kw(args...) nothing end))
            diagnostics = get_unused_global_diagnostics("""
                @with_kw struct Config
                    x::Int = default_x()
                    y = 2
                end
                default_x() = 1
                """; context_module)
            @test isempty(diagnostics)
        end

        # the arguments of the macros that keep them as ordinary code are not approximate,
        # e.g. `helper` in `api` is a local variable
        let diagnostics = get_unused_global_diagnostics("""
            export api
            Base.@constprop :aggressive api(x) = (helper = x; helper)
            helper() = 1
            Base.@constprop :aggressive dead(x) = x
            """)
            @test [(d.range.start.line, d.message) for d in diagnostics] == [
                (2, "Unused global binding `helper`"),
                (3, "Unused global binding `dead`"),
            ]
        end
    end

    # A statement that fails to lower even after relaxing macro arguments may use any of its
    # identifiers.
    @testset "statements failing to lower" begin
        let diagnostics = get_unused_global_diagnostics("""
            export api
            api() = (_; helper())
            helper() = 1
            dead() = 1
            """)
            @test only(diagnostics).message == "Unused global binding `dead`"
        end
    end

    @testset "analysis units" begin
        let diagnostics = get_unused_global_diagnostics("dead() = 1\n"; complete = false)
            @test isempty(diagnostics)
        end
        let uri = filepath2uri(joinpath(UNUSED_GLOBAL_TEST_DIR, "src.jl"))
            diagnostics = get_unused_global_diagnostics("dead() = 1\n";
                entry = JETLSCore.ScriptAnalysisEntry(uri))
            @test isempty(diagnostics)
        end
        let diagnostics = get_lowering_diagnostics("dead() = 1\n";
                code = JETLSCore.BINDING_UNUSED_GLOBAL_CODE)
            @test isempty(diagnostics)
        end
    end
end

@testset HierarchicalTestSet "unreachable code detection" begin
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            return 1
            x = 2
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).message == "Unreachable code"
        @test only(unreachable).range.start.line == 2
    end

    # multiple unreachable statements should be merged into one diagnostic
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            return 1
            x = 2
            y = 3
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 2
        @test only(unreachable).range.var"end".line == 3
    end

    # noreturn optimization: code after `throw` is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            throw(ErrorException("error"))
            x = 2
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 2
    end

    # noreturn optimization: code after `error` is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            error("something went wrong")
            x = 2
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 2
    end

    # noreturn optimization: nested noreturn call in argument position
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            println(error(x))
            return x
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 2
    end

    # noreturn optimization: assignment with noreturn RHS
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            y = error(x)
            println(y)
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 2
    end

    # noreturn optimization: code after `rethrow` in catch is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                do_something()
            catch
                rethrow()
                println("unreachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 5
    end

    # noreturn optimization: code after `exit` is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            exit(1)
            x = 2
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 2
    end

    # no diagnostic when there's no unreachable code
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            x = 2
            return x
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # return in a branch doesn't make subsequent code unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            if x > 0
                return 1
            end
            return 0
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # return as the last statement in a function body: no unreachable code
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            return 1
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # all branches return: code after if/else is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            if rand(Bool)
                println("true")
                return 1
            else
                println("false")
                return 2
            end
            println("fallback")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 8
    end

    # all branches throw: code after if/else is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            if x > 0
                error("positive")
            else
                error("non-positive")
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 6
    end

    # mixed return/throw in branches: code after if/else is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            if x > 0
                return 1
            else
                error("error")
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 6
    end

    # only one branch returns: code after if/else is still reachable
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            if x > 0
                return 1
            else
                println("negative")
            end
            println("reachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # all branches of if/elseif/else return: code after is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            if x > 0
                return 1
            elseif x < 0
                return -1
            else
                return 0
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test only(unreachable).range.start.line == 8
    end

    # one elseif branch doesn't return: code after is reachable
    let diagnostics = get_lowering_diagnostics("""
        function foo(x)
            if x > 0
                return 1
            elseif x < 0
                println("negative")
            else
                return 0
            end
            println("reachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # try/catch: both branches return → unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                return 1
            catch
                return 2
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # try/catch: only catch returns → reachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                println("might throw")
            catch
                return 1
            end
            println("reachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # try/catch/else: both catch and else return → unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                println("might throw")
            catch
                return 1
            else
                return 2
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test unreachable[1].range.start.line == 8
    end

    # try/catch/else: try body returns → the `else` block is unreachable, and the quick fix
    # deletes the whole `else` clause
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                return 1
            catch
                println("recover")
            else
                println("unreachable")
                println("unreachable")
            finally
                println("cleanup")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        r = unreachable[1].range
        @test r.start.line == 6 && r.start.character == 8
        @test r.var"end".line == 7 && r.var"end".character == 30
        dr = unreachable[1].data.delete_range
        @test dr.start.line == 5 && dr.start.character == 4
        @test dr.var"end".line == 8 && dr.var"end".character == 4
    end

    # try/catch/else: an empty `else` block has no code to report
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                return 1
            catch
                println("recover")
            else
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # try/catch/else: an unreachable `try` is reported once, as a whole
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            return 0
            try
                return 1
            catch
                println("recover")
            else
                println("unreachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test unreachable[1].range.start.line == 2
    end

    # try/finally: try body returns → unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                return 1
            finally
                println("cleanup")
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # try/finally: try body doesn't return → reachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            try
                println("might throw")
            finally
                println("cleanup")
            end
            println("reachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # code after `continue` in a loop is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            for i = 1:10
                continue
                println(i)
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # code after `break` in a loop is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            for i = 1:10
                break
                println(i)
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # all branches break/continue: code after if/else in loop is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            for i = 1:10
                if i < 5
                    break
                else
                    continue
                end
                println("unreachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # only one branch breaks: code after if/else in loop is reachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            for i = 1:10
                if i < 5
                    break
                else
                    println("else")
                end
                println("reachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # code after `break` in a while loop is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            while true
                break
                println("unreachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # code after a `while true` loop without `break` is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            while true
                yield()
            end
            println("unreachable")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        @test unreachable[1].range.start.line == 4
    end

    # code after `continue` in a while loop is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            i = 0
            while i < 10
                i += 1
                continue
                println("unreachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # code after `return` in a while loop body is unreachable
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            while true
                return 1
                println("unreachable")
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
    end

    # Consecutive-run termination: when a reachable sibling appears between two would-be
    # unreachable runs (here `@label skip` is reachable via the `@goto skip` edge),
    # `analyze_unreachable_code!` must stop folding subsequent siblings into the
    # diagnostic's range when iteration hits a reachable child. Otherwise the merged range
    # would extend past the label all the way to the end of the block, swallowing the
    # genuinely reachable `println("after")` into the report.
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            @goto skip
            println("unreachable")
            @label skip
            println("after")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test length(unreachable) == 1
        d = only(unreachable)
        # The diagnostic's range must end at line 3 (`println("unreachable")`),
        # not extend through line 4 (`@label skip`) or line 5 (`println("after")`).
        @test d.range.var"end".line == 2  # 0-indexed: line 3
    end

    # Source-order filter for lowering artifacts: `for i = 1:N; break; ...` lowers to a
    # do-while whose body block has the user body followed by an iterate-step assignment
    # (`(= next iterate(itr, state))`) whose source provenance points back to the loop
    # header `i = 1:N`. After `break`, the iterate-step is in an unreachable CFG block,
    # so without source-order filter `byte_range(child).start > terminator_end`,
    # `analyze_unreachable_code!` would emit a 2nd, baffling diagnostic pointing at the
    # loop header itself.
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            for i = 1:10
                break
                println(i)
            end
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        # Without the filter this would be 2 (println + the iterate-step whose provenance
        # is `i = 1:10`).
        @test length(unreachable) == 1
        d = only(unreachable)
        # The single diagnostic should point at println(i), not at the for-loop header.
        @test d.range.start.line == 3  # 0-indexed: line 4 (println(i))
    end

    # `@goto` nested inside a `return`'s expression keeps the matching `@label` reachable:
    # control transfers via the goto edge before the surrounding `return` would execute,
    # so post-label code stays live.
    let diagnostics = get_lowering_diagnostics("""
        function foo(cnd::Bool)
            return cnd ? @goto(fallback) : println("Return")
            @label fallback
            println("Fallback")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # Same shape but via `@something(rand(), @goto fallback)`: the goto
    # lives in the second macro argument, only evaluated when the first
    # produced `nothing`. The label is reachable via that goto edge even
    # though the surrounding `return` would otherwise terminate.
    let diagnostics = get_lowering_diagnostics("""
        function foo()
            return @something rand((rand(), nothing)) @goto fallback
            @label fallback
            println("Hit")
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # `@something(x, return default)` is a common early-return idiom. The
    # macro expands to nested `let val_i = arg_i; if isnothing(val_i) ...`,
    # whose macro-introduced wrapper contains the user-written `return`.
    # The wrapper's lowered form puts the `:if` AFTER the `:(=)` whose
    # rhs is `return`, but the wrapper's byte range encompasses the
    # `return`, so reporting it would surface a confusing
    # "macro-everything-is-unreachable" warning. The
    # `byte_range(child).start > terminator_end` filter in
    # `analyze_unreachable_code!` suppresses it.
    let diagnostics = get_lowering_diagnostics("""
        function find_thing(env)
            return @something parse_thing(env) return nothing
        end
        """)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable)
    end

    # Test.jl macros that catch the exception thrown by the tested expression keep the code
    # after them reachable, unlike the ones that propagate it
    for (test, reachable) in (
            ("@test_throws ErrorException error(\"boom\")", true),
            ("@test_broken error(\"boom\")", true),
            ("@test error(\"boom\") broken=true", true),
            ("@test error(\"boom\") skip=true", true),
            ("@test_skip error(\"boom\")", true),
            ("@test_logs (:warn, \"boom\") error(\"boom\")", true),
            ("@test_deprecated error(\"boom\")", true),
            ("@testset \"inner\" begin error(\"boom\") end", true),
            ("@testset \"inner \$i\" for i in 1:2 error(\"boom\") end", true),
            ("@test_warn \"boom\" error(\"boom\")", false),
            ("@test_nowarn error(\"boom\")", false),
            ("@inferred error(\"boom\")", false),
            ("@testset let v = 1; error(\"boom\") end", false))
        diagnostics = get_lowering_diagnostics("""
            @testset "foo" begin
                $test
                @test true
            end
            """; context_module=Test)
        unreachable = filter(d -> d.code == JETLSCore.CONTROL_UNREACHABLE_CODE, diagnostics)
        @test isempty(unreachable) == reachable
    end
end

macro m_static_branches()
    return esc(quote
        @static if true
            active_call()
        else
            inactive_call()
        end
    end)
end

@testset HierarchicalTestSet "inactive code detection" begin
    # A dropped `@static` branch surfaces as `control/inactive` at Hint
    # severity with the `Unnecessary` tag so editors gray out the region.
    diagnostics = get_lowering_diagnostics("""
    function f()
        @static if false
            inactive_call()
        else
            active_call()
        end
    end
    """; code = JETLSCore.CONTROL_INACTIVE_CODE)
    d = only(diagnostics)
    @test d.severity == DiagnosticSeverity.Hint
    @test d.tags == [DiagnosticTag.Unnecessary]
    @test d.range.start.line ≤ 2 ≤ d.range.var"end".line # covers `inactive_call()`
    @test d.range.var"end".line < 4                      # excludes `active_call()`

    # Old-style macro expansions only carry line-granular provenance, which can't
    # locate the dropped branch, whether it's written in the macro or by the caller.
    for src in ("@m_static_branches", """
            @just_return begin
                @static if true
                    active_call()
                else
                    inactive_call()
                end
            end
            """)
        @test isempty(get_lowering_diagnostics(src;
            context_module = @__MODULE__, code = JETLSCore.CONTROL_INACTIVE_CODE))
    end

    # Such unreported dropped branches still suppress unused reports.
    let diagnostics = get_lowering_diagnostics("""
        function f(x)
            @just_return begin
                @static if false
                    use(x)
                end
            end
        end
        """; context_module = @__MODULE__)
        @test !any(d -> d.code == JETLSCore.BINDING_UNUSED_ARGUMENT_CODE, diagnostics)
    end
end

module soft_scope_module
    global x = 1
end

@testset HierarchicalTestSet "ambiguous soft scope detection" begin
    let diagnostics = get_lowering_diagnostics("""
        for _ = 1:10
            x = 2
        end
        """; context_module=soft_scope_module)
        ds = filter(d -> d.code == JETLSCore.BINDING_AMBIGUOUS_SOFT_SCOPE_CODE, diagnostics)
        @test length(ds) == 1
        d = only(ds)
        @test d.severity == DiagnosticSeverity.Warning
        @test contains(d.message, "`x`")
        @test d.data isa AmbiguousSoftScopeData
        @test d.data.name == "x"
        # `binding/unused/local` should also be reported
        unused = filter(
            d -> d.code == JETLSCore.BINDING_UNUSED_LOCAL_CODE && contains(d.message, "`x`"),
            diagnostics)
        @test length(unused) == 1
    end

    # No diagnostic inside a function (hard scope)
    let diagnostics = get_lowering_diagnostics("""
        function f()
            for _ = 1:10
                x = 2
            end
        end
        """; context_module=soft_scope_module)
        ds = filter(d -> d.code == JETLSCore.BINDING_AMBIGUOUS_SOFT_SCOPE_CODE, diagnostics)
        @test isempty(ds)
    end

    # No diagnostic when no global by that name exists
    let diagnostics = get_lowering_diagnostics("""
        for _ = 1:10
            y = 2
        end
        """; context_module=soft_scope_module)
        ds = filter(d -> d.code == JETLSCore.BINDING_AMBIGUOUS_SOFT_SCOPE_CODE, diagnostics)
        @test isempty(ds)
    end

    # Explicit `global` suppresses the diagnostic
    let diagnostics = get_lowering_diagnostics("""
        for _ = 1:10
            global x = 2
        end
        """; context_module=soft_scope_module)
        ds = filter(d -> d.code == JETLSCore.BINDING_AMBIGUOUS_SOFT_SCOPE_CODE, diagnostics)
        @test isempty(ds)
    end

    # while loop
    let diagnostics = get_lowering_diagnostics("""
        while true
            x = 2
            break
        end
        """; context_module=soft_scope_module)
        ds = filter(d -> d.code == JETLSCore.BINDING_AMBIGUOUS_SOFT_SCOPE_CODE, diagnostics)
        @test length(ds) == 1
    end
end

@testset HierarchicalTestSet "unresolved goto detection" begin
    # forward goto with matching label — no diagnostic
    let diagnostics = get_lowering_diagnostics("""
        begin
            @goto here
            println("dead")
            @label here
        end
        """)
        ds = filter(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
        @test isempty(ds)
    end

    # backward goto with matching label — no diagnostic
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @label retry
            @goto retry
        end
        """)
        ds = filter(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
        @test isempty(ds)
    end

    # JuliaLowering matches gotos and labels by name and hygiene layer when a
    # `try` has `finally`; a jump within the block must be accepted.
    let diagnostics = get_lowering_diagnostics("""
        function f(c)
            try
                c && @goto done
                @label done
            finally
            end
        end
        """)
        ds = filter(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
        @test isempty(ds)
    end

    let diagnostics = get_lowering_diagnostics("""
        begin
            @goto nonexist
            println("foo")
        end
        """)
        ds = filter(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
        @test length(ds) == 1
        d = only(ds)
        @test d.message == "label `nonexist` referenced but not defined"
        @test d.severity == LSP.DiagnosticSeverity.Error
        # range should cover the `nonexist` identifier
        @test d.range.start.line == 1
        @test d.range.start.character == sizeof("    @goto ")
        @test d.range.var"end".character == sizeof("    @goto nonexist")
    end

    # `@goto` cannot cross lambda boundaries — label in outer fn,
    # goto in inner closure should be reported as unresolved
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @label outer
            g = () -> @goto outer
            g()
        end
        """)
        ds = filter(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
        @test length(ds) == 1
        @test only(ds).message == "label `outer` referenced but not defined"
    end

    # multiple unresolved gotos — each reported independently
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @goto a
            @goto b
        end
        """)
        ds = filter(d -> d.code == JETLSCore.LOWERING_ERROR_CODE, diagnostics)
        @test length(ds) == 2
        msgs = sort([d.message for d in ds])
        @test msgs == [
            "label `a` referenced but not defined",
            "label `b` referenced but not defined",
        ]
    end
end

@testset HierarchicalTestSet "unused label detection" begin
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @label unused
            return 1
        end
        """)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test length(ds) == 1
        d = only(ds)
        @test d.message == "Unused label `unused`"
        @test d.severity == LSP.DiagnosticSeverity.Information
        @test !isnothing(d.tags) && LSP.DiagnosticTag.Unnecessary in d.tags
        @test d.range.start.line == 1
    end

    # Qualified calls are still direct user-written labels.
    let diagnostics = get_lowering_diagnostics("""
        function f()
            Base.@label unused
            return 1
        end
        """)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test length(ds) == 1
        d = only(ds)
        @test d.message == "Unused label `unused`"
        @test d.data isa JETLSCore.DeleteRangeData
        dr = d.data.delete_range
        @test dr.start.line == 1
        @test dr.start.character == 0
        @test dr.var"end".line == 2
        @test dr.var"end".character == 0
    end

    # Macro-generated labels are not user-facing unused labels.
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @generated_label
            return 1
        end
        """)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test isempty(ds)
    end

    # referenced label — no diagnostic
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @label loop
            @goto loop
        end
        """)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test isempty(ds)
    end

    # mix — only the unreferenced one is reported
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @label used
            @goto used
            @label spare
        end
        """)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test length(ds) == 1
        @test only(ds).message == "Unused label `spare`"
    end

    # `@goto` cannot cross lambda boundaries — outer label is unused even
    # though an inner closure references the same name
    let diagnostics = get_lowering_diagnostics("""
        function f()
            @label outer
            g = () -> @goto outer
            g()
        end
        """)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test length(ds) == 1
        @test only(ds).message == "Unused label `outer`"
    end

    # Regression: when an unused `@label` is nested inside another
    # macrocall (e.g. `@testset`), the auto-fix delete range must cover
    # only the `@label name` line — not the entire enclosing macrocall.
    let diagnostics = get_lowering_diagnostics("""
        @testset "outer" begin
            @label spare
            return 1
        end
        """; context_module=Test)
        ds = filter(d -> d.code == JETLSCore.CONTROL_UNUSED_LABEL_CODE, diagnostics)
        @test length(ds) == 1
        d = only(ds)
        @test d.message == "Unused label `spare`"
        @test d.data isa JETLSCore.DeleteRangeData
        dr = d.data.delete_range
        # Line-absorbing delete range over `@label spare` (line 2,
        # 0-indexed = 1) up to the start of line 3.
        @test dr.start.line == 1
        @test dr.start.character == 0
        @test dr.var"end".line == 2
        @test dr.var"end".character == 0
    end
end

const ORPHANED_DOCSTRING_TEST_URI = filepath2uri(@__FILE__)

function get_orphaned_docstring_diagnostics(text::AbstractString; check_toplevel::Bool = true)
    fi = JETLSCore.FileInfo(#=version=#0, text, @__FILE__)
    return JETLSCore.analyze_orphaned_docstrings!(LSP.Diagnostic[], ORPHANED_DOCSTRING_TEST_URI,
        fi, JETLSCore.build_syntax_tree(fi); check_toplevel)
end

orphaned_docstring_message(reason::AbstractString) =
    "Docstring is not attached to any definition: $reason"

@testset HierarchicalTestSet "orphaned docstring detection" begin
    @testset "separated from the definition" begin
        let (text, positions) = JETLSCore.get_text_and_positions("""
                const x = 1
                │\"\"\"
                    foo()
                \"\"\"│

                foo() = 1
                """)
            diagnostics = get_orphaned_docstring_diagnostics(text)
            @test length(diagnostics) == 1
            d = only(diagnostics)
            @test d.code == JETLSCore.DOCSTRING_ORPHANED_CODE
            @test d.severity == LSP.DiagnosticSeverity.Information
            @test d.message == orphaned_docstring_message(
                "the documented expression must start on the next line")
            @test d.range.start == positions[1]
            @test d.range.var"end" == positions[2]
            @test d.data isa JETLSCore.OrphanedDocstringData
        end

        # comments in between make the intended target unclear
        let diagnostics = get_orphaned_docstring_diagnostics("""
                const x = 1
                "doc"
                # comment
                foo() = 1
                """)
            @test length(diagnostics) == 1
            @test isnothing(only(diagnostics).data)
        end

        # a string opening a file or module is usually a header for the whole file
        let diagnostics = get_orphaned_docstring_diagnostics("""
                "file header"

                foo() = 1
                module M
                "module header"

                bar() = 1
                end
                """)
            @test length(diagnostics) == 2
            @test all(d -> isnothing(d.data), diagnostics)
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                begin
                    "doc"

                    foo() = 1
                end
                """)
            @test length(diagnostics) == 1
            @test only(diagnostics).data isa JETLSCore.OrphanedDocstringData
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                "doc"; foo() = 1
                """)
            @test length(diagnostics) == 1
        end

        # nothing to attach the docstring to
        let diagnostics = get_orphaned_docstring_diagnostics("""
                const x = 1
                "doc"

                using Foo
                """)
            @test length(diagnostics) == 1
            @test isnothing(only(diagnostics).data)
        end
    end

    @testset "blocks requiring `@doc`" begin
        let diagnostics = get_orphaned_docstring_diagnostics("""
                if cond
                    "doc"
                    foo() = 1
                else
                    "doc"
                    bar() = 1
                end
                """)
            @test length(diagnostics) == 2
            @test all(diagnostics) do d
                d.message == orphaned_docstring_message(
                    "docstrings in this block are recognized only with `@doc`") &&
                d.data isa JETLSCore.OrphanedDocstringData
            end
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                @static if Sys.iswindows()
                    "doc"
                    foo() = 1
                end
                Base.@static if Sys.iswindows()
                    "doc"
                    bar() = 1
                end
                """)
            @test length(diagnostics) == 2
            @test all(d -> d.data isa JETLSCore.OrphanedDocstringData, diagnostics)
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                const x = 1
                raw\"\"\"
                    foo()
                \"\"\"
                foo() = 1
                """)
            @test length(diagnostics) == 1
            d = only(diagnostics)
            @test d.message == orphaned_docstring_message(
                "`raw` strings are recognized as docstrings only with `@doc`")
            @test d.data isa JETLSCore.OrphanedDocstringData
        end
    end

    @testset "local scope" begin
        let diagnostics = get_orphaned_docstring_diagnostics("""
                function foo(x)
                    "doc"
                    x + 1
                end
                let
                    "doc"
                    bar() = 1
                end
                for i = 1:3
                    "doc"
                    println(i)
                end
                @inline function baz()
                    "doc"
                    nothing
                end
                """)
            @test length(diagnostics) == 4
            @test all(diagnostics) do d
                d.message == orphaned_docstring_message(
                    "docstrings are not recognized in local scope") &&
                isnothing(d.data)
            end
        end
    end

    @testset "struct fields" begin
        # field docstrings are attached across blank lines and comments
        let diagnostics = get_orphaned_docstring_diagnostics("""
                "Foo"
                struct Foo
                    "doc"

                    x::Int
                    "doc"
                    y::Int
                    "doc" # comment
                    z::Int
                    "doc"
                    # comment
                    w::Int
                    "doc"
                    # comment

                    v::Int
                    "trailing"
                end
                """)
            d = only(diagnostics)
            @test d.range.start.line == 16
            @test d.message == orphaned_docstring_message("no expression follows it")
            @test isnothing(d.data)
        end
    end

    @testset "fields of undocumented structs" begin
        let (text, positions) = JETLSCore.get_text_and_positions("""
                struct │Foo│{T} <: Bar
                    │"doc of x"│
                    x::T
                    y::Int
                    │"doc of z"│ # comment
                    const z::Int
                    │"doc of w"│
                    # comment

                    w::Int
                    "doc of the constructor"
                    Foo(x) = new(x)
                end
                """)
            diagnostics = get_orphaned_docstring_diagnostics(text)
            d = only(diagnostics)
            @test d.code == JETLSCore.DOCSTRING_ORPHANED_CODE
            @test d.severity == LSP.DiagnosticSeverity.Information
            @test d.message == "Field docstrings of `Foo` are discarded because `Foo` has no docstring"
            @test d.range == LSP.Range(; start = positions[1], var"end" = positions[2])
            @test isnothing(d.data)
            related = d.relatedInformation
            @test length(related) == 3
            @test related[1].location.uri == ORPHANED_DOCSTRING_TEST_URI
            @test related[1].location.range == LSP.Range(; start = positions[3], var"end" = positions[4])
            @test related[1].message == "Discarded docstring of field `x`"
            @test related[2].location.range == LSP.Range(; start = positions[5], var"end" = positions[6])
            @test related[2].message == "Discarded docstring of field `z`"
            @test related[3].location.range == LSP.Range(; start = positions[7], var"end" = positions[8])
            @test related[3].message == "Discarded docstring of field `w`"
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                mutable struct Foo
                    "doc of x"
                    @atomic x::Int
                    "doc of y"
                    Base.@atomic y::Int
                    "doc of z"
                    const @atomic z::Int
                end
                """)
            d = only(diagnostics)
            @test [r.message for r in d.relatedInformation] == [
                "Discarded docstring of field `x`",
                "Discarded docstring of field `y`",
                "Discarded docstring of field `z`"]
        end

        # `@kwdef` keeps field docstrings only for documented structs
        let diagnostics = get_orphaned_docstring_diagnostics("""
                Base.@kwdef struct Foo
                    "doc"
                    x::Int = 1
                end
                @static if Sys.iswindows()
                    struct Bar
                        "doc"
                        x::Int
                    end
                end
                """)
            @test length(diagnostics) == 2
            @test all(d -> startswith(d.message, "Field docstrings of "), diagnostics)
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                @Base.kwdef struct Foo
                    "doc"
                    x::Int = 1
                end
                """)
            @test length(diagnostics) == 1
            @test startswith(only(diagnostics).message, "Field docstrings of ")
        end

        let diagnostics = get_orphaned_docstring_diagnostics("""
                "Foo"
                struct Foo
                    "doc"
                    x::Int
                end
                @doc "Bar"
                Base.@kwdef struct Bar
                    "doc"
                    x::Int = 1
                end
                "Baz"
                @kwdef mutable struct Baz
                    "doc"
                    const x::Int = 1
                end
                struct Qux
                    x::Int
                end
                """)
            @test isempty(diagnostics)
        end

        # other macros may handle field docstrings themselves
        let diagnostics = get_orphaned_docstring_diagnostics("""
                @with_kw struct Foo
                    "doc"
                    x::Int = 1
                end
                """)
            @test isempty(diagnostics)
        end
    end

    @testset "module body" begin
        let diagnostics = get_orphaned_docstring_diagnostics("""
                module M
                foo() = 1
                "trailing"
                end
                """)
            @test length(diagnostics) == 1
            @test only(diagnostics).message == orphaned_docstring_message("no expression follows it")
        end
    end

    @testset "not reported" begin
        # attached docstrings
        let diagnostics = get_orphaned_docstring_diagnostics("""
                "doc"
                module M
                "doc"
                foo() = 1
                @doc "doc"
                bar() = 1
                @doc raw"doc"
                baz() = 1
                begin
                    "doc"
                    qux() = 1
                end
                end
                """)
            @test isempty(diagnostics)
        end

        # strings whose value is used
        let diagnostics = get_orphaned_docstring_diagnostics("""
                function foo(x)
                    "returned"
                end
                y = if cond
                    "a"
                else
                    "b"
                end
                """)
            @test isempty(diagnostics)
        end

        # macros may give meanings to strings in `begin` blocks
        let diagnostics = get_orphaned_docstring_diagnostics("""
                @add_arg_table! s begin
                    "--opt"
                        help = "an option"
                end
                ex = quote
                    "doc"
                    foo() = 1
                end
                """)
            @test isempty(diagnostics)
        end

        # string macros may have side effects
        let diagnostics = get_orphaned_docstring_diagnostics("""
                py\"\"\"
                import numpy
                \"\"\"
                md"text"
                foo() = 1
                """)
            @test isempty(diagnostics)
        end
    end

    @testset "check_toplevel" begin
        let text = """
                "displayed"

                if cond
                    "doc"
                    foo() = 1
                end
                """
            @test length(get_orphaned_docstring_diagnostics(text)) == 2
            diagnostics = get_orphaned_docstring_diagnostics(text; check_toplevel = false)
            @test length(diagnostics) == 1
            @test only(diagnostics).range.start.line == 3
        end
    end
end

end # module test_lowering_diagnostics
