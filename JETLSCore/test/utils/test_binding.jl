module test_binding

using Test
using JETLSCore: BS, JETLSCore
using JETLSCore.LSP
using JETLSCore.LSP.URIs2

include("../jsjl-utils.jl")

module lowering_module
const B = Base
end

module stdlib_macro_module
using InteractiveUtils: @code_typed, @infer_return_type
using JETLSCore: Profile
end

module notebook_module
score = 0
end

module user_macro_module
using JETLSCore: BS, JL, SyntaxTree
var"@throwing"(::BS.MacroContext, ::SyntaxTree) = error("user macro failed")
var"@throwing_internal"(::BS.MacroContext, ex::SyntaxTree) =
    throw(JL.LoweringError("invariant broken", SyntaxTree[ex], [nothing], true))
end

# Stands in for a buggy macro stub in `jl-syntax-macros.jl`
@eval JETLSCore var"@throwing_stub_for_test"(::BS.MacroContext, ::SyntaxTree) = error("stub failed")

@testset "is_user_lowering_error" begin
    function lowering_error(mod::Module, code::AbstractString)
        try
            JETLSCore.jl_lower_for_scope_resolution(mod, Base.get_world_counter(),
                jlparse(code; rule=:statement); recover_from_macro_errors=false)
        catch err
            return err, JETLSCore.is_user_lowering_error(err)
        end
        return nothing
    end

    let (err, is_user) = lowering_error(lowering_module, "function fo")
        @test err isa JETLSCore.JL.LoweringError
        @test is_user
    end
    let (err, is_user) = lowering_error(lowering_module, "@undefined_macro x")
        @test err isa JETLSCore.JL.MacroExpansionError
        @test is_user
    end
    let (err, is_user) = lowering_error(user_macro_module, "@throwing x")
        @test err isa JETLSCore.JL.MacroExpansionError
        @test is_user
    end
    let (err, is_user) = lowering_error(user_macro_module, "@throwing_internal x")
        @test err isa JETLSCore.JL.MacroExpansionError
        @test !is_user
    end
    let (err, is_user) = lowering_error(user_macro_module, "@inline @throwing_internal x")
        @test err isa JETLSCore.JL.MacroExpansionError
        @test !is_user
    end
    let (err, is_user) = lowering_error(JETLSCore, "@throwing_stub_for_test x")
        @test err isa JETLSCore.JL.MacroExpansionError
        @test !is_user
    end
end

@testset "collect_validation_errors" begin
    st0 = jlparse("f(_, _)"; rule=:statement)
    for (collect_validation_errors, nerrors) in ((false, 1), (true, 2))
        err = try
            JETLSCore.jl_lower_for_scope_resolution(lowering_module, Base.get_world_counter(),
                st0; collect_validation_errors)
        catch err
            err
        end
        @test err isa JL.LoweringError
        @test length(err.sts) == length(err.msgs) == nerrors
    end
end

function with_target_binding(f, text::AbstractString; kwargs...)
    clean_code, positions = JETLSCore.get_text_and_positions(text; kwargs...)
    st0_top = jlparse(clean_code)
    cnt = 0
    for (i, pos) in enumerate(positions)
        offset = JETLSCore.xy_to_offset(clean_code, pos, @__FILE__)
        cnt += f(i, JETLSCore.select_target_binding(st0_top, offset, lowering_module, Base.get_world_counter()))
    end
    return cnt
end

@testset "reusable inert placeholders" begin
    for source in (raw"(x, $value)", raw"(y, $other)")
        template, names = JETLSCore.prepare_inert_template(jlparse(source; rule=:statement))
        @test names == Set(("##JETLS_UNQUOTE_PLACEHOLDER#0",))
        @test JETLSCore.get_name_val(template[2]) == only(names)
    end

    # each interpolated expression has its own placeholder
    let source = raw"($x, $y, $x)"
        template, names = JETLSCore.prepare_inert_template(jlparse(source; rule=:statement))
        @test length(names) == 2
        @test JETLSCore.get_name_val(template[1]) != JETLSCore.get_name_val(template[2])
        @test JETLSCore.get_name_val(template[1]) == JETLSCore.get_name_val(template[3])
    end

    for (source, expected) in (
            (raw"(var\"##JETLS_UNQUOTE_PLACEHOLDER#0\", $value)", 1),
            (raw"(var\"##JETLS_UNQUOTE_PLACEHOLDER#1\", $value)", 0),
            (raw"$(f(var\"##JETLS_UNQUOTE_PLACEHOLDER#0\", var\"##JETLS_UNQUOTE_PLACEHOLDER#1\"))", 2),
        )
        _, names = JETLSCore.prepare_inert_template(jlparse(source; rule=:statement))
        @test names == Set(("##JETLS_UNQUOTE_PLACEHOLDER#$expected",))
    end

    let content = jlparse(raw":($value)"; rule=:statement)[1]
        parameters = Dict("##JETLS_UNQUOTE_PLACEHOLDER#0" =>
            jlparse(raw"var\"##JETLS_UNQUOTE_PLACEHOLDER#0\""; rule=:statement))
        resolution = JETLSCore.resolve_inert_tree(
            lowering_module, Base.get_world_counter(), content; parameters)
        @test resolution !== nothing
        @test resolution.placeholder_names == Set(("##JETLS_UNQUOTE_PLACEHOLDER#1",))
        @test only(keys(resolution.argument_remap)).name == "##JETLS_UNQUOTE_PLACEHOLDER#0"
    end
end

@testset "select_target_binding" begin
    @test with_target_binding("""
        let │x│xx│
            │x│xx│ = 42
            println(│x│xx│)
        end
        """) do i, (; binding)
        @test JS.sourcetext(binding) == "xxx"
        if i in (1,2,3)
            @test JS.source_line(binding) == 1
        elseif i in (4,5,6)
            @test JS.source_line(binding) == 2
        else
            @test JS.source_line(binding) == 3
        end
        return true
    end == 9

    # Don't select the internal bindings introduced with kwfunc definitions, where
    # the binding representing the kwfunc has a range that spans the entire `func(args...; kwargs...)`.
    # See `!startswith(binfo.name, "#")` within `find_target_binding`
    @test with_target_binding("""
        function func(x; │kw│=nothing)
            println(kw)
        end
        """) do _, (; binding)
        @test JS.sourcetext(binding) == "kw"
        @test JS.source_line(binding) == 1
        return true
    end == 2

    # Don't select a binding for keyword argument within `kwcall`
    let binfo = Ref{JL.BindingInfo}()
        @test with_target_binding("""
            function func(x; │kw│=nothing)
                println(│kw│)
            end
            """) do i, (; ctx3, binding)
            if i in (1, 2)
                @test JS.sourcetext(binding) == "kw"
                @test JS.source_line(binding) == 1
                binfo[] = JL.get_binding(ctx3, binding)
            else
                @test JS.sourcetext(binding) == "kw"
                @test JS.source_line(binding) == 2
                @test JL.get_binding(ctx3, binding).id == binfo[].id
            end
            return true
        end == 4
    end

    # Perform analysis on a `block` unit containing `local`
    let binfo = Ref{JL.BindingInfo}()
        @test with_target_binding("""
            begin
                local │xxx│ = 42
                getxxx() = │xxx│
            end
            """) do i, (; ctx3, binding)
            if i in (1, 2)
                @test JS.sourcetext(binding) == "xxx"
                @test JS.source_line(binding) == 2
                binfo[] = JL.get_binding(ctx3, binding)
            else
                @test JS.sourcetext(binding) == "xxx"
                @test JS.source_line(binding) == 3
                @test JL.get_binding(ctx3, binding).id == binfo[].id
            end
            return true
        end == 4
    end

    # Macrocall name binding
    @test with_target_binding("""
        │@info│ "hello"
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.kind === :global
        @test binfo.name == "@info"
        return true
    end == 2

    # Qualified macrocall: cursor at module name returns module binding
    @test with_target_binding("""
        │Bas│e.@info "hello"
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.kind === :global
        @test binfo.name == "Base"
        return true
    end == 2

    # Docstring function: cursor on argument should select the argument binding
    @test with_target_binding("""
        \"\"\"Docstring\"\"\"
        function func(│xxx│, yyy)
            println(│xxx│, yyy)
        end
        """) do _, (; ctx3, binding)
        @test JS.sourcetext(binding) == "xxx"
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.kind === :argument
        return true
    end == 4

    let expected_kinds = (:typevar, :typevar, :static_parameter)
        @test with_target_binding("func(x::│T) where │T = │T") do i, (; ctx3, binding)
            @test JL.get_binding(ctx3, binding).kind === expected_kinds[i]
            return true
        end == 3
    end

    # Qualified macrocall: cursor at end of macro name returns nothing
    @test with_target_binding("""
        Base.@info│ "hello"
        """) do _, result
        @test result === nothing
        return true
    end == 1

    # User-written identifiers escaped into a macro's generated code
    # (here via `\$` inside `@eval`) should resolve to the enclosing
    # user binding, not to any binding synthesized by the macro itself.
    @test with_target_binding("""
        let │valid_keys│ = 42
            @eval some_func() = \$│valid_keys│
        end
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.name == "valid_keys"
        @test binfo.kind === :local
        return true
    end == 4

    # One-argument `@eval` evaluates in the construction module.
    for eval_macro in ("@eval", "B.@eval")
        @test with_target_binding("""
            struct │LSAnalyzer│ end
            let x = 1
                $eval_macro some_func(::│LSAnalyzer│) = \$x
            end
            """) do _, (; ctx3, binding)
            binfo = JL.get_binding(ctx3, binding)
            @test binfo.name == "LSAnalyzer"
            @test binfo.kind === :global
            return true
        end == 4
    end

    # Two-argument `@eval` is left unresolved even when its target looks static.
    for eval_macro in ("@eval", "B.@eval")
        @test with_target_binding("""
            $eval_macro SomeModule some_func(::│LSAnalyzer│) = nothing
            """) do _, result
            @test result === nothing
            return true
        end == 2
    end

    # A dynamic target module is likewise left unresolved.
    @test with_target_binding("""
        @eval getcontext() some_func(::│LSAnalyzer│) = nothing
        """) do _, result
        @test result === nothing
        return true
    end == 2

    @test with_target_binding("""
        struct │MyType│ end
        use_type(::│MyType│) = nothing
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.name == "MyType"
        @test binfo.kind === :global
        return true
    end == 4

    @test with_target_binding("""
        begin
            x = 1
            let │x│ = 2
                │x│
            end
        end
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.name == "x"
        @test binfo.kind === :local
        return true
    end == 4

    @test with_target_binding("""
        begin
            struct MyType end
            let │MyType│ = 1
                │MyType│
            end
        end
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.name == "MyType"
        @test binfo.kind === :local
        return true
    end == 4

    # Cursor on the module-path prefix of a block-nested `import`/`using` must
    # not resolve to a binding.
    for code in (
            "if VERSION >= v\"1.11\"\n    import │A.B\nend",
            "begin\n    using │Foo: bar\nend",
        )
        clean_code, positions = JETLSCore.get_text_and_positions(code)
        st0_top = jlparse(clean_code)
        offset = JETLSCore.xy_to_offset(clean_code, only(positions), @__FILE__)
        @test isnothing(JETLSCore.select_target_binding(st0_top, offset, lowering_module, Base.get_world_counter()))
    end

    # Bindings within macro arguments that are not valid code on their own
    @test with_target_binding("""
        @trigger '*' ->
        function italic(│stream│)
            println(│stream│)
        end
        """) do _, (; ctx3, binding)
        binfo = JL.get_binding(ctx3, binding)
        @test binfo.name == "stream"
        @test binfo.kind === :argument
        return true
    end == 4
end

@testset "jl_lower_macro_removed_for_scope_resolution" begin
    @testset "approximate macro arguments" begin
        for (text, expected) in (
                ("@match x begin Some(a) => a end", ["x", "begin Some(a) => a end"]),
                ("@inline f(x) = x", String[]),
                ("@inline f(x) = @custom x", ["x"]),
                ("@custom @inline f(x) = x", ["@inline f(x) = x"]),
                ("@outer @inner x", ["@inner x"]),
                ("@custom", String[]),
                ("@static if true; f(x); end", String[]),
                ("@static if true; @custom x; end", ["x"]),
                ("@atomic x.f += y", String[]),
                ("@atomic :monotonic x.f", String[]),
                ("@atomicswap x.f = y", String[]),
                ("@atomicreplace x.f y => z", String[]),
                ("@atomiconce x.f = y", String[]),
                ("@atomic x.f += @custom y", ["y"]),
                ("@custom @atomic x.f += y", ["@atomic x.f += y"]),
                ("@views x = f(y)", String[]),
                ("@views @custom x", ["x"]),
                ("Threads.@threads for i in xs; f(i); end", String[]),
                ("@m(x; k=y) do z; @custom z; end", ["; k=y", "x", " do z; @custom z; end"]),
                ("`echo \$(@custom x) \$y`", ["x"]))
            (; relaxed_ranges, approximate_ranges) =
                JETLSCore.jl_lower_macro_removed_for_scope_resolution(
                    lowering_module, Base.get_world_counter(), jlparse(text; rule=:statement))
            @test isempty(relaxed_ranges)
            @test [text[r] for r in approximate_ranges] == expected
        end
        for (text, expected) in (
                ("Profile.@profile f(@custom x)", ["x"]),
                # Not `Profile.@profile`, though in the same package
                ("Profile.Allocs.@profile f(@custom x)", ["f(@custom x)"]),
                ("@code_typed f(::Int)", ["f(::Int)"]))
            (; approximate_ranges) = JETLSCore.jl_lower_macro_removed_for_scope_resolution(
                stdlib_macro_module, Base.get_world_counter(), jlparse(text; rule=:statement))
            @test [text[r] for r in approximate_ranges] == expected
        end
        let text = "@infer_return_type world=w f(::Int)"
            (; relaxed_ranges) = JETLSCore.jl_lower_macro_removed_for_scope_resolution(
                stdlib_macro_module, Base.get_world_counter(), jlparse(text; rule=:statement))
            @test [text[r] for r in relaxed_ranges] == ["::Int"]
        end
        let text = "@match x begin Some(a) => a; _ => 0 end"
            (; relaxed_ranges, approximate_ranges) =
                JETLSCore.jl_lower_macro_removed_for_scope_resolution(
                    lowering_module, Base.get_world_counter(), jlparse(text; rule=:statement))
            @test !isempty(relaxed_ranges)
            @test [text[r] for r in approximate_ranges] ==
                ["x", "begin Some(a) => a; _ => 0 end"]
        end
        for (code, expected) in (
                ("│@custom│ x", false),
                ("@outer │@custom│ x", true),
                ("using Base: │sin│", false),
                ("@custom using Base: │sin│", true),
                ("export │foo│", false),
                ("@custom export │foo│", true),
                ("@atomic x.f += │y│", false),
                ("@custom @atomic x.f += │y│", true))
            @test with_target_binding(code) do _, (; binding, approximate_ranges)
                @test JETLSCore.within_approximate_ranges(
                    JS.byte_range(binding), approximate_ranges) === expected
                return true
            end == 2
        end
    end

    # A top-level loop in a notebook assigns to an existing global, unlike the expansions of
    # the loop macros
    @testset "loop macros keep the hard scope of their expansions" begin
        for (code, kind) in (
                ("for i in 1:2; │score│ = i; end", :global),
                ("Threads.@threads for i in 1:2; │score│ = i; end", :local),
                ("Threads.@threads :static for i in 1:2; │score│ = i; end", :local),
                ("@simd for i in 1:2; │score│ = i; end", :local),
                ("@sync Threads.@threads for i in 1:2; │score│ = i; end", :local))
            clean_code, positions = JETLSCore.get_text_and_positions(code)
            offset = JETLSCore.xy_to_offset(clean_code, first(positions), @__FILE__)
            (; ctx3, binding) = JETLSCore.select_target_binding(
                jlparse(clean_code), offset, notebook_module, Base.get_world_counter();
                soft_scope = true)
            @test JL.get_binding(ctx3, binding).kind === kind
        end
    end

    function relaxed_texts(text::AbstractString)
        (; relaxed_ranges) = JETLSCore.jl_lower_macro_removed_for_scope_resolution(
            lowering_module, Base.get_world_counter(), jlparse(text; rule=:statement))
        return sort!([text[range] for range in relaxed_ranges])
    end

    @test isempty(relaxed_texts("@inline f(x) = x"))

    # Replacing `'*'` with `nothing` leaves `->` without valid arguments, which is relaxed
    # next, so `italic` stays a global method definition
    let text = """
        @trigger '*' ->
        function italic(stream)
            stream
        end"""
        @test relaxed_texts(text) == [text[sizeof("@trigger ")+1:end], "*"]
    end

    # The innermost node on the path to the error is relaxed
    @test relaxed_texts("""
        function f(x, y)
            @match x begin
                Some(a) => a
                _ => y
            end
        end""") == ["_"]

    @test relaxed_texts("""
        @match x begin
            (a, _) => a
        end""") == ["_"]

    # Relaxing the innermost node keeps the enclosing definitions and scopes
    function binding_kinds(text::AbstractString, name::AbstractString)
        (; ctx3) = JETLSCore.jl_lower_macro_removed_for_scope_resolution(
            lowering_module, Base.get_world_counter(), jlparse(text; rule=:statement))
        return Set(binfo.kind for binfo in ctx3.bindings.info
            if !binfo.is_internal && binfo.name == name)
    end
    let text = "@with_kw struct A; x::Int = 1; y = 2; A(x) = new(x, 2); end"
        @test isempty(binding_kinds(text, "y"))
        @test binding_kinds(text, "x") == Set((:argument,))
    end
    @test binding_kinds("@custom let x = 1; _ end", "x") == Set((:local,))
    @test binding_kinds("@custom map(x -> _ + x, xs)", "x") == Set((:argument,))
    @test binding_kinds("@kernel function f(A, @Const(B)); A[1] = B[1]; end", "B") ==
        Set((:argument,))
    @test binding_kinds("function f(m, x); @constraint(m, [i=1:3], x[i] <= 1); end", "i") ==
        Set((:local,))

    # Relaxing keeps names that are not references from being resolved as references
    @test isempty(binding_kinds("@chain data model(; key=_)", "key"))
    @test isempty(binding_kinds("@transform(df, :z = 1)", "z"))

    # A macrocall kept by `remove_macrocalls` is relaxed before the nodes within it, since
    # its expansion may fail on relaxed arguments
    let text = "@custom Base.@kwdef struct A; x::Int = _; end"
        @test relaxed_texts(text) == [" x::Int = _", text[sizeof("@custom ")+1:end], "_"]
    end

    # Nodes are relaxed for all errors at once, so the number of retries does not grow with
    # the number of branches of the same shape
    let text = "@match x begin\n" * join(("    (a$i, _) => a$i" for i = 1:20), '\n') * "\nend"
        lower(max_relaxation_rounds) = JETLSCore.jl_lower_macro_removed_for_scope_resolution(
            lowering_module, Base.get_world_counter(), jlparse(text; rule=:statement);
            max_relaxation_rounds)
        @test length(lower(1).relaxed_ranges) == 20
        @test_throws JL.LoweringError lower(0)
    end

    # Errors outside of removed macrocalls, including those in the arguments of `@static` and
    # the `@atomic` macros, are not recovered
    @test_throws JL.LoweringError relaxed_texts("@static if true; _; end")
    @test relaxed_texts("@custom @static if true; _; end") == ["_"]
    @test_throws JL.LoweringError relaxed_texts("@atomic x.f += _")
    @test_throws JL.LoweringError relaxed_texts("""
        function f(x)
            @inline _ + x
        end""")
    @test_throws JL.LoweringError relaxed_texts("""
        function f(x)
            @match x begin
                _ => x
            end
            return _
        end""")
end

@testset "macro definition bindings" begin
    @testset "cursor selection" begin
        @test with_target_binding("""
            macro │fo│o│(│x│)
                │x│
            end
            """) do i, (; ctx3, binding)
            binfo = JL.get_binding(ctx3, binding)
            @test binfo.name == (i <= 3 ? "@foo" : "x")
            @test binfo.kind === (i <= 3 ? :global : :argument)
            @test binfo.mod === (i <= 3 ? lowering_module : nothing)
            @test JS.sourcetext(binding) == (i <= 3 ? "foo" : "x")
            return true
        end == 7

        for (code, name, source) in (
                ("macro │fo│o│ end", "@foo", "foo"),
                ("macro var\"│with │space│\"(x) x end", "@with space", "with space"),
                ("macro var\"│@fo│o│\" end", "@@foo", "@foo"),
                ("macro var\"│foo\\\"│bar│\"(x) x end", "@foo\"bar", "foo\\\"bar"),
                ("if true\nmacro │fo│o│(x) x end\nend", "@foo", "foo"),
                ("\"Docstring\"\nmacro │fo│o│(x) x end", "@foo", "foo"),
                ("macro │_│(x) x end", "@_", "_"),
            )
            @test with_target_binding(code) do _, (; ctx3, binding)
                binfo = JL.get_binding(ctx3, binding)
                @test binfo.name == name
                @test binfo.kind === :global
                @test binfo.mod === lowering_module
                @test JS.sourcetext(binding) == source
                return true
            end == count(==('│'), code)
        end

        for code in ("macro │", "macro │()│ end")
            @test with_target_binding(code) do _, result
                @test result === nothing
                return true
            end == count(==('│'), code)
        end

        @test with_target_binding("macro │B│.info(x) x end") do _, (; ctx3, binding)
            binfo = JL.get_binding(ctx3, binding)
            @test binfo.name == "B"
            @test binfo.kind === :global
            @test binfo.mod === lowering_module
            return true
        end == 2
    end
end

module macro_first_module
foo() = 1
macro use_foo()
    return :(foo())
end
end

@testset "global mentioned first by a same-module macro" begin
    # Lower with the macrocall kept, so the macro expansion creates the shared
    # `foo` binding; the user-written mention must still be selectable.
    clean_code, positions = JETLSCore.get_text_and_positions("""
        function f()
            @use_foo()
            │fo│o│()
        end
        """)
    st0 = jlparse(clean_code; rule=:statement)
    world = Base.get_world_counter()
    (; ctx3, st3) = JETLSCore.jl_lower_for_scope_resolution(macro_first_module, world, st0)
    for pos in positions
        offset = JETLSCore.xy_to_offset(clean_code, pos, @__FILE__)
        binding = JETLSCore._select_target_binding(ctx3, st3, offset)
        @test binding !== nothing
        binding === nothing && continue
        @test JS.sourcetext(binding) == "foo"
        @test JL.get_binding(ctx3, binding).kind === :global
    end
end

function with_target_binding_definitions(f, text::AbstractString; kwargs...)
    clean_code, positions = JETLSCore.get_text_and_positions(text; kwargs...)
    st0_top = jlparse(clean_code)
    cnt = 0
    for (i, pos) in enumerate(positions)
        offset = JETLSCore.xy_to_offset(clean_code, pos, @__FILE__)
        res = JETLSCore.select_target_binding(st0_top, offset, lowering_module, Base.get_world_counter())
        if res !== nothing
            (; ctx3, st3, binding) = res
            defs = JETLSCore.lookup_binding_definitions(st3, JL.get_binding(ctx3, binding))
            res = isempty(defs) ? nothing : (binding, defs)
        end
        cnt += f(i, res)
    end
    return cnt
end

@testset "`lookup_binding_definitions`" begin
    @test with_target_binding_definitions("""
        function mapfunc(xs)
            Any[Core.Const(x│)
                for x in xs]
        end
    """) do _, res
        @test !isnothing(res)
        binding, defs = res
        @test JS.source_line(BS.sourceref(binding)) == 2
        @test length(defs) == 1
        @test JS.source_line(BS.sourceref(only(defs))) == 3
        return true
    end == 1

    @testset "simple" begin
        @test with_target_binding_definitions("""
            function func(x)
                y = x│ + 1
                return y│
            end
        """) do i, res
            if i == 1 # x│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 2
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 1
                return true
            elseif i == 2 # y│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 3
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 2
                return true
            end
        end == 2
    end

    @testset "parameter shadowing" begin
        @test with_target_binding_definitions("""
            function redef(x)
                x = 1
                y = x│ + 1
                return y│
            end
        """) do i, res
            if i == 1 # x│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 3
                @test length(defs) == 2 # Both parameter x and local x = 1
                # The definitions should include both x = 1 on line 2 and the parameter x on line 1
                @test any(d -> JS.source_line(BS.sourceref(d)) == 1, defs) # parameter
                @test any(d -> JS.source_line(BS.sourceref(d)) == 2, defs) # local assignment
                return true
            elseif i == 2 # y│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 4
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 3
                return true
            end
        end == 2
    end

    @testset "function self-reference" begin
        @test with_target_binding_definitions("""
            function rec(x)
                return rec│(x + 1)
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 2
            @test length(defs) >= 1
            @test any(defs) do def
                JS.source_line(BS.sourceref(def)) == 1
            end
            return true
        end == 1
    end

    @testset "static parameter" begin
        @test with_target_binding_definitions("""
            function func(::TTT) where TTT<:Integer
                return TTT│
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 2
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 1
            return true
        end == 1
    end

    @testset "closure captures" begin
        @test with_target_binding_definitions("""
            function closure()
                x = 1
                function inner(y)
                    return x│ + y│
                end
                return inner
            end
        """) do i, res
            if i == 1 # x│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 4
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 2
                return true
            elseif i == 2 # y│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 4
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 3
                return true
            end
        end == 2
    end

    @testset "let binding" begin
        @test with_target_binding_definitions("""
            function let_binding()
                let x = 1
                    y = x│ + 1
                    return y│
                end
            end
        """) do i, res
            if i == 1 # x│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 3
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 2
                return true
            elseif i == 2 # y│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 4
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 3
                return true
            end
        end == 2
    end

    @testset "for loop variable" begin
        @test with_target_binding_definitions("""
            function loop_var(n)
                for i in 1:n
                    println(i│)
                end
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 3
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 2
            return true
        end == 1
    end

    @testset "comprehension variable" begin
        @test with_target_binding_definitions("""
            let
                v = [│xxx^2 for xxx in 1:5]
                return v
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 2
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 2
            return true
        end == 1
    end

    @testset "destructuring assignment" begin
        @test with_target_binding_definitions("""
            function destructuring()
                (a, b) = (1, 2)
                return a│ + b│
            end
        """) do i, res
            if i == 1 # a│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 3
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 2
                return true
            elseif i == 2 # b│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 3
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 2
                return true
            end
        end == 2
    end

    @testset "conditional binding" begin
        @test with_target_binding_definitions("""
            function if_branch(x)
                if x > 0
                    y = x
                end
                return y│
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 5
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 3
            return true
        end == 1
    end

    @testset "try-catch variable" begin
        @test with_target_binding_definitions("""
            function try_catch()
                try
                    error("boom")
                catch err
                    return err│
                end
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 5
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 4
            return true
        end == 1
    end

    @testset "do block parameter" begin
        @test with_target_binding_definitions("""
            function do_block()
                map(1:3) do t
                    t│ + 1
                end
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 3
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 2
            return true
        end == 1
    end

    @testset "lambda parameter" begin
        @test with_target_binding_definitions("""
            sq = x -> x│ ^ 2
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 1
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 1
            return true
        end == 1
    end

    @testset "nested let scopes" begin
        @test with_target_binding_definitions("""
            function nested_let()
                let x = 1
                    let x = 2
                        return x│
                    end
                end
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 4
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 3
            return true
        end == 1
    end

    @testset "for loop shadowing" begin
        @test with_target_binding_definitions("""
            function loop_shadow()
                x = 0
                for x = 1:3
                    println(x│)
                end
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 4
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 3
            return true
        end == 1
    end

    @testset "closure recapture" begin
        @test with_target_binding_definitions("""
            function recapture()
                x = 1
                f = () -> x│ + 1
                x = 2
                return f()
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 3
            @test length(defs) == 2
            @test any(def -> JS.source_line(BS.sourceref(def)) == 2, defs)
            @test any(def -> JS.source_line(BS.sourceref(def)) == 4, defs)
            return true
        end == 1
    end

    @testset "keyword arguments" begin
        @test with_target_binding_definitions("""
            function keyword_args(; a = 1, b = 2)
                a│ + b│
            end
        """) do i, res
            if i == 1 # a│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 2
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 1
                return true
            elseif i == 2 # b│
                @test !isnothing(res)
                binding, defs = res
                @test JS.source_line(BS.sourceref(binding)) == 2
                @test length(defs) == 1
                @test JS.source_line(BS.sourceref(only(defs))) == 1
                return true
            end
        end == 2
    end

    @testset "inner function parameter shadowing" begin
        @test with_target_binding_definitions("""
            function outer()
                x = 1
                function inner(x)
                    return x│ + 1
                end
                return inner
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 4
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 3
            return true
        end == 1
    end

    @testset "non-linear control flow" begin
        @test with_target_binding_definitions("""
            function not_linear()
                finish = false
                @label l1
                (!finish) && @goto l2
                return x│
                @label l2
                x = 1
                finish = true
                @goto l1
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 5
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 7
            return true
        end == 1
    end

    @testset "undefined variable" begin
        @test with_target_binding_definitions("""
            function undefined_var()
                return x│
            end
        """) do _, res
            @test isnothing(res)
            return true
        end == 1
    end

    # aviatesk/JETLS.jl#1052
    @testset "cmd literal interpolation" begin
        @test with_target_binding_definitions("""
            function f(x)
                `echo \$│x│ --flag=\$(│x│)`
            end
        """) do _, res
            @test !isnothing(res)
            binding, defs = res
            @test JS.source_line(BS.sourceref(binding)) == 2
            @test length(defs) == 1
            @test JS.source_line(BS.sourceref(only(defs))) == 1
            return true
        end == 4
    end

    # The name of the macro that a literal is parsed to is not written in the source
    @testset "synthesized macro name" begin
        @test with_target_binding("""
            function f(x)
                `ec│ho \$x --flag│=\$(x)`
                return 1701411834604692317316873037158841057│28
            end
        """) do _, res
            @test isnothing(res)
            return true
        end == 3
    end
end

end # module test_binding
