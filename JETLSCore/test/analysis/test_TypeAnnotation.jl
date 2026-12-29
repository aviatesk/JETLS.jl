module test_type_annotation

using Test
using HierarchicalTestSets
using JETLSCore
using JETLSCore: CC, JL, JS
using JETLSCore.TypeAnnotation
using JETLSCore.TypeAnnotation: get_inferrable_tree, infer_toplevel_tree
using LinearAlgebra: LinearAlgebra

module type_annotate_module
# Helper for closure-argument-refinement tests: a user higher-order function the
# `PartialOpaque` gets const-prop forwarded into.
callback(f, x) = f(x)
forward_callback(f, x) = callback(f, x)
# Side-effect-only iteration helper mirroring `JETLSCore.traverse`'s shape (worklist
# mutation, callback result discarded).
function eachint(f, xs::Vector{Int})
    stack = copy(xs)
    while !isempty(stack)
        f(pop!(stack))
    end
    return nothing
end
# Callees for the test of the arguments that force const-prop'.
constprop_struct(s::Some{Symbol}, n::Int) = (s.value, n)
constprop_symbol(x::Symbol, n::Int) = (x, n)
end

module type_annotate_test_module
using Test
end

# Run the full TypeAnnotation pipeline through its exported driver and return
# `(fi, ctx)` for the toplevel containing byte 1 — i.e. the *first* top-level
# statement in `code`. The tests below either pass single-toplevel snippets
# (the common case) or place the statement under test first. `fi` is returned
# so tests can use `xy_to_offset` etc. against the source.
function type_annotate(
        code::AbstractString, context_module::Module = type_annotate_module;
        reuse_native_inference::Bool = false
    )
    fi = JETLSCore.FileInfo(1, code, @__FILE__; cache_tree0 = true)
    st0_top = JETLSCore.build_syntax_tree(fi)
    ctx = build_inferred_context_for_range(st0_top, context_module, 1:1;
        reuse_native_inference)
    @test ctx !== nothing
    JETLSCore.check_syntax_tree0(fi)
    return fi, ctx
end

# Byte range of the literal substring `s` inside `code`, in `JS.byte_range`
# coordinates. Tests use ASCII so char and byte indices coincide.
range_of(code::AbstractString, s::AbstractString) =
    @something findfirst(s, code) error(lazy"`$s` is not found in $code")

# Walk the surface tree of `code` and return the byte range of the first
# encountered node of the given `kind`. Use this when you need the exact
# `JS.byte_range` of a kind whose source includes leading trivia (e.g.
# `:comparison` in tail position swallows the space between `return` and the
# first operand) — `findfirst`-based `range_of` mismatches in those cases.
function range_of_kind(code::AbstractString, kind::Symbol)
    fi = JETLSCore.FileInfo(1, code, @__FILE__)
    st0_top = JETLSCore.build_syntax_tree(fi)
    return @something JETLSCore.traverse(st0_top) do node::JETLSCore.SyntaxTree
        JS.head(node) === kind || return nothing
        return JETLSCore.TraversalReturn(JS.byte_range(node); terminate=true)
    end error(lazy"no surface node of kind $kind in $code")
end

# Convenience: query helpers strip Const wrappers via `widenconst` so tests
# don't need to special-case the constant-prop result on simple literals.
widenconst(typ) = CC.widenconst(@something typ return nothing)

# Walk the surface tree, query `get_type_for_range` at every node whose
# source text matches `text`, and return the resulting types. Use this to
# assert that **every** occurrence of an identifier (or expression) gets
# an annotation, not just the first one.
function query_all_types(fi::JETLSCore.FileInfo, ctx::InferredTreeContext, text::AbstractString)
    st0_top = JETLSCore.build_syntax_tree(fi)
    types = Any[]
    JETLSCore.traverse(st0_top) do node::JETLSCore.SyntaxTree
        if JS.sourcetext(node) == text
            push!(types, get_type_for_range(ctx, JS.byte_range(node)))
        end
        return nothing
    end
    return types
end

@testset "build_inferred_context_for_range cache" begin
    code = """
    function add_one(x::Int)
        y = x + 1
        y
    end
    function add_two(z::Int)
        z + 2
    end
    """
    cache = JETLSCore.InferredContextCache()
    fi = JETLSCore.FileInfo(1, code, @__FILE__; inferred_context_cache=cache, cache_tree0 = true)
    st0_top = JETLSCore.build_syntax_tree(fi)
    rng1 = range_of(code, "x + 1")
    rng2 = range_of(code, "y")
    tree1 = @something JETLSCore.lowerable_toplevel_at(st0_top, first(rng1)) error("missing tree")
    ctx1 = build_inferred_context_for_range(st0_top, type_annotate_module, rng1; cache)
    ctx2 = build_inferred_context_for_range(st0_top, type_annotate_module, rng2; cache)
    ctx1_tree = build_inferred_context_for_tree(tree1, type_annotate_module; cache)
    @test ctx1 !== nothing
    @test get_type_for_range(ctx1, rng1) === Int
    @test ctx1 === ctx2
    @test ctx1 === ctx1_tree
    @test get_type_for_range(ctx2, rng2) === Int
    @test length(JETLSCore.load(cache)) == 1
    rng4 = rng3 = range_of(code, "z + 2")
    ctx3 = build_inferred_context_for_range(st0_top, type_annotate_module, rng3; cache)
    @test ctx3 !== nothing
    @test get_type_for_range(ctx3, rng3) === Int
    @test ctx3 !== ctx1
    @test length(JETLSCore.load(cache)) == 2
    # Without `cache`, the same range is rebuilt instead of reusing `ctx3`.
    ctx4 = build_inferred_context_for_range(st0_top, type_annotate_module, rng4)
    @test ctx4 !== nothing
    @test get_type_for_range(ctx4, rng4) === Int
    @test ctx4 !== ctx3
    @test length(JETLSCore.load(cache)) == 2
    JETLSCore.check_syntax_tree0(fi)
end

@testset "build_inferred_context_for_range declaration-only forms" begin
    for code in ("using Base\n", "import Base: map\n", "export foo, bar\n",
                 "public baz\n", "abstract type AT end\n", "primitive type PT 8 end\n")
        cache = JETLSCore.InferredContextCache()
        fi = JETLSCore.FileInfo(1, code, @__FILE__; inferred_context_cache=cache, cache_tree0 = true)
        st0_top = JETLSCore.build_syntax_tree(fi)
        tree = @something JETLSCore.lowerable_toplevel_at(st0_top, 1) error("missing tree")
        tree_ctx = build_inferred_context_for_tree(tree, type_annotate_module; cache)
        range_ctx = build_inferred_context_for_range(
            st0_top, type_annotate_module, JS.byte_range(tree); cache)
        @test tree_ctx === nothing
        @test range_ctx === nothing
        @test isempty(JETLSCore.load(cache))
        JETLSCore.check_syntax_tree0(fi)
    end

    let code = """
        struct Point
            x::Int
            Point(x::Int) = new(x + 1)
        end
        """
        cache = JETLSCore.InferredContextCache()
        fi = JETLSCore.FileInfo(1, code, @__FILE__; inferred_context_cache=cache, cache_tree0 = true)
        st0_top = JETLSCore.build_syntax_tree(fi)
        tree = @something JETLSCore.lowerable_toplevel_at(st0_top, 1) error("missing tree")
        tree_ctx = build_inferred_context_for_tree(tree, type_annotate_module; cache)
        range_ctx = build_inferred_context_for_range(
            st0_top, type_annotate_module, JS.byte_range(tree); cache)
        @test tree_ctx !== nothing
        @test range_ctx === tree_ctx
        @test length(JETLSCore.load(cache)) == 1
        JETLSCore.check_syntax_tree0(fi)
    end
end

@testset HierarchicalTestSet "get_inferrable_tree" begin
    # `iterate_toplevel_tree` walks each top-level expression independently;
    # `get_inferrable_tree` is invoked once per thunk. Verify it lowers all
    # of them, not just the first.
    @testset "valid input returns inferrable tree for each thunk" begin
        let code = """
            let x = 1
                x
            end
            function add_one(y::Int)
                y + 1
            end
            const C = 42
            """
            fi = JETLSCore.FileInfo(1, code, @__FILE__; cache_tree0 = true)
            st0_top = JETLSCore.build_syntax_tree(fi)
            results = []
            world = Base.get_world_counter()
            JETLSCore.iterate_toplevel_tree(st0_top) do st0::JETLSCore.SyntaxTree
                r = get_inferrable_tree(st0, Main, world)
                r === nothing || push!(results, (; r..., st0))
                return nothing
            end
            @test length(results) == 3
            for (; ctx3, st3, st0) in results
                @test ctx3 isa JL.VariableAnalysisContext
                @test st3 isa JETLSCore.SyntaxTree
                @test infer_toplevel_tree(ctx3, st3, st0, @__MODULE__).toptree isa JETLSCore.SyntaxTree
            end
            JETLSCore.check_syntax_tree0(fi)
        end
    end

    # Lowering errors (e.g. undefined macros) are reported as `nothing` so
    # callers don't need to wrap every call in `try`.
    @testset "lowering failure returns nothing" begin
        let code = "@__undefined_macro_for_test__ xyz"
            fi = JETLSCore.FileInfo(1, code, @__FILE__; cache_tree0 = true)
            st0_top = JETLSCore.build_syntax_tree(fi)
            world = Base.get_world_counter()
            JETLSCore.iterate_toplevel_tree(st0_top) do st0::JETLSCore.SyntaxTree
                @test isnothing(get_inferrable_tree(st0, @__MODULE__, world))
                return nothing
            end
            JETLSCore.check_syntax_tree0(fi)
        end
    end
end

@testset HierarchicalTestSet "Inference accuracy and robustness" begin
    # Method bodies are inferred as their own anonymous thunks: argtypes are
    # resolved from the lowered svec, no full-analysis-defined `Method` is
    # required for the body's user-named slots.
    @testset "annotates non-kwarg method body" begin
        let code = """
            function add_one(x::Int)
                x + 1
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "x + 1"))) === Int
        end
    end

    @testset "does not bottom on static-parameter method body" begin
        let code = """
            function copy_parametric(a::Vector{T}) where {T}
                _ = copy(a)
                return 0
            end
            """
            _, ctx = type_annotate(code)
            copy_type = widenconst(get_type_for_range(ctx, range_of(code, "copy(a)")))
            @test copy_type !== Union{}
            @test widenconst(get_type_for_range(ctx, range_of_kind(code, :function))) === Int
        end
    end

    @testset "closes free typevars in method signature types" begin
        let code = """
            function issue768(a::Vector{Int}, b::Vector, c::Vector{T}) where {T}
                _ = length(a)
                _ = length(b)
                _ = length(c)
                return 0
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(a)"))) === Int
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(b)"))) === Int
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(c)"))) === Int
        end

        let code = """
            dependent_bound(c::Vector{S}) where {T<:Real,S<:T} = length(c)
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(c)"))) === Int
        end

        let code = """
            diagonal_nested(x::Vector{T}, y::Vector{T}) where {T<:Real} =
                (length(x), length(y))
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(x)"))) === Int
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(y)"))) === Int
        end

        let code = """
            diagonal_bare(x::T, y::T) where {T<:Union{Float32,Float64}} = x + y
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "x + y"))) === Union{Float32,Float64}
        end

        let code = """
            mixed_diagonal(x::X, y::Vector{X}) where {X<:Union{Float32,Float64}} =
                (x, length(y), eltype(y))
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "length(y)"))) === Int
            eltype_type = widenconst(get_type_for_range(ctx, range_of(code, "eltype(y)")))
            @test eltype_type !== Any
            @test eltype_type <: Type
        end
    end

    @testset "`@generated` function with interpolation" begin
        type_annotate("@generated gen(x) = :(x + \$(1 + 2))")
        let code = """
            function gen(x)
                if @generated
                    :(x + \$(1 + 2))
                else
                    3 + 4
                end
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "3 + 4"))) === Int
        end
    end

    @testset "vararg argument is typed as a tuple" begin
        for (code, expected) in (
                ("f(x...) = (x,)", Tuple),
                ("f(n::Int, x::Int...) = (x,)", Tuple{Vararg{Int}}),
                ("f(n::Int, x::Int...; k::Int=1) = (x,)", Tuple{Vararg{Int}}),
                ("f(x::Vararg{Int,2}) = (x,)", Tuple{Int,Int}),
                ("f(x::Vararg{T,N}) where {T,N} = (x,)", Tuple),
                ("f(x::Vector{T}...) where T = (x,)", Tuple{Vararg{Vector}}),
                # `T` may be abstract, so the values may have different types
                ("f(::Type{T}, x::T...) where T<:Real = (x,)", Tuple{Vararg{Real}}),
                ("f(x::Vararg{Union{},2}) = (x,)", Any))
            @testset "$code" begin
                _, ctx = type_annotate(code)
                x = last(range_of(code, "(x,)")) - 2
                @test widenconst(get_type_for_range(ctx, x:x)) == expected
            end
        end
        let code = "f(n::Int, x::Int...) = n + x[1]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "x[1]"))) === Int
            @test widenconst(get_type_for_range(ctx, range_of(code, "n + x[1]"))) === Int
        end
    end

    @testset "vararg argument of a closure is typed as a tuple" begin
        for (code, expected) in (
                ("f() = (x...) -> (x,)", Tuple),
                ("f() = (x::Int...) -> (x,)", Tuple{Vararg{Int}}),
                ("f() = (x::Vararg) -> (x,)", Tuple),
                ("f() = (x::Vararg{Int}) -> (x,)", Tuple{Vararg{Int}}),
                ("f() = (x::Vararg{Int,2}) -> (x,)", Tuple{Int,Int}),
                ("f(n::Int) = (y::Int, x::Vararg{Int,2}) -> (x,)", Tuple{Int,Int}),
                ("f() = (g(x::Vararg{Int,2}) = (x,); g(1, 2))", Tuple{Int,Int}),
                ("f(xs, ys) = map(xs, ys) do x::Vararg{Int,2}; (x,); end", Tuple{Int,Int}),
                # Unannotated element types are refined at the call site
                ("f() = map((y, x::Vararg{Any,2}) -> (x,), [1.0], [1], [true])", Tuple{Int,Bool}))
            @testset "$code" begin
                _, ctx = type_annotate(code)
                x = last(range_of(code, "(x,)")) - 2
                @test widenconst(get_type_for_range(ctx, x:x)) == expected
            end
        end
        # The argument itself must not get the type of its single value
        let code = "f() = (x::Vararg{Int,1}) -> (x,)"
            _, ctx = type_annotate(code)
            x = first(range_of(code, "x::"))
            @test get_type_for_range(ctx, x:x) === nothing
        end
    end

    @testset "closure that may not take the given number of arguments" begin
        for (closure, call, expected) in (
                # `Core.Vararg` isn't recognized as a vararg argument
                ("g(x::Core.Vararg{Int,2}) = x", "g(1, 2)", Any),
                ("g(x::Core.Vararg{Int,2}) = x", "g(v...)", Any),
                ("g(x::Core.Vararg{Int}) = x", "g(1)", Any),
                # The type of the argument is unknown
                ("g(x::typeof(y)) = x", "g(1, 2)", Any),
                ("g(x::typeof(y)) = x", "g(1)", Int),
                # These calls are known to throw
                ("g(x) = x", "g(1, 2)", Union{}),
                ("g(x, xs...) = x", "g()", Union{}))
            @testset "$closure; $call" begin
                code = "f(y, n::Int, v::Vector{Int}) = ($closure; z = n + 1; ($call, z))"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, call))) === expected
                expected === Union{} && continue
                @test widenconst(get_type_for_range(ctx, range_of(code, "n + 1"))) === Int
            end
        end
        let code = "f() = (x::Core.Vararg{Int}) -> (x,)"
            _, ctx = type_annotate(code)
            x = last(range_of(code, "(x,)")) - 2
            @test get_type_for_range(ctx, x:x) === nothing
        end
    end

    # Those that Julia couldn't define here are typed as `Any`, and the rest of the code is
    # still inferred (aviatesk/JETLS.jl#1149).
    @testset "`ccall` and `@cfunction`" begin
        let code = """
            function call_foo(ptr::Ptr{Cvoid})
                res = ccall(:foo, Ptr{Cvoid}, (Ptr{Cvoid},), ptr)
                return res
            end
            """
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "res")) === Ptr{Cvoid}
        end

        let code = """
            function call_foo(ptr::Ptr{Cvoid}, n::Int)
                res = ccall(:foo, Ptr{UndefinedType}, (Ptr{UndefinedType}, Int), ptr, n)
                succ = n + 1
                return res, succ
            end
            """
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "res")) === Any
            @test widenconst(get_type_for_range(ctx, range_of(code, "succ"))) === Int
        end

        let code = """
            function copyto_ptr!(dst::Ptr{T}, src::Ptr{T}, n::Int) where T
                res = ccall(:memmove, Ptr{T}, (Ptr{T}, Ptr{T}, Csize_t), dst, src, n)
                succ = n + 1
                return res, succ
            end
            """
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "res")) === Any
            @test widenconst(get_type_for_range(ctx, range_of(code, "succ"))) === Int
        end

        let code = """
            function typeof_ptrs(ptr::Ptr{T}, xs::Vector{Int}) where T
                return map(xs) do x
                    res = ccall(:jl_typeof, Ptr{T}, (Ptr{T},), ptr)
                    succ = x + 1
                    return res, succ
                end
            end
            """
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "res")) === Any
            @test widenconst(get_type_for_range(ctx, range_of(code, "succ"))) === Int
        end

        let code = """
            let n = 1
                res = @cfunction(identity, Ptr{Cvoid}, (Ptr{UndefinedType},))
                succ = n + 1
            end
            """
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "res")) === Any
            @test get_type_for_range(ctx, range_of(code, "identity")) === nothing
            @test widenconst(get_type_for_range(ctx, range_of(code, "succ"))) === Int
        end

        let code = """
            function get_foo(n::Int)
                res = cglobal((:foo, Lib.libfoo))
                succ = n + 1
                return res, succ
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "succ"))) === Int
        end
    end

    # Kwarg lowering produces three `:method` 3-arg statements (kwbody,
    # public, kwcall); the user's body lives in kwbody and we expect its
    # user-named slots to resolve.
    @testset "annotates kwarg method body" begin
        let code = """
            function sum_xs(xs::Vector{Int}; init::Int = 0)
                s = init + xs[1]
                s
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "init + xs[1]"))) === Int
        end
    end

    # Single-method local closures are converted to `OpaqueClosure` form via
    # `rewrite_local_closures_to_opaque` before `convert_closures`, so CC
    # resolves both the body and the call site precisely (synthetic-struct
    # closures would collapse both to `Any` since their type isn't materialized
    # in `context_module`).
    @testset "annotates closure" begin
        let code = """
            function with_closure(xs::Vector{Int})
                inner(y::Int) = y * 2
                inner(xs[1])
            end
            """
            _, ctx = type_annotate(code)
            @testset "body" begin
                @test widenconst(get_type_for_range(ctx, range_of(code, "y * 2"))) === Int
            end
            @testset "closure call from outer body" begin
                @test widenconst(get_type_for_range(ctx, range_of(code, "inner(xs[1])"))) === Int
            end
            # `type_for_funcdef` walks `:opaque_closure_method` (mirroring its `:method`
            # branch) so the funcdef's byte range surfaces the OC body's return type.
            @testset "funcdef byte range" begin
                rng = range_of(code, "inner(y::Int) = y * 2")
                @test widenconst(get_type_for_range(ctx, rng)) === Int
            end
        end

        # Captured variables flow through the OC's env tuple; the body's
        # `getfield(self, i)` access (emitted by `convert_closures` in opaque
        # mode) resolves precisely from CC's PartialOpaque env type.
        @testset "captured variable in closure body" begin
            let code = """
                function with_capture(xs::Vector{Int})
                    factor = 10
                    inner(y::Int) = y * factor
                    inner(xs[1])
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "y * factor"))) === Int
            end
        end

        @testset "outer static parameter captured by closure" begin
            let code = """
                function with_static_capture(x::T) where T<:Int
                    inner(y::T) = x + y
                    inner(x)
                end
                """
                _, ctx = type_annotate(code)
                # The signature-view body can't recover the outer static parameter bound.
                @test_broken widenconst(get_type_for_range(ctx, range_of(code, "x + y"))) === Int
                @test widenconst(get_type_for_range(ctx, range_of(code, "inner(x)"))) === Int
            end
        end

        # Multiple captures of different types — the OC's env tuple keeps each
        # capture's type independently; integer-positional access in the body
        # resolves each precisely.
        @testset "multiple captures of different types" begin
            let code = """
                function multi_cap(xs::Vector{Int})
                    a = 1
                    b = 2.0
                    inner(y::Int) = y + a + b
                    inner(xs[1])
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "y + a + b"))) === Float64
                @test widenconst(get_type_for_range(ctx, range_of(code, "inner(xs[1])"))) === Float64
            end
        end

        # Nested closures: the inner closure is registered eagerly via
        # `Base.uncompressed_ir` walk of each outer OC's body, so by the time
        # CC's depth-first inference reaches the inner OC's call site, the
        # inner Method already has its citree mapping in `oc_body_trees`.
        @testset "nested closures (two levels)" begin
            let code = """
                function nested2(xs::Vector{Int})
                    function oc(x::Int)
                        ic(y::Int) = x + y
                        ic(2)
                    end
                    oc(xs[1])
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "x + y"))) === Int
                @test widenconst(get_type_for_range(ctx, range_of(code, "ic(2)"))) === Int
                @test widenconst(get_type_for_range(ctx, range_of(code, "oc(xs[1])"))) === Int
            end
        end

        # Two independent single-method closures in the same scope. The rewrite
        # fires for both and their OCs don't interfere (each gets its own LHS
        # binding), so each call site infers precisely.
        @testset "sibling closures (different names)" begin
            let code = """
                function siblings(xs::Vector{Int})
                    a(x::Int) = x + 1
                    b(x::Int) = x * 2
                    (a(xs[1]), b(xs[1]))
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "a(xs[1])"))) === Int
                @test widenconst(get_type_for_range(ctx, range_of(code, "b(xs[1])"))) === Int
            end
        end

        # Closure A captures a variable, closure B captures closure A. CC sees
        # B's env contain a `PartialOpaque` for A and dispatches A's call
        # precisely.
        @testset "closure capturing another closure" begin
            let code = """
                function chain(xs::Vector{Int})
                    x = 10
                    a(y::Int) = x + y
                    b(z::Int) = a(z) * 2
                    b(xs[1])
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "a(z) * 2"))) === Int
                @test widenconst(get_type_for_range(ctx, range_of(code, "b(xs[1])"))) === Int
            end
        end

        # Body annotations are always signature-based — same model as top-level method
        # bodies. Body inference uses the eager `most_general_argtypes(po.typ)`
        # specialization, and per-call-site specializations only update the call site
        # annotation (`finishinfer!`'s marker is consumed once at the eager `finishinfer!`
        # and skipped for subsequent dispatches). For untyped parameters the signature
        # itself is inferred as the join of observed call-site argtypes (see "Closure
        # argument-type refinement" in the `TypeAnnotation` module docstring) — still
        # deterministic (a join over the call-site set, not "last-write-wins"), so the
        # untyped multi-call shape below annotates the body at `Union{Float64, Int}`.
        @testset "closure body annotation is signature-based" begin
            let code = """
                function multi_call(xs::Vector{Float64}, ys::Vector{Int})
                    f(x) = 2 * x
                    (f(xs[1]), f(ys[1]))
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "2 * x"))) === Union{Float64, Int}
                @test widenconst(get_type_for_range(ctx, range_of(code, "f(xs[1])"))) === Float64
                @test widenconst(get_type_for_range(ctx, range_of(code, "f(ys[1])"))) === Int
            end
        end

        # Reassigned captures get boxed by `convert_closures` and the body
        # reads `Core.Box.contents::Any` — JL-side erasure that the rewrite
        # can't lift, so we just assert the resulting `Any`.
        @testset "reassigned captured variable boxes to Any" begin
            let code = """
                function box_reassign(xs::Vector{Int})
                    counter = 0
                    inner(y::Int) = (counter += y; counter)
                    inner(xs[1])
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "inner(xs[1])"))) === Any
            end
        end

        # Mutation outside the closure body that targets a captured variable
        # also forces boxing — same Box-erasure as the reassignment case.
        @testset "captured variable mutated after closure creation" begin
            # Take a dummy argument so the def signature and call expression
            # are distinguishable substrings — `range_of` would otherwise
            # match the def first.
            let code = """
                function box_outer_mut(xs::Vector{Int})
                    counter = 0
                    inner(_) = counter
                    counter += xs[1]
                    inner(nothing)
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "inner(nothing)"))) === Any
            end
        end

        # The box is an artifact of lowering, so its type must not be surfaced at the
        # variable or at the scope that declares it.
        @testset "box of a captured variable is not surfaced" begin
            for code in (
                    "f(xs::Vector{Int}) = let s = 0; foreach(x -> s += x, xs); s; end",
                    "function f(xs::Vector{Int}); let s = 0; foreach(x -> s += x, xs); s; end; end",
                    "function f(xs::Vector{Int}); z = let s = 0; foreach(x -> s += x, xs); s; end; z; end")
                @testset "$code" begin
                    fi, ctx = type_annotate(code)
                    @test get_type_for_range(ctx, range_of_kind(code, :let)) === nothing
                    @test query_all_types(fi, ctx, "s") == Any[nothing, Any, Any]
                end
            end
            let code = "f(b::Bool, xs::Vector{Int}) = if b; s = 0; foreach(x -> s += x, xs); 1.0; else; 2.0; end"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of_kind(code, :if))) === Float64
            end
            let code = "function f(s::Int); foreach(x -> s += x, [1]); s; end"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "s"))) === Int
            end
            let code = "function f(xs::Vector{Int}); s = 0; foreach(x -> s = x, xs); s; end"
                fi, ctx = type_annotate(code)
                @test query_all_types(fi, ctx, "s") == Any[nothing, nothing, Any]
            end
            let code = "function f(); s = Core.Box(1); s; end"
                fi, ctx = type_annotate(code)
                @test widenconst.(query_all_types(fi, ctx, "s")) == Any[Core.Box, Core.Box]
            end
        end

        # Closures with `::RT` annotation: the rewrite preserves the lambda's
        # return-type assertion (we pass the entire `lambda` subtree into
        # `:_opaque_closure`), so JL's `convert_closures` keeps the
        # body-level typeassert. The call site here flows the `PartialOpaque`
        # directly without a `widenconst` boundary, so the precise rt comes
        # from `abstract_call_opaque_closure`'s body inference, independent of
        # any refinement to `PartialOpaque.typ`.
        @testset "closure with return type annotation" begin
            let code = """
                function with_rt_annot(xs::Vector{Float64})
                    f(y)::Float64 = xs[1] + y
                    f(2.0)
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "f(2.0)"))) === Float64
            end
            let code = """
                function with_rt_annot(xs::Vector{Float64})
                    f(y)::Int = xs[1] + y
                    f(2.0)
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "f(2.0)"))) === Int
            end
            # `::typeof(captured)` resolves through the OC's env tuple, so the
            # return type assertion still infers precisely.
            let code = """
                function with_computed_rt(xs::Vector{Float64})
                    x = xs[1]
                    f(y)::typeof(x) = x + y
                    f(2.0)
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "f(2.0)"))) === Float64
            end
        end

        # Self-referencing closures need boxing for the self capture (the
        # binding has no value at OC construction time), and `Box.contents`
        # is `::Any` — same JL-side erasure as the reassigned-capture case,
        # also present for native closures, so we just assert the `Any`.
        @testset "self-recursive closure" begin
            let code = """
                function self_rec()
                    fact(n::Int)::Int = n <= 1 ? 1 : n * fact(n - 1)
                    fact(5)
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "fact(5)"))) === Any
            end
        end

        # Multi-method local closures fall through to JL's synthetic struct
        # path, but `infer_toplevel_tree` skips `Core.eval`, so the synthetic
        # type never reaches `context_module` and the call collapses. Lifting
        # this needs sandbox-materialization on the JETLS side — broken until.
        @testset "multi-method local closure" begin
            let code = """
                function with_multi_method(x::Int)
                    f(y::Int) = y + 1
                    f(y::String) = string(y, "!")
                    f(x)
                end
                """
                _, ctx = type_annotate(code)
                @test_broken widenconst(get_type_for_range(ctx, range_of(code, "f(x)"))) === Int
            end
        end

        @testset "name of a later method definition" begin
            let code = "function f(x::Int); g(y::String) = y; g(y::Int) = x + y; g(x); end"
                _, ctx = type_annotate(code)
                rng = first(range_of(code, "g(y::Int)"))
                @test get_type_for_range(ctx, rng:rng) === nothing
            end
        end

        @testset "do-block as closure argument to map" begin
            # Typed `do x::Int`: `ASTTypeAnnotator`'s override of
            # `abstract_eval_new_opaque_closure` refines `PartialOpaque.typ`'s
            # rt from `OC{argt, T} where T` to `OC{argt, Int}`. The resulting
            # `Generator{Vector{Int}, OC{argt, Int}}` is fully concrete, so
            # the OC's rt also survives `Base._collect`'s
            # `Compiler.return_type(first, …)` probe and sizes the result
            # vector to `Vector{Int}`. The override is JETLS-only because the
            # refinement is IPO-unsound for upstream Julia (`typeof(oc)`'s `R`
            # is fixed at construction by `rt_ub`, not the body's actual
            # return); see JuliaLang/julia#61718.
            let code = """
                function with_do_typed(xs::Vector{Int})
                    map(xs) do x::Int
                        x * 2
                    end
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "x * 2"))) === Int
                map_call = range_of(code, "map(xs) do x::Int\n        x * 2\n    end")
                @test widenconst(get_type_for_range(ctx, map_call)) === Vector{Int}
            end

            # Untyped `do x`: pass 1 observes the OC being called with `Int` inside
            # `map`'s `collect` chain (the `PartialOpaque` survives there via
            # `PartialStruct{Generator}` forwarding) and pass 2 re-infers the body
            # against the refined `Tuple{Int}` signature, so `x * 2` annotates as `Int`.
            # The refined rt then makes `Generator{Vector{Int}, OC{Tuple{Int}, Int}}`
            # concrete enough for `Base._collect`'s `Compiler.return_type` probe, sizing
            # the call-site annotation to `Vector{Int}` — matching native closure
            # inference on both counts.
            let code = """
                function with_do(xs::Vector{Int})
                    map(xs) do x
                        x * 2
                    end
                end
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "x * 2"))) === Int
                map_call = range_of(code, "map(xs) do x\n        x * 2\n    end")
                @test widenconst(get_type_for_range(ctx, map_call)) === Vector{Int}
            end
        end

        @testset "nested closure captures enclosing capture" begin
            let code = """
                function has_watched_change()
                    watched = Set(["src/A.jl"])
                    batches = [["src/A.jl", "src/B.jl"]]
                    only(map(batches) do changed_files
                        any(path -> path in watched, changed_files)
                    end)
                end
                """
                _, ctx = type_annotate(code)
                any_expr = "any(path -> path in watched, changed_files)"
                map_expr = "map(batches) do changed_files\n" *
                    "        any(path -> path in watched, changed_files)\n" *
                    "    end"
                any_call = range_of(code, any_expr)
                map_call = range_of(code, map_expr)
                only_call = range_of(code, "only($map_expr)")
                @test widenconst(get_type_for_range(ctx, any_call)) === Bool
                @test widenconst(get_type_for_range(ctx, map_call)) === Vector{Bool}
                @test widenconst(get_type_for_range(ctx, only_call)) === Bool
            end
        end

        # Closure argument-type refinement (see the `TypeAnnotation` module docstring):
        # untyped closure parameters get their signature inferred from the join of
        # observed call-site argtypes across inference passes, instead of degrading
        # the body view to `Any`.
        @testset "untyped closure argument refinement" begin
            # User higher-order function: aggressive const-prop' forwards
            # the `PartialOpaque` into `callback`'s body, so the OC call inside it is
            # observed precisely — captured variables resolve too.
            @testset "user HOF with captured variable" begin
                let code = """
                    function withcls(x::Float64)
                        y = rand()
                        res = callback(x) do z
                            z + y
                        end
                        res
                    end
                    """
                    _, ctx = type_annotate(code)
                    @test widenconst(get_type_for_range(ctx, range_of(code, "z + y"))) === Float64
                    @test widenconst(get_type_for_range(ctx, range_of(code, "res"))) === Float64
                end
            end

            @testset "direct call of untyped closure" begin
                let code = """
                    function direct(v::Float64)
                        f(x) = x + 1
                        f(v)
                    end
                    """
                    _, ctx = type_annotate(code)
                    @test widenconst(get_type_for_range(ctx, range_of(code, "x + 1"))) === Float64
                    @test widenconst(get_type_for_range(ctx, range_of(code, "f(v)"))) === Float64
                end
            end

            @testset "direct call uses const-prop capture details" begin
                let code = """
                    let x = rand(Int)
                        y = Some{Any}(x)
                        f = z -> z * y.value
                        f(rand())
                    end
                    """
                    fi, ctx = type_annotate(code)
                    types = query_all_types(fi, ctx, "y")
                    @test length(types) == 2
                    @test all(types) do typ
                        typ isa Core.PartialStruct && typ.typ === Some{Any} &&
                            length(typ.fields) == 1 && only(typ.fields) === Int
                    end
                    @test get_type_for_range(ctx, range_of(code, "y.value")) === Int
                    body_typ = get_type_for_range(ctx, range_of(code, " z * y.value"))
                    call_typ = get_type_for_range(ctx, range_of(code, "f(rand())"))
                    @test widenconst(body_typ) === Float64
                    @test widenconst(call_typ) === Float64
                end
            end

            @testset "Base.Compiler.return_type of untyped closure" begin
                let code = """
                    let
                        f = x -> x + 1
                        Base.Compiler.return_type(f, Tuple{Int})
                    end
                    """
                    _, ctx = type_annotate(code)
                    # `return_type` sees the rewritten closure as a `PartialOpaque`,
                    # but its compiler tfunc does not infer the OC body through that
                    # wrapper. Since there is no regular call site to observe `x::Int`,
                    # the closure signature and the `return_type` result stay imprecise.
                    @test_broken widenconst(get_type_for_range(ctx, range_of(code, "x + 1"))) === Int
                    @test_broken get_type_for_range(ctx, range_of(code, "Base.Compiler.return_type(f, Tuple{Int})")) === Core.Const(Int)
                end
            end

            # Nested: the inner closure's call sites live inside the outer do-closure's
            # body, so its observations only become informative once the outer body is
            # re-inferred under its own refinement — the 3rd pass picks them up.
            @testset "nested untyped closures" begin
                let code = """
                    function nested(xs::Vector{Int})
                        map(xs) do x
                            g(y) = y + x
                            g(2 * x)
                        end
                    end
                    """
                    _, ctx = type_annotate(code)
                    @test widenconst(get_type_for_range(ctx, range_of(code, "y + x"))) === Int
                    @test widenconst(get_type_for_range(ctx, range_of(code, "g(2 * x)"))) === Int
                end
            end

            # Refinement propagates one nesting level per pass, so `MAX_OC_REFINEMENT_PASSES`
            # (=3) covers closure nesting up to depth 2. At depth 3 — each closure called
            # with an expression depending on the enclosing closure's parameter — the
            # innermost body would only be refined by a 4th pass and stays `Any`:
            #   pass 1 observes `x` (from `map`); pass 2 applies `x::Int`, observes `y`;
            #   pass 3 applies `y::Int`, observes `z` — but `z`'s refinement is never applied.
            @testset "depth-3 nested closures exceed the pass cap" begin
                let code = """
                    function nested3(xs::Vector{Int})
                        map(xs) do x
                            g = function (y)
                                h = z -> z + y
                                h(2 * y)
                            end
                            g(2 * x)
                        end
                    end
                    """
                    _, ctx = type_annotate(code)
                    # Outer two levels refine within the cap.
                    @test widenconst(get_type_for_range(ctx, range_of(code, "2 * x"))) === Int
                    @test widenconst(get_type_for_range(ctx, range_of(code, "2 * y"))) === Int
                    # The innermost body would need a 4th pass to refine `z`.
                    @test_broken widenconst(get_type_for_range(ctx, range_of(code, "z + y"))) === Int
                end
            end

            # A multi-`for` comprehension lowers to nested iterator closures.
            # Requires synthetic observations at iterator adaptor construction sites.
            @testset "multi-`for` comprehension inner variable" begin
                let code = """
                    let xs = [1, 2, 3], ys = [1.0]
                        [x + y for x in xs for y in ys]
                    end
                    """
                    _, ctx = type_annotate(code)
                    xrng = range_of(code, "x in")
                    yrng = range_of(code, "y in")
                    @test widenconst(get_type_for_range(ctx, first(xrng):first(xrng))) === Int
                    @test widenconst(get_type_for_range(ctx, first(yrng):first(yrng))) === Float64
                    @test widenconst(get_type_for_range(ctx, range_of(code, "x + y"))) === Float64
                    @test widenconst(get_type_for_range(ctx, range_of(code, "[x + y for x in xs for y in ys]"))) === Vector{Float64}
                end

                let code = """
                    let xs = [1, 2, 3], ys = [1.0, -1.0]
                        [x + y for x in xs for y in ys if y > 0]
                    end
                    """
                    _, ctx = type_annotate(code)
                    crng = range_of(code, " y > 0")
                    @test widenconst(get_type_for_range(
                        ctx, (first(crng)+1):(first(crng)+1))) === Float64
                    @test widenconst(get_type_for_range(ctx, crng)) === Bool
                end
            end

            # User-written parameter annotations are authoritative: the observed `Int`
            # must not narrow the declared `Number` view.
            @testset "user annotation is not narrowed" begin
                let code = """
                    function annotated(xs::Vector{Int})
                        map(xs) do x::Number
                            identity(x)
                        end
                    end
                    """
                    _, ctx = type_annotate(code)
                    @test widenconst(get_type_for_range(ctx, range_of(code, "identity(x)"))) === Number
                end
            end

            # A side-effect-only `do` body returning `nothing` bakes a concrete rt into
            # the OC type already in pass 1 (`refine_partial_opaque_rt`), so call sites
            # see a non-UnionAll `PartialOpaque`. The observation side must accept that
            # shape — with the old UnionAll-only guard such closures were never observed
            # and their bodies stayed `Any`.
            @testset "nothing-returning closure through side-effect HOF" begin
                let code = """
                    function bump_all(out::Vector{Int}, xs::Vector{Int})
                        eachint(xs) do z
                            push!(out, z + 1)
                            nothing
                        end
                        return out
                    end
                    """
                    _, ctx = type_annotate(code)
                    # The lowered `z + 1` node's range includes leading trivia here, so
                    # query the `z` use and the enclosing `push!` call instead.
                    zrng = range_of(code, "z + 1")
                    @test widenconst(get_type_for_range(ctx, first(zrng):first(zrng))) === Int
                    pushrng = range_of(code, "push!(out, z + 1)")
                    @test widenconst(get_type_for_range(ctx, pushrng)) === Vector{Int}
                end
            end

            # No call sites → nothing observed → the body keeps the `Any` view.
            @testset "never-called closure stays Any" begin
                let code = """
                    function unused_closure()
                        f(x) = x + 1
                        f
                    end
                    """
                    _, ctx = type_annotate(code)
                    @test widenconst(get_type_for_range(ctx, range_of(code, "x + 1"))) === Any
                end
            end

            # The argument list of `x -> ...` shares its byte range with `x`, and lowering
            # locates the variables for the closure and its captures there.
            @testset "argument without refinement doesn't get the closure type" begin
                for (closure, arg) in (
                        ("x -> x", "x"), ("x -> x + n", "x"), ("(x) -> x + n", "x"),
                        ("_ -> n", "_"), ("(x, y) -> x + n", "x"))
                    @testset "$closure" begin
                        code = "f(itr, n::Int) = foreach($closure, itr)"
                        _, ctx = type_annotate(code)
                        @test get_type_for_range(ctx, range_of(code, arg)) === nothing
                    end
                end
                # The type of the closure is still that of the variable and the return value
                let code = "f(n::Int) = x -> x + n"
                    _, ctx = type_annotate(code)
                    @test get_type_for_range(ctx, range_of(code, "x")) === nothing
                    @test widenconst(get_type_for_range(ctx, 1:ncodeunits(code))) <: Core.OpaqueClosure
                end
                let code = "function f(itr); pred = x -> iseven(x); filter(pred, itr); end"
                    fi, ctx = type_annotate(code)
                    @test query_all_types(fi, ctx, "x") == Any[nothing, Any]
                    @test all(t -> widenconst(t) <: Core.OpaqueClosure, query_all_types(fi, ctx, "pred"))
                end
            end
        end

        # Regression: a multi-method *global* outer function (default positional
        # args here; kwargs likewise) must not poison single-method closures in
        # its body — `collect_multi_method_bindings` seeds its reachability
        # propagation only from closure bindings, so the do-closure still gets
        # the OC rewrite and the captured `y` resolves precisely.
        @testset "closure inside function with default positional args" begin
            let code = """
                function withcls(x::Float64, b::Bool=false)
                    y = rand()
                    r = callback(x) do z::Float64
                        z + y
                    end
                    r
                end
                """
                fi, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of(code, "z + y"))) === Float64
                types = query_all_types(fi, ctx, "y")
                @test length(types) == 2 # `y = rand()` and the captured use
                @test all(t -> widenconst(t) === Float64, types)
            end
        end
    end

    # `MustAliasesLattice` / `InterMustAliasesLattice` overrides on
    # `ASTTypeAnnotator` propagate branch-narrowed types back to subsequent
    # reads of the same `slot.field` on immutable, concretely-typed objects
    # — without them, each `getfield` call on a Union-typed field returns
    # the unrefined Union even inside the guarded branch.
    @testset "MustAlias narrowing on field accesses" begin
        let code = """
            function f(s::Some{Union{Nothing,Int}})
                if !isnothing(s.value)
                    s.value
                else
                    0
                end
            end
            """
            fi, ctx = type_annotate(code)
            types = query_all_types(fi, ctx, "s.value")
            @test any(t -> widenconst(t) === Int, types)
        end
    end

    @testset "narrowing after `@test`" begin
        let code = """
            @testset "narrowing" begin
                x = rand((0, nothing))
                @test x isa Int
                sin(x)
            end
            """
            _, ctx = type_annotate(code, type_annotate_test_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)")[5:5])) === Int
        end

        # the synthetic value of the expansion is hidden from inference
        let code = """
            @testset "value" begin
                res = @test rand(Bool)
            end
            """
            _, ctx = type_annotate(code, type_annotate_test_module)
            @test get_type_for_range(ctx, range_of(code, "res")) === Any
        end

        # tests expected to fail do not narrow
        for test in ("@test_broken x isa Int", "@test x isa Int broken=true",
                     "@test x isa Int skip=true")
            code = """
                @testset "narrowing" begin
                    x = rand((0, nothing))
                    $test
                    sin(x)
                end
                """
            _, ctx = type_annotate(code, type_annotate_test_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)")[5:5])) === Union{Nothing,Int}
        end
    end

    @testset "code after test macros" begin
        # test macros that catch the exception thrown by the tested expression
        for test in ("@test_throws ErrorException error(\"boom\")",
                     "@test_broken error(\"boom\")",
                     "@test_logs (:warn, \"boom\") error(\"boom\")",
                     "@testset \"inner\" begin error(\"boom\") end")
            code = """
                @testset "foo" begin
                    x = rand((0, nothing))
                    $test
                    sin(x)
                end
                """
            _, ctx = type_annotate(code, type_annotate_test_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)")[5:5])) === Union{Nothing,Int}
        end

        # test macros that don't catch exceptions return the value of the tested expression
        for test in ("@inferred identity(42)", "@test_nowarn identity(42)")
            code = """
                @testset "value" begin
                    res = $test
                end
                """
            _, ctx = type_annotate(code, type_annotate_test_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "res"))) === Int
        end

        # test macros that don't catch exceptions return the value of the tested expression
        for test in ("@inferred identity(42)", "@test_nowarn identity(42)")
            code = """
                @testset "value" begin
                    res = $test
                end
                """
            _, ctx = type_annotate(code, type_annotate_test_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "res"))) === Int
        end
    end

    # `(::Type{NamedTuple{names}})(::Tuple{Union{T1,T2}})` and similar constructor calls
    # have a method whose `spec_types` carries free type vars
    # (`(NT::Type{NamedTuple{names}})(args::Tuple) where names`); for thunk-MI inference,
    # `abstract_call_gf_by_type` refuses to infer any non-`isdispatchtuple` match,
    # collapsing the result to `Any`. `ASTTypeAnnotator`'s explicit override of
    # `bail_out_toplevel_call` allows the precise parameterized result.
    @testset "type constructor with Union-typed tuple element" begin
        let code = """
            function f(b::Bool)
                NamedTuple{(:a,)}((b ? "Z" : nothing,))
            end
            """
            _, ctx = type_annotate(code)
            rng = range_of(code, "NamedTuple{(:a,)}((b ? \"Z\" : nothing,))")
            @test widenconst(get_type_for_range(ctx, rng)) <:
                NamedTuple{(:a,), <:Tuple{Union{Nothing, String}}}
        end
    end

    # A constant argument forces const-prop' of the callee, while a struct argument whose
    # only refinement is a field narrowed by a branch does not: see
    # `JETLSCore.Analyzer.aggressive_const_prop_target`.
    @testset "arguments that force const-prop'" begin
        let code = """
            function f(s::Some{Symbol}, n::Int)
                if s.value === :let
                    return constprop_struct(s, n), constprop_symbol(s.value, n)
                end
            end
            """
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "constprop_struct(s, n)")) ===
                Tuple{Symbol,Int}
            typ = get_type_for_range(ctx, range_of(code, "constprop_symbol(s.value, n)"))
            @test typ isa Core.PartialStruct && first(typ.fields) === Core.Const(:let)
        end
    end

    # Limitation: `Expr(:static_parameter, i)` references inside a parametric
    # method body. The thunk's MI is a thunk MI (`def isa Module`); CC's
    # `sptypes_from_meth_instance` forces `EMPTY_SPTYPES` for toplevel MIs,
    # so a body expression that depends on `T` can't recover its bound and
    # falls through to `Any`.
    @testset "static-parameter reference in parametric method body" begin
        let code = """
            function make_zero(::Type{T}) where T <: Number
                convert(T, 1)
            end
            """
            _, ctx = type_annotate(code)
            # A static-parameter-aware path would land somewhere `<: Number`.
            @test_broken widenconst(get_type_for_range(ctx, range_of(code, "convert(T, 1)"))) <: Number
        end
    end
end

@testset HierarchicalTestSet "Call positional arg annotation" begin
    # At a `:call` site, both the callee identifier and each literal /
    # `GlobalRef` arg should resolve to `Core.Const(value)` so consumers
    # (hover, signature help, completion) can read precise types by
    # querying at the corresponding byte range.

    @testset "annotates literal args" begin
        @testset "integer" begin
            code = "sin(42)"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
            @test get_type_for_range(ctx, range_of(code, "42")) === Core.Const(42)
        end
        @testset "float" begin
            code = "sin(1.5)"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
            @test get_type_for_range(ctx, range_of(code, "1.5")) === Core.Const(1.5)
        end
        @testset "bool" begin
            code = "xor(true, false)"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "xor")) === Core.Const(xor)
            @test get_type_for_range(ctx, range_of(code, "true")) === Core.Const(true)
            @test get_type_for_range(ctx, range_of(code, "false")) === Core.Const(false)
        end
        @testset "nothing" begin
            code = "sin(nothing)"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
            @test get_type_for_range(ctx, range_of(code, "nothing")) === Core.Const(nothing)
        end
        @testset "string" begin
            code = "println(\"hi\")"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "println")) === Core.Const(println)
            @test get_type_for_range(ctx, range_of_kind(code, :value)) === Core.Const("hi")
        end
        # Symbol / Char literals expose the value at the inner content node.
        @testset "symbol" begin
            code = "sin(:foo)"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
            @test get_type_for_range(ctx, range_of(code, "foo")) === Core.Const(:foo)
        end
        @testset "char" begin
            code = "sin('a')"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
            @test get_type_for_range(ctx, range_of(code, "a")) === Core.Const('a')
        end
    end

    # User-written `GlobalRef` args carry the resolved value at the
    # identifier's narrow range — `is_synthetic_arg_leaf` filters only the
    # *broad* synthetic refs lowering plants for scaffolding callees.
    @testset "annotates GlobalRef args at narrow source position" begin
        code = "convert(Int, 3.0)"
        _, ctx = type_annotate(code)
        @test get_type_for_range(ctx, range_of(code, "convert")) === Core.Const(convert)
        @test get_type_for_range(ctx, range_of(code, "Int")) === Core.Const(Int)
        @test get_type_for_range(ctx, range_of(code, "3.0")) === Core.Const(3.0)
    end

    @testset "annotates literal args in nested calls" begin
        code = "sin(cos(0.5))"
        _, ctx = type_annotate(code)
        @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
        @test get_type_for_range(ctx, range_of(code, "cos")) === Core.Const(cos)
        @test get_type_for_range(ctx, range_of(code, "0.5")) === Core.Const(0.5)
    end

    @testset "annotates each positional arg independently" begin
        code = "clamp(5, 1, 10)"
        _, ctx = type_annotate(code)
        @test get_type_for_range(ctx, range_of(code, "clamp")) === Core.Const(clamp)
        @test get_type_for_range(ctx, range_of(code, "5")) === Core.Const(5)
        @test get_type_for_range(ctx, range_of(code, "1")) === Core.Const(1)
        @test get_type_for_range(ctx, range_of(code, "10")) === Core.Const(10)
    end
end

module myfunc_module
myfunc(x::Int) = x + 1
end

# Helper macro for the "user-defined macro injecting `:return`" test below:
# the macrocall site `@return_zero` carries no `return` in its source,
# but the macro's expansion does — so `st3` (post-macro-expansion) is the
# only tree where the `:return` is visible. Walking `st0` would miss it
# and the IR `:return` it produces would mis-classify as a synthetic
# tail-position return.
module test_return_zero_module
macro return_zero()
    return quote
        return 0
    end
end
end

@testset HierarchicalTestSet "Surface-kind dispatch (get_type_for_range)" begin
    # Generic fallback: a single typed node lives at the byte range, so the
    # tmerge path collapses to that node's type.
    @testset "generic byte-range fallback" begin
        let code = "let x = [1.0]; x; end"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "[1.0]"))) ===
                Vector{Float64}
        end
    end

    # When no node matches the byte range, the result is `nothing` so the caller
    # can distinguish "no annotation" from "annotation says `nothing`".
    @testset "returns nothing for non-matching range" begin
        let code = "let x = 1; x; end"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, 10_000:10_001) === nothing
        end
    end

    # A lambda body that consists of exactly one expression makes the body `:block`
    # share that expression's byte range. The dispatch-relevant surface kind must win
    # the `surface_kind_index` slot (see `DISPATCH_SURFACE_KINDS`) — otherwise the query
    # falls into `tmerge_at_range` and merges the comprehension's loop scaffolding
    # (`iterate` state tuples, `LinearIndices`, …) into the user-visible result.
    @testset "dispatch kind wins over coinciding wrapper block" begin
        let code = """
            function makevec(n::Int)
                f = () -> Any[Any for _ in 1:n]
                f()
            end
            """
            _, ctx = type_annotate(code)
            rng = range_of(code, "Any[Any for _ in 1:n]")
            @test widenconst(get_type_for_range(ctx, rng)) === Vector{Any}
        end

        # Same collision for short-form funcdef bodies; the juxtaposed `2x` call's
        # kind takes the range, so the synthesized `*` callee no longer leaks into
        # the merge.
        let code = """
            function juxt(xs::Vector{Float64})
                g(x) = 2x
                g(xs[1])
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "2x"))) === Float64
        end
    end

    # The body of a short-form method definition shares its byte range with the
    # `:code_info` node of the method.
    @testset "short-form method body doesn't include the method's `CodeInfo`" begin
        for (sig, body, expected) in (
                ("f(x::Int)", "x", Int),
                ("f(x::Int; k::Int=1)", "x", Int),
                ("f(xs::Vector{Int})", "[x + 1 for x in xs]", Vector{Int}),
                ("f(x::Int)", "\"a\$x\"", String),
                ("f(x::Int)", "x > 0 ? x : 0", Int),
                ("f(x::Int)", "x > 0 || nothing", Union{Bool,Nothing}),
                ("f(x::Int)", "if x > 0; return 1.0; end", Nothing),
                # Querying these forms returns `nothing` in a `function` body, too
                ("f(x::Int)", "(x; x)", nothing),
                ("f(x::Int)", "let y = x; y; end", nothing))
            @testset "$sig = $body" begin
                code = "$sig = $body"
                _, ctx = type_annotate(code)
                rng = (ncodeunits(code)-ncodeunits(body)+1):ncodeunits(code)
                @test widenconst(get_type_for_range(ctx, rng)) === expected
            end
        end
    end

    # OC construction scaffolding shares its byte range with the user's yield expression
    # for comprehension/`map` lambdas; queries at that range should surface only the body's
    # value type. See `tmerge_at_range`.
    # Property destructuring in parameter position (`do (; a, b)`) lowers each name to a
    # `getproperty(obj, :a)` whose field-name `:symbol` leaf lands on the binding's
    # byte range. `tmerge_at_range` must skip it so the query yields the binding's type,
    # not `Union{T, Symbol}`. (Assignment-position `(; a, b) = rhs` is already clean via
    # `is_synthetic_destructure_stmt`.)
    @testset "property-destructure parameter field-name symbol is not merged" begin
        let code = """
            function f(nts::Vector{@NamedTuple{a::Int, b::String}})
                foreach(nts) do (; a, b)
                    a, b
                end
            end
            """
            fi, ctx = type_annotate(code)
            # Every resolved `a` / `b` (the destructured parameter and its body uses)
            # must be the clean field type, never `Union{Int, Symbol}`. The signature
            # annotation occurrences resolve to `nothing` and are filtered out.
            atypes = filter(!isnothing, query_all_types(fi, ctx, "a"))
            btypes = filter(!isnothing, query_all_types(fi, ctx, "b"))
            @test !isempty(atypes) && all(t -> widenconst(t) === Int, atypes)
            @test !isempty(btypes) && all(t -> widenconst(t) === String, btypes)
        end
    end

    @testset "vararg parameter doesn't get the type `Vararg{Any}`" begin
        for code in ("f(x...) = x", "function f(n, x...); g(n, x...); end",
                "f(itr) = foreach((x...) -> println(x), itr)", "f(itr) = foreach((a, x...) -> x, itr)")
            @testset "$code" begin
                _, ctx = type_annotate(code)
                rng = first(range_of(code, "x..."))
                @test get_type_for_range(ctx, rng:rng) === nothing
            end
        end
        let code = "f() = Vararg{Int}"
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "Vararg{Int}")) === Core.Const(Vararg{Int})
        end
    end

    @testset "OC construction noise at user expression byte range" begin
        @testset "comprehension with typed iterator yield" begin
            let code = "let xs = rand(3); [yld for yld::Float64 in xs]; end"
                _, ctx = type_annotate(code)
                # First `yld` in source order is the yield expression.
                @test widenconst(get_type_for_range(ctx, range_of(code, "yld"))) === Float64
            end
        end
        @testset "typed comprehension with typed iterator yield" begin
            let code = "let xs = rand(3); Float64[yld for yld::Float64 in xs]; end"
                _, ctx = type_annotate(code)
                # First `yld` in source order is the yield expression.
                @test widenconst(get_type_for_range(ctx, range_of(code, "yld"))) === Float64
            end
        end

        @testset "comprehension with typed iterator with filter on iterator" begin
            let code = "let xs = rand(3); [yld for yld::Float64 in xs if yld > 0]; end"
                _, ctx = type_annotate(code)
                # First `yld` in source order is the yield expression.
                @test widenconst(get_type_for_range(ctx, range_of(code, "yld"))) === Float64
            end
        end

        @testset "comprehension with typed iterator branching body" begin
            let code = "let xs = [1, 2, 3]; [(x > 0 ? x : -x) for x::Int in xs]; end"
                _, ctx = type_annotate(code)
                body_rng = range_of(code, "x > 0 ? x : -x")
                @test widenconst(get_type_for_range(ctx, body_rng)) === Int
            end
        end

        @testset "comprehension with typed iterator block body" begin
            let code = "let xs = [1, 2, 3]; [begin z = x; z end for x::Int in xs]; end"
                _, ctx = type_annotate(code)
                body_rng = range_of(code, "begin z = x; z end")
                @test widenconst(get_type_for_range(ctx, body_rng)) === Int
            end
        end

        @testset "comprehension with destructured tuple yield" begin
            let code = """
                let xs = rand(3), ys = rand(3)
                    [(x, y) for (x, y) in zip(xs, ys)]
                end
                """
                _, ctx = type_annotate(code)
                # First `(x, y)` in source order is the yield expression.
                @test widenconst(get_type_for_range(ctx, range_of(code, "(x, y)"))) === Tuple{Float64,Float64}
            end
        end

        # Multi-`for` lowers to nested OCs whose construction sites overlap source-wise;
        # the inner-body slot must still resolve precisely. See `populate_oc_body_scope!`.
        @testset "nested OC scopes (multi-for comprehension)" begin
            let code = """
                let xs = [1, 2, 3], ys = [1.0]
                    [x + y for x::Int in xs for y::Float64 in ys]
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, "x + y")
                @test widenconst(get_type_for_range(ctx, rng)) === Float64
            end
        end

        # An explicit closure binding's reference surfaces `OpaqueClosure{…}` legitimately
        # — the filter must not strip it.
        @testset "explicit closure binding reference still surfaces the OC type" begin
            let code = "let f = (x::Int) -> x + 1; f; end"
                _, ctx = type_annotate(code)
                # Reference `f` is the second occurrence (`; f;` near the end).
                ref_rng = let i = findlast("f", code)
                    first(i):last(i)
                end
                @test widenconst(get_type_for_range(ctx, ref_rng)) <: Core.OpaqueClosure
            end
        end
    end

    # Array literals should surface the constructed array type, not widen to a
    # union with synthetic callees or dimension tuples at the literal's byte range.
    @testset "array literal leaf scaffolding doesn't pollute tmerge range" begin
        let code = "[1, 2, 3]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "[1, 2, 3]"))) ===
                Vector{Int}
        end
        let code = "Any[1, 2, 3]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "Any[1, 2, 3]"))) ===
                Vector{Any}
        end
        let code = "Int[(1, 2)...]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, code))) === Vector{Int}
        end
        let code = "[1 2; 3 4]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, code))) === Matrix{Int}
        end
        let code = "Int[1 2; 3 4]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, code))) === Matrix{Int}
        end
        let code = "[1 2;;; 3 4]"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, code))) === Array{Int,3}
        end
    end

    @testset "regular call dispatches to the user's call result" begin
        let code = "let v = [1.0, 2.0]; sum(v); end"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sum(v)"))) ===
                Float64
        end
    end

    @testset "postfix `'` returns the call result, not Union with the callee" begin
        let code = "let M = rand(2, 2); M'; end"
            _, ctx = type_annotate(code)
            typ = widenconst(get_type_for_range(ctx, range_of(code, "M'")))
            @test typ === LinearAlgebra.Adjoint{Float64, Matrix{Float64}}
        end
    end

    # Kwcall lowering plants the kwargs `NamedTuple` / `Tuple` constructors at the
    # same byte range as the user's call. `:call` dispatch picks the last `:call`,
    # which is the user-visible result.
    @testset "kwcall returns user's result type, not kwargs constructor" begin
        let code = """
            let strs = String["10", "20"]
                s = strs[1]
                parse(Int, s; base = 10)
            end
            """
            _, ctx = type_annotate(code)
            typ = widenconst(get_type_for_range(
                ctx, range_of(code, "parse(Int, s; base = 10)")))
            @test typ === Int
            @test !occursin("NamedTuple", string(typ))
            @test !occursin("Tuple", string(typ))
        end
    end

    @testset "assigned call returns its result type, not the assignment's" begin
        let code = """X = parse(Int, "10"; base = 10)"""
            _, ctx = type_annotate(code)
            typ = widenconst(get_type_for_range(
                ctx, range_of(code, """parse(Int, "10"; base = 10)""")))
            @test typ === Int
        end
        let code = """
            let s = "10"
                y::Float64 = parse(Int, s; base = 10)
            end
            """
            _, ctx = type_annotate(code)
            typ = widenconst(get_type_for_range(
                ctx, range_of(code, "parse(Int, s; base = 10)")))
            @test typ === Int
        end
    end

    @testset "last expression of an assigned block keeps its own type" begin
        let code = """
            let a = 1
                y::Float64 = begin
                    println(a)
                    a
                end
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, findlast("a", code))) === Int
        end
        let code = """
            let c = rand(Bool)
                y::Float64 = begin
                    println(c)
                    c ? 1 : 2
                end
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "c ? 1 : 2"))) === Int
        end
    end

    @testset "reassigned argument keeps its type" begin
        let code = """
            function f(x::Int)
                x += 1
                x
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "x"))) === Int
        end
    end

    @testset "branch value assigned to a merge slot keeps its type" begin
        let code = """
            function f(c::Bool)
                mode = c ? :sum : :prod
                mode
            end
            """
            _, ctx = type_annotate(code)
            rng = let r = range_of(code, ":sum"); (first(r)+1):last(r) end
            @test get_type_for_range(ctx, rng) === Core.Const(:sum)
        end
    end

    # `(; a, b)` / `(a = x, b = y)` should surface the user-visible
    # `@NamedTuple{…}` value, not widen with the kwargs-constructor scaffolding
    # that lowering plants at the same byte range.
    @testset "NamedTuple literal returns the constructor's result type" begin
        @testset "explicit-semicolon form" begin
            let code = "let a = 1, b = 2; (; a, b); end"
                _, ctx = type_annotate(code)
                typ = widenconst(get_type_for_range(ctx, range_of(code, "(; a, b)")))
                @test typ === @NamedTuple{a::Int, b::Int}
            end
        end
        @testset "implicit `key=value` form" begin
            let code = "let x = 1; (a = x, b = 2x); end"
                _, ctx = type_annotate(code)
                typ = widenconst(get_type_for_range(ctx, range_of(code, "(a = x, b = 2x)")))
                @test typ === @NamedTuple{a::Int, b::Int}
            end
        end
        @testset "positional tuple unaffected" begin
            let code = "let x = 1, y = 2.0; (x, y); end"
                _, ctx = type_annotate(code)
                typ = widenconst(get_type_for_range(ctx, range_of(code, "(x, y)")))
                @test typ === Tuple{Int, Float64}
            end
        end
    end

    # `_str` macros expand to a single Core call.
    @testset "string macro returns the expansion result type" begin
        let code = "lazy\"hello\""
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "lazy\"hello\""))) <: Base.LazyString
        end
    end

    # `@something x return false` expands to a let-block whose tail call yields
    # `Int` once the `nothing` branch is ruled out — every helper inside the
    # expansion shares the macrocall's byte range, so naive tmerge would mix in
    # boolean checks etc.
    @testset "general macrocall returns the expansion tail-call type" begin
        let code = """
            let x = Union{Int,Nothing}[1, nothing][1]
                @something x return false
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "@something x return false"))) === Int
        end
        let code = """
            let x = Union{Int,Nothing}[1, nothing][1]
                y::Float64 = @something x 1
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "@something x 1"))) === Int
        end
        let code = """
            let dst = zeros(3), src = ones(2)
                @views dst[1:2] = src
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "@views dst[1:2] = src"))) === Vector{Float64}
        end
    end

    @testset "macrocall value-exit limitations" begin
        @testset "constant @something results" begin
            for code in (
                    "@something 1",
                    "@something nothing 1",
                    "@something 1 nothing",
                )
                _, ctx = type_annotate(code)
                @test_broken get_type_for_range(ctx, range_of_kind(code, :macrocall)) === Core.Const(1)
            end

            let code = "let result = @something 1; result; end"
                _, ctx = type_annotate(code)
                @test_broken get_type_for_range(ctx, range_of_kind(code, :macrocall)) === Core.Const(1)
            end

            let code = "@something nothing"
                _, ctx = type_annotate(code)
                @test get_type_for_range(ctx, range_of_kind(code, :macrocall)) === Union{}
            end
        end

        @testset "@assert result" begin
            for code in (
                    "@assert true",
                    "let result = @assert true; result; end",
                    "let condition = Bool[true, false][1]; @assert condition; end",
                )
                _, ctx = type_annotate(code)
                @test_broken get_type_for_range(ctx, range_of_kind(code, :macrocall)) === Core.Const(nothing)
            end

            let code = "@assert false"
                _, ctx = type_annotate(code)
                @test get_type_for_range(ctx, range_of_kind(code, :macrocall)) === Union{}
            end
        end
    end

    # `@invoke` / `@invokelatest` lower to `Core.invoke(f, Tuple{...}, args...)`
    # and `Base.invokelatest(f, args...)` respectively. Both calls must dispatch
    # to the user-visible result, not to internal scaffolding.
    @testset "@invoke dispatches via Core.invoke and surfaces its result type" begin
        let code = "let xs = [1, 2, 3]; @invoke length(xs::AbstractArray); end"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "@invoke length(xs::AbstractArray)"))) === Int
        end
    end

    # `Base.invokelatest` is opaque to inference (the dispatched method may live
    # in a future world), so the result type is `Any`. This still confirms the
    # macro lowered to a real call rather than degrading inference entirely.
    @testset "@invokelatest surfaces a call type (Any) without degrading inference" begin
        let code = "let v = [1.0, 2.0]; @invokelatest sum(v); end"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "@invokelatest sum(v)"))) === Any
        end
    end

    # Inference gives `fetch(t)` the type of the body only through `Core.PartialTask`,
    # which Julia 1.14 introduced; `fetch(::Task)` is `Any` on earlier versions.
    @testset "Threads.@spawn returns a Task whose fetch has the body type" begin
        for spawn_code in ("Threads.@spawn sum(xs)", "Threads.@spawn :default sum(xs)")
            code = """
            function f(xs::Vector{Int})
                t = $spawn_code
                return fetch(t)
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, spawn_code))) === Task
            @test widenconst(get_type_for_range(ctx, range_of(code, "fetch(t)"))) === (@static isdefinedglobal(Core, :PartialTask) ? Int : Any)
        end
    end

    # `T[expr for ...]` should surface the constructed `Array{T,N}` type, not
    # widen to `Any` from the inlined loop's scaffolding calls.
    @testset "typed comprehension returns the constructed array type" begin
        @testset "1D with local-var iter length" begin
            let code = "let n = 5; Int[i*2 for i in 1:n]; end"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(
                    ctx, range_of(code, "Int[i*2 for i in 1:n]"))) === Vector{Int}
            end
        end
        @testset "1D with non-Int element" begin
            let code = "Float64[i*2.0 for i in 1:5]"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(
                    ctx, range_of(code, "Float64[i*2.0 for i in 1:5]"))) === Vector{Float64}
            end
        end
        @testset "2D" begin
            let code = "Int[i*j for i in 1:3, j in 1:4]"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(
                    ctx, range_of(code, "Int[i*j for i in 1:3, j in 1:4]"))) === Matrix{Int}
            end
        end
        @testset "untyped comprehension still works via tmerge fallback" begin
            let code = "[i for i in 1:5]"
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(
                    ctx, range_of(code, "[i for i in 1:5]"))) === Vector{Int}
            end
        end
    end

    # for/while loops always evaluate to `nothing`. The iteration machinery
    # (`iterate(xs)`, `iterate(xs, state)`, `=== nothing` checks, body return) all
    # places typed nodes at the loop's byte range, so naive tmerge would produce a
    # chaotic `Union{Nothing, Bool, Tuple{…}}`-ish result.
    @testset "loops" begin
        @testset "for loop returns Const(nothing)" begin
            let code = """
                let xs = [1, 2, 3]
                    for x in xs
                        print(x)
                    end
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, "for x in xs\n        print(x)\n    end")
                @test get_type_for_range(ctx, rng) === Core.Const(nothing)
            end
        end
        @testset "while loop returns Const(nothing)" begin
            let code = """
                let i = 0
                    while i < 3
                        i += 1
                    end
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, "while i < 3\n        i += 1\n    end")
                @test get_type_for_range(ctx, rng) === Core.Const(nothing)
            end
        end
    end

    # `:function` / `:macro` dispatch returns the method body's `tmerge`d
    # return-statement type. Naive lookup would either pull in unrelated nodes
    # inside the body (slot reads, intermediate calls) or land on dispatcher
    # methods synthesized for default args / kwargs (which share the funcdef
    # byte range and return `Any`).
    @testset "function and macro definitions" begin
        @testset "single return path" begin
            let code = """
                function add_one(x::Int)
                    return x + 1
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, rstrip(code, '\n'))
                @test widenconst(get_type_for_range(ctx, rng)) === Int
            end
        end

        # Multiple `return` statements `tmerge` into a Union.
        @testset "branching returns tmerge" begin
            let code = """
                function maybe_int(x::Int)
                    if x > 0
                        return x
                    else
                        return nothing
                    end
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, rstrip(code, '\n'))
                typ = widenconst(get_type_for_range(ctx, rng))
                @test typ === Union{Int, Nothing}
            end
        end

        # Macros are also `:method` lowered, so the same dispatch applies.
        @testset "macro definition" begin
            let code = """
                macro just_one()
                    return :(1 + 1)
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, rstrip(code, '\n'))
                @test widenconst(get_type_for_range(ctx, rng)) === Expr
            end
        end

        @testset "positional default-argument function" begin
            let code = """
                function add_or_zero(x::Int = 0)
                    return x + 1
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, rstrip(code, '\n'))
                @test widenconst(get_type_for_range(ctx, rng)) === Int
            end
        end

        @testset "multiple positional defaults" begin
            let code = """
                function f(x::Int = 0, y::Int = 1, z::Int = 2)
                    x + y + z
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, rstrip(code, '\n'))
                @test widenconst(get_type_for_range(ctx, rng)) === Int
            end
        end

        @testset "kwarg function definition" begin
            let code = """
                function sum_with_init(xs::Vector{Int}; init::Int = 0)
                    s = init
                    for x in xs
                        s += x
                    end
                    s
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, rstrip(code, '\n'))
                @test widenconst(get_type_for_range(ctx, rng)) === Int
            end
        end

        # `@inline` escapes the function definition, so the passed-through syntax
        # retains its own provenance rather than the outer macrocall's provenance.
        @testset "escaped macro-wrapped funcdef retains inner provenance" begin
            let code = """
                @inline f(x::Int) = x + 1
                """
                _, ctx = type_annotate(code)
                @test widenconst(get_type_for_range(ctx, range_of_kind(code, :(=)))) === Int
            end
        end

        # Querying just the function name's byte range at the def site used to
        # return `Union{typeof(f), Type{typeof(f)}}` because the method's
        # argtypes svec lowers to a `core.Typeof(f)` call sharing that range.
        # `tmerge_at_range` filters this scaffolding so the user-visible value
        # (`Const(f)`) survives intact.
        @testset "method-def function name surfaces the value, not Union with Type{T}" begin
            let code = """
                function myfunc(x::Int)
                    x + 1
                end
                """
                _, ctx = type_annotate(code, myfunc_module)
                typ = get_type_for_range(ctx, range_of(code, "myfunc"))
                @test typ isa Core.Const
                @test typ.val === myfunc_module.myfunc
            end
        end
    end

    # Branching expressions: value type is the `tmerge` of all branches. Each
    # group below pairs a `:(=)` RHS case with a tail-position case (lowering
    # of branches differs between the two contexts).
    @testset "branching expressions" begin
        @testset "chained comparison in `=` RHS" begin
            let code = """
                let x = 1
                    r = 0 < x < 10
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, "0 < x < 10")
                @test widenconst(get_type_for_range(ctx, rng)) === Bool
            end
        end
        @testset "chained comparison in tail position" begin
            let code = """
                function f(x::Int)
                    return 0 < x < 10
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of_kind(code, :comparison)
                @test widenconst(get_type_for_range(ctx, rng)) === Bool
            end
        end

        @testset "&& in `=` RHS" begin
            let code = """
                function f(x::Int)
                    r = x > 0 && x
                    r
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, "x > 0 && x")
                @test widenconst(get_type_for_range(ctx, rng)) === Union{Bool, Int}
            end
        end
        @testset "&& in tail position" begin
            let code = """
                function f(x::Int)
                    return x > 0 && x
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of_kind(code, :&&)
                @test widenconst(get_type_for_range(ctx, rng)) === Union{Bool, Int}
            end
        end
        @testset "|| in tail position" begin
            let code = """
                function f(x::Int)
                    return x > 0 || nothing
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of_kind(code, :||)
                @test widenconst(get_type_for_range(ctx, rng)) === Union{Bool, Nothing}
            end
        end

        # Ternary's surface kind is `:if` (same as block-form), but the
        # inferred tree's provenance keeps the parser's `:?` — the dispatch
        # has to handle both kinds to cover ternary in any context.
        @testset "ternary in `=` RHS" begin
            let code = """
                function f(b::Bool, x::Int)
                    r = b ? x : nothing
                    r
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of(code, "b ? x : nothing")
                @test widenconst(get_type_for_range(ctx, rng)) === Union{Int, Nothing}
            end
        end
        @testset "ternary in tail position" begin
            let code = """
                function f(b::Bool, x::Int)
                    return b ? x : nothing
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of_kind(code, :if)
                @test widenconst(get_type_for_range(ctx, rng)) === Union{Int, Nothing}
            end
        end

        @testset "if-block in tail position" begin
            let code = """
                function f(b::Bool)
                    return if b
                        1
                    else
                        nothing
                    end
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of_kind(code, :if)
                @test widenconst(get_type_for_range(ctx, rng)) === Union{Int, Nothing}
            end
        end
        @testset "if-elseif-else" begin
            let code = """
                function f(a::Bool, b::Bool)
                    if a
                        1
                    elseif b
                        "x"
                    else
                        nothing
                    end
                end
                """
                _, ctx = type_annotate(code)
                rng = range_of_kind(code, :if)
                typ = widenconst(get_type_for_range(ctx, rng))
                @test typ === Union{Int, String, Nothing}
            end
        end
        # A user-written `return X` inside a branching expression exits the function
        # entirely; `X` must not contribute to the enclosing expression's value (only the
        # implicit fall-through does). When `X` is itself a tail-recursing form
        # (`if` / `&&` / `||` / ternary / comparison / `block` / `try`-`catch`),
        # lowering splits it into per-branch tail returns at narrower byte ranges than `X`
        # itself, so a literal byte-range match doesn't suffice. The walker over `st3`
        # (post-desugaring, post-macro-expansion) handles all these uniform cases since
        # they collect the nested `:return`s regardless of the wrapping form.
        #
        # In every case below, the outer `if b ... end` should resolve to `Nothing`
        # (the implicit fall-through is the only path that reaches `out`).
        @testset "user return inside branching expression" begin
            @testset "simple value" begin
                let code = """
                    function format(x::Union{Int, Nothing})
                        out = if x isa Int
                            return string(x; base = 16)
                        end
                        return out
                    end
                    """
                    _, ctx = type_annotate(code)
                    rng = range_of_kind(code, :if)
                    @test get_type_for_range(ctx, rng) === Core.Const(nothing)
                end
            end
            @testset "wraps another if-else" begin
                let code = """
                    function f(b::Bool, c::Bool)
                        out = if b
                            return if c; 1; else; "x"; end
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    # Inner if (the user's literal return value) tmerges its
                    # branches correctly, as for any branching expression.
                    inner_rng = range_of(code, "if c; 1; else; \"x\"; end")
                    @test widenconst(get_type_for_range(ctx, inner_rng)) === Union{Int, String}
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps if-elseif-else" begin
                let code = """
                    function f(b::Bool, c::Bool, d::Bool)
                        out = if b
                            return if c; 1; elseif d; 2; else; 3; end
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps ternary" begin
                let code = """
                    function f(b::Bool, c::Bool)
                        out = if b
                            return c ? 1 : "x"
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps &&" begin
                let code = """
                    function f(b::Bool, c::Bool, x::Int)
                        out = if b
                            return c && x
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps ||" begin
                let code = """
                    function f(b::Bool, c::Bool, x::Int)
                        out = if b
                            return c || x
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps chained comparison" begin
                let code = """
                    function f(b::Bool, x::Int)
                        out = if b
                            return 0 < x < 10
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps begin/end block" begin
                let code = """
                    function f(b::Bool, x::Int)
                        out = if b
                            return begin x; "tail" end
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
            @testset "wraps try/catch" begin
                let code = """
                    function f(b::Bool)
                        out = if b
                            return try; 1; catch; "x"; end
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
        end

        # A closure defined inside a branching expression returns to its caller, so its
        # return value must not contribute to the value of the expression, even when a
        # user-written `return` wraps the whole expression.
        @testset "closure inside branching expression" begin
            for (ex, expected) in (
                    ("b ? [string(x) for x in xs] : String[]", Vector{String}),
                    ("b ? [x for x in xs if x > 0] : xs", Vector{Int}),
                    ("b ? map(x -> string(x), xs) : String[]", Vector{String}),
                    ("if b; map(xs) do x; return string(x); end; else; String[]; end", Vector{String}),
                    ("if b; g(y) = string(y); g(1); 1.0; else; 2.0; end", Float64),
                    # These closures aren't converted to `OpaqueClosure`s
                    ("if b; g(y, z=1) = string(y); g(1); 1.0; else; 2.0; end", Float64),
                    ("if b; g(y::Int) = 1; g(y::String) = :a; g(1); 1.0; else; 2.0; end", Float64))
                @testset "$ex" begin
                    for body in (ex, "z = $ex\n    z", "return $ex")
                        code = "function f(b::Bool, xs::Vector{Int})\n    $body\nend"
                        _, ctx = type_annotate(code)
                        rng = range_of_kind(code, :if)
                        @test widenconst(get_type_for_range(ctx, rng)) === expected
                    end
                end
            end
            @testset "branching expression inside a closure" begin
                let code = """
                    function f(b::Bool, xs::Vector{Int})
                        map(xs) do x
                            b ? map(y -> string(y), xs) : nothing
                        end
                    end
                    """
                    _, ctx = type_annotate(code)
                    rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, rng)) === Union{Vector{String}, Nothing}
                end
            end
        end

        # A `return` inside a macro expansion is invisible at the surface
        # but visible in `st3` (post-expansion). The walker picks it up
        # the same as a directly-written `return`.
        @testset "return hidden by macro expansion" begin
            # `@something args... return X` expands such that the literal
            # `return X` exits the function when none of the args are
            # non-`nothing`. Without filtering the macro-expanded
            # `:return` SSA, the outer `if`'s value would leak the
            # return-value type (`String` below).
            @testset "Base.@something with `return` fallback" begin
                let code = """
                    function f(x::Union{Int, Nothing}, y::Union{Int, Nothing})
                        out = if x isa Int
                            @something y return "no value"
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code)
                    outer_rng = range_of_kind(code, :if)
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Union{Int, Nothing}
                    # `out` at its trailing-line use site: the `String` from
                    # `return "no value"` exits the function rather than
                    # flowing through, so `out`'s narrowed type omits it
                    # (it's `Union{Int, Nothing}`, not `Union{Int, Nothing, String}`).
                    out_use_rng = findlast("out", code)
                    @test widenconst(get_type_for_range(ctx, out_use_rng)) === Union{Int, Nothing}
                end
            end

            # Unlike `@something y return ...` above (where `return` is in
            # the macrocall args and thus visible in `st0`), here the user
            # source has no `return` token at all — only the macro's
            # expansion emits one. `st0`-only walking would miss it.
            @testset "user-defined macro injecting `:return`" begin
                let code = """
                    function f(cond::Bool)
                        out = if cond
                            @return_zero
                        end
                        out
                    end
                    """
                    _, ctx = type_annotate(code, test_return_zero_module)
                    outer_rng = range_of_kind(code, :if)
                    # `Int` (from `return 0`) would leak in without st3 walking:
                    # `Union{Int, Nothing}` would be the wrong answer.
                    @test widenconst(get_type_for_range(ctx, outer_rng)) === Nothing
                end
            end
        end
    end
end

@testset HierarchicalTestSet "Destructure type preservation" begin
    # Tuple-destructuring assignment `a, b = sincos(x)` lowers to two slot
    # assignments via `iterate(t)` / `iterate(t, state)`. The slot positions
    # have to pick up the element type, not just `Any`, so each `a` / `b`
    # reference resolves to `Float64` after destructuring.
    @testset "slot types from tuple destructuring" begin
        let code = """
            function f(xs::Vector{Float64})
                a, b = sincos(xs[1])
                a + b
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "sincos(xs[1])"))) === Tuple{Float64, Float64}
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "a + b"))) === Float64
        end
    end

    # `(a, b) = rhs` — RHS query should surface the Tuple value, and each
    # LHS identifier its element type.
    @testset "tuple destructure keeps user-visible types" begin
        let code = """
            function f(x::Float64)
                (a, b) = sincos(x)
                a + b
            end
            """
            _, ctx = type_annotate(code)
            rhs_rng = range_of(code, "sincos(x)")
            @test widenconst(get_type_for_range(ctx, rhs_rng)) === Tuple{Float64, Float64}
            a_rng = let r = range_of(code, "(a, "); (first(r)+1):(first(r)+1) end
            b_rng = let r = range_of(code, ", b)"); (first(r)+2):(first(r)+2) end
            @test widenconst(get_type_for_range(ctx, a_rng)) === Float64
            @test widenconst(get_type_for_range(ctx, b_rng)) === Float64
        end

        # `a, b = rhs` (no parens) parses with the same `:tuple` LHS.
        let code = """
            function f(x::Float64)
                a, b = sincos(x)
                a + b
            end
            """
            _, ctx = type_annotate(code)
            rhs_rng = range_of(code, "sincos(x)")
            @test widenconst(get_type_for_range(ctx, rhs_rng)) ===
                Tuple{Float64, Float64}
        end

        # The iteration state is located at the RHS, too.
        let code = "function f(xs::Vector{Int}); a, b = xs; a + b; end"
            fi, ctx = type_annotate(code)
            @test query_all_types(fi, ctx, "xs") == Any[nothing, Vector{Int}]
        end

        # A user-written `:(=)` inside a destructure RHS sits within the destructure's
        # byte range but isn't synthetic — its type must still be annotated.
        let code = """
            function f()
                (a, b) = (x = 10; (x, x+1))
                a + b
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "x = 10"))) === Int
        end
        let code = """
            function f(s::String)
                a, b = let
                    x = parse(Int, s; base = 16)
                    (x, x)
                end
                a + b
            end
            """
            _, ctx = type_annotate(code)
            rng = range_of(code, "parse(Int, s; base = 16)")
            @test widenconst(get_type_for_range(ctx, rng)) === Int
            @test only(get_matches_for_range(ctx, rng)).method.name === :parse
        end
        let code = """
            function f(out::Vector{Bool}, bounds::Vector{@NamedTuple{lo::Int,hi::Int}}, x::Int)
                out[findfirst(bounds) do b
                    (; lo, hi) = b
                    lo <= x <= hi
                end] = true
            end
            """
            _, ctx = type_annotate(code)
            rng = let r = range_of(code, ") = b"); last(r):last(r) end
            @test widenconst(get_type_for_range(ctx, rng)) === @NamedTuple{lo::Int, hi::Int}
        end
    end

    # `(; a, b) = nt` — RHS query should surface the NamedTuple value, and
    # each LHS identifier its field type.
    @testset "named-tuple destructure keeps user-visible types" begin
        let code = """
            function f(nt::@NamedTuple{a::Int, b::UInt})
                (; a, b) = nt
                return nothing
            end
            """
            _, ctx = type_annotate(code)
            nt_rhs_rng = let r = range_of(code, "= nt\n")
                (first(r) + 2):(first(r) + 3)
            end
            @test widenconst(get_type_for_range(ctx, nt_rhs_rng)) === @NamedTuple{a::Int, b::UInt}
            b_lhs_rng = let r = range_of(code, ", b)")
                (first(r) + 2):(first(r) + 2)
            end
            @test widenconst(get_type_for_range(ctx, b_lhs_rng)) === UInt
        end
    end

    # `for (a, b) in iter` is also a destructure form; each LHS identifier
    # should resolve to its element type.
    @testset "for-loop destructure keeps user-visible types" begin
        let code = """
            function f(xs::Vector{Tuple{Int, Float64}})
                for (i, x) in xs
                    @info i x
                end
            end
            """
            _, ctx = type_annotate(code)
            i_rng = let r = range_of(code, "(i, "); (first(r)+1):(first(r)+1) end
            x_rng = let r = range_of(code, ", x)"); (first(r)+2):(first(r)+2) end
            @test widenconst(get_type_for_range(ctx, i_rng)) === Int
            @test widenconst(get_type_for_range(ctx, x_rng)) === Float64
        end
    end
end

@testset HierarchicalTestSet "Multi-position / composition behaviors" begin
    # Chained dotted access on a dereferenced `Ref`: `Ref(...)[].field`
    # exercises `:.` → `:ref` → `:call` composition. Each link in the chain
    # has to land its own `:type` for editor features (hover / inlay) to
    # show useful information when the cursor is anywhere along the access.
    @testset "property access via dereferenced Ref" begin
        let code = "Ref((; scale = 2.0))[].scale"
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "Ref((; scale = 2.0))"))) ===
                Base.RefValue{NamedTuple{(:scale,), Tuple{Float64}}}
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "Ref((; scale = 2.0))[]"))) ===
                NamedTuple{(:scale,), Tuple{Float64}}
            @test widenconst(get_type_for_range(
                ctx, range_of(code, "Ref((; scale = 2.0))[].scale"))) ===
                Float64
        end
    end

    # Multi-reference exhaustiveness: every occurrence of `cfg` / `raw` /
    # `result` in the body should be annotated, not just the first. Catches
    # regressions where annotation only reaches the binding site or the last
    # assignment.
    @testset "every reference of a local gets annotated" begin
        let code = """
            function f(xs::Vector{Float64})
                cfg = (scale = 2.0, offset = 1)
                raw = abs(sin(cos(cfg.scale)))
                result = raw * cfg.offset
                result
            end
            """
            fi, ctx = type_annotate(code)
            cfg_types = query_all_types(fi, ctx, "cfg")
            @test length(cfg_types) == 3 # binding + two field accesses
            @test all(t -> widenconst(t) ===
                NamedTuple{(:scale, :offset), Tuple{Float64, Int}}, cfg_types)
            raw_types = query_all_types(fi, ctx, "raw")
            @test length(raw_types) == 2 # binding + reference in `raw * cfg.offset`
            @test all(t -> widenconst(t) === Float64, raw_types)
            result_types = query_all_types(fi, ctx, "result")
            @test length(result_types) == 2 # binding + tail reference
            @test all(t -> widenconst(t) === Float64, result_types)
        end
    end

    # Type narrowing across control flow: each `xxx` reference within a
    # branch should pick up its branch-narrowed type (Int / String).
    @testset "narrowed type across control flow" begin
        let code = """
            function f(xxx::Union{Int, String})
                if xxx isa Int
                    sin(xxx)
                else
                    uppercase(xxx)
                end
            end
            """
            fi, ctx = type_annotate(code)
            types = query_all_types(fi, ctx, "xxx")
            @test any(t -> widenconst(t) === Int, types)
            @test any(t -> widenconst(t) === String, types)
        end
    end
end

@testset HierarchicalTestSet "Pipeline-level edge cases" begin
    # JuliaSyntax doesn't bail on incomplete source — it produces a partial tree with
    # `:error` siblings around the well-formed parts. `get_inferrable_tree` strips those
    # error nodes, and JuliaLowering happily lowers what remains, so type queries on the
    # well-formed portion come back accurate. This is what powers completion past `.` on
    # a half-typed buffer.
    @testset "partial inference on incomplete source" begin
        # Toplevel `sin(`: the trailing `(error-t)` arg is stripped, leaving `(call sin)`.
        # The `sin` reference itself still resolves — usable for signature help on a half-typed call.
        let code = "sin("
            _, ctx = type_annotate(code)
            @test get_type_for_range(ctx, range_of(code, "sin")) === Core.Const(sin)
        end
        # `:error` buried inside a function body: the body parses to `(. x (inert end))`
        # plus a sibling `:error`, stripping the latter leaves a well-formed function.
        # The body's `x` reference picks up the parameter's declared type, which is
        # what completion on `x.|` needs.
        let code = """
            function f(x::Some{String})
                x.
            end
            """
            fi, ctx = type_annotate(code)
            x_types = query_all_types(fi, ctx, "x")
            @test any(t -> widenconst(t) === Some{String}, x_types)
        end
        # Locally bound variable with no declared type: `s` gets `Float64` from `sum(xs)`,
        # which the analysis must recover — AST reading alone can't.
        let code = """
            function f(xs::Vector{Float64})
                s = sum(xs)
                s.
            end
            """
            fi, ctx = type_annotate(code)
            s_types = query_all_types(fi, ctx, "s")
            @test any(t -> widenconst(t) === Float64, s_types)
        end
    end

    # Top-level bare assignment `x = sin(1.0)` lowers to a thunk that
    # prepends `Core.declare_global(Main, :x, true)` + `Expr(:latestworld)`
    # before the RHS. Without intervention the world bump would make
    # `abstract_eval_globalref` widen `Main.sin` to `Any` and the call to
    # infer as `Any`; `strip_latestworld!` neutralizes the directive
    # before inference so the RHS keeps a precise `Float64`.
    @testset "top-level bare assignment RHS" begin
        code = "global x = sin(1.0)"
        _, ctx = type_annotate(code)
        @test widenconst(get_type_for_range(ctx, range_of(code, "sin(1.0)"))) === Float64
    end

    @testset "JET.AbstractBindingState integration" begin
        # Exercising `concretize_abstract_binding_state_load`-based global binding type resolution
        let context_module = Module(:type_annotation_abstract_binding_state)
            binding_state = JETLSCore.JET.AbstractBindingState(true, false, Vector{Int})
            Core.eval(context_module, Expr(:const, :THETA, binding_state))
            code = """
                for x in THETA
                    x + 1
                end
                """
            _, ctx = type_annotate(code, context_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "THETA"))) === Vector{Int}
            @test widenconst(get_type_for_range(ctx, range_of(code, "x"))) === Int
            @test widenconst(get_type_for_range(ctx, range_of(code, "x + 1"))) === Int
        end

        # Exercising `abstract_binding_state_const_value`-based signature type resolution
        let context_module = Module(:type_annotation_abstract_binding_state_signature)
            binding_state = JETLSCore.JET.AbstractBindingState(true, false, Core.Const(Int))
            Core.eval(context_module, Expr(:const, :MyInt, binding_state))
            code = "func(x::MyInt) = sin(x)"
            _, ctx = type_annotate(code, context_module)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)"))) === Float64
        end
    end

    # `get_inferrable_tree` does not bind `MACRO_DIAGNOSTIC_SINK`, so stubs that call
    # `push_macro_error!` (e.g. `Threads.@spawn` on an unsupported threadpool literal)
    # become no-ops and the macrocall still expands. Without this, a single such invalid
    # macrocall in a function body would propagate a `MacroExpansionError` out of
    # `expand_forms_1`, `get_inferrable_tree` would return `nothing`, and every
    # `hover` / `inlay` / `signature-help` in the enclosing toplevel would go dark.
    @testset "recoverable macro stub error keeps enclosing toplevel inferrable" begin
        code = """
        function f(xs::Vector{Float64})
            s = sum(xs)
            t = Threads.@spawn :badname sin(s)
            fetch(t)
        end
        """
        fi, ctx = type_annotate(code)
        # Surface lookup for the macro body's `sin(s)` returns `Float64`.
        @test widenconst(get_type_for_range(ctx, range_of(code, "sin(s)"))) === Float64
        # Every `s` reference is annotated as `Float64`.
        s_types = query_all_types(fi, ctx, "s")
        @test count(t -> widenconst(t) === Float64, s_types) == 2
    end

    @testset "type annotation for calls whose result is unused" begin
        let code = """
            function f(x::Float64)
                sin(x)
                return cos(x)
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)"))) === Float64
            @test widenconst(get_type_for_range(ctx, range_of(code, "cos(x)"))) === Float64
        end

        let code = """
            function f()
                g(x::Float64) = begin
                    sin(x)
                    cos(x)
                end
                return g(1.0)
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)"))) === Float64
            @test widenconst(get_type_for_range(ctx, range_of(code, "cos(x)"))) === Float64
        end

        let code = """
            function f(xs::Vector{Float64})
                map(xs) do x::Float64
                    sin(x)
                    cos(x)
                end
            end
            """
            _, ctx = type_annotate(code)
            @test widenconst(get_type_for_range(ctx, range_of(code, "sin(x)"))) === Float64
            @test widenconst(get_type_for_range(ctx, range_of(code, "cos(x)"))) === Float64
            map_call = range_of(code, "map(xs) do x::Float64\n        sin(x)\n        cos(x)\n    end")
            @test widenconst(get_type_for_range(ctx, map_call)) === Vector{Float64}
        end
    end
end

@testset HierarchicalTestSet "get_matches_for_range" begin
    # CC's dispatch picks the `sin` method matching `Float64` for `sin(1.0)`;
    # matches should narrow to just that one method even though `sin` has many overloads.
    @testset "narrows to the dispatched method" begin
        let code = "sin(1.0)"
            _, ctx = type_annotate(code)
            ms = get_matches_for_range(ctx, range_of(code, "sin(1.0)"))
            @test ms isa Vector{Core.MethodMatch}
            @test length(ms) == 1
            m = only(ms).method
            @test m.name === :sin
            # The dispatched method covers `Float64`; could be a parametric
            # `where T<:Union{Float32,Float64}` definition in Base.
            @test Tuple{typeof(sin), Float64} <: m.sig
        end
    end

    # `:ref` (`xs[i]`) lowers to a `getindex` call, so its matches expose
    # the dispatched `getindex` method.
    @testset "exposes operator dispatch for `:ref`" begin
        let code = "let arr = Int[1, 2, 3], i = 1; arr[i]; end"
            _, ctx = type_annotate(code)
            ms = get_matches_for_range(ctx, range_of(code, "arr[i]"))
            @test ms isa Vector{Core.MethodMatch}
            @test length(ms) == 1
            m = only(ms).method
            @test m.name === :getindex
            # The dispatched method covers `Float64`; could be a parametric
            # `where T<:Union{Float32,Float64}` definition in Base.
            @test Tuple{typeof(getindex), Vector{Int}, Int} <: m.sig
        end
    end

    # Non-call surfaces (a local binding occurrence, an `if` expression, …) don't carry a
    # `:matches` attribute on any `:call` at their byte range
    @testset "returns nothing for non-call surfaces" begin
        let code = "let x = 42; x; end"
            _, ctx = type_annotate(code)
            @test get_matches_for_range(ctx, range_of(code, "x = 42")) === nothing
        end
    end

    @testset "kwcall with unresolved callee returns nothing" begin
        let code = "undefined_function_for_test(99; kw1=10, kw2=20)"
            _, ctx = type_annotate(code)
            @test get_matches_for_range(ctx, range_of(code, code)) === nothing
        end
    end

    @testset "assigned call exposes its own dispatch" begin
        let code = """X = parse(Int, "10"; base = 10)"""
            _, ctx = type_annotate(code)
            ms = get_matches_for_range(ctx, range_of(code, """parse(Int, "10"; base = 10)"""))
            @test ms isa Vector{Core.MethodMatch}
            @test only(ms).method.name === :parse
        end
        let code = """
            let s = "10"
                y::Float64 = parse(Int, s; base = 10)
            end
            """
            _, ctx = type_annotate(code)
            ms = get_matches_for_range(ctx, range_of(code, "parse(Int, s; base = 10)"))
            @test ms isa Vector{Core.MethodMatch}
            @test only(ms).method.name === :parse
        end
    end

    @testset "destructured indexed target exposes `setindex!`" begin
        let code = """
            function f(s::Vector{Float64}, c::Vector{Float64}, x::Float64)
                s[1], c[1] = sincos(x)
            end
            """
            _, ctx = type_annotate(code)
            ms = get_matches_for_range(ctx, range_of(code, "s[1]"))
            @test ms isa Vector{Core.MethodMatch}
            @test all(m -> m.method.name === :setindex!, ms)
        end
    end
end

# Only `WeakRef`s may leave this function, so that nothing in the caller roots the closures
@noinline function analyzed_closure_refs(code::AbstractString; reuse_native_inference::Bool)
    _, ctx = type_annotate(code; reuse_native_inference)
    methods = IdSet{Method}()
    for typ in values(ctx.annotations.types)
        typ isa CC.PartialOpaque && push!(methods, typ.source::Method)
    end
    return WeakRef[WeakRef(method) for method in methods]
end

is_alive(ref::WeakRef) = ref.value !== nothing

@testset HierarchicalTestSet "analyzed closures are freed" begin
    for code in (
            "count_greater(xs::Vector{Int}, y::Int) = count(x -> x > y && iseven(x), xs)",
            # `forward_callback` reaches the closure only through the edges of `callback`
            "forward(x::Int, y::Int) = forward_callback(z -> z + y, x)",
            """
            function nested(xss::Vector{Vector{Int}}, y::Int)
                map(xss) do xs
                    filter(x -> any(z -> z == x + y, xs), xs)
                end
            end
            """,
        ), reuse_native_inference in (false, true)
        refs = analyzed_closure_refs(code; reuse_native_inference)
        @test !isempty(refs)
        # A single collection may not free everything, while a leaked closure survives all
        for _ = 1:5
            any(is_alive, refs) || break
            GC.gc()
        end
        @test !any(is_alive, refs)
    end
end

# The analyzed package, a module of its own root as the modules of packages are, unlike
# the modules of script analysis, which are submodules of `Main`
const native_reuse_module = ccall(:jl_new_module, Ref{Module}, (Any, Ptr{Cvoid}), :native_reuse_module, C_NULL)
Core.eval(native_reuse_module, :(using Base))
Core.eval(native_reuse_module, quote
    struct NativeReuseArg
        x::Int
    end
    native_reuse_callee(a::NativeReuseArg) = a.x
    # `precompile` puts these specializations into the native inference cache
    precompile(isequal, (NativeReuseArg, NativeReuseArg))
    precompile(native_reuse_callee, (NativeReuseArg,))
end)

function codeinst_owners(mi::Core.MethodInstance)
    owners = Any[]
    isdefined(mi, :cache) || return owners
    ci = mi.cache
    while true
        push!(owners, ci.owner)
        isdefined(ci, :next) || return owners
        ci = ci.next
    end
end

has_codeinst_owned_by(mi::Core.MethodInstance, @nospecialize(owner)) =
    any(o -> o === owner, codeinst_owners(mi))

@testset HierarchicalTestSet "reuse_native_inference" begin
    (; NativeReuseArg, native_reuse_callee) = native_reuse_module
    isequal_mi = CC.specialize_method(
        Base._which(Tuple{typeof(isequal),NativeReuseArg,NativeReuseArg}))
    callee_mi = CC.specialize_method(
        Base._which(Tuple{typeof(native_reuse_callee),NativeReuseArg}))
    code = """
        function use_native_reuse_arg(a::NativeReuseArg)
            return isequal(a, a), native_reuse_callee(a)
        end
        """
    for reuse_native_inference in (true, false)
        _, ctx = type_annotate(code, native_reuse_module; reuse_native_inference)
        @test get_type_for_range(ctx, range_of(code, "isequal(a, a)")) === Bool
        @test get_type_for_range(ctx, range_of(code, "native_reuse_callee(a)")) === Int
        # only the calls to methods defined outside the root module of the analyzed code
        # are served from the native cache
        boundary = reuse_native_inference ?
            Base.PkgId(Base.moduleroot(native_reuse_module)) : nothing
        owner = JETLSCore.TypeAnnotation.ASTTypeAnnotatorToken(boundary)
        @test has_codeinst_owned_by(isequal_mi, owner) == !reuse_native_inference
        @test has_codeinst_owned_by(callee_mi, owner)
    end
end

# A dependency of the analyzed code, a module of its own root unlike
# `Module(:NativeReuseLib)`, which is a submodule of `Main`
const native_reuse_lib = ccall(:jl_new_module, Ref{Module}, (Any, Ptr{Cvoid}), :NativeReuseLib, C_NULL)
Core.eval(native_reuse_lib, :(using Base))
Core.eval(native_reuse_lib, quote
    @noinline choose(x, flag::Bool) = flag ? x : missing
    inner(x) = choose(x, true)
    wrap(x) = inner(x)
    struct FunctionParam{f} end
    apply(::FunctionParam{f}, x) where {f} = f(x)
end)
# native inference does not const-prop' `choose(x, true)`, while `ASTTypeAnnotator` does
precompile(native_reuse_lib.inner, (Int,))
Core.eval(native_reuse_module, :(const NativeReuseLib = $native_reuse_lib))

@testset HierarchicalTestSet "reuse_native_inference with another root module" begin
    # `wrap(::Int)`, which the native cache lacks, is inferred with the native result of
    # `inner(::Int)`, and cached
    code = "wrap_int(x::Int) = NativeReuseLib.wrap(x)"
    _, ctx = type_annotate(code, native_reuse_module; reuse_native_inference = true)
    @test get_type_for_range(ctx, range_of(code, "NativeReuseLib.wrap(x)")) == Union{Missing,Int}
    # so does script analysis, whose code is rooted in `Main`
    let context_module = Module(:NativeReuseScript)
        Core.eval(context_module, :(const NativeReuseLib = $native_reuse_lib))
        _, ctx = type_annotate(code, context_module; reuse_native_inference = true)
        @test get_type_for_range(ctx, range_of(code, "NativeReuseLib.wrap(x)")) ==
            Union{Missing,Int}
    end
    # the analysis of `NativeReuseLib` itself infers `inner(::Int)` instead of using that
    # cache
    code = "wrap_int(x::Int) = wrap(x)"
    _, ctx = type_annotate(code, native_reuse_lib; reuse_native_inference = true)
    @test get_type_for_range(ctx, range_of(code, "wrap(x)")) === Int
end

@testset HierarchicalTestSet "reuse_native_inference with the virtual modules of a package" begin
    # JET analyzes a package in a new root module with the same UUID every time
    uuid = Base.UUID("6f0b1a52-5d2e-4c7f-9a51-0c1d2e3f4a5b")
    function new_package_root()
        mod = ccall(:jl_new_module, Ref{Module}, (Any, Ptr{Cvoid}), :NativeReusePkg, C_NULL)
        ccall(:jl_set_module_uuid, Cvoid, (Any, NTuple{2,UInt64}),
            mod, convert(NTuple{2,UInt64}, uuid))
        Core.eval(mod, :(using Base))
        return mod
    end
    T = Tuple{Int8,UInt16,Float16,Int128} # not in the native cache
    first_mi = CC.specialize_method(Base._which(Tuple{typeof(first),T}))
    code = "use_first(x::Tuple{Int8,UInt16,Float16,Int128}) = first(x)"
    for _ = 1:2
        _, ctx = type_annotate(code, new_package_root(); reuse_native_inference = true)
        @test get_type_for_range(ctx, range_of(code, "first(x)")) === Int8
    end
    # the analyses share the result of `first(::T)` that they inferred
    @test count(o -> o isa JETLSCore.TypeAnnotation.ASTTypeAnnotatorToken,
        codeinst_owners(first_mi)) == 1
end

@testset HierarchicalTestSet "reuse_native_inference with `JET.AbstractBindingState` placeholders" begin
    let context_module = Module(:NativeReuseScript)
        Core.eval(context_module, quote
            # script analysis leaves the value of `NAMES` as a placeholder
            const NAMES = $(JETLSCore.JET.AbstractBindingState(true, false, Vector{String}))
            label(i::Int) = NAMES[i]
            # native inference reads the placeholder as the value of `NAMES`, and caches
            # `Core.Const(nothing)` for this
            precompile(iterate, (Base.Generator{Vector{Int},typeof(label)},))
        end)
        code = "first_label(ids::Vector{Int}) = first(Iterators.map(label, ids))"
        _, ctx = type_annotate(code, context_module; reuse_native_inference = true)
        @test get_type_for_range(ctx, range_of(code, "first(Iterators.map(label, ids))")) ===
            String
    end
    let script_module = Module(:NativeReuseScript)
        # test files define their code in a module of the virtual module of script analysis
        Core.eval(script_module, :(module Child
            const COEFS = $(JETLSCore.JET.AbstractBindingState(true, false, Vector{Float64}))
            score(i::Int) = COEFS[i]
            # `typeof(score)` is too deep in the type of this fused broadcast to be checked
            predict(ids::Vector{Int}) = 1 ./ (1 .+ exp.(-0.2 .* (score.(ids) .- 3.0)))
            precompile(predict, (Vector{Int},))
        end))
        context_module = Core.eval(script_module, :Child)::Module
        code = "predict2(ids::Vector{Int}) = 1 ./ (1 .+ exp.(-0.2 .* (score.(ids) .- 3.0)))"
        _, ctx = type_annotate(code, context_module; reuse_native_inference = true)
        @test get_type_for_range(ctx,
            range_of(code, "1 ./ (1 .+ exp.(-0.2 .* (score.(ids) .- 3.0)))")) === Vector{Float64}
    end
    let context_module = Module(:NativeReuseScript)
        Core.eval(context_module, quote
            const NativeReuseLib = $native_reuse_lib
            const NAMES = $(JETLSCore.JET.AbstractBindingState(true, false, Vector{String}))
            label(i::Int) = NAMES[i]
            # `uppercase ∘ label` is a value parameter of the argument type
            precompile(NativeReuseLib.apply,
                (NativeReuseLib.FunctionParam{uppercase ∘ label}, Int))
        end)
        target = "NativeReuseLib.apply(NativeReuseLib.FunctionParam{uppercase ∘ label}(), i)"
        code = "first_label(i::Int) = $target"
        _, ctx = type_annotate(code, context_module; reuse_native_inference = true)
        @test get_type_for_range(ctx, range_of(code, target)) === String
    end
end

@testset HierarchicalTestSet "iterator_upper_bound_type with `JET.AbstractBindingState` placeholders" begin
    let context_module = Module(:IteratorUpperBoundScript)
        Core.eval(context_module, quote
            const NAMES = $(JETLSCore.JET.AbstractBindingState(true, false, Vector{String}))
            label(i::Int) = NAMES[i]
        end)
        target = "[uppercase(s) for s in Iterators.map(label, ids)]"
        code = "let ids = [1, 2]; $target; end"
        _, ctx = type_annotate(code, context_module; reuse_native_inference = true)
        @test get_type_for_range(ctx, range_of(code, target)) === Vector{String}
        # the inference of the element type leaves no result for the native cache
        label = Core.eval(context_module, :label)
        iterate_mi = CC.specialize_method(
            Base._which(Tuple{typeof(iterate),Base.Generator{Vector{Int},typeof(label)}}))
        @test !has_codeinst_owned_by(iterate_mi, nothing)
    end
end

end # module test_type_annotation
