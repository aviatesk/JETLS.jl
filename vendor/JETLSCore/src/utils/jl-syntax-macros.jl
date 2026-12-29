# Staging ground for common Base macros defined in the new style definitions.
# These are in addition to JuliaLowering.jl/src/syntax_macros.jl,
# and can be merged there when possible.

# TODO: @simd

"""
    mapchildren(f, ex, indices::UnitRange{Int})

Like `BS.mapchildren(f, ex)`, but applies `f` only to children at the
given `indices`, leaving other children unchanged.
"""
function mapchildren(f, ex::SyntaxTree, indices::UnitRange{<:Integer})
    i = Ref(0)
    BS.mapchildren(ex) do c
        i[] += 1
        i[] in indices ? f(c) : c
    end
end

# `@ast` copies the source tree's `SyntaxContext`. Use a `:tombstone` provenance
# anchor without a scope layer so generated syntax receives the macro-definition
# layer while retaining the original macrocall's source range.
function _macro_generated_source(ctx::BS.MacroContext)
    mc = ctx.macrocall::SyntaxTree
    sc = BS.SyntaxContext(nothing, nothing, BS.edition(mc), false)
    return SyntaxTree(:tombstone, nothing, nothing, BS.sourceref(mc), sc)
end

const macro_issue_contract = """
# Macro issue contract

When a stub detects a problem, *never throw* — produce a valid recovery expansion so
lowering of the enclosing top-level form (function body, let, etc.) keeps succeeding,
and surface the issue via the sink with the severity Base would assign. A throw would
abort that lowering and take every lowering-based analysis (undef-var, references,
[`TypeAnnotation`](@ref) for hover / inlay / signature-help, …) for the whole
enclosing form down with it.

| helper                        | when                                          |
|:------------------------------|:----------------------------------------------|
| [`push_macro_error!`](@ref)   | Base also rejects                             |
| [`push_macro_warning!`](@ref) | Base accepts silently or only emits `depwarn` |

Common recovery shapes:

- 0-arg / unrecoverable single arg → `nothing::value`
- variadic with potentially analyzable args → `[:block args...]` (with a trailing
  `nothing::value` if the original macro returned `nothing`)
- single-arg shape error → flow the arg through unchanged

The helpers feed [`MACRO_DIAGNOSTIC_SINK`](@ref); see its docstring for the
producer/consumer contract. By contrast, when `JL.MacroExpansionError` is thrown directly
(which JuliaLowering itself does on e.g. macro-not-found), `per_stmt_diagnostics!` falls
back to re-lowering the enclosing form with macrocalls stripped — a much coarser recovery
than the sink path.
"""

struct MacroDiagnostic
    node::SyntaxTree
    msg::String
    severity::DiagnosticSeverity.Ty
    code::String
end

"""
    MACRO_DIAGNOSTIC_SINK :: ScopedValue{Union{Nothing,Vector{MacroDiagnostic}}}

Side channel that lets macro stubs surface issues — and purely informational
notes like [`push_inactive_code!`](@ref) — as LSP diagnostics without aborting
expansion; the producer/consumer contract for [`push_macro_error!`](@ref)
and [`push_macro_warning!`](@ref).

Consumers bind this to a vector via `Base.ScopedValues.@with` around their lowering
call and drain it afterwards. Currently only `per_stmt_diagnostics!` does that; the
other lowering consumers (`get_inferrable_tree`, `cursor_bindings`,
`occurrence-analysis`, `document-symbol`) leave the sink unbound, so the push helpers
become no-ops and those consumers simply see the recovered expansion without emitting
diagnostics — which is exactly what makes `TypeAnnotation` etc. keep working across
recoverable macro errors.

Concurrency-safe by construction: `ScopedValue` binds per task and propagates to
child tasks, so the concurrent `per_stmt_diagnostics!` workers spawned under
workspace diagnostic each get their own sink without cross-talk or locking.

See also: [`push_macro_error!`](@ref), [`push_macro_warning!`](@ref)
"""
const MACRO_DIAGNOSTIC_SINK =
    Base.ScopedValues.ScopedValue{Union{Nothing,Vector{MacroDiagnostic}}}(nothing)

@noinline function push_macro_diagnostic!(
        node::SyntaxTree, msg::AbstractString, severity::DiagnosticSeverity.Ty,
        code::String = LOWERING_MACRO_EXPANSION_ERROR_CODE
    )
    sink = MACRO_DIAGNOSTIC_SINK[]
    sink === nothing && return
    push!(sink, MacroDiagnostic(node, String(msg), severity, code))
    return
end

"""
    push_macro_warning!(node::SyntaxTree, msg::AbstractString)

Push a `DiagnosticSeverity.Warning` entry anchored on `node` into
[`MACRO_DIAGNOSTIC_SINK`](@ref) (no-op if the sink is unbound).

$macro_issue_contract
"""
push_macro_warning!(node::SyntaxTree, msg::AbstractString) =
    push_macro_diagnostic!(node, msg, DiagnosticSeverity.Warning)

"""
    push_macro_error!(node::SyntaxTree, msg::AbstractString)

Push a `DiagnosticSeverity.Error` entry anchored on `node` into
[`MACRO_DIAGNOSTIC_SINK`](@ref) (no-op if the sink is unbound).

$macro_issue_contract
"""
push_macro_error!(node::SyntaxTree, msg::AbstractString) =
    push_macro_diagnostic!(node, msg, DiagnosticSeverity.Error)

"""
    push_inactive_code!(node::SyntaxTree, condval::Bool)

Report `node` — a branch dropped at macro expansion time, e.g. the not-taken
side of an `@static` conditional — as `control/inactive` at Hint severity
into [`MACRO_DIAGNOSTIC_SINK`](@ref) (no-op if the sink is unbound). The
consumer tags these `DiagnosticTag.Unnecessary` so clients render the region
grayed out. Unlike the issue helpers above this is purely informational: the
code is intentionally inactive in the current environment, not a problem.
`condval` is the value the governing condition evaluated to.
"""
push_inactive_code!(node::SyntaxTree, condval::Bool) =
    push_macro_diagnostic!(node,
        "Inactive `@static` branch (condition evaluated to `$condval`)",
        DiagnosticSeverity.Hint, CONTROL_INACTIVE_CODE)

# Macro bindings whose new-style implementations in this file and
# `JuliaLowering/src/syntax_macros.jl` preserve fine-grained source provenance during
# expansion. Unlike old-style macros — whose expansion collapses source positions to
# line granularity and is why `_remove_macrocalls` exists — these don't need to be
# rewritten to a `block` to keep accurate locations for scope resolution.
const NEW_STYLE_MACRO_BINDINGS = (
    # JuliaLowering/src/syntax_macros.jl
    Base => Symbol("@__FUNCTION__"),
    Base => Symbol("@ccall"),
    Base => Symbol("@cfunction"),
    Base => Symbol("@eval"),
    Base => Symbol("@generated"),
    Base => Symbol("@goto"),
    Base => Symbol("@inline"),
    Base => Symbol("@isdefined"),
    Base => Symbol("@label"),
    Base => Symbol("@locals"),
    Base => Symbol("@noinline"),
    Base => Symbol("@nospecialize"),
    Base.GC => Symbol("@preserve"),
    Base.Experimental => Symbol("@opaque"),
    # src/utils/jl-syntax-macros.jl, except the `@atomic` macros, `@cmd`, and `@lazy_str`
    # (see their stubs)
    Core => Symbol("@doc"),
    Base => Symbol("@allocated"),
    Base => Symbol("@allocations"),
    Base => Symbol("@assert"),
    Base => Symbol("@assume_effects"),
    Base => Symbol("@boundscheck"),
    Base => Symbol("@elapsed"),
    Base => Symbol("@evalpoly"),
    Base => Symbol("@inbounds"),
    Base => Symbol("@invoke"),
    Base => Symbol("@invokelatest"),
    Base => Symbol("@Kwargs"),
    Base => Symbol("@kwdef"),
    Base => Symbol("@lock"),
    Base => Symbol("@NamedTuple"),
    Base => Symbol("@propagate_inbounds"),
    Base => Symbol("@show"),
    Base => Symbol("@showtime"),
    Base => Symbol("@something"),
    Base => Symbol("@specialize"),
    Base => Symbol("@static"),
    Base => Symbol("@time"),
    Base => Symbol("@timed"),
    Base => Symbol("@timev"),
    Base.Threads => Symbol("@spawn"),
    Base.ScopedValues => Symbol("@with"),
    Base.CoreLogging => Symbol("@debug"),
    Base.CoreLogging => Symbol("@error"),
    Base.CoreLogging => Symbol("@info"),
    Base.CoreLogging => Symbol("@logmsg"),
    Base.CoreLogging => Symbol("@warn"),
    Test => Symbol("@inferred"),
    Test => Symbol("@test"),
    Test => Symbol("@test_broken"),
    Test => Symbol("@test_deprecated"),
    Test => Symbol("@test_logs"),
    Test => Symbol("@test_nowarn"),
    Test => Symbol("@test_skip"),
    Test => Symbol("@test_throws"),
    Test => Symbol("@test_warn"),
    Test => Symbol("@testset"),
)

function Base.var"@specialize"(__context__::BS.MacroContext)
    JL.@ast(__context__,
            __context__.macrocall,
            [:meta "specialize"::identifier])
end

function Base.var"@specialize"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, __context__.macrocall, ex)
end

function Base.var"@specialize"(
        __context__::BS.MacroContext,
        ex1::SyntaxTree, ex2::SyntaxTree, exs::SyntaxTree...
    )
    JL.@ast(__context__, __context__.macrocall, [:block ex1 ex2 exs...])
end

# Recovery for a wrong number of arguments, which Base rejects
function _macro_arity_error(
        __context__::BS.MacroContext, args::Tuple{Vararg{SyntaxTree}}, msg::String
    )
    mc = __context__.macrocall
    push_macro_error!(mc, msg)
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    new_args = SyntaxList()
    for arg in args
        push_macrocall_argument!(new_args, arg)
    end
    return JL.@ast(__context__, mc, [:block new_args...])
end

# `Base.@propagate_inbounds` decorates a function definition, and `@inbounds` a code block,
# with codegen hints. The standard expansions inject `Expr(:meta, …)` or `Expr(:inbounds, …)`
# markers around the wrapped expression; that produces synthetic nodes whose byte ranges
# don't anchor in the source, breaking surface lookups (inlay hints, hover, …) on the
# wrapped code. For static analysis the markers have no semantic effect, so we drop them
# and let the wrapped expression flow through with its own provenance intact.
function Base.var"@propagate_inbounds"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, ex, ex)
end

Base.var"@propagate_inbounds"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@propagate_inbounds` expects exactly one argument")

function Base.var"@inbounds"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, ex, ex)
end

Base.var"@inbounds"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@inbounds` expects exactly one argument")

function Base.var"@boundscheck"(__context__::BS.MacroContext, blk::SyntaxTree)
    JL.@ast(__context__, __context__.macrocall, [:if [:boundscheck] blk])
end

Base.var"@boundscheck"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@boundscheck` expects exactly one argument")

# `@time`, `@timev`, and `@showtime` return the value of the expression, which they evaluate
# without introducing a scope, so the timing is dropped. The message is evaluated in the
# same order as Base, which decides whether a name that one of them assigns is defined in
# the other: after the expression until Julia 1.14.0-beta2, and before it since then
# (JuliaLang/julia#64980).
function Base.var"@time"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, ex, ex)
end

Base.var"@time"(__context__::BS.MacroContext, msg::SyntaxTree, ex::SyntaxTree) =
    _timed_with_message(__context__, msg, ex)

Base.var"@time"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@time` expects one or two arguments: `[msg] ex`")

function Base.var"@timev"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, ex, ex)
end

Base.var"@timev"(__context__::BS.MacroContext, msg::SyntaxTree, ex::SyntaxTree) =
    _timed_with_message(__context__, msg, ex)

Base.var"@timev"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@timev` expects one or two arguments: `[msg] ex`")

function _timed_with_message(__context__::BS.MacroContext, msg::SyntaxTree, ex::SyntaxTree)
    if VERSION ≥ v"1.14.0-beta2"
        return JL.@ast(__context__, _macro_generated_source(__context__), [:block msg ex])
    end
    JL.@ast(__context__, _macro_generated_source(__context__), [:block
        [:local [:(=) "val"::identifier ex]]
        msg
        "val"::identifier])
end

function Base.var"@showtime"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, ex, ex)
end

Base.var"@showtime"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@showtime` expects exactly one argument")

# `@elapsed`, `@allocated`, `@allocations`, and `@timed` evaluate the expression in the same
# way but return measurements of it. The stubs return the measurements of `nothing` by
# Base's macros instead, which have the same types on any Julia version.
_elapsed_of_nothing() = Base.@elapsed nothing
_allocated_of_nothing() = Base.@allocated nothing
_allocations_of_nothing() = Base.@allocations nothing
_timed_of(value) = (; Base.@timed(nothing)..., value)

function Base.var"@elapsed"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, __context__.macrocall,
        [:block ex [:call _elapsed_of_nothing::value]])
end

Base.var"@elapsed"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@elapsed` expects exactly one argument")

function Base.var"@allocated"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, __context__.macrocall,
        [:block ex [:call _allocated_of_nothing::value]])
end

Base.var"@allocated"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@allocated` expects exactly one argument")

function Base.var"@allocations"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, __context__.macrocall,
        [:block ex [:call _allocations_of_nothing::value]])
end

Base.var"@allocations"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@allocations` expects exactly one argument")

function Base.var"@timed"(__context__::BS.MacroContext, ex::SyntaxTree)
    JL.@ast(__context__, __context__.macrocall, [:call _timed_of::value [:block ex]])
end

Base.var"@timed"(__context__::BS.MacroContext, args::SyntaxTree...) =
    _macro_arity_error(__context__, args, "`@timed` expects exactly one argument")

function Base.var"@evalpoly"(__context__::BS.MacroContext, z::SyntaxTree, p::SyntaxTree...)
    JL.@ast(__context__, _macro_generated_source(__context__),
        [:call [:top "evalpoly"::identifier] z [:tuple p...]])
end

Base.var"@evalpoly"(__context__::BS.MacroContext) =
    _macro_arity_error(__context__, (), "`@evalpoly` expects at least one argument: `z, c...`")

# Keep the lock expression in the enclosing scope, but wrap only the protected
# body in a local scope to mirror the `try` scope introduced by Base's macro.
function Base.var"@lock"(
        __context__::BS.MacroContext, lock::SyntaxTree, body::SyntaxTree
    )
    return JL.@ast(__context__, __context__.macrocall,
        [:block
            lock
            [:let
                [:block]
                [:block body]]])
end

function Base.var"@lock"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@lock` expects exactly two arguments: `lock body`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

# New-style implementation of `Base.ScopedValues.@with`, mirroring Base's `tryfinally` that
# runs the body in the dynamic scope
# `Scope(Core.current_scope()::Union{Nothing,Scope}, pairs...)`. Unlike a `try` block, it
# introduces no local scope, so bindings assigned in the body remain visible after it.
function Base.ScopedValues.var"@with"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@with` expects at least one argument")
    return JL.@ast(__context__, mc, nothing::value)
end

function Base.ScopedValues.var"@with"(__context__::BS.MacroContext, exs::SyntaxTree...)
    pairs = exs[1:end-1]
    src = _macro_generated_source(__context__)
    return JL.@ast(__context__, src, [:tryfinally
        exs[end]
        nothing::value
        [:call
            [:. [:top "ScopedValues"::identifier] [:inert "Scope"::identifier]]
            [:(::)
                [:call [:core "current_scope"::identifier]]
                [:curly [:core "Union"::identifier]
                    [:core "Nothing"::identifier]
                    [:. [:top "ScopedValues"::identifier] [:inert "Scope"::identifier]]]]
            pairs...]])
end

# Stub new-style implementation of `Threads.@spawn`. The real macro wraps the
# expression in a `Task` and schedules it on a thread pool, but for LSP
# analysis we only care that identifiers in the user-written body keep
# accurate provenance, so the threading constructs are dropped: the stub
# evaluates the expression in place and passes its value to
# `_unscheduled_task`, which returns a `Task` that is never scheduled but would
# return that value. The result thus has the type of that of the real macro,
# including the `Core.PartialTask` with which inference on Julia 1.14 and later
# gives `fetch(t)` the type of the body.
#
# `$x` interpolations in the body would normally copy the value of `x` into
# the constructed closure; for scope resolution this is equivalent to a plain
# reference to `x` in the enclosing scope, so we strip the `:$` wrappers
# (`unwrap_interpolations`) from the body. Without this, a `$` surviving
# outside of a quote context would fail later lowering passes.
#
# The optional threadpool argument is preserved as a sibling in a `block` so
# it shows up in find-references etc. when written as a variable; literal
# `:default`/`:interactive`/`:samepool` symbols remain inert under a
# `:quote` and don't pollute scope analysis.
#
# Error reporting mirrors `Base.Threads.@spawn`: an unsupported threadpool and
# the wrong number of arguments both `throw` so that JETLS surfaces them as
# `lowering/macro-expansion-error` diagnostics. The real macro defers the type
# check on the threadpool to runtime (`_spawn_set_thrpool(::Task, ::Symbol)`),
# but we are stricter at expansion time and only accept what we can statically
# tell will (or might at runtime) be one of the allowed pool symbols:
#
# - `:default`, `:interactive`, `:samepool` literals
# - a bare identifier (e.g. `def = :default; Threads.@spawn def body`)
#
# Anything else (other literals, function calls, qualified access, ...) is
# rejected so the user gets immediate LSP feedback.
const _SPAWN_THREADPOOLS = ("interactive", "default", "samepool")

_unscheduled_task(x) = Task(Returns(x))

function Base.Threads.var"@spawn"(__context__::BS.MacroContext, ex::SyntaxTree)
    return JL.@ast(__context__, __context__.macrocall,
        [:call _unscheduled_task::value [:block unwrap_interpolations(ex)]])
end

function Base.Threads.var"@spawn"(
        __context__::BS.MacroContext, threadpool::SyntaxTree, ex::SyntaxTree
    )
    _validate_spawn_threadpool(threadpool)
    return JL.@ast(__context__, __context__.macrocall,
        [:block threadpool [:call _unscheduled_task::value [:block unwrap_interpolations(ex)]]])
end

function _validate_spawn_threadpool(threadpool::SyntaxTree)
    k = JS.head(threadpool)
    if k === :identifier
        return # variable reference — assumed to evaluate to a Symbol at runtime
    elseif k === :inert && JS.numchildren(threadpool) >= 1
        # Literal symbol form (`:foo` parses as `:inert` containing
        # `:identifier`, the EST analog of `QuoteNode(:foo)`).
        inner = threadpool[1]
        if JS.head(inner) === :identifier
            name = name_val(inner)
            name in _SPAWN_THREADPOOLS && return
            # Base defers the threadpool check to runtime; flag it statically as an
            # error but keep expanding so the body (and threadpool identifier, if any)
            # still reaches scope analysis.
            push_macro_error!(threadpool, "unsupported threadpool in `@spawn`: `:$name`")
            return
        end
    end
    push_macro_error!(threadpool,
        "threadpool argument in `@spawn` must be `:default`, `:interactive`, `:samepool`, or a bare variable")
    nothing
end

function Base.Threads.var"@spawn"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "wrong number of arguments in `@spawn`")
    # Recovery: flow whatever the user wrote through scope analysis. 0-arg →
    # `nothing`, ≥3-arg → a block of every arg so identifiers inside stay visible.
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args... nothing::value])
end

# New-style implementation of `Base.@something`. The macro is sometimes called with arguments
# that themselves contain control flow (e.g. `@something(x, return default)`, `@something(x, @goto fallback)`).
# Mirroring Base's nested `let val_i = arg_i; if !isnothing(val_i) something(val_i) else <next> end end`
# chain as a new-style macro lets JuliaLowering model that control flow accurately in the
# CFG, so LSP analyses (`control/unreachable`, `binding/undef/local`, ...)
# account for which paths each arg's body actually executes on.  The fresh `val_i` names
# live in the macro's scope layer so they cannot clash with user code.
function Base.var"@something"(__context__::BS.MacroContext, args::SyntaxTree...)
    src = _macro_generated_source(__context__)
    expr = JL.@ast(__context__, src,
        [:call
            [:top "something"::identifier]
            nothing::value])
    for i in length(args):-1:1
        arg = args[i]
        val_name = "val_$i"
        expr = JL.@ast(__context__, src, [:let
            [:block
                [:(=) val_name::identifier arg]]
            [:block
                [:if
                    [:call
                        [:top "isnothing"::identifier]
                        val_name::identifier]
                    expr
                    [:call
                        [:top "something"::identifier]
                        val_name::identifier]]]])
    end
    return expr
end

# A cmd literal and a `lazy"..."` string are parsed to calls of `Core.@cmd` and
# `Base.@lazy_str` with their `$` interpolations left unparsed in a string. Base's macros
# parse them out of it, which leaves them with line-level provenance only, so the
# new-style implementations below parse them with JuliaSyntax instead and give them their
# source ranges.
#
# Neither macro is listed in `NEW_STYLE_MACRO_BINDINGS`, so that `remove_macrocalls` still
# replaces these literals (see `strip_interpolated_literal`) and the explicit calls of
# the macros, whose strings are escaped differently and whose interpolations can only be
# attributed to them as a whole.
struct InterpolatedLiteral
    text::SyntaxTree
    value::String
    # The byte of the source file that each byte index of `value`, and the index past its
    # end, was unescaped from, or `nothing` for a literal that isn't located that precisely
    source_map::Union{Nothing,Vector{Int}}
    is_cmd::Bool
    # The context of the literal, which its interpolations are copied into
    context::BS.SyntaxContext
end

function InterpolatedLiteral(text::SyntaxTree, is_cmd::Bool, context::BS.SyntaxContext)
    value = text.value::String
    return InterpolatedLiteral(text, value, _literal_source_map(text, value, is_cmd), is_cmd, context)
end

# The module and the world age that `remove_macrocalls` resolves macros in
struct MacroResolver
    context_module::Union{Nothing,Module}
    world::UInt
end

# New-style implementation of `Base.@lazy_str`, where every `$` interpolates
function Base.var"@lazy_str"(__context__::BS.MacroContext, text::SyntaxTree)
    return _lazy_str_expand(__context__, text, false)
end

# The flag of `lazy"..."c`, which Julia 1.14 added
const _LAZY_STR_ACCEPTS_FLAGS = hasmethod(Base.var"@lazy_str", Tuple{LineNumberNode,Module,Any,Any})

@static if _LAZY_STR_ACCEPTS_FLAGS
function Base.var"@lazy_str"(__context__::BS.MacroContext, text::SyntaxTree, flag::SyntaxTree)
    compact = JS.head(flag) === :value && flag.value === "c"
    compact || push_macro_error!(flag, "`@lazy_str`: unknown lazy-string flag")
    return _lazy_str_expand(__context__, text, compact)
end
end

function _lazy_str_expand(ctx::BS.MacroContext, text::SyntaxTree, compact::Bool)
    mc = ctx.macrocall
    if !(JS.head(text) === :value && text.value isa String)
        push_macro_error!(text, "`@lazy_str` expects a string literal")
        return JL.@ast(ctx, mc, text)
    end
    lit = InterpolatedLiteral(text, false, mc.context)
    interps, errmsg = _interpolations(lit, nothing)
    errmsg === nothing || push_macro_error!(text, "`@lazy_str`: $errmsg")
    parts = SyntaxList()
    lastidx = firstindex(lit.value)
    for (range, ex) in interps
        _lazy_str_push_literal!(parts, lit, lastidx, first(range) - 2)
        push!(parts, ex)
        lastidx = last(range) + 1
    end
    _lazy_str_push_literal!(parts, lit, lastidx, ncodeunits(lit.value))
    src = _macro_generated_source(ctx)
    compact || return JL.@ast(ctx, src, [:call [:top "LazyString"::identifier] parts...])
    return JL.@ast(ctx, src, [:call
        [:top "LazyString"::identifier]
        [:parameters [:kw "compact"::identifier true::value]]
        parts...])
end

function Base.var"@lazy_str"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, _LAZY_STR_ACCEPTS_FLAGS ?
        "`@lazy_str` expects one or two arguments: `text [flag]`" :
        "`@lazy_str` expects exactly one string argument")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

function _lazy_str_push_literal!(
        parts::SyntaxList, lit::InterpolatedLiteral, startidx::Int, stopbyte::Int
    )
    startidx <= stopbyte || return parts
    (; text, value) = lit
    part = value[startidx:thisind(value, stopbyte)]
    srcref = _literal_source(lit, startidx, stopbyte)
    return push!(parts, SyntaxTree(:value, nothing, part, srcref, text.context))
end

function _lazy_str_interpolations(lit::InterpolatedLiteral, strip::Union{Nothing,MacroResolver})
    (; value) = lit
    interps = Pair{UnitRange{Int},SyntaxTree}[]
    idx = firstindex(value)
    while true
        dollar = @something findnext('$', value, idx) break
        dollar < ncodeunits(value) || return interps, "invalid interpolation"
        afteridx = _parse_interpolation!(interps, lit, strip, dollar + 1)
        afteridx isa String && return interps, afteridx
        idx = afteridx
    end
    return interps, nothing
end

# New-style implementation of `Core.@cmd`. The command syntax around the interpolations
# depends on the Julia version (e.g. pipelines and redirections), so it is left to Base's
# `shell_parse`: the command is parsed with a placeholder in place of each interpolation,
# and the placeholders in the result are then replaced with the interpolations.
function Core.var"@cmd"(__context__::BS.MacroContext, text::SyntaxTree)
    mc = __context__.macrocall
    if !(JS.head(text) === :value && text.value isa String)
        push_macro_error!(text, "`@cmd` expects a string literal")
        return JL.@ast(__context__, mc, text)
    end
    lit = InterpolatedLiteral(text, true, mc.context)
    interps, errmsg = _interpolations(lit, nothing)
    parsed = if errmsg === nothing
        _cmd_parse(lit, interps)
    else
        push_macro_error!(text, "`@cmd`: $errmsg")
        nothing
    end
    src = _macro_generated_source(__context__)
    if parsed === nothing
        # Recovery: keep the interpolations analyzed, and the result a `Cmd`.
        exs = _interpolation_tuples(interps)
        return JL.@ast(__context__, src, [:block
            exs...
            [:call [:top "cmd_gen"::identifier] [:tuple [:tuple]]]])
    end
    cmd = _cmd_fill_interpolations(JL.expr_to_est(parsed, src), interps)
    # `shell_parse` returns either the arguments of `cmd_gen` or a complete pipeline.
    parsed.head === :tuple || return cmd
    return JL.@ast(__context__, src, [:call [:top "cmd_gen"::identifier] cmd])
end

function Core.var"@cmd"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@cmd` expects exactly one string argument")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

# Replace `st0` with a `block` of its interpolations if it is a cmd literal or a
# `lazy"..."` string, or return `st0` itself if it has no interpolation, and `nothing` if
# it isn't such a literal. The literals nested in the interpolations are replaced as well,
# since one written with escaped delimiters or across dedented lines can't be located
# from its own source text.
function strip_interpolated_literal(
        context_module::Union{Nothing,Module}, world::UInt, st0::SyntaxTree
    )
    resolver = MacroResolver(context_module, world)
    is_cmd = @something _interpolated_literal_kind(resolver, st0) return nothing
    text = st0[2]
    '$' in text.value::String || return st0
    lit = InterpolatedLiteral(text, is_cmd, st0.context)
    return @something _strip_literal(st0, lit, resolver) st0
end

# Whether `st0` is a cmd literal (`true`) or a `lazy"..."` string (`false`), or `nothing`
# if it is neither
function _interpolated_literal_kind(resolver::MacroResolver, st0::SyntaxTree)
    (JS.head(st0) === :macrocall && JS.numchildren(st0) ≥ 2) || return nothing
    text = st0[2]
    (JS.head(text) === :value && text.value isa String) || return nothing
    is_cmd0(st0) && return true
    (; context_module, world) = resolver
    # The name of an explicit `@lazy_str "..."` call is written with `@`
    (context_module === nothing || '@' in JS.sourcetext(st0[1])) && return nothing
    return is_macrocall_binding0(context_module, world, st0, Base, Symbol("@lazy_str")) ?
        false : nothing
end

function _strip_literal(st0::SyntaxTree, lit::InterpolatedLiteral, resolver::MacroResolver)
    interps, _ = _interpolations(lit, resolver)
    isempty(interps) && return nothing
    exs = _interpolation_tuples(interps)
    return JL.@ast(_, st0, [:block exs...])
end

# Each interpolation is evaluated in a tuple or as an argument, e.g. `xs...` may be
# interpolated
function _interpolation_tuples(interps::Vector{Pair{UnitRange{Int},SyntaxTree}})
    exs = SyntaxList()
    for (_, ex) in interps
        push!(exs, JL.@ast(_, ex, [:tuple ex]))
    end
    return exs
end

function _literal_source_map(text::SyntaxTree, value::String, is_cmd::Bool)
    is_synthesized_value(text) && return nothing
    source_map = @something _raw_source_map(value, String(JS.sourcetext(text)), is_cmd) return nothing
    source_map .+= JS.first_byte(text) - 1
    return source_map
end

# Compose the source map of the literal with the string `nested`, parsed from the value of
# `lit`, with that of `lit`
function _nested_source_map(nested::SyntaxTree, lit::InterpolatedLiteral, is_cmd::Bool)
    (; value, source_map) = lit
    source_map === nothing && return nothing
    firstidx = JS.first_byte(nested)
    raw = value[firstidx:JS.last_byte(nested)]
    nested_map = @something _raw_source_map(nested.value::String, raw, is_cmd) return nothing
    for i in eachindex(nested_map)
        nested_map[i] = source_map[firstidx - 1 + nested_map[i]]
    end
    return nested_map
end

# The source map of a literal in terms of the indices of its source text `raw`, which is
# parsed again for the chunks that dedenting leaves of it. They are unescaped here as
# `JS.unescape_raw_string` does. Return `nothing` if `raw` isn't such a literal or doesn't
# unescape to `value`, e.g. for a nested literal with dedented lines.
function _raw_source_map(value::String, raw::String, is_cmd::Bool)
    delim = is_cmd ? '`' : '"'
    startswith(raw, delim) || return nothing
    # A string is only unescaped as this where it is the argument of a string macro
    prefix = is_cmd ? "" : "x"
    stream = JS.ParseStream(prefix * raw; version=PARSE_VERSION)
    JS.parse!(stream; rule=:statement)
    kind = is_cmd ? JS.K"CmdString" : JS.K"String"
    offset = ncodeunits(prefix)
    source_map = Int[]
    afteridx = firstindex(raw)
    for tc in TokenCursor(stream)
        (JS.kind(tc) === kind && !JS.is_trivia(this(tc))) || continue
        startidx, stopidx = JS.first_byte(tc) - offset, JS.last_byte(tc) - offset
        _unescape_chunk!(source_map, value, raw, startidx, stopidx, UInt8(delim)) || return nothing
        afteridx = stopidx + 1
    end
    length(source_map) == ncodeunits(value) || return nothing
    push!(source_map, afteridx)
    return source_map
end

function _unescape_chunk!(
        source_map::Vector{Int}, value::String, raw::String, i::Int, stopidx::Int, delim::UInt8
    )
    buf = codeunits(raw)
    while i <= stopidx
        c = buf[i]
        if c != UInt8('\\')
            rawidx = i
            if c == UInt8('\r')
                i < stopidx && buf[i+1] == UInt8('\n') && (i += 1)
                c = UInt8('\n')
            end
            _push_source!(source_map, value, c, rawidx) || return false
            i += 1
            continue
        end
        j = i
        while j <= stopidx && buf[j] == UInt8('\\')
            j += 1
        end
        nbackslash = j - i
        # Backslashes before a delimiter or the end of the chunk are themselves escaped
        escaped = j > stopidx || buf[j] == delim
        for k = 0:(escaped ? nbackslash ÷ 2 : nbackslash)-1
            _push_source!(source_map, value, UInt8('\\'), escaped ? i + 2k : i + k) || return false
        end
        if j <= stopidx
            # An escaped delimiter begins at its backslash
            rawidx = escaped && isodd(nbackslash) ? j - 1 : j
            _push_source!(source_map, value, buf[j], rawidx) || return false
            j += 1
        end
        i = j
    end
    return true
end

function _push_source!(source_map::Vector{Int}, value::String, byte::UInt8, rawidx::Int)
    idx = length(source_map) + 1
    (idx <= ncodeunits(value) && codeunit(value, idx) == byte) || return false
    push!(source_map, rawidx)
    return true
end

# The source of `lit.value[startidx:stopbyte]`, or else that of `lit` as a whole
function _literal_source(lit::InterpolatedLiteral, startidx::Int, stopbyte::Int)
    (; text, value, source_map) = lit
    source_map === nothing && return text
    src = BS.sourceref(text)
    src isa BS.SourceRef || return text
    afteridx = nextind(value, thisind(value, stopbyte))
    return BS.SourceRef(src.code, UInt32(source_map[startidx]), UInt32(source_map[afteridx] - 1))
end

# The interpolations of `lit`, each with the range of its value that it is parsed from, and
# the error that parsing them stopped with, if any. With `strip`, the literals in them are
# also replaced with their interpolations, as by `strip_interpolated_literal`.
_interpolations(lit::InterpolatedLiteral, strip::Union{Nothing,MacroResolver}) =
    lit.is_cmd ? _cmd_interpolations(lit, strip) : _lazy_str_interpolations(lit, strip)

# Parse the interpolation at `idx` of the value of `lit` into `interps`, and return the
# index after it, or else the error
function _parse_interpolation!(
        interps::Vector{Pair{UnitRange{Int},SyntaxTree}}, lit::InterpolatedLiteral,
        strip::Union{Nothing,MacroResolver}, idx::Int
    )
    node, afteridx = try
        JS.parseatom(SyntaxTree, lit.value, idx; version=PARSE_VERSION, ignore_errors=false)
    catch err
        msg = err isa JS.ParseError && !isempty(err.diagnostics) ?
            first(err.diagnostics).message :
            first(split(sprint(locked_showerror, err), '\n'))
        return "failed to parse interpolation: $msg"
    end
    push!(interps, idx:afteridx-1 => _copy_with_source(node, lit, strip))
    return afteridx
end

# This tracks the quoting and escaping of `shell_parse` only as far as they decide whether
# a `$` interpolates
function _cmd_interpolations(lit::InterpolatedLiteral, strip::Union{Nothing,MacroResolver})
    (; value) = lit
    interps = Pair{UnitRange{Int},SyntaxTree}[]
    in_single_quotes = in_double_quotes = false
    idx = firstindex(value)
    stopidx = lastindex(value)
    while idx <= stopidx
        c = value[idx]
        nextidx = nextind(value, idx)
        if !in_single_quotes && c == '$'
            # `shell_parse` rejects these, so leave them to it
            (nextidx > stopidx || isspace(value[nextidx])) && break
            if startswith(SubString(value, nextidx), "var\"")
                # `shell_parse` takes this as the name `var` followed by a quoted string
                srcref = _literal_source(lit, nextidx, nextidx + 2)
                var = SyntaxTree(:identifier, nothing, "var", srcref, lit.context)
                push!(interps, nextidx:nextidx+2 => var)
                idx = nextidx + 3
            else
                afteridx = _parse_interpolation!(interps, lit, strip, nextidx)
                afteridx isa String && return interps, afteridx
                idx = afteridx
            end
            continue
        elseif !in_double_quotes && c == '\''
            in_single_quotes = !in_single_quotes
        elseif !in_single_quotes && c == '"'
            in_double_quotes = !in_double_quotes
        elseif !in_single_quotes && c == '\\' && nextidx <= stopidx
            if !in_double_quotes || value[nextidx] in ('"', '$', '\\')
                nextidx = nextind(value, nextidx)
            end
        end
        idx = nextidx
    end
    return interps, nothing
end

# Copy `node`, parsed from the value of `lit`, along with its source, into the context of
# `lit`. See `_interpolations` for `strip`.
function _copy_with_source(
        node::SyntaxTree, lit::InterpolatedLiteral, strip::Union{Nothing,MacroResolver}
    )
    srcref = _literal_source(lit, JS.first_byte(node), JS.last_byte(node))
    (; context) = lit
    if JS.is_leaf(node)
        # `adopt_scope` would keep the `unexpanded` of the scope-less parse context
        return BS.@mknode(node; source=srcref, context)
    end
    children = SyntaxList()
    for child in JS.children(node)
        push!(children, _copy_with_source(child, lit, strip))
    end
    copied = BS.@mknode(node; source=srcref, children, context)
    strip === nothing && return copied
    is_cmd = @something _interpolated_literal_kind(strip, node) return copied
    nested = node[2]
    nested_value = nested.value::String
    '$' in nested_value || return copied
    nested_map = _nested_source_map(nested, lit, is_cmd)
    nested_lit = InterpolatedLiteral(copied[2], nested_value, nested_map, is_cmd, context)
    return @something _strip_literal(copied, nested_lit, strip) copied
end

_cmd_placeholder(i::Int) = "__cmd_interpolation_$(i)__"

function _cmd_parse(lit::InterpolatedLiteral, interps::Vector{Pair{UnitRange{Int},SyntaxTree}})
    (; text, value) = lit
    io = IOBuffer()
    lastidx = firstindex(value)
    for (i, (range, _)) in enumerate(interps)
        # Parenthesized so that the placeholder ends where the interpolation does
        write(io, SubString(value, lastidx, first(range) - 1), '(', _cmd_placeholder(i), ')')
        lastidx = last(range) + 1
    end
    write(io, SubString(value, lastidx))
    template = String(take!(io))
    return try
        first(Base.shell_parse(template; special = Base.shell_special))::Expr
    catch err
        msg = replace(sprint(locked_showerror, err), "`$template`" => "`$value`")
        push_macro_error!(text, "`@cmd`: $msg")
        nothing
    end
end

function _cmd_fill_interpolations(
        st::SyntaxTree, interps::Vector{Pair{UnitRange{Int},SyntaxTree}}
    )
    JS.is_leaf(st) && return st
    return BS.mapchildren(st) do c
        JS.head(c) === :identifier || return _cmd_fill_interpolations(c, interps)
        name = name_val(c)
        for (i, (_, ex)) in enumerate(interps)
            _cmd_placeholder(i) == name && return ex
        end
        return c
    end
end

# Stub for `Base.@assert`. Mirrors the real expansion
# `cond ? nothing : throw(AssertionError(msg))` so that downstream control-flow analyses
# (`binding/undef/local`, `control/unreachable`, ...) correctly model the
# assertion as a guard: code following `@assert cond` may assume `cond` was true, and any
# unreachable branch (e.g. `@assert false; ...`) is recognized.
#
# When no user message is supplied, the source text of the condition is spliced in as
# a static string placeholder, matching Base's `string(ex)` fallback. Base's `@assert`
# accepts any number of trailing message arguments and silently uses only the first;
# we mirror that leniency, but route extras through a leading `block` so identifiers
# inside (e.g. an interpolated `"got $y"`) still get scope-resolved.
function Base.var"@assert"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@assert`: at least one argument is required")
    return JL.@ast(__context__, mc, nothing::value)
end

function Base.var"@assert"(
        __context__::BS.MacroContext, ex::SyntaxTree, msgs::SyntaxTree...
    )
    src = _macro_generated_source(__context__)
    msg_arg = isempty(msgs) ?
        JL.@ast(__context__, src, JS.sourcetext(ex)::value) :
        msgs[1]
    if_throw = JL.@ast(__context__, src, [:if ex
        nothing::value
        [:call [:core "throw"::identifier]
            [:call
                [:core "AssertionError"::identifier]
                msg_arg]]])
    length(msgs) <= 1 && return if_throw
    extras = msgs[2:end]
    return JL.@ast(__context__, src, [:block extras... if_throw])
end

# Stub for `Base.@show`. The real macro emits per-argument
# `println("ex = ", repr(ex))` scaffolding and returns the last argument's value
# (or `nothing` for the zero-arg form); for LSP analysis we only need each
# user-written expression to flow through with its provenance intact, so we
# drop the printing and route the args through a `block` whose final value
# naturally matches Base's return semantics.
function Base.var"@show"(__context__::BS.MacroContext, exs::SyntaxTree...)
    mc = __context__.macrocall
    isempty(exs) && return JL.@ast(__context__, mc, nothing::value)
    length(exs) == 1 && return JL.@ast(__context__, mc, exs[1])
    return JL.@ast(__context__, mc, [:block exs...])
end

# Stubs for `Core.@doc`. The real macro dispatches through the `Core.atdoc` global, which
# packages like DocStringExtensions replace in `__init__`. Global values are not
# world-partitioned, so expanding at an analysis world older than such a package load
# fails with a world-age `MethodError`.
#
# For the one-argument (lookup) form, the name the lookup resolves to a binding flows
# through as a plain reference, so it participates in references, rename, undef-var
# analysis, etc., while `Base.inferencebarrier` stands in for the returned documentation
# object. Beyond that name, only what Base evaluates is referenced: the argument types of
# a looked-up signature, with its `where` type parameters bound, but not the parameters of
# a parametric type. Forms that look up syntax rather than a binding (e.g. `@doc x::T`,
# which looks up `::`) keep only the placeholder.
#
# For the two-argument (documenting) form, the docstring and the documented expression
# flow through, so definitions and docstring interpolations are analyzed. A documented
# signature is neither defined nor called, so it is referenced like a lookup instead.
function Core.var"@doc"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@doc` requires at least one argument")
    return JL.@ast(__context__, mc, nothing::value)
end

function Core.var"@doc"(__context__::BS.MacroContext, ex::SyntaxTree)
    # the legacy `@doc str -> ex` documenting form
    if JS.head(ex) === :-> && JS.numchildren(ex) == 2
        return Core.var"@doc"(__context__, ex[1], ex[2])
    end
    mc = __context__.macrocall
    src = _macro_generated_source(__context__)
    docobj = JL.@ast(__context__, src,
        [:call [:top "inferencebarrier"::identifier] nothing::value])
    target = @something _doc_lookup_target(ex) return JL.@ast(__context__, mc, docobj)
    sig = @something _doc_lookup_signature(
        __context__, src, ex) return JL.@ast(__context__, mc, [:block target docobj])
    return JL.@ast(__context__, mc, [:block target sig docobj])
end

function Core.var"@doc"(__context__::BS.MacroContext, meta::SyntaxTree, ex::SyntaxTree)
    mc = __context__.macrocall
    src = _macro_generated_source(__context__)
    items = _doc_documented!(SyntaxTree[meta], __context__, src, ex)
    return JL.@ast(__context__, mc, [:block items... nothing::value])
end

# `define` only controls whether Base evaluates the definition, which is analyzed either
# way.
function Core.var"@doc"(
        __context__::BS.MacroContext, meta::SyntaxTree, ex::SyntaxTree, define::SyntaxTree
    )
    if !(JS.head(define) === :value && define.value isa Bool)
        push_macro_error!(define, "`@doc` expects a `Bool` literal as its third argument")
    end
    return Core.var"@doc"(__context__, meta, ex)
end

# Like Base, drop the leading two arguments, which nested macro calls may produce.
function Core.var"@doc"(
        __context__::BS.MacroContext, ::SyntaxTree, ::SyntaxTree,
        meta::SyntaxTree, ex::SyntaxTree, args::SyntaxTree...
    )
    return Core.var"@doc"(__context__, meta, ex, args...)
end

# Mirrors `_docm` and `multidoc` in Base: signatures are referenced like lookups, `::` is
# undocumentable, and each element of a tuple or a single-expression block is documented
# on its own.
function _doc_documented!(
        items::Vector{SyntaxTree}, ctx::BS.MacroContext, src::SyntaxTree, ex::SyntaxTree
    )
    k = JS.head(ex)
    if k === :call || k === :where
        target = _doc_lookup_target(ex)
        target === nothing || push!(items, target)
        sig = _doc_lookup_signature(ctx, src, ex)
        sig === nothing || push!(items, sig)
    elseif k === :tuple
        for i = 1:JS.numchildren(ex)
            _doc_documented!(items, ctx, src, ex[i])
        end
    elseif k === :block && JS.numchildren(ex) == 1
        _doc_documented!(items, ctx, src, ex[1])
    elseif k !== :(::)
        push!(items, ex)
    end
    return items
end

# Mirrors `namify` in Base's lookup: signatures, macrocalls, and parametric types are
# looked up by their head name, and a `(x::T)(args...)` signature by `T`.
function _doc_lookup_target(ex::SyntaxTree)
    k = JS.head(ex)
    if k === :identifier
        return ex
    elseif k === :. && JS.numchildren(ex) == 2 && JS.head(ex[2]) === :inert
        return ex
    elseif (k === :call && JS.numchildren(ex) ≥ 1 &&
            JS.head(ex[1]) === :(::) && JS.numchildren(ex[1]) ≥ 1)
        callee = ex[1]
        return _doc_lookup_target(callee[JS.numchildren(callee)])
    elseif k in (:call, :where, :curly, :macrocall) && JS.numchildren(ex) ≥ 1
        return _doc_lookup_target(ex[1])
    end
    return nothing
end

# Mirrors `Base.Docs.signature`, collapsed into a single `Tuple` since only the referenced
# types matter here. As in Base, the parameters of a curly callee serve as the type
# parameters when no `where` clause is given.
function _doc_lookup_signature(
        ctx::BS.MacroContext, src::SyntaxTree, ex::SyntaxTree; in_where::Bool = false
    )
    k = JS.head(ex)
    if k === :where && JS.numchildren(ex) ≥ 2
        sig = @something _doc_lookup_signature(ctx, src, ex[1]; in_where=true) return nothing
        tvars = SyntaxTree[ex[i] for i = 2:JS.numchildren(ex)]
        return JL.@ast(ctx, src, [:where sig tvars...])
    elseif (k === :call || k === :macrocall) && JS.numchildren(ex) ≥ 1
        types = SyntaxTree[]
        for i = 2:JS.numchildren(ex)
            arg = ex[i]
            JS.head(arg) === :parameters && continue
            argtype = _doc_lookup_argtype(ctx, src, arg)
            argtype === nothing || push!(types, argtype)
        end
        sig = JL.@ast(ctx, src, [:curly [:core "Tuple"::identifier] types...])
        callee = ex[1]
        if !in_where && JS.head(callee) === :curly
            tvars = SyntaxTree[callee[i] for i = 2:JS.numchildren(callee)]
            sig = JL.@ast(ctx, src, [:where sig tvars...])
        end
        return sig
    end
    return nothing
end

# Mirrors `Base.Docs.argtype`, with `nothing` standing for `Any`.
function _doc_lookup_argtype(ctx::BS.MacroContext, src::SyntaxTree, arg::SyntaxTree)
    JS.numchildren(arg) ≥ 1 || return nothing
    k = JS.head(arg)
    if k === :(::)
        return arg[JS.numchildren(arg)]
    elseif k === :...
        argtype = @something _doc_lookup_argtype(ctx, src, arg[1]) return nothing
        return JL.@ast(ctx, src, [:curly [:core "Vararg"::identifier] argtype])
    end
    return _doc_lookup_argtype(ctx, src, arg[1])
end

# Stubs for `Base.CoreLogging.@debug` / `@info` / `@warn` / `@error` / `@logmsg`.
# The real macros wrap the message+kwargs evaluation in try/catch, dispatch
# through the active logger, and emit a lot of compile-time metadata
# (`_module` / `_group` / `_id` / `_file` / `_line`); for LSP analysis we only
# need each user-written expression to flow through with its provenance intact,
# so we drop the logging scaffolding and route the args through a `block` whose
# trailing `nothing::value` matches Base's "always returns `nothing`"
# contract.
#
# Argument shapes accepted (mirroring Base's `process_logmsg_exs`):
# - `key=value` kwargs (including the `_module` / `_group` / `_id` / `_file` /
#   `_line` metadata overrides): the RHS flows through and the `:(=)` wrapper
#   is dropped so it doesn't reach later lowering passes.
# - `xs...` splatting: the spliced expression flows through, with the `:...`
#   wrapper dropped for the same reason.
# - Bare positional arguments: passed through as-is (Base auto-converts each
#   to `Symbol(ex) => ex` at expansion time, but for scope analysis only the
#   value side matters).
#
# Duplicate keys are rejected at expansion time. Kwarg names and the keys Base
# generates for positional arguments share one namespace, so `@info "msg" x x`
# and `@info "msg" x x=1` collide just like `@info "msg" x=1 x=2`. Base would
# let the expansion succeed and only fail at lowering of the synthesized
# `(; x=…, x=…)` named tuple with a generic `syntax: field name "x" repeated`
# error; surfacing the duplicate as a `lowering/macro-expansion-error` here
# anchors the diagnostic on the user's `@info` call site instead. The metadata
# overrides never reach that named tuple: Base lets the last one win, so their
# duplicates are only warned about.
function Base.CoreLogging.var"@debug"(
        __context__::BS.MacroContext, message::SyntaxTree, exs::SyntaxTree...
    )
    return _logmsg_stub(__context__, (message, exs...), "@debug", 1)
end

function Base.CoreLogging.var"@debug"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@debug` requires at least one argument: a `message`")
    return JL.@ast(__context__, mc, nothing::value)
end

function Base.CoreLogging.var"@info"(
        __context__::BS.MacroContext, message::SyntaxTree, exs::SyntaxTree...
    )
    return _logmsg_stub(__context__, (message, exs...), "@info", 1)
end

function Base.CoreLogging.var"@info"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@info` requires at least one argument: a `message`")
    return JL.@ast(__context__, mc, nothing::value)
end

function Base.CoreLogging.var"@warn"(
        __context__::BS.MacroContext, message::SyntaxTree, exs::SyntaxTree...
    )
    return _logmsg_stub(__context__, (message, exs...), "@warn", 1)
end

function Base.CoreLogging.var"@warn"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@warn` requires at least one argument: a `message`")
    return JL.@ast(__context__, mc, nothing::value)
end

function Base.CoreLogging.var"@error"(
        __context__::BS.MacroContext, message::SyntaxTree, exs::SyntaxTree...
    )
    return _logmsg_stub(__context__, (message, exs...), "@error", 1)
end

function Base.CoreLogging.var"@error"(__context__::BS.MacroContext)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@error` requires at least one argument: a `message`")
    return JL.@ast(__context__, mc, nothing::value)
end

# `@logmsg` adds a leading `level` argument. The level is a user-written
# expression (a `LogLevel` constant or computed value), so it still needs to
# flow through to scope resolution.
function Base.CoreLogging.var"@logmsg"(
        __context__::BS.MacroContext, level::SyntaxTree, message::SyntaxTree,
        exs::SyntaxTree...
    )
    return _logmsg_stub(__context__, (level, message, exs...), "@logmsg", 2)
end

function Base.CoreLogging.var"@logmsg"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc,
        "`@logmsg` requires at least two arguments: a `level` and a `message`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args... nothing::value])
end

const _LOGMSG_METADATA_KEYS = (:_group, :_id, :_module, :_file, :_line)

# `nfixed` leading `exs` (the level and the message) are not key-value pairs.
function _logmsg_stub(
        ctx::BS.MacroContext, exs::Tuple{Vararg{SyntaxTree}}, name::AbstractString,
        nfixed::Int
    )
    mc = ctx.macrocall::SyntaxTree
    children = SyntaxTree[]
    seen_keys = Set{Symbol}()
    seen_metadata_keys = Set{Symbol}()
    for (i, ex) in enumerate(exs)
        k = JS.head(ex)
        if k === :(=)
            if JS.numchildren(ex) != 2
                push_macro_error!(ex, "`$name`: malformed keyword argument")
                continue
            end
            if i > nfixed
                let key = _logmsg_key(ex[1], name)
                    if key !== nothing
                        if key in _LOGMSG_METADATA_KEYS
                            if key in seen_metadata_keys
                                push_macro_warning!(ex,
                                    "`$name`: metadata key `$key` provided more than once; only the last one is used")
                            else
                                push!(seen_metadata_keys, key)
                            end
                        else
                            _check_logmsg_key!(seen_keys, key, ex, name)
                        end
                    end
                end
            end
            push!(children, ex[2])
        elseif k === :...
            if JS.numchildren(ex) >= 1
                push!(children, ex[1])
            else
                push_macro_error!(ex, "`$name`: malformed splat argument")
            end
        else
            if i > nfixed
                let key = _logmsg_key(ex, name)
                    if key !== nothing
                        _check_logmsg_key!(seen_keys, key, ex, name)
                    end
                end
            end
            push!(children, ex)
        end
    end
    return JL.@ast(ctx, mc, [:block children... nothing::value])
end

# Mirrors the `Symbol(ex)` conversion Base's `process_logmsg_exs` applies to both kwarg
# names and positional arguments, so e.g. `a+b` and `a + b` produce the same key.
# Base lets a failing conversion (e.g. `@info "msg" "a\0b"`) propagate out of expansion;
# we recover per the macro issue contract.
function _logmsg_key(ex::SyntaxTree, name::AbstractString)
    expr = BS.syntax_to_expr(ex, nothing)
    return try
        Symbol(expr)
    catch err
        msg = first(split(sprint(locked_showerror, err), '\n'))
        push_macro_error!(ex, "`$name`: invalid key: $msg")
        nothing
    end
end

function _check_logmsg_key!(
        seen_keys::Set{Symbol}, key::Union{Nothing,Symbol}, ex::SyntaxTree,
        name::AbstractString
    )
    if key === nothing
        return
    elseif key in seen_keys
        push_macro_error!(ex, "`$name`: key `$key` provided more than once")
    else
        push!(seen_keys, key)
    end
end

# New-style implementations of `Base.@invoke` / `Base.@invokelatest`. These match Base's
# expansion (`Core.invoke(f, Tuple{T1,...}, args...)` / `Base.invokelatest(f, args...)`)
# rather than routing the body through unchanged, so type inference (e.g.
# `TypeAnnotation`) sees the actual `Core.invoke` / `Base.invokelatest` call and not the
# surface-syntax call. The same call shapes Base's `destructure_callex` handles are
# accepted (`f(args...; kwargs...)`, `x.f`, `xs[i]`, `x.f = v`, `xs[i] = v`); other shapes
# are rejected at expansion time with a clear message.
function Base.var"@invoke"(__context__::BS.MacroContext, ex::SyntaxTree)
    destructured = @something(_destructure_invoke_callex(__context__, ex, "@invoke"),
        return JL.@ast(__context__, __context__.macrocall, ex))
    f, args, kwargs = destructured
    return _build_invoke_call(__context__, ex, f, args, kwargs)
end

function Base.var"@invoke"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@invoke` expects exactly one argument: `f(args...; kwargs...)` (or one of `x.f`, `xs[i]`, `x.f = v`, `xs[i] = v`)")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

function Base.var"@invokelatest"(__context__::BS.MacroContext, ex::SyntaxTree)
    destructured = @something(_destructure_invoke_callex(__context__, ex, "@invokelatest"),
        return JL.@ast(__context__, __context__.macrocall, ex))
    f, args, kwargs = destructured
    return _build_invokelatest_call(__context__, f, args, kwargs)
end

function Base.var"@invokelatest"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@invokelatest` expects exactly one argument: `f(args...; kwargs...)` (or one of `x.f`, `xs[i]`, `x.f = v`, `xs[i] = v`)")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

# Mirror of Base's `destructure_callex` for EST: returns `(f, args, kwargs)` where
# `f` is the function (already a `:top` reference for the synthesized `getproperty`,
# `setindex!`, etc. forms), `args` are the positional arguments, and `kwargs` are the
# raw `:kw` nodes (collected from both bare-`kw` children and `:parameters` blocks).
# Returns `nothing` when `ex` doesn't match any accepted shape; the caller is
# responsible for falling back to a recovery expansion.
function _destructure_invoke_callex(
        ctx::BS.MacroContext, ex::SyntaxTree, m::AbstractString
    )
    k = JS.head(ex)
    if k === :call
        f = ex[1]
        args = SyntaxTree[]
        kwargs = SyntaxTree[]
        for i in 2:JS.numchildren(ex)
            child = ex[i]
            ck = JS.head(child)
            if ck === :parameters
                for kw in JS.children(child)
                    push!(kwargs, kw)
                end
            elseif ck === :kw
                push!(kwargs, child)
            else
                push!(args, child)
            end
        end
        return f, args, kwargs
    elseif k === :.
        # `x.f` -> getproperty(x, :f). `ex[2]` is the `:inert`-wrapped field name.
        f = JL.@ast(ctx, ex, [:top "getproperty"::identifier])
        return f, SyntaxTree[ex[1], ex[2]], SyntaxTree[]
    elseif k === :ref
        # `xs[i, j, ...]` -> getindex(xs, i, j, ...).
        f = JL.@ast(ctx, ex, [:top "getindex"::identifier])
        args = SyntaxTree[ex[i] for i in 1:JS.numchildren(ex)]
        return f, args, SyntaxTree[]
    elseif k === :(=) && JS.numchildren(ex) == 2
        lhs, rhs = ex[1], ex[2]
        lhs_k = JS.head(lhs)
        if lhs_k === :.
            # `x.f = v` -> setproperty!(x, :f, v).
            f = JL.@ast(ctx, ex, [:top "setproperty!"::identifier])
            return f, SyntaxTree[lhs[1], lhs[2], rhs], SyntaxTree[]
        elseif lhs_k === :ref
            # `xs[i, ...] = v` -> setindex!(xs, v, i, ...).
            args = SyntaxTree[lhs[1], rhs]
            for i in 2:JS.numchildren(lhs)
                push!(args, lhs[i])
            end
            f = JL.@ast(ctx, ex, [:top "setindex!"::identifier])
            return f, args, SyntaxTree[]
        end
        push_macro_error!(ex,
            "`$m`: expected a `setproperty!` expression `x.f = v` or `setindex!` expression `x[i] = v`")
        return nothing
    end
    push_macro_error!(ex,
        "`$m`: expected a `:call` expression `f(args...; kwargs...)`")
    return nothing
end

# Build `Core.invoke(f, Tuple{T1, ...}, x, ...)`, mirroring Base's expansion. Each `x::T`
# arg has its annotation stripped, with `T` going into the types tuple; a bare `x` arg
# gets `Core.Typeof(x)` as its placeholder type.
function _build_invoke_call(
        ctx::BS.MacroContext, srcref::SyntaxTree,
        f::SyntaxTree, args::Vector{SyntaxTree}, kwargs::Vector{SyntaxTree}
    )
    types = SyntaxTree[]
    new_args = SyntaxTree[]
    for arg in args
        if JS.head(arg) === :(::) && JS.numchildren(arg) == 2
            push!(new_args, arg[1])
            push!(types, arg[2])
        else
            push!(new_args, arg)
            push!(types, JL.@ast(ctx, arg,
                [:call [:core "Typeof"::identifier] arg]))
        end
    end
    types_tuple = JL.@ast(ctx, srcref,
        [:curly [:core "Tuple"::identifier] types...])
    mc = ctx.macrocall::SyntaxTree
    if isempty(kwargs)
        return JL.@ast(ctx, mc, [:call
            [:core "invoke"::identifier]
            f
            types_tuple
            new_args...])
    end
    return JL.@ast(ctx, mc, [:call
        [:core "invoke"::identifier]
        [:parameters kwargs...]
        f
        types_tuple
        new_args...])
end

# Build `Base.invokelatest(f, args...)`. We intentionally skip Base's `invokelatest_gr`
# optimization (which special-cases globally-bound `f` via `GlobalRef`) since it doesn't
# affect what user identifiers reach scope/type analysis.
function _build_invokelatest_call(
        ctx::BS.MacroContext,
        f::SyntaxTree, args::Vector{SyntaxTree}, kwargs::Vector{SyntaxTree}
    )
    mc = ctx.macrocall::SyntaxTree
    if isempty(kwargs)
        return JL.@ast(ctx, mc, [:call
            [:top "invokelatest"::identifier]
            f
            args...])
    end
    return JL.@ast(ctx, mc, [:call
        [:top "invokelatest"::identifier]
        [:parameters kwargs...]
        f
        args...])
end

# New-style implementations of `Base.@atomic` / `@atomicswap` / `@atomicreplace` /
# `@atomiconce`. These match Base's expansions (`getproperty(x, :f, order)`,
# `modifyproperty!(x, :f, op, v, order)`, `getindex_atomic(xs, order, i)`, ...), so the
# arguments keep their provenance and type inference sees the actual atomic operations.
# As in Base, the orders flow through as written, and the operator of an updating form
# like `x.f += v` is resolved in the caller's scope.
#
# These are not listed in `NEW_STYLE_MACRO_BINDINGS`, so `remove_macrocalls` still replaces
# them with a `block` of their arguments, which are ordinary code. Otherwise the fallback
# lowering with `remove_macrocalls` could not recover from invalid input that fails lowering
# of their expansions, like a misplaced field declaration, e.g. `@atomic x` while typing
# `@atomic x.f`, or `$` in the arguments.
is_atomic_field_declaration(ex::SyntaxTree) =
    JS.head(ex) === :identifier || JS.head(ex) === :(::)

function Base.var"@atomic"(__context__::BS.MacroContext, ex::SyntaxTree)
    if is_atomic_field_declaration(ex)
        return JL.@ast(__context__, __context__.macrocall, [:atomic ex])
    end
    return @something(
        _make_atomic(__context__, _atomic_default_order(__context__), ex),
        _atomic_recovery(__context__, ex))
end

function Base.var"@atomic"(
        __context__::BS.MacroContext, order::SyntaxTree, ex::SyntaxTree
    )
    return @something(
        _make_atomic(__context__, order, ex),
        _atomic_recovery(__context__, order, ex))
end

function Base.var"@atomic"(
        __context__::BS.MacroContext, a1::SyntaxTree, op::SyntaxTree, a2::SyntaxTree
    )
    return @something(
        _make_atomic_modify(__context__, _atomic_default_order(__context__), a1, op, a2),
        _atomic_recovery(__context__, a1, op, a2))
end

function Base.var"@atomic"(
        __context__::BS.MacroContext, order::SyntaxTree, a1::SyntaxTree, op::SyntaxTree,
        a2::SyntaxTree
    )
    return @something(
        _make_atomic_modify(__context__, order, a1, op, a2),
        _atomic_recovery(__context__, order, a1, op, a2))
end

function Base.var"@atomic"(__context__::BS.MacroContext, args::SyntaxTree...)
    push_macro_error!(__context__.macrocall,
        "`@atomic` expects 1 to 4 arguments: `[order] ex` or `[order] a1 op a2`")
    return _atomic_recovery(__context__, args...)
end

function Base.var"@atomicswap"(__context__::BS.MacroContext, ex::SyntaxTree)
    return @something(
        _make_atomicswap(__context__, _atomic_default_order(__context__), ex),
        _atomic_recovery(__context__, ex))
end

function Base.var"@atomicswap"(
        __context__::BS.MacroContext, order::SyntaxTree, ex::SyntaxTree
    )
    return @something(
        _make_atomicswap(__context__, order, ex),
        _atomic_recovery(__context__, order, ex))
end

function Base.var"@atomicswap"(__context__::BS.MacroContext, args::SyntaxTree...)
    push_macro_error!(__context__.macrocall,
        "`@atomicswap` expects 1 or 2 arguments: `[order] ex`")
    return _atomic_recovery(__context__, args...)
end

function Base.var"@atomicreplace"(
        __context__::BS.MacroContext, ex::SyntaxTree, old_new::SyntaxTree
    )
    order = _atomic_default_order(__context__)
    return @something(
        _make_atomicreplace(__context__, order, order, ex, old_new),
        _atomic_recovery(__context__, ex, old_new))
end

function Base.var"@atomicreplace"(
        __context__::BS.MacroContext, order::SyntaxTree, ex::SyntaxTree,
        old_new::SyntaxTree
    )
    return @something(
        _make_atomicreplace(__context__, order, order, ex, old_new),
        _atomic_recovery(__context__, order, ex, old_new))
end

function Base.var"@atomicreplace"(
        __context__::BS.MacroContext, success_order::SyntaxTree, fail_order::SyntaxTree,
        ex::SyntaxTree, old_new::SyntaxTree
    )
    return @something(
        _make_atomicreplace(__context__, success_order, fail_order, ex, old_new),
        _atomic_recovery(__context__, success_order, fail_order, ex, old_new))
end

function Base.var"@atomicreplace"(__context__::BS.MacroContext, args::SyntaxTree...)
    push_macro_error!(__context__.macrocall,
        "`@atomicreplace` expects 2 to 4 arguments: `[success_order [fail_order]] ex expected => desired`")
    return _atomic_recovery(__context__, args...)
end

function Base.var"@atomiconce"(__context__::BS.MacroContext, ex::SyntaxTree)
    order = _atomic_default_order(__context__)
    return @something(
        _make_atomiconce(__context__, order, order, ex),
        _atomic_recovery(__context__, ex))
end

function Base.var"@atomiconce"(
        __context__::BS.MacroContext, order::SyntaxTree, ex::SyntaxTree
    )
    return @something(
        _make_atomiconce(__context__, order, order, ex),
        _atomic_recovery(__context__, order, ex))
end

function Base.var"@atomiconce"(
        __context__::BS.MacroContext, success_order::SyntaxTree, fail_order::SyntaxTree,
        ex::SyntaxTree
    )
    return @something(
        _make_atomiconce(__context__, success_order, fail_order, ex),
        _atomic_recovery(__context__, success_order, fail_order, ex))
end

function Base.var"@atomiconce"(__context__::BS.MacroContext, args::SyntaxTree...)
    push_macro_error!(__context__.macrocall,
        "`@atomiconce` expects 1 to 3 arguments: `[success_order [fail_order]] ex`")
    return _atomic_recovery(__context__, args...)
end

_atomic_default_order(ctx::BS.MacroContext) = JL.@ast(ctx, _macro_generated_source(ctx),
    [:inert "sequentially_consistent"::identifier])

_is_atomic_property(ex::SyntaxTree) = JS.head(ex) === :. && JS.numchildren(ex) == 2
_is_atomic_index(ex::SyntaxTree) = JS.head(ex) === :ref && JS.numchildren(ex) ≥ 1
_atomic_indices(ex::SyntaxTree) = SyntaxTree[ex[i] for i::Int in 2:JS.numchildren(ex)]

function _atomic_recovery(ctx::BS.MacroContext, args::SyntaxTree...)
    mc = ctx.macrocall::SyntaxTree
    isempty(args) && return JL.@ast(ctx, mc, nothing::value)
    return JL.@ast(ctx, mc, [:block args...])
end

# Base leaves invalid orderings to the runtime, which throws `ConcurrencyViolationError`, so
# the literal ones are checked here. `:not_atomic` is not checked, since the runtime accepts
# it for non-atomic fields.
const _ATOMIC_ORDERINGS = ( # from the weakest
    "unordered", "monotonic", "acquire", "release", "acquire_release",
    "sequentially_consistent")
const _ATOMIC_LOAD_ORDERINGS = (
    "unordered", "monotonic", "acquire", "sequentially_consistent")
const _ATOMIC_STORE_ORDERINGS = (
    "unordered", "monotonic", "release", "sequentially_consistent")
const _ATOMIC_RMW_ORDERINGS = (
    "monotonic", "acquire", "release", "acquire_release", "sequentially_consistent")

# Return the name of `order` if it is a literal ordering valid for `orderings`
function _check_atomic_ordering(
        order::SyntaxTree, orderings::Tuple{Vararg{String}}, operation::String,
        macroname::String
    )
    (JS.head(order) === :inert && JS.numchildren(order) == 1) || return nothing
    name = @something get_name_val(order[1]) return nothing
    (name == "not_atomic" || name in orderings) && return name
    expected = join(("`:$o`" for o in orderings), ", ", ", or ")
    push_macro_error!(order,
        "`$macroname`: invalid atomic ordering `:$name` for $operation; expected $expected")
    return nothing
end

# The failure of `@atomicreplace` and `@atomiconce` is a load, whose ordering can't be
# stronger than the success ordering. With a single ordering, it is used for both.
function _check_atomic_cas_orderings(
        success_order::SyntaxTree, fail_order::SyntaxTree, macroname::String
    )
    success = _check_atomic_ordering(
        success_order, _ATOMIC_RMW_ORDERINGS, "a read-modify-write", macroname)
    if fail_order === success_order
        success === nothing || _check_atomic_ordering(fail_order, _ATOMIC_LOAD_ORDERINGS,
            "the failure case, which also uses this ordering", macroname)
        return nothing
    end
    failure = _check_atomic_ordering(
        fail_order, _ATOMIC_LOAD_ORDERINGS, "the failure case", macroname)
    (success === nothing || failure === nothing) && return nothing
    success_rank = @something findfirst(==(success), _ATOMIC_ORDERINGS) return nothing
    failure_rank = @something findfirst(==(failure), _ATOMIC_ORDERINGS) return nothing
    if failure_rank > success_rank
        push_macro_error!(fail_order,
            "`$macroname`: failure ordering `:$failure` is stronger than the success ordering `:$success`")
    end
    return nothing
end

# Mirrors `make_atomic(order, ex)` in Base. Returns `nothing` when `ex` is not an atomic
# operation, with the issue reported.
function _make_atomic(ctx::BS.MacroContext, order::SyntaxTree, ex::SyntaxTree)
    mc = ctx.macrocall::SyntaxTree
    k = JS.head(ex)
    if _is_atomic_property(ex)
        _check_atomic_ordering(order, _ATOMIC_LOAD_ORDERINGS, "a load", "@atomic")
        return JL.@ast(ctx, mc, [:call
            [:top "getproperty"::identifier] ex[1] ex[2] order])
    elseif k === :call && JS.numchildren(ex) == 3
        return _make_atomic_modify(ctx, order, ex[2], ex[1], ex[3])
    elseif _is_atomic_index(ex)
        _check_atomic_ordering(order, _ATOMIC_LOAD_ORDERINGS, "a load", "@atomic")
        return JL.@ast(ctx, mc, [:call
            [:top "getindex_atomic"::identifier] ex[1] order _atomic_indices(ex)...])
    elseif k === :(=) && JS.numchildren(ex) == 2
        lhs, rhs = ex[1], ex[2]
        if _is_atomic_property(lhs)
            _check_atomic_ordering(order, _ATOMIC_STORE_ORDERINGS, "a store", "@atomic")
            return JL.@ast(ctx, mc, [:call
                [:top "setproperty!"::identifier] lhs[1] lhs[2] rhs order])
        elseif _is_atomic_index(lhs)
            _check_atomic_ordering(order, _ATOMIC_STORE_ORDERINGS, "a store", "@atomic")
            return JL.@ast(ctx, mc, [:call
                [:top "setindex_atomic!"::identifier]
                lhs[1] order rhs _atomic_indices(lhs)...])
        end
        push_macro_error!(lhs,
            "`@atomic` modify expression missing field access or indexing")
        return nothing
    end
    opname = JL.opeq_op(ex)
    if opname !== nothing
        op = JL.@ast(ctx, ex, opname::identifier)
        modify = @something _make_atomic_modify(ctx, order, ex[1], op, ex[2]) return nothing
        return JL.@ast(ctx, mc, [:ref modify 2::value])
    end
    push_macro_error!(ex, "could not parse `@atomic` expression")
    return nothing
end

function _make_atomic_modify(
        ctx::BS.MacroContext, order::SyntaxTree, a1::SyntaxTree, op::SyntaxTree,
        a2::SyntaxTree
    )
    mc = ctx.macrocall::SyntaxTree
    if _is_atomic_property(a1) || _is_atomic_index(a1)
        _check_atomic_ordering(
            order, _ATOMIC_RMW_ORDERINGS, "a read-modify-write", "@atomic")
    end
    if _is_atomic_property(a1)
        return JL.@ast(ctx, mc, [:call
            [:top "modifyproperty!"::identifier] a1[1] a1[2] op a2 order])
    elseif _is_atomic_index(a1)
        return JL.@ast(ctx, mc, [:call
            [:top "modifyindex_atomic!"::identifier]
            a1[1] order op a2 _atomic_indices(a1)...])
    end
    push_macro_error!(a1,
        "`@atomic` modify expression missing field access or indexing")
    return nothing
end

function _make_atomicswap(ctx::BS.MacroContext, order::SyntaxTree, ex::SyntaxTree)
    mc = ctx.macrocall::SyntaxTree
    if !(JS.head(ex) === :(=) && JS.numchildren(ex) == 2)
        push_macro_error!(ex, "`@atomicswap` expression missing assignment")
        return nothing
    end
    lhs, val = ex[1], ex[2]
    if _is_atomic_property(lhs) || _is_atomic_index(lhs)
        _check_atomic_ordering(
            order, _ATOMIC_RMW_ORDERINGS, "a read-modify-write", "@atomicswap")
    end
    if _is_atomic_property(lhs)
        return JL.@ast(ctx, mc, [:call
            [:top "swapproperty!"::identifier] lhs[1] lhs[2] val order])
    elseif _is_atomic_index(lhs)
        return JL.@ast(ctx, mc, [:call
            [:top "swapindex_atomic!"::identifier]
            lhs[1] order val _atomic_indices(lhs)...])
    end
    push_macro_error!(lhs,
        "`@atomicswap` expression missing field access or indexing")
    return nothing
end

function _make_atomicreplace(
        ctx::BS.MacroContext, success_order::SyntaxTree, fail_order::SyntaxTree,
        ex::SyntaxTree, old_new::SyntaxTree
    )
    mc = ctx.macrocall::SyntaxTree
    expected_desired = if (JS.head(old_new) === :call && JS.numchildren(old_new) == 3 &&
                           get_name_val(old_new[1]) == "=>")
        SyntaxTree[old_new[2], old_new[3]]
    else
        SyntaxTree[JL.@ast(ctx, old_new, [:... [:(::) old_new [:top "Pair"::identifier]]])]
    end
    if _is_atomic_property(ex) || _is_atomic_index(ex)
        _check_atomic_cas_orderings(success_order, fail_order, "@atomicreplace")
    end
    if _is_atomic_property(ex)
        return JL.@ast(ctx, mc, [:call
            [:top "replaceproperty!"::identifier]
            ex[1] ex[2] expected_desired... success_order fail_order])
    elseif _is_atomic_index(ex)
        return JL.@ast(ctx, mc, [:call
            [:top "replaceindex_atomic!"::identifier]
            ex[1] success_order fail_order expected_desired... _atomic_indices(ex)...])
    end
    push_macro_error!(ex,
        "`@atomicreplace` expression missing field access or indexing")
    return nothing
end

function _make_atomiconce(
        ctx::BS.MacroContext, success_order::SyntaxTree, fail_order::SyntaxTree,
        ex::SyntaxTree
    )
    mc = ctx.macrocall::SyntaxTree
    if !(JS.head(ex) === :(=) && JS.numchildren(ex) == 2)
        push_macro_error!(ex, "`@atomiconce` expression missing assignment")
        return nothing
    end
    lhs, val = ex[1], ex[2]
    if _is_atomic_property(lhs) || _is_atomic_index(lhs)
        _check_atomic_cas_orderings(success_order, fail_order, "@atomiconce")
    end
    if _is_atomic_property(lhs)
        return JL.@ast(ctx, mc, [:call
            [:top "setpropertyonce!"::identifier]
            lhs[1] lhs[2] val success_order fail_order])
    elseif _is_atomic_index(lhs)
        return JL.@ast(ctx, mc, [:call
            [:top "setindexonce_atomic!"::identifier]
            lhs[1] success_order fail_order val _atomic_indices(lhs)...])
    end
    push_macro_error!(lhs,
        "`@atomiconce` expression missing field access or indexing")
    return nothing
end

# New-style `@kwdef` macro that preserves provenance information.
# This strips default values from struct fields and generates keyword constructors,
# matching the semantics of Base.@kwdef.
function Base.var"@kwdef"(__context__::BS.MacroContext, ex::SyntaxTree)
    if JS.head(ex) !== :struct
        push_macro_error!(ex, "Invalid usage of `@kwdef`")
        # Recovery: let the argument flow through unchanged so e.g. a half-typed
        # struct or an accidentally-decorated function still reaches scope analysis.
        return JL.@ast(__context__, __context__.macrocall, ex)
    end

    # EST struct children: [Value(is_mutable), type_sig, body]
    type_sig = ex[2]
    type_body = ex[3]

    field_names = SyntaxTree[]
    field_defaults = Union{Nothing,SyntaxTree}[]
    stripped = SyntaxTree[]
    _kwdef_collect_fields!(__context__, type_body, field_names, field_defaults, stripped)

    stripped_body = JL.@ast(__context__, type_body::SyntaxTree,
                           [:block stripped...])
    new_struct = mapchildren(_ -> stripped_body, ex, 3:3)

    if isempty(field_names)
        return new_struct
    end

    constructors = _kwdef_make_constructors(
        __context__, type_sig, field_names, field_defaults)

    return JL.@ast(__context__, __context__.macrocall, [:block new_struct constructors...])
end

function _kwdef_collect_fields!(
        ctx::BS.MacroContext, body::SyntaxTree, field_names::Vector{SyntaxTree},
        field_defaults::Vector{Union{Nothing,SyntaxTree}},
        stripped::Vector{SyntaxTree}
    )
    for field in JS.children(body)
        k = JS.head(field)
        k === :value && continue
        if k === :(=) && _kwdef_extract_name(field[1]) !== nothing
            _kwdef_push_field!(field[1], field[2], field_names, field_defaults)
            push!(stripped, field[1])
        elseif k === :const && JS.numchildren(field) >= 1 &&
               JS.head(field[1]) === :(=)
            inner = field[1]
            _kwdef_push_field!(inner[1], inner[2], field_names, field_defaults)
            push!(stripped, mapchildren(_ -> inner[1], field, 1:1))
        elseif k === :block
            _kwdef_collect_fields!(ctx, field, field_names, field_defaults, stripped)
        else
            name = _kwdef_extract_name(field)
            if name !== nothing
                push!(field_names, name)
                push!(field_defaults, nothing)
            end
            push!(stripped, field)
        end
    end
end

function _kwdef_push_field!(
        decl::SyntaxTree, default::SyntaxTree, field_names::Vector{SyntaxTree},
        field_defaults::Vector{Union{Nothing,SyntaxTree}}
    )
    name = _kwdef_extract_name(decl)
    if name !== nothing
        push!(field_names, name)
        push!(field_defaults, default)
    end
end

function _kwdef_extract_name(st::SyntaxTree)
    while true
        k = JS.head(st)
        if k === :identifier
            return st
        elseif (k === :(::) || k === :const || k === :atomic) &&
               JS.numchildren(st) >= 1
            st = st[1]
        elseif _kwdef_is_atomic_field(st)
            st = st[2]
        else
            return nothing
        end
    end
end

# Base's `@kwdef` expands macros in the struct body first, and sees the `atomic` declaration
# that `Base.@atomic x` or `Base.@atomic x::T` expands to. The macro name is resolved as
# JuliaLowering does, in the module of its scope layer and in the expansion world.
function _kwdef_is_atomic_field(st::SyntaxTree)
    (JS.head(st) === :macrocall && JS.numchildren(st) == 2 &&
        is_atomic_field_declaration(st[2])) || return false
    return is_macrocall_binding0(BS.syntax_module(st[1]), Base.tls_world_age(), st,
        Base, Symbol("@atomic"))
end

function _kwdef_make_constructors(
        ctx::BS.MacroContext, type_sig::SyntaxTree, field_names::Vector{SyntaxTree},
        field_defaults::Vector{Union{Nothing,SyntaxTree}}
    )
    mc = __source__ = ctx.macrocall::SyntaxTree

    if JS.head(type_sig) === :<:
        type_sig = type_sig[1]
    end

    params = SyntaxTree[]
    for (name, default) in zip(field_names, field_defaults)
        if default !== nothing
            push!(params, JL.@ast(ctx, name, [:kw name default]))
        else
            push!(params, name)
        end
    end
    parameters = JL.@ast(ctx, mc, [:parameters params...])

    if JS.head(type_sig) === :identifier
        sig = JL.@ast(ctx, mc, [:call type_sig parameters])
        body = JL.@ast(ctx, mc, [:block
            [:call type_sig field_names...]
        ])
        return SyntaxTree[JL.@ast(ctx, mc, [:function sig body])]
    elseif JS.head(type_sig) === :curly
        S = type_sig[1]
        P = SyntaxTree[type_sig[i] for i::Int in 2:JS.numchildren(type_sig)]
        Q = SyntaxTree[JS.head(p) === :<: ? p[1] : p for p in P]
        SQ = JL.@ast(ctx, type_sig, [:curly S Q...])

        # def1: S(; a=default, b) = S(a, b)
        sig1 = JL.@ast(ctx, mc, [:call S parameters])
        body1 = JL.@ast(ctx, mc, [:block
            [:call S field_names...]
        ])
        def1 = JL.@ast(ctx, mc, [:function sig1 body1])

        # def2: S{T}(; a=default, b) where {T<:Real} = S{T}(a, b)
        sig2_call = JL.@ast(ctx, mc, [:call SQ parameters])
        sig2 = JL.@ast(ctx, mc, [:where sig2_call P...])
        body2 = JL.@ast(ctx, mc, [:block
            [:call SQ field_names...]
        ])
        def2 = JL.@ast(ctx, mc, [:function sig2 body2])

        return SyntaxTree[def1, def2]
    else
        # Recovery: emit no constructors. The bare (stripped) struct definition
        # still reaches downstream lowering.
        push_macro_error!(type_sig, "Invalid type signature for `@kwdef`")
        return SyntaxTree[]
    end
end

# New-style implementation of `Base.@NamedTuple`. Matches Base's expansion
# `NamedTuple{(:a, :b), Tuple{A, Any}}`, while the user-written field types keep their
# provenance. Without it, `remove_macrocalls` would lift the `braces` argument into a
# `block`, which fails lowering and takes scope resolution of the whole enclosing form
# down with it.
#
# Base throws on any malformed declaration and lets duplicate field names fail when the
# type is constructed; we report both and build the type from the remaining fields.
function Base.var"@NamedTuple"(__context__::BS.MacroContext, ex::SyntaxTree)
    nt = @something(_namedtuple_type(__context__, ex, "@NamedTuple"),
                    return JL.@ast(__context__, __context__.macrocall, ex))
    return nt
end

function Base.var"@NamedTuple"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@NamedTuple` expects exactly one argument: `{...}` or `begin ... end`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

# New-style implementation of `Base.@Kwargs`, mirroring Base's
# `let NT = @NamedTuple{...}; Base.Pairs{keytype(NT), eltype(NT), Nothing, NT} end`.
# `NT` lives in the macro's scope layer so it cannot clash with user code.
function Base.var"@Kwargs"(__context__::BS.MacroContext, ex::SyntaxTree)
    nt = @something(_namedtuple_type(__context__, ex, "@Kwargs"),
                    return JL.@ast(__context__, __context__.macrocall, ex))
    src = _macro_generated_source(__context__)
    return JL.@ast(__context__, src, [:let
        [:block
            [:(=) "NT"::identifier nt]]
        [:block
            [:curly [:top "Pairs"::identifier]
                [:call [:top "keytype"::identifier] "NT"::identifier]
                [:call [:top "eltype"::identifier] "NT"::identifier]
                [:core "Nothing"::identifier]
                "NT"::identifier]]])
end

function Base.var"@Kwargs"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@Kwargs` expects exactly one argument: `{...}` or `begin ... end`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

# Returns `nothing` (with the issue reported via the sink) when `ex` is not a `{...}` or
# `begin...end` form.
function _namedtuple_type(ctx::BS.MacroContext, ex::SyntaxTree, macroname::String)
    if JS.head(ex) ∉ (:braces, :block)
        push_macro_error!(ex, "`$macroname` expects `{...}` or `begin ... end`")
        return nothing
    end
    names = SyntaxTree[]
    types = SyntaxTree[]
    seen = Set{String}()
    for decl in JS.children(ex)
        k = JS.head(decl)
        if k === :identifier
            name = decl
            type = JL.@ast(ctx, decl, [:core "Any"::identifier])
        elseif k === :(::) && JS.numchildren(decl) == 2 && JS.head(decl[1]) === :identifier
            name, type = decl[1], decl[2]
        else
            push_macro_error!(decl,
                "`$macroname` must contain a sequence of `name` or `name::type` expressions")
            continue
        end
        namestr = name_val(name)
        if namestr in seen
            push_macro_error!(name, "`$macroname`: duplicate field name `$namestr`")
            continue
        end
        push!(seen, namestr)
        push!(names, JL.@ast(ctx, name, [:inert name]))
        push!(types, type)
    end
    return JL.@ast(ctx, ctx.macrocall::SyntaxTree,
        [:curly [:core "NamedTuple"::identifier]
            [:tuple names...]
            [:curly [:core "Tuple"::identifier] types...]])
end

# Stubs for `Test.jl` testing macros. The real macros wrap user-written bodies in
# test-recording / exception-catching / setup scaffolding. The stubs drop the test-recording
# and setup parts so that each user-written sub-expression flows through with its provenance
# intact, but keep the exception catching and the scopes of the real macros, as the
# replacements of JET do. For example, `@test_throws extype ex` expands to
# `try ex catch end; extype; Base.inferencebarrier(nothing)`, so that the code after the
# test stays reachable even when `ex` always throws, e.g. `error(...)`, while
# `@inferred ex`, which does not catch exceptions, expands to `let ex end`.
# `Base.inferencebarrier` keeps the synthetic values of the expansions from affecting the
# inference of the surrounding code.
#
# For macros with the `body kws...` shape (`@test`, `@test_broken`, `@test_skip`,
# `@test_logs`) we keep only the kw RHS so any user-written identifier there still gets
# scope-resolved (e.g. `broken=flag` flows `flag` through to undef-var / reference
# analysis), and drop the `:(=)` wrapper itself so it doesn't reach later lowering passes.
#
# `@test ex` without `broken` or `skip` expands to
# `ex === true ? Base.inferencebarrier(nothing) : throw(Test.FailFastError())`, as full
# analysis analyzes test sets as fail-fast, where a failing test aborts the test set. This
# lets inference narrow types in the code after the test with the tested condition, e.g. for
# hover and inlay hints, while `Base.inferencebarrier` keeps the synthetic value of the
# expansion from affecting the inference of the surrounding code, as full analysis does.
# Unlike full analysis, the stubs cannot see the enclosing test set, so test sets that
# specify `failfast=false` and test sets of a custom type are analyzed as fail-fast too.
function Test.var"@test"(__context__::BS.MacroContext, ex::SyntaxTree, kws::SyntaxTree...)
    seen_broken = seen_skip = seen_context = nothing
    rhss = SyntaxTree[]
    # Base `extract_broken_skip_kws` hard-errors on dup or `skip`+`broken`; we report
    # as Error but keep every RHS in the block so identifiers inside (e.g. dup values)
    # still reach scope analysis.
    for kw in kws
        name = _validate_test_kw(kw)
        name === nothing && continue # malformed kw already reported via sink
        push!(rhss, kw[2])
        if name == "broken"
            seen_broken === nothing || push_macro_error!(kw,
                "invalid test macro call: cannot set `broken` keyword multiple times")
            seen_broken = kw
        elseif name == "skip"
            seen_skip === nothing || push_macro_error!(kw,
                "invalid test macro call: cannot set `skip` keyword multiple times")
            seen_skip = kw
        elseif name == "context"
            seen_context === nothing || push_macro_error!(kw,
                "invalid test macro call: cannot set `context` keyword multiple times")
            seen_context = kw
        end
    end
    if seen_skip !== nothing && seen_broken !== nothing
        push_macro_error!(__context__.macrocall,
            "invalid test macro call: cannot set both `skip` and `broken` keywords")
    end
    if seen_broken === nothing && seen_skip === nothing
        src = _macro_generated_source(__context__)
        ex = JL.@ast(__context__, src, [:if [:call [:core "==="::identifier] ex true::value]
            [:call [:top "inferencebarrier"::identifier] nothing::value]
            [:call [:core "throw"::identifier] [:call Test.FailFastError::value]]])
    else
        ex = _discard_test_expression_value(__context__, ex)
    end
    isempty(rhss) && return ex
    return JL.@ast(__context__, __context__.macrocall, [:block rhss... ex])
end

function Test.var"@test_broken"(
        __context__::BS.MacroContext, ex::SyntaxTree, kws::SyntaxTree...
    )
    rhss = SyntaxTree[]
    for kw in kws
        _validate_test_kw(kw) === nothing && continue
        push!(rhss, kw[2])
    end
    ex = _discard_test_expression_value(__context__, ex)
    isempty(rhss) && return ex
    return JL.@ast(__context__, __context__.macrocall, [:block rhss... ex])
end

# The real macro does not evaluate `ex`, but the stub keeps it for scope analysis.
function Test.var"@test_skip"(
        __context__::BS.MacroContext, ex::SyntaxTree, kws::SyntaxTree...
    )
    rhss = SyntaxTree[]
    for kw in kws
        _validate_test_kw(kw) === nothing && continue
        push!(rhss, kw[2])
    end
    ex = _discard_test_expression_value(__context__, ex)
    isempty(rhss) && return ex
    return JL.@ast(__context__, __context__.macrocall, [:block rhss... ex])
end

function Test.var"@test_throws"(
        __context__::BS.MacroContext, extype::SyntaxTree, ex::SyntaxTree
    )
    return _check_test_exception(__context__, ex, extype)
end

const _TEST_THROWS_ACCEPTS_PATTERN =
    hasmethod(Test.var"@test_throws", Tuple{LineNumberNode,Module,Any,Any,Any})

@static if _TEST_THROWS_ACCEPTS_PATTERN
function Test.var"@test_throws"(
        __context__::BS.MacroContext,
        extype::SyntaxTree, pattern::SyntaxTree, ex::SyntaxTree
    )
    return _check_test_exception(__context__, ex, extype, pattern)
end
end

# As in Test.jl and the replacement of JET, the expected exception and the message pattern
# are evaluated after the test expression. The `try` block evaluating the test expression
# starts with a call to `JET.enter_test_exception`, which marks the expression as expected
# to throw (see `test_exception_ranges`).
function _check_test_exception(ctx::BS.MacroContext, ex::SyntaxTree, args::SyntaxTree...)
    src = _macro_generated_source(ctx)
    return JL.@ast(ctx, src, [:block
        [:try [:block [:call JET.enter_test_exception::value] ex] false::value [:block]]
        args...
        [:call [:top "inferencebarrier"::identifier] nothing::value]])
end

function Test.var"@test_throws"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, _TEST_THROWS_ACCEPTS_PATTERN ?
        "`@test_throws` expects two or three arguments: `extype [pattern] ex`" :
        "`@test_throws` expects exactly two arguments: `extype` and `ex`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

function Test.var"@test_warn"(
        __context__::BS.MacroContext, msg::SyntaxTree, ex::SyntaxTree
    )
    return _scope_test_expression(__context__, msg, ex)
end

function Test.var"@test_nowarn"(__context__::BS.MacroContext, ex::SyntaxTree)
    return _scope_test_expression(__context__, ex)
end

function Test.var"@test_logs"(__context__::BS.MacroContext, args::SyntaxTree...)
    if isempty(args)
        push_macro_error!(__context__.macrocall, "`@test_logs` needs at least one argument")
        return JL.@ast(__context__, __context__.macrocall, nothing::value)
    end
    body = last(args)
    block_children = SyntaxTree[]
    for i in 1:length(args)-1
        arg = args[i]
        if JS.head(arg) === :(=)
            _validate_test_kw(arg) === nothing && continue
            push!(block_children, arg[2])
        else
            push!(block_children, arg)
        end
    end
    push!(block_children, body)
    return _preserve_test_expression_value(__context__, block_children...)
end

# The real macro catches the exception thrown by `ex` when deprecation warnings are enabled,
# as `Pkg.test` does.
function Test.var"@test_deprecated"(__context__::BS.MacroContext, ex::SyntaxTree)
    return _preserve_test_expression_value(__context__, ex)
end

function Test.var"@test_deprecated"(
        __context__::BS.MacroContext, pattern::SyntaxTree, ex::SyntaxTree
    )
    return _preserve_test_expression_value(__context__, pattern, ex)
end

function Test.var"@test_deprecated"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@test_deprecated` expects one or two arguments: `[pattern] expr`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

function Test.var"@inferred"(__context__::BS.MacroContext, ex::SyntaxTree)
    return _scope_test_expression(__context__, ex)
end

function Test.var"@inferred"(
        __context__::BS.MacroContext, allow::SyntaxTree, ex::SyntaxTree
    )
    return _scope_test_expression(__context__, allow, ex)
end

function Test.var"@inferred"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "`@inferred` expects one or two arguments: `[allow] ex`")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

function _catch_test_exception(ctx::BS.MacroContext, exs::SyntaxTree...)
    src = _macro_generated_source(ctx)
    return JL.@ast(ctx, src, [:try [:block exs...] false::value [:block]])
end

function _discard_test_expression_value(ctx::BS.MacroContext, exs::SyntaxTree...)
    src = _macro_generated_source(ctx)
    return JL.@ast(ctx, src, [:block
        _catch_test_exception(ctx, exs...)
        [:call [:top "inferencebarrier"::identifier] nothing::value]])
end

function _preserve_test_expression_value(ctx::BS.MacroContext, exs::SyntaxTree...)
    src = _macro_generated_source(ctx)
    return JL.@ast(ctx, src, [:call [:top "inferencebarrier"::identifier]
        _catch_test_exception(ctx, exs...)])
end

function _scope_test_expression(ctx::BS.MacroContext, exs::SyntaxTree...)
    src = _macro_generated_source(ctx)
    return JL.@ast(ctx, src, [:let [:block] [:block exs...]])
end

function _validate_test_kw(kw::SyntaxTree)
    if JS.head(kw) !== :(=)
        push_macro_error!(kw, "invalid test macro call: expected `keyword=value`")
        return nothing
    end
    if JS.numchildren(kw) != 2
        push_macro_error!(kw, "invalid test macro call: malformed keyword argument")
        return nothing
    end
    name = kw[1]
    if !(JS.head(name) === :identifier && has_name_val(name))
        push_macro_error!(name, "invalid test macro call: keyword name must be an identifier")
        return nothing
    end
    return name_val(name)
end

function Test.var"@testset"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    if isempty(args)
        push_macro_error!(mc, "No arguments to `@testset`")
        return JL.@ast(__context__, mc, nothing::value)
    end

    body = last(args)
    if JS.head(body) ∉ (:for, :block, :call, :let)
        # Recovery: let the body flow through anyway. Wrapped in `let` below so its
        # bindings still get the testset-local scope treatment.
        push_macro_error!(body,
            "`@testset`: body argument must be a `for`, `begin`/`end`, function call, or `let` expression")
    end

    desc = testsettype = nothing
    seen_options = Set{String}()
    option_values = SyntaxTree[]
    for i in 1:length(args)-1
        arg = args[i]
        k = JS.head(arg)
        if k === :identifier || k === :.
            # Mirror `Base.@testset`'s `depwarn` on extra testset types — the last one wins.
            testsettype === nothing || push_macro_warning!(arg,
                "Multiple testset types provided to `@testset`. This is deprecated and may error in the future.")
            testsettype = arg
        elseif (k === :value && arg.value isa String) || k === :string
            desc === nothing || push_macro_warning!(arg,
                "Multiple descriptions provided to `@testset`. This is deprecated and may error in the future.")
            desc = arg
        elseif k === :(=)
            # Base's `parse_testset_args` silently appends duplicate options to the
            # `Dict` literal and lets last-wins absorb them; warn instead of erroring
            # so we still flag the redundancy without aborting expansion.
            name = _validate_testset_option(arg)
            if name === nothing
                continue # malformed option already reported via sink
            elseif name in seen_options
                push_macro_warning!(arg, "`@testset`: option `$name` provided more than once")
            else
                push!(seen_options, name)
            end
            push!(option_values, arg[2])
        else
            # Recovery: skip the unrecognized arg — Base would error here but we
            # prefer to keep the testset's body analyzable.
            push_macro_error!(arg, "`@testset`: unexpected argument")
            continue
        end
        # Base rejects a described or typed `let` form, and options there fail in
        # lowering; report every customization but keep expanding.
        JS.head(body) === :let && push_macro_error!(arg, "`@testset` with a `let` argument cannot be customized")
    end

    # Keep the values the real macro evaluates to construct the testset, so that
    # identifiers in them (e.g. loop variables interpolated into the description)
    # reach scope analysis.
    setup = SyntaxTree[]
    testsettype === nothing || push!(setup, testsettype)
    desc === nothing || push!(setup, desc)
    append!(setup, option_values)
    if JS.head(body) === :for && JS.numchildren(body) == 2
        # The real macro evaluates them per iteration, where the loop variables are
        # visible. The user-written body runs in a nested `try` scope, so its
        # assignments don't capture same-named identifiers in these values, and the
        # exception thrown by it is caught per iteration.
        iteration = _catch_test_exception(__context__,
            JL.@ast(__context__, body[2], [:let [:block] body[2]]))
        body = JL.@ast(__context__, body,
            [:for body[1]
                [:block
                    setup...
                    iteration]])
        empty!(setup)
    end

    # Wrap the body in a `let` block to reproduce the local scope the real
    # macro creates via `try`/`catch` — without it, bindings would leak into
    # the enclosing scope and sibling testsets would share names.
    scoped = JL.@ast(__context__, mc,
        [:let
            [:block]            # empty bindings list
            [:block body]])
    # The `let` form propagates the exception thrown by the body, and returns its value.
    JS.head(body) === :let && return JL.@ast(__context__, mc, [:block setup... scoped])
    JS.head(body) === :for || (scoped = _catch_test_exception(__context__, scoped))
    src = _macro_generated_source(__context__)
    return JL.@ast(__context__, src,
        [:block
            setup...
            scoped
            [:call [:top "inferencebarrier"::identifier] nothing::value]])
end

function _validate_testset_option(arg::SyntaxTree)
    if JS.numchildren(arg) != 2
        push_macro_error!(arg, "`@testset`: malformed option")
        return nothing
    end
    name = arg[1]
    if !(JS.head(name) === :identifier && has_name_val(name))
        push_macro_error!(name, "`@testset`: option name must be an identifier")
        return nothing
    end
    return name_val(name)
end

# Stub for `Base.@assume_effects`. The real macro emits `Expr(:purity)` / `Expr(:meta)`
# directives that drive effect overrides in inference; for LSP analysis these are
# irrelevant, so we just validate the setting names and route the user-written body through
# unchanged. New-style expansion preserves provenance, which the old-style macro destroys.
#
# Accepted setting names mirror `Base.compute_assumed_setting` (`base/expr.jl`).
# `:consistent_overlay` and `:nortcall` are deliberately omitted since Base does not accept
# them as standalone inputs (they are only set via the `:foldable` / `:total` shortcuts).
const _ASSUME_EFFECTS_SETTINGS = (
    "consistent", "effect_free", "nothrow", "terminates_globally", "terminates_locally",
    "notaskstate", "inaccessiblememonly", "noub", "noub_if_noinbounds", "foldable",
    "removable", "total",
)

function Base.var"@assume_effects"(__context__::BS.MacroContext)
    push_macro_error!(__context__.macrocall, "`@assume_effects`: at least one argument is required")
    return JL.@ast(__context__, __context__.macrocall, nothing::value)
end

function Base.var"@assume_effects"(
        __context__::BS.MacroContext, args::SyntaxTree...
    )
    for i in 1:length(args)-1
        _validate_assume_effect_setting(args[i])
    end
    lastex = args[end]
    if _is_recognized_assume_effect_setting(lastex)
        # Declaration form (Base's "anonymous function case"): all arguments
        # are settings, no body. The real macro emits `Expr(:meta, purity)`
        # to attach effects to the enclosing function; for LSP analysis we
        # only need a no-op placeholder.
        return JL.@ast(__context__, __context__.macrocall, nothing::value)
    end
    # `lastex` is the body — function definition, `@ccall` macrocall, or
    # call-site annotation. All three cases reduce to "return the body
    # unchanged" since we don't need to attach effect metadata.
    return JL.@ast(__context__, __context__.macrocall, lastex)
end

function _validate_assume_effect_setting(setting::SyntaxTree)
    # Base hard-errors on either of these via `compute_assumed_setting`; we report as
    # Error but let the body still flow through, since the setting only affects effect
    # metadata which the LSP analyses don't consume.
    name = _extract_assume_effect_setting_name(setting)
    if name === nothing
        push_macro_error!(setting,
            "`@assume_effects`: expected an effect setting (e.g. `:consistent`, `!:nothrow`)")
    elseif name ∉ _ASSUME_EFFECTS_SETTINGS
        push_macro_error!(setting,
            "`@assume_effects`: unrecognized effect setting `:$name`")
    end
    return nothing
end

function _is_recognized_assume_effect_setting(setting::SyntaxTree)
    name = _extract_assume_effect_setting_name(setting)
    return name !== nothing && name in _ASSUME_EFFECTS_SETTINGS
end

# Strip any number of `!` negations, then check for the symbol-literal shape
# `:foo` (an `inert` node wrapping an `Identifier`). Returns the bare name
# as a `String`, or `nothing` if the shape doesn't match.
function _extract_assume_effect_setting_name(setting::SyntaxTree)
    while JS.head(setting) === :call && JS.numchildren(setting) == 2
        op = setting[1]
        JS.head(op) === :identifier && get_name_val(op) === "!" || break
        setting = setting[2]
    end
    if JS.head(setting) === :inert && JS.numchildren(setting) >= 1
        inner = setting[1]
        if JS.head(inner) === :identifier
            return get_name_val(inner)
        end
    end
    return nothing
end

# New-style implementation of `Base.@static`. Like the real macro, the condition is
# evaluated at expansion time and only the taken branch survives — but as a new-style
# macro that branch keeps its fine-grained provenance. The condition is evaluated in
# the base syntax layer's module, matching the `__module__` JuliaLowering hands to
# old-style macros. A condition that fails to evaluate (or doesn't produce a `Bool`) is
# reported via the sink and recovered by returning the whole conditional unchanged, so
# every branch and the condition itself still reach scope analysis as a runtime
# conditional.
#
# Each dropped branch is reported via `push_inactive_code!` so editors can gray out
# code that is excluded in the current environment (and won't get completion, hover,
# diagnostics, etc.). When a branch chains further conditionals (`elseif`, right-nested
# `&&`/`||`), dropping it covers the whole remaining chain — including conditions that
# were consequently never evaluated — in one contiguous range.
#
# In EST a ternary stays `:?` (Expr conversion is what folds it into `:if`), so the
# if-like heads form one equivalence class when deciding whether to keep folding a
# selected branch, mirroring Base's `x.head === :elseif || x.head === hd` loop.
const _STATIC_IF_HEADS = (:if, :elseif, :?)
const _STATIC_COND_HEADS = (:if, :elseif, :?, :&&, :||)

function Base.var"@static"(__context__::BS.MacroContext, ex::SyntaxTree)
    mc = __context__.macrocall
    if JS.head(ex) ∉ _STATIC_COND_HEADS
        push_macro_error!(ex, "invalid `@static` macro")
        return JL.@ast(__context__, mc, ex)
    end
    x = ex
    while true
        k = JS.head(x)
        cond = _static_eval_cond(__context__, x[1])
        cond === nothing && return JL.@ast(__context__, mc, ex)
        i = xor(cond, k === :||) ? 2 : 3
        if i == 2
            JS.numchildren(x) ≥ 3 && push_inactive_code!(x[3], cond)
        else
            push_inactive_code!(x[2], cond)
            if JS.numchildren(x) < 3
                if k in _STATIC_IF_HEADS
                    return JL.@ast(__context__, mc, nothing::value)
                end
                return JL.@ast(__context__, mc, cond::value)
            end
        end
        x = x[i]
        xk = JS.head(x)
        if xk === k || (xk in _STATIC_IF_HEADS && k in _STATIC_IF_HEADS)
            continue # `elseif` chain, right-nested `&&`/`||`, or nested ternary
        end
        return JL.@ast(__context__, mc, x)
    end
end

function Base.var"@static"(__context__::BS.MacroContext, args::SyntaxTree...)
    mc = __context__.macrocall
    push_macro_error!(mc, "invalid `@static` macro")
    isempty(args) && return JL.@ast(__context__, mc, nothing::value)
    return JL.@ast(__context__, mc, [:block args...])
end

# Returns the condition's value as a `Bool`, or `nothing` (with the issue reported via
# the sink) when it cannot be statically evaluated. Like legacy `@static`, both paths
# discard macro hygiene before evaluating in the caller's base module. Native lowering
# on Julia < 1.14 avoids JuliaLowering's dependency on newer runtime APIs for closures;
# otherwise, keep JuliaLowering's support for new-style macros in the condition.
# Base lets evaluation errors propagate out of expansion; we recover per the macro issue
# contract.
function _static_eval_cond(ctx::BS.MacroContext, cond::SyntaxTree)
    sc = (ctx.macrocall::SyntaxTree).context::BS.SyntaxContext
    base_mod = (BS.base_layer(sc)::BS.ScopeLayer).mod
    val = try
        @static if VERSION >= v"1.14-"
            eval_cond = BS.fill_context(cond, BS.SyntaxContext(base_mod, sc.edition))
            JL.eval(base_mod, eval_cond)
        else
            Core.eval(base_mod, JL.est_to_expr(cond))
        end
    catch err
        msg = first(split(sprint(locked_showerror, err), '\n'))
        push_macro_error!(cond, "`@static`: failed to evaluate condition: $msg")
        return nothing
    end
    val isa Bool && return val
    push_macro_error!(cond, "`@static`: condition did not evaluate to a `Bool`")
    return nothing
end
