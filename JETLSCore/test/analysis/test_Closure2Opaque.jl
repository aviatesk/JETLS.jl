module test_closure_to_opaque

using Test
using JETLSCore
using JETLSCore: JL, JS, rewrite_local_closures_to_opaque

module lowering_module end

# Run the rewrite + the rest of JL lowering, then `Core.eval` the resulting
# `:thunk` so tests can assert against the runtime value the rewritten IR
# produces. Returns `(value, st3_oc)` — `st3_oc` is the post-rewrite tree so
# tests can assert structural facts (e.g. an OC was actually emitted).
function rewrite_lower_eval(code::AbstractString)
    context_module = lowering_module
    fi = JETLSCore.FileInfo(1, code, @__FILE__; cache_tree0 = true)
    st0_top = JETLSCore.build_syntax_tree(fi)
    last_value = Ref{Any}(nothing)
    last_st3_oc = Ref{Union{JETLSCore.SyntaxTree,Nothing}}(nothing)
    world = Base.get_world_counter()
    JETLSCore.iterate_toplevel_tree(st0_top) do st0::JETLSCore.SyntaxTree
        result = JETLSCore.TypeAnnotation.get_inferrable_tree(st0, context_module, world)
        result === nothing && error("get_inferrable_tree failed for: $code")
        (; ctx3, st3) = result
        st3_oc = rewrite_local_closures_to_opaque(ctx3, st3)
        ctx4, st4 = JL.convert_closures(ctx3, st3_oc)
        _, st5 = JL.linearize_ir(ctx4, st4)
        lwr = JL.to_lowered_expr(st5)
        last_value[] = Core.eval(context_module, lwr)
        last_st3_oc[] = st3_oc
        return nothing
    end
    JETLSCore.check_syntax_tree0(fi)
    return (last_value[], last_st3_oc[])
end

# Variant that stops before `Core.eval`, for cases where the lowered code goes
# through paths whose runtime requirements aren't met on the current Julia
# (e.g. synthetic-struct closures' `declare_const` is v1.14-only). Returns the
# post-rewrite tree only — sufficient for structural assertions like "the
# rewrite did NOT fire for this shape".
function rewrite_only(code::AbstractString)
    context_module = lowering_module
    fi = JETLSCore.FileInfo(1, code, @__FILE__; cache_tree0 = true)
    st0_top = JETLSCore.build_syntax_tree(fi)
    last_st3_oc = Ref{Union{JETLSCore.SyntaxTree,Nothing}}(nothing)
    world = Base.get_world_counter()
    JETLSCore.iterate_toplevel_tree(st0_top) do st0::JETLSCore.SyntaxTree
        result = JETLSCore.TypeAnnotation.get_inferrable_tree(st0, context_module, world)
        result === nothing && error("get_inferrable_tree failed for: $code")
        (; ctx3, st3) = result
        last_st3_oc[] = rewrite_local_closures_to_opaque(ctx3, st3)
        return nothing
    end
    JETLSCore.check_syntax_tree0(fi)
    return last_st3_oc[]
end

# Count `:_opaque_closure` nodes in `tree`. Used to verify the rewrite emits
# exactly one OC per source-level closure (no synthetic duplication).
function count_opaque_closures(tree::JETLSCore.SyntaxTree)
    n = JS.head(tree) === :_opaque_closure ? 1 : 0
    if !JS.is_leaf(tree)
        for c in JS.children(tree)
            n += count_opaque_closures(c)
        end
    end
    return n
end

@testset "single-method closure → OC" begin
    let (val, tree) = rewrite_lower_eval("""
            let f = x -> 2x
                f(21)
            end
            """)
        @test val == 42
        @test count_opaque_closures(tree) == 1
    end

    let (val, tree) = rewrite_lower_eval("""
            let f = (x::Int) -> x + 1
                f(41)
            end
            """)
        @test val == 42
        @test count_opaque_closures(tree) == 1
    end

    let (val, tree) = rewrite_lower_eval("""
            let
                function inner(x)
                    x * 3
                end
                inner(14)
            end
            """)
        @test val == 42
        @test count_opaque_closures(tree) == 1
    end
end

@testset "captured variables" begin
    let (val, tree) = rewrite_lower_eval("""
            let y = 10
                f = x -> x + y
                f(32)
            end
            """)
        @test val == 42
        @test count_opaque_closures(tree) == 1
    end

    let (val, tree) = rewrite_lower_eval("""
            let a = 2,
                b = 20
                f = x -> a*x + b
                f(11)
            end
            """)
        @test val == 42
        @test count_opaque_closures(tree) == 1
    end
end

@testset "static parameters" begin
    @static if isdefinedglobal(Core, :define_method)
        let (val, _) = rewrite_lower_eval("""
                function outer_static_capture(x::T) where T
                    f = (y::T) -> T(x + y)
                    f(x)
                end
                outer_static_capture(21)
                """)
            @test val == 42
        end
    end

    let tree = rewrite_only("""
            function outer_static_capture_tree(x::T) where T
                f = (y::T) -> T(x + y)
                f(x)
            end
            """)
        @test count_opaque_closures(tree) == 1
    end
end

@testset "limitations: unsupported local method shapes fall through" begin
    @testset "method-owned static parameters" begin
        let tree = rewrite_only("""
                let f(y::S) where S = y
                    f(42)
                end
                """)
            @test count_opaque_closures(tree) == 0
        end
    end

    @testset "generated local methods" begin
        let tree = rewrite_only("""
                let
                    @generated f(x) = :(x)
                    f(42)
                end
                """)
            @test count_opaque_closures(tree) == 0
        end
    end
end

@testset "return type annotation" begin
    # Literal `::RT` on the closure: native `f(y)::T = body` lowers to
    # `convert(T, body)::T`, and the rewrite preserves that by passing the
    # whole `lambda` subtree into `:_opaque_closure` — we don't use OC's
    # own `rt_lb`/`rt_ub` slots (which would assert without converting).
    let (val, tree) = rewrite_lower_eval("""
            let f(y)::Float64 = 2.0 + y
                f(3.0)
            end
            """)
        @test val === 5.0
        @test count_opaque_closures(tree) == 1
    end
    # Convert-not-just-assert check: with native `convert + typeassert`
    # semantics, `2.0 + 3.0 == 5.0` becomes `convert(Int, 5.0) === 5`.
    # If someone later replaced this with OC's `_->Int` slot, the same
    # body would `TypeError: expected Int, got Float64`.
    let (val, tree) = rewrite_lower_eval("""
            let f(y)::Int = 2.0 + y
                f(3.0)
            end
            """)
        @test val === 5
        @test count_opaque_closures(tree) == 1
    end

    # Computed `::typeof(x)` referring to a captured variable.
    let (val, tree) = rewrite_lower_eval("""
            let x = 1.5
                f(y)::typeof(x) = x + y
                f(2.5)
            end
            """)
        @test val === 4.0
        @test count_opaque_closures(tree) == 1
    end
end

@testset "vararg closure" begin
    let (val, tree) = rewrite_lower_eval("""
            let f = (xs...,) -> sum(xs)
                f(1, 2, 3, 4, 5)
            end
            """)
        @test val == 15
        @test count_opaque_closures(tree) == 1
    end

    for (vararg, args, expected) in (
            ("xs::Int...", "1, 2, 3", (1, 2, 3)),
            ("xs::Vararg", "1, 2.0", (1, 2.0)),
            ("xs::Vararg{Int}", "1, 2, 3", (1, 2, 3)),
            ("xs::Vararg{Int,2}", "1, 2", (1, 2)),
            ("x, xs::Vararg{Int,2}", "0, 1, 2", (1, 2)))
        @testset "$vararg" begin
            val, tree = rewrite_lower_eval("""
                let f = ($vararg) -> xs
                    f($args)
                end
                """)
            @test val === expected
            @test count_opaque_closures(tree) == 1
        end
    end
end

@testset "sibling closures (different names)" begin
    # Two single-method closures in the same scope — each is independently
    # eligible, so the rewrite fires for both and the resulting OCs don't
    # interfere (each gets its own LHS binding).
    let (val, tree) = rewrite_lower_eval("""
            let
                f = x -> 2x
                g = x -> x + 10
                (f(21), g(32))
            end
            """)
        @test val == (42, 42)
        @test count_opaque_closures(tree) == 2
    end

    let (val, tree) = rewrite_lower_eval("""
            let
                function inc(x)
                    x + 1
                end
                function dbl(x)
                    x * 2
                end
                (inc(41), dbl(21))
            end
            """)
        @test val == (42, 42)
        @test count_opaque_closures(tree) == 2
    end
end

@testset "nested closures" begin
    let (val, tree) = rewrite_lower_eval("""
            let outer = x -> begin
                    inner = y -> x + y
                    inner(10)
                end
                outer(32)
            end
            """)
        @test val == 42
        @test count_opaque_closures(tree) == 2
    end

    # Regression: nested typed closures must each get their own user-argtypes
    # (no cross-attribution from inner to outer).
    let (val, tree) = rewrite_lower_eval("""
            let outer = (x::Int) -> begin
                    inner = (y::Float64) -> x + y
                    inner(2.5)
                end
                outer(3)
            end
            """)
        @test val === 5.5
        @test count_opaque_closures(tree) == 2
    end

    # Same shape via cartesian comprehension lowering.
    let (val, tree) = rewrite_lower_eval("""
            let xs = [1, 2, 3], ys = [10.0, 20.0]
                [x + y for x::Int in xs for y::Float64 in ys]
            end
            """)
        @test val == [11.0, 21.0, 12.0, 22.0, 13.0, 23.0]
        @test count_opaque_closures(tree) == 2
    end

    let (val, tree) = rewrite_lower_eval("""
            let watched = Set(["src/A.jl"]), batches = [["src/A.jl", "src/B.jl"]]
                only(map(batches) do changed_files
                    any(path -> path in watched, changed_files)
                end)
            end
            """)
        @test val === true
        @test count_opaque_closures(tree) == 2
    end

    let (val, tree) = rewrite_lower_eval("""
            let a = 1, b = 10
                inner() = a
                v1 = inner
                function mid()
                    inner() = a + b
                end
                mid()
                v2 = inner
                (v1(), v2())
            end
            """)
        @test val == (1, 11)
        @test count_opaque_closures(tree) == 3
    end
end

@testset "do-block as map argument" begin
    let (val, tree) = rewrite_lower_eval("""
            let xs = [1, 2, 3]
                map(xs) do x
                    2x
                end
            end
            """)
        @test val == [2, 4, 6]
        @test count_opaque_closures(tree) == 1
    end
end

# Multi-method local closures aren't representable as a single OC, so the rewrite
# must skip them and let `JL.convert_closures` produce a synthetic struct. JL can
# place methods in separate inner blocks, so scanning sibling `:method_defs`
# nodes is insufficient. `collect_multi_method_bindings` counts `:method` nodes
# per `ClosureKey` across the tree, allowing both definitions to bypass the rewrite.
@testset "multi-method local closure should fall through" begin
    let tree = rewrite_only("""
            let
                f(x::Int) = x + 1
                f(x::String) = string(x, "!")
                (f(41), f("hi"))
            end
            """)
        @test count_opaque_closures(tree) == 0
    end
end

# Default-positional-arg closures: JL emits a single `method_defs` whose outer
# block packs both the default-filling forwarder (`f(x) = #self#(x, default)`)
# and the full body (`f(x, y) = ...`). An OC can only hold one method, so OC
# routing would either drop the full body or break the forwarder's self-call,
# making both eager body inference and call-site inference collapse to `Union{}`.
# `collect_multi_method_bindings` detects the in-node multi-method shape and
# routes these through the synthetic-struct path instead.
@testset "default-positional local closure should fall through" begin
    let tree = rewrite_only("""
            let
                f(x::Int, y::Int=1) = x * y
                f(42)
            end
            """)
        @test count_opaque_closures(tree) == 0
    end

    let tree = rewrite_only("""
            let
                f = (x::Int, y::Int=1) -> x * y
                f(42)
            end
            """)
        @test count_opaque_closures(tree) == 0
    end
end

# Keyword-argument closures fall through to the synthetic-struct path. JL splits
# a kwarg closure into a multi-method wrapper (positional dispatch + kwsorter)
# plus a single-method inner body helper that the wrapper's methods call.
# Without propagation, the helper alone would match the rewrite shape and become
# an OC in isolation, breaking the wrapper's synthetic-struct lowering when it
# tries to resolve the helper's `function_type`. `collect_multi_method_bindings`
# propagates from multi-method wrappers to any closure bindings their bodies
# reference, keeping the helper on the same path as its wrapper.
@testset "kwarg local closure should fall through" begin
    let tree = rewrite_only("""
            let
                f = (x::Int; kw::Int=1) -> x * kw
                f(42)
            end
            """)
        @test count_opaque_closures(tree) == 0
    end

    let tree = rewrite_only("""
            let
                f(x::Int; kw::Int=1) = x * kw
                f(42)
            end
            """)
        @test count_opaque_closures(tree) == 0
    end
end

# Multi-method *global* functions (default positional args / kwargs at top level)
# also produce multiple `:method`s for one binding, but they never go through
# synthetic-struct closure conversion, so they must not seed the propagation:
# single-method closures inside their bodies stay OC-rewritable.
@testset "closure inside multi-method global function" begin
    let tree = rewrite_only("""
            function withcls(x::Float64, b::Bool=false)
                y = rand()
                r = callback(x) do z::Float64
                    z + y
                end
                r
            end
            """)
        @test count_opaque_closures(tree) == 1
    end

    let tree = rewrite_only("""
            function withcls(x::Float64; kw::Int=1)
                y = rand()
                r = callback(x) do z::Float64
                    z + y
                end
                r
            end
            """)
        @test count_opaque_closures(tree) == 1
    end
end

# Regression for 3a648d0b: `rewrite_closure_block`'s old cost compounded to O(2^D) across
# `D` nested blocks, so real-world files effectively never finished.
# Verify that the performance issue does not reproduce using an artificial test case.
@testset "deep block nesting terminates" begin
    function nest_begins(depth::Int)
        body = "x = 1"
        for _ in 1:depth
            body = "begin\n$body\nend"
        end
        return body * "\n"
    end
    rewrite_only(nest_begins(5)) # JIT warmup
    @test @elapsed(rewrite_only(nest_begins(30))) < 5
end

end # module test_closure_to_opaque
