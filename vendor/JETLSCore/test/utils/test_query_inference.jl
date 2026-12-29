module test_query_inference

using Test
using JETLSCore
using JETLSCore: CC

const world = Base.get_world_counter()

@testset "infer_match!" begin
    # Concrete dispatch: `length(::String)` infers to `Int`.
    tt = Tuple{typeof(length), String}
    matches = Base._methods_by_ftype(tt, -1, world)
    @test matches isa Vector
    @test length(matches) == 1
    match = only(matches)

    result = JETLSCore.infer_match!(world, match)
    @test CC.widenconst(result.result) === Int
end

@testset "abstract_call_const" begin
    # Single concrete type → method dispatch matches the default
    # `propertynames`; inference's const-prop turns `fieldnames(typeof(x))`
    # into a `Core.Const` tuple.
    rt = JETLSCore.abstract_call_const(propertynames, Any[Regex], world)
    @test rt isa Core.Const
    @test rt.val isa Tuple{Vararg{Symbol}}
    @test :pattern in rt.val

    # `Core.Const` second arg flows through to `getproperty`'s body so the
    # specific field's type comes back, not just `Any`.
    rt = JETLSCore.abstract_call_const(getproperty, Any[Regex, Core.Const(:pattern)], world)
    @test rt !== nothing
    @test CC.widenconst(rt) === String

    # `Nothing` has no fields: inference of `getproperty(::Nothing, ::Symbol)`
    # widens to `Union{}` (the call would throw).
    rt = JETLSCore.abstract_call_const(getproperty, Any[Nothing, Core.Const(:anything)], world)
    @test rt !== nothing
    @test CC.widenconst(rt) === Union{}

    # `Union` argument: `_methods_by_ftype` returns the generic method via
    # subtyping, so the call still succeeds and returns a (widened) result.
    # Callers that need per-component precision should split the union
    # themselves before calling.
    rt = JETLSCore.abstract_call_const(propertynames, Any[Union{Regex, Nothing}], world)
    @test rt !== nothing
end

@testset "infer_match! with `JET.AbstractBindingState` placeholders" begin
    script_module = Module(:NativeInferenceScript)
    Core.eval(script_module, quote
        # script analysis leaves the value of `NAMES` as a placeholder
        const NAMES = $(JETLSCore.JET.AbstractBindingState(true, false, Vector{String}))
        label(i::Int) = NAMES[i]
        first_label(ids::Vector{Int}) = first(Iterators.map(label, ids))
    end)
    world = Base.get_world_counter()
    label = Core.eval(script_module, :label)
    first_label = Core.eval(script_module, :first_label)
    match = only(Base._methods_by_ftype(Tuple{typeof(first_label),Vector{Int}}, -1, world))
    result = JETLSCore.infer_match!(world, match)
    @test CC.widenconst(result.result) === String
    # the inference leaves no result for the native cache
    iterate_mi = CC.specialize_method(
        Base._which(Tuple{typeof(iterate),Base.Generator{Vector{Int},typeof(label)}}; world))
    @test JETLSCore.Analyzer.native_codeinst(iterate_mi, world) === nothing
end

function has_codeinst_owned_by(mi::Core.MethodInstance, @nospecialize(owner))
    isdefined(mi, :cache) || return false
    ci = mi.cache
    while true
        ci.owner === owner && return true
        isdefined(ci, :next) || return false
        ci = ci.next
    end
end

@testset "infer_match! with native inference results" begin
    script_module = Module(:NativeInferenceReuseScript)
    Core.eval(script_module, quote
        const NAMES = $(JETLSCore.JET.AbstractBindingState(true, false, Vector{String}))
        label(i::Int) = NAMES[i]
        last_label(ids::Vector{Int}) = first(Iterators.map(label, reverse(ids)))
    end)
    label = Core.eval(script_module, :label)
    last_label = Core.eval(script_module, :last_label)
    # native inference, e.g. of the macro expansion of a script, reads `NAMES` as a value
    @test precompile(iterate, (Base.Generator{Vector{Int},typeof(label)},))
    @test precompile(reverse, (Vector{Int},))
    world = Base.get_world_counter()
    match = only(Base._methods_by_ftype(Tuple{typeof(last_label),Vector{Int}}, -1, world))
    result = JETLSCore.infer_match!(world, match)
    @test CC.widenconst(result.result) === String
    # calls that do not involve the code of the script are served from the native cache
    reverse_mi = CC.specialize_method(Base._which(Tuple{typeof(reverse),Vector{Int}}; world))
    @test !has_codeinst_owned_by(reverse_mi, JETLSCore.TypeAnnotation.QueryInterpreterToken())
end

end # module test_query_inference
