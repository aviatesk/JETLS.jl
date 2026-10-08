module test_occurrence_analysis

using Test
using JETLSCore: JETLSCore
using JETLSCore.LSP
using JETLSCore.LSP.URIs2

include("../jsjl-utils.jl")

module lowering_module
const B = Base
end

module same_named_eval_context
macro eval(args...)
    return esc(last(args))
end
end

module qualified_context
module Sub
module Deep end
end
end

with_binding_occurrences(callback, code::AbstractString; kwargs...) =
    with_binding_occurrences(callback, lowering_module, code; kwargs...)
function with_binding_occurrences(
        callback, context_module::Module, code::AbstractString;
        world::UInt = Base.get_world_counter(),
        remove_macrocalls::Bool = false
    )
    st0 = jlparse(code; rule=:statement)
    if remove_macrocalls
        st0 = JETLSCore.remove_macrocalls(context_module, world, st0)
    end
    res = JETLSCore.jl_lower_for_scope_resolution(context_module, world, st0)
    binding_occurrences = JETLSCore.compute_binding_occurrences(
        res.ctx3, res.st3, res.st0, world)
    callback(binding_occurrences)
end

@testset "compute_binding_occurrences" begin
    with_binding_occurrences("""
        function func(x, y, z)
            local w
            println(x)
            return y
        end
        """) do binding_occurrences
        binfos = collect(keys(binding_occurrences))
        @test length(binfos) == 4
        let i = @something findfirst(binfo->binfo.name=="x", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 2
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "x" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "x" &&
                JS.source_line(occurrence.tree) == 3
            end == 1
        end
        let i = @something findfirst(binfo->binfo.name=="y", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 2
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "y" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "y" &&
                JS.source_line(occurrence.tree) == 4
            end == 1
        end
        let i = @something findfirst(binfo->binfo.name=="z", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "z" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
        end
        let i = @something findfirst(binfo->binfo.name=="w", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :decl &&
                JS.sourcetext(occurrence.tree) == "w" &&
                JS.source_line(occurrence.tree) == 2
            end == 1
        end
    end

    with_binding_occurrences("""
        macro m(x, y)
            return Expr(:block, __source__, esc(x))
        end
        """) do binding_occurrences
        binfos = collect(keys(binding_occurrences))
        @test length(binfos) == 4
        let i = @something findfirst(binfo->binfo.name=="x", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 2
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "x" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "x" &&
                JS.source_line(occurrence.tree) == 2
            end == 1
        end
        let i = @something findfirst(binfo->binfo.name=="y", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "y" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
        end
        let i = @something findfirst(binfo->binfo.name=="__source__", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 2
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "m(x, y)" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "__source__" &&
                JS.source_line(occurrence.tree) == 2
            end == 1
        end
        let i = @something findfirst(binfo->binfo.name=="__module__", binfos)
            occurrences = binding_occurrences[binfos[i]]
            @test length(occurrences) == 1
            @test count(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "m(x, y)" &&
                JS.source_line(occurrence.tree) == 1
            end == 1
        end
    end

    @testset "static parameter occurrences" begin
        with_binding_occurrences("""
            function func1(::TTT1) where TTT1<:Integer
                return zero(TTT1)
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            # there are two different bindings representing the `TTT1`, one for defineing the
            # signature type and the other for static parameter binding within the method body
            @test length(binfos) == 2
            idxs = findall(binfo->binfo.name=="TTT1", binfos)
            @test length(idxs) == 2
            @test binding_occurrences[binfos[idxs[1]]] === binding_occurrences[binfos[idxs[2]]]
            occurrences = binding_occurrences[binfos[idxs[1]]]
            @test any(occurrences) do occurrence
                occurrence.kind === :def &&
                JS.sourcetext(occurrence.tree) == "TTT1" &&
                JS.source_line(occurrence.tree) == 1
            end
            @test any(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "TTT1" &&
                JS.source_line(occurrence.tree) == 2
            end
        end

        code1 = """
        function func2(::TTT1, ::TTT2) where TTT1<:Integer where TTT2<:Integer
            return zero(TTT1), zero(TTT2)
        end
        """
        code2 = """
        function func2(::TTT1, ::TTT2) where {TTT1<:Integer, TTT2<:Integer}
            return zero(TTT1), zero(TTT2)
        end
        """
        for code in (code1, code2)
            with_binding_occurrences(code) do binding_occurrences
                binfos = collect(keys(binding_occurrences))
                # there are two different bindings representing each for `TTT1` and `TTT2`,
                # one for defineing the signature type and the other for static parameter binding within the method body
                @test length(binfos) == 4
                let idxs = findall(binfo->binfo.name=="TTT1", binfos)
                    @test length(idxs) == 2
                    @test binding_occurrences[binfos[idxs[1]]] === binding_occurrences[binfos[idxs[2]]]
                    occurrences = binding_occurrences[binfos[idxs[1]]]
                    @test any(occurrences) do occurrence
                        occurrence.kind === :use &&
                        JS.sourcetext(occurrence.tree) == "TTT1" &&
                        JS.source_line(occurrence.tree) == 2
                    end
                end
                let idxs = findall(binfo->binfo.name=="TTT2", binfos)
                    @test length(idxs) == 2
                    @test binding_occurrences[binfos[idxs[1]]] === binding_occurrences[binfos[idxs[2]]]
                    occurrences = binding_occurrences[binfos[idxs[1]]]
                    @test any(occurrences) do occurrence
                        occurrence.kind === :use &&
                        JS.sourcetext(occurrence.tree) == "TTT2" &&
                        JS.source_line(occurrence.tree) == 2
                    end
                end
            end
        end
    end

    @testset "occurrences of local bindings with the same name" begin
        with_binding_occurrences("""
            let xxx = rand()
                if xxx > 0
                    let xxx = xxx
                        # println(xxx)
                    end
                end
                println(xxx)
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            idxs = findall(binfo->binfo.name=="xxx", binfos)
            @test length(idxs) == 2
            @test binding_occurrences[binfos[idxs[1]]] !== binding_occurrences[binfos[idxs[2]]]
            @test count(idxs) do idx
                occurrences = binding_occurrences[binfos[idx]]
                any(occurrences) do occurrence
                    occurrence.kind === :use &&
                    JS.source_line(occurrence.tree) == 7
                end
            end == 1
            @test count(idxs) do idx
                occurrences = binding_occurrences[binfos[idx]]
                all(occurrences) do occurrence
                    occurrence.kind !== :use
                end
            end == 1
        end
    end

    @testset "multiple for iteration specs" begin
        with_binding_occurrences("for i in 1:3, j in 1:3\n    println(j)\nend") do binding_occurrences
            i_bindings = [b for b in keys(binding_occurrences) if b.name == "i"]
            @test length(i_bindings) == 2
            for b in i_bindings
                occurrences = binding_occurrences[b]
                @test any(o->o.kind === :def, occurrences)
                @test !any(o->o.kind === :use, occurrences)
            end
        end

        let code = "for i in 1:3, j in 1:i\n    println(j)\nend"
            rhs_i = last(findfirst("1:i", code))
            with_binding_occurrences(code) do binding_occurrences
                i_bindings = [b for b in keys(binding_occurrences) if b.name == "i"]
                @test length(i_bindings) == 2
                for b in i_bindings
                    uses = [o for o in binding_occurrences[b] if o.kind === :use]
                    @test length(uses) == 1
                    @test JS.byte_range(only(uses).tree) == rhs_i:rhs_i
                end
            end
        end

        with_binding_occurrences("for i in 1:3, j in 1:3\n    println(i, j)\nend") do binding_occurrences
            i_bindings = [b for b in keys(binding_occurrences) if b.name == "i"]
            @test length(i_bindings) == 2
            for b in i_bindings
                uses = [o for o in binding_occurrences[b] if o.kind === :use]
                @test length(uses) == 1
                @test JS.source_line(only(uses).tree) == 2
            end
        end
    end

    @testset "same-named arguments in disjoint scopes" begin
        # Two `do h` blocks share the same lowering unit but each introduces
        # a fresh `h` binding; their occurrence sets must remain separate.
        with_binding_occurrences("""
            let
                foo() do h
                    h + 1
                end
                bar() do h
                    h * 2
                end
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            idxs = findall(binfo->binfo.name=="h" && binfo.kind===:argument, binfos)
            @test length(idxs) == 2
            @test binding_occurrences[binfos[idxs[1]]] !== binding_occurrences[binfos[idxs[2]]]
            for idx in idxs
                occurrences = binding_occurrences[binfos[idx]]
                @test length(occurrences) == 2
                @test count(o->o.kind===:def, occurrences) == 1
                @test count(o->o.kind===:use, occurrences) == 1
            end
            # The two `h` bindings live on different lines (3 and 6),
            # and the use on each line must belong to its own def.
            for idx in idxs
                occurrences = binding_occurrences[binfos[idx]]
                def_line = only(o.tree for o in occurrences if o.kind===:def) |> JS.source_line
                use_line = only(o.tree for o in occurrences if o.kind===:use) |> JS.source_line
                @test (def_line, use_line) in ((2, 3), (5, 6))
            end
        end

        # Same situation with two function definitions sharing the same lowering unit.
        with_binding_occurrences("""
            let
                f(h) = h + 1
                g(h) = h * 2
                f(1) + g(2)
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            idxs = findall(binfo->binfo.name=="h" && binfo.kind===:argument, binfos)
            @test length(idxs) == 2
            @test binding_occurrences[binfos[idxs[1]]] !== binding_occurrences[binfos[idxs[2]]]
        end
    end

    @testset "with return type annotation" begin
        with_binding_occurrences("""
            function func(xxx::TTT)::Float64 where TTT<:Integer
                return sin(xxx)
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            idx = only(findall(binfo->binfo.name=="xxx", binfos))
            occurrences = binding_occurrences[binfos[idx]]
            @test any(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "xxx" &&
                JS.source_line(occurrence.tree) == 2
            end
        end
    end

    @testset "keyword arguments" begin
        with_binding_occurrences("func(a; kw) = kw") do binding_occurrences
            @test !any(binding_occurrences) do (binding, occurrences)
                binding.name == "a" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "kw" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
        end
        with_binding_occurrences("func(a; kw) = a") do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "a" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
            @test !any(binding_occurrences) do (binding, occurrences)
                binding.name == "kw" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
        end
        with_binding_occurrences("func(a; kw) = nothing") do binding_occurrences
            @test !any(binding_occurrences) do (binding, occurrences)
                binding.name == "a" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
            @test !any(binding_occurrences) do (binding, occurrences)
                binding.name == "kw" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
        end
    end

    # aviatesk/JETLS.jl#1002
    @testset "bindings used directly as default values" begin
        with_binding_occurrences("""
            function g(J)
                sens = J .+ 1
                Pf(s, sn = sens) = s * sn[1]
                return Pf(1.0)
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            idx = only(findall(binfo->binfo.name=="sens", binfos))
            occurrences = binding_occurrences[binfos[idx]]
            @test count(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "sens" &&
                JS.source_location(occurrence.tree) == (3, 16)
            end == 1
        end
        with_binding_occurrences("""
            function g(J)
                sens = J .+ 1
                Pf(s; sn = sens) = s * sn[1]
                return Pf(1.0)
            end
            """) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            idx = only(findall(binfo->binfo.name=="sens", binfos))
            occurrences = binding_occurrences[binfos[idx]]
            @test any(occurrences) do occurrence
                occurrence.kind === :use &&
                JS.sourcetext(occurrence.tree) == "sens" &&
                JS.source_location(occurrence.tree) == (3, 16)
            end
        end
        with_binding_occurrences("f(x, y = x) = y") do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "x" && any(occurrences) do occurrence
                    occurrence.kind === :use && JS.source_location(occurrence.tree) == (1, 10)
                end
            end
            @test !any(binding_occurrences) do (binding, occurrences)
                binding.name == "x" && any(occurrences) do occurrence
                    occurrence.kind === :use && JS.source_location(occurrence.tree) == (1, 3)
                end
            end
        end
    end

    @testset "remove_macrocalls" begin
        with_binding_occurrences("func(@nospecialize args) = typeof(args)"; remove_macrocalls=true) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "args" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
        end
        with_binding_occurrences("(@main)(args::Vector{String}) = println(args)"; remove_macrocalls=true) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "args" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
        end
        with_binding_occurrences("""
            function @main(args::Vector{String})
                println(args)
            end
            """; remove_macrocalls=true) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "args" && binding.kind === :argument && any(o->o.kind===:use, occurrences)
            end
        end
        # Compound-assignment operators (`+=`, `-=`, ...) are parsed into nodes
        # whose head is the operator itself (e.g. `:+=`), which JuliaLowering's
        # validator requires. `remove_macrocalls` must preserve the head when
        # reconstructing the parent node, otherwise lowering fails.
        with_binding_occurrences("""
            function func()
                t = 0.0
                t += @elapsed sleep(0)
                return t
            end
            """; remove_macrocalls=true) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "t" && binding.kind === :local && any(o->o.kind===:use, occurrences)
            end
        end
        # `$` interpolations at macrocall-argument position are only legal
        # because the macro will typically splice the argument into a quote.
        # Once `remove_macrocalls` lifts the arguments into a bare `block`,
        # any surviving `$` would be out of context and fail lowering, so
        # the transform must unwrap interpolations on the lifted children.
        # Note: `@mymacro` does not need to exist — the macrocall is stripped
        # before `jl_lower_for_scope_resolution` runs.
        with_binding_occurrences("""
            function func()
                x = 10
                @mymacro foo = \$x
                return x
            end
            """; remove_macrocalls=true) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "x" && binding.kind === :local && any(o->o.kind===:use, occurrences)
            end
        end
        # aviatesk/JETLS.jl#1052
        with_binding_occurrences("""
            function func(x)
                y = 2
                `echo \$x --v=\$(y+1) bar`
            end
            """; remove_macrocalls=true) do binding_occurrences
            binfos = collect(keys(binding_occurrences))
            let i = @something findfirst(b->b.name=="x" && b.kind===:argument, binfos)
                occurrences = collect(binding_occurrences[binfos[i]])
                x_use = findfirst(o->o.kind===:use, occurrences)
                @test !isnothing(x_use)
                @test JS.sourcetext(occurrences[x_use].tree) == "x"
                @test JS.source_location(occurrences[x_use].tree) == (3, 12)
            end
            let i = @something findfirst(b->b.name=="y" && b.kind===:local, binfos)
                occurrences = collect(binding_occurrences[binfos[i]])
                y_use = findfirst(o->o.kind===:use, occurrences)
                @test !isnothing(y_use)
                @test JS.sourcetext(occurrences[y_use].tree) == "y"
                @test JS.source_location(occurrences[y_use].tree) == (3, 20)
            end
        end
    end

    # aviatesk/JETLS.jl#480
    @testset "is_generated" begin
        with_binding_occurrences("""
            @generated function replicate(rng::T) where {T}
                hasmethod(copy, (T,)) && return :(copy(rng))
                return :(deepcopy(rng))
            end
            """) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "rng" && binding.kind === :argument &&
                any(occurrences) do o
                    o.kind === :use && JS.sourcetext(o.tree) == "rng"
                end
            end
        end

        for generated_macro in ("Base.@generated", "B.@generated")
            with_binding_occurrences("""
                $generated_macro function foo(x)
                    return :(x + 1)
                end
                """) do binding_occurrences
                @test any(binding_occurrences) do (binding, occurrences)
                    binding.name == "x" && binding.kind === :argument && any(o -> o.kind === :use, occurrences)
                end
            end
        end

        # Interpolation in a nested quote executes in the generated output scope.
        with_binding_occurrences("""
            @generated function foo(x)
                return :( :(\$x) )
            end
            """) do binding_occurrences
            entries = collect(binding_occurrences)
            i = @something findfirst(
                ((b, _),) -> b.name == "x" && b.kind === :argument, entries)
            _, occurrences = entries[i]
            @test count(o -> o.kind === :use, occurrences) == 1
        end

        with_binding_occurrences("""
            @generated function foo(x, unused)
                return :(x + 1)
            end
            """) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "x" && binding.kind === :argument &&
                any(o -> o.kind === :use, occurrences)
            end
            @test !any(binding_occurrences) do (binding, occurrences)
                binding.name == "unused" && binding.kind === :argument &&
                any(o -> o.kind === :use, occurrences)
            end
        end

        # Quote-local bindings shadow generated-function arguments.
        with_binding_occurrences("""
            @generated function foo(x)
                return :(let x = 1
                    x
                end)
            end
            """) do binding_occurrences
            entries = collect(binding_occurrences)
            i = @something findfirst(
                ((b, _),) -> b.name == "x" && b.kind === :argument, entries)
            _, occurrences = entries[i]
            @test !any(o -> o.kind === :use, occurrences)
        end

        # Nested argument scopes must not be remapped to a same-named generated argument.
        for code in (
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
            with_binding_occurrences(code) do binding_occurrences
                entries = collect(binding_occurrences)
                i = @something findfirst(
                    ((b, _),) -> b.name == "x" && b.kind === :argument, entries)
                _, occurrences = entries[i]
                @test !any(o -> o.kind === :use, occurrences)
            end
        end

        # The initializer RHS is evaluated before the new `let` binding exists.
        with_binding_occurrences("""
            @generated function foo(x)
                return :(let x = x
                    x
                end)
            end
            """) do binding_occurrences
            entries = collect(binding_occurrences)
            i = @something findfirst(((b, _),) -> b.name == "x" && b.kind === :argument, entries)
            _, occurrences = entries[i]
            @test count(o -> o.kind === :use, occurrences) == 1
        end

        # aviatesk/JETLS.jl#722: a `@generated` function nested inside a
        # `struct` body must still attribute its argument's inert uses.
        with_binding_occurrences("""
            struct Test722
                x::Int
                @generated function Test722(x)
                    return Expr(:new, :(Test722), :x)
                end
            end
            """) do binding_occurrences
            @test any(binding_occurrences) do (binding, occurrences)
                binding.name == "x" && binding.kind === :argument &&
                any(o -> o.kind === :use && JS.source_line(o.tree) == 4, occurrences)
            end
        end
    end
end

function get_full_binding_occurrences(text::AbstractString;
        filename::String = joinpath(@__DIR__, "testfile.jl"),
        context_module::Module = lowering_module,
        kwargs...)
    fi = JETLSCore.FileInfo(#=version=#0, text, filename)
    st0 = jlparse(text; rule=:statement)
    uri = filename2uri(filename)
    state = JETLSCore.ServerState()
    (; binding_occurrences) = JETLSCore.compute_full_binding_occurrences(state, uri, fi, st0;
        lookup_func = Returns(JETLSCore.OutOfScope(context_module)),
        kwargs...)
    return binding_occurrences
end

@testset "compute_full_binding_occurrences" begin
    @testset "macro definition occurrences" begin
        for (definition, definition_kinds) in (
                ("macro │m│(ex) esc(ex) end", ((:decl, :method_def),)),
                ("macro │m│ end", ((:decl,),)),
                ("macro │m│(ex=1) esc(ex) end", ((:decl, :method_def),)),
                ("""
                    macro │m│ end
                    macro │m│(ex) esc(ex) end
                    macro │m│(x, y) x end
                    """, ((:decl,), (:decl, :method_def), (:decl, :method_def))),
                ("""
                    if true
                        macro │m│(ex) ex end
                    else
                        macro │m│(ex) ex end
                    end
                    """, ((:decl, :method_def), (:decl, :method_def))),
                ("""
                    macro │m│(ex) ex end
                    quote
                        macro │m│(ex) ex end
                        macro │m│ end
                    end
                    """, ((:decl, :method_def), (:decl, :method_def), (:decl,))))
            code, positions = JETLSCore.get_text_and_positions(
                "begin\n$definition\n│@m│ 1\nend")
            fi = JETLSCore.FileInfo(#=version=#0, code, "testfile.jl")
            boccs = get_full_binding_occurrences(code)
            occurrences = Set((occ.kind, JETLSCore.jsobj_to_range(occ.tree, fi))
                for (binfo, occs) in boccs if binfo.name == "@m" for occ in occs)
            @test length(positions) == 2length(definition_kinds) + 2
            expected = Set{Tuple{Symbol,Range}}()
            for (i, kinds) in enumerate(definition_kinds), kind in kinds
                push!(expected, (kind, Range(; start=positions[2i-1], var"end"=positions[2i])))
            end
            push!(expected, (:use, Range(; start=positions[end-1], var"end"=positions[end])))
            @test occurrences == expected
        end
    end

    @testset "macro calls" begin
        let boccs = get_full_binding_occurrences("@nospecialize")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "@nospecialize"
            @test length(occs) == 1
        end
        # both `Base` and `@nospecialize` of `Base`
        let boccs = get_full_binding_occurrences("Base.@nospecialize")
            @test length(boccs) == 2
            @test any(boccs) do (binfo, occs)
                binfo.name == "Base" && length(occs) == 1
            end
            @test any(boccs) do (binfo, occs)
                binfo.name == "@nospecialize" && binfo.mod === Base && length(occs) == 1
            end
        end
    end

    @testset "qualified accesses" begin
        (; Sub) = qualified_context
        (; Deep) = Sub
        for (code, mod, kinds) in (
                ("Sub.│x│", Sub, (:use,)),
                ("Sub.│x│ .= 1", Sub, (:use,)),
                ("Sub.Deep.│x│", Deep, (:use,)),
                ("Sub.Deep.│x│ += 1", Deep, (:use,)),
                ("Sub.Deep.│x│ .= 1", Deep, (:use,)),
                ("@atomic :acquire Sub.│x│", Sub, (:use,)),
                ("@atomic Sub.Deep.│x│ += 1", Deep, (:use,)))
            clean_code, positions = JETLSCore.get_text_and_positions(code)
            fi = JETLSCore.FileInfo(#=version=#0, clean_code, "testfile.jl")
            range = Range(; start=positions[1], var"end"=positions[2])
            boccs = get_full_binding_occurrences(clean_code;
                context_module=qualified_context)
            occurrences = Set((binfo.mod, occ.kind, JETLSCore.jsobj_to_range(occ.tree, fi))
                for (binfo, occs) in boccs if binfo.name == "x" for occ in occs)
            @test occurrences == Set((mod, kind, range) for kind in kinds)
        end
    end

    @testset "@static condition/branch uses" begin
        # `@static` expands to only the branch selected for the current platform, dropping
        # its condition and the branches not taken. Occurrence analysis retains all
        # branches (as a plain conditional) so identifiers used in the condition or in any
        # branch are still recorded — otherwise they would be misreported as unused.
        function global_use_names(boccs)
            names = String[]
            for (binfo, occs) in boccs
                binfo.kind === :global || continue
                any(o -> o.kind === :use, occs) || continue
                push!(names, binfo.name)
            end
            return names
        end
        local_names(boccs) = [b.name for (b, _) in boccs if b.kind === :local]
        # simple `if` condition
        let names = global_use_names(get_full_binding_occurrences(
                "@static if VERSION >= v\"1.11\"\n    nothing\nend"))
            @test "VERSION" in names
        end
        # short-circuit `&&` left operand
        let names = global_use_names(get_full_binding_occurrences(
                "@static VERSION >= v\"1.11\" && nothing"))
            @test "VERSION" in names
        end
        # every condition in an `elseif` chain is collected regardless of which branch
        # the current platform takes
        let names = global_use_names(get_full_binding_occurrences(
                "@static if VERSION < v\"0\"\n    nothing\nelseif Sys.iswindows()\n    nothing\nend"))
            @test "VERSION" in names
            @test "Sys" in names
        end
        # uses in *both* branches are collected, including the one not taken here
        let names = global_use_names(get_full_binding_occurrences(
                "@static if Sys.iswindows()\n    winonly()\nelse\n    maconly()\nend"))
            @test "winonly" in names
            @test "maconly" in names
        end
        # branches are resolved within the enclosing scope: a name bound in a branch is a
        # local (not a spurious global), and `return` inside a branch lowers cleanly
        let boccs = get_full_binding_occurrences(
                "function f()\n    @static if Sys.iswindows()\n        x = 1\n        use(x)\n    end\n    return g()\nend")
            @test "x" in local_names(boccs)
            @test "x" ∉ global_use_names(boccs)
            for name in ("use", "g")
                @test name in global_use_names(boccs)
            end
        end
    end

    @testset "macro arguments that are not valid code on their own" begin
        let boccs = get_full_binding_occurrences("""
                @trigger '*' ->
                function italic(stream)
                    wrappedstream(stream)
                end""")
            kinds(name) = Set(occ.kind for (binfo, occs) in boccs if binfo.name == name for occ in occs)
            @test kinds("wrappedstream") == Set((:use,))
            @test :method_def in kinds("italic")
        end
        # relaxed within the enclosing scope
        let boccs = get_full_binding_occurrences("""
                function f(x, y)
                    @match x begin
                        _ => y
                    end
                end""")
            @test any(boccs) do (binfo, occs)
                binfo.name == "y" && binfo.kind === :argument &&
                any(occ -> occ.kind === :use, occs)
            end
        end
        # the struct definition is kept, so its fields are not global definitions
        let boccs = get_full_binding_occurrences("@with_kw struct A; x::Int = 1; end")
            @test any(boccs) do (binfo, occs)
                binfo.name == "A" && binfo.kind === :global && any(occ -> occ.kind === :def, occs)
            end
            @test !any(((binfo, _),) -> binfo.name == "x", boccs)
        end
    end

    @testset "export/public" begin
        let boccs = get_full_binding_occurrences("export foo, @bar, baz")
            @test length(boccs) == 3
            for name in ("foo", "@bar", "baz")
                i = @something findfirst(((b, _),) -> b.name == name, collect(boccs))
                binfo, occs = collect(boccs)[i]
                @test binfo.kind === :global
                @test length(occs) == 1
                @test only(occs).kind === :use
            end
        end
        let boccs = get_full_binding_occurrences("public qux")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "qux"
            @test binfo.kind === :global
            @test only(occs).kind === :use
        end
    end

    @testset "import/using" begin
        # `using M: a, b` / `import M: a, b` — each name as `:decl`
        for keyword in ("using", "import")
            let boccs = get_full_binding_occurrences("$keyword Base: foo, bar")
                @test length(boccs) == 2
                for name in ("foo", "bar")
                    i = @something findfirst(((b, _),) -> b.name == name, collect(boccs))
                    binfo, occs = collect(boccs)[i]
                    @test binfo.kind === :global
                    @test length(occs) == 1
                    @test only(occs).kind === :decl
                end
            end
        end
        # `using M: a as b` — the alias is the local binding
        let boccs = get_full_binding_occurrences("using Base: foo as bar")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "bar"
            @test only(occs).kind === :decl
        end
        # `import M.a` — last component is the local binding
        let boccs = get_full_binding_occurrences("import Base.foo")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "foo"
            @test only(occs).kind === :decl
        end
        # `using M` / `import M` — the module name is the local binding
        for keyword in ("using", "import")
            let boccs = get_full_binding_occurrences("$keyword Base")
                @test length(boccs) == 1
                binfo, occs = only(boccs)
                @test binfo.name == "Base"
                @test only(occs).kind === :decl
            end
        end
        # `using A, B` — each module name
        let boccs = get_full_binding_occurrences("using Base, LinearAlgebra")
            @test length(boccs) == 2
            for name in ("Base", "LinearAlgebra")
                i = @something findfirst(((b, _),) -> b.name == name, collect(boccs))
                _, occs = collect(boccs)[i]
                @test only(occs).kind === :decl
            end
        end
        # `using M.a` / `import M.a` — trailing component is the local binding
        for keyword in ("using", "import")
            let boccs = get_full_binding_occurrences("$keyword Base.Iterators")
                @test length(boccs) == 1
                binfo, occs = only(boccs)
                @test binfo.name == "Iterators"
                @test only(occs).kind === :decl
            end
        end
        # Relative: `using .A` / `import ..A.B` — trailing component
        let boccs = get_full_binding_occurrences("using .Inner")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "Inner"
            @test only(occs).kind === :decl
        end
        # A block-nested `import`/`using` records its local binding as a `:decl`
        # (like the top-level form). Neither that name nor the module-path prefix
        # is used here, so neither may leak as a spurious `:global :use`.
        for (code, declname, prefix) in (
                ("if VERSION >= v\"1.11\"\n    import A.B\nend", "B", "A"),
                ("begin\n    import A.B\nend", "B", "A"),
                ("if VERSION >= v\"1.11\"\n    using Foo: bar\nend", "bar", "Foo"),
                ("@static if VERSION >= v\"1.11\"\n    using Foo: baz\nend", "baz", "Foo"),
            )
            boccs = get_full_binding_occurrences(code)
            decl_names = [b.name for (b, occs) in boccs if any(o -> o.kind === :decl, occs)]
            @test declname in decl_names
            spurious_uses = 0
            for (binfo, occs) in boccs
                binfo.name in (declname, prefix) || continue
                spurious_uses += count(o -> o.kind === :use, occs)
            end
            @test spurious_uses == 0
        end
    end

    @testset "local declaration" begin
        only_locals(boccs) = filter(((b, _),) -> b.kind === :local, collect(boccs))
        # `local x = 1` inside a function — `x` gets `:decl` and `:def`.
        let locals = only_locals(get_full_binding_occurrences(
                "function f(); local x = 1; end"))
            @test length(locals) == 1
            binfo, occs = only(locals)
            @test binfo.name == "x"
            @test count(o -> o.kind === :decl, occs) == 1
            @test count(o -> o.kind === :def, occs) == 1
        end
        # `local x, y` — each name recorded as `:decl` (plus `:def` from the
        # following assignment).
        let locals = only_locals(get_full_binding_occurrences(
                "function f(); local x, y; x = 1; y = 2; end"))
            @test length(locals) == 2
            for name in ("x", "y")
                i = @something findfirst(((b, _),) -> b.name == name, locals)
                _, occs = locals[i]
                @test count(o -> o.kind === :decl, occs) == 1
                @test count(o -> o.kind === :def, occs) == 1
            end
        end
        # Bare `local x` followed by an assignment and a use.
        let locals = only_locals(get_full_binding_occurrences(
                "function f(); local x; x = 1; x; end"))
            @test length(locals) == 1
            binfo, occs = only(locals)
            @test binfo.name == "x"
            @test count(o -> o.kind === :decl, occs) == 1
            @test count(o -> o.kind === :def, occs) == 1
            @test count(o -> o.kind === :use, occs) == 1
        end
        # `local` also works in a `let` block.
        let locals = only_locals(get_full_binding_occurrences(
                "let; local x = 1; end"))
            @test length(locals) == 1
            binfo, occs = only(locals)
            @test binfo.name == "x"
            @test count(o -> o.kind === :decl, occs) == 1
            @test count(o -> o.kind === :def, occs) == 1
        end
    end

    @testset "global declaration" begin
        # `global x = 1` — the name is recorded as `:decl` (plus its `:def`).
        let boccs = get_full_binding_occurrences("global x = 1")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "x"
            @test binfo.kind === :global
            @test count(o -> o.kind === :decl, occs) == 1
            @test count(o -> o.kind === :def, occs) == 1
        end
        # `global x, y` — each name recorded as `:decl`.
        let boccs = get_full_binding_occurrences("global x, y")
            @test length(boccs) == 2
            for name in ("x", "y")
                i = @something findfirst(((b, _),) -> b.name == name, collect(boccs))
                binfo, occs = collect(boccs)[i]
                @test binfo.kind === :global
                @test only(occs).kind === :decl
            end
        end
        # Bare `global x` — single `:decl` occurrence.
        let boccs = get_full_binding_occurrences("global x")
            @test length(boccs) == 1
            binfo, occs = only(boccs)
            @test binfo.name == "x"
            @test binfo.kind === :global
            @test only(occs).kind === :decl
        end
        let boccs = get_full_binding_occurrences("x::Int = 1")
            i = @something findfirst(((b, _),) -> b.name == "x", collect(boccs))
            binfo, occs = collect(boccs)[i]
            @test binfo.kind === :global
            @test count(o -> o.kind === :decl, occs) == 1
            @test count(o -> o.kind === :def, occs) == 1
            @test !any(o -> o.kind === :use, occs)
        end
        let boccs = get_full_binding_occurrences("function init(); global x = 1; end")
            i = @something findfirst(((b, _),) -> b.name == "x", collect(boccs))
            binfo, occs = collect(boccs)[i]
            @test binfo.kind === :global
            @test count(o -> o.kind === :decl, occs) == 1
            @test count(o -> o.kind === :def, occs) == 1
            @test !any(o -> o.kind === :use, occs)
        end
    end

    @testset "typed local declaration" begin
        only_locals(boccs) = filter(((b, _),) -> b.kind === :local, collect(boccs))
        for text in ("function f(); local x::Int = 1; end",
                     "function f(); x::Int = 1; end",
                     "let; x::Int = 1; end")
            binfo, occs = only(only_locals(get_full_binding_occurrences(text)))
            @test binfo.name == "x"
            @test any(o -> o.kind === :decl, occs)
            @test count(o -> o.kind === :def, occs) == 1
            @test !any(o -> o.kind === :use, occs)
        end
        let (binfo, occs) = only(only_locals(get_full_binding_occurrences(
                "function f(); local x::Int; end")))
            @test binfo.name == "x"
            @test all(o -> o.kind === :decl, occs)
        end
        let (_, occs) = only(only_locals(get_full_binding_occurrences(
                "function f(); x::Int = 1; return x; end")))
            @test count(o -> o.kind === :use, occs) == 1
        end
        # The declared type is still read
        let boccs = collect(get_full_binding_occurrences("function f(T); x::T = 1; end"))
            i = @something findfirst(((b, _),) -> b.name == "T", boccs)
            binfo, occs = boccs[i]
            @test binfo.kind === :argument
            @test count(o -> o.kind === :use, occs) == 1
        end
    end

    @testset "inert occurrence policies" begin
        # Code-shaped ordinary quotes use construction-site globals, not same-named
        # outer locals.
        let boccs = get_full_binding_occurrences("""
                function f(x)
                    return :(G(x))
                end
                """)
            @test all(("G", "x")) do name
                any(boccs) do (binfo, occs)
                    binfo.name == name && binfo.kind === :global && any(o -> o.kind === :use, occs)
                end
            end
            @test !any(boccs) do (binfo, occs)
                binfo.name == "x" && binfo.kind === :argument && any(o -> o.kind === :use, occs)
            end
        end

        # A quote used as a complete top-level statement follows the same policy.
        let boccs = get_full_binding_occurrences(":(G(x))")
            @test all(("G", "x")) do name
                any(boccs) do (binfo, occs)
                    binfo.name == name && binfo.kind === :global && any(o -> o.kind === :use, occs)
                end
            end
        end

        # Atomic quoted identifiers are Symbol data without a syntax-use context.
        let boccs = get_full_binding_occurrences("""
                import Base: sin
                names = (:sin, :cos)
                """)
            @test !any(boccs) do (binfo, occs)
                binfo.name == "sin" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Quoted atomic input remains Symbol data when passed directly to `@eval`.
        for eval_macro in ("@eval", "Base.@eval", "B.@eval")
            boccs = get_full_binding_occurrences("$eval_macro :sin")
            @test !any(boccs) do (binfo, occs)
                binfo.name == "sin" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Unquoted one-argument `@eval` input resolves in the construction module.
        for eval_macro in ("@eval", "Base.@eval", "B.@eval")
            boccs = get_full_binding_occurrences("$eval_macro sin")
            @test any(boccs) do (binfo, occs)
                binfo.name == "sin" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Interpolation is an outer local use. Re-lowering the inert template must
        # not manufacture a same-named global occurrence.
        let boccs = get_full_binding_occurrences("""
                function f()
                    let x = 1
                        return :(G(\$x))
                    end
                end
                """)
            @test any(boccs) do (binfo, occs)
                binfo.name == "x" && binfo.kind === :local && any(o -> o.kind === :use, occs)
            end
            @test !any(boccs) do (binfo, occs)
                binfo.name == "x" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # One-argument `@eval` resolves inert globals in the construction module.
        for eval_macro in ("@eval", "Base.@eval", "B.@eval")
            boccs = get_full_binding_occurrences("""
                $eval_macro some_func(::EvalTarget) = nothing
                """)
            @test any(boccs) do (binfo, occs)
                binfo.name == "EvalTarget" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Two-argument `@eval` is unsupported even for a static-looking target.
        for eval_macro in ("@eval", "Base.@eval", "B.@eval")
            boccs = get_full_binding_occurrences("""
                $eval_macro SomeModule some_func(::EvalTarget) = nothing
                """)
            @test !any(boccs) do (binfo, occs)
                binfo.name == "EvalTarget" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # An unrelated same-named macro is not classified as `Base.@eval`.
        let boccs = get_full_binding_occurrences("""
                @eval SomeModule some_func(::EvalTarget) = nothing
                """; context_module=same_named_eval_context)
            @test any(boccs) do (binfo, occs)
                binfo.name == "EvalTarget" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # A dynamic explicit module expression is likewise unsupported.
        let boccs = get_full_binding_occurrences("""
                @eval getcontext() some_func(::EvalTarget) = nothing
                """)
            @test !any(boccs) do (binfo, occs)
                binfo.name == "EvalTarget" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Generated method-body assignments introduce locals, not module globals.
        let boccs = get_full_binding_occurrences("""
                @generated function f(x)
                    return quote
                        y = x
                        y
                    end
                end
                """)
            @test !any(boccs) do (binfo, occs)
                binfo.name == "y" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Unescaped macro-output globals are hygienically resolved in the macro's
        # definition module.
        let boccs = get_full_binding_occurrences("""
                macro m(ex)
                    return :(helper(\$ex))
                end
                """)
            @test any(boccs) do (binfo, occs)
                binfo.name == "helper" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # Macro hygiene renames names assigned in unescaped macro output, so the
        # assignment must not be indexed as a use of a module-global `x`.
        let boccs = get_full_binding_occurrences("""
                macro m()
                    quote
                        x = 1
                        helper()
                    end
                end
                """)
            @test any(boccs) do (binfo, occs)
                binfo.name == "helper" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
            @test !any(boccs) do (binfo, occs)
                binfo.name == "x" && binfo.kind === :global && !isempty(occs)
            end
        end

        # Escaped output is caller-owned and must not be indexed under the macro's
        # definition module.
        let boccs = get_full_binding_occurrences("""
                macro m()
                    return esc(:(helper(x)))
                end
                """)
            @test !any(boccs) do (binfo, occs)
                binfo.name in ("helper", "x") && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end

        # The macro policy is determined by ancestry, so it also applies to macro
        # definitions nested inside enclosing statements such as version-conditional `if` blocks.
        let boccs = get_full_binding_occurrences("""
                if VERSION >= v"1.11"
                    macro m()
                        return esc(:(helper(x)))
                    end
                end
                """)
            @test !any(boccs) do (binfo, occs)
                binfo.name in ("helper", "x") && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
        end
        let boccs = get_full_binding_occurrences("""
                if VERSION >= v"1.11"
                    macro m()
                        quote
                            x = 1
                            helper()
                        end
                    end
                end
                """)
            @test any(boccs) do (binfo, occs)
                binfo.name == "helper" && binfo.kind === :global && any(o -> o.kind === :use, occs)
            end
            # Hygiene applies here as well: the assigned `x` must not leak
            # as a module global.
            @test !any(boccs) do (binfo, occs)
                binfo.name == "x" && binfo.kind === :global && !isempty(occs)
            end
        end

        # Unescaped code-shaped quotes in macro bodies use definition-module globals
        # without requiring return-flow analysis.
        let boccs = get_full_binding_occurrences("""
                macro m()
                    temporary = :(helper(x))
                    return temporary
                end
                """)
            @test all(("helper", "x")) do name
                any(boccs) do (binfo, occs)
                    binfo.name == name && binfo.kind === :global && any(o -> o.kind === :use, occs)
                end
            end
        end
    end

    # `prepare_inert_template` masks interpolations before re-lowering generated
    # quoted code. Rebuilding ancestor nodes must preserve their heads
    # (e.g. the operator-specific `:+=` head of compound assignments), or lowering
    # fails before globals in the quote can be recorded.
    @testset "inert content with compound assignment + interpolation" begin
        let boccs = get_full_binding_occurrences("""
                @generated function f(x)
                    return quote
                        total = 0
                        sleep(0)
                        total += \$x
                        return total
                    end
                end
                """)
            @test boccs !== nothing
            # `sleep` is referenced only inside the inert block, so finding it
            # requires interpolation masking to preserve the surrounding `+=` node.
            i = @something findfirst(((b, _),) -> b.name == "sleep", collect(boccs))
            binfo, occs = collect(boccs)[i]
            @test binfo.kind === :global
            @test any(o -> o.kind === :use, occs)
        end
    end

    # Code-generating macros splice their arguments into an implicit `quote`,
    # so argument-position `$` interpolations are valid in source. When
    # `remove_macrocalls` lifts those arguments into a bare `block`, the `$`
    # must be unwrapped — otherwise lowering fails for the whole enclosing
    # statement and any occurrences it contains are dropped.
    # Note: `@mymacro` does not need to exist — the macrocall is stripped
    # before `jl_lower_for_scope_resolution` runs.
    @testset "macrocall argument with interpolation" begin
        let boccs = get_full_binding_occurrences("""
                let valid = MY_CONST
                    @mymacro something(::Type{Int}) = \$valid
                end
                """)
            @test boccs !== nothing
            # Without the interpolation fix in `_remove_macrocalls`, lowering
            # of this `let` fails because `\$valid` is left bare in a `block`
            # after the macrocall is stripped — and `MY_CONST` is never
            # recorded.
            i = @something findfirst(((b, _),) -> b.name == "MY_CONST", collect(boccs))
            binfo, occs = collect(boccs)[i]
            @test binfo.kind === :global
            @test any(o -> o.kind === :use, occs)
        end
    end
end

function with_global_binding_occurrences(
        f, text::AbstractString, target_name::String;
        filename::String = joinpath(@__DIR__, "testfile.jl"))
    clean_code, positions = JETLSCore.get_text_and_positions(text)
    fi = JETLSCore.FileInfo(#=version=#0, clean_code, filename)
    st0_top = jlparse(clean_code)
    furi = filename2uri(filename)
    state = JETLSCore.ServerState()

    @assert issorted(positions; by = x -> JETLSCore.xy_to_offset(fi, x))

    pos = first(positions)
    offset = JETLSCore.xy_to_offset(clean_code, pos, filename)
    world = Base.get_world_counter()
    (; ctx3, binding) = @something(
        JETLSCore.select_target_binding(st0_top, offset, lowering_module, world),
        error("No binding found at cursor position"))
    target_binfo = JL.get_binding(ctx3, binding)
    @test target_binfo.kind === :global
    @test target_binfo.name == target_name

    occurrences = JETLSCore.find_global_binding_occurrences_from_tree!(
        state, furi, fi, st0_top, target_binfo;
        lookup_func = Returns(JETLSCore.OutOfScope(lowering_module)))

    ranges = Set{Range}()
    for occ in occurrences
        push!(ranges, JETLSCore.jsobj_to_range(occ.tree, fi))
    end
    f(ranges, positions)
end

macro noop(ex) esc(ex) end

@testset "find_global_binding_occurrences!" begin
    @testset "function definitions and calls" begin
        with_global_binding_occurrences("""
            │foo│() = 42
            bar() = │foo│()
            │foo│(x) = x + 1
            """, "foo") do ranges, positions
            @test length(positions) == 6
            @test length(ranges) == 3
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
            @test Range(; start=positions[5], var"end"=positions[6]) in ranges
        end
    end

    @testset "global constant" begin
        with_global_binding_occurrences("""
            global │MY_CONST│ = 100
            use_const() = │MY_CONST│ * 2
            another_use() = │MY_CONST│ + 1
            """, "MY_CONST") do ranges, positions
            @test length(positions) == 6
            @test length(ranges) == 3
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
            @test Range(; start=positions[5], var"end"=positions[6]) in ranges
        end
    end

    @testset "struct type" begin
        let boccs = get_full_binding_occurrences("""
                struct MyType
                    x::Int
                    MyType() = new(0)
                    function MyType(x::Int)
                        new(x)
                    end
                end
                """)
            sentries = [(b, occs) for (b, occs) in boccs if b.name == "MyType"]
            @test !isempty(sentries)
            occurrences = collect(Iterators.flatten(last.(sentries)))
            @test count(o -> o.kind === :decl, occurrences) == 1
            @test count(o -> o.kind === :def, occurrences) == 1
            @test count(o -> o.kind === :method_def, occurrences) == 2
            @test !any(o -> o.kind === :use, occurrences)
        end

        let boccs = get_full_binding_occurrences("""
                struct Node
                    next::Union{Nothing,Node}
                end
                """)
            sentries = [(b, occs) for (b, occs) in boccs if b.name == "Node"]
            @test !isempty(sentries)
            occurrences = collect(Iterators.flatten(last.(sentries)))
            declarations = filter(o -> o.kind === :decl, occurrences)
            uses = filter(o -> o.kind === :use, occurrences)
            @test length(declarations) == 1
            @test count(o -> o.kind === :def, occurrences) == 1
            @test length(uses) == 1
            if length(declarations) == 1 && length(uses) == 1
                @test JS.byte_range(only(declarations).tree) != JS.byte_range(only(uses).tree)
            end
        end

        with_global_binding_occurrences("""
            struct │MyType│
                x::Int
            end
            make_mytype() = │MyType│(42)
            """, "MyType") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
    end

    @testset "abstract and primitive types" begin
        let boccs = get_full_binding_occurrences("""
                abstract type AbsT end
                """)
            sentries = [(b, occs) for (b, occs) in boccs if b.name == "AbsT"]
            @test !isempty(sentries)
            occurrences = collect(Iterators.flatten(last.(sentries)))
            @test count(o -> o.kind === :decl, occurrences) == 1
            @test count(o -> o.kind === :def, occurrences) == 1
            @test !any(o -> o.kind === :use, occurrences)
        end

        let boccs = get_full_binding_occurrences("""
                primitive type Prim 8 end
                """)
            sentries = [(b, occs) for (b, occs) in boccs if b.name == "Prim"]
            @test !isempty(sentries)
            occurrences = collect(Iterators.flatten(last.(sentries)))
            @test count(o -> o.kind === :decl, occurrences) == 1
            @test count(o -> o.kind === :def, occurrences) == 1
            @test !any(o -> o.kind === :use, occurrences)
        end

        with_global_binding_occurrences("""
            abstract type │Animal│ end
            struct Dog <: │Animal│ end
            """, "Animal") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
    end

    @testset "multiple toplevel expressions" begin
        with_global_binding_occurrences("""
            const │global_var│ = 1

            function use_global()
                return │global_var│
            end

            function modify_global()
                global │global_var│ = 2
            end
            """, "global_var") do ranges, positions
            @test length(positions) == 6
            @test length(ranges) == 3
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
            @test Range(; start=positions[5], var"end"=positions[6]) in ranges
        end
    end

    @testset "within macro calls" begin
        with_global_binding_occurrences("""
            │foo│() = 42
            bar() = @noop │foo│()
            """, "foo") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
    end

    @testset "macro calls" begin
        with_global_binding_occurrences("""
            macro │mymacro│(ex)
                esc(ex)
            end
            result = │@mymacro│ @noop 42
            """, "@mymacro") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
        with_global_binding_occurrences("""
            macro │mymacro│(ex)
                esc(ex)
            end
            result = @noop │@mymacro│ 42
            """, "@mymacro") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
        with_global_binding_occurrences("""
            macro │mymacro│(ex)
                esc(ex)
            end
            result = @noop @noop │@mymacro│ 42
            """, "@mymacro") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
        with_global_binding_occurrences("""
            macro │inner│(ex)
                esc(ex)
            end
            result = @noop │@inner│ @noop 42
            """, "@inner") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end

        # Multiple macro calls at same level
        with_global_binding_occurrences("""
            macro │m│(ex)
                esc(ex)
            end
            result1 = │@m│ 1
            result2 = │@m│ 2
            result3 = │@m│ @noop │@m│ 3
            """, "@m") do ranges, positions
            @test length(positions) == 10
            @test length(ranges) == 5
        end
    end

    @testset "import/using" begin
        with_global_binding_occurrences("""
            using Base: │foo│
            │foo│(1)
            """, "foo") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
        with_global_binding_occurrences("""
            using Base: foo as │bar│
            │bar│(1)
            """, "bar") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
        with_global_binding_occurrences("""
            import Base.│foo│
            │foo│(1)
            """, "foo") do ranges, positions
            @test length(positions) == 4
            @test length(ranges) == 2
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
        end
    end

    @testset "export/public" begin
        with_global_binding_occurrences("""
            │foo│() = 42
            export │foo│
            bar() = │foo│()
            """, "foo") do ranges, positions
            @test length(positions) == 6
            @test length(ranges) == 3
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
            @test Range(; start=positions[5], var"end"=positions[6]) in ranges
        end
        with_global_binding_occurrences("""
            const │MY_CONST│ = 100
            public │MY_CONST│
            use_const() = │MY_CONST│ * 2
            """, "MY_CONST") do ranges, positions
            @test length(positions) == 6
            @test length(ranges) == 3
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
            @test Range(; start=positions[5], var"end"=positions[6]) in ranges
        end
        # Macro identifiers in export
        with_global_binding_occurrences("""
            macro │mymacro│(ex)
                esc(ex)
            end
            export │@mymacro│
            result = │@mymacro│ 42
            """, "@mymacro") do ranges, positions
            @test length(positions) == 6
            @test length(ranges) == 3
            @test Range(; start=positions[1], var"end"=positions[2]) in ranges
            @test Range(; start=positions[3], var"end"=positions[4]) in ranges
            @test Range(; start=positions[5], var"end"=positions[6]) in ranges
        end
    end
end

@testset "cached approximate macro arguments" begin
    for (macro_body, approximate_lines) in (
            ("@match x begin Some(a) => a; _ => 0 end", [3, 3]),
            ("@match x begin Some(a) => a end", [3, 3]),
            ("@inline identity(a)", Int[]),
            ("@atomic x.f += a", Int[]))
        code = "function f(a, x)\n    a\n    $macro_body\n    return a\nend"
        state = JETLSCore.ServerState()
        uri = filepath2uri(@__FILE__)
        fi = JETLSCore.FileInfo(1, code, @__FILE__; cache_tree0=true)
        st0 = only(JS.children(JETLSCore.build_syntax_tree(fi)))
        lookup_func = Returns(JETLSCore.OutOfScope(lowering_module))
        occurrences = JETLSCore.get_binding_occurrences!(state, uri, fi, st0; lookup_func)
        a_occurrences = only(occs for (binfo, occs) in occurrences
            if binfo.name == "a" && binfo.kind === :argument)
        @test length(a_occurrences) == (isempty(approximate_lines) ? 4 : 5)
        @test sort!([occ.tree.line for occ in a_occurrences if occ.approximate]) ==
            approximate_lines
        macro_occurrences = [occ for (binfo, occs) in occurrences
            if startswith(binfo.name, '@') for occ in occs]
        @test !isempty(macro_occurrences)
        @test all(occ -> !occ.approximate, macro_occurrences)
        @test JETLSCore.get_binding_occurrences!(state, uri, fi, st0; lookup_func) === occurrences
        JETLSCore.check_syntax_tree0(fi)
    end
end

@testset "binding occurrence cache generations" begin
    @testset "statement ranges" begin
        state = JETLSCore.ServerState()
        uri = filepath2uri(@__FILE__)
        lookup_func = Returns(JETLSCore.OutOfScope(lowering_module))
        old_fi = JETLSCore.FileInfo(1, "old = 1\nold\n", uri; cache_tree0 = true)
        new_fi = JETLSCore.FileInfo(1, "new = 1\nnew\n", uri; cache_tree0 = true)
        for st0 in JS.children(JETLSCore.build_syntax_tree(old_fi))
            JETLSCore.get_binding_occurrences!(state, uri, old_fi, st0; lookup_func)
        end
        st0 = first(JS.children(JETLSCore.build_syntax_tree(new_fi)))
        occurrences = JETLSCore.get_binding_occurrences!(state, uri, new_fi, st0; lookup_func)
        @test Set(b.name for b in keys(occurrences) if b.kind === :global) == Set(["new"])
        @test length(JETLSCore.load(state.binding_occurrences_cache)[uri].by_range) == 1

        updated_fi = JETLSCore.FileInfo(new_fi; inferred_context_cache = JETLSCore.InferredContextCache())
        @test updated_fi.identity == new_fi.identity
        @test JETLSCore.get_binding_occurrences!(
            state, uri, updated_fi, st0; lookup_func) === occurrences
        JETLSCore.check_syntax_tree0(old_fi)
        JETLSCore.check_syntax_tree0(new_fi)
    end

    @testset "global summary" begin
        state = JETLSCore.ServerState()
        uri = filepath2uri(@__FILE__)
        lookup_func = Returns(JETLSCore.OutOfScope(lowering_module))
        old_fi = JETLSCore.FileInfo(1, "old = 1", uri; cache_tree0 = true)
        new_fi = JETLSCore.FileInfo(1, "new = 1", uri; cache_tree0 = true)
        (; ctx3, binding) = JETLSCore.select_target_binding(
            JETLSCore.build_syntax_tree(old_fi), 1, lowering_module, Base.get_world_counter())
        binfo = JL.get_binding(ctx3, binding)
        @test length(JETLSCore.find_global_binding_occurrences!(
            state, uri, old_fi, binfo; lookup_func)) == 1
        old_globals = JETLSCore.load(state.binding_occurrences_cache)[uri].globals
        @test isempty(JETLSCore.find_global_binding_occurrences!(
            state, uri, new_fi, binfo; lookup_func))

        JETLSCore.store_global_binding_occurrences!(state, uri, old_fi, old_globals)
        @test isempty(JETLSCore.load(state.binding_occurrences_cache)[uri].by_range)
        @test isempty(JETLSCore.find_global_binding_occurrences!(
            state, uri, new_fi, binfo; lookup_func))
        JETLSCore.check_syntax_tree0(old_fi)
        JETLSCore.check_syntax_tree0(new_fi)
    end
end

end # module test_occurrence_analysis
