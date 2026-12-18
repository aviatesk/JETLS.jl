# Helpers for one-shot inference queries of LSP features (method signature completion,
# property completion, ...). They infer with `QueryInterpreter`, defined in
# `analysis/TypeAnnotation.jl`, rather than `CC.NativeInterpreter`, which would cache wrong
# results of the code of script analysis for the native cache.

"""
    infer_match!(world::UInt, match::Core.MethodMatch) -> result::CC.InferenceResult

Specialize `match` to a `MethodInstance` and run uncached inference on it through
`QueryInterpreter` at `world`. When `CC.InferenceState` can't be constructed for it, returns
the unprocessed `result` (whose `result.result` will hold whatever default the
`InferenceResult` was created with).
"""
function infer_match!(world::UInt, match::Core.MethodMatch)
    interp = QueryInterpreter(world)
    result = CC.InferenceResult(CC.specialize_method(match))
    frame = CC.InferenceState(result, #=cache_mode=#:no, interp)
    frame === nothing && return result
    CC.typeinf(interp, frame)
    return result
end

"""
    abstract_call_const(f, argtypes::Vector{Any}, world::UInt) -> result | nothing

Abstract-call `f(argtypes...)` through `QueryInterpreter` at `world` and return the
inferred extended lattice element, with any wrapper of the callee's argument slots, like
`Core.InterMustAlias`, widened. `argtypes` may contain `Core.Const` entries;
method dispatch uses the widened types while inference sees the lattice values,
so const-prop fires through them.

Returns `nothing` when `_methods_by_ftype` doesn't find a unique matching method,
or when `InferenceState` can't be constructed for it.
"""
function abstract_call_const(@nospecialize(f), argtypes::Vector{Any}, world::UInt)
    widened = Any[CC.widenconst(a) for a in argtypes]
    tt = Tuple{Core.Typeof(f), widened...}
    matches = Base._methods_by_ftype(tt, -1, world)
    matches isa Vector || return nothing
    length(matches) == 1 || return nothing
    match = first(matches)::Core.MethodMatch
    interp = QueryInterpreter(world)
    mi = CC.specialize_method(match)
    result = CC.InferenceResult(mi)
    empty!(result.argtypes)
    push!(result.argtypes, Core.Const(f))
    append!(result.argtypes, argtypes)
    frame = CC.InferenceState(result, #=cache_mode=#:no, interp)
    frame === nothing && return result.result
    CC.typeinf(interp, frame)
    return CC.widenslotwrapper(result.result)
end
