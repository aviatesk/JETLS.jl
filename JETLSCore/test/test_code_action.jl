module test_code_action

using Test
using JETLSCore
using JETLSCore: JL, JS
using JETLSCore.LSP
using JETLSCore.LSP.URIs2
using JETLSCore.TOML

include("setup.jl")
include("jsjl-utils.jl")
include("lowering-diagnostic-utils.jl")

module lowering_module end

function get_unused_var_code_actions(marked_text::AbstractString; kwargs...)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text; kwargs...)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.unused_variable_code_actions!(code_actions, uri, diagnostics; kwargs...)
    return code_actions, uri, positions
end

function apply_code_action(text::String, action::CodeAction, uri::URI)
    for edit in sort(action.edit.changes[uri]; by = edit -> edit.range.start, rev = true)
        text = JETLSCore.apply_text_change(
            text, edit.range, edit.newText, LSP.PositionEncodingKind.UTF16)
    end
    return text
end

@testset "unused variable code actions" begin
    # Unused positional argument: rename action
    let (code_actions, uri, _) = get_unused_var_code_actions("""
        function f(x, y)
            return x
        end
        """)
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Prefix with '_' to indicate intentionally unused"
        @test action.isPreferred == true
        edit = only(action.edit.changes[uri])
        @test edit.newText == "_"
    end

    # allow_unused_underscore=false: replace instead of prefix
    let (code_actions, uri, _) = get_unused_var_code_actions("""
        function f(x, y)
            return x
        end
        """; allow_unused_underscore=false)
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Replace with '_' to indicate intentionally unused"
        edit = only(action.edit.changes[uri])
        @test edit.newText == "_"
    end

    # Unused local with assignment: rename + delete assignment + delete statement
    let (code_actions, uri, positions) = get_unused_var_code_actions("""
        function f()
            │y = │rand()│
            return nothing
        end
        """)
        @test length(code_actions) == 3
        rename_actions = filter(a -> contains(a.title, "Prefix"), code_actions)
        @test length(rename_actions) == 1
        @test only(rename_actions).isPreferred == true
        delete_actions = filter(a -> contains(a.title, "Delete"), code_actions)
        @test length(delete_actions) == 2
        @test delete_actions[1].title == "Delete assignment"
        @test delete_actions[1].edit.changes[uri][1].newText == ""
        @test delete_actions[1].edit.changes[uri][1].range.start == positions[1]
        @test delete_actions[1].edit.changes[uri][1].range.var"end" == positions[2]
        @test delete_actions[2].title == "Delete statement"
        @test delete_actions[2].edit.changes[uri][1].newText == ""
        @test delete_actions[2].edit.changes[uri][1].range.start == positions[1]
        @test delete_actions[2].edit.changes[uri][1].range.var"end" == positions[3]
    end

    let (code_actions, uri, positions) = get_unused_var_code_actions("""
        function f()
            │y = │1│
        end
        """)
        @test length(code_actions) == 3
        @test code_actions[1].title == "Insert explicit return"
        @test code_actions[1].isPreferred == true
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.range.start == positions[3]
        @test edit.range.var"end" == positions[3]
        @test edit.newText == "\n    return y"
        @test code_actions[2].title == "Prefix with '_' to indicate intentionally unused"
        @test code_actions[2].isPreferred == true
        @test code_actions[3].title == "Delete assignment"
        @test code_actions[3].edit.changes[uri][1].range.start == positions[1]
        @test code_actions[3].edit.changes[uri][1].range.var"end" == positions[2]
        @test !any(a -> a.title == "Delete statement", code_actions)
    end

    # Tuple unpacking: only rename, no delete
    let (code_actions, _, _) = get_unused_var_code_actions("""
        function f()
            (x, y) = (1, 2)
            return x
        end
        """)
        unused_y = filter(a -> contains(a.title, "Prefix"), code_actions)
        @test length(unused_y) == 1
        delete_actions = filter(a -> contains(a.title, "Delete"), code_actions)
        @test isempty(delete_actions)
    end

    # Unused keyword argument: no rename action
    let (code_actions, _, _) = get_unused_var_code_actions("""
        function f(; kwarg=1)
            return nothing
        end
        """)
        @test isempty(code_actions)
    end
    for (text, name) in (
            ("f(; x, y) = y", "x"),
            ("f(; x::Int, y) = y", "x"),
            ("(; x, y) -> y", "x"),
            ("function (; x, y)\n    y\nend", "x"),
            ("f(; @nospecialize(x), y) = y", "x"),
            ("f(; @nospecialize(x=1), y) = y", "x"),
            ("f(; Base.@nospecialize(x), y) = y", "x"),
            ("f(; var\"end\"::Int, y) = y", "end"),
            ("f(; g = (; x, y) -> y) = g(; x = 1, y = 2)", "x"),
            ("(x; y) -> x", "y"),
            ("(x; y=1) -> x", "y"),
        )
        diagnostic = only(get_lowering_diagnostics(text))
        @test diagnostic.message == "Unused argument `$name`"
        @test diagnostic.data isa UnusedArgumentData && diagnostic.data.is_kwarg
        @test isempty(first(get_unused_var_code_actions(text)))
    end
    let (code_actions, _, _) = get_unused_var_code_actions("(x; y) -> y")
        @test only(code_actions).title == "Prefix with '_' to indicate intentionally unused"
    end

    # Unused keyword splat: renaming it is fine
    let (code_actions, uri, _) = get_unused_var_code_actions("f(; kws...) = 1")
        action = only(code_actions)
        @test action.title == "Prefix with '_' to indicate intentionally unused"
        edit = only(action.edit.changes[uri])
        @test edit.newText == "_"
        @test edit.range.start == Position(; line=0, character=4)
    end

    # Unused positional argument with a default value: rename action should appear
    let (code_actions, uri, _) = get_unused_var_code_actions("""
        function f(x, bar="bar")
            return x
        end
        """)
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Prefix with '_' to indicate intentionally unused"
        edit = only(action.edit.changes[uri])
        @test edit.newText == "_"
    end
end

@testset "unused assignment code actions" begin
    # unused-assignment gets delete actions but NOT rename action
    let (code_actions, uri, positions) = get_unused_var_code_actions("""
        function f()
            │x = │1│
            x = 2
            return x
        end
        """)
        # The first `x = 1` is a dead store
        delete_actions = filter(a -> contains(a.title, "Delete"), code_actions)
        @test length(delete_actions) == 2
        @test delete_actions[1].title == "Delete assignment"
        @test delete_actions[1].edit.changes[uri][1].newText == ""
        @test delete_actions[1].edit.changes[uri][1].range.start == positions[1]
        @test delete_actions[1].edit.changes[uri][1].range.var"end" == positions[2]
        @test delete_actions[2].title == "Delete statement"
        @test delete_actions[2].edit.changes[uri][1].newText == ""
        @test delete_actions[2].edit.changes[uri][1].range.start == positions[1]
        @test delete_actions[2].edit.changes[uri][1].range.var"end" == positions[3]
        # No rename action for unused assignments
        rename_actions = filter(code_actions) do action
            contains(action.title, "Prefix") || contains(action.title, "Replace")
        end
        @test isempty(rename_actions)
    end

    let (code_actions, uri, positions) = get_unused_var_code_actions("""
        function f()
            x = 1
            println(x)
            │x = │2│
        end
        """)
        @test length(code_actions) == 2
        @test code_actions[1].title == "Insert explicit return"
        @test code_actions[1].isPreferred == true
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.range.start == positions[3]
        @test edit.range.var"end" == positions[3]
        @test edit.newText == "\n    return x"
        @test code_actions[2].title == "Delete assignment"
        @test code_actions[2].edit.changes[uri][1].range.start == positions[1]
        @test code_actions[2].edit.changes[uri][1].range.var"end" == positions[2]
        @test !any(a -> a.title == "Delete statement", code_actions)
        rename_actions = filter(code_actions) do action
            contains(action.title, "Prefix") || contains(action.title, "Replace")
        end
        @test isempty(rename_actions)
    end
end

@testset "typed local code actions" begin
    titles(code_actions) = [action.title for action in code_actions]
    prefix_title = "Prefix with '_' to indicate intentionally unused"

    # The deletions remove the `local` declaration and the type annotation as well
    let text = """
            function f(io)
                local tag::UInt8 = read(io, UInt8)
                return nothing
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title, "Delete assignment", "Delete statement"]
        @test apply_code_action(text, code_actions[1], uri) == """
            function f(io)
                local _tag::UInt8 = read(io, UInt8)
                return nothing
            end
            """
        @test apply_code_action(text, code_actions[2], uri) == """
            function f(io)
                read(io, UInt8)
                return nothing
            end
            """
        @test apply_code_action(text, code_actions[3], uri) ==
            "function f(io)\n    \n    return nothing\nend\n"
    end

    # The rename covers every write to the binding, so `x = n` still converts `n` to `Int`
    let text = """
            function f(n)
                local x::Int
                x = n
                return nothing
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title]
        @test apply_code_action(text, only(code_actions), uri) == """
            function f(n)
                local _x::Int
                _x = n
                return nothing
            end
            """
        # `_ = n` would not convert `n` to `Int`
        (code_actions, _, _) = get_unused_var_code_actions(text; allow_unused_underscore=false)
        @test isempty(code_actions)
    end
    let text = """
            function f()
                x = 0
                for i in 1:3
                    local x::Int
                    x = i
                end
                return x
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test apply_code_action(text, only(code_actions), uri) == """
            function f()
                x = 0
                for i in 1:3
                    local _x::Int
                    _x = i
                end
                return x
            end
            """
    end

    # `local x::Int` is not assigned by the method definition that encloses it
    let text = """
            f(n) = begin
                local x::Int
                x = n
                n + 1
            end
            """
        (code_actions, _, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title]
    end

    # `i::Int in xs` is not an assignment statement
    let text = """
            function f(xs)
                total = 0
                for i::Int in xs
                    total += 1
                end
                return total
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title]
        @test contains(apply_code_action(text, only(code_actions), uri), "for _i::Int in xs")
    end
    let text = """
            function f(xs, ys)
                total = 0
                for i::Int in xs, j in ys
                    total += j
                end
                return total
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title]
        @test contains(apply_code_action(text, only(code_actions), uri),
            "for _i::Int in xs, j in ys")
    end

    # Deleting `x::Int = 0` would leave `x = n` without the type declaration
    let text = """
            function f(n)
                x::Int = 0
                x = n
                return nothing
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title]
        @test apply_code_action(text, only(code_actions), uri) == """
            function f(n)
                _x::Int = 0
                _x = n
                return nothing
            end
            """
    end

    # `return x` would return `n` converted to `Float64`, whereas the assignment returns `n`
    for text in ("""
            function f(n)
                x::Float64 = n
            end
            """, """
            function f(n)
                local x::Float64 = n
            end
            """)
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title, "Delete assignment"]
        @test apply_code_action(text, code_actions[2], uri) == """
            function f(n)
                n
            end
            """
    end

    let text = """
            function f(n)
                local x = n
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == ["Insert explicit return", prefix_title, "Delete assignment"]
        @test apply_code_action(text, code_actions[1], uri) == """
            function f(n)
                local x = n
                return x
            end
            """
    end

    # Deleting `local x = i` would make `x = 2i` assign to the outer `x`
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(xs)
                x = 0
                for i in xs
                    local x = i
                    x = 2i
                end
                return x
            end
            """)
        @test titles(code_actions) == [prefix_title]
    end

    # Unused assignments to typed locals
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f()
                x::Float64 = rand()
                x = 2
                return x
            end
            """)
        @test isempty(code_actions)
    end
    let text = """
            function f(n)
                x::Float64 = n
                println(x)
                x = 2n
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == ["Delete assignment"]
        @test apply_code_action(text, only(code_actions), uri) == """
            function f(n)
                x::Float64 = n
                println(x)
                2n
            end
            """
    end
end

@testset "unused binding code actions in expressions" begin
    titles(code_actions) = [action.title for action in code_actions]
    prefix_title = "Prefix with '_' to indicate intentionally unused"

    # "Delete statement" would leave `y = `
    let text = """
            function f()
                y = x = 0
                return y
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == [prefix_title, "Delete assignment"]
        @test apply_code_action(text, code_actions[2], uri) == """
            function f()
                y = 0
                return y
            end
            """
    end
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f()
                return x = g()
            end
            """)
        @test titles(code_actions) == [prefix_title, "Delete assignment"]
    end
    # The method definition is not an assignment to `a`
    let (code_actions, _, _) = get_unused_var_code_actions("""
            f((a, b)) = b
            """)
        @test titles(code_actions) == [prefix_title]
    end
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function g(ts)
                inner((a, b)) = b
                return map(inner, ts)
            end
            """)
        @test titles(code_actions) == [prefix_title]
    end
end

# A field of `(; x, y)` names the property it reads, and a binding of `let` exists only for
# its block, so these are deleted rather than renamed
@testset "let binding and property destructuring code actions" begin
    titles(code_actions) = [action.title for action in code_actions]
    function delete_binding(text::String)
        for allow_unused_underscore in (true, false)
            (code_actions, _, _) = get_unused_var_code_actions(text; allow_unused_underscore)
            titles(code_actions) == ["Delete binding"] || return nothing
        end
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        # The deletion drops the evaluation of the initializer, e.g. `read(io, UInt8)`
        something(only(code_actions).isPreferred, false) && return nothing
        return apply_code_action(text, only(code_actions), uri)
    end

    @test delete_binding("""
        function f()
            let x = 42
                nothing
            end
        end
        """) == "function f()\n    let\n        nothing\n    end\nend\n"
    @test delete_binding("""
        function f()
            let x::Int = 42
                nothing
            end
        end
        """) == "function f()\n    let\n        nothing\n    end\nend\n"
    @test delete_binding("""
        function f()
            let x
                nothing
            end
        end
        """) == "function f()\n    let\n        nothing\n    end\nend\n"
    @test delete_binding("""
        function f()
            let x = 1; nothing; end
        end
        """) == "function f()\n    let; nothing; end\nend\n"
    let expected = """
            function f()
                let y = 1
                    y
                end
            end
            """
        @test delete_binding("""
            function f()
                let x = 42, y = 1
                    y
                end
            end
            """) == expected
        @test delete_binding("""
            function f()
                let y = 1, x = 42
                    y
                end
            end
            """) == expected
        @test delete_binding("""
            function f()
                let x = 42,
                    y = 1
                    y
                end
            end
            """) == expected
        @test delete_binding("""
            function f()
                let y = 1,
                    x = 42
                    y
                end
            end
            """) == expected
    end
    @test delete_binding("""
        function f(row)
            let (; x, y) = row
                y
            end
        end
        """) == """
        function f(row)
            let (; y) = row
                y
            end
        end
        """
    @test delete_binding("""
        function f(row)
            let (; x) = row
                nothing
            end
        end
        """) == "function f(row)\n    let\n        nothing\n    end\nend\n"

    # Deleting the binding of `let` would make `x = n` assign to `x` outside of `let`
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(n)
                let x = 1
                    x = n
                end
                return nothing
            end
            """)
        @test isempty(code_actions)
    end
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(n)
                let x = 0
                    x = n
                    x
                end
            end
            """)
        @test isempty(code_actions)
    end
    # Deleting `x` would delete the comment
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f()
                let x = 1 #= c =#, y = 2
                    y
                end
            end
            """)
        @test isempty(code_actions)
    end
    # Deleting `x` would leave `y = 2` in the body
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f()
                let x = 1, # c
                    y = 2
                    y
                end
            end
            """)
        @test isempty(code_actions)
    end
    # Positional destructuring is renamed as before
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(t)
                let (a, b) = t
                    b
                end
            end
            """)
        @test titles(code_actions) == ["Prefix with '_' to indicate intentionally unused"]
    end

    let expected = """
            function f(row)
                (; y) = row
                return y
            end
            """
        @test delete_binding("""
            function f(row)
                (; x, y) = row
                return y
            end
            """) == expected
        @test delete_binding("""
            function f(row)
                (; y, x) = row
                return y
            end
            """) == expected
    end
    # Deleting the field `x` would make `x` assigned only in `try` and `catch`, which are
    # scopes of their own
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(row)
                (; x, y) = row
                try
                    x = parse(Int, y)
                catch
                    x = 0
                end
                return x
            end
            """)
        @test isempty(code_actions)
    end
    @test delete_binding("""
        function f(t)
            (a, (; x, y)) = t
            return a, y
        end
        """) == """
        function f(t)
            (a, (; y)) = t
            return a, y
        end
        """
    @test delete_binding("""
        function f(rows)
            for (; x, y) in rows
                println(y)
            end
        end
        """) == """
        function f(rows)
            for (; y) in rows
                println(y)
            end
        end
        """
    @test delete_binding("""
        function f((; x, y))
            return y
        end
        """) == """
        function f((; y))
            return y
        end
        """
    @test delete_binding("""
        function f(xs)
            map(xs) do (; x, y)
                y
            end
        end
        """) == """
        function f(xs)
            map(xs) do (; y)
                y
            end
        end
        """

    # Deleting the field `x` would make `x = y` assign to `x` outside of the loop
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(rows)
                x = 0
                for (; x, y) in rows
                    x = y
                end
                return x
            end
            """)
        @test isempty(code_actions)
    end
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(rows)
                x = 0
                inner((; x, y)) = (x = y)
                foreach(inner, rows)
                return x
            end
            """)
        @test isempty(code_actions)
    end
    # Renaming `x` would rename the field as well
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(row)
                local x
                (; x, y) = row
                return y
            end
            """)
        @test isempty(code_actions)
    end

    # The only field of `(; x) = row` is deleted along with the assignment
    let text = """
            function f(row)
                (; x) = row
                return nothing
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == ["Delete assignment", "Delete statement"]
        @test apply_code_action(text, code_actions[1], uri) == """
            function f(row)
                row
                return nothing
            end
            """
        @test apply_code_action(text, code_actions[2], uri) ==
            "function f(row)\n    \n    return nothing\nend\n"
    end
    let text = """
            function f(row)
                saved = (; x) = row
                return saved
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == ["Delete assignment"]
        @test apply_code_action(text, only(code_actions), uri) == """
            function f(row)
                saved = row
                return saved
            end
            """
    end
    # `return x` would return `row.x` rather than `row`
    let text = """
            function f(row)
                (; x) = row
            end
            """
        (code_actions, uri, _) = get_unused_var_code_actions(text)
        @test titles(code_actions) == ["Delete assignment"]
        @test apply_code_action(text, only(code_actions), uri) == """
            function f(row)
                row
            end
            """
    end
    # The only field of `for (; x) in rows` or of an argument can't be deleted
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f(rows)
                for (; x) in rows
                    println(1)
                end
            end
            """)
        @test isempty(code_actions)
    end
    let (code_actions, _, _) = get_unused_var_code_actions("""
            function f((; x))
                return 1
            end
            """)
        @test isempty(code_actions)
    end
end

function get_sort_imports_code_actions(text::AbstractString)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text;
        code = JETLSCore.IMPORT_UNSORTED_NAMES_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.sort_imports_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri
end

@testset "sort imports code action" begin
    let (code_actions, uri) = get_sort_imports_code_actions("import Foo: c, a, b")
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Sort import names"
        edit = action.edit.changes[uri][1]
        @test edit.newText == "import Foo: a, b, c"
    end

    let (code_actions, uri) = get_sort_imports_code_actions("export z, y, x, w")
        @test length(code_actions) == 1
        edit = code_actions[1].edit.changes[uri][1]
        @test edit.newText == "export w, x, y, z"
    end

    let (code_actions, _) = get_sort_imports_code_actions("import Foo: a, b, c")
        @test isempty(code_actions)
    end

    let (code_actions, uri) = get_sort_imports_code_actions("using Foo: bar as baz, alpha as a")
        @test length(code_actions) == 1
        edit = code_actions[1].edit.changes[uri][1]
        @test edit.newText == "using Foo: alpha as a, bar as baz"
    end

    let (code_actions, uri) = get_sort_imports_code_actions("import Core, ..Base, Base")
        @test length(code_actions) == 1
        edit = code_actions[1].edit.changes[uri][1]
        @test edit.newText == "import ..Base, Base, Core"
    end

    let (code_actions, uri) = get_sort_imports_code_actions(
            "import LongModuleName: zzz, yyy, xxx, www, vvv, uuu, ttt, sss, rrr, qqq, ppp, ooo, nnn, mmm, lll, kkk, jjj, iii, hhh, ggg, fff, eee, ddd, ccc, bbb, aaa")
        @test length(code_actions) == 1
        edit = code_actions[1].edit.changes[uri][1]
        expected = "import LongModuleName: aaa, bbb, ccc, ddd, eee, fff, ggg, hhh, iii, jjj, kkk, lll, mmm, nnn,\n    ooo, ppp, qqq, rrr, sss, ttt, uuu, vvv, www, xxx, yyy, zzz"
        @test edit.newText == expected
    end

    let (code_actions, uri) = get_sort_imports_code_actions(
            "module A\n    export zzz, yyy, xxx, www, vvv, uuu, ttt, sss, rrr, qqq, ppp, ooo, nnn, mmm, lll, kkk\nend")
        @test length(code_actions) == 1
        edit = code_actions[1].edit.changes[uri][1]
        expected = "export kkk, lll, mmm, nnn, ooo, ppp, qqq, rrr, sss, ttt, uuu, vvv, www, xxx, yyy, zzz"
        @test edit.newText == expected
    end

    let (code_actions, uri) = get_sort_imports_code_actions(
            "module A\n    export zzz, yyy, xxx, www, vvv, uuu, ttt, sss, rrr, qqq, ppp, ooo, nnn, mmm, lll, kkk, jjj, iii, hhh, ggg\nend")
        @test length(code_actions) == 1
        edit = code_actions[1].edit.changes[uri][1]
        expected = "export ggg, hhh, iii, jjj, kkk, lll, mmm, nnn, ooo, ppp, qqq, rrr, sss, ttt, uuu, vvv,\n        www, xxx, yyy, zzz"
        @test edit.newText == expected
    end

    let (code_actions, _) = get_sort_imports_code_actions("import Foo: c, a, b")
        @test length(code_actions) == 1
        action = only(code_actions)
        @test length(action.diagnostics) == 1
        @test action.diagnostics[1].code == JETLSCore.IMPORT_UNSORTED_NAMES_CODE
    end
end

function get_unused_import_code_actions(marked_text::AbstractString)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text; code = JETLSCore.IMPORT_UNUSED_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.delete_range_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri, positions
end

@testset "unused import code actions" begin
    # Single import: delete entire statement
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "│using Base: cos│")
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Remove unused import"
        @test action.isPreferred == true
        edit = only(action.edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Multiple imports, remove last: delete ", cos"
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "using Base: sin│, cos│\nsin(1.0)")
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Multiple imports, remove first: delete "sin, "
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "using Base: │sin, │cos\ncos(1.0)")
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Three imports, remove middle: delete "cos, "
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "using Base: sin, │cos, │tan\nsin(1.0)\ntan(1.0)")
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Single import on its own line: delete also absorbs the trailing newline
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "│using Base: cos\n│sin(1.0)")
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Single import indented: also absorbs the leading indentation
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "module M\n│    using Base: cos\n│end")
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Aliased names are deleted with their original names
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "using Base: │sin as s, │cos\ncos(1.0)")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "using Base: │sin, │cos as c\nc(1.0)")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Comments are kept
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "using Base: │sin, │# Trigonometric functions\n    cos\ncos(1.0)")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Parentheses go with the name they are around
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "import Base: isequal│, (==)│\nisequal(1, 2)")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "import Base: (==)│, isequal│\nx == y")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # A statement after `;` is deleted alone
    let (code_actions, uri, positions) = get_unused_import_code_actions(
            "x = 1; │using Base: cos│")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # No quick fix when it would delete a comment or leave `@eval` without its argument
    for text in ("using Base: sin, # Trigonometric functions\n    cos\nsin(1.0)",
                 "@eval using Base: cos",
                 "@eval import Base.cos")
        diagnostic = only(get_lowering_diagnostics(text; code = JETLSCore.IMPORT_UNUSED_CODE))
        @test diagnostic.data === nothing
    end
end

function get_undef_export_code_actions(marked_text::AbstractString)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text; code = JETLSCore.BINDING_UNDEF_EXPORT_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.delete_range_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri, positions
end

@testset "undefined export code actions" begin
    # Single name: delete entire statement
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "│export undef_a\n│sin(1.0)")
        action = only(code_actions)
        @test action.title == "Remove from export list"
        @test action.isPreferred == false
        edit = only(action.edit.changes[uri])
        @test edit.newText == ""
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Last name: delete ", undef_a"
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export sin│, undef_a│")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # First name: delete "undef_a, "
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export │undef_a, │sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Middle name of `public`: delete "undef_a, "
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "public cos, │undef_a, │sin")
        action = only(code_actions)
        @test action.title == "Remove from public list"
        edit = only(action.edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # `var"..."` names are deleted with their quotes
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export │var\"undef a\", │sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # A name on its own line is deleted with the line, keeping the comments around it
    let (code_actions, uri, positions) = get_undef_export_code_actions("""
            export
                # Trigonometric functions
                sin,
            │    undef_a,
            │    # Exponential functions
                exp
            """)
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export\r\n    sin,\r\n│    undef_a,\r\n│    exp")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # A name that ends a line it does not start is deleted up to the next name
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export │undef_a,\n    │sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export │undef_a,│\n    # Trigonometric functions\n    sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Parentheses go with the name they are around
    let (code_actions, uri, positions) = get_undef_export_code_actions(
            "export │(⊗), │sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # No quick fix when it would delete a comment
    for text in ("export sin, # Trigonometric functions\n    undef_a",
                 "export\n    # Deprecated\n    undef_a")
        diagnostic = only(get_lowering_diagnostics(text; code = JETLSCore.BINDING_UNDEF_EXPORT_CODE))
        @test diagnostic.data === nothing
    end
end

function get_undef_import_code_actions(marked_text::AbstractString)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text; code = JETLSCore.BINDING_UNDEF_IMPORT_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.delete_range_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri, positions
end

@testset "undefined import code actions" begin
    # Single name: delete entire statement
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "│using Base: undef_a\n│sin(1.0)")
        action = only(code_actions)
        @test action.title == "Remove undefined import"
        @test action.isPreferred == false
        edit = only(action.edit.changes[uri])
        @test edit.newText == ""
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Aliased name among others: delete the name with its alias and comma
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "using Base: sin, │undef_a as a, │cos")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Paths without `:`
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "│import Base.undef_a as a\n│sin(1.0)")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import Base.sin│, Base.undef_a│")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import │Base.undef_a,\n       │Base.sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import Base:│undef_a,\n   │ ==")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import Base:│undef_a,│ ==")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Parenthesized names and comments are kept
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import Base: │undef_a, │(==)")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "using Base: │undef_a, │# Trigonometric functions\n    sin")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end

    # Parentheses go with the name they are around, but not those of `Base.:(undef_a)`
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import Base: sin│, (undef_a)│")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let (code_actions, uri, positions) = get_undef_import_code_actions(
            "import Base: (==)│, undef_a│")
        edit = only(only(code_actions).edit.changes[uri])
        @test edit.range == Range(; start=positions[1], var"end"=positions[2])
    end
    let diagnostic = only(get_lowering_diagnostics("import Base.sin, Base.:(undef_a)";
            code = JETLSCore.BINDING_UNDEF_IMPORT_CODE))
        @test diagnostic.data === nothing
    end
end

function get_unreachable_code_actions(marked_text::AbstractString)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text;
        code = JETLSCore.CONTROL_UNREACHABLE_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.delete_range_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri, positions
end

@testset "unreachable code actions" begin
    # Delete range covers from end of `return 1` to end of `x = 2`
    let (code_actions, uri, positions) = get_unreachable_code_actions("""
        function foo()
            return 1│
            x = 2│
        end
        """)
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Delete unreachable code"
        @test action.isPreferred == true
        edit = only(action.edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Multiple unreachable statements: single delete covering all of them
    let (code_actions, uri, positions) = get_unreachable_code_actions("""
        function foo()
            return 1│
            x = 2
            y = 3│
        end
        """)
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Unreachable `else` clause: delete from `else` up to the closing keyword, keeping the
    # comment before `else`
    let (code_actions, uri, positions) = get_unreachable_code_actions("""
        function foo()
            try
                return 1
            catch
                recover() # comment
            │else
                x = 2
            │end
        end
        """)
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Comments inside the unreachable `else` clause are deleted with it
    let (code_actions, uri, positions) = get_unreachable_code_actions("""
        function foo()
            try
                return 1
            catch
                recover()
            │else
                x = 2 # comment
            │end
        end
        """)
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end
    let (code_actions, uri, positions) = get_unreachable_code_actions("""
        function foo()
            try
                return 1
            catch
                recover()
            │else
                x = 2
                # comment
            │finally
                cleanup()
            end
        end
        """)
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # No code action when there's no unreachable code
    let (code_actions, _, _) = get_unreachable_code_actions("""
        function foo()
            x = 2
            return x
        end
        """)
        @test isempty(code_actions)
    end
end

function get_unused_label_code_actions(marked_text::AbstractString)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text;
        code = JETLSCore.CONTROL_UNUSED_LABEL_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.delete_range_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri, positions
end

@testset "unused label code actions" begin
    # Label on its own line: delete the whole line including indent and trailing newline
    let (code_actions, uri, positions) = get_unused_label_code_actions("""
        function f()
        │    @label unused
        │    return 1
        end
        """)
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Remove unused label"
        @test action.isPreferred == true
        @test length(action.diagnostics) == 1
        @test action.diagnostics[1].code == JETLSCore.CONTROL_UNUSED_LABEL_CODE
        edit = only(action.edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end

    # Label sharing a line with other statements: delete only the macrocall bytes
    let (code_actions, uri, positions) = get_unused_label_code_actions(
            "function f(); │@label unused│; return 1; end")
        @test length(code_actions) == 1
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == ""
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[2]
    end
end

module soft_scope_module
    global x = 1
end

function get_ambiguous_soft_scope_code_actions(marked_text::AbstractString)
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    uri = LOWERING_DIAGNOSTICS_URI
    diagnostics = get_lowering_diagnostics(text;
        code = JETLSCore.BINDING_AMBIGUOUS_SOFT_SCOPE_CODE,
        context_module = soft_scope_module)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.ambiguous_soft_scope_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri, positions
end

@testset "ambiguous soft scope code actions" begin
    # Basic case: for loop with indentation
    let (code_actions, uri, positions) = get_ambiguous_soft_scope_code_actions("""
        for _ = 1:10
        │    x = 2
        end
        """)
        @test length(code_actions) == 2
        @test code_actions[1].title == "Insert `global x` declaration"
        @test code_actions[1].isPreferred === nothing
        edit = only(code_actions[1].edit.changes[uri])
        @test edit.newText == "    global x\n"
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[1]
        @test code_actions[2].title == "Insert `local x` declaration"
        @test code_actions[2].isPreferred === nothing
        edit = only(code_actions[2].edit.changes[uri])
        @test edit.newText == "    local x\n"
        @test edit.range.start == positions[1]
    end

    # No code action when no global exists
    let (code_actions, _, _) = get_ambiguous_soft_scope_code_actions("""
        for _ = 1:10
            y = 2
        end
        """)
        @test isempty(code_actions)
    end

    # Tuple unpacking: indent matches the line, not the variable position
    let (code_actions, uri, positions) = get_ambiguous_soft_scope_code_actions("""
        for _ = 1:10
        │    y, x = 1, 2
        end
        """)
        global_actions = filter(a -> contains(a.title, "global"), code_actions)
        @test length(global_actions) == 1
        edit = only(global_actions[1].edit.changes[uri])
        @test edit.newText == "    global x\n"
        @test edit.range.start == positions[1]
        @test edit.range.var"end" == positions[1]
    end
end

function get_disable_diagnostic_code_actions(
        marked_text::AbstractString, code::String;
        source::String = JETLSCore.DIAGNOSTIC_SOURCE_SAVE
    )
    text, positions = JETLSCore.get_text_and_positions(marked_text)
    filename = joinpath(@__DIR__, "test_code_action.jl")
    fi = JETLSCore.FileInfo(#=version=#0, text, filename; cache_tree0 = true)
    uri = filepath2uri(filename)
    pos = only(positions)
    diagnostic = Diagnostic(;
        range = Range(; start = pos, var"end" = pos), message = "message", code, source)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.disable_diagnostic_code_actions!(
        code_actions, JETLSCore.Server(), uri, fi, Diagnostic[diagnostic])
    JETLSCore.check_syntax_tree0(fi)
    return code_actions, text, uri
end

function apply_disable_diagnostic_code_action(marked_text::AbstractString, code::String; kwargs...)
    code_actions, text, uri = get_disable_diagnostic_code_actions(marked_text, code; kwargs...)
    action = only(code_actions)
    @test action.title == "Disable `$code` for this statement"
    @test action.kind == CodeActionKind.QuickFix
    return apply_code_action(text, action, uri)
end

@testset "disable diagnostic code actions" begin
    # above the statement, not the line of the diagnostic
    let text = apply_disable_diagnostic_code_action("""
            f() = println(1,
                          │sin(1, 2))
            """, "call/no-method")
        @test text == """
            # jetls: disable-next=call/no-method
            f() = println(1,
                          sin(1, 2))
            """
        fi = JETLSCore.FileInfo(#=version=#0, text, "test_code_action.jl")
        directive = only(JETLSCore.parse_diagnostic_directives(fi))
        @test directive.lines == 1:2
    end

    # a range that covers the whole line, as full analysis reports on Julia 1.13
    @test apply_disable_diagnostic_code_action("""
        function f(x)
        │    return sin(x, "a")
        end
        """, "call/no-method") == """
        function f(x)
            # jetls: disable-next=call/no-method
            return sin(x, "a")
        end
        """

    # the innermost statement that starts its line
    @test apply_disable_diagnostic_code_action("""
        function f(x)
            if x; │sin(x, "a"); end
        end
        """, "call/no-method") == """
        function f(x)
            # jetls: disable-next=call/no-method
            if x; sin(x, "a"); end
        end
        """
    @test apply_disable_diagnostic_code_action("""
        \"\"\"doc\"\"\"
        function f(x, │y)
            return x
        end
        """, "binding/unused/argument"; source = JETLSCore.DIAGNOSTIC_SOURCE_LIVE) == """
        # jetls: disable-next=binding/unused/argument
        \"\"\"doc\"\"\"
        function f(x, y)
            return x
        end
        """
    # the body of a short-form function is not a statement of its own
    @test apply_disable_diagnostic_code_action("""
        f(x::Int) =
            println(
                │sin(x, "a"))
        """, "call/no-method") == """
        # jetls: disable-next=call/no-method
        f(x::Int) =
            println(
                sin(x, "a"))
        """
    @test apply_disable_diagnostic_code_action("""
        g = x ->
            │sin(x, "a")
        """, "call/no-method") == """
        # jetls: disable-next=call/no-method
        g = x ->
            sin(x, "a")
        """

    # a statement in parentheses
    for marked_text in ("""
            function f(xs)
                ys = prepare(xs)
                (│transform(x) for x in ys)
            end
            """, """
            function f(xs)
                ys = prepare(xs)
            │    (transform(x) for x in ys)
            end
            """)
        @test apply_disable_diagnostic_code_action(marked_text, "binding/undef/global") == """
            function f(xs)
                ys = prepare(xs)
                # jetls: disable-next=binding/undef/global
                (transform(x) for x in ys)
            end
            """
    end
    @test apply_disable_diagnostic_code_action("""
        function f(xs)
            # jetls: disable-next=call/no-method
            (│transform(x) for x in xs)
        end
        """, "binding/undef/global") == """
        function f(xs)
            # jetls: disable-next=call/no-method,binding/undef/global
            (transform(x) for x in xs)
        end
        """

    # after the UTF-8 byte order mark that a file may start with
    for marked_text in (
            "\ufeffon_click(event, │window) = event\n",
            "│\ufeffon_click(event, window) = event\n")
        @test apply_disable_diagnostic_code_action(marked_text, "binding/unused/argument") ==
            "\ufeff# jetls: disable-next=binding/unused/argument\non_click(event, window) = event\n"
    end

    # appended to the directive of the statement
    @test apply_disable_diagnostic_code_action("""
        function f(x)
            # jetls: disable-next=binding/unused/local -- the reason
            y = │sin(x, "a")
        end
        """, "call/no-method") == """
        function f(x)
            # jetls: disable-next=binding/unused/local,call/no-method -- the reason
            y = sin(x, "a")
        end
        """
    # but not to an `expect-next` directive, which would expect the code
    @test apply_disable_diagnostic_code_action("""
        function f(x)
            # jetls: expect-next=binding/unused/local
            y = │sin(x, "a")
        end
        """, "call/no-method") == """
        function f(x)
            # jetls: expect-next=binding/unused/local
            # jetls: disable-next=call/no-method
            y = sin(x, "a")
        end
        """

    # not offered
    let (code_actions, _, _) = get_disable_diagnostic_code_actions("""
            function f(x)
                # jetls: disable-next=call/no-method
                y = │sin(x, "a")
            end
            """, "call/no-method")
        @test isempty(code_actions)
    end
    for (code, source) in (
            ("test/failure", JETLSCore.DIAGNOSTIC_SOURCE_EXTRA),
            ("syntax/parse-error", JETLSCore.DIAGNOSTIC_SOURCE_LIVE),
            ("directive/invalid", JETLSCore.DIAGNOSTIC_SOURCE_LIVE),
            ("directive/unfulfilled", JETLSCore.DIAGNOSTIC_SOURCE_SAVE),
            ("directive/unused", JETLSCore.DIAGNOSTIC_SOURCE_LIVE),
            ("code-loading/skipped", JETLSCore.DIAGNOSTIC_SOURCE_SAVE))
        code_actions, _, _ = get_disable_diagnostic_code_actions("""
            │f() = sin(1, 2)
            """, code; source)
        @test isempty(code_actions)
    end
end

@testset "disable diagnostic code actions for notebook cells" begin
    recorder = JETLSCore.ServerMessageRecorder()
    server = JETLSCore.Server(; callback = recorder)
    state = server.state
    notebook_uri = URI("file:///disable-diagnostic.ipynb")
    cells = JETLSCore.NotebookCellInfo[
        JETLSCore.NotebookCellInfo(
            URI("vscode-notebook-cell:/disable-diagnostic.ipynb#W$(i)sZmlsZQ%3D%3D"),
            NotebookCellKind.Code, 1, text)
        for (i, text) in enumerate(["x = 1\ny = 2", "function f(x)\n    return sin(x, \"a\")\nend"])]
    notebook = JETLSCore.NotebookInfo(
        1, "jupyter-notebook", state.encoding, cells, JETLSCore.concatenate_cells(cells))
    JETLSCore.store!(state.notebook_cache) do cache
        Base.PersistentDict(cache, notebook_uri => notebook), nothing
    end
    JETLSCore.store!(state.cell_to_notebook) do cache
        for cell in cells
            cache = Base.PersistentDict(cache, cell.uri => notebook_uri)
        end
        cache, nothing
    end
    JETLSCore.cache_notebook_file_info!(server, notebook_uri, notebook)
    cell2 = cells[2].uri
    diagnostic = Diagnostic(;
        range = Range(;
            start = Position(; line = 1, character = 11),
            var"end" = Position(; line = 1, character = 22)),
        message = "message",
        code = JETLSCore.CALL_NO_METHOD_CODE,
        source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE)
    msg = CodeActionRequest(; id = 1, params = CodeActionParams(;
        textDocument = TextDocumentIdentifier(; uri = cell2),
        range = diagnostic.range,
        context = CodeActionContext(;
            diagnostics = Diagnostic[diagnostic], only = [CodeActionKind.QuickFix])))
    JETLSCore.handle_CodeActionRequest(server, msg, JETLSCore.DUMMY_CANCEL_FLAG)
    response = take!(recorder.sent_queue)
    @test response isa CodeActionResponse
    action = only(response.result)
    @test action.title == "Disable `call/no-method` for this statement"
    edit = only(action.edit.changes[cell2])
    @test edit.range.start == edit.range.var"end" == Position(; line = 1, character = 0)
    @test edit.newText == "    # jetls: disable-next=call/no-method\n"
end

function get_invalid_directive_code_actions(text::String)
    diagnostics = get_lowering_diagnostics(text; code = JETLSCore.DIRECTIVE_INVALID_CODE)
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.invalid_directive_code_actions!(code_actions, LOWERING_DIAGNOSTICS_URI, diagnostics)
    return code_actions
end

function apply_invalid_directive_code_action(text::String, title::String)
    action = only(get_invalid_directive_code_actions(text))
    @test action.title == title
    @test action.kind == CodeActionKind.QuickFix
    return apply_code_action(text, action, LOWERING_DIAGNOSTICS_URI)
end

@testset "invalid directive code actions" begin
    @test apply_invalid_directive_code_action("""
        # jetls: disable-next=call/no-method, lowering/unused-argument -- a reason
        f(x) = sin(1, 2)
        """, "Replace with `binding/unused/argument`") == """
        # jetls: disable-next=call/no-method, binding/unused/argument -- a reason
        f(x) = sin(1, 2)
        """
    @test apply_invalid_directive_code_action("""
        f(x) = 1  # jetls: disable-next=binding/unused/argument
        """, "Replace with `disable-line`") == """
        f(x) = 1  # jetls: disable-line=binding/unused/argument
        """
    @test apply_invalid_directive_code_action("""
        # jetls: disable-line=binding/unused/argument
        f(x) = 1
        """, "Replace with `disable-next`") == """
        # jetls: disable-next=binding/unused/argument
        f(x) = 1
        """
    @test apply_invalid_directive_code_action("""
        f(x) = 1  # jetls: expect-next=binding/unused/argument
        """, "Replace with `expect-line`") == """
        f(x) = 1  # jetls: expect-line=binding/unused/argument
        """

    # not offered
    for text in (
            "# jetls: disable-next=call/nomethod\nf() = sin(1, 2)\n",
            "# jetls: disable-next=inference/method-error\nf() = sin(1, 2)\n")
        @test isempty(get_invalid_directive_code_actions(text))
    end
end

# The code actions for the judged directive diagnostics of `text`, requested after the text
# has changed to `current_text`
function get_directive_code_removal_code_actions(
        text::String, current_text::String = text; document_changes::Bool = false
    )
    uri = LOWERING_DIAGNOSTICS_URI
    server = JETLSCore.Server()
    if document_changes
        server.state.init_params = InitializeParams(;
            processId = getpid(), rootUri = nothing,
            capabilities = ClientCapabilities(;
                workspace = WorkspaceClientCapabilities(;
                    workspaceEdit = WorkspaceEditClientCapabilities(; documentChanges = true))))
    end
    fi = JETLSCore.cache_file_info!(server, uri, 1, text)
    JETLSCore.cache_out_of_scope!(
        server.state.analysis_manager, uri, JETLSCore.OutOfScope(lowering_module))
    diagnostics = filter(JETLSCore.is_judged_directive_diagnostic,
        JETLSCore.compute_live_diagnostics!(
            JETLSCore.DefUsedNamesCache(), server, uri, fi, #=snapshot=#nothing,
            JETLSCore.DUMMY_CANCEL_FLAG))
    if current_text != text
        fi = JETLSCore.cache_file_info!(server, uri, 2, current_text)
    end
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.directive_code_removal_code_actions!(code_actions, server, uri, fi, diagnostics)
    return code_actions
end

function apply_directive_code_removal(text::String, title::String)
    action = only(get_directive_code_removal_code_actions(text))
    @test action.title == title
    @test action.kind == CodeActionKind.QuickFix
    @test action.isPreferred === true
    return apply_code_action(text, action, LOWERING_DIAGNOSTICS_URI)
end

@testset "directive code removal code actions" begin
    @test apply_directive_code_removal("""
        # jetls: expect-next=binding/unused/local, binding/unused/argument -- a reason
        f(x) = 1
        """, "Remove diagnostic code from directive") == """
        # jetls: expect-next=binding/unused/argument -- a reason
        f(x) = 1
        """
    @test apply_directive_code_removal("""
        # jetls: expect-next=binding/unused/argument,binding/unused/local
        f(x) = 1
        """, "Remove diagnostic code from directive") == """
        # jetls: expect-next=binding/unused/argument
        f(x) = 1
        """
    @test apply_directive_code_removal("""
        # jetls: expect-next=binding/unused/argument,binding/unused/local , binding/unused/assignment -- a reason
        f(x) = (y = 1; y = 2; y)
        """, "Remove diagnostic code from directive") == """
        # jetls: expect-next=binding/unused/argument , binding/unused/assignment -- a reason
        f(x) = (y = 1; y = 2; y)
        """
    # a code that the directive ignores is kept for its `directive/invalid` diagnostic
    @test apply_directive_code_removal("""
        # jetls: expect-next=call/nomethod, binding/unused/argument
        f(x) = x
        """, "Remove diagnostic code from directive") == """
        # jetls: expect-next=call/nomethod
        f(x) = x
        """
    @test apply_directive_code_removal("""
        function f(x)
            # jetls: expect-next=binding/unused/local -- a reason
            return x
        end
        """, "Remove directive") == """
        function f(x)
            return x
        end
        """
    @test apply_directive_code_removal("""
        f(x) = x  # jetls: expect-line=binding/unused/argument
        g(x) = x
        """, "Remove directive") == """
        f(x) = x
        g(x) = x
        """
    # `directive/unused`
    @test apply_directive_code_removal("""
        # jetls: disable-next=binding/unused/local, binding/unused/argument -- a reason
        f(x) = 1
        """, "Remove diagnostic code from directive") == """
        # jetls: disable-next=binding/unused/argument -- a reason
        f(x) = 1
        """
    @test apply_directive_code_removal("""
        f(x) = x  # jetls: disable-line=binding/unused/argument
        g(x) = x
        """, "Remove directive") == """
        f(x) = x
        g(x) = x
        """

    # versioned for the text it is computed from, which a client rejects after a change
    let action = only(get_directive_code_removal_code_actions("""
            f(x) = x  # jetls: expect-line=binding/unused/argument
            """; document_changes = true))
        document_edit = only(action.edit.documentChanges)
        @test document_edit.textDocument.uri == LOWERING_DIAGNOSTICS_URI
        @test document_edit.textDocument.version == 1
    end

    # not offered for a diagnostic that the edits since it was computed have moved, even if
    # another code of the same length is now at its range
    @test isempty(get_directive_code_removal_code_actions("""
        f(x) = x  # jetls: expect-line=binding/unused/argument
        """, """
        f(x) = x + 1  # jetls: expect-line=binding/unused/argument
        """))
    @test isempty(get_directive_code_removal_code_actions("""
        # jetls: expect-next=control/unreachable,binding/undef/local
        f() = 1
        """, """
        # jetls: expect-next=binding/undef/local
        f() = 1
        """))
end

function get_orphaned_docstring_code_actions(text::AbstractString)
    filename = joinpath(@__DIR__, "test_code_action.jl")
    fi = JETLSCore.FileInfo(#=version=#0, text, filename)
    uri = filepath2uri(filename)
    diagnostics = JETLSCore.analyze_orphaned_docstrings!(
        LSP.Diagnostic[], uri, fi, JETLSCore.build_syntax_tree(fi))
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.orphaned_docstring_code_actions!(code_actions, uri, diagnostics)
    return code_actions, uri
end

@testset "orphaned docstring code actions" begin
    let text = """
            const x = 1
            \"\"\"
                foo()
            \"\"\"


            foo() = 1
            """
        (code_actions, uri) = get_orphaned_docstring_code_actions(text)
        @test length(code_actions) == 1
        action = only(code_actions)
        @test action.title == "Attach docstring to the following definition"
        @test action.isPreferred == true
        @test apply_code_action(text, action, uri) == """
            const x = 1
            \"\"\"
                foo()
            \"\"\"
            foo() = 1
            """
    end

    let text = """
            if cond
                \"\"\"
                    foo()
                \"\"\"
                function foo()
                end
            end
            """
        (code_actions, uri) = get_orphaned_docstring_code_actions(text)
        @test apply_code_action(text, only(code_actions), uri) == """
            if cond
                @doc \"\"\"
                    foo()
                \"\"\"
                function foo()
                end
            end
            """
    end

    let text = """
            module M
            foo() = 1
            raw\"\"\"
                bar()
            \"\"\"

            bar() = 1
            end
            """
        (code_actions, uri) = get_orphaned_docstring_code_actions(text)
        @test apply_code_action(text, only(code_actions), uri) == """
            module M
            foo() = 1
            @doc raw\"\"\"
                bar()
            \"\"\"
            bar() = 1
            end
            """
    end

    let text = "const x = 1\r\n\"doc\"\r\n\r\nfoo() = 1\r\n"
        (code_actions, uri) = get_orphaned_docstring_code_actions(text)
        @test apply_code_action(text, only(code_actions), uri) =="const x = 1\r\n\"doc\"\r\nfoo() = 1\r\n"
    end

    let (code_actions, _) = get_orphaned_docstring_code_actions("""
            const x = 1
            "doc"
            # comment
            foo() = 1
            function bar()
                "doc"
                nothing
            end
            """)
        @test isempty(code_actions)
    end
end

@testset "abstract Ref field code action" begin
    _, positions = JETLSCore.get_text_and_positions("""
        struct AAA
            x::│Ref│{Int}
        end
        """)
    ref_name_range = Range(; start = positions[1], var"end" = positions[2])
    diagnostic = Diagnostic(;
        range = JETLSCore.line_range(2),
        severity = DiagnosticSeverity.Hint,
        message = "`AAA` has abstract field `x::Ref{Int64}`",
        source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE,
        code = JETLSCore.DEFINITION_ABSTRACT_FIELD_CODE,
        data = AbstractRefFieldData(ref_name_range))
    uri = filepath2uri(joinpath(@__DIR__, "abstract-ref-field.jl"))
    code_actions = Union{CodeAction,Command}[]
    JETLSCore.abstract_ref_field_code_actions!(code_actions, uri, Diagnostic[diagnostic])

    action = only(code_actions)
    @test action.title == "Replace `Ref` with `Base.RefValue`"
    @test action.kind == CodeActionKind.QuickFix
    @test action.isPreferred === nothing
    @test only(action.diagnostics) === diagnostic
    edit = only(action.edit.changes[uri])
    @test edit.range == ref_name_range
    @test edit.newText == "Base.RefValue"
end

function missing_concretization_diagnostic(assignment_file::String)
    return Diagnostic(;
        range = JETLSCore.line_range(1),
        severity = DiagnosticSeverity.Error,
        message = "`USE_PULSE` is not concretized",
        source = JETLSCore.DIAGNOSTIC_SOURCE_SAVE,
        code = JETLSCore.CODE_LOADING_MISSING_CONCRETIZATION_CODE,
        data = MissingConcretizationData("USE_PULSE", "USE_PULSE = x_", assignment_file))
end

@testset HierarchicalTestSet "missing concretization code actions" begin
    @testset "`jetls_config_append_text` appends a new pattern" begin
        text = "foo = 1\n"
        appended = JETLSCore.jetls_config_append_text(text, "USE_PULSE = x_", "issue464.jl")
        parsed = TOML.parse(text * appended)
        pattern_config = only(parsed["full_analysis"]["concretization_patterns"])
        @test pattern_config["pattern"] == "USE_PULSE = x_"
        @test pattern_config["path"] == "issue464.jl"
    end

    @testset "`format_jetls_concretization_pattern` escapes special characters" begin
        pattern = "A\nB\t\u0001\\\"雪"
        path = "src/A\nB\t\u0001\\\"雪.jl"
        text = JETLSCore.format_jetls_concretization_pattern(pattern, path)
        parsed = TOML.parse(text)
        pattern_config = only(parsed["full_analysis"]["concretization_patterns"])
        @test pattern_config["pattern"] == pattern
        @test pattern_config["path"] == path
    end

    @testset "inline concretization pattern arrays are extended" begin
        configs = String[
            """
            [full_analysis]
            concretization_patterns = []
            """,
            """
            [full_analysis]
            concretization_patterns = [{ pattern = "OLD = x_" }]
            """,
            "note = '''concretization_patterns = []'''\n" *
                "[full_analysis]\n" *
                "concretization_patterns = [\n" *
                "    { pattern = \"OLD = x_\", path = \"old.jl\" },\n" *
                "]\n",
            """
            full_analysis = { concretization_patterns = [] }
            """,
            """
            [full_analysis]
            "concretization_patterns" = []
            """,
            "[full_analysis]\n\"concretization_\\u0070atterns\" = []\n",
            "full_analysis.concretization_patterns = [] # keep this comment\n",
            "# concretization_patterns = []\n" *
                "[full_analysis]\nconcretization_patterns = []\n",
            "[full_analysis]\nconcretization_patterns = [ # opening\n" *
                "    # existing entry\n    { pattern = \"OLD\" }, # keep\n]\n",
            "[full_analysis]\nconcretization_patterns = [ # empty\r\n" *
                "    # keep\r\n]\r\n",
            "note = \"雪😀\"\r\n" *
                "full_analysis = { concretization_patterns = [] } # preserved\r\n",
        ]
        for original in configs, encoding in (
                PositionEncodingKind.UTF8, PositionEncodingKind.UTF16,
                PositionEncodingKind.UTF32)
            before = TOML.parse(original)
            old_patterns = before["full_analysis"]["concretization_patterns"]
            edit = JETLSCore.jetls_config_inline_array_edit(
                original, "USE_PULSE = x_", "src/config.jl", encoding)::TextEdit
            updated = JETLSCore.apply_text_change(original, edit.range, edit.newText, encoding)
            parsed = TOML.parse(updated)
            patterns = parsed["full_analysis"]["concretization_patterns"]
            @test length(patterns) == length(old_patterns) + 1
            @test any(patterns) do config
                config["pattern"] == "USE_PULSE = x_" && config["path"] == "src/config.jl"
            end
            for line in split(original, '\n')
                startswith(line, '#') && @test occursin(line, updated)
            end
            if haskey(before, "note")
                @test parsed["note"] == before["note"]
            end
        end
    end

    @testset "inline array edits reject unsuitable input" begin
        for text in (
                "[full_analysis",
                "[full_analysis]\nconcretization_patterns = 1\n",
                "[[full_analysis.concretization_patterns]]\npattern = \"OLD\"\n",
                "[full_analysis]\nconcretization_patterns = [{pattern = \"NEW\", path = \"a.jl\"}]\n")
            @test JETLSCore.jetls_config_inline_array_edit(
                text, "NEW", "a.jl", PositionEncodingKind.UTF16) === nothing
        end
    end

    @testset "`jetls_config_append_text` skips already configured patterns" begin
        text = """
            [[full_analysis.concretization_patterns]]
            pattern = "USE_PULSE = x_"
            path = "issue464.jl"
            """
        @test JETLSCore.jetls_config_append_text(text, "USE_PULSE = x_", "issue464.jl") === nothing
    end

    @testset "existing config: append via `changes` fallback" begin
        mktempdir() do dir
            assignment_path = joinpath(dir, "config.jl")
            config_path = joinpath(dir, ".JETLSConfig.toml")
            write(assignment_path, "USE_PULSE = false\n")
            write(config_path, """
                [[full_analysis.concretization_patterns]]
                pattern = "OLD = x_"
                """)
            rootUri = filepath2uri(dir)
            withserver(; rootUri) do (; server)
                code_actions = Union{CodeAction,Command}[]
                JETLSCore.missing_concretization_code_actions!(
                    code_actions, server,
                    Diagnostic[missing_concretization_diagnostic(assignment_path)])
                action = only(code_actions)
                @test action.title ==
                    "Add `.JETLSConfig.toml` concretization pattern for `USE_PULSE`"
                edit = only(action.edit.changes[filepath2uri(config_path)])
                @test edit.range.start == edit.range.var"end"
                original = read(config_path, String)
                updated = JETLSCore.apply_text_change(
                    original, edit.range, edit.newText, server.state.encoding)
                parsed = TOML.parse(updated)
                patterns = parsed["full_analysis"]["concretization_patterns"]
                @test [config["pattern"] for config in patterns] == ["OLD = x_", "USE_PULSE = x_"]
                @test patterns[2]["path"] == "config.jl"

                dirty = original * "# unsaved\n"
                updated_dirty = JETLSCore.apply_text_change(
                    dirty, edit.range, edit.newText, server.state.encoding)
                @test occursin("# unsaved\n", updated_dirty)
            end
        end
    end

    @testset "existing config: edit inline array" begin
        mktempdir() do dir
            assignment_path = joinpath(dir, "config.jl")
            config_path = joinpath(dir, ".JETLSConfig.toml")
            original = """
                [full_analysis]
                concretization_patterns = []
                """
            write(assignment_path, "USE_PULSE = false\n")
            write(config_path, original)
            rootUri = filepath2uri(dir)
            withserver(; rootUri) do (; server)
                code_actions = Union{CodeAction,Command}[]
                JETLSCore.missing_concretization_code_actions!(
                    code_actions, server,
                    Diagnostic[missing_concretization_diagnostic(assignment_path)])
                action = only(code_actions)
                edit = only(action.edit.changes[filepath2uri(config_path)])
                updated = JETLSCore.apply_text_change(
                    original, edit.range, edit.newText, server.state.encoding)
                pattern_config = only(
                    TOML.parse(updated)["full_analysis"]["concretization_patterns"])
                @test pattern_config["pattern"] == "USE_PULSE = x_"
                @test pattern_config["path"] == "config.jl"
            end
        end
    end

    @testset "existing config: versioned edit for the synced document" begin
        mktempdir() do dir
            config_path = joinpath(dir, ".JETLSConfig.toml")
            config_uri = filepath2uri(config_path)
            original = """
                [[full_analysis.concretization_patterns]]
                pattern = "OLD = x_"
                """
            write(config_path, original)
            rootUri = filepath2uri(dir)
            capabilities = ClientCapabilities(;
                workspace = WorkspaceClientCapabilities(;
                    workspaceEdit = WorkspaceEditClientCapabilities(;
                        documentChanges = true)))
            withserver(; rootUri, capabilities) do (; server)
                JETLSCore.handle_DidOpenTextDocumentNotification(server,
                    make_DidOpenTextDocumentNotification(config_uri, original; languageId = "toml", version = 1))
                config_document = JETLSCore.get_config_document(server.state, config_uri)
                @test config_document.version == 1
                @test config_document.config_data == TOML.parse(original)

                live = original * "# unsaved\n"
                JETLSCore.handle_DidChangeTextDocumentNotification(server,
                    make_DidChangeTextDocumentNotification(config_uri, live, 2))
                config_document = JETLSCore.get_config_document(server.state, config_uri)
                @test config_document.version == 2
                @test config_document.text == live
                @test config_document.config_data == TOML.parse(live)

                edit = JETLSCore.jetls_config_workspace_edit(server, config_path, "USE_PULSE = x_", "issue464.jl")
                @test edit.changes === nothing
                document_edit = only(edit.documentChanges)::TextDocumentEdit
                @test document_edit.textDocument.uri == config_uri
                @test document_edit.textDocument.version == 2
                text_edit = only(document_edit.edits)
                updated = JETLSCore.apply_text_change(live, text_edit.range, text_edit.newText, server.state.encoding)
                @test startswith(updated, live)
                patterns = TOML.parse(updated)["full_analysis"]["concretization_patterns"]
                @test [config["pattern"] for config in patterns] == ["OLD = x_", "USE_PULSE = x_"]

                # The live document remains the edit target even after the file is
                # deleted on disk.
                rm(config_path)
                edit = JETLSCore.jetls_config_workspace_edit(server, config_path, "USE_PULSE = x_", "issue464.jl")
                document_edit = only(edit.documentChanges)::TextDocumentEdit
                @test document_edit.textDocument.version == 2

                invalid = "[full_analysis"
                JETLSCore.handle_DidChangeTextDocumentNotification(server,
                    make_DidChangeTextDocumentNotification(config_uri, invalid, 3))
                config_document = JETLSCore.get_config_document(server.state, config_uri)
                @test config_document.version == 3
                @test config_document.config_data === nothing
                @test JETLSCore.jetls_config_workspace_edit(server, config_path, "USE_PULSE = x_", "issue464.jl") === nothing

                JETLSCore.handle_DidCloseTextDocumentNotification(server,
                    make_DidCloseTextDocumentNotification(config_uri))
                @test JETLSCore.get_config_document(server.state, config_uri) === nothing
            end
        end
    end

    @testset "missing config: `CreateFile` edit" begin
        mktempdir() do dir
            script_path = joinpath(dir, "issue464.jl")
            write(script_path, "USE_PULSE = false\n")
            rootUri = filepath2uri(dir)
            capabilities = ClientCapabilities(;
                workspace = WorkspaceClientCapabilities(;
                    workspaceEdit = WorkspaceEditClientCapabilities(;
                        documentChanges = true,
                        resourceOperations = ResourceOperationKind.Ty[
                            ResourceOperationKind.Create])))
            withserver(; rootUri, capabilities) do (; server)
                code_actions = Union{CodeAction,Command}[]
                JETLSCore.missing_concretization_code_actions!(
                    code_actions, server,
                    Diagnostic[missing_concretization_diagnostic(script_path)])
                action = only(code_actions)
                @test action.title ==
                    "Create `.JETLSConfig.toml` concretization pattern for `USE_PULSE`"
                edit = action.edit
                @test edit.documentChanges !== nothing
                @test edit.documentChanges[1] isa CreateFile
                @test edit.documentChanges[2] isa TextDocumentEdit
                text_edit = only(edit.documentChanges[2].edits)
                parsed = TOML.parse(text_edit.newText)
                patterns = parsed["full_analysis"]["concretization_patterns"]
                pattern_config = only(patterns)
                @test pattern_config["pattern"] == "USE_PULSE = x_"
                @test pattern_config["path"] == "issue464.jl"
            end
        end
    end

    @testset "missing config: no edit without `CreateFile` support" begin
        mktempdir() do dir
            config_path = joinpath(dir, ".JETLSConfig.toml")
            rootUri = filepath2uri(dir)
            capabilities = ClientCapabilities(;
                workspace = WorkspaceClientCapabilities(;
                    workspaceEdit = WorkspaceEditClientCapabilities(;
                        documentChanges = true)))
            withserver(; rootUri, capabilities) do (; server)
                @test JETLSCore.jetls_config_workspace_edit(
                    server, config_path, "USE_PULSE = x_", "issue464.jl") === nothing
            end
        end
    end

    @testset "external assignment: no code action" begin
        mktempdir() do dir
            workspace = joinpath(dir, "workspace")
            mkpath(workspace)
            assignment_path = joinpath(dir, "config.jl")
            write(assignment_path, "USE_PULSE = false\n")
            write(joinpath(workspace, ".JETLSConfig.toml"), "")
            rootUri = filepath2uri(workspace)
            withserver(; rootUri) do (; server)
                @test isnothing(JETLSCore.concretization_pattern_path_for_code_action(
                    server, assignment_path))
                code_actions = Union{CodeAction,Command}[]
                JETLSCore.missing_concretization_code_actions!(
                    code_actions, server,
                    Diagnostic[missing_concretization_diagnostic(assignment_path)])
                @test isempty(code_actions)
            end
        end
    end
end

end # module test_code_action
