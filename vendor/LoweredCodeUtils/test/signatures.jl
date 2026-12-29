module Signatures

using LoweredCodeUtils
using InteractiveUtils
using CodeTracking: MethodInfoKey
using JuliaInterpreter
using Core: CodeInfo
using Pkg: Pkg
using Test

module Lowering
using Parameters
struct Caller end
struct Gen{T} end
end

# Stuff for https://github.com/timholy/Revise.jl/issues/422
module Lowering422
const LVec{N, T} = NTuple{N, Base.VecElement{T}}
const LT{T} = Union{LVec{<:Any, T}, T}
const FloatingTypes = Union{Float32, Float64}
end

# Stuff for https://github.com/timholy/Revise.jl/issues/706
module Lowering706
ran = Ref(0)
end

# Stuff for testing signature resolution when the calling task runs in an older world age
# than the one the method was defined in (Revise drives signature extraction pinned to its
# frozen `__init__` world via `invoke_in_world`; see Revise issue #552).
module LoweringWorldAge
function fworld end   # forward-declare the binding so it predates the world snapshot taken in the test
end

# A function whose methods cover, but do not equal, those of a definition not yet evaluated
module LoweringCovered
covered(x; k = 1) = 1
end

# For a copy of Base's `merge` of NamedTuples, defined with the lowering in use: Base's own was
# lowered while bootstrapping, by flisp even where JuliaLowering lowers what follows, and the
# two do not make the same generator for it
module NamedTupleMerge end

# Extract signatures from `ex`. Both this and `extract_signatures_in_world` are defined at top
# level (not as closures at the call site) so they predate the world snapshot taken in the test
# and are reachable by `invoke_in_world`.
function collect_signatures(mod::Module, ex::Expr)
    frame = Frame(mod, ex)
    sigs = MethodInfoKey[]
    methoddefs!(sigs, frame; define=false)
    return sigs
end
extract_signatures_in_world(mod::Module, ex::Expr, w::UInt) =
    Base.invoke_in_world(w, collect_signatures, mod, ex)

function bodymethtest0(x)
    y = 2x
    y + x
end
bodymethtest1(x, y=1; z="hello") = 1
bodymethtest2(x, y=Dict(1=>2); z="hello") = 2
bodymethtest3(x::T, y=Dict(1=>2); z="hello") where T<:AbstractFloat = 3
# No kw but has optional args
bodymethtest4(x, y=1) = 4
bodymethtest5(x, y=Dict(1=>2)) = 5

@testset "Signatures" begin
    signatures = MethodInfoKey[]
    newcode = CodeInfo[]
    for ex in (:(f(x::Int8; y=0) = y),
               :(f(x::Int16; y::Int=0) = 2),
               :(f(x::Int32; y="hello", z::Int=0) = 3),
               :(f(x::Int64;) = 4),
               :(f(x::Array{Float64,K}; y::Int=0) where K = K),
               # Keyword-arg functions that have an anonymous function inside
               :(fanon(list; sorted::Bool=true,) = sorted ? sort!(list, by=x->abs(x)) : list),
               # Keyword & default positional args
               :(g(x, y="hello"; z::Int=0) = 1),
               # Return type annotations
               :(annot(x, y; z::Bool=false,)::Nothing = nothing),
               # Generated methods
               quote
                   @generated function h(x)
                       if x <: Integer
                           return :(x ^ 2)
                       else
                           return :(x)
                       end
                   end
               end,
               quote
                   function h(x::Int, y)
                       if @generated
                           return y <: Integer ? :(x*y) : :(x+y)
                       else
                           return 2x+3y
                       end
                   end
               end,
               :(@generated genkw(; b=2) = nothing),  # https://github.com/timholy/Revise.jl/issues/290
               # Generated constructors
               quote
                   function Gen{T}(x) where T
                       if @generated
                           return T <: Integer ? :(x^2) : :(2x)
                       else
                           return 7x
                       end
                   end
               end,
               # Conditional methods
               quote
                   if 0.8 > 0.2
                       fctrue(x) = 1
                   else
                       fcfalse(x) = 1
                   end
               end,
               # Call methods
               :((::Caller)(x::String) = length(x)),
               )
        Core.eval(Lowering, ex)
        frame = Frame(Lowering, ex)
        rename_framemethods!(frame)
        methoddefs!(signatures, frame; define=false)
        push!(newcode, frame.framecode.src)
    end

    # Manually add the signature for the Caller constructor, since that was defined
    # outside of manual lowering
    push!(signatures, MethodInfoKey(nothing, Tuple{Type{Lowering.Caller}}))

    nms = names(Lowering; all=true)
    modeval, modinclude = getfield(Lowering, :eval), getfield(Lowering, :include)
    failed = []
    for fsym in nms
        f = getfield(Lowering, fsym)
        isa(f, Base.Callable) || continue
        (f === modeval || f === modinclude) && continue
        for m in methods(f)
            if MethodInfoKey(nothing, m.sig) ∉ signatures
                push!(failed, m.sig)
            end
        end
    end
    @test isempty(failed)
    # Ensure that all names are properly resolved
    for code in newcode
        Core.eval(Lowering, code)
    end
    nms2 = names(Lowering; all=true)
    @test nms2 == nms
    @test Lowering.f(Int8(0)) == 0
    @test Lowering.f(Int8(0); y="LCU") == "LCU"
    @test Lowering.f(Int16(0)) == Lowering.f(Int16(0), y=7) == 2
    @test Lowering.f(Int32(0)) == Lowering.f(Int32(0); y=22) == Lowering.f(Int32(0); y=:cat, z=5) == 3
    @test Lowering.f(Int64(0)) == 4
    @test Lowering.f(rand(3,3)) == Lowering.f(rand(3,3); y=5) == 2
    @test Lowering.fanon([1,3,-2]) == [1,-2,3]
    @test Lowering.g(0) == Lowering.g(0,"LCU") == Lowering.g(0; z=5) == Lowering.g(0,"LCU"; z=5) == 1
    @test Lowering.annot(0,0) === nothing
    @test Lowering.h(2) == 4
    @test Lowering.h(2.0) == 2.0
    @test Lowering.h(2, 3) == 6
    @test Lowering.h(2, 3.0) == 5.0
    @test Lowering.fctrue(0) == 1
    @test_throws UndefVarError Lowering.fcfalse(0)
    @test (Lowering.Caller())("Hello, world") == 12
    g = Lowering.Gen{Float64}
    @test g(3) == 6

    # Don't be deceived by inner methods
    signatures = MethodInfoKey[]
    ex = quote
        function fouter(x)
            finner(::Float16) = 2x
            return finner(Float16(1))
        end
    end
    Core.eval(Lowering, ex)
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)
    methoddefs!(signatures, frame; define=false)
    @test length(signatures) == 1
    mt, sig = first(signatures)
    @test LoweredCodeUtils.whichtt(sig, mt) == first(methods(Lowering.fouter))

    # Check output of methoddef!
    frame = Frame(Lowering, :(function nomethod end))
    ret = methoddef!(empty!(signatures), frame; define=true)
    @test isempty(signatures)
    @test ret === nothing

    # `methoddefs!` must also stop cleanly at a bare forward declaration.
    frame = Frame(Lowering, :(function another_nomethod end))
    ret = methoddefs!(empty!(signatures), frame; define=true)
    @test isempty(signatures)
    @test ret === nothing

    # Operator names contain regular-expression metacharacters.
    let mod = Module(:OperatorMethodName)
        src = Frame(mod, :(+(x, y) = x)).framecode.src
        @test any(stmt -> LoweredCodeUtils.ismethod_with_name(src, stmt, "+"), src.code)
    end
    frame = Frame(Lowering, :(function amethod() nothing end))
    ret = methoddef!(empty!(signatures), frame; define=true)
    @test !isempty(signatures)
    @test isa(ret, NTuple{2,Int})

    # A bare `function foo end` only forward-declares `foo`; when its real definition is
    # separated from it by unrelated top-level code, extracting signatures must not march
    # through and execute that intervening code (https://github.com/timholy/Revise.jl/issues/706).
    ex = quote
        function fwd706 end
        ran[] += 1            # unrelated top-level code that must not run while collecting signatures
        unrelated706() = 1    # an unrelated, differently-named method
        fwd706() = 2          # the real definition, after the intervening code
    end
    Core.eval(Lowering706, ex)   # mimic an already-loaded module, as when re-extracting signatures
    Lowering706.ran[] = 0
    frame = Frame(Lowering706, ex)
    rename_framemethods!(frame)
    ret = methoddef!(empty!(signatures), frame; define=false)
    @test ret === nothing
    @test Lowering706.ran[] == 0

    # Signature resolution must use the latest committed world, not the calling task's
    # world: a method may live in a newer world than the task driving extraction (Revise
    # revises pinned to its frozen `__init__` world via `invoke_in_world`; see Revise #552).
    wld = Base.get_world_counter()
    Core.eval(LoweringWorldAge, :(fworld(x::Int) = 1))   # define the method in a newer world
    @test Base.get_world_counter() > wld
    sigs_world = extract_signatures_in_world(LoweringWorldAge, :(fworld(x::Int) = 1), wld)
    @test length(sigs_world) == 1
    @test only(sigs_world) == MethodInfoKey(nothing, which(LoweringWorldAge.fworld, Tuple{Int}).sig)

    # Anonymous functions in method signatures
    ex = :(max_values(T::Union{map(X -> Type{X}, Base.BitIntegerSmall_types)...}) = 1 << (8*sizeof(T)))  # base/abstractset.jl
    frame = Frame(Base, ex)
    rename_framemethods!(frame)
    signatures = MethodInfoKey[]
    methoddef!(signatures, frame; define=false)
    @test length(signatures) == 1
    _mt, sig = first(signatures)
    @test sig == which(Base.max_values, Tuple{Type{Int16}}).sig

    # define
    ex = :(fdefine(x) = 1)
    frame = Frame(Lowering, ex)
    empty!(signatures)
    methoddefs!(signatures, frame; define=false)
    @test_throws MethodError Lowering.fdefine(0)
    frame = Frame(Lowering, ex)
    empty!(signatures)
    methoddefs!(signatures, frame; define=true)
    @test Lowering.fdefine(0) == 1

    # define with correct_name!
    ex = quote
        @generated function generated1(A::AbstractArray{T,N}, val) where {T,N}
            ex = Expr(:tuple)
            for i = 1:N
                push!(ex.args, :val)
            end
            return ex
        end
    end
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=true)
    @test length(signatures) == 2
    @test Lowering.generated1(rand(2,2), 3.2) == (3.2, 3.2)
    ex = quote
        another_kwdef(x, y=1; z="hello") = 333
    end
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=true)
    @test length(signatures) == 5
    @test Lowering.another_kwdef(0) == 333
    ex = :(@generated genkw2(; b=2) = nothing)  # https://github.com/timholy/Revise.jl/issues/290
    frame = Frame(Lowering, ex)
    # rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=true)
    @test length(signatures) == 4
    @test Lowering.genkw2() === nothing

    # Test for correct exit (example from base/namedtuples.jl)
    ex = quote
        function merge(a::NamedTuple{an}, b::NamedTuple{bn}) where {an, bn}
            if @generated
                names = merge_names(an, bn)
                types = merge_types(names, a, b)
                vals = Any[ :(getfield($(sym_in(n, bn) ? :b : :a), $(QuoteNode(n)))) for n in names ]
                :( NamedTuple{$names,$types}(($(vals...),)) )
            else
                names = merge_names(an, bn)
                types = merge_types(names, typeof(a), typeof(b))
                NamedTuple{names,types}(map(n->getfield(sym_in(n, bn) ? b : a, n), names))
            end
        end
    end
    Core.eval(NamedTupleMerge, ex)
    frame = Frame(NamedTupleMerge, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    stmt = JuliaInterpreter.pc_expr(frame)
    if !LoweredCodeUtils.ismethod(stmt)
        JuliaInterpreter.next_until!(LoweredCodeUtils.is_frame_at_method, frame, true)
    end
    @test methoddef!(signatures, frame; define=false) !== nothing
    # flisp defines the generator before the method, JuliaLowering within its definition,
    # where the first call finds it too
    length(signatures) < 2 && methoddef!(signatures, frame; define=false)
    @test length(signatures) == 2  # both the GeneratedFunctionStub and the main method

    # With anonymous functions in signatures
    ex = :(const BitIntegerType = Union{map(T->Type{T}, Base.BitInteger_types)...})
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=false)
    @test !isempty(signatures)

    for m in methods(bodymethtest0)
        @test bodymethod(m) === m
    end
    @test startswith(String(bodymethod(first(methods(bodymethtest1))).name), "#")
    @test startswith(String(bodymethod(first(methods(bodymethtest2))).name), "#")
    @test startswith(String(bodymethod(first(methods(bodymethtest3))).name), "#")
    @test bodymethod(first(methods(bodymethtest4))).nargs == 3  # one extra for #self#
    @test bodymethod(first(methods(bodymethtest5))).nargs == 3
    m = @which sum([1]; dims=1)
    # Issue in https://github.com/timholy/CodeTracking.jl/pull/48
    mbody = bodymethod(m)
    @test mbody != m && mbody.file != :none
    # varargs keyword methods
    m = which(Base.print_shell_escaped, (IO, AbstractString))
    mbody = bodymethod(m)
    @test isa(mbody, Method) && mbody != m

    ex = quote
        function print_shell_escaped(io::IO, cmd::AbstractString, args::AbstractString...;
                                     special::AbstractString="")
            print_shell_word(io, cmd, special)
            for arg in args
                print(io, ' ')
                print_shell_word(io, arg, special)
            end
        end
    end
    frame = Frame(Base, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=false)
    @test length(signatures) >= 2

    ex = :(typedsig(x) = 1)
    frame = Frame(Lowering, ex)
    methoddefs!(signatures, frame; define=true)
    ex = :(typedsig(x::Int) = 2)
    frame = Frame(Lowering, ex)
    JuliaInterpreter.next_until!(LoweredCodeUtils.is_frame_at_method3, frame, true)
    empty!(signatures)
    methoddefs!(signatures, frame; define=true)
    _mt, sig = first(signatures)
    @test sig.parameters[end] == Int

    # Multiple keyword arg methods per frame
    # (Revise issue #363)
    ex = quote
        keywrd1(x; kwarg=false) = 1
        keywrd2(x; kwarg="hello") = 2
        keywrd3(x; kwarg=:stuff) = 3
    end
    Core.eval(Lowering, ex)
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    pc, _ = methoddef!(signatures, frame; define=false)
    @test pc < length(frame.framecode.src.code)
    kw2sig = Tuple{typeof(Lowering.keywrd2), Any}
    @test MethodInfoKey(nothing, kw2sig) ∉ signatures
    pc = methoddefs!(signatures, frame; define=false)
    @test pc === nothing
    @test MethodInfoKey(nothing, kw2sig) ∈ signatures

    # Module-scoping
    ex = :(Base.@irrational π        3.14159265358979323846  pi)
    frame = Frame(Base.MathConstants, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=false)
    @test !isempty(signatures)

    # Inner methods in structs. Comes up in, e.g., CC.Params.
    # The body of CustomMS is an SSAValue.
    ex = quote
        struct MyStructWithMeth
            x::Int
            global function CustomMS(;x=1)
                return new(x)
            end
            MyStructWithMeth(x) = new(x)
        end
    end
    Core.eval(Lowering, ex)
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)
    empty!(signatures)
    methoddefs!(signatures, frame; define=false)
    @test MethodInfoKey(nothing, Tuple{typeof(Lowering.CustomMS)}) ∈ signatures

    # https://github.com/timholy/Revise.jl/issues/398
    ex = quote
        @with_kw struct Items
            n::Int
            items::Vector{Int} = [i for i=1:n]
        end
    end
    Core.eval(Lowering, ex)
    frame = Frame(Lowering, ex)
    dct = rename_framemethods!(frame)
    ks = collect(filter(k->startswith(String(k.name), "#Items#"), keys(dct)))
    @test length(ks) == 2
    @test dct[ks[1]] == dct[ks[2]]
    @test ks[1].mod === ks[2].mod === Lowering
    @test isdefined(Lowering, ks[1].name) || isdefined(Lowering, ks[2].name)

    # https://github.com/timholy/Revise.jl/issues/422
    ex = :(@generated function fneg(x::T) where T<:LT{<:FloatingTypes}
         s = """
         %2 = fneg $(llvm_type(T)) %0
         ret $(llvm_type(T)) %2
         """
         return :(
             $(Expr(:meta, :inline));
             Base.llvmcall($s, T, Tuple{T}, x)
         )
     end)
    empty!(signatures)
    Core.eval(Lowering422, ex)
    frame = Frame(Lowering422, ex)
    rename_framemethods!(frame)
    methoddefs!(signatures, frame; define=false)
    @test typeof(Lowering422.fneg) ∈ Set(Base.unwrap_unionall(sig).parameters[1] for (_, sig) in signatures)

    # Lowering assigns the `TypeVar`s of anonymous type parameters to slots (issue #173)
    Core.eval(Lowering, :(struct Callable173{T} end))
    for (ex, f, argtypes) in (
            (:(f173(x::T; kw...) where {T<:Vector{<:Integer}} = 1), () -> Lowering.f173, (Vector{Int},)),
            (:(g173(x::S, y::T; k=1) where {S<:Vector{<:Integer}, T<:Vector{<:S}} = 1), () -> Lowering.g173, (Vector{Int}, Vector{Vector{Int}})),
            (:((h::Callable173{<:Integer})(x; kw...) = 1), () -> Lowering.Callable173{Int}(), (Int,)),
            (:((::Type{<:Callable173})(x; kw...) = 1), () -> Lowering.Callable173{Int}, (Int,)),
        )
        Core.eval(Lowering, ex)
        bodyfunc = @invokelatest Base.bodyfunction(@invokelatest which((@invokelatest f()), argtypes))
        frame = Frame(Lowering, ex)
        methranges = @test_logs rename_framemethods!(frame)
        @test haskey(methranges, GlobalRef(Lowering, nameof(bodyfunc)))
    end
    # Statements before the signature are not executed, even if they assign a slot that it uses
    ex = :(let T = Vector{Int}
        push!(ran173, 1)
        global l173(x::T; k=1) = 1
    end)
    Core.eval(Lowering, :(const ran173 = Int[]))
    Core.eval(Lowering, ex)
    @test length(Lowering.ran173) == 1
    Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        rename_framemethods!(Frame(Lowering, ex))
    end
    @test length(Lowering.ran173) == 1

    # The type of an anonymous function may be defined between the opening of its keyword body
    # method and the definition of that method
    for (name, fex) in ((:anonkw1, :(function (x; kw=1) x + kw end)), (:anonkw2, :((x; kw=1) -> x + kw)))
        frame = Frame(Lowering, :(const $name = $fex))
        empty!(signatures)
        pc = methoddefs!(signatures, frame; define=true)
        @test length(signatures) == 3
        while pc !== nothing
            pc = JuliaInterpreter.step_expr!(JuliaInterpreter.RecursiveInterpreter(), frame, true)
        end
        g = @invokelatest getglobal(Lowering, name)
        @test (@invokelatest g(1)) == 2
        @test (@invokelatest g(1; kw=2)) == 3
    end

    # Scoped names (https://github.com/timholy/Revise.jl/issues/568)
    ex = :(f568() = -1)
    Core.eval(Lowering, ex)
    @test Lowering.f568() == -1
    empty!(signatures)
    ex = :(f568() = -2)
    frame = Frame(Lowering, ex)
    pcstop = findfirst(LoweredCodeUtils.ismethod3, frame.framecode.src.code)
    pc = 1
    while pc < pcstop
        pc = JuliaInterpreter.step_expr!(frame, true)
    end
    methoddef!(signatures, frame, pc; define=true)
    @test MethodInfoKey(nothing, Tuple{typeof(Lowering.f568)}) ∈ signatures
    @test Lowering.f568() == -2

    # Undefined names
    # This comes from FileWatching; WindowsRawSocket is only defined on Windows
    ex = quote
        if Sys.iswindows()
            using Base: WindowsRawSocket
            function wait(socket::WindowsRawSocket; readable=false, writable=false)
                fdw = _FDWatcher(socket, readable, writable)
                try
                    return wait(fdw, readable=readable, writable=writable)
                finally
                    close(fdw, readable, writable)
                end
            end
        end
    end
    frame = Frame(Lowering, ex)
    rename_framemethods!(frame)

    # https://github.com/timholy/Revise.jl/issues/550
    oldenv = Pkg.project().path
    try
        # we test with the old version of CBinding, let's do it in an isolated environment
        # so we don't cause package conflicts with everything else
        Pkg.activate(; temp=true, io=devnull)

        @info "Adding CBinding v0.9.4 to the environment for test purposes"
        Pkg.add(; name="CBinding", version="0.9.4", io=devnull) # `@cstruct` isn't defined for v1.0 and above

        m = Module()
        Core.eval(m, :(using CBinding))

        ex = :(@cstruct S {
            val::Int8
        })
        empty!(signatures)
        Core.eval(m, ex)
        frame = Frame(m, ex)
        rename_framemethods!(frame)
        methoddefs!(signatures, frame; define=false)
        @test !isempty(signatures)   # really we just need to know that `methoddefs!` completed without getting stuck
    finally
        Pkg.activate(oldenv; io=devnull) # back to the original environment
    end
end

# https://github.com/timholy/Revise.jl/issues/643
module Revise643

using JuliaInterpreter, LoweredCodeUtils, Test

# make sure to not define `foogr` before macro expansion,
# otherwise it will be resolved as `QuoteNode`
macro deffoogr()
    gr = GlobalRef(__module__, :foogr) # will be lowered to `GlobalRef`
    quote
        $gr(args...) = length(args)
    end
end
let
    ex = quote
        @deffoogr
        @show foogr(1,2,3)
    end
    methranges = rename_framemethods!(Frame(@__MODULE__, ex))
    @test haskey(methranges, GlobalRef(@__MODULE__, :foogr))
end

function fooqn end
macro deffooqn()
    sig = :($(GlobalRef(__module__, :fooqn))(args...)) # will be lowered to `QuoteNode`
    return Expr(:function, sig, Expr(:block, __source__, :(length(args))))
end
let
    ex = quote
        @deffooqn
        @show fooqn(1,2,3)
    end
    methranges = rename_framemethods!(Frame(@__MODULE__, ex))
    @test haskey(methranges, GlobalRef(@__MODULE__, :fooqn))
end

# define methods in other module
module sandboxgr end
macro deffoogr_sandbox()
    gr = GlobalRef(sandboxgr, :foogr_sandbox) # will be lowered to `GlobalRef`
    quote
        $gr(args...) = length(args)
    end
end
let ex = quote
        @deffoogr_sandbox
        @show sandboxgr.foogr_sandbox(1,2,3)
    end
    methranges = rename_framemethods!(Frame(@__MODULE__, ex))
    @test haskey(methranges, GlobalRef(sandboxgr, :foogr_sandbox))
end

module sandboxqn; function fooqn_sandbox end; end
macro deffooqn_sandbox()
    sig = :($(GlobalRef(sandboxqn, :fooqn_sandbox))(args...)) # will be lowered to `QuoteNode`
    return Expr(:function, sig, Expr(:block, __source__, :(length(args))))
end
let
    ex = quote
        @deffooqn_sandbox
        @show sandboxqn.fooqn_sandbox(1,2,3)
    end
    methranges = rename_framemethods!(Frame(@__MODULE__, ex))
    @test haskey(methranges, GlobalRef(sandboxqn, :fooqn_sandbox))
end

end

module ExternalMT
    Base.Experimental.@MethodTable method_table
    macro overlay(ex) esc(:(Base.Experimental.@overlay $method_table $ex)) end
    get_method_table() = method_table
    macro overlay_call(ex) esc(:(Base.Experimental.@overlay get_method_table() $ex)) end
end

@testset "Support for external method tables" begin
    signatures = MethodInfoKey[]

    ex = :(foo(x) = "foo")
    Core.eval(ExternalMT, ex)
    frame = Frame(ExternalMT, ex)
    methoddefs!(signatures, frame; define = false)
    @test length(signatures) == 1
    (mt, sig) = pop!(signatures)
    @test (mt, sig) === (nothing, Tuple{typeof(ExternalMT.foo), Any})

    ex = :(Base.Experimental.@overlay method_table foo(x) = "overlayed foo")
    Core.eval(ExternalMT, ex)
    frame = Frame(ExternalMT, ex)
    methoddefs!(signatures, frame; define = false)
    @test length(signatures) == 1
    (mt, sig) = pop!(signatures)
    @test (mt, sig) === (ExternalMT.method_table, Tuple{typeof(ExternalMT.foo), Any})

    ex = :(@overlay foo(x::Int64) = "overlayed foo, second edition")
    Core.eval(ExternalMT, ex)
    frame = Frame(ExternalMT, ex)
    methoddefs!(signatures, frame; define = false)
    @test length(signatures) == 1
    (mt, sig) = pop!(signatures)
    @test (mt, sig) === (ExternalMT.method_table, Tuple{typeof(ExternalMT.foo), Int64})
    LoweredCodeUtils.identify_framemethod_calls(frame) # make sure this does not throw

    # Exercise a method-table value computed by an inline call.
    ex = :(@overlay_call foo(x::Float64) = "computed overlay")
    Core.eval(ExternalMT, ex)
    frame = Frame(ExternalMT, ex)
    methoddefs!(signatures, frame; define = false)
    @test length(signatures) == 1
    (mt, sig) = pop!(signatures)
    @test (mt, sig) === (ExternalMT.method_table, Tuple{typeof(ExternalMT.foo), Float64})
end

@testset "No covering method stands in for an undefined one" begin
    # With `define = false`, the methods of `covered(x::Int; k)` do not exist, but `whichtt` finds the
    # `covered(x; k)` methods that cover them. Recording those would make Revise delete them.
    ex = :(covered(x::Int; k = 1) = 2)
    covering = [which(LoweringCovered.covered, Tuple{Any}).sig,
                which(Core.kwcall, Tuple{NamedTuple, typeof(LoweringCovered.covered), Any}).sig]
    recorded = [sig for (_, sig) in collect_signatures(LoweringCovered, ex)]
    @test isempty(intersect(recorded, covering))
    Core.eval(LoweringCovered, ex)
    recorded = [sig for (_, sig) in collect_signatures(LoweringCovered, ex)]
    @test which(LoweringCovered.covered, Tuple{Int}).sig in recorded
    @test which(Core.kwcall, Tuple{NamedTuple, typeof(LoweringCovered.covered), Int}).sig in recorded
    @test isempty(intersect(recorded, covering))
end

@testset "normalize_defsig with a quoted Symbol callee (issue Revise#914)" begin
    # A quoted Symbol is already a name and must not be passed to `nameof`.
    @test LoweredCodeUtils.normalize_defsig(QuoteNode(:length), Main) === GlobalRef(Main, :length)

    # A method body containing a call to a quoted symbol, e.g. `:length(list)`,
    # lowers to a `:call` whose callee is `QuoteNode(:length)`. Walking it must
    # not throw.
    ex = :(function f_rvs914(list)
               m = zeros(3, 3)
               m[:, :length(list)]
           end)
    frame = Frame(Main, ex)
    @test LoweredCodeUtils.identify_framemethod_calls(frame) isa Any  # must not throw
end

module FoldedCallees
struct Callable end
end

@testset "Callees with and without JuliaInterpreter's const folding" begin
    # JuliaInterpreter folds `const` callees such as `Core.svec` into `QuoteNode`s only when
    # it optimizes the frame, and not in top-level code on Julia 1.12+; otherwise they remain
    # `GlobalRef`s. Both forms must be recognized.
    lwr = Meta.lower(FoldedCallees, :((::Callable)(x) = x))
    for optimize in (true, false)
        src = Frame(FoldedCallees, lwr.args[1]::CodeInfo; optimize).framecode.src
        # the method has no name, so its signature is walked to find `Callable`
        @test any(src.code) do stmt
            LoweredCodeUtils.ismethod3(stmt) && LoweredCodeUtils.ismethod_with_name(src, stmt, "Callable")
        end
    end
end

module RunningNames
struct Callable end
(c::Callable)(x) = c(x, 1)      # ends in a call to a slot
callsarg(f, x) = f(x)           # ends in a call to a slot
other(x) = x
callsother(x) = other(x)        # ends in a call to a `GlobalRef`
callsqualified(x) = Base.sin(x)
constant(x) = 1
nocall(x) = (y = x; y)
@generated generated(x) = :(x + 1)
notgenerated(x) = other(x)
covering(x; a = 1) = x + a
end

@testset "Running method is not the keyword method of the frame (issue #69)" begin
    # Each definition replaces, or is covered by, a method that has no counterpart of the gensymmed
    # method in the frame. Nothing should be renamed, printed, or skipped.
    for ex in (:((c::Callable)(x; kw = 1) = x + kw),
               :(callsarg(f, x; kw = 1) = f(x) + kw),
               :(callsarg(f, x::Int; kw = 1) = f(x) + kw),
               :(callsother(x; kw = 1) = x + kw),
               :(callsqualified(x; kw = 1) = x + kw),
               :(constant(x; kw = 1) = x + kw),
               :(nocall(x; kw = 1) = x + kw),
               :(generated(x; kw = 1) = x + kw),
               :(@generated notgenerated(x) = :(x + 1)),
               :(covering(x::Int; kw = 1) = x * kw))
        frame = Frame(RunningNames, ex)
        code = string(frame.framecode.src.code)
        output = mktemp() do path, io
            @test_logs redirect_stdout(() -> rename_framemethods!(frame), io)
            close(io)
            read(path, String)
        end
        @test isempty(output)
        @test string(frame.framecode.src.code) == code
    end

    # The keyword method is defined, and `other` is left alone
    signatures = MethodInfoKey[]
    frame = Frame(RunningNames, :(callsother(x; kw = 1) = x + kw))
    rename_framemethods!(frame)
    methoddefs!(signatures, frame)
    @test length(signatures) == 3
    @test invokelatest(RunningNames.callsother, 1; kw = 5) == 6
    @test length(methods(RunningNames.other)) == 1

    # The body methods of `covering(x)` and `covering(x::Int)` belong to different functions
    frame = Frame(RunningNames, :(covering(x::Int; kw = 1) = x * kw))
    rename_framemethods!(frame)
    methoddefs!(MethodInfoKey[], frame)
    mgeneral, mspecific = which(RunningNames.covering, (Any,)), which(RunningNames.covering, (Int,))
    @test invokelatest(bodymethod, mgeneral) !== invokelatest(bodymethod, mspecific)
end

module BreakpointRefTest end

@testset "BreakpointRef from JuliaInterpreter is an error, not a pc" begin
    # With `break_on(:error)` active, `step_expr!` returns a `BreakpointRef` carrying the error
    # instead of throwing. The method walkers cannot pause, so that error must surface unchanged
    # rather than failing later on the `BreakpointRef` being used as a program counter.
    let ex = :(f_bp(x::UndefinedType_bp) = 1)
        JuliaInterpreter.break_on(:error)
        try
            frame = Frame(BreakpointRefTest, ex)
            @test_throws UndefVarError methoddefs!(MethodInfoKey[], frame)
        finally
            JuliaInterpreter.break_off(:error)
        end
    end

    # An (error-free) breakpoint on a statement of the frame is reported as an error.
    let ex = quote
            g_bp(x) = 1
            h_bp(x) = 2
        end
        frame = Frame(BreakpointRefTest, ex)
        idx = findfirst(frame.framecode.src.code) do stmt
            LoweredCodeUtils.ismethod1(stmt) || return false
            name = LoweredCodeUtils.normalize_defsig(LoweredCodeUtils.method_name(stmt), frame)
            return name isa GlobalRef && name.name === :h_bp
        end
        frame.framecode.breakpoints[idx] = JuliaInterpreter.BreakpointState(true, JuliaInterpreter.truecondition)
        @test_throws ErrorException methoddefs!(MethodInfoKey[], frame)
    end
end

end # module signatures
