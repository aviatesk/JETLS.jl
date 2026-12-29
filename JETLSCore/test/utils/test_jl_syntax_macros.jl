module test_jl_syntax_macros

using Test
using JETLSCore: BS, JETLSCore, JL, JS

include("../jsjl-utils.jl")

module lowering_module
macro lazy_wrapper(idx)
    return :(let idx = $(esc(idx))
        lazy"idx=$idx"
    end)
end
macro cmd_wrapper(arg)
    return :(let arg = $(esc(arg))
        `echo $arg`
    end)
end
macro expect_symbol(x)
    x isa Symbol || error("expected a symbol: $x")
    return esc(x)
end
end

baremodule something_hygiene_module
using Base: @something
isnothing(_) = true
something(_) = :shadowed
end

module scoped_values_module
using Base.ScopedValues
const sv1 = ScopedValue(1)
const sv2 = ScopedValue(:a)
end

module atomic_macro_alias_module
import Base: @atomic as @at
macro atomic(_)
    return nothing
end
end

function jlexpand(
        context_module::Module, code::AbstractString; recursive::Bool = true
    )
    st0 = jlparse(code; rule=:statement)
    world = Base.get_world_counter()
    st0 = JL.rebase_layers(st0, context_module)
    return JL.expand_forms_1(st0, world, recursive)
end
jlexpand(code::AbstractString; kwargs...) = jlexpand(lowering_module, code; kwargs...)

function jlresolve(context_module::Module, code::AbstractString; world::UInt=Base.get_world_counter())
    st0 = jlparse(code; rule=:statement)
    return JETLSCore.jl_lower_for_scope_resolution(context_module, world, st0;
        recover_from_macro_errors=false, convert_closures=true)
end
jlresolve(code::AbstractString) = jlresolve(lowering_module, code)

# `JL.eval` evaluates thunks with `jl_eval_thunk`, which older Julia runtimes don't provide
function jleval(context_module::Module, code::AbstractString)
    st5 = JL.lower(context_module, jlparse(code; rule=:statement))
    return Core.eval(context_module, JL.to_lowered_expr(st5))
end
jleval(code::AbstractString) = jleval(lowering_module, code)

children_heads(st::SyntaxTree) = Symbol[JS.head(c) for c in JS.children(st)]

function has_qualified_name(
        st::SyntaxTree, qualifier::Symbol, name::AbstractString
    )
    found = Ref(false)
    JETLSCore.traverse(st) do node::SyntaxTree
        if (JS.head(node) === qualifier && JS.numchildren(node) == 1 &&
            JETLSCore.get_name_val(node[1]) == name)
            found[] = true
        end
        return nothing
    end
    return found[]
end

# Look up the first binding matching `kind`/`name` in the resolved scope and
# verify its last provenance entry's sourcetext is `name` — i.e. the user-
# written identifier survived macro expansion with its byte range intact, so
# downstream LSP analyses (`is_from_user_ast` etc.) can recognize it as
# user code. Used by every macro stub's "binding resolution preserves
# provenance" testset.
function assert_binding_provenance(
        res, kind::Symbol, name::AbstractString;
        world::UInt = Base.get_world_counter()
    )
    binding_occurrences = JETLSCore.compute_binding_occurrences(
        res.ctx3, res.st3, res.st0, world; include_global_bindings=true)
    binfo = nothing
    for (b, _) in binding_occurrences
        if b.kind === kind && b.name == name
            binfo = b
            break
        end
    end
    @test binfo !== nothing
    binfo === nothing && return nothing
    provs = BS.flattened_provenance(JL.binding_ex(res.ctx3, binfo.id))
    @test JS.sourcetext(last(provs)) == name
    return (binfo, provs)
end

function source_range(code::AbstractString, text::AbstractString)
    range = findfirst(text, code)
    @test range !== nothing
    return @something range error("`$text` is not found in source")
end

function assert_binding_provenance_range(
        res, kind::Symbol, name::AbstractString,
        byte_range::AbstractUnitRange{<:Integer}
    )
    ret = assert_binding_provenance(res, kind, name)
    ret === nothing && return nothing
    _, provs = ret
    @test JS.byte_range(last(provs)) == byte_range
    return ret
end

# Negative counterpart of `assert_binding_provenance`: verifies that no
# binding of the given kind/name exists. Used for identifiers that the macro
# stub intentionally drops (e.g. kwarg keys in logging macros, which are
# metadata symbols and not user references).
function assert_no_binding(
        res, kind::Symbol, name::AbstractString;
        world::UInt = Base.get_world_counter()
    )
    binding_occurrences = JETLSCore.compute_binding_occurrences(
        res.ctx3, res.st3, res.st0, world; include_global_bindings=true)
    found = any(binding_occurrences) do (b, _)
        b.kind === kind && b.name == name
    end
    @test !found
end

# Run `f()` (typically a macro-expand call) with `MACRO_DIAGNOSTIC_SINK` bound to
# a fresh vector, then return that vector so tests can inspect the collected
# `MacroDiagnostic` entries.
function collect_macro_diagnostics(f)
    sink = JETLSCore.MacroDiagnostic[]
    Base.ScopedValues.@with JETLSCore.MACRO_DIAGNOSTIC_SINK => sink f()
    return sink
end

@testset "@kwdef" begin
    @testset "macro expansion" begin
        # parametric with defaults
        let st1 = jlexpand("""
                @kwdef struct A{T <: Real}
                    a::T = 1.0
                    b::Int
                end
                """)
            @test JS.head(st1) === :block
            ks = children_heads(st1)
            @test count(==(:struct), ks) == 1
            # parametric: 2 constructors (S(...) and S{T}(...) where {T})
            @test count(==(:function), ks) == 2

            # struct fields should have defaults stripped
            st_struct = st1[findfirst(==(:struct), ks)]
            body = st_struct[3]
            for field in JS.children(body)
                @test JS.head(field) !== :(=)
            end
        end

        # non-parametric with defaults
        let st1 = jlexpand("""
                @kwdef struct A
                    a::Float64 = 1.0
                end
                """)
            @test JS.head(st1) === :block
            ks = children_heads(st1)
            @test count(==(:struct), ks) == 1
            # non-parametric: only 1 constructor
            @test count(==(:function), ks) == 1
        end

        # no defaults: keyword constructor is still generated
        let st1 = jlexpand("""
                @kwdef struct A
                    a::Int
                end
                """)
            @test JS.head(st1) === :block
            ks = children_heads(st1)
            @test count(==(:struct), ks) == 1
            @test count(==(:function), ks) == 1
        end

        # non-parametric with subtype declaration
        let st1 = jlexpand("""
                @kwdef mutable struct A <: Base.AbstractLock
                    a::Int = 10
                end
                """)
            @test JS.head(st1) === :block
            ks = children_heads(st1)
            @test count(==(:struct), ks) == 1
            @test count(==(:function), ks) == 1
        end

        # parametric with subtype declaration
        let st1 = jlexpand("""
                @kwdef struct A{T <: Real} <: Number
                    a::T = 1.0
                end
                """)
            @test JS.head(st1) === :block
            ks = children_heads(st1)
            @test count(==(:struct), ks) == 1
            @test count(==(:function), ks) == 2
        end

        # mutable struct with const field default
        let st1 = jlexpand("""
                @kwdef mutable struct A{T <: Real}
                    const a::T = 1.0
                    b::Int
                end
                """)
            @test JS.head(st1) === :block
            ks = children_heads(st1)
            @test count(==(:struct), ks) == 1
            @test count(==(:function), ks) == 2

            st_struct = st1[findfirst(==(:struct), ks)]
            body = st_struct[3]
            # `const a::T` should remain, but no `=`
            has_const = false
            for field in JS.children(body)
                @test JS.head(field) !== :(=)
                if JS.head(field) === :const
                    has_const = true
                end
            end
            @test has_const
        end
    end

    @testset "full lowering succeeds" begin
        for code in [
            "@kwdef struct A{T <: Real}\n    a::T = 1.0\nend\n",
            "@kwdef struct A\n    a::Float64 = 1.0\nend\n",
            "@kwdef mutable struct A{T}\n    const a::T = 1.0\n    b::Int\nend\n",
            "@kwdef struct A\n    a::Int\nend\n",
            "@kwdef mutable struct A <: Base.AbstractLock\n    a::Int = 10\nend\n",
            "@kwdef struct A{T <: Real} <: Number\n    a::T = 1.0\nend\n",
        ]
            @test jlresolve(code) isa NamedTuple
        end
    end

    @testset "binding resolution" begin
        world = Base.get_world_counter()
        for code in [
            "@kwdef struct MyStruct{T <: Real}\n    a::T = 1.0\nend\n",
            "@kwdef struct MyStruct\n    a::Float64 = 1.0\nend\n",
            "@kwdef mutable struct MyStruct{T}\n    const a::T = 1.0\n    b::Int\nend\n",
            "@kwdef struct MyStruct\n    a::Int\nend\n",
            "@kwdef mutable struct MyStruct <: Base.AbstractLock\n    a::Int = 10\nend\n",
            "@kwdef struct MyStruct{T <: Real} <: Number\n    a::T = 1.0\nend\n",
        ]
            st0 = jlparse(code)
            offset = findfirst("MyStruct", code).start
            result = JETLSCore.select_target_binding(st0, offset, lowering_module, world)
            @test result !== nothing
            binfo = JL.get_binding(result.ctx3, result.binding)
            @test binfo.name == "MyStruct"
            @test binfo.kind === :global
        end
    end

    @testset "short-form inner constructors (aviatesk/JETLS.jl#1158)" begin
        for code in [
            "@kwdef struct A\n    x::Int = 1\n    A(y) = new(y)\nend\n",
            "@kwdef struct A\n    x::Int\n    A(y...) = new(y...)\nend\n",
            "@kwdef struct A{T}\n    x::T = 1\n    A{T}(y) where T = new{T}(y)\nend\n",
        ]
            res = jlresolve(code)
            assert_binding_provenance(res, :argument, "y")
            assert_no_binding(res, :global, "y")
        end

        let res = jlresolve("""
                @kwdef struct A
                    x::Int = 1
                    A(y) = new(undefined_name)
                end
                """)
            assert_binding_provenance(res, :global, "undefined_name")
        end

        @static if VERSION >= v"1.14-"
            jleval("""
                @kwdef struct KwdefShortFormConstructor
                    x::Int = 1
                    KwdefShortFormConstructor(y) = new(2y)
                end
                """)
            let T = @invokelatest lowering_module.KwdefShortFormConstructor
                @test (@invokelatest T(3)).x == 6
                @test (@invokelatest T()).x == 2
            end
        end
    end

    @testset "`@atomic` fields" begin
        let res = jlresolve("""
                @kwdef mutable struct A
                    @atomic x::Int
                    y::Int = x + 1
                end
                """)
            assert_no_binding(res, :global, "x")
        end

        # Recognized by the binding of the macro, not by its name
        let res = jlresolve(atomic_macro_alias_module, """
                @kwdef mutable struct A
                    @atomic x::Int
                    @at y::Int
                    z::Int = x + y
                end
                """)
            assert_binding_provenance(res, :global, "x")
            assert_no_binding(res, :global, "y")
        end

        @static if VERSION >= v"1.14-"
            jleval("""
                @kwdef mutable struct KwdefAtomicFields
                    @atomic a::Int
                    (@atomic b::Int) = 2
                    Base.@atomic c
                    d::Int = 4
                end
                """)
            let T = @invokelatest lowering_module.KwdefAtomicFields
                @test all(i -> Base.isfieldatomic(T, i), 1:3)
                x = T(; a = 1, c = 3)
                @test ((@atomic x.a), (@atomic x.b), (@atomic x.c), x.d) == (1, 2, 3, 4)
            end
        end
    end
end

@testset "@NamedTuple" begin
    @testset "macro expansion" begin
        for code in ("@NamedTuple{a::Int, b}", "@NamedTuple begin\n    a::Int\n    b\nend")
            let st1 = jlexpand(code)
                @test JS.head(st1) === :curly
                @test has_qualified_name(st1, :core, "NamedTuple")
                @test has_qualified_name(st1, :core, "Tuple")
                @test has_qualified_name(st1, :core, "Any")
            end
        end
    end

    @testset "validation" begin
        for (code, msg) in (
                ("@NamedTuple", "`@NamedTuple` expects exactly one argument"),
                ("@NamedTuple a b", "`@NamedTuple` expects exactly one argument"),
                ("@NamedTuple (a::Int, b)", "`@NamedTuple` expects `{...}` or `begin ... end`"),
                ("@NamedTuple{a.b::Int}", "must contain a sequence of `name` or `name::type` expressions"),
                ("@NamedTuple{a::Int = 1}", "must contain a sequence of `name` or `name::type` expressions"),
                ("@NamedTuple{a::Int, a}", "duplicate field name `a`"),
            )
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin(msg, d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = jlresolve("f(x::@NamedTuple{a::Foo, b::Vector{Bar}}) = x")
            assert_binding_provenance(res, :global, "Foo")
            assert_binding_provenance(res, :global, "Bar")
            assert_no_binding(res, :global, "a")
            assert_no_binding(res, :global, "b")
        end
        let res = jlresolve("const T = @NamedTuple begin\n    a::Foo\n    b\nend")
            assert_binding_provenance(res, :global, "Foo")
            assert_no_binding(res, :global, "a")
            assert_no_binding(res, :global, "b")
        end
        let res = jlresolve("f(x::@NamedTuple{a::T}) where T = x")
            assert_binding_provenance(res, :static_parameter, "T")
            assert_no_binding(res, :global, "T")
        end
    end

    @testset "runtime semantics" begin
        @test jleval("@NamedTuple{a::Int, b}") === @NamedTuple{a::Int, b}
        @test jleval("@NamedTuple begin\n    a::Int\n    b::Vector{Float64}\nend") ===
            @NamedTuple{a::Int, b::Vector{Float64}}
        @test jleval("@NamedTuple{}") === @NamedTuple{}
        # Malformed and duplicate fields are dropped
        @test jleval("@NamedTuple{a::Int, a, b.c, d::String}") === @NamedTuple{a::Int, d::String}

        @testset "generated helper hygiene" begin
            @test jleval("""
                let NamedTuple = 1, Tuple = 2, Any = 3
                    @NamedTuple{a::Int, b}
                end
                """) === @NamedTuple{a::Int, b}
        end
    end
end

@testset "@Kwargs" begin
    @testset "macro expansion" begin
        let st1 = jlexpand("@Kwargs{a::Int, b}")
            @test JS.head(st1) === :let
            @test has_qualified_name(st1, :top, "Pairs")
            @test has_qualified_name(st1, :core, "NamedTuple")
        end
    end

    @testset "validation" begin
        for (code, msg) in (
                ("@Kwargs", "`@Kwargs` expects exactly one argument"),
                ("@Kwargs (a::Int, b)", "`@Kwargs` expects `{...}` or `begin ... end`"),
                ("@Kwargs{a.b::Int}", "`@Kwargs` must contain a sequence of `name` or `name::type` expressions"),
                ("@Kwargs{a::Int, a}", "`@Kwargs`: duplicate field name `a`"),
            )
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin(msg, d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = jlresolve("const T = @Kwargs{a::Foo, b}")
            assert_binding_provenance(res, :global, "Foo")
            assert_no_binding(res, :global, "a")
            assert_no_binding(res, :global, "b")
            assert_no_binding(res, :global, "NT")
        end
        let res = jlresolve("f(x::@Kwargs{a::T}) where T = x")
            assert_binding_provenance(res, :static_parameter, "T")
            assert_no_binding(res, :global, "T")
        end
    end

    @testset "runtime semantics" begin
        @test jleval("@Kwargs{init::Int}") === @Kwargs{init::Int}
        @test jleval("@Kwargs begin\n    a::Int\n    b\nend") === @Kwargs{a::Int, b}
        @test jleval("@Kwargs{}") === @Kwargs{}

        @testset "generated helper hygiene" begin
            @test jleval("""
                let NT = Int, keytype = 1, eltype = 2, Pairs = 3, Nothing = 4
                    @Kwargs{a::NT}
                end
                """) === @Kwargs{a::Int}
        end
    end
end

@testset "@lock" begin
    @testset "macro expansion" begin
        let st1 = jlexpand("@lock lk begin x = 1; x end")
            @test JS.head(st1) === :block
            @test JS.numchildren(st1) == 2
            @test JS.sourcetext(st1[1]) == "lk"
            @test JS.head(st1[2]) === :let
        end
    end

    @testset "validation" begin
        for code in ("@lock", "@lock lk", "@lock lk body extra")
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("`@lock` expects exactly two arguments", d.msg)
            end
        end
    end

    @testset "scope isolation + provenance" begin
        let res = jlresolve("""
                function f()
                    @lock lk begin
                        guarded = 1
                        guarded
                    end
                    guarded
                end
                """)
            assert_binding_provenance(res, :global, "lk")
            assert_binding_provenance(res, :local, "guarded")
            assert_binding_provenance(res, :global, "guarded")
        end

        let res = jlresolve("""
                function f()
                    @lock (lk = 1) begin
                        guarded = 1
                    end
                    lk
                end
                """)
            assert_binding_provenance(res, :local, "lk")
            assert_no_binding(res, :global, "lk")
        end
    end
end

@testset "@with" begin
    @testset "macro expansion" begin
        let st1 = jlexpand(scoped_values_module, "@with sv1 => 2 sv2 => :b f(x)")
            @test JS.head(st1) === :tryfinally
            @test JS.sourcetext(st1[1]) == "f(x)"
            scope = st1[3]
            @test JS.head(scope) === :call
            @test JS.numchildren(scope) == 4
            @test JS.sourcetext(scope[3][2]) == "sv1"
            @test JS.sourcetext(scope[4][2]) == "sv2"
        end
    end

    @testset "validation" begin
        let diags = collect_macro_diagnostics() do
                jlexpand(scoped_values_module, "@with")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("`@with` expects at least one argument", d.msg)
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = jlresolve(scoped_values_module, """
                function f(xxx)
                    @with sv1 => xxx begin
                        yyy = sv1[]
                    end
                    yyy, zzz
                end
                """)
            assert_binding_provenance(res, :global, "sv1")
            assert_binding_provenance(res, :argument, "xxx")
            assert_binding_provenance(res, :local, "yyy")
            assert_no_binding(res, :global, "yyy")
            assert_binding_provenance(res, :global, "zzz")
        end
    end

    @testset "runtime semantics" begin
        @test jleval(scoped_values_module, "@with sv1 => 2 sv1[]") === 2
        @test jleval(scoped_values_module, "@with sv1 => 2 sv2 => :b (sv1[], sv2[])") === (2, :b)
        @test jleval(scoped_values_module, """
            let ps = (sv1 => 3, sv2 => :c)
                @with ps... (sv1[], sv2[])
            end
            """) === (3, :c)
        @test jleval(scoped_values_module, """
            let r = @with sv1 => 4 sv1[]
                (r, sv1[])
            end
            """) === (4, 1)
        @test jleval(scoped_values_module, "@with sv1 => 10 @with sv1 => sv1[] + 1 sv1[]") === 11
        @test jleval(scoped_values_module, """
            let
                @with sv1 => 5 begin
                    y = sv1[]
                end
                y
            end
            """) === 5
        @test jleval(scoped_values_module, "@with sv1 => 6") === (scoped_values_module.sv1 => 6)

        @testset "generated helper hygiene" begin
            @test jleval(scoped_values_module, """
                let Scope = nothing, ScopedValues = nothing
                    @with sv1 => 7 sv1[]
                end
                """) === 7
        end
    end
end

@testset "Threads.@spawn" begin
    @testset "macro expansion" begin
        # Single-argument form: emits `_unscheduled_task(block(body))`.
        let st1 = jlexpand("Threads.@spawn sin(xxx)")
            @test JS.head(st1) === :call
            @test JS.numchildren(st1) == 2
            @test JS.head(st1[2]) === :block
            body = st1[2][1]
            @test JS.head(body) === :call
            @test JS.sourcetext(body[1]) == "sin"
            @test JS.sourcetext(body[2]) == "xxx"
        end

        # Two-argument form: emits `block(threadpool, _unscheduled_task(block(body)))`.
        let st1 = jlexpand("Threads.@spawn :default sin(xxx)")
            @test JS.head(st1) === :block
            @test JS.numchildren(st1) == 2
            @test JS.head(st1[1]) === :inert
            @test JS.head(st1[2]) === :call
        end

        # The result is an unscheduled `Task` that returns the value of the body.
        for code in ("Threads.@spawn 1 + 1", "Threads.@spawn :default 1 + 1")
            let t = jleval(code)
                @test t isa Task
                @test fetch(schedule(t)) == 2
            end
        end

        # `$x` in the body must be unwrapped: a surviving `:$` outside of a
        # quote context would fail later lowering passes.
        let st1 = jlexpand("Threads.@spawn sin(\$xxx)")
            body = st1[2][1]
            @test JS.head(body) === :call
            @test all(c -> JS.head(c) !== :$, JS.children(body))
            @test JS.sourcetext(body[2]) == "xxx"
        end

        # All allowed threadpool literals are accepted.
        for tp in (":interactive", ":default", ":samepool")
            @test jlexpand("Threads.@spawn $tp 1+1") isa SyntaxTree
        end

        # A bare identifier is accepted (e.g. `def = :default; @spawn def body`).
        @test jlexpand("Threads.@spawn pool 1+1") isa SyntaxTree
    end

    @testset "error cases" begin
        # Unsupported literal threadpool surfaces as an Error diagnostic via the
        # sink — Base defers this check to runtime, but we flag it statically.
        # Expansion still succeeds.
        let diags = collect_macro_diagnostics() do
                jlexpand("Threads.@spawn :foo 1+1")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("unsupported threadpool in `@spawn`: `:foo`", d.msg)
        end

        # Zero arguments and 3+ arguments both fall through to the variadic fallback
        # method: report via the sink and wrap the args (if any) in a block so they
        # still reach scope analysis.
        for code in ("Threads.@spawn", "Threads.@spawn :default :foo 1+1")
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("wrong number of arguments in `@spawn`", d.msg)
            end
        end

        # Anything other than `:default`/`:interactive`/`:samepool` literals or
        # a bare identifier is flagged via the sink (Error severity). Expansion
        # still completes so the body reaches scope analysis.
        for code in (
                "Threads.@spawn 42 body",          # numeric literal
                "Threads.@spawn 1.0 body",         # float literal
                "Threads.@spawn \"default\" body", # string literal
                "Threads.@spawn true body",        # bool literal
                "Threads.@spawn 'a' body",         # char literal
                "Threads.@spawn f() body",         # call expression
                "Threads.@spawn M.pool body",      # qualified access
                "Threads.@spawn :(foo()) body",    # quoted non-symbol expression
            )
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("threadpool argument in `@spawn` must be", d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        # The whole point of the new-style stub: identifiers inside the
        # expansion must keep accurate byte ranges so that downstream LSP
        # analyses (notably `binding/undef/global`) can accept them via
        # `is_from_user_ast`. With the old-style macro the inner `xxx` ends up
        # with a `0:0` byte range and gets filtered out.
        let res = jlresolve("spawnfunc() = Threads.@spawn :default sin(xxx)")
            assert_binding_provenance(res, :global, "xxx")
        end
    end
end

@testset "@something" begin
    @testset "macro expansion" begin
        let st1 = jlexpand("@something 1")
            @test has_qualified_name(st1, :top, "something")
            @test has_qualified_name(st1, :top, "isnothing")
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = jlresolve("somefunc(xxx) = @something(xxx, yyy)")
            assert_binding_provenance(res, :argument, "xxx")
            assert_binding_provenance(res, :global, "yyy")
        end
    end

    @testset "runtime semantics" begin
        # Drive the new-style macro definition end-to-end via `JL.eval` and check the
        # results match `Base.@something`'s contract: returns the first non-`nothing`
        # argument (unwrapped from `Some` if present), short-circuits later arguments,
        # and throws when every argument is `nothing` (or no arguments are supplied).

        # Returns the first non-`nothing` argument
        @test jleval("@something 1") === 1
        @test jleval("@something \"abc\"") === "abc"
        @test jleval("@something nothing 2") === 2
        @test jleval("@something nothing nothing 3") === 3

        # `Some`-wrapped value is unwrapped; `Some(nothing)` returns `nothing` (the canonical "explicit `nothing`" sentinel)
        @test jleval("@something Some(42)") === 42
        @test jleval("@something nothing Some(7)") === 7
        @test jleval("@something Some(nothing)") === nothing

        @testset "generated helper hygiene" begin
            @test Base.include_string(something_hygiene_module, "@something 1") === 1
            @test jleval(something_hygiene_module, "@something 1") === 1
            @test jleval("""
                let something = typeof, isnothing = isone
                    @something 1
                end
                """) === 1
            @test jleval("""
                let val_1 = 99
                    @something(nothing, val_1, :fallback)
                end
                """) === 99
        end

        # All-`nothing` (and the zero-argument form) throws
        @test_throws ArgumentError jleval("@something nothing")
        @test_throws ArgumentError jleval("@something nothing nothing")
        @test_throws ArgumentError jleval("@something")

        # Short-circuit: later arguments are not evaluated once an earlier one produces a non-`nothing` value.
        @test jleval("""let counter = Ref(false)
            r = @something 42 (counter[] = true; 99)
            (r, counter[])
        end""") === (42, false)
        @test jleval("""let counter = Ref(false)
            r = @something nothing (counter[] = true; 99)
            (r, counter[])
        end""") === (99, true)
    end
end

@testset "@lazy_str" begin
    @testset "macro expansion" begin
        let st1 = jlexpand("lazy\"abc\"")
            @test has_qualified_name(st1, :top, "LazyString")
        end
    end

    @testset "validation" begin
        let diags = collect_macro_diagnostics() do
                jlexpand("lazy\"\$\"")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("`@lazy_str`", d.msg)
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("lazy\"value \$(xxx +)\"")
            end
            @test occursin("unexpected `)`", only(diags).msg)
        end
        @test collect_macro_diagnostics() do
            jlresolve(lowering_module, "f(idx) = @lazy_wrapper idx")
        end |> isempty
    end

    @testset "binding resolution preserves provenance" begin
        let code = "lazyfunc() = lazy\"value \$(xxx) \$(yyy + 1)\""
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "xxx", source_range(code, "xxx"))
            assert_binding_provenance_range(res, :global, "yyy", source_range(code, "yyy"))
        end
        let code = "lazyfunc() = lazy\"\\\"\$key\""
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "key", source_range(code, "key"))
        end
        for code in (
                "lazyfunc() = lazy\"前置 \\\"\$key\"",
                "lazyfunc() = lazy\"\"\"前置 \$key\"\"\"",
                "lazyfunc() = lazy\"value\\\\\\\"\$key\"",
                # dedented by less than the indentation of the last line
                "lazyfunc() = lazy\"\"\"value\n    \$key\"\"\"",
                "lazyfunc() = lazy\"\"\"\n    value\n    \$key\"\"\"",
                "lazyfunc() = lazy\"\"\"\n    value\n  \$key\n      \"\"\"",
                "lazyfunc() = lazy\"\"\"\n\tvalue\n\t  \$key\n\t\"\"\"",
                "lazyfunc() = lazy\"\"\"\n    value\n\n      \$key\n    \"\"\"",
                "lazyfunc() = lazy\"\"\"\r\n    value\r\n    \$key\r\n    \"\"\"",
                # nested literals
                "lazyfunc() = lazy\"\"\"value \$(lazy\"nested \$key\")\"\"\"",
                "lazyfunc() = lazy\"value \$(`echo \$key`)\"",
            )
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "key", source_range(code, "key"))
        end
        let code = join((
                "lazyfunc() = lazy\"\"\"",
                "    This is",
                "        \$triple_key",
                "    \"\"\"",
            ), '\n')
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "triple_key", source_range(code, "triple_key"))
        end
        # The interpolations of a nested literal that is not written in the source as it is
        # parsed, and those in the string of an explicit `@lazy_str` call, are only located
        # by `strip_interpolated_literal`, or not at all
        for (code, literal) in (
                "lazyfunc() = lazy\"value \$(lazy\\\"nested \$key\\\")\"" => "\\\"nested \$key\\\"",
                "lazyfunc() = @lazy_str \"value \\\$key\"" => "\"value \\\$key\"",
            )
            res = jlresolve(code)
            binfos = filter(b -> b.kind === :global && b.name == "key", res.ctx3.bindings.info)
            @test length(binfos) == 1
            provs = BS.flattened_provenance(JL.binding_ex(res.ctx3, only(binfos).id))
            @test JS.byte_range(last(provs)) == source_range(code, literal)
        end
    end

    @testset "interpolations in old-style macro output" begin
        let code = "Base.@constprop :none lazyfunc(c) = lazy\"a \$(c.name) b\""
            st5 = JL.lower(lowering_module, jlparse(code; rule=:statement))
            @test_logs min_level=Base.CoreLogging.Warn JL.to_lowered_expr(st5)
        end
    end

    @testset "runtime semantics" begin
        let ls = jleval("lazy\"\"")
            @test ls isa LazyString
            @test String(ls) === ""
        end
        let ls = jleval("lazy\"abc\"")
            @test ls isa LazyString
            @test String(ls) === "abc"
        end
        let ls = jleval("""
                let LazyString = typeof
                    lazy\"abc\"
                end
                """)
            @test ls isa LazyString
            @test String(ls) === "abc"
        end
        let ls = jleval("lazy\"a \$(1 + 2)\"")
            @test ls isa LazyString
            @test String(ls) === "a 3"
        end
        let ls = jleval("let x = 4; lazy\"x=\$x\"; end")
            @test ls isa LazyString
            @test String(ls) === "x=4"
        end
        let ls = jleval(lowering_module, "let idx = 4; @lazy_wrapper idx; end")
            @test ls isa LazyString
            @test String(ls) === "idx=4"
        end
        # Macro calls in the interpolations are located in the source file
        let (file, line, ls) = jleval(
                "(@__FILE__, @__LINE__,\nlazy\"\$(@__FILE__) \$(@__LINE__)\")")
            @test String(ls) == "$file $(line + 1)"
        end
    end

    # `lazy"..."c` is only supported by some Julia versions
    @testset "flags" begin
        code = "let x = 1.23456789; lazy\"x = \$x\"c; end"
        native = try
            Core.eval(lowering_module, Meta.parse(code))
        catch
            nothing
        end
        if native === nothing
            diags = collect_macro_diagnostics() do
                jlexpand(code)
            end
            @test length(diags) == 1
        else
            diags = collect_macro_diagnostics() do
                @test String(jleval(code)) == String(native) == "x = 1.23457"
            end
            @test isempty(diags)
            let code = "lazyfunc() = lazy\"value \$key\"c"
                res = jlresolve(code)
                assert_binding_provenance_range(res, :global, "key", source_range(code, "key"))
            end
            diags = collect_macro_diagnostics() do
                jlexpand("lazy\"value\"d")
            end
            @test length(diags) == 1
            @test occursin("unknown lazy-string flag", only(diags).msg)
        end
    end
end

native_cmd(code::AbstractString) = Core.eval(lowering_module, Meta.parse(code))

same_cmd(a, b) = typeof(a) === typeof(b) && repr(a) == repr(b)

@testset "@cmd" begin
    @testset "macro expansion" begin
        let st1 = jlexpand("`echo hello`")
            @test has_qualified_name(st1, :top, "cmd_gen")
        end
    end

    @testset "validation" begin
        for code in (
                "`echo \$`",
                "`echo \$ xxx`",
                "`echo 'xxx`",
                "`echo \$(xxx`",
                "`echo xxx;yyy`",
            )
            diags = collect_macro_diagnostics() do
                jlexpand(code)
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("`@cmd`", d.msg)
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("`echo \$xxx;yyy`")
            end
            @test occursin("`echo \$xxx;yyy`", only(diags).msg)
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("`echo \$(xxx +)`")
            end
            @test occursin("unexpected `)`", only(diags).msg)
        end
        let code = "`echo \$(\\`echo 'xxx\\`)`"
            diags = collect_macro_diagnostics() do
                jlexpand(code)
            end
            @test JS.byte_range(only(diags).node) == source_range(code, "\\`echo 'xxx\\`")
        end
        # A cmd literal in the arguments of a macro call is left for the macro to expand
        let diags = collect_macro_diagnostics() do
                jlexpand("```echo \$(@static(false ? `xxx;yyy` : `zzz`))```")
            end
            @test !any(d -> d.severity == JETLSCore.LSP.DiagnosticSeverity.Error, diags)
        end
        let code = "cmdfunc() = `echo \$xxx \$(yyy) 'zzz`"
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "xxx", source_range(code, "xxx"))
            assert_binding_provenance_range(res, :global, "yyy", source_range(code, "yyy"))
        end
        @test collect_macro_diagnostics() do
            jlresolve(lowering_module, "f(arg) = @cmd_wrapper arg")
        end |> isempty
    end

    @testset "binding resolution preserves provenance" begin
        let code = "cmdfunc() = `echo \$xxx --flag=\$(yyy + 1) \"quoted \$zzz\"`"
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "xxx", source_range(code, "xxx"))
            assert_binding_provenance_range(res, :global, "yyy", source_range(code, "yyy"))
            assert_binding_provenance_range(res, :global, "zzz", source_range(code, "zzz"))
        end
        for code in (
                "cmdfunc() = `echo \\`\$key\\``",
                "cmdfunc() = `echo \\\\\\`\$key`",
                "cmdfunc() = `echo \\\\ \$key`",
                "cmdfunc() = `echo 前置 \$key`",
                "cmdfunc() = ```echo `前置` \\\\`\$key```",
                # dedented by the indentation of the last line
                "cmdfunc() = ```\n    echo\n        \$key\n    ```",
                "cmdfunc() = ```echo\n    \$key```",
                "cmdfunc() = ```\n    echo\n    \$key```",
                # dedented by less than the indentation of the last line
                "cmdfunc() = ```\n    echo\n  \$key\n      ```",
                "cmdfunc() = ```\n\techo\n\t  \$key\n\t```",
                "cmdfunc() = ```\n    echo\n\n      \$key\n    ```",
                "cmdfunc() = ```\r\n    echo\r\n    \$key\r\n    ```",
                # not dedented
                "cmdfunc() = ```\n    echo\n    \$key\n```",
                # nested literals
                "cmdfunc() = `echo \$(string(\"a \$key\"))`",
                "cmdfunc() = ```echo \$(read(`git log \$key`, String))```",
            )
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "key", source_range(code, "key"))
        end
        # A cmd literal in an interpolation is expanded by its own macro call, which only
        # locates the interpolations of a literal that is written in the source as it is
        # parsed. Those of the others are located by `strip_interpolated_literal` only.
        for (code, nested) in (
                "cmdfunc() = `echo \$(\\`echo \$key\\`)`" => "\\`echo \$key\\`",
                join((
                    "cmdfunc() = ```",
                    "    echo \$(read(`git log \\",
                    "        --format=\$key`, String))",
                    "    ```",
                ), '\n') => "`git log \\\n        --format=\$key`",
            )
            res = jlresolve(code)
            binfos = filter(b -> b.kind === :global && b.name == "key", res.ctx3.bindings.info)
            @test length(binfos) == 1
            provs = BS.flattened_provenance(JL.binding_ex(res.ctx3, only(binfos).id))
            @test JS.byte_range(last(provs)) == source_range(code, nested)
        end
        # The interpolations in the string of an explicit `@cmd` call are not located
        let code = "cmdfunc() = @cmd \"echo \\n \\\$key\""
            res = jlresolve(code)
            binfos = filter(b -> b.kind === :global && b.name == "key", res.ctx3.bindings.info)
            @test length(binfos) == 1
            provs = BS.flattened_provenance(JL.binding_ex(res.ctx3, only(binfos).id))
            @test JS.byte_range(last(provs)) == source_range(code, "\"echo \\n \\\$key\"")
        end
        let code = "cmdfunc() = `echo '\$xxx' \\\$yyy \"\\\$zzz\" \$www`"
            res = jlresolve(code)
            assert_no_binding(res, :global, "xxx")
            assert_no_binding(res, :global, "yyy")
            assert_no_binding(res, :global, "zzz")
            assert_binding_provenance_range(res, :global, "www", source_range(code, "www"))
        end
        # Base takes `\$var"xxx"` as the name `var` followed by a quoted string
        let code = "cmdfunc() = `echo \$var\"xxx\"`"
            res = jlresolve(code)
            assert_binding_provenance_range(res, :global, "var", source_range(code, "var"))
            assert_no_binding(res, :global, "xxx")
        end
    end

    @testset "interpolations in old-style macro output" begin
        code = "Base.@constprop :none cmdfunc(c) = `a \$(c.name) b`"
        st5 = JL.lower(lowering_module, jlparse(code; rule=:statement))
        @test_logs min_level=Base.CoreLogging.Warn JL.to_lowered_expr(st5)
    end

    @testset "runtime semantics" begin
        for code in (
                "``",
                "`echo hello`",
                "`  echo 'a b' \"c d\" e\\ f  `",
                """
                let x = "a b", xs = ["1", "2"]
                    `echo \$x \$xs pre\$(xs)post "q \$x \\\$x" '\$x' \\\$x`
                end
                """,
                """
                ```
                    echo `x`
                      \$(1 + 2)
                    ```
                """,
                "let var = 1; `echo \$var\"x\"`; end",
                "let cmd_gen = identity; `echo hello`; end",
                "let x = \"a b\"; `echo \$(\\`ls \$x\\`)`; end",
                "```echo \$(@static(false ? `xxx;yyy` : `zzz`))```",
                "```echo \$(:(`xxx`).head)```",
                """
                let x = "a b"
                    ```
                    echo \$(length(`ls \\
                        \$x`.exec))
                    ```
                end
                """,
            )
            @test same_cmd(jleval(code), native_cmd(code))
        end
        @test same_cmd(jleval(lowering_module, "let x = \"a b\"; @cmd_wrapper x; end"), `echo 'a b'`)

        # Macro calls in the interpolations are located in the source file
        let (file, line, cmd) = jleval("(@__FILE__, @__LINE__,\n`echo \$(@__FILE__) \$(@__LINE__)`)")
            @test cmd.exec == ["echo", file, string(line + 1)]
        end

        # Pipelines, redirections and `~` are only supported by some Julia versions
        for code in (
                "`echo a | sort`",
                "let file = \"out.txt\"; `echo a > \$file`; end",
                "let user = \"\"; `ls ~ ~\$user/dir`; end",
            )
            native = try; native_cmd(code); catch; nothing; end
            if native === nothing
                diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
            else
                @test same_cmd(jleval(code), native)
            end
        end
    end
end

@testset "@assert" begin
    @testset "macro expansion" begin
        # Bare condition: lowered to `cond ? nothing : throw(AssertionError(...))`
        # so the false branch terminates control flow.
        let st1 = jlexpand("@assert x == 1")
            @test JS.head(st1) === :if
        end

        # Condition + user message uses the message as the AssertionError arg.
        let st1 = jlexpand("@assert x == 1 \"failed\"")
            @test JS.head(st1) === :if
            @test has_qualified_name(st1, :core, "throw")
            @test has_qualified_name(st1, :core, "AssertionError")
        end

        # Base silently ignores extra trailing message arguments; extras are
        # piled into a leading block so they remain visible to the resolver.
        let st1 = jlexpand("@assert x == 1 \"a\" \"b\"")
            @test JS.head(st1) === :block
            @test JS.head(st1[end]) === :if
        end
    end

    @testset "validation" begin
        # Zero-argument form: report via sink, recover with `nothing`.
        diags = collect_macro_diagnostics() do
            jlexpand("@assert")
        end
        @test length(diags) == 1
        d = only(diags)
        @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
        @test occursin("at least one argument is required", d.msg)
    end

    @testset "binding resolution preserves provenance" begin
        # Identifiers in the condition and the message must both be visible
        # to the resolver as user-written.
        res = jlresolve("@assert sin(xxx) == 0 \"oops: \$yyy\"")
        assert_binding_provenance(res, :global, "xxx")
        assert_binding_provenance(res, :global, "yyy")
    end

    @testset "generated helper hygiene" begin
        @test_throws AssertionError jleval("""
            let throw = identity, AssertionError = typeof
                @assert false "boom"
            end
            """)
    end
end

@testset "@show" begin
    @testset "macro expansion" begin
        # Zero-arg form: real `@show` returns `nothing`; the stub emits a
        # placeholder `:value` node.
        let st1 = jlexpand("@show")
            @test JS.head(st1) === :value
        end

        # Single-arg form: returned unchanged so it slots into expressions like
        # `x = @show foo` without an extra block wrapper.
        let st1 = jlexpand("@show xxx")
            @test JS.head(st1) === :identifier
            @test JS.sourcetext(st1) == "xxx"
        end

        # Multi-arg form: each user expression flows through a `block`.
        let st1 = jlexpand("@show xxx yyy zzz")
            @test JS.head(st1) === :block
            @test JS.numchildren(st1) == 3
        end
    end

    @testset "binding resolution preserves provenance" begin
        res = jlresolve("@show sin(xxx) cos(yyy)")
        assert_binding_provenance(res, :global, "xxx")
        assert_binding_provenance(res, :global, "yyy")
    end
end

@testset "@boundscheck" begin
    @testset "macro expansion" begin
        st1 = jlexpand("@boundscheck checkbounds(xs, i)")
        @test JS.head(st1) === :if
        @test JS.head(st1[1]) === :boundscheck
        @test JS.sourcetext(st1[2]) == "checkbounds(xs, i)"
    end

    @testset "binding resolution preserves provenance" begin
        res = jlresolve("""
            function f(xxx, i)
                @boundscheck checkbounds(xxx, i)
                yyy = xxx[i]
                yyy
            end
            """)
        assert_binding_provenance(res, :argument, "xxx")
        assert_binding_provenance(res, :local, "yyy")
    end

    @testset "runtime semantics" begin
        @test jleval("let xs = [1]; @boundscheck xs[1] = 2; xs[1]; end") == 2
    end
end

@testset "@time, @timev, and @showtime" begin
    @testset "macro expansion" begin
        for code in ("@time f(xxx)", "@timev f(xxx)", "@showtime f(xxx)")
            @test JS.sourcetext(jlexpand(code)) == "f(xxx)"
        end
        for code in ("@time \"msg\" f(xxx)", "@timev \"msg\" f(xxx)")
            st1 = jlexpand(code)
            if VERSION ≥ v"1.14.0-beta2"
                @test JS.numchildren(st1) == 2
                @test JS.sourcetext(st1[2]) == "f(xxx)"
            else
                @test JS.numchildren(st1) == 3
                @test JS.head(st1[1]) === :local
                @test JS.sourcetext(st1[1][1][2]) == "f(xxx)"
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        # The expression is evaluated without introducing a scope
        for code in ("@time yyy = g(xxx)", "@time \"msg\" yyy = g(xxx)")
            res = jlresolve("""
                function f(xxx)
                    $code
                    yyy
                end
                """)
            assert_binding_provenance(res, :argument, "xxx")
            assert_binding_provenance(res, :local, "yyy")
            assert_no_binding(res, :global, "yyy")
        end
    end

    @testset "evaluation with a message" begin
        @test jleval("let val = 10; r = @time \"m \$val\" val + 1; (r, val); end") == (11, 10)
        @test jleval("let; a = @time \"a\" 1; b = @timev \"b\" 2; (a, b); end") == (1, 2)
        # Base evaluates the message after the expression until 1.14.0-beta2, and before it
        # since then
        if VERSION ≥ v"1.14.0-beta2"
            @test jleval("let; @time (n = 2) n + 1; end") == 3
        else
            @test jleval("let; @time \"\$n\" n = 2; end") == 2
        end
    end
end

@testset "@elapsed, @allocated, @allocations, and @timed" begin
    @testset "binding resolution preserves provenance" begin
        for macroname in ("@elapsed", "@allocated", "@allocations", "@timed")
            # The expression is evaluated without introducing a scope
            res = jlresolve("""
                function f(xxx)
                    $macroname yyy = g(xxx)
                    yyy
                end
                """)
            assert_binding_provenance(res, :argument, "xxx")
            assert_binding_provenance(res, :local, "yyy")
            assert_no_binding(res, :global, "yyy")
        end
    end

    @testset "runtime semantics" begin
        # The stubs return values of the same types as Base's macros
        @test typeof(jleval("@elapsed sum(1:3)")) === typeof(@elapsed sum(1:3))
        @test typeof(jleval("@allocated sum(1:3)")) === typeof(@allocated sum(1:3))
        @test typeof(jleval("@allocations sum(1:3)")) === typeof(@allocations sum(1:3))
        @test typeof(jleval("@timed sum(1:3)")) === typeof(@timed sum(1:3))
        @test jleval("(@timed sum(1:3)).value") == 6
    end
end

@testset "@evalpoly" begin
    @testset "macro expansion" begin
        st1 = jlexpand("@evalpoly(z, 1, c)")
        @test JS.head(st1) === :call
        @test has_qualified_name(st1, :top, "evalpoly")
    end

    @testset "binding resolution preserves provenance" begin
        res = jlresolve("f(zzz, ccc) = @evalpoly(zzz, 1, ccc)")
        assert_binding_provenance(res, :argument, "zzz")
        assert_binding_provenance(res, :argument, "ccc")
    end

    @testset "runtime semantics" begin
        @test jleval("@evalpoly(2, 1, 2, 3)") == 17
    end
end

@testset "wrong numbers of arguments to the stubs of Base macros" begin
    for code in ("@inbounds", "@inbounds a b",
                 "Base.@propagate_inbounds", "Base.@propagate_inbounds a b",
                 "@boundscheck", "@time", "@time a b c", "@timev", "@showtime", "@showtime a b",
                 "@elapsed", "@allocated", "@allocations", "@timed a b", "@evalpoly")
        diags = collect_macro_diagnostics() do
            jlexpand(code)
        end
        @test length(diags) == 1
        @test only(diags).severity == JETLSCore.LSP.DiagnosticSeverity.Error
    end

    # A bare macro call while typing keeps the enclosing function analyzable
    for macroname in ("@time", "@inbounds")
        res = jlresolve("""
            function f(xxx)
                $macroname
                xxx
            end
            """)
        assert_binding_provenance(res, :argument, "xxx")
    end

    # Splats and parameters, which are invalid outside an argument list, are lifted out
    for code in ("@elapsed(f, xxx...)", "@elapsed(f; k=xxx)")
        res = jlresolve("""
            function g(xxx)
                $code
                xxx
            end
            """)
        assert_binding_provenance(res, :argument, "xxx")
    end
end

@testset "@doc" begin
    @testset "macro expansion" begin
        let st1 = jlexpand("@doc xxx")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:identifier, :call]
        end

        let st1 = jlexpand("@doc xxx(yyy::zzz)")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:identifier, :curly, :call]
        end

        let st1 = jlexpand("@doc xxx(::T) where T")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:identifier, :where, :call]
        end

        # Lookups of syntax rather than bindings keep only the placeholder.
        for code in ("@doc true", "@doc xxx::Int")
            let st1 = jlexpand(code)
                @test JS.head(st1) === :call
            end
        end

        let st1 = jlexpand("@doc \"docstring\" xxx(yyy) = yyy")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:value, :(=), :value]
        end

        # A documented signature is referenced like a lookup.
        let st1 = jlexpand("@doc \"docstring\" xxx(yyy::zzz)")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:value, :identifier, :curly, :value]
        end

        let st1 = jlexpand("@doc \"docstring\" -> xxx")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:value, :identifier, :value]
        end

        # Nested old-style macros receive plain symbols (JuliaLang/JuliaLowering.jl#108).
        let st1 = jlexpand("@doc \"docstring\" @expect_symbol xxx")
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:value, :identifier, :value]
        end
    end

    @testset "validation" begin
        let diags = collect_macro_diagnostics() do
                jlexpand("@doc()")
            end
            @test length(diags) == 1
            @test occursin("`@doc` requires at least one argument", only(diags).msg)
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("@doc(\"docstring\", xxx, yyy)")
            end
            @test length(diags) == 1
            @test occursin("`Bool` literal", only(diags).msg)
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("@doc(\"docstring\", xxx, false)")
            end
            @test isempty(diags)
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = jlresolve("@doc xxx")
            assert_binding_provenance(res, :global, "xxx")
        end
        let res = jlresolve("@doc xxx.yyy")
            assert_binding_provenance(res, :global, "xxx")
        end
        # Base evaluates the argument types of a looked-up signature, but neither argument
        # names nor default values.
        let res = jlresolve("@doc xxx(aaa, bbb::yyy = ccc, ddd::zzz...; eee = fff)")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "yyy")
            assert_binding_provenance(res, :global, "zzz")
            for name in ("aaa", "bbb", "ccc", "ddd", "eee", "fff")
                assert_no_binding(res, :global, name)
            end
        end
        let res = jlresolve("@doc xxx(::T, ::yyy) where T<:zzz")
            assert_binding_provenance(res, :global, "yyy")
            assert_binding_provenance(res, :global, "zzz")
            assert_no_binding(res, :global, "T")
        end
        let res = jlresolve("@doc xxx{T}(::T)")
            assert_binding_provenance(res, :global, "xxx")
            assert_no_binding(res, :global, "T")
        end
        # Base looks up a parametric type by its head and never evaluates its parameters.
        let res = jlresolve("@doc Vector{xxx}")
            assert_binding_provenance(res, :global, "Vector")
            assert_no_binding(res, :global, "xxx")
        end
        let res = jlresolve("@doc @xxx")
            assert_binding_provenance(res, :global, "@xxx")
        end
        let res = jlresolve("@doc @xxx(::yyy)")
            assert_binding_provenance(res, :global, "@xxx")
            assert_binding_provenance(res, :global, "yyy")
        end
        let res = jlresolve("@doc xxx::yyy")
            assert_no_binding(res, :global, "xxx")
            assert_no_binding(res, :global, "yyy")
        end
        let res = jlresolve("@doc \"\$(xxx)\" yyy(zzz) = www")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "yyy")
            assert_binding_provenance(res, :global, "www")
        end
        let res = jlresolve("@doc \"docstring\" xxx(yyy::zzz)")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "zzz")
            assert_no_binding(res, :global, "yyy")
        end
        let res = jlresolve("@doc \"docstring\" (::xxx)(yyy)")
            assert_binding_provenance(res, :global, "xxx")
            assert_no_binding(res, :global, "yyy")
        end
        let res = jlresolve("@doc \"docstring\" (xxx(yyy::zzz), www)")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "zzz")
            assert_binding_provenance(res, :global, "www")
            assert_no_binding(res, :global, "yyy")
        end
        let res = jlresolve("@doc \"docstring\" -> xxx() = yyy")
            assert_binding_provenance(res, :global, "yyy")
        end
        let res = jlresolve("@doc(\"docstring\", xxx() = yyy, false)")
            assert_binding_provenance(res, :global, "yyy")
        end
        let res = jlresolve("@doc(aaa, bbb, \"docstring\", xxx)")
            assert_binding_provenance(res, :global, "xxx")
            assert_no_binding(res, :global, "aaa")
            assert_no_binding(res, :global, "bbb")
        end
    end

    # Old-style `Core.@doc` calls whatever the `Core.atdoc` global holds, and packages
    # like DocStringExtensions replace it in `__init__`. Expanding at a world older than
    # the replacement used to fail with a world-age `MethodError`, since global values
    # are not world-partitioned. The `@eval` defines the replacement after `world`.
    @testset "`Core.atdoc` replaced after the analysis world" begin
        world = Base.get_world_counter()
        atdoc = Core.atdoc
        Core.atdoc!(@eval (args...) -> $atdoc(args...))
        try
            let res = jlresolve(lowering_module, "function f(); @doc xxx; end"; world)
                assert_binding_provenance(res, :global, "xxx"; world)
            end
            let code = "if true; @doc \"docstring\" xxx() = yyy; end",
                res = jlresolve(lowering_module, code; world)
                assert_binding_provenance(res, :global, "yyy"; world)
            end
        finally
            Core.atdoc!(atdoc)
        end
    end
end

# `@logmsg` is not exported from `Base`, so a module that uses it must
# `using Logging` (or `using Base.CoreLogging`). The other logging macros
# (`@debug`/`@info`/`@warn`/`@error`) are exported from `Base` by default.
module logging_module
    using Logging
end
logging_expand(code::AbstractString) = jlexpand(logging_module, code)
logging_resolve(code::AbstractString) = jlresolve(logging_module, code)

@testset "@debug / @info / @warn / @error" begin
    @testset "macro expansion" begin
        for name in ("@debug", "@info", "@warn", "@error")
            # Bare message: wrapped in a `block` so the trailing
            # `nothing::value` matches the macros' "always returns
            # `nothing`" contract.
            let st1 = logging_expand("$name \"msg\"")
                @test JS.head(st1) === :block
                @test JS.head(st1[end]) === :value
            end

            # Mixed kwargs / bare positional / splat: kwarg RHS and the splat
            # operand both flow through, the wrapping `:(=)` and `:...`
            # nodes are dropped so they don't reach later lowering passes.
            let st1 = logging_expand("$name \"msg\" xxx yyy=zzz extras...")
                @test JS.head(st1) === :block
                @test all(c -> JS.head(c) ∉ (:(=), :...), JS.children(st1))
            end

            # The message itself can be a `begin`/`end` block (per the
            # docstring's lazy-evaluation example); it flows through unchanged.
            let st1 = logging_expand("$name begin x = 1; \"got \$x\" end")
                @test JS.head(st1) === :block
                @test JS.head(st1[1]) === :block
            end
        end
    end

    @testset "validation" begin
        # Zero-arg form for each macro: report via sink, recover with `nothing`.
        for name in ("@debug", "@info", "@warn", "@error")
            diags = collect_macro_diagnostics() do
                logging_expand(name)
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("`$name` requires at least one argument", d.msg)
        end

        # Duplicate keys are flagged via the sink at expansion time; without this,
        # they'd surface only as a generic `syntax: field name "k" repeated` error
        # from lowering the synthesized `(; k=1, k=2)` named tuple. Positional
        # arguments share the namespace of kwarg names under their `Symbol(ex)` key.
        # Expansion still completes so the values reach scope analysis.
        for name in ("@debug", "@info", "@warn", "@error")
            for (code, key) in (("$name \"msg\" k=1 k=2", "k"),
                                ("$name \"msg\" sin sin", "sin"),
                                ("$name sin sin sin", "sin"),
                                ("$name \"msg\" x x=1", "x"),
                                ("$name \"msg\" x=1 x", "x"),
                                ("$name \"msg\" \"x\" x", "x"),
                                ("$name \"msg\" a+b a + b", "a + b"))
                diags = collect_macro_diagnostics() do
                    logging_expand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("key `$key` provided more than once", d.msg)
            end

            # Accepted by Base: the message is not a key-value pair, splats are
            # opaque, and metadata keys never reach the named tuple.
            for code in ("$name sin sin",
                         "$name \"msg\" xs... xs...",
                         "$name \"msg\" :x x",
                         "$name \"msg\" _module=a _module")
                diags = collect_macro_diagnostics() do
                    logging_expand(code)
                end
                @test isempty(diags)
            end

            # Base's `Symbol(ex)` key conversion throws for keys containing `\0`.
            for code in ("$name \"msg\" \"a\\0b\"", "$name \"msg\" '\\0'", "$name \"msg\" \"\\0\"=1")
                diags = collect_macro_diagnostics() do
                    logging_expand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("Symbol name may not contain \\0", d.msg)
            end

            # Base lets the last metadata override win.
            let diags = collect_macro_diagnostics() do
                    logging_expand("$name \"msg\" _module=a _module=b")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Warning
                @test occursin("metadata key `_module` provided more than once", d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        # Identifiers in the message (including string interpolations), the
        # kwarg values, the bare positional args, and any splat operand should
        # all stay visible to scope resolution as user-written. The kwarg
        # *key* `ppp`, on the other hand, is a metadata symbol — it must not
        # reach scope resolution.
        for name in ("@debug", "@info", "@warn", "@error")
            res = logging_resolve("$name \"msg: \$xxx\" yyy ppp=fff(qqq) eee...")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "yyy")
            assert_binding_provenance(res, :global, "fff")
            assert_binding_provenance(res, :global, "qqq")
            assert_binding_provenance(res, :global, "eee")
            assert_no_binding(res, :global, "ppp")
        end
    end
end

@testset "@logmsg" begin
    @testset "macro expansion" begin
        # Both `level` and `message` flow through a `block`; the trailing
        # `nothing::value` matches the macro's return contract.
        st1 = logging_expand("@logmsg lvl \"msg\" xxx yyy=zzz")
        @test JS.head(st1) === :block
        @test JS.head(st1[end]) === :value
    end

    @testset "validation" begin
        # 0 and 1 arg both fall through to the variadic fallback, since
        # `@logmsg` requires both a `level` and a `message`.
        for code in ("@logmsg", "@logmsg lvl")
            diags = collect_macro_diagnostics() do
                logging_expand(code)
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("`@logmsg` requires at least two arguments", d.msg)
        end

        # Duplicate keys are flagged the same way as for the level-implicit
        # logging macros: Error severity via sink, expansion still completes.
        for code in ("@logmsg lvl \"msg\" foo=1 foo=2", "@logmsg lvl \"msg\" foo foo")
            diags = collect_macro_diagnostics() do
                logging_expand(code)
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("key `foo` provided more than once", d.msg)
        end

        # Neither the level nor the message is a key-value pair.
        let diags = collect_macro_diagnostics() do
                logging_expand("@logmsg x x x")
            end
            @test isempty(diags)
        end
    end

    @testset "binding resolution preserves provenance" begin
        # The level expression must stay visible — `@logmsg` is the only
        # logging macro that takes a user-written level, and it's frequently
        # a custom `LogLevel` constant whose definition site we want to track.
        # The kwarg key `yyy` is a metadata symbol and must not surface as a
        # binding.
        res = logging_resolve("@logmsg lvl \"msg: \$xxx\" yyy=zzz")
        assert_binding_provenance(res, :global, "lvl")
        assert_binding_provenance(res, :global, "xxx")
        assert_binding_provenance(res, :global, "zzz")
        assert_no_binding(res, :global, "yyy")
    end
end

# Helper: walk the EST and return the first `:core` / `:top` node whose
# inner `:identifier` matches `name`. Used to verify that the expansion
# synthesizes `Core.invoke` / `Base.invokelatest` (and the synthesized
# `getproperty` / `setindex!` / etc. references).
function find_named_ref(st::SyntaxTree, h::Symbol, name::AbstractString)
    if JS.head(st) === h && JS.numchildren(st) >= 1
        inner = st[1]
        if JS.head(inner) === :identifier && JETLSCore.get_name_val(inner) == name
            return st
        end
    end
    for c in JS.children(st)
        r = find_named_ref(c, h, name)
        r === nothing || return r
    end
    return nothing
end

@testset "@invoke / @invokelatest" begin
    @testset "@invoke macro expansion" begin
        # `f(args...)` -> `Core.invoke(f, Tuple{T1, ...}, args...)`.
        let st1 = jlexpand("@invoke f(x::T, y)")
            @test JS.head(st1) === :call
            @test find_named_ref(st1, :core, "invoke") !== nothing
            @test find_named_ref(st1, :core, "Tuple") !== nothing
            # Annotation-less arg `y` falls back to `Core.Typeof(y)`.
            @test find_named_ref(st1, :core, "Typeof") !== nothing
        end

        # `x.f` -> `Core.invoke(Base.getproperty, Tuple{...}, x, :f)`.
        let st1 = jlexpand("@invoke x.f")
            @test JS.head(st1) === :call
            @test find_named_ref(st1, :core, "invoke") !== nothing
            @test find_named_ref(st1, :top, "getproperty") !== nothing
        end

        # `xs[i]` -> `Core.invoke(Base.getindex, Tuple{...}, xs, i)`.
        let st1 = jlexpand("@invoke xs[i]")
            @test find_named_ref(st1, :top, "getindex") !== nothing
        end

        # `x.f = v` -> `Core.invoke(Base.setproperty!, Tuple{...}, x, :f, v)`.
        let st1 = jlexpand("@invoke x.f = v")
            @test find_named_ref(st1, :top, "setproperty!") !== nothing
        end

        # `xs[i] = v` -> `Core.invoke(Base.setindex!, Tuple{...}, xs, v, i)`.
        let st1 = jlexpand("@invoke xs[i] = v")
            @test find_named_ref(st1, :top, "setindex!") !== nothing
        end

        # kwargs survive as a `:parameters` block on the synthesized call.
        let st1 = jlexpand("@invoke f(x::T; k=v)")
            @test any(c -> JS.head(c) === :parameters, JS.children(st1))
        end
    end

    @testset "@invokelatest macro expansion" begin
        # `f(args...)` -> `Base.invokelatest(f, args...)`. Note no `Tuple{...}`
        # — types are not part of `invokelatest`'s signature.
        let st1 = jlexpand("@invokelatest f(x, y)")
            @test JS.head(st1) === :call
            @test find_named_ref(st1, :top, "invokelatest") !== nothing
            @test find_named_ref(st1, :core, "Tuple") === nothing
        end

        let st1 = jlexpand("@invokelatest x.f")
            @test find_named_ref(st1, :top, "invokelatest") !== nothing
            @test find_named_ref(st1, :top, "getproperty") !== nothing
        end

        let st1 = jlexpand("@invokelatest xs[i] = v")
            @test find_named_ref(st1, :top, "setindex!") !== nothing
        end

        # kwargs survive on the synthesized call.
        let st1 = jlexpand("@invokelatest f(x; k=v)")
            @test any(c -> JS.head(c) === :parameters, JS.children(st1))
        end
    end

    @testset "validation" begin
        for name in ("@invoke", "@invokelatest")
            # Zero / multiple arguments fall through to the variadic fallback,
            # reported via sink. Args (if any) are wrapped in a block.
            for code in ("$name", "$name f(x) g(y)")
                let diags = collect_macro_diagnostics() do
                        jlexpand(code)
                    end
                    @test length(diags) == 1
                    d = only(diags)
                    @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                    @test occursin("expects exactly one argument", d.msg)
                end
            end

            # Bare identifier / literal isn't one of the allowed call shapes;
            # the `ex` flows through as-is so identifiers reach scope analysis.
            for code in ("$name 42", "$name foo")
                let diags = collect_macro_diagnostics() do
                        jlexpand(code)
                    end
                    @test length(diags) == 1
                    d = only(diags)
                    @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                    @test occursin("expected a `:call` expression", d.msg)
                end
            end

            # `=` form requires the LHS to be `x.f` or `xs[i]`.
            let diags = collect_macro_diagnostics() do
                    jlexpand("$name a = b")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("setproperty!", d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        for name in ("@invoke", "@invokelatest")
            # `f`, the positional arg, and (for `@invoke`) the `::T` annotation
            # should all remain visible to scope resolution.
            let res = jlresolve("$name fff(xxx::TTT)")
                assert_binding_provenance(res, :global, "fff")
                assert_binding_provenance(res, :global, "xxx")
                assert_binding_provenance(res, :global, "TTT")
            end
            # In setter forms, both the receiver and the rhs identifier survive.
            let res = jlresolve("$name xs[iii] = vvv")
                assert_binding_provenance(res, :global, "xs")
                assert_binding_provenance(res, :global, "iii")
                assert_binding_provenance(res, :global, "vvv")
            end
        end
    end
end

@testset "@atomic / @atomicswap / @atomicreplace / @atomiconce" begin
    @testset "macro expansion" begin
        for (code, name) in (
                ("@atomic a.x", "getproperty"),
                ("@atomic :acquire a.x", "getproperty"),
                ("@atomic a.x = v", "setproperty!"),
                ("@atomic a.x += v", "modifyproperty!"),
                ("@atomic a.x max v", "modifyproperty!"),
                ("@atomic :acquire_release max(a.x, v)", "modifyproperty!"),
                ("@atomic xs[i]", "getindex_atomic"),
                ("@atomic xs[i] = v", "setindex_atomic!"),
                ("@atomic xs[i] += v", "modifyindex_atomic!"),
                ("@atomic xs[i] max v", "modifyindex_atomic!"),
                ("@atomicswap a.x = v", "swapproperty!"),
                ("@atomicswap :acquire xs[i] = v", "swapindex_atomic!"),
                ("@atomicreplace a.x e => d", "replaceproperty!"),
                ("@atomicreplace :acquire_release :monotonic xs[i] e => d", "replaceindex_atomic!"),
                ("@atomiconce a.x = v", "setpropertyonce!"),
                ("@atomiconce :acquire_release :monotonic xs[i] = v", "setindexonce_atomic!"),
            )
            @test find_named_ref(jlexpand(code), :top, name) !== nothing
        end

        # Updating forms take the new value from the pair `modifyproperty!` returns
        @test JS.head(jlexpand("@atomic a.x += v")) === :ref

        for code in ("@atomic x", "@atomic x::Int")
            @test JS.head(jlexpand(code)) === :atomic
        end
    end

    @testset "validation" begin
        for (code, node, msg) in (
                ("@atomic", "@atomic", "`@atomic` expects 1 to 4 arguments"),
                ("@atomic o a.x f v w", "@atomic o a.x f v w", "`@atomic` expects 1 to 4 arguments"),
                ("@atomic f(a)", "f(a)", "could not parse `@atomic` expression"),
                ("@atomic :acquire x", "x", "could not parse `@atomic` expression"),
                ("@atomic x = v", "x", "`@atomic` modify expression missing field access or indexing"),
                ("@atomic x += v", "x", "`@atomic` modify expression missing field access or indexing"),
                ("@atomic x max v", "x", "`@atomic` modify expression missing field access or indexing"),
                ("@atomicswap", "@atomicswap", "`@atomicswap` expects 1 or 2 arguments"),
                ("@atomicswap a.x", "a.x", "`@atomicswap` expression missing assignment"),
                ("@atomicswap x = v", "x", "`@atomicswap` expression missing field access or indexing"),
                ("@atomicreplace a.x", "@atomicreplace a.x", "`@atomicreplace` expects 2 to 4 arguments"),
                ("@atomicreplace x e => d", "x", "`@atomicreplace` expression missing field access or indexing"),
                ("@atomiconce", "@atomiconce", "`@atomiconce` expects 1 to 3 arguments"),
                ("@atomiconce a.x", "a.x", "`@atomiconce` expression missing assignment"),
                ("@atomiconce x = v", "x", "`@atomiconce` expression missing field access or indexing"),
            )
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test JS.sourcetext(d.node) == node
                @test occursin(msg, d.msg)
            end
        end
    end

    @testset "orderings" begin
        for (code, node, msg) in (
                ("@atomic :relaxed a.x", ":relaxed",
                 "`@atomic`: invalid atomic ordering `:relaxed` for a load; expected `:unordered`, `:monotonic`, `:acquire`, or `:sequentially_consistent`"),
                ("@atomic :release a.x", ":release", "`:release` for a load"),
                ("@atomic :acquire_release xs[i]", ":acquire_release", "for a load"),
                ("@atomic :acquire a.x = v", ":acquire", "`:acquire` for a store"),
                ("@atomic :acquire_release xs[i] = v", ":acquire_release", "for a store"),
                ("@atomic :unordered a.x += v", ":unordered", "for a read-modify-write"),
                ("@atomic :unordered a.x max v", ":unordered", "for a read-modify-write"),
                ("@atomic :unordered max(xs[i], v)", ":unordered", "for a read-modify-write"),
                ("@atomicswap :unordered a.x = v", ":unordered",
                 "`@atomicswap`: invalid atomic ordering `:unordered` for a read-modify-write"),
                ("@atomicreplace :unordered :monotonic a.x e => d", ":unordered",
                 "for a read-modify-write"),
                ("@atomicreplace :sequentially_consistent :release a.x e => d", ":release",
                 "`:release` for the failure case;"),
                ("@atomicreplace :monotonic :acquire xs[i] e => d", ":acquire",
                 "`@atomicreplace`: failure ordering `:acquire` is stronger than the success ordering `:monotonic`"),
                ("@atomicreplace :release a.x e => d", ":release",
                 "for the failure case, which also uses this ordering"),
                ("@atomiconce :acquire_release a.x = v", ":acquire_release",
                 "for the failure case, which also uses this ordering"),
                ("@atomiconce :acquire :sequentially_consistent xs[i] = v",
                 ":sequentially_consistent", "stronger than the success ordering `:acquire`"),
            )
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test JS.sourcetext(d.node) == node
                @test occursin(msg, d.msg)
            end
        end

        # `:not_atomic` is valid for non-atomic fields, and non-literal orderings are not checked
        for code in ("@atomic :acquire a.x", "@atomic :unordered xs[i]",
                     "@atomic :release a.x = v", "@atomic :acquire_release a.x += v",
                     "@atomic :monotonic a.x max v", "@atomicswap :acquire xs[i] = v",
                     "@atomicreplace :release :acquire a.x e => d",
                     "@atomicreplace :acquire a.x e => d",
                     "@atomiconce :sequentially_consistent :unordered xs[i] = v",
                     "@atomic :not_atomic a.x", "@atomic order a.x = v",
                     "@atomicreplace so fo a.x e => d")
            @test isempty(collect_macro_diagnostics(() -> jlexpand(code)))
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = jlresolve("@atomic ooo aaa.x += vvv")
            assert_binding_provenance(res, :global, "ooo")
            assert_binding_provenance(res, :global, "aaa")
            assert_binding_provenance(res, :global, "vvv")
        end
        let res = jlresolve("@atomic xs[iii] fff vvv")
            assert_binding_provenance(res, :global, "xs")
            assert_binding_provenance(res, :global, "iii")
            assert_binding_provenance(res, :global, "fff")
            assert_binding_provenance(res, :global, "vvv")
        end
        let res = jlresolve("@atomicreplace sss fff aaa.x eee => ddd")
            for name in ("sss", "fff", "aaa", "eee", "ddd")
                assert_binding_provenance(res, :global, name)
            end
        end
        let res = jlresolve("@atomiconce xs[iii] = vvv")
            assert_binding_provenance(res, :global, "xs")
            assert_binding_provenance(res, :global, "iii")
            assert_binding_provenance(res, :global, "vvv")
        end
        let res = jlresolve("mutable struct AtomicFieldProvenance\n    @atomic x::TTT\nend")
            assert_binding_provenance(res, :global, "TTT")
        end
        # Misused forms flow through
        let res = jlresolve("@atomic :acquire xxx")
            assert_binding_provenance(res, :global, "xxx")
        end
    end

    @testset "runtime semantics" begin
        @test jleval("""
            let m = AtomicMemory{Int}(undef, 1), n = AtomicMemory{Any}(undef, 1)
                ((@atomic m[1] = 1), (@atomic :monotonic m[1]), (@atomic m[1] += 2),
                 (@atomic m[1] max 5), (@atomicswap m[1] = 1), (@atomicreplace m[1] 1 => 2),
                 (@atomiconce n[1] = 1), (@atomiconce n[1] = 2), (@atomic m[1]))
            end
            """) == (1, 1, 3, 3 => 5, 5, (old = 1, success = true), true, false, 2)

        @static if VERSION >= v"1.14-"
            jleval("""
                mutable struct AtomicFields
                    @atomic x::Int
                    @atomic y
                    z
                    AtomicFields(x) = new(x)
                end
                """)
            @test [Base.isfieldatomic(lowering_module.AtomicFields, i) for i = 1:3] ==
                [true, true, false]

            @test jleval("""
                let a = AtomicFields(1), order = :monotonic
                    ((@atomic a.x), (@atomic order a.x), (@atomic :release a.x = 2),
                     (@atomic a.x += 3), (@atomic a.x max 1), (@atomic :acquire_release a.x - 1),
                     (@atomic max(a.x, 7)), a.x)
                end
                """) == (1, 1, 2, 5, 5 => 5, 5 => 4, 4 => 7, 7)
            @test jleval("""
                let a = AtomicFields(1), p = 2 => 3
                    ((@atomicswap a.x = 2), (@atomicreplace a.x 1 => 4),
                     (@atomicreplace :acquire_release :monotonic a.x p),
                     (@atomiconce a.y = 1), (@atomiconce :acquire_release :acquire a.y = 2),
                     a.x, a.y)
                end
                """) == (1, (old = 2, success = false), (old = 2, success = true), true, false, 3, 1)

            @testset "generated helper hygiene" begin
                # The operator of an updating form is the caller's, as in Base
                @test jleval("""
                    let a = AtomicFields(1), p = 0 => 2,
                        getproperty = nothing, modifyproperty! = nothing, Pair = nothing,
                        (+) = (-)
                        ((@atomic a.x), (@atomic a.x += 1), (@atomicreplace a.x p))
                    end
                    """) == (1, 0, (old = 0, success = true))
            end
        end
    end
end

module test_lowering_module; using Test; end
test_macro_expand(code::AbstractString) = jlexpand(test_lowering_module, code)
test_macro_lower(code::AbstractString) = jlresolve(test_lowering_module, code)

@testset "Test.@test" begin
    @testset "macro expansion" begin
        # Without `broken` or `skip`: a branch on `ex === true`, which lets inference narrow
        # types after the test.
        let st1 = test_macro_expand("@test x == 1")
            @test JS.head(st1) === :if
            cond = st1[1]
            @test JS.head(cond) === :call
            @test strip(JS.sourcetext(cond[2])) == "x == 1"
        end

        # Keyword arguments keep only the RHS so the `:(=)` node doesn't reach
        # later lowering passes, but identifiers in the RHS still flow through
        # to scope resolution.
        for kw in ("broken=true", "skip=cond", "context=ctx", "atol=0.1")
            let st1 = test_macro_expand("@test x $kw")
                @test JS.head(st1) === :block
                @test all(c -> JS.head(c) !== :(=), JS.children(st1))
            end
        end

        # With `broken` or `skip`: `ex` is evaluated in a `try` without narrowing types, as
        # the real macro catches the exception thrown by it.
        for kw in ("broken=true", "skip=cond")
            let st1 = test_macro_expand("@test x == 1 $kw")
                discarded = st1[2]
                @test children_heads(discarded) == [:try, :call]
                @test strip(JS.sourcetext(discarded[1][1][1])) == "x == 1"
            end
        end
    end

    @testset "validation" begin
        # `broken`/`skip`/`context` may each appear at most once. Base hard-errors;
        # we report as Error severity via the sink but keep expansion going so the
        # RHS values still reach scope analysis.
        for kw in ("broken", "skip", "context")
            let diags = collect_macro_diagnostics() do
                    test_macro_expand("@test x $(kw)=true $(kw)=false")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("cannot set `$kw` keyword multiple times", d.msg)
            end
        end

        # `skip` and `broken` are mutually exclusive — Error severity, recovery
        # keeps both RHS in the block.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@test x skip=true broken=true")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("cannot set both `skip` and `broken`", d.msg)
        end

        # Non-`key=value` positional arguments are reported via sink; the malformed
        # kw is skipped, the test body still expands.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@test x foo")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("expected `keyword=value`", d.msg)
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = test_macro_lower("@test sin(xxx) == 1.0")
            assert_binding_provenance(res, :global, "xxx")
        end
        # Identifiers inside kw RHS values must keep their provenance so
        # downstream LSP analyses (undef-var, references, ...) see them as
        # user-written. With the kw fully dropped, `yyy` would be invisible.
        let res = test_macro_lower("@test sin(xxx) == 1.0 broken=yyy")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "yyy")
        end
    end
end

@testset "Test.@testset" begin
    @testset "macro expansion" begin
        # Body is wrapped in a `let` block so that bindings introduced inside
        # the testset don't leak into the enclosing scope, and in a `try` as the real
        # macro catches the exception thrown by the body.
        let st1 = test_macro_expand("""
                @testset "x" begin
                    a = 1
                    @test a == 1
                end
                """)
            @test JS.head(st1) === :block
            @test children_heads(st1) == [:value, :try, :call]
            let_st = st1[2][1][1]
            @test JS.head(let_st) === :let
            @test JS.numchildren(let_st) == 2
            @test JS.head(let_st[1]) === :block # bindings (empty)
            @test JS.head(let_st[2]) === :block # body
        end

        # No description form.
        let st1 = test_macro_expand("@testset begin a = 1 end")
            @test children_heads(st1) == [:try, :call]
        end

        # The testset type, description, and option values are evaluated ahead of the body.
        let st1 = test_macro_expand("""
                @testset MyType "x" verbose=true begin
                    @test true
                end
                """)
            @test children_heads(st1) == [:identifier, :value, :value, :try, :call]
        end

        # `for` loop form: the for sits inside the let body block, and the description
        # is evaluated per iteration ahead of the body, which gets its own scope and
        # catches the exception thrown by it per iteration.
        let st1 = test_macro_expand("""
                @testset "x\$(i)" for i = 1:10
                    @test i > 0
                end
                """)
            @test children_heads(st1) == [:let, :call]
            for_st = st1[1][2][1]
            @test JS.head(for_st) === :for
            @test children_heads(for_st[2]) == [:string, :try]
            @test JS.head(for_st[2][2][1][1]) === :let
        end

        # `let` form: the real macro propagates the exception thrown by the body.
        let st1 = test_macro_expand("""
                @testset let v = 1
                    @test v == 1
                end
                """)
            @test children_heads(st1) == [:let]
        end
    end

    @testset "validation" begin
        # No-argument form: report via sink, recover with `nothing`.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("No arguments to `@testset`", d.msg)
        end

        # Body argument that's not `for`/`begin`/`call`/`let`: reported via sink,
        # the body still flows through the `let` wrapper so identifiers reach scope.
        for body in ("42", "\"x\"", "x = 1")
            let diags = collect_macro_diagnostics() do
                    test_macro_expand("@testset \"name\" $body")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("body argument must be", d.msg)
            end
        end

        # Multiple descriptions / testset types are surfaced via the macro-diagnostic
        # sink (mirroring `Base.@testset`'s `depwarn`); expansion still succeeds with
        # the last value winning.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset \"a\" \"b\" begin end")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Warning
            @test occursin("Multiple descriptions provided to `@testset`", d.msg)
            @test JS.sourcetext(d.node) == "\"b\""
        end
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset Foo Bar begin end")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Warning
            @test occursin("Multiple testset types provided to `@testset`", d.msg)
            @test JS.sourcetext(d.node) == "Bar"
        end

        # Duplicate options surface as warnings (Base accepts them silently); expansion
        # still succeeds with the last value winning, mirroring Base's `Dict` semantics.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset verbose=true verbose=false begin end")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Warning
            @test occursin("option `verbose` provided more than once", d.msg)
            @test strip(JS.sourcetext(d.node)) == "verbose=false"
        end

        # Unexpected leading arguments (e.g. integer literals) are reported via
        # sink and skipped; the testset body still expands.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset 42 begin end")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("unexpected argument", d.msg)
        end

        # A `let` form rejects every customization; expansion still succeeds.
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset MyType \"x\" verbose=true let v = 1 end")
            end
            @test length(diags) == 3
            @test all(d -> d.severity == JETLSCore.LSP.DiagnosticSeverity.Error, diags)
            @test all(d -> occursin("with a `let` argument cannot be customized", d.msg), diags)
            @test Set(strip(JS.sourcetext(d.node)) for d in diags) == Set(["MyType", "\"x\"", "verbose=true"])
        end
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@testset let v = 1 end")
            end
            @test isempty(diags)
        end

        # Qualified testset types (e.g. `Test.DefaultTestSet`) are accepted.
        @test test_macro_expand("@testset Test.DefaultTestSet \"x\" begin end") isa SyntaxTree

        # Interpolated descriptions are accepted.
        @test test_macro_expand("@testset \"name-\$i\" begin end") isa SyntaxTree
    end

    @testset "scope isolation + provenance" begin
        # A binding introduced in one `@testset` body must not be visible from
        # a sibling `@testset`, mirroring the `try`/`catch` scope of the real macro.
        let res = test_macro_lower("""
                function f()
                    # A local `leaked` exists for the first testset, and the second
                    # testset's reference resolves to a separate global binding.
                    @testset "a" begin
                        leaked = 1
                        @test leaked == 1
                    end
                    @testset "b" begin
                        @test leaked == 1
                    end
                end
                """)
            local_result = assert_binding_provenance(res, :local, "leaked")
            @test local_result !== nothing &&
                JS.source_location(last(local_result[2]))[1] == 5

            global_result = assert_binding_provenance(res, :global, "leaked")
            @test global_result !== nothing &&
                JS.source_location(last(global_result[2]))[1] == 9
        end

        let code = """
                @testset MyTestSet "case: \$(i)" rng=xxx for i in 1:2
                    @test true
                end
                """
            res = test_macro_lower(code)
            assert_binding_provenance(res, :global, "MyTestSet")
            assert_binding_provenance(res, :global, "xxx")
            local_result = assert_binding_provenance(res, :local, "i")
            if local_result !== nothing
                world = Base.get_world_counter()
                occurrences = JETLSCore.compute_binding_occurrences(
                    res.ctx3, res.st3, res.st0, world)
                desc_range = source_range(code, "\"case: \$(i)\"")
                @test any(occurrences[local_result[1]]) do occurrence
                    occurrence.kind === :use && JS.byte_range(occurrence.tree) ⊆ desc_range
                end
            end
        end

        # The body's assignments don't capture same-named identifiers in the description.
        let res = test_macro_lower("""
                @testset "\$(x)" for i in 1:2
                    x = i
                end
                """)
            global_result = assert_binding_provenance(res, :global, "x")
            @test global_result !== nothing && JS.source_location(last(global_result[2]))[1] == 1
            local_result = assert_binding_provenance(res, :local, "x")
            @test local_result !== nothing && JS.source_location(last(local_result[2]))[1] == 2
        end
    end
end

@testset "Test.@test_throws" begin
    @testset "macro expansion" begin
        # The test expression is evaluated in a `try` marked by `JET.enter_test_exception`,
        # so that the code after the test stays reachable even when it always throws, and
        # the expected exception is evaluated after it.
        let st1 = test_macro_expand("@test_throws BoundsError xxx[4]")
            @test children_heads(st1) == [:try, :identifier, :call]
            tryex = st1[1]
            @test children_heads(tryex[1]) == [:call, :ref]
            @test JETLSCore.is_enter_test_exception(tryex[1][1])
            @test strip(JS.sourcetext(tryex[1][2])) == "xxx[4]"
        end
        if JETLSCore._TEST_THROWS_ACCEPTS_PATTERN
            let st1 = test_macro_expand("@test_throws BoundsError \"msg\" xxx[4]")
                @test children_heads(st1) == [:try, :identifier, :value, :call]
            end
        end
    end

    @testset "validation" begin
        # `@test_throws` requires two positional arguments, or three with a message pattern
        # where Test.jl supports it; other shapes report via sink and wrap (or drop) the
        # args.
        for code in ("@test_throws", "@test_throws BoundsError",
                     "@test_throws BoundsError \"msg\" xxx yyy")
            let diags = collect_macro_diagnostics() do
                    test_macro_expand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("`@test_throws` expects", d.msg)
            end
        end
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@test_throws BoundsError \"msg\" xxx")
            end
            @test isempty(diags) == JETLSCore._TEST_THROWS_ACCEPTS_PATTERN
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = test_macro_lower("@test_throws BoundsError getindex(xxx)")
            assert_binding_provenance(res, :global, "xxx")
        end
    end
end

@testset "Test.@test_broken / Test.@test_skip" begin
    @testset "macro expansion" begin
        for name in ("@test_broken", "@test_skip")
            # The test expression is evaluated in a `try`, as the real `@test_broken`
            # catches the exception thrown by it.
            let st1 = test_macro_expand("$name xxx == 1")
                @test children_heads(st1) == [:try, :call]
                @test strip(JS.sourcetext(st1[1][1][1])) == "xxx == 1"
            end
            # Keyword arguments keep only the RHS in a block so identifiers
            # there still flow through to scope resolution.
            let st1 = test_macro_expand("$name foo(xxx) atol=0.1")
                @test JS.head(st1) === :block
                @test all(c -> JS.head(c) !== :(=), JS.children(st1))
            end
        end
    end

    @testset "validation" begin
        # Non-`key=value` positional arguments are reported via sink; the
        # malformed kw is skipped, the body still expands.
        for name in ("@test_broken", "@test_skip")
            let diags = collect_macro_diagnostics() do
                    test_macro_expand("$name xxx foo")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("expected `keyword=value`", d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        for name in ("@test_broken", "@test_skip")
            let res = test_macro_lower("$name sin(xxx) == 1.0")
                assert_binding_provenance(res, :global, "xxx")
            end
            let res = test_macro_lower("$name sin(xxx) == 1.0 atol=yyy")
                assert_binding_provenance(res, :global, "xxx")
                assert_binding_provenance(res, :global, "yyy")
            end
        end
    end
end

@testset "Test.@test_warn / Test.@test_nowarn" begin
    @testset "macro expansion" begin
        # The real macros evaluate the test expression in a `let` scope without catching
        # the exception thrown by it.
        let st1 = test_macro_expand("@test_warn \"oops\" foo(xxx)")
            @test JS.head(st1) === :let
            @test children_heads(st1[2]) == [:value, :call]
        end
        let st1 = test_macro_expand("@test_nowarn foo(xxx)")
            @test JS.head(st1) === :let
            ex = only(JS.children(st1[2]))
            @test JS.sourcetext(ex[1]) == "foo"
            @test JS.sourcetext(ex[2]) == "xxx"
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = test_macro_lower("@test_warn \"oops\" sin(xxx)")
            assert_binding_provenance(res, :global, "xxx")
        end
    end
end

@testset "Test.@test_logs" begin
    @testset "macro expansion" begin
        # Patterns + body are evaluated in a `try`, whose value passes through
        # `Base.inferencebarrier`.
        let st1 = test_macro_expand("@test_logs (:info, \"msg\") foo(xxx)")
            @test JS.head(st1) === :call
            tryex = st1[2]
            @test JS.head(tryex) === :try
            @test children_heads(tryex[1]) == [:tuple, :call]
        end

        # Keyword arguments (e.g. `min_level=Logging.Warn`) keep only the RHS so
        # the `:(=)` node doesn't reach later lowering passes.
        let st1 = test_macro_expand("@test_logs min_level=yyy foo(xxx)")
            @test children_heads(st1[2][1]) == [:identifier, :call]
        end
    end

    @testset "validation" begin
        let diags = collect_macro_diagnostics() do
                test_macro_expand("@test_logs")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("`@test_logs` needs at least one argument", d.msg)
        end
    end

    @testset "binding resolution preserves provenance" begin
        # Both the pattern's RHS keyword value and the body must keep accurate
        # byte ranges so downstream LSP analyses accept them as user-written.
        let res = test_macro_lower("@test_logs (:info, \"msg\") min_level=yyy sin(xxx)")
            assert_binding_provenance(res, :global, "xxx")
            assert_binding_provenance(res, :global, "yyy")
        end
    end
end

@testset "Test.@test_deprecated" begin
    @testset "macro expansion" begin
        # Evaluated in a `try` like `@test_logs`.
        let st1 = test_macro_expand("@test_deprecated foo(xxx)")
            @test JS.head(st1) === :call
            @test children_heads(st1[2][1]) == [:call]
        end
        let st1 = test_macro_expand("@test_deprecated r\"warn\" foo(xxx)")
            @test JS.head(st1) === :call
            @test JS.numchildren(st1[2][1]) == 2
        end
    end

    @testset "validation" begin
        for code in ("@test_deprecated", "@test_deprecated a b c")
            let diags = collect_macro_diagnostics() do
                    test_macro_expand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("`@test_deprecated` expects one or two arguments", d.msg)
            end
        end
    end
end

@testset "Test.@inferred" begin
    @testset "macro expansion" begin
        # Evaluated in a `let` scope like `@test_warn`.
        let st1 = test_macro_expand("@inferred foo(xxx)")
            @test JS.head(st1) === :let
            @test children_heads(st1[2]) == [:call]
        end
        let st1 = test_macro_expand("@inferred Int foo(xxx)")
            @test JS.head(st1) === :let
            @test children_heads(st1[2]) == [:identifier, :call]
        end
    end

    @testset "validation" begin
        for code in ("@inferred", "@inferred Int foo(x) extra")
            let diags = collect_macro_diagnostics() do
                    test_macro_expand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("`@inferred` expects one or two arguments", d.msg)
            end
        end
    end

    @testset "binding resolution preserves provenance" begin
        let res = test_macro_lower("@inferred Int sin(xxx)")
            assert_binding_provenance(res, :global, "xxx")
        end
    end
end

@testset "Base.@assume_effects" begin
    @testset "macro expansion" begin
        # Function-definition body is returned unchanged.
        let st1 = jlexpand("Base.@assume_effects :foldable f(x) = x + 1")
            @test JS.head(st1) === :(=)
            @test JS.head(st1[1]) === :call # f(x)
        end

        # `@ccall` body is passed through; the new-style `@ccall` macro then
        # handles its own expansion downstream.
        let st1 = jlexpand("Base.@assume_effects :total @ccall foo()::Cvoid")
            @test st1 isa SyntaxTree
        end

        # Call-site annotation: the body expression is returned unchanged.
        let st1 = jlexpand("Base.@assume_effects :foldable foo(xxx)")
            @test JS.head(st1) === :call
            @test JS.sourcetext(st1[1]) == "foo"
            @test JS.sourcetext(st1[2]) == "xxx"
        end

        # Multiple settings, including negation and shortcuts.
        let st1 = jlexpand("Base.@assume_effects :total !:nothrow foo(xxx)")
            @test JS.head(st1) === :call
            @test JS.sourcetext(st1[2]) == "xxx"
        end

        # Declaration form (no body): expands to a no-op placeholder.
        let st1 = jlexpand("Base.@assume_effects :foldable")
            @test JS.head(st1) === :value
        end
    end

    @testset "validation" begin
        # Zero-argument form: report via sink, recover with `nothing`.
        let diags = collect_macro_diagnostics() do
                jlexpand("Base.@assume_effects")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("at least one argument is required", d.msg)
        end

        # Unknown setting name (in non-final position) surfaces as Error severity
        # via the sink. Effects metadata doesn't affect LSP analyses, so the body
        # still expands normally.
        let diags = collect_macro_diagnostics() do
                jlexpand("Base.@assume_effects :badname foo()")
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("unrecognized effect setting `:badname`", d.msg)
        end

        # Setting in non-final position must look like a setting form — Error via sink.
        for bad in ("42", "\"foldable\"", "foo()")
            let diags = collect_macro_diagnostics() do
                    jlexpand("Base.@assume_effects $bad foo()")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("expected an effect setting", d.msg)
            end
        end

        # `:nortcall` and `:consistent_overlay` are not accepted as standalone
        # inputs — they're internal-only (set via shortcuts).
        for setting in (":nortcall", ":consistent_overlay")
            let diags = collect_macro_diagnostics() do
                    jlexpand("Base.@assume_effects $setting foo()")
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("unrecognized effect setting", d.msg)
            end
        end

        # An unrecognized last argument is treated as a body (call-site
        # annotation), not as a typo'd setting — matches Base's behavior.
        @test jlexpand("Base.@assume_effects :foldable badname") isa SyntaxTree
    end

    @testset "all recognized settings accepted" begin
        for setting in (":consistent", ":effect_free", ":nothrow",
                        ":terminates_globally", ":terminates_locally",
                        ":notaskstate", ":inaccessiblememonly",
                        ":noub", ":noub_if_noinbounds",
                        ":foldable", ":removable", ":total")
            @test jlexpand("Base.@assume_effects $setting f() = 1") isa SyntaxTree
            # Negated form should also be accepted.
            @test jlexpand("Base.@assume_effects !$setting f() = 1") isa SyntaxTree
        end
    end

    @testset "binding resolution preserves provenance" begin
        # The whole point of the new-style stub: identifiers inside the body
        # must keep accurate byte ranges so downstream LSP analyses can accept
        # them as user-written via `is_from_user_ast`.
        let res = jlresolve("g() = Base.@assume_effects :foldable sin(xxx)")
            assert_binding_provenance(res, :global, "xxx")
        end
    end
end

module static_eval_module
const STATIC_COND_FLAG = true
const STATIC_BINDINGS = (:Int, :Bool)
end

module static_macro_module
using JETLSCore: BS, JL, JS, SyntaxTree
const STATIC_COND_FLAG = false
function var"@static_condition"(ctx::BS.MacroContext)
    return JL.@ast(ctx, ctx.macrocall, true::value)
end
function var"@wrapped_static"(ctx::BS.MacroContext, ex::SyntaxTree)
    mc = ctx.macrocall::SyntaxTree
    src = BS.sourceref(mc)
    sc = BS.SyntaxContext(nothing, nothing, BS.edition(mc), false)
    return JL.@ast(ctx, mc, [:macrocall(src; context=sc)
        "@static"::identifier ex])
end
function var"@generated_static"(ctx::BS.MacroContext)
    mc = ctx.macrocall::SyntaxTree
    sc = BS.SyntaxContext(nothing, nothing, BS.edition(mc), false)
    src = SyntaxTree(:tombstone, nothing, nothing, BS.sourceref(mc), sc)
    return JL.@ast(ctx, src, [:macrocall
        "@static"::identifier
        [:?
            "STATIC_COND_FLAG"::identifier
            true::value
            false::value]])
end
end

module static_caller_module
using ..static_macro_module: @generated_static, @static_condition, @wrapped_static
const STATIC_COND_FLAG = true
end

@testset "@static" begin
    @testset "macro expansion" begin
        # Taken `if` branch survives as its source block; the dropped branch and the
        # condition disappear at expansion time.
        let st1 = jlexpand("@static if true; sin(xxx); end")
            @test JS.head(st1) === :block
            @test JS.sourcetext(st1[1]) == "sin(xxx)"
        end

        # No `else` and a false condition: expands to `nothing`, like Base.
        let st1 = jlexpand("@static if false; aaa; end")
            @test JS.head(st1) === :value
        end

        # `elseif` chains keep folding until a branch is taken.
        let st1 = jlexpand("@static if false; aaa; elseif true; bbb; else; ccc; end")
            @test JS.head(st1) === :block
            @test JS.sourcetext(st1[1]) == "bbb"
        end
        let st1 = jlexpand("@static if false; aaa; elseif false; bbb; else; ccc; end")
            @test JS.head(st1) === :block
            @test JS.sourcetext(st1[1]) == "ccc"
        end

        # Ternary forms, including right-nested chains.
        let st1 = jlexpand("@static true ? aaa : bbb")
            @test JS.sourcetext(st1) == "aaa"
        end
        let st1 = jlexpand("@static false ? aaa : true ? bbb : ccc")
            @test JS.sourcetext(st1) == "bbb"
        end

        # `&&` / `||` short-circuit forms, including right-nested chains.
        let st1 = jlexpand("@static true && sin(xxx)")
            @test JS.head(st1) === :call
            @test JS.sourcetext(st1) == "sin(xxx)"
        end
        let st1 = jlexpand("@static false && sin(xxx)")
            @test JS.head(st1) === :value
            @test st1.value === false
        end
        let st1 = jlexpand("@static true || sin(xxx)")
            @test JS.head(st1) === :value
            @test st1.value === true
        end
        let st1 = jlexpand("@static false || false || sin(xxx)")
            @test JS.head(st1) === :call
            @test JS.sourcetext(st1) == "sin(xxx)"
        end

        # A direct call evaluates in its base context module.
        let st1 = jlexpand(static_eval_module, "@static STATIC_COND_FLAG ? aaa : bbb")
            @test JS.sourcetext(st1) == "aaa"
        end

        # For an `@static` emitted by another macro, the immediate hygiene layer is
        # the defining module, but `__module__` semantics require the caller's base
        # layer.
        let code = "@wrapped_static STATIC_COND_FLAG ? caller_branch : macro_branch"
            st1 = jlexpand(static_caller_module, code; recursive=false)
            sc = st1.context::BS.SyntaxContext
            @test BS.syntax_module(st1) === static_macro_module
            @test BS.base_layer(sc).mod === static_caller_module
            st1 = jlexpand(static_caller_module, code)
            @test JS.sourcetext(st1) == "caller_branch"
        end

        # A condition generated by the wrapper carries the wrapper's intermediate
        # layer, but legacy `@static` still evaluates it in the caller module.
        let code = "@generated_static"
            st1 = jlexpand(static_caller_module, code; recursive=false)
            cond = st1[2][1]
            sc = cond.context::BS.SyntaxContext
            @test BS.syntax_module(cond) === static_macro_module
            @test BS.base_layer(sc).mod === static_caller_module
            st1 = jlexpand(static_caller_module, code)
            @test JS.head(st1) === :value
            @test st1.value === true
        end
    end

    @static if VERSION >= v"1.14-"
        @testset "new-style condition macros" begin
            let diags = collect_macro_diagnostics() do
                    st1 = jlexpand(static_caller_module, "@static if @static_condition(); aaa(); end")
                    @test JS.head(st1) === :block
                    @test JS.sourcetext(st1[1]) == "aaa()"
                end
                @test isempty(diags)
            end
        end
    end

    @testset "closure conditions" begin
        # This requires native code execution of conditions for v1.12&v1.13 compatibility
        for (condition, taken, dropped) in (
                ("all(s -> isdefined(Core, s), STATIC_BINDINGS)", "aaa()", "bbb()"),
                ("any(s -> !isdefined(Core, s), STATIC_BINDINGS)", "bbb()", "aaa()"),
                ("let flag = STATIC_COND_FLAG; any(_ -> flag, STATIC_BINDINGS); end",
                 "aaa()", "bbb()"),
            )
            code = "@static if $condition; aaa(); else; bbb(); end"
            diags = collect_macro_diagnostics() do
                st1 = jlexpand(static_eval_module, code)
                @test JS.head(st1) === :block
                @test JS.sourcetext(st1[1]) == taken
                @test JS.byte_range(st1[1]) == source_range(code, taken)
            end
            d = only(diags)
            @test d.code == JETLSCore.CONTROL_INACTIVE_CODE
            @test occursin(dropped, JS.sourcetext(d.node))
        end
    end

    @testset "inactive branch hints" begin
        # Each dropped branch is reported as `control/inactive` at Hint
        # severity so clients can gray it out.
        let diags = collect_macro_diagnostics() do
                jlexpand("@static if false; aaa; else; bbb; end")
            end
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Hint
            @test d.code == JETLSCore.CONTROL_INACTIVE_CODE
            @test occursin("Inactive `@static` branch", d.msg)
            @test occursin("`false`", d.msg)
            @test occursin("aaa", JS.sourcetext(d.node))
            @test !occursin("bbb", JS.sourcetext(d.node))
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("@static if true; aaa; else; bbb; end")
            end
            d = only(diags)
            @test d.code == JETLSCore.CONTROL_INACTIVE_CODE
            @test occursin("`true`", d.msg)
            @test !occursin("aaa", JS.sourcetext(d.node))
            @test occursin("bbb", JS.sourcetext(d.node))
        end

        # No `else` and a false condition: the then-block is still inactive.
        let diags = collect_macro_diagnostics() do
                jlexpand("@static if false; aaa; end")
            end
            @test occursin("aaa", JS.sourcetext(only(diags).node))
        end

        # Fully taken conditional: nothing is dropped, nothing is reported.
        for code in ("@static if true; aaa; end", "@static true && sin(xxx)")
            @test isempty(collect_macro_diagnostics() do
                jlexpand(code)
            end)
        end

        # `elseif` chains report once per dropped segment.
        let diags = collect_macro_diagnostics() do
                jlexpand("@static if false; aaa; elseif true; bbb; else; ccc; end")
            end
            @test length(diags) == 2
            @test occursin("aaa", JS.sourcetext(diags[1].node))
            @test occursin("ccc", JS.sourcetext(diags[2].node))
        end

        # Taking an early branch drops the whole remaining chain — including
        # conditions that were consequently never evaluated — as one range.
        let diags = collect_macro_diagnostics() do
                jlexpand("@static if true; aaa; elseif undefined_var_xyz; bbb; end")
            end
            d = only(diags)
            @test d.code == JETLSCore.CONTROL_INACTIVE_CODE
            @test occursin("undefined_var_xyz", JS.sourcetext(d.node))
            @test occursin("bbb", JS.sourcetext(d.node))
        end

        # Short-circuit and ternary forms.
        let diags = collect_macro_diagnostics() do
                jlexpand("@static false && sin(xxx)")
            end
            @test occursin("sin(xxx)", JS.sourcetext(only(diags).node))
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("@static true || sin(xxx)")
            end
            @test occursin("sin(xxx)", JS.sourcetext(only(diags).node))
        end
        let diags = collect_macro_diagnostics() do
                jlexpand("@static true ? aaa : bbb")
            end
            @test occursin("bbb", JS.sourcetext(only(diags).node))
        end
    end

    @testset "validation" begin
        # Non-conditional argument: Base throws `ArgumentError("invalid @static
        # macro")`; report via sink and flow the argument through.
        let diags = collect_macro_diagnostics() do
                @test JS.head(jlexpand("@static foo(xxx)")) === :call
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("invalid `@static` macro", d.msg)
        end

        # Zero arguments and 2+ arguments fall through to the variadic fallback.
        for code in ("@static", "@static true extra")
            let diags = collect_macro_diagnostics() do
                    jlexpand(code)
                end
                @test length(diags) == 1
                d = only(diags)
                @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
                @test occursin("invalid `@static` macro", d.msg)
            end
        end

        # Unevaluable condition: report via sink and recover with the runtime
        # conditional so the condition and both branches reach scope analysis.
        let diags = collect_macro_diagnostics() do
                st1 = jlexpand("@static if undefined_var_xyz; aaa; else; bbb; end")
                @test JS.head(st1) === :if
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("failed to evaluate condition", d.msg)
        end

        # Non-`Bool` condition: same recovery shape.
        let diags = collect_macro_diagnostics() do
                @test JS.head(jlexpand("@static if 1; aaa; end")) === :if
            end
            @test length(diags) == 1
            d = only(diags)
            @test d.severity == JETLSCore.LSP.DiagnosticSeverity.Error
            @test occursin("did not evaluate to a `Bool`", d.msg)
        end
    end

    @testset "binding resolution preserves provenance" begin
        # The taken branch keeps byte-accurate provenance; identifiers in the
        # dropped branch vanish from the analysis entirely.
        let res = jlresolve(
                "staticfunc() = @static VERSION ≥ v\"1.0\" ? sin(xxx) : cos(yyy)")
            assert_binding_provenance(res, :global, "xxx")
            assert_no_binding(res, :global, "yyy")
        end
    end

    @testset "runtime semantics" begin
        @test jleval("@static true ? 1 : 2") === 1
        @test jleval("@static false ? 1 : 2") === 2
        @test jleval("@static true && 3") === 3
        @test jleval("@static false && 3") === false
        @test jleval("@static true && false && 3") === false
        @test jleval("@static true || 3") === true
        @test jleval("@static false || true || 3") === true
        @test jleval("@static false || 3") === 3
        @test jleval("@static if false; 1; elseif true; 2; else; 3; end") === 2
        # The dropped branch must never reach lowering: `break` outside a loop
        # would fail to lower if it survived expansion.
        @test jleval("@static if true; :taken; else; break; end") === :taken
    end
end

end # module test_jl_syntax_macros
