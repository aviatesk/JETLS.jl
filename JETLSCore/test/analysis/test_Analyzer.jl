module test_Analyzer

using Test
using JETLSCore
using Libdl

include("../interactive-utils.jl")
include("../setup.jl")

using JETLSCore.JET: CC, JET, get_reports
using JETLSCore.Analyzer

# Mimics the signature analysis workers: they are spawned at server startup, so their tasks
# run in a world age that predates the methods they analyze.
const analysis_worker_jobs = Channel{Any}(Inf)
const analysis_worker_task = Threads.@spawn begin
    current_task().sticky = true
    for (result, args, kwargs) in analysis_worker_jobs
        put!(result, try
            analyze_call(args...; kwargs...)
        catch err
            CapturedException(err, catch_backtrace())
        end)
    end
end

function analyze_call_in_worker(args...; kwargs...)
    result = Channel{Any}(1)
    put!(analysis_worker_jobs, (result, args, kwargs))
    res = take!(result)
    res isa CapturedException && throw(res)
    return res
end

related_frame_indices(report) =
    map(frame -> frame.idx, inference_error_report_related_frames(report))
related_frame_kinds(report) =
    map(frame -> frame.kind, inference_error_report_related_frames(report))
function related_frame_signatures(report; actual2virtual=Main=>@__MODULE__)
    postprocessor = JET.PostProcessor(actual2virtual)
    map(inference_error_report_related_frames(report)) do frame
        postprocessor(sprint(JET.print_frame_sig, report.vst[frame.idx], JET.PrintConfig()))
    end
end

function primary_frame_signature(report; actual2virtual=Main=>@__MODULE__)
    postprocessor = JET.PostProcessor(actual2virtual)
    sprint(JET.print_frame_sig, report.vst[first(inference_error_report_stack(report))],
        JET.PrintConfig()) |> postprocessor
end

function analyze_signature(f; report_target_modules = nothing)
    analyzer = JETLSCore.LSAnalyzer(; report_target_modules)
    analyzer = JET.AbstractAnalyzer(analyzer,
        JET.AnalyzerState(JET.AnalyzerState(analyzer), #=refresh_local_cache=#true))
    m = only(methods(f))
    world = CC.get_inference_world(analyzer)
    match = JETLSCore.signature_analysis_match(analyzer, m.sig, world)
    match === nothing && error("No method match for signature analysis")
    result = JET.analyze_method_signature!(analyzer,
        match.method, match.spec_types, match.sparams)
    return get_reports(analyzer, result)
end

baremodule ExternalModule end

baremodule TestTargetModule
    function func()
        undefvar
    end
end

call_testtarget_func() = TestTargetModule.func()
read_testtarget_unexisting() = TestTargetModule.unexisting
function unpack_pair(pair::Pair{Any,Any})
    _, _, _ = pair
    return nothing
end

# Adapted from JuliaLang/julia#61048
throwconditional61048(c, x) = c ? throw(x isa Int) : throw(x isa Float64)
function issue61048(c::Bool, x)
    throwconditional61048(c, x)
end
# Adapted from aviatesk/JET.jl#917: a `MustAlias` of a narrowed field as the exception type
struct ThrowsAliasedField
    e::Any
end
throws_any(x) = Base.invokelatest(identity, x)
function throw_aliased_field(k::ThrowsAliasedField)
    k.e === nothing || throw(k.e)
    throws_any(k)
    return 1
end
@testset "aviatesk/JETLS#887" begin
    @test isempty(analyze_signature(issue61048))
    @test isempty(analyze_signature(throw_aliased_field))
end

# test basic analysis abilities of `LSAnalyzer`
function report_global_undef()
    return sin(undefvar)
end

@testset "UndefVarErrorReport" begin
    # global undef variables
    let result = analyze_call() do
            sin(undefvar)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefVarErrorReport && r.var == GlobalRef(@__MODULE__, :undefvar)
    end
    let result = @analyze_call report_global_undef()
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefVarErrorReport && r.var == GlobalRef(@__MODULE__, :undefvar)
    end

    # getglobal(::Module, ::Symbol)
    let result = analyze_call() do
            TestTargetModule.unexisting
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefVarErrorReport && r.var == GlobalRef(TestTargetModule, :unexisting)
    end

    # reading a constant declared earlier in the same top-level thunk should not warn about
    # accessing a backdated binding
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        mktemp() do path, io
            result = redirect_stderr(io) do
                JET.analyze_and_report_text!(interp, """
                    let
                        global const x = rand(Int)
                        sin(x)
                    end
                    """)
            end
            @test isnothing(result.res.toplevel_error_report)
            @test isempty(get_reports(result))
            flush(io)
            @test !occursin("prior to its definition world", read(path, String))
        end
    end

    # a global assigned within a top-level block is defined for the reads that follow the
    # assignment, including those made by a callee
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            ready() = y
            if rand(Bool)
                x = 1
                sin(x)
                y = 1
                sin(ready())
            end
            """)
        @test isnothing(result.res.toplevel_error_report)
        @test isempty(get_reports(result))
    end
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            if rand(Bool)
                sin(x)
                x = 1
            end
            """)
        @test isnothing(result.res.toplevel_error_report)
        r = only(get_reports(result))
        @test r isa UndefVarErrorReport && r.var isa GlobalRef && r.var.name === :x
    end
end

@testset "top-level code after a world age update" begin
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            for i in 1:3
                global xs = [sin(x) for x in 1:i]
                sum("julia")
            end
            """)
        @test isnothing(result.res.toplevel_error_report)
        @test any(r -> r isa NoMethodMatchReport, get_reports(result))
    end

    # a redeclared constant is seen by the rest of the block, including through a callee
    # that was inferred before the redeclaration
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            const x = "julia"
            readx() = x
            readx()
            let
                global const x = 1
                sin(x)
                sin(readx())
            end
            """)
        @test isnothing(result.res.toplevel_error_report)
        @test isempty(get_reports(result))
    end
end

@testset "code run natively reading a constant (aviatesk/JETLS#1081)" begin
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            const N = 1
            macro m() N end
            f() = (@m) + 1
            """; analyze_from_definitions=true)
        @test isnothing(result.res.toplevel_error_report)
        @test isempty(get_reports(result))
    end
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            const M = Base.Meta
            using .M: isexpr
            g() = isexpr(:(x()), :call)
            """; analyze_from_definitions=true)
        @test isnothing(result.res.toplevel_error_report)
        @test isempty(get_reports(result))
    end
end

@testset "references to `Main` in a script (aviatesk/JETLS#1084)" begin
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            global y1084 = 1
            Main.y1084
            f() = Main.y1084
            f()
            """; analyze_from_definitions=true)
        @test isnothing(result.res.toplevel_error_report)
        @test isempty(get_reports(result))
    end
end

@testset "concretized call reports" begin
    let analyzer = LSAnalyzer(; report_target_modules=nothing)
        interp = JET.JETConcreteInterpreter(analyzer)
        result = JET.analyze_and_report_text!(interp, """
            struct A{T}
                x::T
                A{T}(x) where T = new{T}(x)
            end
            """; analyze_from_definitions=true)
        @test isnothing(result.res.toplevel_error_report)
        @test isempty(get_reports(result))
    end
end

struct Issue392
    property::Int
end
function issue392()
    x = Issue392(42)
    println(x.propert)
    return x
end

# aviatesk/JETLS.jl#469
struct TransparentGetproperty
    x::Int
end
function Base.getproperty(o::TransparentGetproperty, s::Symbol)
    if s === :alias
        return getfield(o, :x)
    else
        return getfield(o, s)
    end
end
transparent_getproperty_error(o::TransparentGetproperty) = o.missing

struct TypoGetproperty
    x::Int
end
Base.getproperty(o::TypoGetproperty, ::Symbol) = getfield(o, :typo)
typo_getproperty_error(o::TypoGetproperty) = o.missing

struct HelperGetproperty
    x::Int
end
Base.getproperty(o::HelperGetproperty, s::Symbol) = helper_getproperty(o, s)
helper_getproperty(o::HelperGetproperty, s::Symbol) = getfield(o, s)
helper_getproperty_error(o::HelperGetproperty) = o.missing

guarded_union_field(::Type{T}) where T = T isa Union ? T.a : T

# aviatesk/JETLS.jl#1174
module GuardedAccessors
    mutable struct HasfieldGuard{T}
        attrs::Dict{Symbol,Any}
        const x::T
    end
    function Base.getproperty(o::HasfieldGuard, s::Symbol)
        hasfield(typeof(o), s) && return getfield(o, s)
        return getfield(o, :attrs)[s]
    end
    function Base.setproperty!(o::HasfieldGuard, s::Symbol, v)
        hasfield(typeof(o), s) && return setfield!(o, s, v)
        return getfield(o, :attrs)[s] = v
    end

    # Inference cannot resolve this guard even for a concrete receiver type
    mutable struct SetGuard
        attrs::Dict{Symbol,Any}
        x::Int
    end
    const SET_GUARD_FIELDS = Set{Symbol}((:attrs, :x))
    function Base.getproperty(o::SetGuard, s::Symbol)
        s in SET_GUARD_FIELDS && return getfield(o, s)
        return getfield(o, :attrs)[s]
    end
    function Base.setproperty!(o::SetGuard, s::Symbol, v)
        s in SET_GUARD_FIELDS && return setfield!(o, s, v)
        return getfield(o, :attrs)[s] = v
    end

    function sum_field(xs::Vector, s::Symbol)
        acc = 0
        for x in xs
            acc += getfield(x, s)
        end
        return acc
    end
end # module GuardedAccessors
using .GuardedAccessors: HasfieldGuard, SetGuard, sum_field

mutable struct MutableFields
    x::Int
end
write_missing_field(o::MutableFields) = (o.missing = 1; nothing)

struct ImmutableFields
    x::Int
end
write_immutable_missing_field(o::ImmutableFields) = (o.missing = 1; nothing)

mutable struct AtomicFields
    @atomic x::Int
end
swap_missing_field(o::AtomicFields) = @atomicswap o.missing = 1
replace_missing_field(o::AtomicFields) = @atomicreplace o.missing 1 => 2
setonce_missing_field(o::AtomicFields) = @atomiconce o.missing = 1
modify_missing_field(o::AtomicFields) = @atomic o.missing += 1
modify_existing_field(o::AtomicFields) = @atomic o.x += 1

mutable struct SetfieldSetproperty
    x::Int
end
Base.setproperty!(o::SetfieldSetproperty, s::Symbol, v) = setfield!(o, s, v)
setfield_setproperty_error(o::SetfieldSetproperty) = (o.missing = 1; nothing)

@testset "FieldError analysis" begin
    let result = analyze_call((Some{Int},)) do some
            some.value
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Some{Int},)) do some
            some.val
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === Some{Int} && r.field === :val && !r.write
    end
    let result = analyze_call((Some,)) do some
            some.val
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :val
    end

    let result = analyze_call(issue392)
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :propert
    end

    let result = analyze_call(transparent_getproperty_error; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing
        @test primary_frame_signature(r) == "transparent_getproperty_error(o::TransparentGetproperty)"
        @test lastindex(r.vst) ∈ related_frame_indices(r)
        @test RelatedOriginFrame ∈ related_frame_kinds(r)
    end

    let result = analyze_call(typo_getproperty_error; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :typo
        @test primary_frame_signature(r) == "getproperty(o::TypoGetproperty, ::Symbol)"
        @test lastindex(r.vst) ∉ related_frame_indices(r)
    end

    let result = analyze_call(helper_getproperty_error; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing
        @test_broken primary_frame_signature(r) == "helper_getproperty_error(o::HelperGetproperty)" &&
            lastindex(r.vst) ∈ related_frame_indices(r) &&
            RelatedOriginFrame ∈ related_frame_kinds(r)
    end

    let result = analyze_call((Some,)) do some
            fieldtype(some, :val)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :val && !r.write
    end

    # writes to missing fields: the default `setproperty!` fails at `fieldtype`
    let result = analyze_call(write_missing_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === MutableFields && r.field === :missing && r.write
        @test primary_frame_signature(r) == "write_missing_field(o::MutableFields)"
    end
    let result = analyze_call(swap_missing_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing && r.write
    end
    let result = analyze_call(replace_missing_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing && r.write
        @test primary_frame_signature(r) == "replace_missing_field(o::AtomicFields)"
    end
    let result = analyze_call(setonce_missing_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing && r.write
        @test primary_frame_signature(r) == "setonce_missing_field(o::AtomicFields)"
    end
    # `modifyproperty!` calls `modifyfield!` without `fieldtype`
    let result = analyze_call(modify_missing_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === AtomicFields && r.field === :missing && r.write
        @test primary_frame_signature(r) == "modify_missing_field(o::AtomicFields)"
    end
    let result = analyze_call(modify_existing_field; report_target_modules=(@__MODULE__,))
        @test isempty(get_reports(result))
    end
    # a constant field selector that is neither a `Symbol` nor an `Int`, e.g. `count` with
    # its colon omitted
    let result = analyze_call((MutableFields,)) do o
            getfield(o, count)
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((AtomicFields,)) do o
            Core.modifyfield!(o, count, +, 1, :monotonic)
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((MutableFields,)) do o
            setfield!(o, :missing, 1)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing && r.write
    end
    let result = analyze_call(setfield_setproperty_error; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :missing && r.write
    end
    # `setproperty!` calls that always throw
    let result = analyze_call(write_immutable_missing_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === ImmutableFields && r.field === :missing && r.write
        @test primary_frame_signature(r) == "write_immutable_missing_field(o::ImmutableFields)"
    end
    let result = analyze_call((Union{Nothing,MutableFields},)) do o
            o.x = 1
            nothing
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === Nothing && r.field === :x && r.write
    end
    let result = analyze_call((Union{Nothing,AtomicFields},)) do o
            @atomicswap o.x = 1
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === Nothing && r.field === :x && r.write
    end

    # `getfield` on a type object accesses the fields of its kind
    let result = analyze_call() do
            getfield(Some{Int}, :value)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === DataType && r.field === :value
    end
    let result = analyze_call((Type{Int},)) do T
            T.name
        end
        @test isempty(get_reports(result))
    end
    # a field access guarded by the kind of an unknown type object
    let result = analyze_call(guarded_union_field, (Type,))
        @test isempty(get_reports(result))
    end
    # field accesses on a conditional path of `getproperty` and `setproperty!`
    for T in (HasfieldGuard, SetGuard)
        let result = analyze_call(o -> o.missing, (T,); report_target_modules=(@__MODULE__,))
            @test isempty(get_reports(result))
        end
        let result = analyze_call(o -> (o.missing = 1; nothing), (T,); report_target_modules=(@__MODULE__,))
            @test isempty(get_reports(result))
        end
    end
    let result = analyze_call(o -> (o.x = 1; nothing), (HasfieldGuard,); report_target_modules=(@__MODULE__,))
        @test only(get_reports(result)) isa ConstFieldWriteReport
    end
    # not a property access: the loop of `sum_field` may run zero times
    let result = analyze_call(xs -> sum_field(xs, :missing), (Vector{MutableFields},); report_target_modules=(@__MODULE__,))
        r = only(get_reports(result))
        @test r isa FieldErrorReport && r.field === :missing
    end
    let result = analyze_call() do
            Type{Int}.a
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :a
    end

    # the report must not depend on inference cache state:
    # re-analyzing the same call with a warm cache must reproduce it
    let kernel = function (x)
            x.regex
        end
        for _ = 1:2
            result = analyze_call(kernel, (Union{Nothing,Regex},))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa FieldErrorReport && r.type === Nothing && r.field === :regex
        end
    end
    let result = analyze_call((Nothing,)) do x
            x.foo
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === Nothing && r.field === :foo
        @test sprint(JET.print_report_message, r) == "FieldError: type `Nothing` has no field `foo`"
    end
    let NT = Union{@NamedTuple{regex::Int},@NamedTuple{regex::String}}
        result = analyze_call((NT,)) do x
            x.regex
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Union{@NamedTuple{alias::Int},TransparentGetproperty},)) do x
            x.alias
        end
        @test isempty(get_reports(result))
    end
    # an erroring split whose receiver has other fields takes the same const-prop
    # path as before: exactly one report, no duplicates
    let result = analyze_call((Union{Some{Int},Regex},)) do x
            x.value
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.type === Regex && r.field === :value
    end
    let result = analyze_call((Union{Nothing,Missing},)) do x
            x.foo
        end
        reports = get_reports(result)
        @test length(reports) == 2
        @test any(reports) do r
            r isa FieldErrorReport && r.type === Nothing && r.field === :foo
        end
        @test any(reports) do r
            r isa FieldErrorReport && r.type === Missing && r.field === :foo
        end
    end
    let result = analyze_call((Union{Nothing,Regex},)) do x
            isnothing(x) && return nothing
            return x.regex
        end
        @test isempty(get_reports(result))
    end

    # a tuple type without a definite number of fields, e.g. of varargs
    let result = analyze_call((Tuple{Vararg{MutableFields}},)) do t
            t.x
        end
        r = only(get_reports(result))
        @test r isa FieldErrorReport && r.field === :x && !r.write
        @test sprint(JET.print_report_message, r) == "FieldError: type `Tuple` has no field `x`"
    end
    let result = analyze_call((Tuple{Vararg{MutableFields}},)) do t
            t.x = 0
        end
        r = only(get_reports(result))
        @test r isa FieldErrorReport && r.field === :x && r.write
        @test sprint(JET.print_report_message, r) == "FieldError: type `Tuple` has no field `x`"
    end
end

write_immutable_field(o::ImmutableFields) = (o.x = 1; nothing)

mutable struct ConstFields
    const x::Int
    y::Int
end
write_const_field(o::ConstFields) = (o.x = 1; nothing)
write_nonconst_field(o::ConstFields) = (o.y = 1; nothing)
function reset_writable_fields!(o)
    for f in fieldnames(typeof(o))
        isconst(typeof(o), f) || setproperty!(o, f, 0)
    end
    return o
end

@testset "read-only field write analysis" begin
    let result = analyze_call(write_immutable_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa ImmutableFieldWriteReport && r.type === ImmutableFields
        @test primary_frame_signature(r) == "write_immutable_field(o::ImmutableFields)"
    end
    let result = analyze_call(write_const_field; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa ConstFieldWriteReport && r.type === ConstFields && r.field === :x
        @test primary_frame_signature(r) == "write_const_field(o::ConstFields)"
    end
    let result = analyze_call(write_nonconst_field; report_target_modules=(@__MODULE__,))
        @test isempty(get_reports(result))
    end
    # field names that are not constant may be guarded by reflection
    let result = analyze_call(reset_writable_fields!, (ImmutableFields,);
            report_target_modules=(@__MODULE__,))
        @test isempty(get_reports(result))
    end
    let result = analyze_call((ConstFields,)) do o
            setfield!(o, :x, 1)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        @test only(reports) isa ConstFieldWriteReport
    end
    # `modifyproperty!` fails at the mutability check of `modifyfield!` for `Nothing`
    let result = analyze_call((Union{Nothing,AtomicFields},)) do o
            @atomic o.x += 1
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa ImmutableFieldWriteReport && r.type === Nothing
    end
end

only_int(x::Int) = 2x
nested_only_int_inner(x) = only_int(x)
nested_only_int_outer(x) = nested_only_int_inner(x)
call_nested_only_int(x) = nested_only_int_outer(x)
ambiguous_func(x, y::Int) = x + y
ambiguous_func(x::Int, y) = x - y
union_ambiguous_func(x::Number, y::Int) = x + y
union_ambiguous_func(x::Int, y::Number) = x - y
world_age_func(x::Int) = x
struct MethodErrorCallable
    value::Int
end
(::MethodErrorCallable)(x::Int) = x
call_method_error_callable(f::MethodErrorCallable) = f("x")
function call_captured_method_error()
    captured = 1
    f = (x::Int) -> x + captured
    return f("x")
end
struct MethodErrorParametricCallable{T}
    value::T
end
(::MethodErrorParametricCallable)(x::Int) = x
call_method_error_parametric_callable(f::MethodErrorParametricCallable) = f("x")
abstract type AbstractMethodErrorCallable end
(::AbstractMethodErrorCallable)(x::Int) = x
call_abstract_method_error_callable(f::AbstractMethodErrorCallable) = f("x")
struct MethodErrorWorldAgeCallable
    value::Int
end
call_method_error_world_age_callable(f::MethodErrorWorldAgeCallable) = f("x")
struct MethodErrorConstructor{T} end
MethodErrorConstructor(x::Int) = MethodErrorConstructor{Int}()
call_method_error_constructor() = MethodErrorConstructor("x")
abstract type MethodErrorNoConstructor end
call_method_error_no_constructor() = MethodErrorNoConstructor(1)
struct MethodErrorNotCallable
    value::Int
end
call_method_error_not_callable(f::MethodErrorNotCallable) = f(1)
struct MethodErrorNotCallableSingleton end
call_method_error_not_callable_singleton() = MethodErrorNotCallableSingleton()(1)
struct MethodErrorVarargCallable
    value::Int
end
(::MethodErrorVarargCallable)(xs::Int...) = xs
call_method_error_vararg_callable(f::MethodErrorVarargCallable) = f("x", "y")
vararg_only_int(xs::Int...) = xs
call_vararg_splat_method_error(xs::Vector{String}) = vararg_only_int("x", xs...)
nokw_func(x::Int) = x
call_kwcall_method_error(x::Int) = nokw_func(x; kw=1)
call_kwcall_no_match_method_error(x::String) = nokw_func(x; kw=1)
kwambig_func(x, y::Int; a=1) = 1
kwambig_func(x::Int, y; b=1) = 2
kwambig_func(x::Int, y::Int) = 3
call_kwambig_method_error(x::Int, y::Int) = kwambig_func(x, y; z=1)
kwsplit_func(x::Int; a=1) = x
call_kwsplit_method_error(x::Union{Int,String}) = kwsplit_func(x; z=1)
nokw_union_func(x::Int) = x
nokw_union_func(x::String) = x
call_kwcall_union_explained(x::Union{Int,String}) = nokw_union_func(x; kw=1)
vararg_ambiguous_func(x, y::Int) = 1
vararg_ambiguous_func(x::Int, y) = 2
call_vararg_ambiguous(xs::Tuple{Vararg{Int}}) = vararg_ambiguous_func(xs...)
partial_ambiguous_func(x, y::Int, z::Int) = 1
partial_ambiguous_func(x::Int, y, z::Int) = 2
call_partial_ambiguous(z::Number) = partial_ambiguous_func(1, 1, z)
full_vararg_ambiguous_func(x, y::Int, zs::Int...) = 1
full_vararg_ambiguous_func(x::Int, y, zs::Int...) = 2
function call_full_vararg_ambiguous(xs::Tuple{Int,Int,Vararg{Int}})
    return full_vararg_ambiguous_func(xs...)
end
changing_vararg_ambiguous_func(x, y::Int, zs::Int...) = 1
changing_vararg_ambiguous_func(x::Int, y, zs::Int...) = 2
changing_vararg_ambiguous_func(x::Int, y::Number) = 3
function call_changing_vararg_ambiguous(xs::Tuple{Int,Int,Vararg{Int}})
    return changing_vararg_ambiguous_func(xs...)
end
invoke_cached_only_int(x::Int) = x
invoke_cached_string(x) = invoke(invoke_cached_only_int, Tuple{String}, x)
call_invoke_cached_string(x) = invoke_cached_string(x)
invoke_cached_ambiguous(x, y::Int) = 1
invoke_cached_ambiguous(x::Int, y) = 2
invoke_cached_ambiguous_int(x) = @invoke invoke_cached_ambiguous(x::Int, x::Int)
call_invoke_cached_ambiguous_int(x) = invoke_cached_ambiguous_int(x)
invoke_old_world_only_int(x::Int) = x
invoke_old_world_string(x) = invoke(invoke_old_world_only_int, Tuple{String}, x)
call_invoke_old_world_string(x) = invoke_old_world_string(x)

multi_ambiguous_func(x::Number, y::Int) = x + y
multi_ambiguous_func(x::Int, y::Number) = x - y
multi_ambiguous_func(x::AbstractString, y::String) = x * y
multi_ambiguous_func(x::String, y::AbstractString) = y * x

kwfunc(; code::String="code", message::String="message", data=nothing) = (code, message, data)
kwdispatch(x::Int; a=1) = x
kwdispatch(x::String; b=1) = x
kwslurp(; a=1, kwargs...) = (a, kwargs)
kwpos(x::Int; y=1) = (x, y)
kwvaropt(pos...; y=1) = (pos, y) # optional keyword + positional vararg
struct KwCallable end
(::KwCallable)(x::Int; y=1) = (x, y)

@testset HierarchicalTestSet "MethodErrorReport" begin
    @testset "NoMethodMatchReport" begin
        # no report when method exists
        let result = analyze_call((Int,)) do x
                sin(x)
            end
            @test isempty(get_reports(result))
        end

        # basic method error
        let result = analyze_call() do
                sin('4')
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `sin(::Char)`")
            @test occursin("The function `sin` exists, but no method is defined", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("\n- `sin(!Matched::", message)
            @test occursin("\n  @ Base", message)
            @test occursin("\n- ...", message)
        end

        let result = analyze_call(call_method_error_callable, (MethodErrorCallable,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `(::")
            @test occursin("MethodErrorCallable)(::String)`", message)
            @test occursin("The object of type `", message)
            @test occursin("MethodErrorCallable` exists", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("MethodErrorCallable)(x::$Int)`\n  @", message)
        end

        let result = analyze_call(call_captured_method_error, ())
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test occursin("The object of type `", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("(x::$Int)`\n  @", message)
        end

        let result = analyze_call(
                call_method_error_parametric_callable, (MethodErrorParametricCallable,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test occursin("The object of type `", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("MethodErrorParametricCallable)(x::$Int)`", message)
        end

        let result = analyze_call(
                call_abstract_method_error_callable, (AbstractMethodErrorCallable,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test occursin("The object of type `", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("AbstractMethodErrorCallable)(x::$Int)`", message)
        end

        let result = analyze_call(
                call_method_error_world_age_callable, (MethodErrorWorldAgeCallable,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            @eval (::MethodErrorWorldAgeCallable)(x::String) = x
            message = sprint(JET.print_report_message, r)
            @test occursin("Closest candidates are:", message)
            @test occursin("MethodErrorWorldAgeCallable)(x::String)`", message)
            @test occursin("method too new to be called from this world context", message)
        end

        let result = analyze_call(call_method_error_constructor, ())
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `")
            @test occursin("MethodErrorConstructor(::String)`", message)
            @test occursin("The type `", message)
            @test occursin("MethodErrorConstructor` exists", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("MethodErrorConstructor(!Matched::$Int)`", message)
        end

        # abstract type without any constructor
        let result = analyze_call(call_method_error_no_constructor, ())
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            @eval MethodErrorNoConstructor(x::Int) = x
            message = sprint(JET.print_report_message, r)
            @test occursin("No constructors have been defined for `", message)
            @test occursin("MethodErrorNoConstructor`.", message)
            @test !occursin("exists", message)
            @test !occursin("Closest candidates are:", message)
        end

        # object without any callable method
        let result = analyze_call(
                call_method_error_not_callable, (MethodErrorNotCallable,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test occursin("MethodErrorNotCallable` are not callable.", message)
            @test !occursin("exists", message)
            @test !occursin("Closest candidates are:", message)
        end

        # singleton object without any callable method
        let result = analyze_call(call_method_error_not_callable_singleton, ())
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            @eval (::MethodErrorNotCallableSingleton)(x::Int) = x
            message = sprint(JET.print_report_message, r)
            @test occursin("MethodErrorNotCallableSingleton` are not callable.", message)
            @test !occursin("exists", message)
        end

        # vararg method of a callable object: candidate scoring must not crash
        let result = analyze_call(
                call_method_error_vararg_callable, (MethodErrorVarargCallable,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test occursin("The object of type `", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("(xs::$Int...)`", message)
            @test !endswith(message, '\n')
        end

        # splat call with `Vararg` argument types: hint must not crash `Base` printing
        let result = analyze_call(call_vararg_splat_method_error, (Vector{String},))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message,
                "MethodError: no matching method found `vararg_only_int(::String")
            @test occursin("The function `vararg_only_int` exists", message)
            @test occursin("Closest candidates are:", message)
            @test !endswith(message, '\n')
        end

        # `Core.kwcall` signatures get no misleading candidate hints
        let result = analyze_call(call_kwcall_no_match_method_error, (String,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `kwcall(")
            @test !occursin("exists", message)
            @test !occursin("Closest candidates are:", message)
        end

        # ambiguous `Core.kwcall` dispatch is reported alongside the keyword diagnostic
        let result = analyze_call(call_kwambig_method_error, (Int, Int))
            reports = get_reports(result)
            @test length(reports) == 2
            ambiguity = only(r for r in reports if r isa AmbiguousMethodReport)
            kwarg = only(r for r in reports if r isa UnsupportedKeywordArgReport)
            @test kwarg.unsupported == [:z]
            message = sprint(JET.print_report_message, ambiguity)
            @test startswith(message, "MethodError: `kwcall(")
            # Defining an internal `Core.kwcall` method is not a source-level fix.
            @test !occursin("Possible fix, define:", message)
            @test occursin("To resolve the ambiguity", message)
        end

        # keyword suppression is per-branch: a union-split branch without any positional
        # method keeps its no-match report
        let result = analyze_call(call_kwsplit_method_error, (Union{Int,String},))
            reports = get_reports(result)
            @test length(reports) == 2
            kwarg = only(r for r in reports if r isa UnsupportedKeywordArgReport)
            no_match = only(r for r in reports if r isa NoMethodMatchReport)
            @test kwarg.unsupported == [:z]
            @test no_match.union_split == 2 && length(no_match.t) == 1
            message = sprint(JET.print_report_message, no_match)
            @test startswith(message, "MethodError: no matching method found `kwcall(")
            @test occursin("::String", message)
        end

        # while branches explained by the keyword diagnostic are still suppressed
        let result = analyze_call(call_kwcall_union_explained, (Union{Int,String},))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport
            @test r.unsupported == [:kw]
        end

        # open-ended `Vararg` signatures are not classified by the ambiguity flag alone
        let result = analyze_call(call_vararg_ambiguous, (Tuple{Vararg{Int}},))
            r = only(get_reports(result))
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `vararg_ambiguous_func(")
            @test occursin("The function `vararg_ambiguous_func` exists", message)
        end

        # fixed-length abstract signatures can also mix ambiguity and no-match regions
        let result = analyze_call(call_partial_ambiguous, (Number,))
            @test only(get_reports(result)) isa NoMethodMatchReport
        end

        # every arity represented by this open-ended `Vararg` is ambiguous
        let result = analyze_call(
                call_full_vararg_ambiguous, (Tuple{Int,Int,Vararg{Int}},))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa AmbiguousMethodReport && r.union_split == 0
            @test length(r.methods) == 2
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: `full_vararg_ambiguous_func(")
            @test occursin("::Vararg{$Int})` is ambiguous.", message)
        end

        # the conflicting candidates may change between represented arities
        let result = analyze_call(
                call_changing_vararg_ambiguous, (Tuple{Int,Int,Vararg{Int}},))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa AmbiguousMethodReport && length(r.methods) == 3
            message = sprint(JET.print_report_message, r)
            @test !occursin("Possible fix, define:", message)
            @test occursin("To resolve the ambiguity", message)
        end

        # ambiguous method error
        let result = analyze_call() do
                ambiguous_func(1, 2)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa AmbiguousMethodReport && r.union_split == 0
            @test length(r.methods) == 2
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: `ambiguous_func(::$Int, ::$Int)` is ambiguous.")
            @test occursin("\n\nCandidates:\n", message)
            @test occursin("\n- `ambiguous_func(x::$Int, y)`\n  @", message)
            @test occursin("\n- `ambiguous_func(x, y::$Int)`\n  @", message)
            @test occursin("\n\nPossible fix, define: `ambiguous_func(::$Int, ::$Int)`", message)
        end

        # union split case: ambiguity and no-match branches
        let result = analyze_call((Union{Int,String},)) do x
                union_ambiguous_func(x, 1)
            end
            reports = get_reports(result)
            @test length(reports) == 2
            no_match = only(r for r in reports if r isa NoMethodMatchReport)
            ambiguity = only(r for r in reports if r isa AmbiguousMethodReport)
            @test no_match.union_split == ambiguity.union_split == 2
            @test length(no_match.t) == 1
            @test length(ambiguity.t::Vector{Any}) == 1
            @test length(only(ambiguity.methods::Vector{Vector{Method}})) == 2
            no_match_message = sprint(JET.print_report_message, no_match)
            ambiguity_message = sprint(JET.print_report_message, ambiguity)
            @test startswith(no_match_message, "MethodError: no matching method found `union_ambiguous_func(::String, ::$Int)`")
            @test occursin(" (1/2 union split)\n\nThe function `union_ambiguous_func` exists", no_match_message)
            @test occursin("Closest candidates are:", no_match_message)
            @test startswith(ambiguity_message, "MethodError: `union_ambiguous_func(::$Int, ::$Int)` is ambiguous. ")
            @test occursin("(1/2 union split)\n\nCandidates:\n- `", ambiguity_message)
            @test !endswith(ambiguity_message, '\n')
        end

        # union split case: multiple ambiguous branches are aggregated into one report
        let result = analyze_call((Union{Int,String}, Union{Int,String})) do x, y
                multi_ambiguous_func(x, y)
            end
            reports = get_reports(result)
            @test length(reports) == 2
            no_match = only(r for r in reports if r isa NoMethodMatchReport)
            ambiguity = only(r for r in reports if r isa AmbiguousMethodReport)
            @test no_match.union_split == ambiguity.union_split == 4
            @test length(no_match.t) == 2
            ts = ambiguity.t::Vector{Any}
            methodss = ambiguity.methods::Vector{Vector{Method}}
            @test length(ts) == 2 && length(methodss) == 2
            @test all(methods -> length(methods) == 2, methodss)
            message = sprint(JET.print_report_message, ambiguity)
            @test startswith(message, "MethodError: `multi_ambiguous_func(::")
            @test occursin("` are ambiguous. (2/4 union split)", message)
            @test occursin("For `multi_ambiguous_func(::$Int, ::$Int)`:", message)
            @test occursin("For `multi_ambiguous_func(::String, ::String)`:", message)
            @test length(findall("Candidates:", message)) == 2
            @test occursin("Possible fix, define: `multi_ambiguous_func(::$Int, ::$Int)`", message)
            @test occursin("Possible fix, define: `multi_ambiguous_func(::String, ::String)`", message)
        end

        # union split case: only one branch fails
        let result = analyze_call((Union{Int,String},)) do x
                only_int(x)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 2 && length(r.t) == 1
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `only_int(::String)`")
            @test occursin(" (1/2 union split)\n\nThe function `only_int` exists", message)
            @test occursin("Closest candidates are:", message)
            @test occursin("\n- `only_int(!Matched::$Int)`", message)
        end

        let result = analyze_call(call_nested_only_int, (String,); report_target_modules=(@__MODULE__,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            @test related_frame_kinds(r) == [
                RelatedViaFrame,
                RelatedEntryFrame,
            ]
            @test related_frame_signatures(r) == [
                "nested_only_int_outer(x::String)",
                "call_nested_only_int(x::String)",
            ]
        end

        # union split case: all branches fail
        let result = analyze_call((Union{String,Symbol},)) do x
                only_int(x)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 2 && length(r.t) == 2
            message = sprint(JET.print_report_message, r)
            @test occursin("For `only_int(::String)`:", message)
            @test occursin("For `only_int(::Symbol)`:", message)
            @test length(findall("Closest candidates are:", message)) == 2
        end

        # `invoke` fails for the requested signature regardless of the argument types
        let result = analyze_call((Int,)) do x
                invoke(only_int, Tuple{Any}, x)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NoMethodMatchReport && r.union_split == 0
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: no matching method found `only_int(::Any)`")
            @test occursin("The function `only_int` exists", message)
            @test occursin("\n- `only_int(::$Int)`", message)
        end
        let result = analyze_call((Int,)) do x
                @invoke ambiguous_func(x::Int, x::Int)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa AmbiguousMethodReport && r.union_split == 0
            @test length(r.methods) == 2
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "MethodError: `ambiguous_func(::$Int, ::$Int)` is ambiguous.")
            @test occursin("\n\nPossible fix, define: `ambiguous_func(::$Int, ::$Int)`", message)
        end
        let result = analyze_call((Int,)) do x
                @invoke ambiguous_func(x::Any, x::Int)
            end
            @test isempty(get_reports(result))
        end
        # `invoke` throws a `TypeError` instead
        let result = analyze_call((String,)) do x
                invoke(only_int, Tuple{Float64}, x)
            end
            @test !any(r -> r isa MethodErrorReport, get_reports(result))
        end
        # the function or the signature may differ at runtime
        let result = analyze_call((Function, Int)) do f, x
                invoke(f, Tuple{Any}, x)
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Type{<:Tuple{Any}}, Int)) do T, x
                invoke(only_int, T, x)
            end
            @test isempty(get_reports(result))
        end
        # a method defined for the signature invalidates the cached report; analyze via a
        # caller since the entry frame is always re-inferred
        let result = analyze_call(call_invoke_cached_string, (String,))
            @test only(get_reports(result)) isa NoMethodMatchReport
            @eval invoke_cached_only_int(x::String) = x
            @test isempty(get_reports(analyze_call(call_invoke_cached_string, (String,))))
        end
        let result = analyze_call(call_invoke_cached_ambiguous_int, (Int,))
            @test only(get_reports(result)) isa AmbiguousMethodReport
            @eval invoke_cached_ambiguous(x::Int, y::Int) = 3
            @test isempty(get_reports(analyze_call(call_invoke_cached_ambiguous_int, (Int,))))
        end
        # the report from an analysis in a world before the method definition is not reused
        let world = Base.get_world_counter()
            @eval invoke_old_world_only_int(x::String) = x
            analyzer = JETLSCore.LSAnalyzer(world; report_target_modules = nothing)
            result = JET.analyze_and_report_call!(analyzer, call_invoke_old_world_string, (String,))
            @test only(get_reports(result)) isa NoMethodMatchReport
            @test isempty(get_reports(analyze_call(call_invoke_old_world_string, (String,))))
        end
    end

    @testset "UnsupportedKeywordArgReport" begin
        # a single unsupported keyword argument
        let result = analyze_call() do
                kwfunc(; result="result")
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport
            @test r.ftype === typeof(kwfunc)
            @test r.unsupported == [:result]
        end

        # a callee without any keyword-accepting method: the keyword diagnostic
        # supersedes the no-match report on the raw `Core.kwcall` signature
        let result = analyze_call(call_kwcall_method_error, (Int,))
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport
            @test r.ftype === typeof(nokw_func)
            @test r.unsupported == [:kw]
        end

        # only the unsupported keywords are reported, supported ones are ignored
        let result = analyze_call() do
                kwfunc(; code="c", result="result", other=1)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport && r.unsupported == [:result, :other]
        end

        # no report when all keywords are supported
        let result = analyze_call() do
                kwfunc(; code="c", data=42)
            end
            @test isempty(get_reports(result))
        end

        # every positional branch rejects the keyword combination, but for different names
        let result = analyze_call((Union{Int,String},)) do x
                kwdispatch(x; a=1, b=1)
            end
            r = only(get_reports(result))
            @test r isa UnsupportedKeywordArgReport
            @test r.combination && r.unsupported == [:a, :b]
            message = sprint(JET.print_report_message, r)
            @test startswith(message, "unsupported combination of keyword arguments `a`, `b` in `kwdispatch(")
        end

        # no report when the method slurps `kwargs...` (accepts any keyword)
        let result = analyze_call() do
                kwslurp(; whatever=1)
            end
            @test isempty(get_reports(result))
        end

        # unsupported keyword combined with positional arguments
        let result = analyze_call((Int,)) do x
                kwpos(x; z=2)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport && r.unsupported == [:z]
        end

        # supported keyword with positional arguments: no report
        let result = analyze_call((Int,)) do x
                kwpos(x; y=2)
            end
            @test isempty(get_reports(result))
        end

        # a non-constant callable object (resolved via its type, not a singleton instance)
        let result = analyze_call((KwCallable, Int)) do c, x
                c(x; z=2)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport
            @test r.ftype === KwCallable && r.unsupported == [:z]
        end

        # splatted positional arguments leave a trailing `Vararg` in the call's argtypes, which
        # must be kept intact rather than widened into a bogus signature element
        let result = analyze_call((Tuple{Vararg{Int}},)) do args
                kwvaropt(args...; z=2)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa UnsupportedKeywordArgReport
            @test r.ftype === typeof(kwvaropt) && r.unsupported == [:z]
            @test r.posargtypes == Any[Vararg{Int}]
        end
    end
end

@testset "JET_METHOD_TABLE overlays" begin
    @testset "`include`" begin
        for argtypes in ((Module, String), (typeof(identity), Module, String))
            result = analyze_call(Base.include, argtypes)
            @test isempty(get_reports(result))
        end
    end

    @testset "`Libdl.dlsym` (sym type: $(S))" for S in (Symbol, String)
        let result = analyze_call(Libdl.dlsym, (Ptr{Cvoid}, S))
            @test isempty(get_reports(result))
            @test JET.get_result(result) === Ptr{Cvoid}
        end
        let result = analyze_call((Ptr{Cvoid}, S)) do hnd, name
                Libdl.dlsym(hnd, name; throw_error=false)
            end
            @test isempty(get_reports(result))
            @test JET.get_result(result) === Union{Nothing,Ptr{Cvoid}}
        end
        let result = analyze_call((Ptr{Cvoid}, S)) do hnd, name
                Ptr{Ptr{Float64}}(Libdl.dlsym(hnd, name))
            end
            @test isempty(get_reports(result))
            @test JET.get_result(result) === Ptr{Ptr{Float64}}
        end
    end

    @testset "`in(x, ::Tuple)`" begin
        # JuliaLang/julia#61526
        let result = analyze_call((Vector{String},String,)) do xs, x
                x in tuple(xs) ? 0 : 1
            end
            @test isempty(get_reports(result))
        end
    end

    @testset "`mapreduce_impl(f, op, ::SkipMissing, ...)` (JuliaLang/julia#63353)" begin
        # an array argument inferred as `Any` shouldn't pick up the `Union{Nothing,Some}`
        # results of the `SkipMissing` methods
        let result = analyze_call((Any,Int)) do A, n
                Base.mapreduce_impl(x -> x isa Pair, &, A, 1, n)
            end
            @test CC.widenconst(JET.get_result(result)) === Bool
        end
        let result = analyze_call((Any,Int); report_target_modules=(@__MODULE__,)) do A, n
                Base.mapreduce_impl(x -> x isa Pair, &, A, 1, n) ? 1 : 2
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Vector{Union{Missing,Int}},)) do x
                sum(skipmissing(x))
            end
            @test isempty(get_reports(result))
            @test CC.widenconst(JET.get_result(result)) === Int
        end
    end

    @testset "`Type{Union{}}` arities (JuliaLang/julia#63338)" begin
        @testset "$f $argtypes" for (f, argtypes, expected) in (
                (complex, (Type{Union{}},), Union{}),
                (real, (Type{Union{}},), Union{}),
                (float, (Type{Union{}},), Union{}),
                (Base.IndexStyle, (Type{Union{}},), IndexLinear()),
                (Base.BroadcastStyle, (Type{Union{}},), Base.Broadcast.Unknown()),
                (Base.OrderStyle, (Type{Union{}},), Base.Ordered()),
                (Base.ArithmeticStyle, (Type{Union{}},), Base.ArithmeticUnknown()),
                (Base.RangeStepStyle, (Type{Union{}},), Base.RangeStepIrregular()),
                (Base.elsize, (Type{Union{}},), 0),
                (Base.typeinfo_eltype, (Type{Union{}},), nothing),
                (Base.Iterators.flatten_iteratorsize, (Base.HasLength,Type{Union{}}), Base.HasLength()),
                (Base.Iterators.flatten_iteratorsize, (Base.HasShape{1},Type{Union{}}), Base.HasLength()),
                (Base.Iterators.flatten_length, (Any,Type{Union{}}), 0),
            )
            let result = analyze_call(f, argtypes)
                @test isempty(get_reports(result))
                @test JET.get_result(result) === CC.Const(expected)
            end
            for extras in ((Any,), (Any,Any))
                result = analyze_call(f, (argtypes...,extras...))
                @test JET.get_result(result) === Union{}
                @test CC.widenconst(result.result.exc_result) === MethodError
            end
        end
    end

    @testset "numeric bottom guards" begin
        let result = analyze_call((Any,Any)) do a, b
                complex(a, b)
            end
            @test isempty(get_reports(result))
            @test JET.get_result(result) === Complex
        end
        for report_target_modules in (nothing, (@__MODULE__,))
            let result = analyze_call((Any,Any); report_target_modules) do a, b
                    complex(a, b) / 2
                end
                @test isempty(get_reports(result))
            end
            for T in (Float32, Float64)
                let result = analyze_call(complex, (T,T); report_target_modules)
                    @test isempty(get_reports(result))
                    @test JET.get_result(result) === Complex{T}
                end
                for V in (Vector{T}, StridedVector{T})
                    let result = analyze_call((V,); report_target_modules) do x
                            complex(x[1], x[2]) / 2
                        end
                        @test isempty(get_reports(result))
                    end
                    let result = analyze_call((V,V); report_target_modules) do a, b
                            complex.(a, b) ./ 2
                        end
                        @test isempty(get_reports(result))
                    end
                end
            end
        end
    end

    @testset "trait combinators and empty flatten" begin
        let result = analyze_call((Any,)) do x
                IndexStyle(x, IndexCartesian())
            end
            @test isempty(get_reports(result))
            @test CC.widenconst(JET.get_result(result)) === IndexCartesian
        end
        for I in (Tuple{}, Vector{Union{}})
            T = Base.Iterators.Flatten{I}
            let result = analyze_call(Base.IteratorSize, (Type{T},))
                @test isempty(get_reports(result))
                @test JET.get_result(result) === CC.Const(Base.HasLength())
            end
            let result = analyze_call(length, (T,))
                @test isempty(get_reports(result))
                @test JET.get_result(result) === CC.Const(0)
            end
        end
    end
end

kwreq(; x) = x            # required keyword x
kwreq2(; x, y=2) = (x, y) # required x, optional y
kwopt(; x=1) = x          # optional keyword x
kwfwd(; kws...) = kwreq(; kws...) # forwards slurped keywords to a required-keyword function
kwreqpos(pos; x) = (pos, x)
kwfwdpos(; kws...) = kwreqpos(42; kws...)
kwvarpos(pos...; x) = (pos, x) # required keyword + positional vararg
kwcaller() = kwreq()      # never supplies the required keyword
module UndefKeywordExternalModule
    libkwreq(; x) = x
end

@testset "UndefKeywordErrorReport" begin
    # required keyword missing on a direct call (no keyword sorter)
    let result = analyze_call() do
            kwreq()
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefKeywordErrorReport && r.var === :x
    end

    # required keyword missing while another keyword is provided (via keyword sorter)
    let result = analyze_call() do
            kwreq2(; y=3)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefKeywordErrorReport && r.var === :x
    end

    # no report when the required keyword is provided
    let result = analyze_call() do
            kwreq(; x=1)
        end
        @test isempty(get_reports(result))
    end

    # no report for an optional keyword
    let result = analyze_call() do
            kwopt()
        end
        @test isempty(get_reports(result))
    end

    # no false positive when keywords are splatted dynamically: `nt` may supply `x`, so the
    # call does not definitely throw
    let result = analyze_call((NamedTuple,)) do nt
            kwreq(; nt...)
        end
        @test isempty(get_reports(result))
    end

    # splatted positional arguments leave a trailing `Vararg` in the call's argtypes, which
    # must be kept intact rather than widened into a bogus signature element
    let result = analyze_call((Tuple{Vararg{Int}},)) do args
            kwvarpos(args...)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefKeywordErrorReport && r.var === :x
    end

    # signature analysis uses an abstract keyword sorter for keyword-forwarding wrappers,
    # so a required keyword may be supplied by the wrapper's own caller
    let reports = analyze_signature(kwfwd)
        @test isempty(reports)
    end
    let reports = analyze_signature(kwfwdpos)
        @test isempty(reports)
    end
    # ... but a concrete zero-keyword call to the forwarder still reports the real error
    let result = analyze_call(kwfwd, ())
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefKeywordErrorReport && r.var === :x
    end
    let result = analyze_call(kwfwdpos, ())
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefKeywordErrorReport && r.var === :x
    end
    # ... and a non-forwarding function that never supplies the keyword is still reported
    let reports = analyze_signature(kwcaller)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefKeywordErrorReport && r.var === :x
    end

    # Two call sites of the same missing-keyword callee within one frame are reported
    # independently. The report originates on the callee's keyword sorter, inferred once
    # and shared by both sites, but `ls_aggregation_policy` also keys on the attribution
    # (call-site) frame, so the two sites are not collapsed into a single report.
    let result = analyze_call((Bool,)) do c
            if c
                kwreq()
            else
                kwreq()
            end
        end
        reports = get_reports(result)
        @test length(reports) == 2
        @test all(r -> r isa UndefKeywordErrorReport && r.var === :x, reports)
    end

    # the throw happens in the callee's module, but gating is on the caller: a call from a
    # target module is reported even when the function is defined elsewhere
    let result = analyze_call(; report_target_modules=(@__MODULE__,)) do
            UndefKeywordExternalModule.libkwreq()
        end
        reports = get_reports(result)
        @test length(reports) == 1
        @test only(reports) isa UndefKeywordErrorReport
    end
    # ... but not reported when the caller's module is outside the target set
    let result = analyze_call(; report_target_modules=(UndefKeywordExternalModule,)) do
            UndefKeywordExternalModule.libkwreq()
        end
        @test isempty(get_reports(result))
    end
end

@testset "BoundsErrorReport" begin
    # `getindex(::Tuple, ::Int)`
    let result = analyze_call((Tuple{Int},)) do tpl1
            tpl1[1]
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Tuple{Int},)) do tpl1
            tpl1[0]
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === Tuple{Int} && r.i === 0
    end
    let result = analyze_call((Tuple{Any},)) do tpl1
            tpl1[2]
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === Tuple{Any} && r.i === 2
    end

    # `getindex(::NamedTuple, ::Int)`
    let result = analyze_call((Int,)) do x
            (;x)[1]
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Int,Int)) do x, y
            (;x,y)[2]
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Int,)) do x
            (;x)[2]
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === @NamedTuple{x::Int} && r.i === 2
    end

    # `getindex(::Pair, ::Int)`
    let result = analyze_call((Int,Int)) do x, y
            (x=>y)[1]
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Int,Int)) do x, y
            (x=>y)[0]
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === Pair{Int,Int} && r.i === 0
    end

    # `Base.indexed_iterate`
    let result = analyze_call((Tuple{Any,Any},)) do tpl2
            _, _ = tpl2
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Pair{Any,Any},)) do pair
            _, _ = pair
        end
        @test isempty(get_reports(result))
    end
    let result = analyze_call((Tuple{Any,Any},)) do tpl2
            _, _, _ = tpl2
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === Tuple{Any,Any} && r.i === 3
    end
    let result = analyze_call((Pair{Any,Any},)) do pair
            _, _, _ = pair
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === Pair{Any,Any} && r.i === 3
    end

    # `fieldtype`
    let result = analyze_call((Int,Int)) do x, y
            fieldtype((;x,y), 3)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === @NamedTuple{x::Int,y::Int} && r.i === 3
    end
end

ntuple678(nt::Tuple, n::Integer) = ntuple(i -> nt[i], n)
ntuple678(nt::Tuple, ::Val{N}) where N = ntuple678(nt, N)
ntuple_bounds678(x::Int, ::Val{N}) where N = ntuple(i -> x, N)[N+1]

struct NTupleOverride678 end
(::NTupleOverride678)(i::Int) = i
Base.ntuple(::NTupleOverride678, ::Int) = sin("custom ntuple")

@testset "ntuple overlay" begin
    # xref: https://github.com/aviatesk/JET.jl/pull/874
    @testset "unknown length" begin
        # aviatesk/JET.jl#678: do not analyze impossible manually unrolled indices.
        for report_target_modules in (nothing, (@__MODULE__,))
            for T in (Int64, Int32)
                let result = analyze_call(ntuple678, (NTuple{4,Float64},T); report_target_modules)
                    @test isempty(get_reports(result))
                end
            end
            # Constant propagation of f alone must still use the unknown-length source.
            let result = analyze_call((Float64,Int); report_target_modules) do x, n
                    nt = (x, 1.0, 2.0, 3.0)
                    ntuple(i -> nt[i], n)
                end
                @test isempty(get_reports(result))
            end
            let result = analyze_call((String,Int); report_target_modules) do x, n
                    ntuple(_ -> sin(x), n)
                end
                @test any(r -> r isa NoMethodMatchReport, get_reports(result))
            end
        end
    end

    @testset "constant length" begin
        for n in (0, 1, 2, 10)
            @test Base.infer_return_type(ntuple678, (NTuple{10,Float64},Val{n});
                interp=LSAnalyzer(; report_target_modules=nothing)) === NTuple{n,Float64}
        end
        let result = analyze_call() do
                ntuple(identity, 2)[3]
            end
            r = only(get_reports(result))
            @test r isa BoundsErrorReport && r.i === 3
        end
        for n in (1, 2)
            let result = analyze_call(ntuple_bounds678, (Int,Val{n}))
                r = only(get_reports(result))
                @test r isa BoundsErrorReport && r.i === n+1
            end
        end
        let result = analyze_call((NTuple{4,Float64},)) do nt
                ntuple(i -> nt[i], Val(4))
            end
            @test isempty(get_reports(result))
        end
    end

    @testset "dispatch and caching" begin
        let result = analyze_call((Int,)) do n
                ntuple(NTupleOverride678(), n)
            end
            @test only(get_reports(result)) isa NoMethodMatchReport
        end
        for _ in 1:2
            @test isempty(get_reports(analyze_call(ntuple678, (NTuple{4,Float64},Int))))
            @test isempty(get_reports(analyze_call(ntuple678, (NTuple{4,Float64},Val{4}))))
            let result = analyze_call(ntuple678, (NTuple{4,Float64},Val{5}))
                r = only(get_reports(result))
                @test r isa BoundsErrorReport && r.i === 5
            end
            @test isempty(get_reports(analyze_call(ntuple678, (NTuple{4,Float64},Val{4}))))
        end
        let result = analyze_call((NTuple{4,Float64},)) do nt
                ntuple678(nt, 4), ntuple678(nt, 4)
            end
            @test isempty(get_reports(result))
        end
    end
end

kwtyped(a::Int; kw::Int=42) = a * kw       # typed keyword with a default, plus a positional
kwtyped2(; x::Int, y::String="s") = (x, y) # required typed x, optional typed y
kwtyped_dispatch(x::Int; kw::Int=1) = x
kwtyped_dispatch(x::String; kw::String="s") = x
kwtypedfwd(; kws...) = kwtyped(1; kws...)   # forwards slurped keywords
kwtypedbad(; _kws...) = kwtyped(1; kw=2.0)   # slurps but hardcodes a mismatching call
module KeywordTypeExternalModule
    libkwtyped(; kw::Int=1) = kw
end
kwtyped_in_worker(a::Int; kw::Int=42) = a * kw
takes_bool(b::Bool) = b
takes_int(i::Int) = i
takes_symbol(s::Symbol) = s
parse_int_or_missing(s::String) = all(isdigit, s) ? parse(Int, s) : missing
get_flag(xs::AbstractVector{<:Union{Missing,Bool}}, i::Int) = xs[i]::Union{Missing,Bool}
parse_flag_or_missing(s::String) = s == "yes" ? true : s == "no" ? false : missing
struct RowWithMissing
    val::Union{Missing,Int}
end
iszero_val(r::RowWithMissing) = r.val == 0
struct Inventory
    name::Symbol
    items::Vector{Any}
    note::Union{Missing,String}
end
struct FlagRow
    flag::Union{Missing,Bool}
    count::Int
end
struct BoxedFlag
    value
    BoxedFlag(s::String) = new(parse_flag_or_missing(s))
end
getrowfield(r::FlagRow, name::Symbol) = getfield(r, name)
getrowfield_wrapped(r::FlagRow, name::Symbol) = getrowfield(r, name)
lookup_flag(s::String, i::Int) = get(() -> parse_flag_or_missing(s), (0,), i)
struct IntOrMissingLookup end
Base.getindex(::IntOrMissingLookup, i::Int) = i == 0 ? missing : 1
struct PositivePredicate
    metadata::Union{Missing,Bool}
end
(::PositivePredicate)(x::Int) = Base.inferencebarrier(x > 0)
const WIDE_METADATA = foldl((T, _) -> Vector{NTuple{128,T}}, 1:4; init=Int)
alternating_with_missing(n::Int) = Tuple{repeat(Any[Int, Nothing], n)..., Missing}
const LOOKUP_TABLE = Dict{Symbol,Int}(:a => 1)
lookup_or_missing(::Missing) = missing
lookup_or_missing(k) = get(LOOKUP_TABLE, k, missing)
const ONLY_INT_METHOD = only(methods(only_int))
integer_as_string(x::Integer) = x::String

@testset HierarchicalTestSet "TypeErrorReport" begin
    @testset "KeywordTypeErrorReport" begin
        # keyword value whose type does not match the declared keyword type
        let result = analyze_call() do
                kwtyped(2; kw=42.0)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa KeywordTypeErrorReport
            @test r.var === :kw && r.expected === Int && r.got === Float64
        end

        # expectations from different positional branches are combined deterministically
        let result = analyze_call((Union{Int,String},)) do x
                kwtyped_dispatch(x; kw=1.0)
            end
            r = only(get_reports(result))
            @test r isa KeywordTypeErrorReport
            @test r.var === :kw && r.expected === Union{Int,String} && r.got === Float64
        end

        # mismatch on a required typed keyword (routed through the keyword sorter)
        let result = analyze_call() do
                kwtyped2(; x=1.0)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa KeywordTypeErrorReport && r.var === :x && r.expected === Int
        end

        # no report when the keyword value type matches
        let result = analyze_call() do
                kwtyped(2; kw=42)
            end
            @test isempty(get_reports(result))
        end

        # no report when the keyword is omitted (the default is used)
        let result = analyze_call() do
                kwtyped(2)
            end
            @test isempty(get_reports(result))
        end

        # no false positive when the value type only sometimes mismatches: the call does not
        # definitely throw, so it is not flagged
        let result = analyze_call((Union{Int,Float64},)) do x
                kwtyped(1; kw=x)
            end
            @test !any(r -> r isa KeywordTypeErrorReport, get_reports(result))
        end

        # no false positive for a keyword-forwarding wrapper analyzed at its zero-keyword
        # signature: a forwarded call carries no statically-known mismatching value
        let result = analyze_call(kwtypedfwd)
            @test isempty(get_reports(result))
        end
        # ... but a hardcoded mismatching call inside a slurping function is still reported
        # (unlike missing keywords, slurping does not mask a value-type mismatch)
        let result = analyze_call(kwtypedbad)
            reports = get_reports(result)
            @test length(reports) == 1
            @test only(reports) isa KeywordTypeErrorReport
        end

        # each reached call site is reported independently (call-site, not throw-site, detection):
        # both branches pass the same mismatching keyword, so throw-site detection — firing once on
        # the shared sorter's fresh inference — would report only one of them
        let result = analyze_call((Bool,)) do c
                if c
                    kwtyped(1; kw=2.0)
                else
                    kwtyped(1; kw=2.0)
                end
            end
            reports = filter(r -> r isa KeywordTypeErrorReport, get_reports(result))
            @test length(reports) == 2
        end

        # a definite type error on a conditional branch is still reported even when the frame
        # returns normally on another path: unlike a missing keyword, a value-type mismatch is
        # never spuriously synthesized on a non-taken branch, so it is not suppressed
        let result = analyze_call((Bool,)) do c
                c ? kwtyped(1; kw=2.0) : 0
            end
            reports = filter(r -> r isa KeywordTypeErrorReport, get_reports(result))
            @test length(reports) == 1
            @test only(reports).var === :kw
        end

        # the throw happens in the callee's module, but gating is on the caller: a call from a
        # target module is reported even when the function is defined elsewhere
        let result = analyze_call(; report_target_modules=(@__MODULE__,)) do
                KeywordTypeExternalModule.libkwtyped(; kw=2.0)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            @test only(reports) isa KeywordTypeErrorReport
        end
        # ... but not reported when the caller's module is outside the target set
        let result = analyze_call(; report_target_modules=(KeywordTypeExternalModule,)) do
                KeywordTypeExternalModule.libkwtyped(; kw=2.0)
            end
            @test isempty(get_reports(result))
        end

        # the keyword types are resolved in the inference world: resolving them in the stale
        # world of the worker task makes Julia warn about the binding access on `stderr`
        mktemp() do path, io
            result = redirect_stderr(io) do
                analyze_call_in_worker() do
                    kwtyped_in_worker(2; kw=42.0)
                end
            end
            r = only(get_reports(result))
            @test r isa KeywordTypeErrorReport
            @test r.var === :kw && r.expected === Int && r.got === Float64
            flush(io)
            @test !occursin("prior to its definition world", read(path, String))
        end
    end

    @testset "TypeAssertErrorReport" begin
        let result = analyze_call((Int,)) do x
                x::Int
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Any,)) do x
                x::Int
            end
            @test isempty(get_reports(result))
        end

        let result = analyze_call() do
                let x = rand()
                    o = x::Int
                    o
                end
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa TypeAssertErrorReport
            @test r.expected === Int && r.actual === Float64
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `typeassert`, expected `$Int`, got a value of type `Float64`"
        end

        let result = analyze_call() do
                (Int)::String
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa TypeAssertErrorReport
            @test r.expected === String && r.actual === CC.widenconst(Core.Const(Int))
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `typeassert`, expected `String`, got Type{$Int}"
        end

        let result = analyze_call((Int,)) do x
                x::1
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa TypeAssertErrorReport
            @test r.expected === Type && r.actual === Int
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `typeassert`, expected `Type`, got a value of type `$Int`"
        end

        let result = analyze_call((Int,)) do x
                x::Some{Union{}}
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa TypeAssertErrorReport
            @test r.expected === Some{Union{}} && r.actual === Int
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `typeassert`, expected `Some{Union{}}`, got a value of type `$Int`"
        end

        let result = analyze_call((Union{Int,Float64},)) do x
                x::Int
            end
            @test isempty(get_reports(result))
        end

        let result = analyze_call((Int,)) do x
                x::Union{}
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Some{Int}, Symbol)) do s, f
                getfield(s, f)::Union{}
            end
            @test isempty(get_reports(result))
        end
    end

    @testset "InvokeTypeErrorReport" begin
        # the signature is not a tuple type
        let result = analyze_call() do
                invoke(sin, :this_should_be_type, 1.0)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa InvokeTypeErrorReport && !r.argument_mismatch
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `invoke`, expected `Type{T} where T<:Tuple`, got a value of type `Symbol`"
        end
        let result = analyze_call((Int,)) do x
                invoke(only_int, Int, x)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa InvokeTypeErrorReport && !r.argument_mismatch
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `invoke`, expected `Type{T} where T<:Tuple`, got Type{$Int}"
        end

        # the arguments do not match the signature
        let result = analyze_call((Float64,)) do x
                @invoke sin(x::Int)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa InvokeTypeErrorReport && r.argument_mismatch
            @test sprint(JETLSCore.JET.print_report_message, r) == "TypeError: in `invoke`: argument type error, expected `Tuple{$Int}`, got a value of type `Tuple{Float64}`"
        end

        # the arguments or the signature may be valid at runtime
        let result = analyze_call((Union{Int,Float64},)) do x
                @invoke only_int(x::Int)
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Any, Float64)) do T, x
                invoke(only_int, T, x)
            end
            @test isempty(get_reports(result))
        end

        # `invoke` with a `Method` is not reported
        let result = analyze_call((Float64,)) do x
                invoke(only_int, ONLY_INT_METHOD, x)
            end
            @test !any(r -> r isa InvokeTypeErrorReport, get_reports(result))
        end

        # errors in the invoked method are not reported as `InvokeTypeErrorReport`
        let result = analyze_call((Int,)) do x
                @invoke integer_as_string(x::Integer)
            end
            reports = get_reports(result)
            @test length(reports) == 1
            @test only(reports) isa TypeAssertErrorReport
        end
    end

    @testset "NonBooleanCondErrorReport" begin
        # no report for boolean condition
        let result = analyze_call((Bool,)) do x
                x ? 1 : 2
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Bool,)) do x
                if x; 1; else; 2; end
            end
            @test isempty(get_reports(result))
        end
        let result = analyze_call((Bool,)) do x
                x && return 1
            end
            @test isempty(get_reports(result))
        end

        # basic non-boolean condition
        let result = analyze_call((Int,)) do x
                x ? 1 : 2
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NonBooleanCondErrorReport && r.union_split == 0
        end
        let result = analyze_call((Int,)) do x
                if x; 1; else; 2; end
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NonBooleanCondErrorReport && r.union_split == 0
        end
        let result = analyze_call((Int,)) do x
                x && return 1
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NonBooleanCondErrorReport && r.union_split == 0
        end

        # union split case: only one branch is non-boolean
        let result = analyze_call((Union{Bool,Int},)) do x
                x ?  1 : 2
            end
            reports = get_reports(result)
            @test length(reports) == 1
            r = only(reports)
            @test r isa NonBooleanCondErrorReport && r.union_split == 2 && length(r.t) == 1
        end

        @testset "possibly `missing` call results" begin
            # `missing` that only comes from `Any`-typed arguments is not reported:
            # `==(::Missing, ::Any)` and `max(::Missing, ::Any)` match `x::Any`
            for (f, argtypes) in (
                    (x -> x == :flag ? 1 : 2, (Any,)),
                    (x -> x in (:a, :b) ? 1 : 2, (Any,)),
                    (x -> takes_bool(x == :flag), (Any,)),
                    (x -> takes_symbol(max(x, :a)), (Any,)),
                    # `Union{Bool,Missing}` from the three-valued logic of Base
                    ((xs, ys) -> xs == ys ? 1 : 2, (Vector{Any}, Vector{Any})),
                    (t -> all(x -> x == 1, t) ? 1 : 2, (Tuple,)),
                    # `Missing` in unused fields of the arguments or of captured objects
                    (inv -> any(x -> x == inv.name, inv.items) ? 1 : 2, (Inventory,)),
                    ((p, xs) -> all(p, xs) ? 1 : 2, (PositivePredicate, Vector{Int})),
                    # `&(::Missing, ::Integer)` would refine `x::Any` to `Union{Missing,Integer}`
                    (x -> (iszero(x & 0x0f); Int(x)), (Any,)),
                    # also when the result of the speculative call is unused
                    (x -> (x & 0x0f; Int(x)), (Any,)),
                )
                @test isempty(get_reports(analyze_call(f, argtypes)))
            end

            # `missing` from argument types involving `Missing` is still reported
            for (f, argtypes) in (
                    (x -> x == 0 ? 1 : 2, (Union{Missing,Int},)),
                    ((xs, i) -> xs[i] == 0 ? 1 : 2, (Vector{Union{Missing,Int}}, Int)),
                    ((xs, i) -> xs[i] ? 1 : 2, (Vector{Union{Missing,Bool}}, Int)),
                    (x -> x ? 1 : 2, (Union{Missing,Bool},)),
                    # `Missing` only in the upper bound of a type variable
                    ((xs, i) -> get_flag(xs, i) ? 1 : 2,
                     (AbstractVector{<:Union{Missing,Bool}}, Int)),
                    # fields read by `getproperty`, including refined ones of untyped fields
                    (r -> r.flag ? 1 : 2, (FlagRow,)),
                    (s -> BoxedFlag(s).value ? 1 : 2, (String,)),
                )
                r = only(get_reports(analyze_call(f, argtypes)))
                @test r isa NonBooleanCondErrorReport && r.union_split == 2 && r.t == Any[Missing]
            end
            let result = analyze_call(x -> takes_symbol(max(x, :a)), (Union{Missing,Symbol},))
                @test only(get_reports(result)) isa NoMethodMatchReport
            end

            # so is `missing` returned by non-Base functions, even for loose argument types
            for (f, argtypes) in (
                    (s -> parse_flag_or_missing(s) ? 1 : 2, (String,)),
                    (s -> parse_flag_or_missing(s) ? 1 : 2, (Any,)),
                    (r -> iszero_val(r) ? 1 : 2, (RowWithMissing,)),
                )
                r = only(get_reports(analyze_call(f, argtypes)))
                @test r isa NonBooleanCondErrorReport && r.union_split == 2 && r.t == Any[Missing]
            end
            for (f, argtypes) in (
                    (s -> takes_int(parse_int_or_missing(s)), (String,)),
                    (s -> takes_bool(parse_flag_or_missing(s)), (String,)),
                )
                @test only(get_reports(analyze_call(f, argtypes))) isa NoMethodMatchReport
            end

            # Widening the result of a constant-propagated call would make the caller use
            # the less precise result inferred without the constants, including `Int` here
            for (f, argtypes) in (
                    (r -> coalesce(getrowfield_wrapped(r, :flag), false) ? 1 : 2, (FlagRow,)),
                    # also through `get` of Base, which forwards the result of the callback
                    (s -> coalesce(lookup_flag(s, 0), false) ? 1 : 2, (String,)),
                )
                @test isempty(get_reports(analyze_call(f, argtypes)))
            end

            # the parameter of `Type{T}`, which is not a `DataType` on Julia 1.14 and later
            @test !Analyzer.mentions_missing(Type{Int})
            @test Analyzer.mentions_missing(Type{Union{Missing,Int}})

            # the traversal of types is bounded by the number of visited types, beyond which
            # types are assumed not to involve `Missing`
            let n = Analyzer.MAX_VISITED_TYPES ÷ 2
                @test Analyzer.mentions_missing(alternating_with_missing(n ÷ 2))
                @test !Analyzer.mentions_missing(alternating_with_missing(n))
            end
            # but adjacent repeated type parameters, e.g. of `NTuple{128,T}`, are visited
            # only once, so that the traversal of `WIDE_METADATA` does not exhaust it
            @test Analyzer.mentions_missing(Tuple{WIDE_METADATA,Missing})

            # known limitations: genuine errors that are not reported
            for (f, argtypes) in (
                    # other uses of widened results
                    (x -> takes_int(x == :flag), (Any,)),
                    # `missing` created in the callee body along with a speculative match
                    (k -> takes_int(lookup_or_missing(k)), (Any,)),
                    # `missing` returned by a callback of the three-valued logic of Base
                    (strs -> all(parse_flag_or_missing, strs) ? 1 : 2, (Vector{String},)),
                    (rows -> all(r -> r.flag, rows) ? 1 : 2, (Vector{FlagRow},)),
                    ((r, xs) -> any(x -> x == r.flag, xs) ? 1 : 2, (FlagRow, Vector{Bool})),
                    # a Base match widens non-Base results too, including `Int`
                    ((x, i) -> x[i] ? 1 : 2, (Union{IntOrMissingLookup,Vector{Bool}}, Int)),
                )
                @test_broken !isempty(get_reports(analyze_call(f, argtypes)))
            end
        end
    end
end

function make_sin_closure()
    x = "julia"
    return () -> sin(x)
end
function make_typed_closure()
    x = "julia"
    return (n::Integer) -> sin(x) + n
end
function make_untyped_closure()
    x = "julia"
    return n -> sin(x) + n
end
function make_safe(x::String)
    enabled = true
    return () -> enabled ? nothing : sin(x)
end
function make_unsafe(x::String)
    enabled = false
    return () -> enabled ? nothing : sin(x)
end
make_task(c) = @async undefined_in_task(c)
struct HasX
    x::Int
end
struct NoX
    y::Int
end
ready(h::HasX) = h.x > 0
ready(n::NoX) = n.y > 0
takes_ints_and_hasx(::Vector{Int}, ::HasX) = nothing
function foreach_ready(hs::Vector{HasX})
    xs = Int[]
    foreach(hs) do h
        ready(h) && takes_ints_and_hasx(xs, h)
    end
end

@testset "closures are inferred where they are constructed" begin
    let result = @analyze_call make_sin_closure()
        r = only(get_reports(result))
        @test r isa NoMethodMatchReport
    end

    # so is a closure whose argument types are all declared, but not one with undeclared
    # argument types, which is inferred only where it is called
    let result = @analyze_call make_typed_closure()
        @test only(get_reports(result)) isa NoMethodMatchReport
    end
    let result = @analyze_call make_untyped_closure()
        @test isempty(get_reports(result))
    end

    # the body of a `Task` that the analyzed code never calls
    let result = @analyze_call make_task(1)
        r = only(get_reports(result))
        @test r isa UndefVarErrorReport && r.var == GlobalRef(@__MODULE__, :undefined_in_task)
    end

    # a closure with arguments is not inferred with `Any` arguments, which `ready(h)` would
    # refine to `Union{HasX,NoX}`
    let result = @analyze_call foreach_ready(HasX[])
        @test isempty(get_reports(result))
    end

    @testset "captured constants" begin
        let result = analyze_call(make_safe, (String,))
            @test isempty(get_reports(result))
            @test isempty(analyze_signature(make_safe))
        end
        let result = analyze_call(make_unsafe, (String,))
            @test only(get_reports(result)) isa NoMethodMatchReport
            @test only(analyze_signature(make_unsafe)) isa NoMethodMatchReport
        end
    end

    @testset "closure body invalidation" begin
        let mod = Module(gensym(:ClosureInvalidation))
            make, entry = Core.eval(mod, quote
                body(x) = x
                make(x::String) = () -> body(x)
                entry(x::String) = make(x)
                (make, entry)
            end)
            analyzer = LSAnalyzer(; report_target_modules=nothing)
            result = JET.analyze_and_report_call!(analyzer, make, (String,))
            @test isempty(get_reports(result))
            ci = get(CC.code_cache(analyzer), result.result.linfo, nothing)::Core.CodeInstance
            @test ci.owner === CC.cache_owner(analyzer)
            @test ci.max_world == typemax(UInt)
            result = JET.analyze_and_report_call!(analyzer, entry, (String,))
            @test isempty(get_reports(result))

            suppress_overwrite_warnings() do
                Core.eval(mod, :(body(x) = sin(x)))
            end
            @test ci.max_world < Base.get_world_counter()
            updated_analyzer = LSAnalyzer(; report_target_modules=nothing)
            @test CC.cache_owner(updated_analyzer) === CC.cache_owner(analyzer)
            result = JET.analyze_and_report_call!(updated_analyzer, entry, (String,))
            @test any(r -> r isa NoMethodMatchReport, get_reports(result))
        end
    end
end

takes_hasx(h::HasX) = h.x
int_float_or_string(::Int) = 1
int_float_or_string(::Float64) = 2
int_float_or_string(::String) = 3
int_or_string(::Union{Int,String}) = nothing
struct AnyBox
    v::Any
end
struct NumberOrNothingBox
    v::Union{Nothing,Number}
end
const JoinableTuples = Union{Float64,Tuple{Union{Int,String}},Tuple{Union{Int,Symbol}}}
takes_joinable_tuples(::JoinableTuples) = nothing
also_takes_joinable_tuples(::JoinableTuples) = nothing
struct AnyAndIntOrNothing
    x::Any
    y::Union{Nothing,Int}
end
takes_any_and_int(_, ::Int) = nothing
function check_any_and_int(b::AnyAndIntOrNothing)
    takes_any_and_int(b.x, (b.x isa Union{Int,Float64} || return; b.y))
    return takes_int(b.y)
end
takes_tuple_or_number(::Union{Tuple{Int},Tuple{String},Float64,Symbol}) = nothing
takes_mergeable_tuples(::Union{
    Tuple{Number,Integer},
    Tuple{Symbol,Union{Int,String}},
    Tuple{Union{Int,String},Union{Nothing,Int}}}
) = nothing
struct MaybeUndefBox
    k::Bool
    v::Any
    MaybeUndefBox(k::Bool) = new(k)
end
function check_maybe_undef_box(b::MaybeUndefBox)
    # makes `b` a `PartialStruct`, so that the refinement by the call below also records
    # that `v` is defined
    b.k === true || return nothing
    int_float_or_string(b.v)
    isdefined(b, :v) || sin("julia")
    return nothing
end
named(s::Symbol) = !isempty(string(s))
named(s::AbstractString) = !isempty(s)
hasname(::Nothing) = false
hasname(s::Symbol) = !isempty(string(s))
hasname(s::AbstractString) = !isempty(s)
is_int_or_string(x) = x isa Union{Int,String}
is_int_or_string_overloaded(x) = x isa Union{Int,String}
is_int_or_string_overloaded(::Int) = true
is_int_or_string_overloaded(::String) = true
is_int_or_some_string(::Int) = true
is_int_or_some_string(x::Union{String,Symbol}) = x isa String
keep_cond(c::Bool, ::Union{Int,String}) = c
named_twice(_, s::Symbol) = !isempty(string(s))
named_twice(_, s::AbstractString) = !isempty(s)
is_number(::Int) = true
is_number(::Float64) = true
is_number(::Nothing) = false
takes_number(::Number) = nothing
int_float_or_string_and_any(::Union{Int,Float64,String}, _) = nothing
float_or_string(::Union{Float64,String}) = nothing

@testset "slot refinements from method signatures" begin
    # refinements that split a component of the argument type into the argument types of
    # the matched methods, e.g. `Any` into `Union{HasX,NoX}`, are widened back to that
    # component
    for (f, argtypes) in (
            (h -> (ready(h); h.x), (Any,)),
            (h -> (ready(h); takes_hasx(h)), (Any,)),
            (x -> (int_float_or_string(x); takes_int(x)), (Number,)),
            (x -> (int_float_or_string(x); int_or_string(x)), (Union{Number,String},)),
            (b -> (ready(b.v); b.v.x), (AnyBox,)),
            # so are the refinements in the branches on a `Bool` result, e.g. of `x::Any`
            # into `Union{Symbol,AbstractString}`, also when a method returns `false`, or of a
            # field
            (x -> named(x) && takes_symbol(x), (Any,)),
            (x -> named(x) || takes_symbol(x), (Any,)),
            (x -> named_twice(x, x) && takes_symbol(x), (Any,)),
            (x -> hasname(x) && takes_symbol(x), (Any,)),
            (b -> named(b.v) && takes_symbol(b.v), (AnyBox,)),
            # while keeping the exclusion of `Nothing`, for which a method returns `false`
            (x -> is_number(x) && takes_number(x), (Union{Nothing,Number},)),
            # and of a match whose signature joins multiple components, e.g. when the call is
            # not union-split for its cost
            ((x, y) -> (int_float_or_string_and_any(x, y); float_or_string(x)),
             (Union{Nothing,Number,AbstractString}, Union{Nothing,Int,String})),
        )
        @test isempty(get_reports(analyze_call(f, argtypes)))
    end

    # other refinements are kept
    let result = analyze_call(x -> (takes_int(x); x.x), (Any,))
        r = only(get_reports(result))
        @test r isa FieldErrorReport && r.field === :x
    end
    # so the error at the refining call is not reported again afterwards
    let result = analyze_call(x -> (takes_int(x); x + 1), (Union{Nothing,Int},))
        r = only(get_reports(result))
        @test r isa NoMethodMatchReport && r.t == Any[Tuple{typeof(takes_int),Nothing}]
    end
    # as is a branch refinement excluding a component, e.g. `Nothing` for which `hasname`
    # returns `false`
    let result = analyze_call(x -> hasname(x) && takes_symbol(x), (Union{Nothing,Symbol,String},))
        r = only(get_reports(result))
        @test r isa NoMethodMatchReport && r.t == Any[Tuple{typeof(takes_symbol),String}]
    end
    # and branch refinements by a callee, e.g. `x isa Union{Int,String}` in a predicate, or
    # propagated from a `Conditional` argument, e.g. of `!`
    for (f, argtypes) in (
            (x -> is_int_or_string(x) && takes_symbol(x), (Any,)),
            (x -> is_int_or_string_overloaded(x) && takes_symbol(x), (Any,)),
            (b -> !(b.v isa Union{Int,String}) || takes_symbol(b.v), (AnyBox,)),
        )
        @test only(get_reports(analyze_call(f, argtypes))) isa NoMethodMatchReport
    end
    # known limitation: a refinement is widened even when a call fails for all of its types,
    # e.g. `takes_symbol` for `Union{Int,String}`, so such errors are not reported
    for (f, argtypes) in (
            (x -> is_int_or_some_string(x) && takes_symbol(x), (Any,)),
            (x -> keep_cond(x isa Union{Int,String}, x) && takes_symbol(x), (Any,)),
        )
        reports = get_reports(analyze_call(f, argtypes))
        @test_broken length(reports) == 1 && only(reports) isa NoMethodMatchReport
    end
    # also when another component is split, e.g. `Union{Nothing,Number}` is refined to
    # `Number` rather than to `Union{Int,Float64}`
    let result = analyze_call(x -> (int_float_or_string(x); int_or_string(x)), (Union{Nothing,Number},))
        r = only(get_reports(result))
        @test r isa NoMethodMatchReport &&
            r.t == Any[Tuple{typeof(int_float_or_string),Nothing}]
    end
    # or when components are joined, e.g. into `Tuple{Union{Int,String,Symbol}}`
    let result = analyze_call(x -> (takes_joinable_tuples(x); also_takes_joinable_tuples(x)), (Union{Nothing,JoinableTuples},))
        r = only(get_reports(result))
        @test r isa NoMethodMatchReport &&
            r.t == Any[Tuple{typeof(takes_joinable_tuples),Nothing}]
    end
    # joining components does not split them, so `Tuple{Union{Nothing,Int}}` stays
    # refined to `Tuple{Int}` within the joined `Tuple{Union{Int,String}}`
    let result = analyze_call((Union{Tuple{Union{Nothing,Int}},Tuple{String},Float64,Symbol},)) do x
            takes_tuple_or_number(x)
            x isa Tuple && int_or_string(x[1])
        end
        @test isempty(get_reports(result))
    end
    # nor do parts merging into a single type within a component, e.g. `Tuple{Int,Integer}`
    # and `Tuple{Real,Integer}` within `Tuple{Real,Real}`
    # known limitation: inference joins the types for the matches with `tmerge`, which widens
    # the widened `Tuple{Union{Int,AbstractString},Any}` joined with the other tuple types,
    # so the refinement within `Tuple{Real,Real}` is lost
    let result = analyze_call((Union{Tuple{Union{Int,AbstractString},Any},
                                     Tuple{Union{Int,Symbol},Any},
                                     Tuple{Real,Real}},)) do x
            takes_mergeable_tuples(x)
            x isa Tuple{AbstractFloat,AbstractFloat} && takes_int(x[2])
        end
        @test_broken isempty(get_reports(result))
    end
    # field refinements through `MustAlias` (v1.14 and later)
    @static if isdefinedglobal(CC, :form_mustalias_refinement)
        let result = analyze_call((NumberOrNothingBox,)) do b
                int_float_or_string(b.v)
                int_or_string(b.v)
            end
            r = only(get_reports(result))
            @test r isa NoMethodMatchReport &&
                r.t == Any[Tuple{typeof(int_float_or_string),Nothing}]
        end
        # the refinement of `y` is kept, although the alias of `x` passed as the first
        # argument holds the field type before the `isa` check
        let result = analyze_call(check_any_and_int, (AnyAndIntOrNothing,))
            r = only(get_reports(result))
            @test r isa NoMethodMatchReport &&
                r.t == Any[Tuple{typeof(takes_any_and_int),Any,Nothing}]
        end
        # known limitation: a call refines whether the field is defined only along with its
        # type, so the field is not known to be defined when its type is not refined
        let result = analyze_call(check_maybe_undef_box, (MaybeUndefBox,))
            @test_broken isempty(get_reports(result))
        end
    end
end

constprop_struct(s::Some{Symbol}, n::Int) = (s.value, n)
constprop_symbol(x::Symbol, n::Int) = (x, n)
function call_constprop_struct(s::Some{Symbol}, n::Int)
    s.value === :let || error()
    return constprop_struct(s, n)
end
function call_constprop_symbol(s::Some{Symbol}, n::Int)
    s.value === :let || error()
    return constprop_symbol(s.value, n)
end
constprop_kw(x::Int; mode::Symbol = :slow, n::Int = 0) = mode === :fast ? x + n : string(x)
call_constprop_kw(x::Int, n::Int) = constprop_kw(x; mode = :fast, n)
constprop_tuple(t::Tuple{Symbol,Int}, y::Int) = t[1] === :add ? t[2] + y : "skip"
call_constprop_tuple(x::Int, y::Int) = constprop_tuple((:add, x), y)
# not inlineable, so that the native heuristics decline to const-prop' it
function constprop_apply(f, x::Int)
    x < 0 && println("negative: ", x, " ", sqrt(abs(x)), " ", string(x; base = 16))
    return f(x)
end
function call_constprop_closure(x::Int, mode::Symbol, n::Int)
    mode === :double || return 0
    return constprop_apply(y -> mode === :double ? 2y + n : string(y), x)
end

# A constant argument forces const-prop' of the callee, and so do a named tuple of keyword
# arguments, a tuple and a closure that are partially constant, while a struct argument whose
# only refinement is a field narrowed by a branch does not: see `aggressive_const_prop_target`
@testset "arguments that force const-prop'" begin
    let result = analyze_call(call_constprop_struct, (Some{Symbol}, Int))
        @test JET.get_result(result) === Tuple{Symbol,Int}
    end
    let result = analyze_call(call_constprop_symbol, (Some{Symbol}, Int))
        typ = JET.get_result(result)
        @test typ isa Core.PartialStruct && first(typ.fields) === Core.Const(:let)
    end
    let result = analyze_call(call_constprop_kw, (Int, Int))
        @test JET.get_result(result) === Int
    end
    let result = analyze_call(call_constprop_tuple, (Int, Int))
        @test JET.get_result(result) === Int
    end
    let result = analyze_call(call_constprop_closure, (Int, Symbol, Int))
        @test JET.get_result(result) === Int
    end
end

function analyze_test_text(text::String; jetconfigs...)
    interp = JET.JETConcreteInterpreter(LSAnalyzer(; report_target_modules=nothing))
    result = JET.analyze_and_report_text!(interp, text; jetconfigs...)
    @test isnothing(result.res.toplevel_error_report)
    return get_reports(result)
end

@testset "FailingTestReport" begin
    let reports = analyze_test_text("""
            using Test
            @testset "false" begin
                s = string(42)
                @test s isa Int
            end
            @testset "non-boolean" begin
                v = [1, 2, 3]
                @test length(v)
            end
            """)
        @test length(reports) == 2
        r1, r2 = sort(reports; by = r -> r.vst[end].line)
        @test r1 isa FailingTestReport && r1.t === Bool
        @test sprint(JET.print_report_message, r1) ==
            "this test always fails since its expression evaluates to `false`"
        @test r2 isa FailingTestReport && r2.t === Int
        @test sprint(JET.print_report_message, r2) ==
            "this test always fails since its expression evaluates to non-boolean `$Int`"
    end

    # `@test_throws` whose expression always throws an unexpected exception
    let reports = analyze_test_text("""
            using Test
            @testset "unexpected exception" begin
                @test_throws ArgumentError parse(Int, 42)
            end
            """)
        r = only(reports)
        @test r isa FailingTestReport && r.t === MethodError && r.expected === ArgumentError
        @test sprint(JET.print_report_message, r) ==
            "this test always fails since its expression throws `MethodError`, not `ArgumentError`"
    end

    # the errors in the expressions of `@test_throws` are not reported, since they are
    # expected to throw
    let reports = analyze_test_text("""
            using Test
            @testset "expected exceptions" begin
                @test_throws MethodError parse(Int, 42)
                @test_throws UndefVarError undefined_in_test_throws
                @test_throws "no method" parse(Int, 42)
            end
            """)
        @test isempty(reports)
    end

    # tests that may pass are not reported
    let reports = analyze_test_text("""
            using Test
            @testset "may pass" begin
                x = rand((0, nothing))
                @test x isa Int
                @test x == 0
                @test true
            end
            """)
        @test isempty(reports)
    end

    # tests expected to fail are not reported
    let reports = analyze_test_text("""
            using Test
            @testset "broken" begin
                @test_broken false
                @test false broken=true
                @test_skip false
            end
            """)
        @test isempty(reports)
    end

    # a test in a function body may fail only for some specializations
    let reports = analyze_test_text("""
            using Test
            check_int(x) = @test x isa Int
            @testset "function body" begin
                check_int(1)
                check_int(nothing)
            end
            """)
        @test isempty(reports)
    end

    # the code after `@test ex` is analyzed assuming `ex` holds, and the code after a test
    # that always fails is not analyzed
    let reports = analyze_test_text("""
            using Test
            @testset "fail-fast" begin
                x = rand((0, nothing))
                @test x isa Int
                sin(x)
                @test x isa String
                sin("julia")
            end
            """)
        r = only(reports)
        @test r isa FailingTestReport && r.t === Bool
        @test r.vst[end].line == 6
    end

    # test sets that specify `failfast=false` are analyzed as declared
    let reports = analyze_test_text("""
            using Test
            @testset "not fail-fast" failfast=false begin
                x = rand((0, nothing))
                @test x isa String
                sin(x)
            end
            """)
        @test length(reports) == 2
        @test count(r -> r isa FailingTestReport, reports) == 1
        @test count(r -> r isa NoMethodMatchReport, reports) == 1
    end
end

module DeprecatedCallTarget
new_func(x) = x
partial_func(x::Int) = x
@deprecate partial_func(x::String) new_func(x)
kw_func(x::String) = x
@deprecate kw_func(x::Int; k = 1) new_func(x)
@deprecate all_func(x) new_func(x)
get_all_func() = all_func
get_catch_stack() = Base.catch_stack
default_func(x::String) = x
@deprecate default_func(x::Int, y = 1) new_func(x)
abstract type Shape end
struct Circle <: Shape end
struct Square <: Shape end
shape_func(::Circle) = 1
@deprecate shape_func(s::Square) new_func(s)
end

module DeprecatedCallExternal
import ..DeprecatedCallTarget
call_partial_func() = DeprecatedCallTarget.partial_func("x")
end

@testset "DeprecatedCallReport" begin
    get_deprecated_call_reports(args...; kwargs...) =
        filter(r -> r isa DeprecatedCallReport, get_reports(analyze_call(args...; kwargs...)))

    let reports = get_deprecated_call_reports() do
            DeprecatedCallTarget.partial_func("x")
        end
        r = only(reports)
        @test inference_error_report_severity(r) == JETLSCore.DiagnosticSeverity.Information
        @test sprint(JET.print_report_message, r) ==
            "`partial_func(x::String)` is deprecated, use `new_func(x)` instead."
    end
    let reports = get_deprecated_call_reports() do
            one(CartesianIndex(1, 2))
        end
        @test sprint(JET.print_report_message, only(reports)) ==
            "`one(i::CartesianIndex)` is deprecated, use `oneunit(i)` instead."
    end

    # methods with keyword arguments, called with and without them
    @test length(get_deprecated_call_reports(() -> DeprecatedCallTarget.kw_func(1))) == 1
    @test length(get_deprecated_call_reports(() -> DeprecatedCallTarget.kw_func(1; k = 2))) == 1

    # the method for the default argument calls the deprecated method, which is not reported
    # in that method again
    let reports = get_deprecated_call_reports(() -> DeprecatedCallTarget.default_func(1))
        r = only(reports)
        @test length(r.vst) == 1
        @test sprint(JET.print_report_message, r) ==
            "`default_func(x::Int, y = 1)` is deprecated, use `new_func(x)` instead."
    end
    @test length(get_deprecated_call_reports(() -> DeprecatedCallTarget.default_func(1, 2))) == 1

    # a call split over a union of argument types reaches the deprecated method whenever the
    # argument has the type that matches only that method
    let reports = get_deprecated_call_reports() do
            DeprecatedCallTarget.partial_func(rand((1, "x")))
        end
        @test sprint(JET.print_report_message, only(reports)) ==
            "`partial_func(x::String)` is deprecated, use `new_func(x)` instead."
    end
    @test length(get_deprecated_call_reports(() -> one(rand((CartesianIndex(1, 2), 1))))) == 1

    # calls that do not always reach deprecated methods
    @test isempty(get_deprecated_call_reports(() -> DeprecatedCallTarget.partial_func(1)))
    @test isempty(get_deprecated_call_reports(() -> DeprecatedCallTarget.kw_func("x")))
    @test isempty(get_deprecated_call_reports(() -> DeprecatedCallTarget.default_func("x")))
    @test isempty(get_deprecated_call_reports((DeprecatedCallTarget.Shape,)) do s
        DeprecatedCallTarget.shape_func(s)
    end)

    # lowering analysis reports `deprecation/method` for functions whose methods are all
    # deprecated where they are written as global names
    @test isempty(get_deprecated_call_reports(() -> DeprecatedCallTarget.all_func(1)))
    @test isempty(get_deprecated_call_reports(() -> DeprecatedCallTarget.all_func((1,)...)))
    @test isempty(get_deprecated_call_reports(() -> Base.catch_stack(; include_bt = false)))
    @test isempty(get_deprecated_call_reports() do
        invoke(DeprecatedCallTarget.all_func, Tuple{Any}, 1)
    end)
    # but not where they are called through variables
    let reports = get_deprecated_call_reports() do
            f = DeprecatedCallTarget.get_all_func()
            f(1)
        end
        @test sprint(JET.print_report_message, only(reports)) ==
            "`all_func(x)` is deprecated, use `new_func(x)` instead."
    end
    for f in (() -> DeprecatedCallTarget.get_all_func()((1,)...),
              () -> invoke(DeprecatedCallTarget.get_all_func(), Tuple{Any}, 1),
              () -> DeprecatedCallTarget.get_catch_stack()(; include_bt = false))
        @test length(get_deprecated_call_reports(f)) == 1
    end

    # `invoke` calls
    let reports = get_deprecated_call_reports() do
            invoke(one, Tuple{CartesianIndex}, CartesianIndex(1, 2))
        end
        @test sprint(JET.print_report_message, only(reports)) ==
            "`one(i::CartesianIndex)` is deprecated, use `oneunit(i)` instead."
    end
    @test length(get_deprecated_call_reports() do
        Base.@invoke DeprecatedCallTarget.partial_func("x"::String)
    end) == 1
    @test isempty(get_deprecated_call_reports() do
        Base.@invoke DeprecatedCallTarget.partial_func(1::Int)
    end)

    # calls in modules out of `report_target_modules`
    @test length(get_deprecated_call_reports(DeprecatedCallExternal.call_partial_func)) == 1
    @test isempty(get_deprecated_call_reports(DeprecatedCallExternal.call_partial_func;
        report_target_modules = (@__MODULE__,)))
end

@testset "report_target_modules" begin
    let result = analyze_call(; report_target_modules=()) do
            TestTargetModule.func()
        end
        @test isempty(get_reports(result))
    end

    # UndefVarErrorReport
    let result = analyze_call(call_testtarget_func;
            report_target_modules=(@__MODULE__,TestTargetModule,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefVarErrorReport && r.var == GlobalRef(TestTargetModule, :undefvar)
        @test primary_frame_signature(r) == "func()"
    end
    let result = analyze_call(read_testtarget_unexisting; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa UndefVarErrorReport && r.var == GlobalRef(TestTargetModule, :unexisting)
        @test primary_frame_signature(r) == "read_testtarget_unexisting()"
    end
    let result = analyze_call(; report_target_modules=(ExternalModule,)) do
            TestTargetModule.func()
        end
        @test isempty(get_reports(result))
    end

    # For `GlobalRef`s used directly at the source level (i.e. global binding access that is not `getglobal`),
    # only analyze those from modules directly specified in `report_target_modules`
    let result = analyze_call(; report_target_modules=(@__MODULE__,)) do
            TestTargetModule.func()
        end
        @test isempty(get_reports(result))
    end

    # FieldErrorReport
    let result = analyze_call(issue392; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa FieldErrorReport && r.field === :propert
        @test primary_frame_signature(r) == "issue392()"
    end
    let result = analyze_call(issue392; report_target_modules=(ExternalModule,))
        @test isempty(get_reports(result))
    end

    # BoundsErrorReport
    let result = analyze_call(unpack_pair; report_target_modules=(@__MODULE__,))
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa BoundsErrorReport && r.a === Pair{Any,Any} && r.i === 3
        @test primary_frame_signature(r) == "unpack_pair(pair::Pair{Any, Any})"
    end
    let result = analyze_call((Pair{Any,Any},); report_target_modules=(ExternalModule,)) do pair
            _, _, _ = pair
        end
        @test isempty(get_reports(result))
    end

    # NoMethodMatchReport
    let result = analyze_call(; report_target_modules=(@__MODULE__,)) do
            sin(1, 2)
        end
        reports = get_reports(result)
        @test length(reports) == 1
        r = only(reports)
        @test r isa NoMethodMatchReport
    end
    let result = analyze_call(; report_target_modules=(ExternalModule,)) do
            sin(1, 2)
        end
        @test isempty(get_reports(result))
    end
end

module ModuleTreeTarget
module Nested
nested_func() = undefvar
end
end

@testset "`ModuleTree` report targets" begin
    tree = ModuleTree(ModuleTreeTarget)
    @test ModuleTreeTarget ∈ tree
    @test ModuleTreeTarget.Nested ∈ tree
    @test @__MODULE__() ∉ tree
    @test Base ∉ tree

    let result = analyze_call(ModuleTreeTarget.Nested.nested_func; report_target_modules=tree)
        r = only(get_reports(result))
        @test r isa UndefVarErrorReport && r.var == GlobalRef(ModuleTreeTarget.Nested, :undefvar)
    end
    let result = analyze_call(ModuleTreeTarget.Nested.nested_func;
            report_target_modules=ModuleTree(ExternalModule))
        @test isempty(get_reports(result))
    end

    let cache_owner = CC.cache_owner(LSAnalyzer(; report_target_modules=tree))
        added = Core.eval(ModuleTreeTarget, :(module Added end))
        @test added ∈ tree
        @test CC.cache_owner(LSAnalyzer(; report_target_modules=tree)) === cache_owner
    end
end

module NativeBoundaryModule
    # these error on the callee frame, and are surfaced at their in-scope call site
    typeassert_error(x::Int) = x::String
    getfield_error(x::Pair{Int,Int}) = getfield(x, :nonexistent)
    # `precompile` puts these specializations into the native inference cache, which is
    # what makes the regression test below exercise the boundary's cache-hit path
    precompile(typeassert_error, (Int,))
    precompile(getfield_error, (Pair{Int,Int},))
    # returns `Union{Bool,Missing}` from the three-valued logic of `all`, since the result
    # of `positive` is inferred as `Any`
    positive(x::Int) = Base.inferencebarrier(x > 0)
    all_positive(xs::Vector{Int}) = all(positive, xs)
    precompile(all_positive, (Vector{Int},))
    # its cached result involves `Missing` only nested in a tuple
    cached_boxed_all_positive(xs::Vector{Int}) = (all_positive(xs),)
    precompile(cached_boxed_all_positive, (Vector{Int},))
    struct PositiveBox
        value::Any
        # Compute the value before `new` to retain its union as a PartialStruct field,
        # rather than merging separately inferred constructors for Bool and Missing.
        PositiveBox(xs::Vector{Int}) = new(all_positive(xs))
    end
    make_positive_box(xs::Vector{Int}) = PositiveBox(xs)
    precompile(make_positive_box, (Vector{Int},))
    unbox_all_positive(xs::Vector{Int}) = getfield(make_positive_box(xs), :value)
    # `flag(s, true)` is always `Bool`, which constant propagation infers only if the
    # `Union{Bool,Int,Missing}` result of `flag_value` is kept precise
    flag_value(s::String) = s == "yes" ? true : s == "missing" ? missing : 0
    Base.@constprop :aggressive function flag(s::String, enabled::Bool)
        enabled || return 0
        x = flag_value(s)
        x isa Int && return false
        return coalesce(x, false)
    end
    precompile(flag, (String, Bool))
    precompile(flag_value, (String,))
end
# Make it a root module, as the modules of dependencies are: the native results of the calls
# on the types of the modules rooted in `Main` are not reused.
@ccall jl_set_module_parent(NativeBoundaryModule::Any, NativeBoundaryModule::Any)::Cvoid

struct NativeBoundaryArg
    x::Int
end
precompile(isequal, (NativeBoundaryArg, NativeBoundaryArg))

call_boundary_typeassert(x::Int) = NativeBoundaryModule.typeassert_error(x)
call_boundary_getfield(pair::Pair{Int,Int}) = NativeBoundaryModule.getfield_error(pair)
call_boundary_all_positive(xs::Vector{Int}) = NativeBoundaryModule.all_positive(xs) ? 1 : 2
call_boundary_cached_boxed_all_positive(xs::Vector{Int}) =
    first(NativeBoundaryModule.cached_boxed_all_positive(xs)) ? 1 : 2
call_boundary_partialstruct_all_positive(xs::Vector{Int}) =
    NativeBoundaryModule.unbox_all_positive(xs) ? 1 : 2
call_boundary_flag(s::String) = NativeBoundaryModule.flag(s, true) ? 1 : 2
call_boundary_flag_value(s::String) = NativeBoundaryModule.flag_value(s) ? 1 : 2

@testset HierarchicalTestSet "reuse_native_inference" begin
    @testset "analysis cache separation" begin
        # reports are cached within `CodeInstance`s and the boundary suppresses those of
        # out-of-target callees, so the two settings must never share analysis results
        enabled = JETLSCore.LSAnalyzer(;
            report_target_modules=(@__MODULE__,), reuse_native_inference=true)
        disabled = JETLSCore.LSAnalyzer(;
            report_target_modules=(@__MODULE__,), reuse_native_inference=false)
        @test JET.AnalysisToken(enabled) !== JET.AnalysisToken(disabled)
    end

    @testset "out-of-target callee errors are still reported" begin
        # Serving an out-of-target callee from the native inference cache would silence
        # reports created on that callee frame, so definitely erroring callees
        # (`rt === Union{}`) must keep taking the analyzer path.
        for reuse_native_inference in (false, true)
            let result = analyze_call(call_boundary_typeassert, (Int,);
                    report_target_modules=(@__MODULE__,), reuse_native_inference)
                r = only(get_reports(result))
                @test r isa TypeAssertErrorReport
                @test r.expected === String && r.actual === Int
            end
            let result = analyze_call(call_boundary_getfield, (Pair{Int,Int},);
                    report_target_modules=(@__MODULE__,), reuse_native_inference)
                r = only(get_reports(result))
                @test r isa FieldErrorReport && r.field === :nonexistent
            end
        end
    end

    @testset "possibly `missing` results of out-of-target callees" begin
        # Cached results involving `Missing` are reanalyzed, so that `missing` from the
        # three-valued logic of Base is widened before it is wrapped, e.g. in a tuple.
        for reuse_native_inference in (false, true)
            for f in (call_boundary_all_positive, call_boundary_cached_boxed_all_positive,
                      call_boundary_partialstruct_all_positive)
                result = analyze_call(f, (Vector{Int},);
                    report_target_modules=(@__MODULE__,), reuse_native_inference)
                @test isempty(get_reports(result))
            end
            let result = analyze_call(call_boundary_flag, (String,);
                    report_target_modules=(@__MODULE__,), reuse_native_inference)
                @test isempty(get_reports(result))
            end
            let result = analyze_call(call_boundary_flag_value, (String,);
                    report_target_modules=(@__MODULE__,), reuse_native_inference)
                r = only(get_reports(result))
                @test r isa NonBooleanCondErrorReport && Missing in r.t
            end
        end
    end

    @testset "native results of calls on types rooted in `Main`" begin
        # Only script analysis, which includes that of package tests, refuses them.
        uri = filepath2uri(@__FILE__)
        pkgid = Base.PkgId(JETLSCore)
        atype = Tuple{typeof(isequal),NativeBoundaryArg,NativeBoundaryArg}
        method = Base._which(atype).method
        for (entry, reused) in (
                JETLSCore.ScriptAnalysisEntry(uri) => false,
                JETLSCore.PackageTestAnalysisEntry(@__DIR__, uri, pkgid) => false,
                JETLSCore.PackageSourceAnalysisEntry(@__DIR__, uri, pkgid) => true,
                JETLSCore.NewAnalysisEntry(pkgid) => true)
            analyzer = LSAnalyzer(entry;
                report_target_modules=(@__MODULE__,), reuse_native_inference=true)
            ci = Analyzer.native_boundary_codeinst(analyzer, method, atype, Core.svec())
            @test (ci !== nothing) == reused
        end
    end

    @testset "native results that read `JET.AbstractBindingState` placeholders" begin
        # The analysis of `map(label, (0, 0))` evaluates it concretely, whose native compilation
        # infers `map(label, ::Tuple{Int,Int})` as `Tuple{Nothing,Nothing}`. The call is at the
        # top level to be analyzed before `first_name`: definitions are analyzed in parallel.
        code = """
            const NAMES = readlines("names.txt")
            label(i::Int) = i == 0 ? nothing : NAMES[i]
            println(map(label, (0, 0)))
            function first_name(ids::NTuple{2,Int})
                ids[1] > 0 || return ""
                names = map(label, ids)
                return names[1]::String
            end
            """
        for reuse_native_inference in (false, true)
            context = Module(:NativeReuseScript)
            analyzer = LSAnalyzer(;
                report_target_modules=(context,), reuse_native_inference)
            result = JET.analyze_and_report_text!(JET.JETConcreteInterpreter(analyzer), code;
                context, virtualize=false, analyze_from_definitions=true, toplevel_logger=nothing)
            @test isnothing(result.res.toplevel_error_report)
            @test isempty(get_reports(result))
        end
    end
end

close(analysis_worker_jobs)
wait(analysis_worker_task)

end # module test_LSAnalyzer
