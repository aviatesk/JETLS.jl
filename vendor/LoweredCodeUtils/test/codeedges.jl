module codeedges

using LoweredCodeUtils
using LoweredCodeUtils.JuliaInterpreter
using LoweredCodeUtils: CC
using LoweredCodeUtils: callee_matches, exclude_named_typedefs, is_defaultctors_call, istypedef
using JuliaInterpreter: is_global_ref, is_quotenode
using Test

function hastrackedexpr(@nospecialize(stmt))
    haseval = false
    if isa(stmt, Expr)
        if stmt.head === :call
            f = stmt.args[1]
            haseval = f === :eval || (callee_matches(f, Base, :getproperty) && is_quotenode(stmt.args[2], :eval))
            callee_matches(f, Core, :_typebody!) && return true, haseval
            callee_matches(f, Core, :_setsuper!) && return true, haseval
            LoweredCodeUtils.is_define_method_ref(f) && return true, haseval
            f === :include && return true, haseval
        elseif stmt.head === :thunk
            any(s->any(hastrackedexpr(s)), stmt.args[1].code) && return true, haseval
        elseif stmt.head === :method
            return true, haseval
        end
    end
    return false, haseval
end

function minimal_evaluation(predicate, src::Core.CodeInfo, edges::CodeEdges; kwargs...)
    isrequired = fill(false, length(src.code))
    for (i, stmt) in enumerate(src.code)
        if !isrequired[i]
            isrequired[i], haseval = predicate(stmt)
            if haseval
                isrequired[edges.succs[i]] .= true
            end
        end
    end
    # All tracked expressions are marked. Now add their dependencies.
    lines_required!(isrequired, src, edges; kwargs...)
    return isrequired
end

function allmissing(mod::Module, names)
    for name in names
        isdefined(mod, name) && return false
    end
    return true
end

module ModEval end

module ModSelective end

@testset "CodeEdges" begin
    ex = quote
        x = 1
        y = x+1
        a = sin(0.3)
        z = x^2 + y
        k = rand()
        b = 2*a + 5
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    # Check that the result of direct evaluation agrees with selective evaluation
    Core.eval(ModEval, ex)
    isrequired = lines_required(GlobalRef(ModSelective, :x), src, edges)
    # there is too much diversity in lowering across Julia versions to make it useful to test `sum(isrequired)`
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.x === ModEval.x
    @test allmissing(ModSelective, (:y, :z, :a, :b, :k))
    @test !allmissing(ModSelective, (:x, :y))    # add :y here to test the `all` part of the test itself
    # To evaluate z we need to do all the computations for y
    isrequired = lines_required(GlobalRef(ModSelective, :z), src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.y === ModEval.y
    @test ModSelective.z === ModEval.z
    @test allmissing(ModSelective, (:a, :b, :k))    # ... but not a and b
    isrequired = lines_required(length(src.code)-1, src, edges)  # this should be the assignment of b
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.a === ModEval.a
    @test ModSelective.b === ModEval.b
    # Test that we get two separate evaluations of k
    @test allmissing(ModSelective, (:k,))
    isrequired = lines_required(GlobalRef(ModSelective, :k), src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.k != ModEval.k

    @static if isdefined(Test, Symbol("@with_testset"))
        let src = Meta.lower(@__MODULE__, :(@testset begin f() = 1 end)).args[1]
            enteridx = findfirst(src.code) do stmt
                stmt isa Core.EnterNode && isdefined(stmt, :scope)
            end
            @test enteridx !== nothing
            if enteridx !== nothing
                scope = (src.code[enteridx]::Core.EnterNode).scope
                @test scope isa Core.SSAValue
                if scope isa Core.SSAValue
                    links = LoweredCodeUtils.CodeLinks(@__MODULE__, src)
                    @test scope.id in links.ssapreds[enteridx].ssas
                    @test enteridx in links.ssasuccs[scope.id].ssas
                end
            end
        end
    end

    # Control-flow
    ex = quote
        flag2 = true
        z2 = 15
        if flag2
            x2 = 5
            a2 = 1
        else
            y2 = 7
            a2 = 2
        end
        a2
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = lines_required(GlobalRef(ModSelective, :a2), src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    Core.eval(ModEval, ex)
    @test ModSelective.a2 === ModEval.a2 == 1
    @test allmissing(ModSelective, (:z2, :x2, :y2))
    # Now do it for the other branch, to make sure it's really sound.
    # Also switch up the order of the assignments inside each branch.
    ex = quote
        flag3 = false
        z3 = 15
        if flag3
            a3 = 1
            x3 = 5
        else
            a3 = 2
            y3 = 7
        end
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = lines_required(GlobalRef(ModSelective, :a3), src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    Core.eval(ModEval, ex)
    @test ModSelective.a3 === ModEval.a3 == 2
    @test allmissing(ModSelective, (:z3, :x3, :y3))
    # ensure we mark all needed control-flow for loops and conditionals,
    # and don't fall-through incorrectly
    ex = quote
        valcf = 0
        for i = 1:5
            global valcf
            if valcf < 4
                valcf += 1
            end
        end
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = lines_required(GlobalRef(ModSelective, :valcf), src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.valcf == 4

    ex = quote
        if Sys.iswindows()
             const ONLY_ON_WINDOWS = true
        end
        c_os = if Sys.iswindows()
            ONLY_ON_WINDOWS
        else
            false
        end
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = lines_required(GlobalRef(ModSelective, :c_os), src, edges)
    @test sum(isrequired) >= length(isrequired) - 3
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    Core.eval(ModEval, ex)
    @test ModSelective.c_os === ModEval.c_os == Sys.iswindows()

    # Capturing dependencies of an `@eval` statement
    interpT = Expr(:$, :T)   # $T that won't get parsed during file-loading
    ex = quote
        foo() = 0
        for T in (Float32, Float64)
            @eval feval1(::$interpT) = 1
        end
        bar() = 1
    end
    Core.eval(ModEval, ex)
    @test ModEval.foo() == 0
    @test ModEval.bar() == 1
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    # Mark just the load of Core.eval (or, with JuliaLowering, the call of its
    # `at_eval_hook`, which `@eval` lowers to)
    function haseval(stmt)
        isa(stmt, Expr) || return false
        JuliaInterpreter.hasarg(isequal(:eval), stmt.args) && return true
        stmt.head === :(=) && (stmt = stmt.args[2])
        Meta.isexpr(stmt, :call) || return false
        f = stmt.args[1]
        return is_quotenode(f, Core.eval) || (isa(f, Function) && nameof(f) === :at_eval_hook)
    end
    isrequired = map(haseval, src.code)
    @test sum(isrequired) == 1
    isrequired[edges.succs[findfirst(isrequired)]] .= true   # add lines that use Core.eval
    lines_required!(isrequired, src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.feval1(1.0f0) == 1
    @test ModSelective.feval1(1.0)   == 1
    @test_throws MethodError ModSelective.feval1(1)
    @test_throws UndefVarError ModSelective.foo()
    @test_throws UndefVarError ModSelective.bar()
    # Run test from the docs
    # Lowered code isn't very suitable to jldoctest (it can vary with each Julia version),
    # so better to run it here
    ex = quote
        s11 = 0
        k11 = 5
        for i = 1:3
            global s11, k11
            s11 += rand(1:5)
            k11 += i
        end
    end
    frame = Frame(ModSelective, ex)
    JuliaInterpreter.finish_and_return!(frame, #=istoplevel=#true)
    @test ModSelective.k11 == 11
    @test 3 <= ModSelective.s11 <= 15
    Core.eval(ModSelective, :(k11 = 0; s11 = -1))
    edges = CodeEdges(ModSelective, frame.framecode.src)
    isrequired = lines_required(GlobalRef(ModSelective, :s11), frame.framecode.src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.k11 == 0
    @test 3 <= ModSelective.s11 <= 15

    # Final block is not a `return`: Need to use `controller::SelectiveEvalController` explicitly
    ex = quote
        x = 1
        yy = 7
        @label loop
        x += 1
        x < 5 || return yy
        @goto loop
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    controller = SelectiveEvalController()
    isrequired = lines_required(GlobalRef(ModSelective, :x), src, edges, controller)
    selective_eval_fromstart!(
        LoweredCodeUtils.RecursiveInterpreter(), frame, isrequired, controller, true)
    @test ModSelective.x == 5
    @test !isdefined(ModSelective, :yy)

    # A controller can be reused for a different slice of the same source.
    # Its shortcuts and termination points must describe only the latest slice.
    let mod = Module(:ModReusedController)
        ex = quote
            flag = true
            if flag
                x = 1
            else
                x = 2
            end
            y = 3
        end
        src = Meta.lower(mod, ex).args[1]
        edges = CodeEdges(mod, src)
        controller = SelectiveEvalController()
        lines_required(GlobalRef(mod, :y), src, edges, controller)
        isrequired = lines_required(GlobalRef(mod, :x), src, edges, controller)
        selective_eval_fromstart!(
            LoweredCodeUtils.RecursiveInterpreter(), Frame(mod, src),
            isrequired, controller, true)
        @test @invokelatest(mod.x) == 1
        @test !@invokelatest(isdefined(mod, :y))
    end

    # Inactive statements at the beginning of a terminal block shouldn't terminate
    # selective evaluation before later required statements in the same block.
    let mod = Module(:ModTerminationPointAfterRequired)
        Core.eval(mod, :(hits = Int[]))
        ex = quote
            if Base.inferencebarrier(true)
                branch_value = 1
            end
            push!(hits, 1) # should not be called
            push!(hits, 2)
        end
        frame = Frame(mod, ex)
        src = frame.framecode.src
        edges = CodeEdges(mod, src)
        controller = SelectiveEvalController()
        isrequired = fill(false, length(src.code))
        targetidx = findlast(stmt -> Meta.isexpr(stmt, :call), src.code) # the second push!
        isrequired[targetidx] = true
        lines_required!(isrequired, Set((GlobalRef(mod, :branch_value),)), src, edges, controller)
        selective_eval_fromstart!(LoweredCodeUtils.RecursiveInterpreter(), frame, isrequired, controller, true)
        @test @invokelatest(mod.branch_value) == 1
        @test @invokelatest(mod.hits) == [2]
    end

    # A reused frame may contain an SSA value at an inactive termination point.
    # Return the value from this selective run, not that stale value.
    let mod = Module(:ModGetReturnAtTerminationPoint)
        ex = quote
            a = 1
            sin(0.3)
        end
        frame = Frame(mod, ex)
        JuliaInterpreter.finish!(frame, #=istoplevel=#true)  # first run: all ssavalues get stored
        src = frame.framecode.src
        edges = CodeEdges(mod, src)
        controller = SelectiveEvalController()
        isrequired = lines_required(GlobalRef(mod, :a), src, edges, controller)
        ret = selective_eval_fromstart!(
            LoweredCodeUtils.RecursiveInterpreter(), frame, isrequired, controller, true)
        @test frame.pc ∈ controller.termination_points
        @test isassigned(frame.framedata.ssavalues, frame.pc)
        @test ret === nothing
    end

    # When the final executed statement does store an SSA value, return that value
    # even if execution subsequently skips to an inactive return statement.
    let mod = Module(:ModGetLastExecutedValue)
        src = Meta.lower(mod, quote
            Base.identity(42)
            Base.identity(99)
        end).args[1]
        isrequired = falses(length(src.code))
        isrequired[1] = true
        frame = Frame(mod, src)
        ret = selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
        @test isassigned(frame.framedata.ssavalues, 1)
        @test ret === frame.framedata.ssavalues[1]
    end

    # Requiring one type definition must not mark an unrelated one that follows it.
    # (On Julia ≤1.11 the lowered blocks of two consecutive `abstract type`s are
    # adjacent, and a loop-control bug in `add_typedefs!` marked the second block
    # in full whenever the first one was required.)
    let mod = Module(:ModConsecutiveTypedefs)
        lwr = Meta.lower(mod, quote
            abstract type AbsA end
            abstract type AbsB end
        end)
        src = lwr.args[1]
        blocks, names = LoweredCodeUtils.find_typedefs(src)
        @test names == [:AbsA, :AbsB]
        edges = CodeEdges(mod, src)
        isrequired = lines_required(first(blocks[1]) + 1, src, edges)
        @test !any(isrequired[blocks[2]])
        selective_eval_fromstart!(Frame(mod, src), isrequired, #=istoplevel=#true)
        @test @invokelatest(isdefined(mod, :AbsA))
        @test !@invokelatest(isdefined(mod, :AbsB))
    end

    # Julia 1.12+ lowers default constructors to a single `_defaultctors` call.
    # Requiring the type definition must require that call too.
    let mod = Module(:ModRequiredDefaultConstructors)
        src = Meta.lower(mod, :(struct WithDefaultConstructor; value; end)).args[1]
        edges = CodeEdges(mod, src)
        isrequired = lines_required!(istypedef.(src.code), src, edges)
        ctorpc = findfirst(is_defaultctors_call, src.code)
        @static if VERSION >= v"1.12-"
            @test ctorpc !== nothing
            @test isrequired[ctorpc]
        end
        selective_eval_fromstart!(Frame(mod, src), isrequired, #=istoplevel=#true)
        T = @invokelatest(mod.WithDefaultConstructor)
        value = Base.invokelatest(T, 7)
        @test value.value == 7
    end

    # Control-flow in an abstract type definition
    ex = :(abstract type StructParent{T, N} <: AbstractArray{T, N} end)
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    # Check that the StructParent name is discovered everywhere it is used
    isrequired = minimal_evaluation(hastrackedexpr, src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test supertype(ModSelective.StructParent) === AbstractArray
    # Also check redefinition (it's OK when the definition doesn't change)
    Core.eval(ModEval, ex)
    frame = Frame(ModEval, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModEval, src)
    isrequired = minimal_evaluation(hastrackedexpr, src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test supertype(ModEval.StructParent) === AbstractArray

    # Finding all dependencies in a struct definition
    # Nonparametric
    ex = :(struct NoParam end)
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = minimal_evaluation(src, edges) do @nospecialize stmt
        # initially mark only the constructor
        @static if VERSION ≥ v"1.12-"
            return (is_defaultctors_call(stmt), false)
        else
            return (LoweredCodeUtils.ismethod_with_name(src, stmt, "NoParam"), false)
        end
    end
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    let NoParam = @invokelatest ModSelective.NoParam
        @test isa(NoParam(), NoParam)
    end

    # Requiring a type definition must include its generated default constructors.
    @static if VERSION ≥ v"1.12-"
        let mod = Module(:ModRequiredDefaultConstructors)
            src = Meta.lower(mod, quote
                struct WithDefaultConstructor
                    value
                end
                struct UnrelatedDefaultConstructor
                    value
                end
            end).args[1]
            edges = CodeEdges(mod, src)
            isrequired = lines_required(findfirst(istypedef, src.code), src, edges)
            ctorpcs = findall(is_defaultctors_call, src.code)
            @test length(ctorpcs) == 2
            @test isrequired[first(ctorpcs)]
            @test !isrequired[last(ctorpcs)]
            selective_eval_fromstart!(Frame(mod, src), isrequired, true)
            T = @invokelatest mod.WithDefaultConstructor
            value = Base.invokelatest(T, 7)
            @test value.value == 7
            @test !isdefined(mod, :UnrelatedDefaultConstructor)
        end
    end

    # Parametric
    ex = quote
        struct Struct{T} <: StructParent{T,1}
            x::Vector{T}
        end
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = minimal_evaluation(src, edges) do @nospecialize stmt
        # initially mark only the constructor
        @static if VERSION ≥ v"1.12-"
            return (is_defaultctors_call(stmt), false)
        else
            return (LoweredCodeUtils.ismethod_with_name(src, stmt, "Struct"), false)
        end
    end
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    let Struct = @invokelatest ModSelective.Struct
        @test isa(Struct([1,2,3]), Struct{Int})
    end

    # Keyword constructor (this generates :copyast expressions)
    ex = quote
        struct KWStruct
            x::Int
            y::Float32
            z::String
            function KWStruct(; x::Int=1, y::Float32=1.0f0, z::String="hello")
                return new(x, y, z)
            end
        end
    end
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = minimal_evaluation(@nospecialize(stmt)->(LoweredCodeUtils.ismethod3(stmt),false), src, edges)  # initially mark only the constructor
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    kws = ModSelective.KWStruct(y=5.0f0)
    @test kws.y === 5.0f0

    # Anonymous functions
    ex = :(max_values(T::Union{map(X -> Type{X}, Base.BitIntegerSmall_types)...}) = 1 << (8*sizeof(T)))
    frame = Frame(ModSelective, ex)
    src = frame.framecode.src
    edges = CodeEdges(ModSelective, src)
    isrequired = fill(false, length(src.code))
    let j = length(src.code) - 1
        while !LoweredCodeUtils.ismethod3(src.code[j])
            j -= 1
        end
        @assert LoweredCodeUtils.ismethod3(src.code[j])
        isrequired[j] = true
    end
    lines_required!(isrequired, src, edges)
    selective_eval_fromstart!(frame, isrequired, #=istoplevel=#true)
    @test ModSelective.max_values(Int16) === 65536

    # Avoid redefining types
    let isrequired
        ex = quote
            struct MyNewType
                x::Int
                MyNewType(y::Int) = new(y)
            end
        end
        Core.eval(ModEval, ex)
        frame = Frame(ModEval, ex)
        src = frame.framecode.src
        edges = CodeEdges(ModEval, src)
        isrequired = minimal_evaluation(@nospecialize(stmt)->(LoweredCodeUtils.ismethod3(stmt),false), src, edges; norequire=exclude_named_typedefs(src))  # initially mark only the constructor
        bbs = CC.compute_basic_blocks(src.code)
        for (iblock, block) in enumerate(bbs.blocks)
            r = LoweredCodeUtils.rng(block)
            if iblock == length(bbs.blocks)
                @test any(idx->isrequired[idx], r)
            else
                @test !any(idx->isrequired[idx], r)
            end
        end
    end

    # https://github.com/timholy/Revise.jl/issues/538
    thk = Meta.lower(ModEval, quote
        try
            global function revise538(x::Float32)
                println("F32")
            end
        catch e
            println("caught error")
        end
    end)
    src = thk.args[1]
    edges = CodeEdges(ModEval, src)
    lr = lines_required(GlobalRef(ModEval, :revise538), src, edges)
    selective_eval_fromstart!(Frame(ModEval, src), lr, #=istoplevel=#true)
    @test isdefined(ModEval, :revise538) && isempty(methods(ModEval.revise538)) # function is defined, method is not

    # https://github.com/timholy/Revise.jl/issues/599
    thk = Meta.lower(Main, quote
        mutable struct A
            x::Int
            A(x) = new(f(x))
            f(x) = x^2
        end
    end)
    src = thk.args[1]
    edges = CodeEdges(Main, src)
    idx = findfirst(LoweredCodeUtils.ismethod, src.code)
    lr = lines_required(idx, src, edges; norequire=exclude_named_typedefs(src))
    idx = findfirst(@nospecialize(stmt)->Meta.isexpr(stmt, :(=)) && Meta.isexpr(stmt.args[2], :call) && is_global_ref(stmt.args[2].args[1], Core, :Box), src.code)
    @test lr[idx]
    # but make sure we don't break primitivetype & abstracttype (https://github.com/timholy/Revise.jl/pull/611)
    thk = Meta.lower(Main, quote
        primitive type WindowsRawSocket sizeof(Ptr) * 8 end
    end)
    src = thk.args[1]
    idx = findfirst(istypedef, src.code)
    r = LoweredCodeUtils.typedef_range(src, idx)
    # 1 before :latestworld, 2 after
    @test (length(src.code) - last(r)) in (1, 2)

    @testset "Display" begin
        # worth testing because this has proven quite crucial for debugging and
        # ensuring that these structures are as "self-documenting" as possible.
        io = IOBuffer()
        l = LoweredCodeUtils.Links(Int[], [3, 5], LoweredCodeUtils.GlobalRef[GlobalRef(Main, :hello)])
        show(io, l)
        str = String(take!(io))
        @test occursin('∅', str)
        @test !occursin("GlobalRef", str)
        # CodeLinks
        ex = quote
            s = 0.0
            for i = 1:5
                global s
                s += rand()
            end
            return s
        end
        lwr = Meta.lower(Main, ex)
        src = lwr.args[1]
        cl = LoweredCodeUtils.CodeLinks(Main, src)
        show(io, cl)
        str = String(take!(io))
        @test occursin(r"slot 1:\n  preds: ssas: \[\d+, \d+\], slots: ∅, names: ∅;\n  succs: ssas: \[\d+, \d+, \d+\], slots: ∅, names: ∅;\n  assign @: \[\d+, \d+\]", str)
        @test occursin(r"succs: ssas: ∅, slots: \[\d+\], names: ∅;", str)
        LoweredCodeUtils.print_with_code(io, src, cl)
        str = String(take!(io))
        @test occursin(r"slot 1:\n  preds: ssas: \[\d+, \d+\], slots: ∅, names: ∅;\n  succs: ssas: \[\d+, \d+, \d+\], slots: ∅, names: ∅;\n  assign @: \[\d+, \d+\]", str)
        @test occursin("# see name Main.s", str)
        @test occursin("# see slot 1", str)
        # CodeEdges
        edges = CodeEdges(Main, src)
        show(io, edges)
        LoweredCodeUtils.print_with_code(io, src, edges)
        # Works with Frames too
        frame = Frame(ModSelective, ex)
        edges = CodeEdges(ModSelective, frame.framecode.src)
        LoweredCodeUtils.print_with_code(io, frame, edges)
        _ = String(take!(io))

        # display slot names
        ex = :(let
            s = 0.0
            for i = 1:5
                s += rand()
            end
            return s
        end)
        lwr = Meta.lower(Main, ex)
        src = lwr.args[1]
        LoweredCodeUtils.print_with_code(io, src, trues(length(src.code)))
        str = String(take!(io))
        @test count("s = ", str) == 2
        @test count("i = ", str) == 1
    end
end

@testset "selective interpretation of toplevel definitions" begin
    function check_toplevel_definition_interprete(ex, defs, undefs)
        m = Module(:LoweredCodeUtilsTestMock)
        lwr = Meta.lower(m, ex)
        src = first(lwr.args)
        stmts = src.code
        edges = CodeEdges(m, src)

        isrq = lines_required!(istypedef.(stmts), src, edges)
        frame = Frame(m, src)
        selective_eval_fromstart!(frame, isrq, #=toplevel=#true)

        for def in defs; @test @invokelatest(isdefined(m, def)); end
        for undef in undefs; @test !@invokelatest(isdefined(m, undef)); end
    end

    @testset "case: $(i), interpret: $(defs), ignore $(undefs)" for (i, ex, defs, undefs) in (
            (1, :(abstract type Foo end), (:Foo,), ()),

            (2, :(struct Foo end), (:Foo,), ()),

            (3, quote
                struct Foo
                    val
                end
            end, (:Foo,), ()),

            (4, quote
                struct Foo{T}
                    val::T
                    Foo(v::T) where {T} = new{T}(v)
                end
            end, (:Foo,), ()),

            (5, :(primitive type Foo 32 end), (:Foo,), ()),

            (6, quote
                abstract type Foo end
                struct Foo1 <: Foo end
                struct Foo2 <: Foo end
            end, (:Foo, :Foo1, :Foo2), ()),

            (7, quote
                struct Foo
                    v
                    Foo(f) = new(f())
                end

                foo = Foo(()->throw("don't interpret me"))
            end, (:Foo,), (:foo,)),

            # https://github.com/JuliaDebug/LoweredCodeUtils.jl/issues/47
            (8, quote
                struct Foo
                    b::Bool
                    Foo(b) = new(b)
                end

                foo = Foo(false)
            end, (:Foo,), (:foo,)),

            # https://github.com/JuliaDebug/LoweredCodeUtils.jl/pull/48
            # we shouldn't make `add_links!` recur into `QuoteNode`, otherwise the variable
            # `bar` will be selected as a requirement for `Bar1` (, which has "bar" field)
            (9, quote
                abstract type Bar end
                struct Bar1 <: Bar
                    bar
                end

                r = (throw("don't interpret me"); rand(10000000000000000))
                bar = Bar1(r)
                show(bar)
            end, (:Bar, :Bar1), (:r, :bar))
        )

        check_toplevel_definition_interprete(ex, defs, undefs)
    end
end

# Typegroup blocks (Julia versions where `Core.resolve_typegroup` exists).
# Ordinary structs also lower through the typegroup mechanism on Julia ≥ 1.14
# and are covered by the cases above; this checks a multi-type group, which has
# no leading `global` marker and defines several names from one statement range.
@static if isdefined(Core, :resolve_typegroup)
    @testset "typegroup blocks" begin
        m = Module(:TypegroupMock)
        ex = Expr(:typegroup, Expr(:block,
            :(struct TGA; b::Union{TGB,Nothing}; end),
            :(struct TGB; a::TGA; end)))
        lwr = Meta.lower(m, ex)
        if lwr isa Expr && lwr.head === :thunk &&
                any(LoweredCodeUtils.is_resolve_typegroup_call, (first(lwr.args)::Core.CodeInfo).code)
            src = first(lwr.args)::Core.CodeInfo
            edges = CodeEdges(m, src)
            idx = findfirst(LoweredCodeUtils.is_resolve_typegroup_call, src.code)
            @test istypedef(src.code[idx])
            blocks, names = LoweredCodeUtils.find_typedefs(src)
            @test names == [:TGA, :TGB]
            @test length(blocks) == 2 && blocks[1] == blocks[2]
            isrq = lines_required!(istypedef.(src.code), src, edges)
            selective_eval_fromstart!(Frame(m, src), isrq, #=istoplevel=#true)
            @test @invokelatest(isdefined(m, :TGA))
            @test @invokelatest(isdefined(m, :TGB))
            @test @invokelatest(fieldtype(m.TGB, :a)) === @invokelatest(m.TGA)
        end
    end
end

@testset "skipped :latestworld still advances the world" begin
    # Selective evaluation skips the `:latestworld` statements it does not select, e.g.
    # the one after the anonymous function of `max_values` in the "CodeEdges" tests above,
    # which then fail on JuliaInterpreter versions that advance the world of top-level code
    # only at `:latestworld`.
    m = Module(:SkippedLatestworld)
    world = Base.get_world_counter()
    Core.eval(m, :(defined_after = 1))
    lwsrc = (Meta.lower(m, :(global gl = 1; gl))::Expr).args[1]::Core.CodeInfo
    lwidx = findfirst(stmt -> Meta.isexpr(stmt, :latestworld), lwsrc.code)
    if lwidx !== nothing
        frame = Frame(m, lwsrc; world)
        frame.pc = lwidx
        LoweredCodeUtils.next_or_nothing!(frame)
        @test frame.pc == lwidx + 1
        @test frame.world > world
    end
end

@static if isdefined(Core.IR, :EnterNode)
    @testset "required `EnterNode`s are exited" begin
        let mod = Module(:ModExitScope)
            Core.eval(mod, :(const sv = Base.ScopedValues.ScopedValue(0)))
            src = Meta.lower(mod, quote
                Base.ScopedValues.@with sv => 1 begin
                    global inside = sv[]
                end
                global outside = sv[]
            end).args[1]
            edges = CodeEdges(mod, src)
            controller = SelectiveEvalController()
            objs = Set((GlobalRef(mod, :inside), GlobalRef(mod, :outside)))
            isrequired = lines_required!(falses(length(src.code)), objs, src, edges, controller)
            selective_eval_fromstart!(
                LoweredCodeUtils.RecursiveInterpreter(), Frame(mod, src),
                isrequired, controller, true)
            @test @invokelatest(mod.inside) == 1
            @test @invokelatest(mod.outside) == 0
        end

        # A handler left entered would catch the error of `y`, and run it again
        let mod = Module(:ModExitHandler)
            Core.eval(mod, quote
                hits = Symbol[]
                boom() = (push!(hits, :boom); error("boom"))
            end)
            src = Meta.lower(mod, quote
                try
                    global x = 1
                catch
                    global caught = true
                end
                global y = boom()
            end).args[1]
            edges = CodeEdges(mod, src)
            controller = SelectiveEvalController()
            objs = Set((GlobalRef(mod, :x), GlobalRef(mod, :y)))
            isrequired = lines_required!(falses(length(src.code)), objs, src, edges, controller)
            @test_throws ErrorException selective_eval_fromstart!(
                LoweredCodeUtils.RecursiveInterpreter(), Frame(mod, src),
                isrequired, controller, true)
            @test @invokelatest(mod.x) == 1
            @test @invokelatest(mod.hits) == [:boom]
            @test !@invokelatest(isdefined(mod, :caught))
        end
    end
end

end # module codeedges
