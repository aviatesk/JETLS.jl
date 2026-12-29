module test_rename

using Test
using JETLSCore
using JETLSCore.LSP

include("setup.jl")
include("jsjl-utils.jl")

function rename_testcase(
        code::AbstractString, n::Int;
        # Use a unique filename per call so that the various server caches
        # (file cache, binding-occurrences cache, analysis info) keyed by URI
        # stay isolated between tests — otherwise successive tests sharing a
        # URI can hit stale cache entries when byte ranges of top-level
        # statements happen to coincide.
        filename::AbstractString = joinpath(@__DIR__, "testfile_$(gensym(:rename_testcase)).jl"),
        server::Union{JETLSCore.Server,Nothing} = nothing,
        context_module::Union{Module,Nothing} = nothing,
    )
    clean_code, positions = JETLSCore.get_text_and_positions(code)
    @assert length(positions) == n
    fi = JETLSCore.FileInfo(#=version=#0, clean_code, filename; cache_tree0 = true)
    @assert issorted(positions; by = x -> JETLSCore.xy_to_offset(fi, x))
    furi = filename2uri(filename)
    # Register the file with the provided server so that
    # `get_file_info`/`collect_global_rename_edits!` can actually find it —
    # otherwise global rename silently returns an empty `changes` dict.
    if server !== nothing
        JETLSCore.store!(server.state.file_cache) do cache
            Base.PersistentDict(cache, furi => fi), nothing
        end
        # Tie the file URI to a dedicated module so that `get_context_info`
        # (and downstream occurrence resolution) agrees with whatever module
        # the caller passes to `global_binding_rename`. Without this the file
        # falls back to `FallbackAnalysisContext`, causing a module mismatch that makes
        # `find_global_binding_occurrences!` miss every occurrence.
        if context_module !== nothing
            JETLSCore.cache_out_of_scope!(
                server.state.analysis_manager, furi, JETLSCore.OutOfScope(context_module))
        end
    end
    return fi, positions, furi
end

module test_import_rename_context end

module code_reflection_context
using InteractiveUtils: @code_typed
end

function binding_rename_testcase(code::AbstractString, n::Int; kwargs...)
    fi, positions, furi = rename_testcase(code, n; kwargs...)
    world = Base.get_world_counter()
    return (; fi, positions, furi, world)
end

function local_rename_preparation_testcase(
        state::JETLSCore.ServerState, code::AbstractString, n::Int,
        context_module::Module
    )
    (; fi, positions, furi, world) = binding_rename_testcase(code, n)
    function prepare(pos::Position)
        result = JETLSCore.prepare_local_binding_rename(
            state, furi, fi, pos, context_module, world)
        JETLSCore.check_syntax_tree0(fi)
        return result
    end
    return (; positions, prepare)
end

function global_rename_preparation_testcase(
        state::JETLSCore.ServerState, code::AbstractString, n::Int,
        context_module::Module
    )
    (; fi, positions, furi, world) = binding_rename_testcase(code, n)
    function prepare(pos::Position)
        result = JETLSCore.prepare_global_binding_rename(
            state, furi, fi, pos, context_module, world)
        JETLSCore.check_syntax_tree0(fi)
        return result
    end
    return (; positions, prepare)
end

function local_rename_testcase(
        server::JETLSCore.Server, code::AbstractString, n::Int,
        context_module::Module
    )
    (; fi, positions, furi, world) = binding_rename_testcase(code, n)
    function rename_binding(pos::Position, new_name::String)
        result = JETLSCore.get_local_binding_rename(
            server, furi, fi, pos, context_module, world, new_name)
        JETLSCore.check_syntax_tree0(fi)
        return result
    end
    return (; fi, positions, furi, rename_binding)
end

function global_rename_testcase(
        server::JETLSCore.Server, code::AbstractString, n::Int,
        context_module::Module; register_file::Bool = false
    )
    testcase = if register_file
        binding_rename_testcase(code, n; server, context_module)
    else
        binding_rename_testcase(code, n)
    end
    (; fi, positions, furi, world) = testcase
    function rename_binding(pos::Position, new_name::String)
        result = JETLSCore.get_global_binding_rename(
            server, furi, fi, pos, context_module, world, new_name)
        JETLSCore.check_syntax_tree0(fi)
        return result
    end
    return (; fi, positions, furi, rename_binding)
end

# The text of `fi` with the `edits` applied
function apply_edits(fi::JETLSCore.FileInfo, edits::Vector{TextEdit})
    text = codeunits(JETLSCore.document_text(fi))
    for edit in sort(edits; by = edit -> JETLSCore.xy_to_offset(fi, edit.range.start), rev = true)
        first = JETLSCore.xy_to_offset(fi, edit.range.start)
        last = JETLSCore.xy_to_offset(fi, edit.range.var"end")
        text = [text[1:first-1]; codeunits(edit.newText); text[last:end]]
    end
    return String(text)
end

@testset "local_binding_rename_preparation" begin
    state = JETLSCore.ServerState()
    let code = """
        function func(│xx│x│, yyy)
            │pri│ntln│(│xx│x│, yyy)
        end
        """
        (; positions, prepare) = local_rename_preparation_testcase(state, code, 9, @__MODULE__)
        for (i, pos) in enumerate(positions)
            if i in (4,5,6) # println
                rename_prep = prepare(pos)
                @test isnothing(rename_prep)
            else
                rename_prep = prepare(pos)
                @test !isnothing(rename_prep)
                @test rename_prep.placeholder == "xxx"
            end
        end
    end

    let code = """
        func(xxx) = println(xxx, 4│2)
        """
        (; positions, prepare) = local_rename_preparation_testcase(state, code, 1, @__MODULE__)
        rename_prep = prepare(only(positions))
        @test isnothing(rename_prep)
    end

    @testset "static parameter rename prepare" begin
        code = """
        func(::│TTT│) where │TTT│<:Integer = zero(│TTT│)
        """
        (; positions, prepare) = local_rename_preparation_testcase(state, code, 6, @__MODULE__)
        for pos in positions
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "TTT"
        end
    end

    @testset "rename prepare with docstring" begin
        code = """
        \"\"\"Docstring\"\"\"
        function func(│xxx│, yyy)
            println(│xxx│, yyy)
        end
        """
        (; positions, prepare) = local_rename_preparation_testcase(state, code, 4, @__MODULE__)
        for pos in positions
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "xxx"
        end
    end

    @testset "rename prepare with macrocall" begin
        code = """
        func(│xxx│) = @something rand((│xxx│, nothing)) return nothing
        """
        (; positions, prepare) = local_rename_preparation_testcase(state, code, 4, @__MODULE__)
        for pos in positions
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "xxx"
        end
    end
end

@testset "local_binding_rename" begin
    server = JETLSCore.Server()
    let code = """
        function func(│xx│x│, yyy)
            │pri│ntln│(│xx│x│, yyy)
        end
        """
        (; positions, furi, rename_binding) = local_rename_testcase(server, code, 9, @__MODULE__)
        for (i, pos) in enumerate(positions)
            if i in (4,5,6) # println, should never be called if client supports rename prepare
                rename = rename_binding(pos, "zzz")
                @test isnothing(rename)
            else
                (; result, error) = rename_binding(pos, "zzz")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 2
                    @test count(edits) do edit
                        edit.newText == "zzz" &&
                        edit.range == Range(; start=positions[1], var"end"=positions[3])
                    end == 1
                    @test count(edits) do edit
                        edit.newText == "zzz" &&
                        edit.range == Range(; start=positions[7], var"end"=positions[9])
                    end == 1
                end
            end
        end
    end

    # Guard against invalid variable names
    let code = "func(xx│x, yyy) = println(xxx, yyy)"
        (; positions, rename_binding) = local_rename_testcase(server, code, 1, @__MODULE__)
        let
            (; result, error) = rename_binding(only(positions), "zzz zzz")
            @test isnothing(result) && error isa ResponseError
        end
        let
            (; result, error) = rename_binding(only(positions), "42zzz")
            @test isnothing(result) && error isa ResponseError
        end
        let
            (; result, error) = rename_binding(only(positions), "'zzz'")
            @test isnothing(result) && error isa ResponseError
        end
    end

    # Allow renaming on var"names"
    let code = """func(var"│xxx│") = println(var"│xxx│")"""
        (; positions, furi, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
        for pos in positions
            (; result, error) = rename_binding(pos, "zzz zzz")
            @test result isa WorkspaceEdit && isnothing(error)
            for (uri, edits) in result.changes
                @test furi == uri
                @test length(edits) == 2
                @test count(edits) do edit
                    edit.newText == "zzz zzz" &&
                    edit.range == Range(; start=positions[1], var"end"=positions[2])
                end == 1
                @test count(edits) do edit
                    edit.newText == "zzz zzz" &&
                    edit.range == Range(; start=positions[3], var"end"=positions[4])
                end == 1
            end
        end
    end

    # names written without `var"..."` get it when the new name needs it
    let code = """
        function func()
            var"│x" = 1
            return x + 1
        end
        """
        (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 1, @__MODULE__)
        (; result, error) = rename_binding(only(positions), "new x")
        @test result isa WorkspaceEdit && isnothing(error)
        @test apply_edits(fi, result.changes[furi]) == """
            function func()
                var"new x" = 1
                return var"new x" + 1
            end
            """
    end

    # but operators don't, so that infix calls keep working
    let code = """
        let
            var"│⊗"(a, b) = a
            1 ⊗ 2
        end
        """
        (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 1, @__MODULE__)
        (; result, error) = rename_binding(only(positions), "⊕")
        @test result isa WorkspaceEdit && isnothing(error)
        @test apply_edits(fi, result.changes[furi]) == """
            let
                var"⊕"(a, b) = a
                1 ⊕ 2
            end
            """
    end

    # an operator replacing an identifier gets `var"..."` to be usable as an operand
    let code = """
        let
            var"│x" = 2
            x + 1
        end
        """
        (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 1, @__MODULE__)
        (; result, error) = rename_binding(only(positions), "⊕")
        @test result isa WorkspaceEdit && isnothing(error)
        @test apply_edits(fi, result.changes[furi]) == """
            let
                var"⊕" = 2
                var"⊕" + 1
            end
            """
    end

    # the name of an option of `@code_typed` doesn't refer to the local variable
    let code = """
        function show_ir(f, x)
            │optimize = should_optimize()
            return @code_typed optimize=optimize f(x)
        end
        """
        (; fi, positions, furi, rename_binding) =
            local_rename_testcase(server, code, 1, code_reflection_context)
        (; result, error) = rename_binding(only(positions), "opt")
        @test result isa WorkspaceEdit && isnothing(error)
        @test apply_edits(fi, result.changes[furi]) == """
            function show_ir(f, x)
                opt = should_optimize()
                return @code_typed optimize=opt f(x)
            end
            """
    end

    @testset "static parameter rename" begin
        let code = """
            func(::│TTT│) where │TTT│<:Integer = zero(│TTT│)
            """
            (; positions, furi, rename_binding) = local_rename_testcase(server, code, 6, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "SSS")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 3
                    @test count(edits) do edit
                        edit.newText == "SSS" &&
                        edit.range == Range(; start=positions[1], var"end"=positions[2])
                    end == 1
                    @test count(edits) do edit
                        edit.newText == "SSS" &&
                        edit.range == Range(; start=positions[3], var"end"=positions[4])
                    end == 1
                    @test count(edits) do edit
                        edit.newText == "SSS" &&
                        edit.range == Range(; start=positions[5], var"end"=positions[6])
                    end == 1
                end
            end
        end
    end

    @testset "rename with docstring" begin
        code = """
        \"\"\"Docstring\"\"\"
        function func(│xxx│, yyy)
            println(│xxx│, yyy)
        end
        """
        (; positions, furi, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
        for pos in positions
            (; result, error) = rename_binding(pos, "zzz")
            @test result isa WorkspaceEdit && isnothing(error)
            for (uri, edits) in result.changes
                @test furi == uri
                @test length(edits) == 2
                @test count(edits) do edit
                    edit.newText == "zzz" &&
                    edit.range == Range(; start=positions[1], var"end"=positions[2])
                end == 1
                @test count(edits) do edit
                    edit.newText == "zzz" &&
                    edit.range == Range(; start=positions[3], var"end"=positions[4])
                end == 1
            end
        end
    end

    @testset "rename with macrocall" begin
        code = """
        func(│xxx│) = @something rand((│xxx│, nothing)) return nothing
        """
        (; positions, furi, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
        for pos in positions
            (; result, error) = rename_binding(pos, "yyy")
            @test result isa WorkspaceEdit && isnothing(error)
            for (uri, edits) in result.changes
                @test furi == uri
                @test length(edits) == 2
                @test count(edits) do edit
                    edit.newText == "yyy" &&
                    edit.range == Range(; start=positions[1], var"end"=positions[2])
                end == 1
                @test count(edits) do edit
                    edit.newText == "yyy" &&
                    edit.range == Range(; start=positions[3], var"end"=positions[4])
                end == 1
            end
        end
    end

    @testset "rename with macrocall and quoted code" begin
        for (code, n) in (
                """
                func(│xxx│) = :(@views g(\$│xxx│))
                """ => 4,
                """
                func(│xxx│) = :(@mymacro(g) do
                    \$│xxx│
                end)
                """ => 4,
                """
                func(│xxx│) = @static true ? :(g(\$│xxx│)) : nothing
                """ => 4,
                """
                for │xxx│ in (:a, :b)
                    @eval Base.@constprop :none \$│xxx│(x) = x
                end
                """ => 4,
                """
                @static if true
                    for │xxx│ in (:a, :b)
                        @eval \$│xxx│(x) = x
                    end
                end
                """ => 4,
                # an interpolation into a quote nested in another refers to the quoted code
                """
                @eval func(\$a, \$b, │xxx│) = :(g(\$│xxx│))
                """ => 4,
                """
                @eval macro \$name(│xxx│)
                    return :(g(\$(esc(│xxx│))))
                end
                """ => 4,
                """
                macro m(name)
                    return :(\$name(│xxx│) = :(g(\$│xxx│)))
                end
                """ => 4,
            )
            (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, n, @__MODULE__)
            renamed = replace(JETLSCore.document_text(fi), "xxx" => "yyy")
            for pos in positions
                (; result, error) = rename_binding(pos, "yyy")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test apply_edits(fi, edits) == renamed
                end
            end
        end
    end

    # aviatesk/JETLS.jl#1052
    @testset "rename with cmd literal or lazy string" begin
        for (code, n) in (
                """
                func(│xxx│) = `echo \$│xxx│ --flag=\$(│xxx│)`
                """ => 6,
                # a cmd literal nested in a dedented one
                """
                func(│xxx│) = ```
                    echo \$(read(`git log \\
                        --format=\$│xxx│`, String))
                    ```
                """ => 4,
                # a cmd literal in the arguments of a macro call in an interpolation
                """
                func(│xxx│) = ```
                    echo \$(read(@static(Sys.isunix() ?
                        `git log \\
                            --format=\$│xxx│` : `cmd /c echo fallback`), String))
                    ```
                """ => 4,
                # a lazy string dedented by less than the indentation of its last line
                """
                func(│xxx│) = lazy\"\"\"value:
                    \$│xxx│\"\"\"
                """ => 4,
                # a lazy string nested in another with escaped quotes
                """
                func(│xxx│) = lazy"value: \$(lazy\\"nested \$│xxx│\\")"
                """ => 4,
            )
            (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, n, @__MODULE__)
            renamed = replace(JETLSCore.document_text(fi), "xxx" => "yyy")
            for pos in positions
                (; result, error) = rename_binding(pos, "yyy")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test apply_edits(fi, edits) == renamed
                end
            end
        end
    end

    @testset "rename across @static branches" begin
        # A use in a `@static` branch not selected for the current platform must be
        # renamed too — otherwise the rename leaves that branch referring to the old name,
        # breaking the code on the platform where the branch is taken.
        code = """
        function func()
            │xx│x│ = 1
            @static if Sys.iswindows()
                println(│xx│x│)
            else
                println(│xx│x│)
            end
        end
        """
        (; positions, furi, rename_binding) = local_rename_testcase(server, code, 9, @__MODULE__)
        for pos in positions
            (; result, error) = rename_binding(pos, "yyy")
            @test result isa WorkspaceEdit && isnothing(error)
            for (uri, edits) in result.changes
                @test furi == uri
                @test length(edits) == 3
                @test count(edits) do edit
                    edit.newText == "yyy" &&
                    edit.range == Range(; start=positions[1], var"end"=positions[3])
                end == 1
                @test count(edits) do edit
                    edit.newText == "yyy" &&
                    edit.range == Range(; start=positions[4], var"end"=positions[6])
                end == 1
                @test count(edits) do edit
                    edit.newText == "yyy" &&
                    edit.range == Range(; start=positions[7], var"end"=positions[9])
                end == 1
            end
        end
    end

    @testset "@generated function rename" begin
        let code = """
            @generated function foo(│x│)
                return :(copy(│x│) + │x│)
            end
            """
            (; positions, furi, rename_binding) = local_rename_testcase(server, code, 6, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 3
                    @test all(edit -> edit.newText == "y", edits)
                end
            end
        end

        # Quote-local bindings shadow the generated argument.
        let code = """
            @generated function foo(│x│)
                return :(let │x│ = 1
                    │x│
                end)
            end
            """
            (; positions, rename_binding) = local_rename_testcase(server, code, 6, @__MODULE__)
            let rename_result = rename_binding(positions[1], "arg")
                @test rename_result !== nothing
                (; result, error) = rename_result
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 1
            end
            let rename_result = rename_binding(positions[3], "local_x")
                @test rename_result !== nothing
                (; result, error) = rename_result
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 2
            end
        end

        # Static parameter merging
        let code = """
            @generated function foo(x::│T│) where {│T│}
                return :(zero(│T│))
            end
            """
            (; positions, furi, rename_binding) = local_rename_testcase(server, code, 6, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "S")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 3
                    @test all(edit -> edit.newText == "S", edits)
                end
            end
        end

        # aviatesk/JETLS.jl#722: a `@generated` function nested inside a
        # `struct` body must still attribute its argument's inert uses.
        let code = """
            struct Test722
                x::Int
                @generated function Test722(│x│)
                    return Expr(:new, :(Test722), :│x│)
                end
            end
            """
            (; positions, furi, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 2
                    @test all(edit -> edit.newText == "y", edits)
                end
            end
        end

        # The generated branch of an optionally generated function is a generator body.
        let code = """
            function foo(│x│)
                if @generated
                    return :(│x│ + 1)
                else
                    return │x│ + 1
                end
            end
            """
            (; positions, furi, rename_binding) = local_rename_testcase(server, code, 6, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 3
                    @test all(edit -> edit.newText == "y", edits)
                end
            end
        end

        # Default values in the signature are not part of the generator body.
        let code = """
            @generated function foo(│x│, sym=:x)
                return :(│x│, sym)
            end
            """
            (; positions, furi, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 2
                    @test all(edit -> edit.newText == "y", edits)
                end
            end
        end
    end

    @testset "ordinary quote-local rename" begin
        code = """
        f() = :(let │x│ = 1
            │x│
        end)
        """
        (; positions, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
        for pos in positions
            rename_result = rename_binding(pos, "y")
            @test rename_result !== nothing &&
                rename_result.result isa WorkspaceEdit &&
                length(only(rename_result.result.changes).second) == 2
        end
    end

    @testset "named tuple and keyword argument shorthands" begin
        # the shorthands keep the names of the fields and keyword arguments
        let code = """
            function func(│x, z)
                nt = (; │x, z)
                return nt.x, (z = 1, x), g(1; x, k = 2), g.(; x), (; x = x), (; x.a)
            end
            """
            (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 2, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test result isa WorkspaceEdit && isnothing(error)
                @test apply_edits(fi, result.changes[furi]) == """
                    function func(y, z)
                        nt = (; x = y, z)
                        return nt.x, (z = 1, x = y), g(1; x = y, k = 2), g.(; x = y), (; x = y), (; y.a)
                    end
                    """
            end
        end

        let code = """
            function func(start, var"│end")
                return Range(; start, var"end")
            end
            """
            (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 1, @__MODULE__)
            (; result, error) = rename_binding(only(positions), "stop")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                function func(start, var"stop")
                    return Range(; start, var"end" = var"stop")
                end
                """
        end
    end

    @testset "property destructuring" begin
        for code in ("""
                function func(nt)
                    (; │x::Int, z) = nt
                    return │x, z
                end
                """, """
                function func(rows)
                    for (; │x) in rows
                        println(│x)
                    end
                end
                """, """
                function func((; │x))
                    return │x
                end
                """)
            (; positions, rename_binding) = local_rename_testcase(server, code, 2, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test isnothing(result)
                @test error isa ResponseError && occursin("property destructuring", error.message)
            end
        end
    end

    @testset "keyword arguments" begin
        for code in ("""
                function func(n; │weight::Int = 1)
                    n == 0 && return 0
                    return weight * n + func(n - 1; │weight)
                end
                """, """
                function func(; │x::T) where {T}
                    return │x
                end
                """, """
                func = (; │x) -> │x
                """, """
                func = (value; │x = 1) -> value * │x
                """, """
                func(; @nospecialize(│x)) = │x
                """)
            (; positions, rename_binding) = local_rename_testcase(server, code, 2, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "y")
                @test isnothing(result)
                @test error isa ResponseError && occursin("keyword argument", error.message)
            end
        end

        let code = """
            function func(x; │kws...)
                return g(; x, │kws...)
            end
            """
            (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 2, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "opts")
                @test result isa WorkspaceEdit && isnothing(error)
                @test apply_edits(fi, result.changes[furi]) == """
                    function func(x; opts...)
                        return g(; x, opts...)
                    end
                    """
            end
        end

        let code = """
            func = (│value; x = 1) -> │value * x
            """
            (; fi, positions, furi, rename_binding) = local_rename_testcase(server, code, 2, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "v")
                @test result isa WorkspaceEdit && isnothing(error)
                @test apply_edits(fi, result.changes[furi]) == """
                    func = (v; x = 1) -> v * x
                    """
            end
        end
    end
end

@testset "global_binding_rename_preparation" begin
    state = JETLSCore.ServerState()
    let code = """
        │foo│() = 42
        │bar│ = │foo│()
        │println│(│bar│)
        """
        (; positions, prepare) = global_rename_preparation_testcase(state, code, 10, @__MODULE__)
        for pos in positions[1:2]
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "foo"
        end
        for pos in positions[3:4]
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "bar"
        end
        for pos in positions[5:6]
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "foo"
        end
        for pos in positions[7:8]
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "println"
        end
        for pos in positions[9:10]
            rename_prep = prepare(pos)
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "bar"
        end
    end

    # Non-binding position should be rejected
    let code = "func(xxx) = println(xxx, 4│2)"
        (; positions, prepare) = global_rename_preparation_testcase(state, code, 1, @__MODULE__)
        rename_prep = prepare(only(positions))
        @test isnothing(rename_prep)
    end

    @testset "ordinary unanchored quote" begin
        let code = "f() = :(use(│x│))"
            (; positions, prepare) = global_rename_preparation_testcase(state, code, 2, @__MODULE__)
            for pos in positions
                rename_prep = prepare(pos)
                @test !isnothing(rename_prep) && rename_prep.placeholder == "x"
            end
        end

        # An atomic quoted identifier is Symbol data, not a global binding target.
        let code = "names = (:│sin│, :cos)"
            (; positions, prepare) = global_rename_preparation_testcase(state, code, 2, @__MODULE__)
            for pos in positions
                rename_prep = prepare(pos)
                @test isnothing(rename_prep)
            end
        end
    end

    @testset "macro rename prepare" begin
        # From definition site
        let code = """
            macro │mymacro│(ex)
                esc(ex)
            end
            @mymacro println("hello")
            """
            (; positions, prepare) = global_rename_preparation_testcase(state, code, 2, @__MODULE__)
            # Only test start position (end position selects implicit macro arg)
            rename_prep = prepare(positions[1])
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "mymacro"
        end

        # From macrocall site
        let code = """
            macro mymacro(ex)
                esc(ex)
            end
            │@my│macro println("hello")
            """
            (; positions, prepare) = global_rename_preparation_testcase(state, code, 2, @__MODULE__)
            for pos in positions
                rename_prep = prepare(pos)
                @test !isnothing(rename_prep)
                @test rename_prep.placeholder == "mymacro"
            end
        end

        # From `@var"..."` macrocall site, whose name is within the quotes
        let code = """
            macro var"my macro"(ex)
                esc(ex)
            end
            @var"│my macro│" println("hello")
            """
            (; positions, prepare) = global_rename_preparation_testcase(state, code, 2, @__MODULE__)
            rename_prep = prepare(positions[1])
            @test !isnothing(rename_prep)
            @test rename_prep.placeholder == "my macro"
            @test rename_prep.range == Range(; start=positions[1], var"end"=positions[2])
        end

        # The name of the macro that a literal is parsed to is not written in the source
        let code = """
            cmd = `ec│ho hello`
            int = 1701411834604692317316873037158841057│28
            """
            (; positions, prepare) = global_rename_preparation_testcase(state, code, 2, @__MODULE__)
            for pos in positions
                @test isnothing(prepare(pos))
            end
        end
    end
end

@testset "global_binding_rename" begin
    server = JETLSCore.Server()
    let code = """
        │foo│() = 42
        baz() = │foo│()
        │foo│(x) = x + 1
        """
        (; positions, furi, rename_binding) = global_rename_testcase(server, code, 6, @__MODULE__)
        for pos in positions
            (; result, error) = rename_binding(pos, "qux")
            @test result isa WorkspaceEdit && isnothing(error)
            for (uri, edits) in result.changes
                @test furi == uri
                @test length(edits) == 3
                @test all(edit -> edit.newText == "qux", edits)
            end
        end
    end

    @testset "macro rename" begin
        # All occurrences should be renamed to the identifier without `@`,
        # and `@` at call sites should be preserved.
        let code = """
            macro │mymacro(ex)
                esc(ex)
            end
            │@│mymacro println("hello")
            │@│mymacro println("world")
            """
            (; positions, furi, rename_binding) = global_rename_testcase(server, code, 5, @__MODULE__)
            # Test from definition position
            let pos = positions[1]
                (; result, error) = rename_binding(pos, "newmacro")
                @test result isa WorkspaceEdit && isnothing(error)
                for (uri, edits) in result.changes
                    @test furi == uri
                    @test length(edits) == 3
                    @test all(edit -> edit.newText == "newmacro", edits)
                    # Call site ranges should skip `@`
                    for edit in edits
                        if edit.range.start.line != positions[1].line
                            @test edit.range.start.character == positions[2].character + 1
                        end
                    end
                end
            end
            # Test from macrocall positions
            for pos in positions[2:5]
                (; result, error) = rename_binding(pos, "newmacro")
                @test result isa WorkspaceEdit && isnothing(error)
                for (_, edits) in result.changes
                    @test length(edits) == 3
                    @test all(edit -> edit.newText == "newmacro", edits)
                end
            end
        end

        # newName with `@` prefix should also work
        let code = """
            macro │mymacro(ex)
                esc(ex)
            end
            │@│mymacro println("hello")
            """
            (; positions, rename_binding) = global_rename_testcase(server, code, 3, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "@newmacro")
                @test result isa WorkspaceEdit && isnothing(error)
                for (_, edits) in result.changes
                    @test all(edit -> edit.newText == "newmacro", edits)
                end
            end
        end
    end

    @testset "var\"...\" rename" begin
        # `@var"..."` of a macro call is renamed within its quotes
        let code = """
            macro var"│old macro"() end
            @var"old macro"()
            """
            (; fi, positions, furi, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "new macro")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                macro var"new macro"() end
                @var"new macro"()
                """
        end

        # `var"@..."` referring to the function of a macro is renamed after its `@`
        let code = """
            macro var"│old macro"() end
            impl = var"@old macro"
            """
            (; fi, positions, furi, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "new macro")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                macro var"new macro"() end
                impl = var"@new macro"
                """
        end

        # names written without `var"..."` get it when the new name needs it
        let code = """
            macro var"│x"() end
            @x()
            var"y" = 1
            f() = y
            """
            (; fi, positions, furi, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "new x")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                macro var"new x"() end
                @var"new x"()
                var"y" = 1
                f() = y
                """
        end
        let code = """
            var"│y" = 1
            f() = y
            """
            (; fi, positions, furi, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "new y")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                var"new y" = 1
                f() = var"new y"
                """
        end

        # so does the alias inserted at an import
        let code = """
            using Base: sin
            var"│sin"(1)
            """
            (; fi, positions, furi, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "new sin")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                using Base: sin as var"new sin"
                var"new sin"(1)
                """
        end
    end

    @testset "qualified access rename" begin
        let code = """
            │foo│() = 42
            macro │mymacro│() end
            bar() = (test_rename.│foo│(), test_rename.│@│mymacro│())
            """
            (; positions, furi, rename_binding) = global_rename_testcase(
                server, code, 9, @__MODULE__; register_file=true)
            let (; result, error) = rename_binding(positions[1], "qux")
                @test result isa WorkspaceEdit && isnothing(error)
                @test Set(edit.range for edit in result.changes[furi]) == Set((
                    Range(; start=positions[1], var"end"=positions[2]),
                    Range(; start=positions[5], var"end"=positions[6])))
            end
            # `@` at the qualified call site is preserved
            let (; result, error) = rename_binding(positions[3], "newmacro")
                @test result isa WorkspaceEdit && isnothing(error)
                @test Set(edit.range for edit in result.changes[furi]) == Set((
                    Range(; start=positions[3], var"end"=positions[4]),
                    Range(; start=positions[8], var"end"=positions[9])))
            end
        end

        # qualified macro names spelled with MICRO SIGN (normalized to GREEK SMALL LETTER MU)
        # or `var"..."`
        let code = """
            macro │\u03bcmacro() end
            test_rename.@\u03bcmacro()
            test_rename.@\u00b5macro()
            test_rename.@var"\u03bcmacro"()
            """
            (; fi, positions, furi, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "newmacro")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                macro newmacro() end
                test_rename.@newmacro()
                test_rename.@newmacro()
                test_rename.@var"newmacro"()
                """
        end
    end

    @testset "import/using rename" begin
        # Renaming a bare imported name inserts ` as newname` at the import
        # site (preserving the source name) and replaces local uses.
        let code = """
            using Base: │foo│
            │foo│(1)
            bar() = │foo│()
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 6, test_import_rename_context; register_file=true)
            for pos in positions
                (; result, error) = rename_binding(pos, "qux")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 3
                @test count(e -> e.newText == "qux", edits) == 2
                @test count(e -> e.newText == " as qux", edits) == 1
                # The as-insertion is zero-width, right after the import identifier
                as_edit = only(filter(e -> e.newText == " as qux", edits))
                @test as_edit.range.start == as_edit.range.var"end"
                @test as_edit.range.start == positions[2]
            end
        end

        # Renaming an existing `as`-alias just renames the alias.
        let code = """
            using Base: foo as │myfoo│
            │myfoo│(1)
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 4, test_import_rename_context; register_file=true)
            for pos in positions
                (; result, error) = rename_binding(pos, "qux")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 2
                @test all(e -> e.newText == "qux", edits)
            end
        end

        # Renaming an alias back to its source name drops the ` as <alias>`.
        let code = """
            using Random: randcycle as │randcycle2│
            │randcycle2│(5)
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 4, test_import_rename_context; register_file=true)
            for pos in positions
                (; result, error) = rename_binding(pos, "randcycle")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 2
                @test count(e -> e.newText == "randcycle", edits) == 1
                @test count(e -> e.newText == "", edits) == 1
                # The deletion is at the end of `randcycle` inside the import,
                # spanning through the end of `randcycle2` (i.e. ` as randcycle2`)
                delete_edit = only(filter(e -> e.newText == "", edits))
                @test delete_edit.range.var"end" == positions[2]
            end
        end

        # `import M.name` supports `as`, so the same as-insertion is used.
        let code = """
            import Base.│sin│
            │sin│(1.0)
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 4, test_import_rename_context; register_file=true)
            for pos in positions
                (; result, error) = rename_binding(pos, "mysin")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 2
                @test count(e -> e.newText == "mysin", edits) == 1
                @test count(e -> e.newText == " as mysin", edits) == 1
            end
        end

        # `using M.name` cannot use `as` (invalid Julia syntax), so fall back
        # to a bare replacement of the module name.
        let code = """
            using Base.│Iterators│
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 2, test_import_rename_context; register_file=true)
            for pos in positions
                (; result, error) = rename_binding(pos, "MyIter")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.changes).second
                @test length(edits) == 1
                @test only(edits).newText == "MyIter"
            end
        end
    end

    @testset "export/public rename" begin
        # Renaming from a cursor inside `export`/`public` should rewrite every
        # occurrence, including the export statement itself.
        code = """
        │foo│() = 42
        export │foo│
        bar() = │foo│()
        """
        (; positions, rename_binding) = global_rename_testcase(
            server, code, 6, @__MODULE__)
        for pos in positions
            (; result, error) = rename_binding(pos, "qux")
            @test result isa WorkspaceEdit && isnothing(error)
            for (_, edits) in result.changes
                @test length(edits) == 3
                @test all(edit -> edit.newText == "qux", edits)
            end
        end
    end

    @testset "named tuple and keyword argument shorthands" begin
        code = """
        │score = 1
        summary = (; │score, n = 1)
        qualified = (; test_rename.score)
        g(; score)
        """
        (; fi, positions, furi, rename_binding) = global_rename_testcase(
            server, code, 2, @__MODULE__; register_file=true)
        for pos in positions
            (; result, error) = rename_binding(pos, "samples")
            @test result isa WorkspaceEdit && isnothing(error)
            @test apply_edits(fi, result.changes[furi]) == """
                samples = 1
                summary = (; score = samples, n = 1)
                qualified = (; score = test_rename.samples)
                g(; score = samples)
                """
        end
    end

    @testset "property destructuring" begin
        code = """
        (; │score, n) = (; score = 1, n = 2)
        f() = │score
        """
        (; positions, rename_binding) = global_rename_testcase(
            server, code, 2, @__MODULE__; register_file=true)
        for pos in positions
            (; result, error) = rename_binding(pos, "samples")
            @test isnothing(result)
            @test error isa ResponseError && occursin("property destructuring", error.message)
        end
    end

    @testset "global sharing its name with a variable in a macro's quote" begin
        # `const` keeps the quote from being lowered in the hard scope of a macro's output
        code = """
        │value(x) = x[]
        macro defconst(name, ex)
            quote
                value = \$(esc(ex))
                const \$(esc(name)) = value > 0 ? value : error("invalid")
            end
        end
        """
        (; fi, positions, furi, rename_binding) = global_rename_testcase(
            server, code, 1, @__MODULE__; register_file=true)
        (; result, error) = rename_binding(only(positions), "newvalue")
        @test result isa WorkspaceEdit && isnothing(error)
        @test apply_edits(fi, result.changes[furi]) ==
            replace(code, "│value(x)" => "newvalue(x)")
    end
end

function change_annotation_server(;
        document_changes::Bool = true, change_annotations::Bool = true
    )
    server = JETLSCore.Server()
    server.state.init_params = InitializeParams(;
        processId = getpid(), rootUri = nothing,
        capabilities = ClientCapabilities(;
            workspace = WorkspaceClientCapabilities(;
                workspaceEdit = WorkspaceEditClientCapabilities(;
                    documentChanges = document_changes,
                    changeAnnotationSupport = change_annotations ?
                        ChangeAnnotationsSupportOptions() : nothing))))
    return server
end

annotated_lines(edits) =
    sort!([edit.range.start.line for edit in edits if edit isa AnnotatedTextEdit])

@testset "rename change annotations" begin
    @testset "local targets" begin
        for code in ("""
                function f(│a│, x)
                    @match x begin
                        (│a│, _) => │a│
                    end
                    return │a│
                end
                """, """
                function f(│a│, x)
                    @match x begin
                        Some(│a│) => │a│
                        _ => 0
                    end
                    return │a│
                end
                """, """
                function f(│a│, x)
                    @match x begin
                        Some(│a│) => │a│
                    end
                    return │a│
                end
                """)
            let server = change_annotation_server()
                (; positions, rename_binding) = local_rename_testcase(server, code, 8, @__MODULE__)
                ranges = [Range(; start=positions[i], var"end"=positions[i+1]) for i in 1:2:8]
                for (i, pos) in enumerate(positions)
                    (; result, error) = rename_binding(pos, "b")
                    @test result isa WorkspaceEdit && isnothing(error)
                    edits = only(result.documentChanges).edits
                    @test length(edits) == 4
                    @test Set(edit.range for edit in edits) == Set(ranges)
                    @test all(edit -> edit.newText == "b", edits)
                    expected = i in 3:6 ? ranges : ranges[2:3]
                    @test Set(edit.range for edit in edits if edit isa AnnotatedTextEdit) == Set(expected)
                    annotation_id = JETLSCore.RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID
                    @test all(edit -> !(edit isa AnnotatedTextEdit) ||
                        edit.annotationId == annotation_id, edits)
                    @test result.changeAnnotations[annotation_id].needsConfirmation === true
                end
            end
            for server in (JETLSCore.Server(),
                    change_annotation_server(; change_annotations=false),
                    change_annotation_server(; document_changes=false))
                (; positions, rename_binding) = local_rename_testcase(server, code, 8, @__MODULE__)
                for pos in positions[[1, 3]]
                    (; result, error) = rename_binding(pos, "b")
                    @test result isa WorkspaceEdit && isnothing(error)
                    edits = isnothing(result.documentChanges) ?
                        only(result.changes).second : only(result.documentChanges).edits
                    @test length(edits) == 4
                    @test all(edit -> edit isa TextEdit && edit.newText == "b", edits)
                    @test isnothing(result.changeAnnotations)
                end
            end
        end
    end

    @testset "global targets" begin
        for pattern in ("(│a│, _)", "Some(│a│)")
            code = """
                │a│ = 1
                function f(x)
                    @match x begin
                        $pattern => │a│
                    end
                    return │a│
                end
                """
            let server = change_annotation_server()
                (; positions, rename_binding) = global_rename_testcase(
                    server, code, 8, @__MODULE__; register_file=true)
                ranges = [Range(; start=positions[i], var"end"=positions[i+1]) for i in 1:2:8]
                for (i, pos) in enumerate(positions)
                    (; result, error) = rename_binding(pos, "b")
                    @test result isa WorkspaceEdit && isnothing(error)
                    edits = only(result.documentChanges).edits
                    @test length(edits) == 4
                    @test Set(edit.range for edit in edits) == Set(ranges)
                    @test all(edit -> edit.newText == "b", edits)
                    expected = i in 3:6 ? ranges : ranges[2:3]
                    @test Set(edit.range for edit in edits if edit isa AnnotatedTextEdit) == Set(expected)
                    annotation_id = JETLSCore.RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID
                    @test all(edit -> !(edit isa AnnotatedTextEdit) ||
                        edit.annotationId == annotation_id, edits)
                    @test result.changeAnnotations[annotation_id].needsConfirmation === true
                end
            end
            for server in (JETLSCore.Server(),
                    change_annotation_server(; change_annotations=false),
                    change_annotation_server(; document_changes=false))
                (; positions, rename_binding) = global_rename_testcase(
                    server, code, 8, @__MODULE__; register_file=true)
                for pos in positions[[1, 3]]
                    (; result, error) = rename_binding(pos, "b")
                    @test result isa WorkspaceEdit && isnothing(error)
                    edits = isnothing(result.documentChanges) ?
                        only(result.changes).second : only(result.documentChanges).edits
                    @test length(edits) == 4
                    @test all(edit -> edit isa TextEdit && edit.newText == "b", edits)
                    @test isnothing(result.changeAnnotations)
                end
            end
        end
    end

    @testset "generated argument targets" begin
        let server = change_annotation_server(), code = """
            @generated function f(│x│)
                return :(@custom │x│)
            end
            """
            (; positions, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
            ranges = [Range(; start=positions[i], var"end"=positions[i+1]) for i in 1:2:4]
            for (i, pos) in enumerate(positions)
                (; result, error) = rename_binding(pos, "y")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.documentChanges).edits
                @test length(edits) == 2
                @test Set(edit.range for edit in edits) == Set(ranges)
                @test all(edit -> edit.newText == "y", edits)
                expected = i in 3:4 ? ranges : ranges[2:2]
                @test Set(edit.range for edit in edits if edit isa AnnotatedTextEdit) == Set(expected)
                annotation_id = JETLSCore.RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID
                @test all(edit -> !(edit isa AnnotatedTextEdit) ||
                    edit.annotationId == annotation_id, edits)
                @test result.changeAnnotations[annotation_id].needsConfirmation === true
            end
        end
    end

    @testset "inner constructor targets" begin
        let server = change_annotation_server(), code = """
            struct │Foo│
                @custom │Foo│() = new()
            end
            │Foo│()
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 6, @__MODULE__; register_file=true)
            ranges = [Range(; start=positions[i], var"end"=positions[i+1]) for i in 1:2:6]
            for (i, pos) in enumerate(positions)
                (; result, error) = rename_binding(pos, "Bar")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.documentChanges).edits
                @test length(edits) == 3
                @test Set(edit.range for edit in edits) == Set(ranges)
                @test all(edit -> edit.newText == "Bar", edits)
                expected = i in 3:4 ? ranges : ranges[2:2]
                @test Set(edit.range for edit in edits if edit isa AnnotatedTextEdit) == Set(expected)
                annotation_id = JETLSCore.RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID
                @test all(edit -> !(edit isa AnnotatedTextEdit) ||
                    edit.annotationId == annotation_id, edits)
                @test result.changeAnnotations[annotation_id].needsConfirmation === true
            end
        end
    end

    @testset "global edits across files" begin
        server = change_annotation_server()
        context_module = @__MODULE__
        fi, positions, furi = rename_testcase("""
            @match x begin
                Some(│a) => a
            end
            """, 1; server, context_module)
        other_fi, _, other_uri = rename_testcase("a = 1\nf() = a\n", 0; server, context_module)
        selected = JETLSCore.select_target_binding(JETLSCore.build_syntax_tree(fi),
            JETLSCore.xy_to_offset(fi, only(positions)), context_module, Base.get_world_counter())
        @test selected !== nothing
        (; ctx3, binding, approximate_ranges) = selected
        @test JETLSCore.within_approximate_ranges(JS.byte_range(binding), approximate_ranges)
        binfo = JL.get_binding(ctx3, binding)
        for target_is_approximate in (false, true)
            changes = TextDocumentEdit[]
            approximate_edits = Set{Tuple{URI,TextEdit}}()
            @test JETLSCore.collect_global_rename_edits!(
                changes, approximate_edits, server, Set([furi, other_uri]), binfo, "b",
                JETLSCore.DUMMY_CANCEL_FLAG, nothing; target_is_approximate)
            @test Set(change.textDocument.uri for change in changes) == Set([furi, other_uri])
            for change in changes
                @test length(change.edits) == 2
                @test all(edit -> edit.newText == "b", change.edits)
                if target_is_approximate || change.textDocument.uri == furi
                    @test all(edit -> edit isa AnnotatedTextEdit, change.edits)
                else
                    @test all(edit -> edit isa TextEdit, change.edits)
                end
            end
            @test length(approximate_edits) == (target_is_approximate ? 4 : 2)
            JETLSCore.check_syntax_tree0(fi)
            JETLSCore.check_syntax_tree0(other_fi)
        end
    end

    @testset "no approximate occurrences" begin
        for prefix in ("", "@inline ")
            let server = change_annotation_server(), code = "$(prefix)f(│a│) = │a│\n"
                (; positions, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
                for pos in positions
                    (; result, error) = rename_binding(pos, "b")
                    @test result isa WorkspaceEdit && isnothing(error)
                    edits = only(result.documentChanges).edits
                    @test length(edits) == 2
                    @test all(edit -> edit isa TextEdit && edit.newText == "b", edits)
                    @test isnothing(result.changeAnnotations)
                end
            end
            let server = change_annotation_server(), code = "$(prefix)│f│(x) = x\ng() = │f│(1)\n"
                (; positions, rename_binding) = global_rename_testcase(
                    server, code, 4, @__MODULE__; register_file=true)
                for pos in positions
                    (; result, error) = rename_binding(pos, "h")
                    @test result isa WorkspaceEdit && isnothing(error)
                    edits = only(result.documentChanges).edits
                    @test length(edits) == 2
                    @test all(edit -> edit isa TextEdit && edit.newText == "h", edits)
                    @test isnothing(result.changeAnnotations)
                end
            end
        end
        # The arguments of the `@atomic` macros are ordinary code
        let server = change_annotation_server(), code = """
            function f(│a│, x)
                @atomic x.count += │a│
            end
            """
            (; positions, rename_binding) = local_rename_testcase(server, code, 4, @__MODULE__)
            for pos in positions
                (; result, error) = rename_binding(pos, "b")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.documentChanges).edits
                @test length(edits) == 2
                @test all(edit -> edit isa TextEdit && edit.newText == "b", edits)
                @test isnothing(result.changeAnnotations)
            end
        end
        let server = change_annotation_server(), code = """
            │counter│ = Ref(0)
            f(x) = @atomicreplace │counter│.x x => 1
            """
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 4, @__MODULE__; register_file=true)
            for pos in positions
                (; result, error) = rename_binding(pos, "c")
                @test result isa WorkspaceEdit && isnothing(error)
                edits = only(result.documentChanges).edits
                @test length(edits) == 2
                @test all(edit -> edit isa TextEdit && edit.newText == "c", edits)
                @test isnothing(result.changeAnnotations)
            end
        end
    end

    let code = """
        │wrappedstream(text) = text
        plain(text) = wrappedstream(text)
        @trigger '*' ->
        function italic(text)
            wrappedstream(text)
        end
        """
        let server = change_annotation_server()
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "wrapped_stream")
            @test result isa WorkspaceEdit && isnothing(error)
            edits = only(result.documentChanges).edits
            @test length(edits) == 3
            @test annotated_lines(edits) == [4]
            @test haskey(result.changeAnnotations, JETLSCore.RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID)
        end
        let server = JETLSCore.Server()
            (; positions, rename_binding) = global_rename_testcase(
                server, code, 1, @__MODULE__; register_file=true)
            (; result, error) = rename_binding(only(positions), "wrapped_stream")
            @test result isa WorkspaceEdit && isnothing(error)
            @test length(only(result.changes).second) == 3
            @test isnothing(result.changeAnnotations)
        end
    end
end

@testset "file_rename_preparation" begin
    state = JETLSCore.ServerState()
    mktempdir() do dir
        touch(joinpath(dir, "foo.jl"))
        mkdir(joinpath(dir, "subdir"))
        touch(joinpath(dir, "subdir/foo.jl"))
        touch(joinpath(dir, "README.md"))

        for target_name = ("foo.jl", "subdir/foo.jl", "README.md")
            code = """include("│$(target_name)│")"""
            fi, positions, furi = rename_testcase(code, 2;
                filename = joinpath(dir, "main.jl"))
            for pos in positions
                rename_prep = JETLSCore.prepare_file_rename(state, furi, fi, pos)
                @test !isnothing(rename_prep)
                @test rename_prep.placeholder == target_name
                @test rename_prep.range == Range(; start=positions[1], var"end"=positions[2])
            end
        end

        let code = """include("│nonexistent.jl│")"""
            fi, positions, furi = rename_testcase(code, 2;
                filename = joinpath(dir, "main.jl"))
            rename_prep = JETLSCore.prepare_file_rename(state, furi, fi, positions[1])
            @test isnothing(rename_prep)
        end

        # string literals that can't be paths at all must not throw
        for code = ("\"│$("a"^300)\"\nf() = 1", "\"│a\\0b\"")
            fi, positions, furi = rename_testcase(code, 1; filename = joinpath(dir, "main.jl"))
            @test isnothing(JETLSCore.prepare_file_rename(state, furi, fi, only(positions)))
        end
    end
end

@testset "file_rename" begin
    server = JETLSCore.Server()
    mktempdir() do dir
        touch(joinpath(dir, "foo.jl"))
        code = """include("│foo.jl│")"""
        fi, positions, furi = rename_testcase(code, 2;
            filename = joinpath(dir, "main.jl"))
        for pos in positions
            (; result, error) = JETLSCore.get_file_rename(server, furi, fi, pos, "bar.jl")
            @test result isa WorkspaceEdit && isnothing(error)
            @test length(result.changes) == 1
            edits = result.changes[furi]
            @test length(edits) == 1
            @test edits[1].newText == "bar.jl"
            @test edits[1].range == Range(; start=positions[1], var"end"=positions[2])
        end
    end
end

end # test_rename
