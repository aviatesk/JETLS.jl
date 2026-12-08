module test_cfg_analysis

using Test
using JETLSCore
using JETLSCore: JL, JS, BS

include("../setup.jl")
include("../jsjl-utils.jl")

module lowering_module end

# --- Undefined binding analysis ---

function get_undef_status(
        text::AbstractString;
        context_module::Module = lowering_module,
        world::UInt = Base.get_world_counter(),
        allow_noreturn_optimization::Vector{Symbol} = Symbol[]
    )
    st0 = jlparse(text; rule=:statement, filename=@__FILE__)
    (; ctx3, st3) = JETLSCore.jl_lower_for_scope_resolution(context_module, world, st0;
        trim_error_nodes=false, recover_from_macro_errors=false)
    (; undef_info) = JETLSCore.analyze_all_lambdas(ctx3, st3; allow_noreturn_optimization)
    result = Dict{String, Union{Nothing,Bool}}()
    for (binfo, info) in undef_info
        if !binfo.is_internal && binfo.kind == :local
            if !haskey(result, binfo.name)
                undef_uses = info.undef_uses
                result[binfo.name] =
                    isempty(undef_uses) ? false : any(first, undef_uses) ? true : nothing
            end
        end
    end
    return result
end

@testset HierarchicalTestSet "undef analysis" begin

@testset "sequential assignment then use" begin
    # Variable is assigned before use - definitely defined
    status = get_undef_status("""
    function f()
        y = 1
        println(y)
    end
    """)
    @test status["y"] === false
end

@testset "use before assignment" begin
    # Variable is used before any assignment - definitely undefined
    status = get_undef_status("""
    function f()
        println(y)
        y = 1
    end
    """)
    @test status["y"] === true
end

@testset "if-else both branches assign" begin
    # All branches assign - definitely defined at use
    status = get_undef_status("""
    function f()
        if rand() > 0.5
            y = 1
        else
            y = 2
        end
        println(y)
    end
    """)
    @test status["y"] === false
end

@testset "if-else one branch assigns" begin
    # Only one branch assigns - may be undefined
    status = get_undef_status("""
    function f()
        if rand() > 0.5
            y = 1
        else
            nothing
        end
        println(y)
    end
    """)
    @test status["y"] === nothing
end

@testset "nested if-else all paths assign" begin
    # All nested paths assign - definitely defined
    status = get_undef_status("""
    function f()
        if rand() > 0.5
            if rand() > 0.5
                y = 1
            else
                y = 2
            end
        else
            y = 3
        end
        println(y)
    end
    """)
    @test status["y"] === false
end

@testset "while loop" begin
    # Loop may not execute - may be undefined
    status = get_undef_status("""
    function f()
        local y
        while rand() > 0.5
            y = 1
        end
        println(y)
    end
    """)
    @test status["y"] === nothing
end

@testset "while true loop" begin
    # `while true` can only be left through `break` (or `return`/`throw`/`@goto`)
    status = get_undef_status("""
    function f(xs)
        local i, x
        k = 0
        while true
            k += 1
            i = k
            x = xs[k]
            x > 0 && break
        end
        return i, x
    end
    """)
    @test status["i"] === false
    @test status["x"] === false

    status = get_undef_status("""
    function f(c)
        local y
        while true
            c && break
            y = 1
            break
        end
        println(y)
    end
    """)
    @test status["y"] === nothing

    status = get_undef_status("""
    function f(c)
        local y
        while true
            y = 1
            c && @goto done
        end
        @label done
        println(y)
    end
    """)
    @test status["y"] === false
end

@testset "loop back edge before a use" begin
    # `f(false)` assigns `x` in the first iteration and returns it in the second.
    status = get_undef_status("""
    function f(c)
        local x
        while true
            c && return x
            x = 1
            c = true
        end
    end
    """)
    @test status["x"] === nothing

    # An unreachable assignment does not change that.
    status = get_undef_status("""
    function f(c)
        local x
        while true
            break
            x = 0
        end
        while true
            c && return x
            x = 1
            c = true
        end
    end
    """)
    @test status["x"] === nothing

    # Every execution reaches the use in the first iteration before the assignment.
    status = get_undef_status("""
    function f()
        local x
        while true
            println(x)
            x = 1
        end
    end
    """)
    @test status["x"] === true

    # A variable declared in the loop body is a fresh binding in every iteration,
    # so an assignment in an earlier iteration does not reach the use.
    status = get_undef_status("""
    function f(c)
        while true
            c && return x
            x = 1
            c = true
        end
    end
    """)
    @test status["x"] === true

    # `f(false, true)` leaves the loop after the assignment without the use.
    status = get_undef_status("""
    function f(c, d)
        while true
            c && return x
            x = 1
            d && break
        end
    end
    """)
    @test status["x"] === nothing

    # `f(false, true)` returns without evaluating `x`.
    status = get_undef_status("""
    function f(c, d)
        while true
            if c
                if d || x
                    return 1
                end
            end
            x = true
            c = true
        end
    end
    """)
    @test status["x"] === nothing

    # Lowering omits the `newvar` of `x`, since it is assigned before any branch, so
    # `f(true)` returns 1 from the second iteration.
    status = get_undef_status("""
    function f(c)
        c && @goto init
        while true
            return x
            @label init
            x = 1
        end
    end
    """)
    @test status["x"] === nothing

    # No `@goto` in the function can jump to a label in a closure.
    status = get_undef_status("""
    function f(c)
        y = 1
        cb = () -> begin
            @label inner
            y
        end
        while true
            c && return x
            x = 1
            c = true
        end
    end
    """)
    @test status["x"] === true
end

@testset "for loop" begin
    # Loop may not execute (empty range) - may be undefined
    status = get_undef_status("""
    function f()
        local y
        for i in 1:10
            y = i
        end
        println(y)
    end
    """)
    @test status["y"] === nothing
end

@testset "try-catch both assign" begin
    # Both try and catch blocks assign y, so y is always defined at use
    status = get_undef_status("""
    function f()
        local y
        try
            y = 1
        catch
            y = 2
        end
        println(y)
    end
    """)
    @test status["y"] === false
end

@testset "try-catch-else: catch assignment does not reach else" begin
    # `else` runs only when the try body completes normally, so it never sees
    # the assignment in `catch`
    status = get_undef_status("""
    function f(g)
        local y
        try
            g()
        catch
            y = 2
        else
            println(y)
        end
    end
    """)
    @test status["y"] === nothing
end

@testset "multiple variables" begin
    # Test multiple variables in same function
    status = get_undef_status("""
    function f()
        x = 1
        println(x)
        if rand() > 0.5
            y = 2
        end
        println(y)
        println(z)
        z = 3
    end
    """)
    @test status["x"] === false    # assigned before use
    @test status["y"] === nothing  # may not be assigned (branch)
    @test status["z"] === true     # used before assigned (straight-line)
end

@testset "assignment in both if branches with nested control flow" begin
    status = get_undef_status("""
    function f()
        if rand() > 0.5
            while rand() > 0.5
                nothing
            end
            y = 1
        else
            for i in 1:10
                nothing
            end
            y = 2
        end
        println(y)
    end
    """)
    @test status["y"] === false  # both branches assign at end
end

@testset "argument is always defined" begin
    status = get_undef_status("""
    function f(x)
        println(x)
    end
    """)
    # Arguments don't appear in our result (kind == :argument, not :local)
    @test !haskey(status, "x")
end

@testset "variable only assigned, never used" begin
    # If never used, "defined at all uses" is vacuously true
    status = get_undef_status("""
    function f()
        y = 1
    end
    """)
    @test status["y"] === false
end

@testset "short-circuit operand in a condition" begin
    # `f(true)` returns without evaluating `x`.
    status = get_undef_status("""
    function f(d)
        local x
        if d || x
            return 1
        end
        x = true
        return x
    end
    """)
    @test status["x"] === nothing

    status = get_undef_status("""
    function f(d)
        local x
        while d && x
            return 1
        end
        x = true
        return x
    end
    """)
    @test status["x"] === nothing

    # Also when the condition is a block ending in `||` or `&&`.
    status = get_undef_status("""
    function f(d)
        local x
        if (nothing; d || x)
            return 1
        end
        x = true
        return x
    end
    """)
    @test status["x"] === nothing

    status = get_undef_status("""
    function f(d)
        local x
        while (nothing; d && x)
            return 1
        end
        x = true
        return x
    end
    """)
    @test status["x"] === nothing

    # Every execution evaluates the first operand.
    status = get_undef_status("""
    function f(d)
        local x
        if x || d
            return 1
        end
        x = true
        return x
    end
    """)
    @test status["x"] === true

    # Only the executions evaluating every operand of `&&` take the true branch.
    status = get_undef_status("""
    function f(c, g)
        if c && (y = g()) !== nothing
            return y
        end
    end
    """)
    @test status["y"] === false

    # Likewise for the false branch of `||`.
    status = get_undef_status("""
    function f(c, g)
        if c || (y = g()) === nothing
            return nothing
        end
        return y
    end
    """)
    @test status["y"] === false
end

@testset "short-circuit outside a condition" begin
    # `f(false)` skips the assignment.
    status = get_undef_status("""
    function f(c)
        local y
        c && (y = 1)
        return y
    end
    """)
    @test status["y"] === nothing

    # `f(true)` skips the assignment.
    status = get_undef_status("""
    function f(c)
        local y
        c || (y = 1)
        return y
    end
    """)
    @test status["y"] === nothing

    # The assignment is correlated with the operands before it.
    status = get_undef_status("""
    function f(c::Bool)
        local y
        c && (y = 1)
        if c
            return y
        end
    end
    """)
    @test status["y"] === false

    status = get_undef_status("""
    function f(a::Bool, b::Bool)
        local y
        a && b && (y = 1)
        if a && b
            return y
        end
    end
    """)
    @test status["y"] === false

    # An `&&` operand of `||` in a condition is correlated likewise.
    status = get_undef_status("""
    function f(enabled::Bool, fallback::Bool)
        local limit
        enabled && (limit = 10)
        if (enabled && limit > 0) || fallback
            return 1
        end
    end
    """)
    @test status["limit"] === false

    status = get_undef_status("""
    function f(enabled::Bool, fallback::Bool)
        local limit
        enabled && (limit = 10)
        return (enabled && limit > 0) || fallback
    end
    """)
    @test status["limit"] === false

    status = get_undef_status("""
    function f(enabled::Bool, xs)
        local limit
        enabled && (limit = 10)
        for x in xs
            begin
                score = abs(x)
                enabled && score > limit
            end || continue
            println(x)
        end
    end
    """)
    @test status["limit"] === false

    status = get_undef_status("""
    function f(enabled::Bool)
        local x
        enabled && (x = 1)
        begin enabled end || (x = 2)
        return x
    end
    """)
    @test status["x"] === false

    # `f(false, true, true, g)` returns `started` without assigning it.
    status = get_undef_status("""
    function f(use_cache::Bool, trace::Bool, fallback::Bool, lookup)
        if (use_cache && begin
                trace && (started = time())
                lookup()
            end) || fallback
            trace && return started
        end
    end
    """)
    @test status["started"] === nothing

    status = get_undef_status("""
    function f(use_cache::Bool, trace::Bool, fallback::Bool, lookup)
        ok = (use_cache && begin
                trace && (started = time())
                lookup()
            end) || fallback
        if ok && trace
            return started
        end
    end
    """)
    @test status["started"] === nothing
end

@testset "correlated conditions" begin
    # Simple variable condition: `if x` assigns y, later `if x` uses y
    let status = get_undef_status("""
        function func(x::Bool)
            if x
                y = 42
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # Compound condition: not handled (only simple BindingId conditions)
    let status = get_undef_status("""
        function func(x)
            if x > 0
                y = 42
            end
            if x > 0
                return sin(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Condition variable reassigned between the two ifs invalidates
    let status = get_undef_status("""
        function func()
            x = rand(Bool)
            if x
                y = 42
            end
            x = rand(Bool)
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Assignment inside nested if within the first branch: conservative
    let status = get_undef_status("""
        function func(x, z)
            if x
                if z
                    y = 42
                end
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Multiple variables assigned in the first branch
    let status = get_undef_status("""
        function func(x::Bool)
            if x
                y = 42
                z = 10
            end
            if x
                println(y + z)
            end
        end
        """)
        @test status["y"] === false
        @test status["z"] === false
    end

    # First if inside a conditional: implication scoped to that branch
    let status = get_undef_status("""
        function func(x, z)
            if z
                if x
                    y = 42
                end
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Both ifs nested in the same branch: implication is valid
    let status = get_undef_status("""
        function func(x, z)
            if z
                if x
                    y = 42
                end
                if x
                    println(y)
                end
            end
        end
        """)
        @test status["y"] === false
    end

    # Condition variable reassigned in one branch, used after
    let status = get_undef_status("""
        function func()
            x = rand(Bool)
            if x
                y = 42
            end
            if rand(Bool)
                x = false
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # && chain lookup: `if x` records, `if x && z` looks up x
    let status = get_undef_status("""
        function func(x, z)
            if x
                y = 42
            end
            if x && z
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # && chain lookup: operand order doesn't matter
    let status = get_undef_status("""
        function func(x, z)
            if x
                y = 42
            end
            if z && x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # && chain: compound recording and lookup
    let status = get_undef_status("""
        function func(x, z)
            if x && z
                y = 42
            end
            if x && z
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # && compound: subset lookup (superset condition)
    let status = get_undef_status("""
        function func(x, z, w)
            if x && z
                y = 42
            end
            if x && z && w
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # && compound: individual operand does NOT satisfy compound
    let status = get_undef_status("""
        function func(x, z)
            if x && z
                y = 42
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # && compound: condition var reassigned invalidates compound
    let status = get_undef_status("""
        function func()
            x = rand(Bool)
            z = rand(Bool)
            if x && z
                y = 42
            end
            x = rand(Bool)
            if x && z
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # && chain with nested &&
    let status = get_undef_status("""
        function func(x, y, z)
            if x
                w = 42
            end
            if y
                v = 10
            end
            if x && y && z
                println(w + v)
            end
        end
        """)
        @test status["w"] === false
        @test status["v"] === false
    end

    # Nested ifs lifted to compound condition
    let status = get_undef_status("""
        function func(a::Bool, b::Bool)
            if a
                if b
                    y = 42
                end
            end
            if a && b
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # Deeper nesting: three levels lifted
    let status = get_undef_status("""
        function func(a::Bool, b::Bool, c::Bool)
            if a
                if b
                    if c
                        y = 42
                    end
                end
            end
            if a && b && c
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # Nested if with condition var reassigned after: invalidates lifted implication
    let status = get_undef_status("""
        function func()
            a = rand(Bool)
            b = rand(Bool)
            if a
                if b
                    y = 42
                end
            end
            a = rand(Bool)
            if a && b
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Nested if with non-BindingId outer: no lifting
    let status = get_undef_status("""
        function func(x, b)
            if x > 0
                if b
                    y = 42
                end
            end
            if b
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Nested ifs on both sides (no &&): active stack provides combined lookup
    let status = get_undef_status("""
        function func(a::Bool, b::Bool)
            if a
                if b
                    y = 42
                end
            end
            if a
                if b
                    println(y)
                end
            end
        end
        """)
        @test status["y"] === false
    end

    # Delta lifting: existing implication extended inside branch
    let status = get_undef_status("""
        function func(a::Bool, b::Bool)
            if b
                y = 42
            end
            if a
                if b
                    z = 10
                end
            end
            if a && b
                println(y + z)
            end
        end
        """)
        @test status["y"] === false
        @test status["z"] === false
    end

    # Lift when outer condition is already in key (lift_with ⊆ key)
    let status = get_undef_status("""
        function func(a::Bool, b::Bool)
            if a
                if a && b
                    y = 42
                end
            end
            if a && b
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # function_decl in correlated condition
    let status = get_undef_status("""
        function func(x::Bool)
            if x
                function y()
                    1
                end
            end
            if x
                y()
            end
        end
        """)
        @test status["y"] === false
    end

    # function_decl in correlated condition with && lookup
    let status = get_undef_status("""
        function func(x::Bool, z::Bool)
            if x
                function y()
                    1
                end
            end
            if x && z
                y()
            end
        end
        """)
        @test status["y"] === false
    end

    # elseif preserves implication from the original condition
    let status = get_undef_status("""
        function func(x::Bool)
            if x
                y = 1
            end
            if rand(Bool)
            elseif x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # invalidation then re-establishment of the same condition
    let status = get_undef_status("""
        function func(x::Bool)
            if x
                y = 1
            end
            x = true
            if x
                y = 2
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # non-direct assign (e.g. `+=`) should not be recorded as implication
    let status = get_undef_status("""
        function func(x::Bool)
            y = 0
            if x
                y += 1
            end
            if x
                println(y)
            end
        end
        """)
        # `y += 1` is not a direct assign, so the correlated condition
        # analysis should not suppress the warning for `y` — but `y` is
        # always defined here anyway because of the initial `y = 0`.
        @test status["y"] === false
    end

    # `y += 1` lowers to `y = y + 1`, which is a direct assign and
    # creates an implication.  The use of `y` inside `y += 1` is still
    # potentially undefined, but the second `if x` branch is suppressed.
    let status = get_undef_status("""
        function func(x::Bool)
            if x
                y += 1
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # The body of a `try`/`finally` or `@with` has run when it completes normally
    let status = get_undef_status("""
        function func(x::Bool)
            local y
            if x
                try
                    y = 42
                finally
                end
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
        function func(x::Bool, sv)
            if x
                Base.ScopedValues.@with sv => 1 y = 42
            end
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # A `@goto` may skip the assignment, so a lambda with `@label`s records no implications
    @testset "`@goto` $label" for (label, src) in (
            "within the branch" => """
            if x
                skip && @goto done
                y = 42
                @label done
            end
            """,
            "within `try`/`finally`" => """
            if x
                try
                    skip && @goto done
                    y = 42
                    @label done
                finally
                end
            end
            """,
            "into the branch" => """
            skip && @goto inside
            if x
                y = 42
                @label inside
                nothing
            end
            """,
            "out of the branch" => """
            if x
                skip && @goto out
                y = 42
            end
            @label out
            """,
            "over the branch" => """
            skip && @goto out
            if x
                y = 42
            end
            @label out
            """)
        status = get_undef_status("""
            function func(x::Bool, skip::Bool)
                local y
                $src
                if x
                    println(y)
                end
            end
            """)
        @test status["y"] === nothing
    end
    let status = get_undef_status("""
        function func(x::Bool, skip::Bool)
            local y
            skip && @goto tail
            if x
                y = 42
            end
            while true
                if x
                    println(y)
                end
                @label tail
            end
        end
        """)
        @test status["y"] === nothing
    end
    # nor uses the implications recorded outside of it, since a jump may bypass a condition
    let status = get_undef_status("""
        function func(x::Bool, z::Bool)
            local y
            if x && z
                y = 42
            end
            (() -> begin
                @goto inner
                if x
                    @label inner
                    if z
                        println(y)
                    end
                end
            end)()
        end
        """)
        @test status["y"] === nothing
    end

    # The `@label`s of closures and the labels of loops are not targets of the jumps in
    # the enclosing lambda
    let status = get_undef_status("""
        function func(x::Bool, xs)
            k = 1
            if x
                g = () -> (@label l; k)
                for i in xs
                    i == 0 && continue
                    i == 1 && break
                end
                y = 42
            end
            (() -> (@label l; (() -> (@label m; k))()))()
            if x
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end

    # The jumps in the enclosing lambda cannot enter a closure, so a closure without
    # `@label`s records and uses its own implications, but not the conditions around it
    let status = get_undef_status("""
        function func(x::Bool)
            @label outer
            local y
            (() -> begin
                if x
                    y = 42
                end
                if x
                    println(y)
                end
            end)()
        end
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
        function func(x::Bool, z::Bool)
            local y
            @goto inner
            if x
                @label inner
                (() -> begin
                    if x
                        if z
                            y = 42
                        end
                    end
                    if z
                        println(y)
                    end
                end)()
            end
        end
        """)
        @test status["y"] === nothing
    end
    # nor the implications recorded before, which a backward jump may make stale, and which
    # are dropped afterwards
    let status = get_undef_status("""
        function func(flag::Bool)
            c = flag
            local y
            if c
                y = 42
            end
            (() -> begin
                @label again
                (() -> begin
                    if c
                        println(y)
                    end
                end)()
                if !c
                    c = true
                    @goto again
                end
            end)()
        end
        """)
        @test status["y"] === nothing
    end
    let status = get_undef_status("""
        function func(flag::Bool)
            c = flag
            local y, z
            if c
                y = 42
            end
            (() -> begin
                @label l
                (() -> begin
                    c = true
                    if c
                        z = 0
                    end
                end)()
            end)()
            if c
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end

    # Unlike `@isdefined`, a correlated condition may not hold, e.g. when a closure
    # reassigns the condition variable, so it does not make the use strict: `f(false)`
    # returns 0.
    let status = get_undef_status("""
        function func(x)
            local y
            setflag = () -> (x = true)
            while true
                if x
                    println(y)
                    y = 1
                end
                setflag()
                if x
                    return 0
                end
            end
        end
        """)
        @test status["y"] === nothing
    end
end

@testset "closure capture" begin
    # Variables assigned before closure and captured - definitely defined
    status = get_undef_status("""
    function f()
        x = 1
        y = 2
        map([1,2,3]) do i
            x + y + i
        end
    end
    """)
    @test status["x"] === false
    @test status["y"] === false
end

@testset "if @isdefined(y) - use inside true branch" begin
    # Variable is guarded by @isdefined in condition
    let status = get_undef_status("""
        function f(x)
            if x > 0
                y = 42
            end
            if @isdefined(y)
                return sin(y)
            end
        end
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
        function f(x)
            if x > 0
                y = 42
            end
            if x == 0
                return 0.0
            elseif @isdefined(y)
                return sin(y)
            end
        end
        """)
        @test status["y"] === false
    end
end

@testset "if !@isdefined(y) - use after assignment guard" begin
    let status = get_undef_status("""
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
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
        function f(xs)
            local y
            for x in xs
                y = x
            end
            if !(@isdefined(y))
                y = 42
            else
                return y
            end
            return y
        end
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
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
        """)
        @test status["y"] === false
    end
end

@testset "@isdefined(y) without assignment" begin
    # `@isdefined(y)` never holds, so every execution returns the undefined `y`.
    let status = get_undef_status("""
        function f()
            local y
            while true
                if !(@isdefined(y))
                    return y
                end
            end
        end
        """)
        @test status["y"] === true
    end
    let status = get_undef_status("""
        function f()
            local y
            if !(@isdefined(y))
                return y
            end
            return 0
        end
        """)
        @test status["y"] === true
    end
end

@testset "if cond && @isdefined(y) - use inside true branch" begin
    let status = get_undef_status("""
        function f(x)
            if x > 0
                y = 42
            end
            if x > 0 && @isdefined(y)
                return sin(y)
            end
        end
        """)
        @test status["y"] === false
    end
    # Nested && chain
    let status = get_undef_status("""
        function f(x, z)
            if x > 0
                y = 42
            end
            if x > 0 && z && @isdefined(y)
                return sin(y)
            end
        end
        """)
        @test status["y"] === false
    end
end

@testset "@isdefined(y) in an earlier operand of a condition" begin
    let status = get_undef_status("""
        function f(x)
            if x > 0
                y = 42
            end
            if @isdefined(y) && y > 0
                return y
            end
        end
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
        function f(x)
            if x > 0
                y = 42
            end
            while @isdefined(y) && y > 0
                y -= 1
            end
        end
        """)
        @test status["y"] === false
    end
    let status = get_undef_status("""
        function f(x)
            if x > 0
                y = 42
            end
            if !(@isdefined(y)) || y === nothing
                return nothing
            end
            return y
        end
        """)
        @test status["y"] === false
    end
    # The true branch is taken either when `y` is defined or after the assignment.
    let status = get_undef_status("""
        function f(c::Bool)
            if @isdefined(y) || (y = c)
            end
            return y
        end
        """)
        @test status["y"] === false
    end
    # `c` takes the true branch without `@isdefined(y)`.
    let status = get_undef_status("""
        function f(x, c)
            if x > 0
                y = 42
            end
            if c || @isdefined(y)
                return y
            end
        end
        """)
        @test status["y"] === nothing
    end
end

@testset "nested closures" begin
    # Variable assigned before outer closure, captured by inner closure
    status = get_undef_status("""
    function f()
        x = 1
        map([1,2,3]) do i
            map([4,5,6]) do j
                x + i + j
            end
        end
    end
    """)
    @test status["x"] === false
end

@testset "nested closures - may be undefined" begin
    # Variable conditionally assigned, captured by nested closure
    status = get_undef_status("""
    function f(cond)
        if cond
            y = 42
        end
        map([1,2,3]) do i
            map([4,5,6]) do j
                y + i + j
            end
        end
    end
    """)
    @test status["y"] === nothing
end

@testset "`return` in a closure" begin
    # The `return` only leaves the closure, so every execution reaches the use.
    status = get_undef_status("""
    function f(g)
        local x
        y = 1
        g(() -> (return y))
        println(x)
        x = 1
    end
    """)
    @test status["x"] === true

    # Nor does it leave the function through an enclosing `finally`.
    status = get_undef_status("""
    function f(g)
        local x
        y = 1
        try
            try
                g(() -> (return y))
            finally
                cleanup()
            end
        catch
        end
        println(x)
        x = 1
    end
    """)
    @test status["x"] === true

    # An exception through a `finally` in the closure still leaves the function.
    status = get_undef_status("""
    function f(h)
        local x
        y = 1
        cb = () -> begin
            try
                h()
                return y
            finally
                nothing
            end
        end
        cb()
        println(x)
        x = 1
    end
    """)
    @test status["x"] === nothing

    # Nor does it continue after the closure, so `x` is never assigned at the use.
    status = get_undef_status("""
    function f(stop, readnext)
        while true
            local x
            try
                cb = () -> try
                    stop && return
                    while true
                        x = readnext()
                    end
                finally
                    nothing
                end
                cb()
            catch
                continue
            end
            return x
        end
    end
    """)
    @test status["x"] === true

    # A `return` through the `finally` does, carrying the assignment in it to the use.
    status = get_undef_status("""
    function f()
        while true
            local x
            try
                cb = () -> try
                    return
                finally
                    x = 1
                end
                cb()
            catch
                continue
            end
            return x
        end
    end
    """)
    @test status["x"] === nothing

    # Evaluating the value of a `return` may throw after an assignment in it, so `x` may be
    # defined when the exception leaves the function.
    status = get_undef_status("""
    function f(read)
        while true
            local x
            (() -> try
                return (x = read()) + 1
            finally
                if !@isdefined(x)
                    return x
                end
            end)()
        end
    end
    """)
    @test status["x"] === nothing

    # The outer `@goto` does not jump to the closure's label of the same name.
    status = get_undef_status("""
    function f(jump)
        y = 1
        jump && @goto init
        @label init
        x = 42
        cb = () -> begin
            @label init
            return y
        end
        cb()
        return x
    end
    """)
    @test status["x"] === false
end

@testset "generator expression" begin
    # Variable assigned before generator
    status = get_undef_status("""
    function f()
        x = 10
        (x + i for i in 1:10)
    end
    """)
    @test status["x"] === false
end

@testset "generator - may be undefined" begin
    # Variable conditionally assigned, used in generator
    status = get_undef_status("""
    function f(cond)
        if cond
            y = 42
        end
        (y + i for i in 1:10)
    end
    """)
    @test status["y"] === nothing
end

@testset "break in loop" begin
    # Assignment after break is unreachable, but loop may not execute
    status = get_undef_status("""
    function f()
        local y
        for i in 1:10
            if i > 5
                break
            end
            y = i
        end
        println(y)
    end
    """)
    @test status["y"] === nothing
end

@testset "continue in loop" begin
    # Continue skips assignment sometimes
    status = get_undef_status("""
    function f()
        local y
        for i in 1:10
            if i > 5
                continue
            end
            y = i
        end
        println(y)
    end
    """)
    @test status["y"] === nothing
end

@testset "closure assigns to captured variable" begin
    # When a closure assigns to a captured variable, we can't know when/if
    # the closure is called, so report "may be undefined" instead of
    # "must be undefined"
    status = get_undef_status("""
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
    @test status["x"] === nothing  # may be undefined (not must be undefined)
end

@testset "local functions run where they are read" begin
    # Mutually recursive local functions are called only after both are defined.
    let status = get_undef_status("""
        function countdown(n)
            function a(k)
                return k <= 0 ? 0 : b(k - 1)
            end
            function b(k)
                return a(k)
            end
            return a(n)
        end
        """)
        @test status["a"] === false
        @test status["b"] === false
    end
    let status = get_undef_status("""
        function f(n)
            g(k) = h(k) + 1
            h(k) = 2k
            return g(n)
        end
        """)
        @test status["h"] === false
    end
    # The body of a function with keyword arguments is in a separate function.
    let status = get_undef_status("""
        function f(n)
            g(k; y=1) = h(k) + y
            h(k) = 2k
            return g(n; y=2)
        end
        """)
        @test status["h"] === false
    end
    # `f(3)` throws, since `a` is called before `b` is defined.
    let status = get_undef_status("""
        function f(n)
            function a(k)
                return k <= 0 ? 0 : b(k - 1)
            end
            r = a(n)
            function b(k)
                return a(k)
            end
            return r
        end
        """)
        @test status["b"] === nothing
    end
    # A function passed on may be called anytime after.
    let status = get_undef_status("""
        function f(xs)
            g(x) = x + y
            ys = map(g, xs)
            y = 1
            return ys
        end
        """)
        @test status["y"] === nothing
    end
    # So may one whose definition is used as a value.
    let status = get_undef_status("""
        function f(xs)
            foreach(function g(x)
                h(x)
            end, xs)
            h(x) = x
        end
        """)
        @test status["h"] === nothing
    end
    # A call does not continue after another call of the same function.
    let status = get_undef_status("""
        function f()
            z = 1
            g() = z
            g()
            y = 2
            g()
            return y
        end
        """)
        @test status["y"] === false
    end
    # A function never read never assigns.
    let status = get_undef_status("""
        function f()
            local x
            setx!() = (x = 1)
            return x
        end
        """)
        @test status["x"] === true
    end
    let status = get_undef_status("""
        function f()
            local x
            setx!() = (x = 1)
            setx!()
            return x
        end
        """)
        @test status["x"] === nothing
    end
    # A call may reassign the condition variable of an implication, also through another
    # local function.
    let status = get_undef_status("""
        function f(d::Bool)
            c = d
            if c
                y = 1
            end
            g() = h()
            h() = (c = true)
            g()
            if c
                println(y)
            end
        end
        """)
        @test status["y"] === nothing
    end
    # The implications where the function is defined hold in it.
    let status = get_undef_status("""
        function f(flag)
            if flag
                prefix = "debug:"
            end
            render(s) = flag ? prefix * s : s
            return render("hi")
        end
        """)
        @test status["prefix"] === false
    end
    # A function is read in a nested closure when the closure runs.
    let status = get_undef_status("""
        function f(xs)
            g(x) = h(x)
            h(x) = 2x
            return map(xs) do x
                g(x)
            end
        end
        """)
        @test status["h"] === false
    end
    # The value of a definition at the end of a branch is discarded with the `if`.
    let status = get_undef_status("""
        function f(c, n)
            if c
                g() = h()
            end
            h() = n
            return c ? g() : 0
        end
        """)
        @test status["h"] === false
    end
    # A function also assigned otherwise stays where it is defined.
    let status = get_undef_status("""
        function f()
            g() = h()
            g = nothing
            h() = 1
            return g
        end
        """)
        @test status["h"] === nothing
    end
    # A read enters every method of the function, also those defined after it and those
    # of a function that is not defined, so a variable is also checked where the method is
    # defined.
    let status = get_undef_status("""
        function f(xs)
            g(x) = 2x
            a = map(g, xs)
            scale = 3
            g(x, y) = scale * x * y
            return a, g(1, 2)
        end
        """)
        @test status["scale"] === false
    end
    let status = get_undef_status("""
        function f(c, x)
            if c
                g() = x
            else
                y = x
                h() = y
            end
            return c ? g() : h()
        end
        """)
        @test status["y"] === false
    end
    # An exception through a `finally` in the function goes to the handler of the read.
    let status = get_undef_status("""
        function f(readfn, closefn)
            count = 1
            local total
            try
                readone() = try
                    readfn(count)
                finally
                    closefn()
                end
                readone()
            catch
            end
            total += count
            return total
        end
        """)
        @test status["total"] === true
    end
    # Outside any `try` body, it leaves the enclosing function: `f(Int[])` throws an
    # `ArgumentError` instead.
    let status = get_undef_status("""
        function f(xs)
            n = length(xs)
            validate() = n > 0 || throw(ArgumentError("empty"))
            validate()
            total += n
            return total
        end
        """; allow_noreturn_optimization=[:throw])
        @test status["total"] === nothing
    end
    # Through the function that Julia generates for the keyword arguments, called by the
    # function read.
    let status = get_undef_status("""
        function f(readfn, closefn)
            count = 1
            local total
            try
                readone(; scale=1) = try
                    readfn(scale * count)
                finally
                    closefn()
                end
                readone()
            catch
            end
            total += count
            return total
        end
        """)
        @test status["total"] === true
    end
    let status = get_undef_status("""
        function f(readfn, closefn)
            count = 1
            readone(; scale=1) = try
                readfn(scale * count)
            finally
                closefn()
            end
            readone()
            total += count
            return total
        end
        """)
        @test status["total"] === nothing
    end
    # A call that does not return may run after the `try` (`checked`), or end the process
    # (`help`).
    let status = get_undef_status("""
        function f(openrows)
            limit = 10
            checked(x) = x <= limit ? x : throw(DomainError(x))
            rows = try
                Iterators.map(checked, openrows())
            catch
                ()
            end
            subtotal = sum(rows; init=0)
            total += subtotal
            return total
        end
        """; allow_noreturn_optimization=[:throw])
        @test status["total"] === nothing
    end
    let status = get_undef_status("""
        function f(args)
            usage = "usage: f [--help]"
            help() = (println(usage); exit(0))
            try
                "--help" in args && help()
            catch
            end
            total += length(args)
            return total
        end
        """; allow_noreturn_optimization=[:exit])
        @test status["total"] === nothing
    end
end

@testset "noreturn optimization" begin
    noreturn_syms = Symbol[:throw, :error, :rethrow, :exit]

    # @assert @isdefined(y) acts as a hint when noreturn optimization is enabled
    # Because if y is not defined, throw() is called and code after is unreachable
    status = get_undef_status("""
    function f(x)
        if x > 0
            y = x
        end
        if x > 0
            @assert @isdefined(y) "hint"
            return sin(y)
        end
    end
    """; allow_noreturn_optimization=noreturn_syms)
    @test status["y"] === false

    # Without noreturn optimization, the same code reports may-be-undefined
    # (compound condition `x > 0` is not handled by correlated condition analysis)
    status_no_opt = get_undef_status("""
    function f(x)
        if x > 0
            y = x
        end
        if x > 0
            @assert @isdefined(y) "hint"
            return sin(y)
        end
    end
    """)
    @test status_no_opt["y"] === nothing

    # Direct throw() call also works as noreturn hint
    status = get_undef_status("""
    function f(x)
        if x > 0
            y = x
        else
            throw(ArgumentError("x must be positive"))
        end
        return sin(y)
    end
    """; allow_noreturn_optimization=noreturn_syms)
    @test status["y"] === false

    # error() also works as noreturn hint
    status = get_undef_status("""
    function f(x)
        if x > 0
            y = x
        else
            error("x must be positive")
        end
        return sin(y)
    end
    """; allow_noreturn_optimization=noreturn_syms)
    @test status["y"] === false

    # exit() also works as noreturn hint
    status = get_undef_status("""
    function f(x)
        if x > 0
            y = x
        else
            exit(1)
        end
        return sin(y)
    end
    """; allow_noreturn_optimization=noreturn_syms)
    @test status["y"] === false

    # rethrow() in catch block works as noreturn hint
    status = get_undef_status("""
    function f(x)
        local y
        try
            y = parse(Int, x)
        catch
            rethrow()
        end
        return y
    end
    """; allow_noreturn_optimization=noreturn_syms)
    @test status["y"] === false

    # nested noreturn call in argument position
    status = get_undef_status("""
    function f(x)
        if x > 0
            y = x
        else
            println(error("x must be positive"))
        end
        return sin(y)
    end
    """; allow_noreturn_optimization=noreturn_syms)
    @test status["y"] === false
end

@testset "top-level block without function" begin
    # Variable declared with let but never assigned - definitely undefined
    status = get_undef_status("""
    let x
        println(x)
    end
    """)
    @test status["x"] === true
end

@testset "@label / @goto control flow" begin
    # Forward goto skips over the unconditional assignment, leaving the label
    # body's `return x` reachable on a path where `x` is undefined.
    let status = get_undef_status("""
        function f(cond)
            local x
            if cond
                @goto skip
            end
            x = 1
            @label skip
            return x
        end
        """)
        @test status["x"] === nothing
    end

    # Both branches of a forward `if/@goto … @label` join cleanly assigning `x`,
    # so `x` is definitely defined at the label body's `return`.
    let status = get_undef_status("""
        function f(cond)
            local x
            if cond
                x = 1
                @goto done
            end
            x = 2
            @label done
            return x
        end
        """)
        @test status["x"] === false
    end

    # Backward goto (loop pattern): label first, then goto. The label is
    # reachable both via fallthrough and the back-edge from goto.
    let status = get_undef_status("""
        function f()
            local x
            x = 1
            @label loop
            x = x + 1
            x < 10 && @goto loop
            return x
        end
        """)
        @test status["x"] === false
    end
end

@testset "tryfinally with terminating try body" begin
    # When the try body always terminates (e.g. `return`), post-try is
    # unreachable: any use of a local there should NOT be flagged as
    # potentially undefined, since that use never executes. The finally
    # body entered from the exception path or the `return` must not fall
    # through to post-try.
    let status = get_undef_status("""
        function f()
            local x
            try
                x = 1
                return 1
            finally
                cleanup()
            end
            return x
        end
        """)
        @test status["x"] === false
    end

    # Same shape but with finally also assigning to the variable: still
    # not flagged, for the same reason — the post-try use is unreachable.
    let status = get_undef_status("""
        function f()
            local x
            try
                return 1
            finally
                x = 2
            end
            return x
        end
        """)
        @test status["x"] === false
    end
end

@testset "tryfinally: only normal completion continues after finally" begin
    # aviatesk/JETLS.jl#1073: an exception from the try body runs the
    # finally body and is rethrown, so a use after the statement always
    # sees the try-body assignment.
    let status = get_undef_status("""
        function f(g)
            local x
            try
                x = g()
            finally
                println("cleanup")
            end
            return x
        end
        """)
        @test status["x"] === false
    end

    # The finally body itself still runs on the exception path.
    let status = get_undef_status("""
        function f(g)
            local x
            try
                x = g()
            finally
                println(x)
            end
        end
        """)
        @test status["x"] === nothing
    end

    # A `return` in the try body leaves the function after the finally body.
    let status = get_undef_status("""
        function f(g, c)
            local x
            try
                c && return nothing
                x = g()
            finally
                cleanup()
            end
            return x
        end
        """)
        @test status["x"] === false
    end

    # An exception rethrown after an inner finally body reaches the outer
    # `catch`, but not the code after the inner `try`.
    let status = get_undef_status("""
        function f(g)
            local x
            try
                try
                    x = g()
                finally
                    cleanup()
                end
                println(x)
            catch
            end
        end
        """)
        @test status["x"] === false
    end
    let status = get_undef_status("""
        function f(g)
            local x
            try
                try
                    x = g()
                finally
                    cleanup()
                end
            catch
                println(x)
            end
        end
        """)
        @test status["x"] === nothing
    end

    # A `return` through an inner finally body leaves the function even when
    # an outer `catch` exists, so the use after it is not always reached.
    let status = get_undef_status("""
        function f(g)
            local x
            try
                try
                    return g()
                finally
                    cleanup()
                end
            catch
            end
            println(x)
            x = 1
        end
        """)
        @test status["x"] === nothing
    end
    # Without a `return`, the outer `catch` always continues to the use.
    let status = get_undef_status("""
        function f(g)
            local x
            try
                try
                    g()
                finally
                    cleanup()
                end
            catch
            end
            println(x)
            x = 1
        end
        """)
        @test status["x"] === true
    end

    let status = get_undef_status("""
        function f()
            local x
            try
                step()
            finally
                println(x)
                x = 1
            end
        end
        """)
        @test status["x"] === true
    end
    let status = get_undef_status("""
        function f()
            local x
            try
                return 0
            finally
                println(x)
                x = 1
            end
        end
        """)
        @test status["x"] === true
    end

    # Correlated conditions recorded in the finally body still apply after it.
    let status = get_undef_status("""
        function f(c)
            local y
            try
                step()
            finally
                if c
                    y = 1
                end
            end
            if c
                println(y)
            end
        end
        """)
        @test status["y"] === false
    end
end

@testset "`break` through finally" begin
    # The finally body runs before the loop is left.
    status = get_undef_status("""
    function f()
        local y
        while true
            try
                break
            finally
                y = 1
            end
        end
        return y
    end
    """)
    @test status["y"] === false

    # Exceptions going through the finally body do not continue to the target.
    status = get_undef_status("""
    function f()
        local y
        while true
            try
                y = 1
                break
            finally
                nothing
            end
        end
        return y
    end
    """)
    @test status["y"] === false

    # The finally bodies of all `try`s left run before the loop is left.
    status = get_undef_status("""
    function f()
        local y
        while true
            try
                try
                    break
                finally
                    nothing
                end
            finally
                y = 1
            end
        end
        return y
    end
    """)
    @test status["y"] === false

    # The assignment in the finally body also precedes the use in the same iteration of
    # the loop declaring `x`.
    status = get_undef_status("""
    function f()
        while true
            local x
            try
                while true
                    try
                        break
                    finally
                        x = 1
                    end
                end
            catch
                continue
            end
            return x
        end
    end
    """)
    @test status["x"] === false

    # The `@goto` in each copy of the finally body jumps to the `@label` in the same copy,
    # so an exception does not continue to the loop exit.
    status = get_undef_status("""
    function f()
        local x
        z = 1
        while true
            try
                x = 1
                break
            finally
                (() -> begin
                    @goto done
                    @label done
                    z
                end)()
            end
        end
        return x
    end
    """)
    @test status["x"] === false
end

@testset "deeply nested finally bodies" begin
    # An exception through a finally body linearized only once may still leave the lambda.
    status = get_undef_status("""
    function f(g)
        local x
        try
        finally
            try
            finally
                try
                    g()
                finally
                    nothing
                end
                println(x)
                x = 1
            end
        end
    end
    """)
    @test status["x"] === nothing

    # So does a `return` through it, even when an outer `catch` exists.
    status = get_undef_status("""
    function f(g)
        local x
        try
        finally
            try
            finally
                try
                    try
                        return g()
                    finally
                        cleanup()
                    end
                catch
                end
                println(x)
                x = 1
            end
        end
    end
    """)
    @test status["x"] === nothing

    # A `return` in an inlined closure through it continues after the closure.
    status = get_undef_status("""
    function f()
        try
        finally
            try
            finally
                while true
                    local x
                    try
                        cb = () -> begin
                            try
                                return
                            finally
                                x = 1
                            end
                            while true end
                        end
                        cb()
                    catch
                        continue
                    end
                    return x
                end
            end
        end
    end
    """)
    @test status["x"] === nothing

    # The copies of finally bodies multiply only up to `MAX_FINALLY_COPY_DEPTH` levels of
    # nesting: the innermost finally body is copied for the normal completion, exceptions,
    # `return`, `continue` and `break` of only the outermost two levels.
    function count_copies(n::Int)
        body = "println(y)"
        for _ = 1:n
            body = "try; x == 0 && return; x > 0 && continue; x < 0 && break; finally; $body; end"
        end
        st0 = jlparse("function f(xs); y = 0; for x in xs; $body; end; end";
            rule=:statement, filename=@__FILE__)
        (; ctx3, st3) = JETLSCore.jl_lower_for_scope_resolution(
            lowering_module, Base.get_world_counter(), st0;
            trim_error_nodes=false, recover_from_macro_errors=false)
        lambda_st3 = @something JETLSCore.traverse(st3) do st::JETLSCore.SyntaxTree
            JS.head(st) === :lambda || return nothing
            return JETLSCore.TraversalReturn(st; terminate=true)
        end error("no lambda is found")
        cfg = @something JETLSCore.build_lambda_cfg(ctx3, lambda_st3) error("no CFG is built")
        return count(cfg.lin.blocks) do block::JETLSCore.EventBlock
            event = block.event
            !isnothing(event) && event.kind === :use &&
                JL.get_binding(ctx3, event.var_id).name == "y"
        end
    end
    @test [count_copies(n) for n in 1:4] == [5, 25, 25, 25]
end

@testset "@something short-circuit control flow" begin
    # `@something(a, b)` only evaluates `b` when `a` is `nothing`. An
    # assignment that lives inside a later argument is therefore conditional,
    # so `v` may be undefined at the trailing `return`. If the macro stub
    # collapsed to a flat `something(a, b)` call, both args would be
    # evaluated unconditionally and `v` would be definitely defined.
    let status = get_undef_status("""
        function f(x)
            local v
            @something(x, (v = 1; nothing))
            return v
        end
        """)
        @test status["v"] === nothing
    end

    # Dual case: `v` is assigned in the first argument (always evaluated),
    # so it is definitely defined regardless of what later args do.
    let status = get_undef_status("""
        function f()
            local v
            @something((v = 1; nothing), other)
            return v
        end
        """)
        @test status["v"] === false
    end
end

end # @testset "undef analysis" begin

# --- Dead store (unused assignment) analysis ---

function get_dead_stores(
        text::AbstractString;
        context_module::Module = lowering_module,
        world::UInt = Base.get_world_counter(),
        allow_noreturn_optimization::Vector{Symbol} = Symbol[]
    )
    st0 = jlparse(text; rule=:statement, filename=@__FILE__)
    (; ctx3, st3) = JETLSCore.jl_lower_for_scope_resolution(context_module, world, st0;
        trim_error_nodes=false, recover_from_macro_errors=false)
    (; dead_store_info) = JETLSCore.analyze_all_lambdas(ctx3, st3;
        allow_noreturn_optimization)
    result = Dict{String,Int}()
    for (binfo, dsinfo) in dead_store_info
        if !binfo.is_internal && binfo.kind == :local
            result[binfo.name] = length(dsinfo.dead_defs)
        end
    end
    return result
end

@testset HierarchicalTestSet "dead store analysis" begin

@testset "simple use, no dead stores" begin
    ds = get_dead_stores("""
    function f()
        y = 1
        println(y)
    end
    """)
    @test !haskey(ds, "y")
end

@testset "assignment at end of function" begin
    ds = get_dead_stores("""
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
    @test ds["z"] == 1
end

@testset "unconditional overwrite" begin
    ds = get_dead_stores("""
    function f()
        z = "initial"
        z = "overwrite"
        println(z)
    end
    """)
    @test ds["z"] == 1
end

@testset "conditional overwrite, both live" begin
    ds = get_dead_stores("""
    function f(x::Bool)
        z = "initial"
        if x
            z = "updated"
        end
        println(z)
    end
    """)
    @test !haskey(ds, "z")

    ds = get_dead_stores("""
    function f(x::Bool)
        z = "initial"
        x && (z = "updated")
        println(z)
    end
    """)
    @test !haskey(ds, "z")

    ds = get_dead_stores("""
    function f(x::Bool)
        z = "initial"
        x || (z = "updated")
        println(z)
    end
    """)
    @test !haskey(ds, "z")
end

@testset "if-else both assign then use" begin
    ds = get_dead_stores("""
    function f(x::Bool)
        if x
            z = 1
        else
            z = 2
        end
        println(z)
    end
    """)
    @test !haskey(ds, "z")
end

@testset "exception after a short-circuit operand" begin
    # `f(() -> error())` returns 1.
    ds = get_dead_stores("""
    function f(g)
        x = 0
        try
            if (x = 1) == 1 && g()
                x = 2
            else
                x = 3
            end
        catch
        end
        return x
    end
    """)
    @test !haskey(ds, "x")

    ds = get_dead_stores("""
    function f(g)
        x = 0
        try
            if (nothing; (x = 1) == 1 && g())
                x = 2
            else
                x = 3
            end
        catch
        end
        return x
    end
    """)
    @test !haskey(ds, "x")

    # `f(true, () -> false, error, Returns(true))` returns `false`.
    ds = get_dead_stores("""
    function f(cached, ping, reconnect, backup)
        connected = cached
        try
            connected = (connected = ping()) || reconnect() || backup()
        catch
        end
        return connected
    end
    """)
    @test !haskey(ds, "connected")
end

@testset "exception after a condition" begin
    # `f(() -> 1, error)` returns 1.
    ds = get_dead_stores("""
    function f(g, h)
        x = 0
        try
            if (x = g()) > h()
                x = 2
            else
                x = 3
            end
        catch
        end
        return x
    end
    """)
    @test !haskey(ds, "x")

    # `f(true, () -> false, error)` returns `false`.
    ds = get_dead_stores("""
    function f(cached, ping, reconnect)
        connected = cached
        try
            connected = (connected = ping()) || reconnect()
        catch
        end
        return connected
    end
    """)
    @test !haskey(ds, "connected")

    ds = get_dead_stores("""
    function f(cached, ping, reconnect)
        connected = cached
        try
            connected = (connected = ping()) ? true : reconnect()
        catch
        end
        return connected
    end
    """)
    @test !haskey(ds, "connected")
end

@testset "multiple dead stores" begin
    ds = get_dead_stores("""
    function f()
        z = 1
        z = 2
        z = 3
        println(z)
    end
    """)
    @test ds["z"] == 2
end

@testset "no uses, skip (unused-binding handles this)" begin
    ds = get_dead_stores("""
    function f()
        z = 1
    end
    """)
    @test !haskey(ds, "z")
end

@testset "loop assignment is live" begin
    ds = get_dead_stores("""
    function f()
        local z
        for i in 1:10
            z = i
        end
        println(z)
    end
    """)
    @test !haskey(ds, "z")
end

@testset "assignment before loop, loop may not execute" begin
    ds = get_dead_stores("""
    function f()
        z = 0
        for i in 1:10
            z = i
        end
        println(z)
    end
    """)
    @test !haskey(ds, "z")
end

@testset "closure read only, dead store still detected" begin
    ds = get_dead_stores("""
    function f()
        x = 1
        x = 2
        map([1,2,3]) do i
            x + i
        end
    end
    """)
    @test !haskey(ds, "x")  # x is captured → skipped
end

@testset "closure write, skip variable" begin
    ds = get_dead_stores("""
    function f()
        local z
        g = () -> (z = 1)
        z = 2
        g()
        println(z)
    end
    """)
    @test !haskey(ds, "z")
end

@testset "dead store after last use" begin
    ds = get_dead_stores("""
    function f()
        z = 1
        println(z)
        z = 2
        return
    end
    """)
    @test ds["z"] == 1
end

@testset "return in branch, both assignments live" begin
    ds = get_dead_stores("""
    function f(x::Bool)
        z = 1
        if x
            return z
        end
        z = 2
        return z
    end
    """)
    @test !haskey(ds, "z")
end

@testset "try-catch both assign then use" begin
    ds = get_dead_stores("""
    function f()
        local z
        try
            z = 1
        catch
            z = 2
        end
        println(z)
    end
    """)
    @test !haskey(ds, "z")
end

@testset "multiple variables, mixed" begin
    ds = get_dead_stores("""
    function f(x::Bool)
        a = 1
        a = 2
        println(a)
        b = 3
        if x
            b = 4
        end
        println(b)
    end
    """)
    @test ds["a"] == 1
    @test !haskey(ds, "b")
end

@testset "use before assignment is also dead" begin
    ds = get_dead_stores("""
    function f()
        println(y)
        y = 1
    end
    """)
    @test ds["y"] == 1
end

@testset "while loop with continue (iterate pattern)" begin
    # `r = iterate(itr, state)` is used by the `while r !== nothing` condition
    # on the next iteration via `continue` back-edge
    ds = get_dead_stores("""
    function issue(itr)
        r = iterate(itr)
        local child
        while r !== nothing
            (child, state) = r
            r = iterate(itr, state)
            child isa Bool || continue
            child && break
            return true
        end
    end
    """)
    @test !haskey(ds, "r")
end

@testset "while loop with continue (simple)" begin
    # `r = xs[i]` is used by `r == 0` in the same iteration, so NOT dead.
    # `r = 0` before the loop is dead (always overwritten before any use).
    ds = get_dead_stores("""
    function f(xs)
        r = 0
        i = 1
        while i <= length(xs)
            r = xs[i]
            i += 1
            r == 0 && continue
            println(r)
        end
    end
    """)
    @test ds["r"] == 1
end

@testset "nested while loops with break/continue" begin
    ds = get_dead_stores("""
    function f(matrix)
        local result
        i = 1
        while i <= length(matrix)
            j = 1
            row = matrix[i]
            while j <= length(row)
                result = row[j]
                j += 1
                result === nothing && continue
                result == 0 && break
            end
            i += 1
        end
        return result
    end
    """)
    @test !haskey(ds, "result")
end

@testset "@label / @goto control flow" begin
    # Regression test for the pattern in `full-analysis.jl:841`: a value
    # assigned right before `@goto label` and read after `@label label` was
    # incorrectly reported as a dead store, because `:symbolicgoto` /
    # standalone `:symboliclabel` were not modeled in the CFG.
    let ds = get_dead_stores("""
        function f(cond)
            local reports
            if cond
                reports = "from cond"
                @goto done
            end
            reports = "default"
            @label done
            return reports
        end
        """)
        @test !haskey(ds, "reports")
    end

    # Bare `@label` with no matching `@goto` should not introduce phantom edges
    # that mask real dead stores.
    let ds = get_dead_stores("""
        function f()
            x = 1
            x = 2
            @label here
            return x
        end
        """)
        @test ds["x"] == 1
    end

    # Conversely, when the `@label` sits before an unconditional reassignment,
    # the value assigned right before `@goto` IS dead — the goto lands on the
    # label and the next statement clobbers it. The fix shouldn't suppress
    # this legitimate dead store.
    let ds = get_dead_stores("""
        function f(cond)
            local reports
            if cond
                reports = "from cond"
                @goto done
            end
            @label done
            reports = "default"
            return reports
        end
        """)
        @test ds["reports"] == 1
    end
end

@testset "tryfinally: assignment before return reaches finally use" begin
    # `return` inside `try` runs `finally` before the function exits, so
    # an assignment preceding the return is live with respect to a use in
    # the finally body. Without modeling the return → finally edge, both
    # try-body and catch-body assignments here looked dead because they
    # only fall through to the unreachable post-return phantom.
    let ds = get_dead_stores("""
        function f()
            local x::Float64
            try
                y = sin(rand((rand(), Inf)))
                x = y
                return 0
            catch
                x = 0.0
                return 1
            finally
                push!(xs, x)
            end
        end
        """)
        @test !haskey(ds, "x")
    end

    # Single-branch variant without catch: same liveness through finally.
    let ds = get_dead_stores("""
        function f()
            local x
            try
                x = compute()
                return 0
            finally
                cleanup(x)
            end
        end
        """)
        @test !haskey(ds, "x")
    end

    # A `return` continues through the outer finally even when an exception
    # from the inner finally would be caught by a `catch` in between.
    let ds = get_dead_stores("""
        function f(g)
            local x
            try
                try
                    try
                        x = g()
                        return nothing
                    finally
                        cleanup()
                    end
                catch
                    x = nothing
                end
            finally
                println(x)
            end
        end
        """)
        @test !haskey(ds, "x")
    end

    # Sanity: a `return` outside any tryfinally still kills the
    # preceding assignment (no finally to flow through). The use after
    # `return` is unreachable, so the assignment cannot reach it.
    let ds = get_dead_stores("""
        function f()
            x = 1
            return 0
            println(x)
        end
        """)
        @test ds["x"] == 1
    end
end

@testset "tryfinally: mid-try exception keeps intermediate assignments live" begin
    # Classic state-tracking pattern: each step records progress before
    # calling a possibly-throwing helper, and `finally` logs the latest
    # progress reached. Every intermediate assignment can be the live
    # value seen by `log(state)` if the next call throws, so none is dead.
    let ds = get_dead_stores("""
        function process()
            state = "init"
            try
                state = "step1 starting"
                step1()
                state = "step2 starting"
                step2()
                state = "done"
            finally
                log(state)
            end
        end
        """)
        @test !haskey(ds, "state")
    end

    # Statements inside the finally body itself should NOT branch to the
    # same finally label (the active stack is popped before linearizing
    # the finally body): a clobbered local with no later use is still dead.
    let ds = get_dead_stores("""
        function f()
            try
                step()
            finally
                x = 1
                x = 2
                println(x)
            end
        end
        """)
        @test ds["x"] == 1
    end
end

@testset "tryfinally: only normal completion continues after finally" begin
    # The assignment is dead on the exception path, but the normal
    # completion reaches the use after the statement.
    let ds = get_dead_stores("""
        function f()
            local x
            try
                step()
            finally
                x = 1
            end
            return x
        end
        """)
        @test !haskey(ds, "x")
    end
end

@testset "trycatch: mid-try exception keeps assignments live for catch" begin
    # aviatesk/JETLS.jl#995: rollback flag read only in `catch`
    let ds = get_dead_stores("""
        function f(g)
            launched = false
            try
                launched = true
                g()
            catch
                return launched
            end
            return false
        end
        """)
        @test !haskey(ds, "launched")
    end

    # aviatesk/JETLS.jl#995: resource opened in `try` and closed in `catch`
    let ds = get_dead_stores("""
        function f(open_resource)
            res = nothing
            try
                res = open_resource()
                error("boom")
            catch
                res === nothing || close(res)
                rethrow()
            end
        end
        """)
        @test !haskey(ds, "res")
    end

    # Statements inside the catch body itself should NOT branch to the same catch label.
    let ds = get_dead_stores("""
        function f()
            try
                step()
            catch
                x = 1
                x = 2
                println(x)
            end
        end
        """)
        @test ds["x"] == 1
    end

    # An exception escaping an inner `finally` reaches the outer `catch`.
    let ds = get_dead_stores("""
        function f()
            x = 0
            try
                try
                    x = 1
                    step()
                finally
                    cleanup()
                end
            catch
                println(x)
            end
        end
        """)
        @test !haskey(ds, "x")
    end
end

@testset "exception at the start of a handler body" begin
    # If `g()` throws, the outer `catch` is reached with `x = 1`.
    let ds = get_dead_stores("""
        function f(g)
            x = 0
            try
                try
                    x = 1
                finally
                    x = g()
                end
            catch
            end
            return x
        end
        """)
        @test !haskey(ds, "x")
    end

    # Also in the copies of the finally body for `return` and `break`.
    let ds = get_dead_stores("""
        function f(g)
            x = 0
            try
                try
                    return (x = 1)
                finally
                    x = g()
                end
            catch
            end
            return x
        end
        """)
        @test !haskey(ds, "x")
    end
    let ds = get_dead_stores("""
        function f(g, done)
            x = 0
            try
                while true
                    try
                        if (x = done())
                            break
                        else
                            x = 0
                        end
                    finally
                        x = g()
                    end
                end
            catch
            end
            return x
        end
        """)
        @test !haskey(ds, "x")
    end

    let ds = get_dead_stores("""
        function f(g)
            x = 0
            try
                try
                    x = 1
                    error("boom")
                catch
                    x = g()
                end
            catch
            end
            return x
        end
        """; allow_noreturn_optimization=[:error])
        @test !haskey(ds, "x")
    end

    let ds = get_dead_stores("""
        function f(g)
            x = 0
            try
                try
                    x = 1
                catch
                    return 0
                else
                    x = g()
                end
            catch
            end
            return x
        end
        """)
        @test !haskey(ds, "x")
    end
end

@testset "trycatchelse: else runs only after normal try completion" begin
    let ds = get_dead_stores("""
        function f(g)
            local y
            try
                y = g()
            catch
                return nothing
            else
                println(y)
            end
        end
        """)
        @test !haskey(ds, "y")
    end

    # Only `x = 2` is dead: `else` reads the value assigned before `try`.
    let ds = get_dead_stores("""
        function f(g)
            x = 1
            try
                g()
            catch
                x = 2
                return nothing
            else
                println(x)
            end
        end
        """)
        @test ds["x"] == 1
    end

    let ds = get_dead_stores("""
        function f(g)
            local y
            try
                g()
            catch
                y = 2
            else
                println(y)
            end
        end
        """)
        @test ds["y"] == 1
    end
end

@testset "unreachable assignments are not dead stores" begin
    noreturn_syms = Symbol[:throw, :error, :rethrow, :exit]

    let ds = get_dead_stores("""
        function f()
            error("x")
            y = 1
            error("z")
            return y
        end
        """; allow_noreturn_optimization=noreturn_syms)
        @test !haskey(ds, "y")
    end

    # The method called without keywords throws `UndefKeywordError(:a)` first, so the
    # `let` locals created for the keywords after it are all unreachable.
    let ds = get_dead_stores("""
        function f(; a, b, c, d = "x", e = string(d))
            return (a, b, c, d, e)
        end
        """; allow_noreturn_optimization=noreturn_syms)
        @test !haskey(ds, "a")
        @test !haskey(ds, "b")
    end
end

end # @testset "dead store analysis" begin

# --- Unreachable-statement analysis ---

# Returns the source text of every CFG-level unreachable statement, sorted
# by user-source byte offset. The list is the raw set produced by
# `analyze_all_lambdas` and may include lowering-introduced statements
# (e.g. the iterate-step assignment of a `for` loop) whose provenance
# points back to a syntactically reachable location; the diagnostic layer
# filters those out, the CFG layer does not.
function get_unreachable_statements(
        text::AbstractString;
        context_module::Module = lowering_module,
        world::UInt = Base.get_world_counter(),
        allow_noreturn_optimization::Vector{Symbol} = Symbol[]
    )
    st0 = jlparse(text; rule=:statement, filename=@__FILE__)
    (; ctx3, st3) = JETLSCore.jl_lower_for_scope_resolution(context_module, world, st0;
        trim_error_nodes=false, recover_from_macro_errors=false)
    (; unreachable_statements) = JETLSCore.analyze_all_lambdas(ctx3, st3;
        allow_noreturn_optimization)
    provs = [last(BS.flattened_provenance(s)) for s in unreachable_statements]
    sort!(provs; by=p -> first(JS.byte_range(p)))
    return [JS.sourcetext(p) for p in provs]
end

@testset HierarchicalTestSet "unreachable statement analysis" begin

@testset "unreachable after return" begin
    let urs = get_unreachable_statements("""
        function f()
            return 1
            x = 2
        end
        """)
        @test urs == ["x = 2"]
    end

    let urs = get_unreachable_statements("""
        function f()
            return 1
            x = 2
            y = 3
            z = 4
        end
        """)
        @test urs == ["x = 2", "y = 3", "z = 4"]
    end
end

@testset "local function called only after return" begin
    # The analysis of the enclosing lambda does not report the body of the local function.
    let urs = get_unreachable_statements("""
        function f()
            x = 1
            function g()
                println(x)
                return x
            end
            return 0
            g()
        end
        """)
        @test urs == ["g()"]
    end
end

@testset "if-else" begin
    let urs = get_unreachable_statements("""
        function f(x)
            if x
                return 1
            else
                return 2
            end
            y = 3
        end
        """)
        @test "y = 3" in urs
    end
    let urs = get_unreachable_statements("""
        function f(x, y)
            if x
                return 1
            elseif y
                return 2
            else
                return 3
            end
            z = 4
        end
        """)
        @test "z = 4" in urs
    end
    let urs = get_unreachable_statements("""
        function f(x)
            if x
                return 1
            else
                recover()
            end
            y = 3
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f(x)
            if x
                return 1
            end
            y = 2
        end
        """)
        @test isempty(urs)
    end
end

@testset "short-circuit" begin
    let urs = get_unreachable_statements("""
        function f(x)
            x && return 1
            y = 2
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f(x)
            x || return 1
            y = 2
        end
        """)
        @test isempty(urs)
    end
    # `@nany 0` expands to an empty `||`, which is false.
    let urs = get_unreachable_statements("""
        function f()
            if Base.Cartesian.@nany 0 d -> true
                return 0
            end
            return 1
        end
        """)
        @test urs == ["return 0"]
    end
end

@testset "loop" begin
    let urs = get_unreachable_statements("""
        function f()
            while true
                break
                x = 1
            end
        end
        """)
        @test urs == ["x = 1"]
    end

    let urs = get_unreachable_statements("""
        function f()
            while true
                yield()
            end
            x = 1
        end
        """)
        @test urs == ["x = 1"]
    end

    let urs = get_unreachable_statements("""
        function f(c)
            while true
                c && break
            end
            x = 1
        end
        """)
        @test isempty(urs)
    end

    # `for` lowers to a do-while whose body has an iterate-step assignment
    # whose source provenance points back at the loop header. After `break`,
    # the iterate-step lives in an unreachable CFG block too, so the raw
    # set contains both the user's `x = i` and the lowering artifact.
    let urs = get_unreachable_statements("""
        function f()
            for i in 1:10
                break
                x = i
            end
        end
        """)
        @test "x = i" in urs
        @test length(urs) == 2  # user statement + iterate-step artifact
    end

    # `continue` jumps back to the iterate-step, keeping that step
    # reachable. Only the user's post-continue statement should remain.
    let urs = get_unreachable_statements("""
        function f()
            for i in 1:10
                continue
                x = i
            end
        end
        """)
        @test urs == ["x = i"]
    end
end

@testset "try-catch" begin
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                return 2
            end
            x = 3
        end
        """)
        @test "x = 3" in urs
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                recover()
            end
            x = 2
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            catch
                return 0
            end
            x = 2
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                rethrow()
            end
            x = 2
        end
        """; allow_noreturn_optimization=Symbol[:throw, :error, :rethrow, :exit])
        @test "x = 2" in urs
    end
end

@testset "try-catch-else" begin
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            catch
                return 0
            else
                x = 1
            end
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                recover()
            else
                x = 2
            end
        end
        """)
        @test "x = 2" in urs
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            catch
                return 0
            else
                return 1
            end
            x = 2
        end
        """)
        @test "x = 2" in urs
    end
end

@testset "try-finally" begin
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            finally
                cleanup()
            end
            x = 2
        end
        """)
        @test "x = 2" in urs
    end
    # The finally body still runs after the `return`.
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            finally
                cleanup()
            end
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            finally
                cleanup()
            end
            x = 2
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            finally
                return 0
            end
            x = 2
        end
        """)
        @test "x = 2" in urs
    end
end

@testset "try-catch-finally" begin
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                recover()
            finally
                cleanup()
            end
            x = 2
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            catch
                return 0
            finally
                cleanup()
            end
            x = 2
        end
        """)
        @test isempty(urs)
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                compute()
            catch
                recover()
            finally
                return 0
            end
            x = 2
        end
        """)
        @test "x = 2" in urs
    end
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                recover()
            finally
                return 2
            end
            x = 3
        end
        """)
        @test "x = 3" in urs
    end

    # Both try and catch terminate, finally falls through. The inner
    # `:trycatchelse`'s end-block has no incoming edge from any reachable
    # block, so the finally body copy that continues to post-try is
    # unreachable as well.
    let urs = get_unreachable_statements("""
        function f()
            try
                return 1
            catch
                return 2
            finally
                cleanup()
            end
            x = 3
        end
        """)
        @test "x = 3" in urs
    end
    let urs = get_unreachable_statements("""
        function f(x)
            try
                if x
                    return 1
                else
                    return 2
                end
            finally
                cleanup()
            end
            y = 3
        end
        """)
        @test "y = 3" in urs
    end
end

@testset "@goto / @label control flow" begin
    let urs = get_unreachable_statements("""
        function f()
            @goto skip
            x = 1
            @label skip
            return nothing
        end
        """)
        @test urs == ["x = 1"]
    end
    let urs = get_unreachable_statements("""
        function f()
            x = 1
            @label here
            return x
        end
        """)
        @test isempty(urs)
    end
end

@testset "noreturn optimization" begin
    noreturn_syms = Symbol[:throw, :error, :rethrow, :exit]

    let urs = get_unreachable_statements("""
        function f()
            error("boom")
            x = 1
        end
        """; allow_noreturn_optimization=noreturn_syms)
        @test urs == ["x = 1"]
    end

    # Without opt-in, `error(...)` is just a regular call: post-call code remains reachable.
    let urs = get_unreachable_statements("""
        function f()
            error("boom")
            x = 1
        end
        """)
        @test isempty(urs)
    end
end

@testset "unreachable inside nested lambda" begin
    let urs = get_unreachable_statements("""
        function f()
            g = function ()
                return 1
                x = 2
            end
            return g
        end
        """)
        @test urs == ["x = 2"]
    end
end

@testset "`break` through a finally body that returns" begin
    let urs = get_unreachable_statements("""
        function f()
            while true
                try
                    break
                finally
                    return 1
                end
            end
            cleanup()
        end
        """)
        @test urs == ["cleanup()"]
    end
end

end # @testset "unreachable statement analysis" begin

end # module test_cfg_analysis
