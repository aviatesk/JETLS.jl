# CFG-based analyses for scope-resolved syntax tree `st3`.
#
# This file implements three complementary analyses using a shared event-based CFG:
#
# 1. **Undef analysis**: determines whether local variables may be used before
#    being assigned.  The result is a three-valued status:
#    - `false`: definitely defined at all uses
#    - `true`: definitely undefined at some use
#    - `nothing`: may or may not be defined (conservative)
#
# 2. **Dead store (unused assignment) analysis**: determines whether specific
#    assignments to local variables are never read.  This is the dual of undef:
#    - undef:      entry ──(no def)──▶ use?      → undef
#    - dead store: def_i ──(no other def)──▶ use? → unreachable ⟹ dead store
#
# 3. **Unreachable-code analysis**: identifies `:block` children whose
#    recorded CFG block is unreachable from the lambda entry. The CFG
#    accurately models expression-nested control transfers, so e.g.
#    `return cnd ? @goto(fallback) : println("Return"); @label fallback; <code>`
#    correctly recognizes `<code>` as reachable via the goto edge.
#
# The key technique is placing each event in its own "event block" (not
# traditional basic blocks — each block contains at most one event).
# Event ordering is thus represented by CFG edges, allowing us to check
# reachability as a graph problem. Statements (direct children of `:block`)
# are additionally recorded with their entry/exit CFG blocks for analysis #3.
#
# Public API: `analyze_all_lambdas(ctx3, st3)` walks every `:lambda` in `st3` and returns
# the merged `(; undef_info, dead_store_info, unreachable_statements)` for all three analyses.
# The result types `UndefInfo` and `DeadStoreInfo` are also part of the public surface
# because they appear in the returned dicts.

# Per-block variable event recorded on `EventBlock.event`. `kind` is one of
# `:assign` / `:use` / `:isdefined` (a hint for CFG analysis, not a real def) /
# `:implied` (a hint from a correlated condition, which unlike `:isdefined` may
# be wrong, e.g. when a closure reassigns the condition variable) /
# `:newvar` (the scope entry of the variable, where it is undefined again, e.g.
# on every iteration of a loop body declaring it). Using a named struct rather
# than a `Tuple` keeps the field layout stable for the compiler when stored as
# an `Union{Nothing, ...}` and avoids per-push tuple boxing in `Vector{...}`
# containers below.
struct BlockEvent
    kind::Symbol
    var_id::JL.IdTag
    st::SyntaxTree
end

# Per-variable, per-block event entry stored in `LambdaCFG.var_events`.
# Same `kind` semantics as `BlockEvent`; here `block_id` identifies the
# CFG block the event was emitted into.
struct VarEvent
    kind::Symbol
    block_id::Int
    st::SyntaxTree
end

# A `:block` child statement together with the CFG blocks execution
# enters and leaves it in. Stored on `EventLinearizer.statement_blocks`
# and consumed by `analyze_unreachable!`.
struct StatementRecord
    before_block::Int
    after_block::Int
    st::SyntaxTree
end

mutable struct EventBlock
    const id::Int
    const succs::Vector{Int}
    # Event in this block (at most one per block due to emit creating new blocks).
    event::Union{Nothing, BlockEvent}
end

EventBlock(id::Int) = EventBlock(id, Int[], nothing)

const MAX_FINALLY_COPY_DEPTH = 2

# The local functions whose methods are linearized where the function is read, instead of
# where they are defined; see `collect_deferred_functions`.
struct DeferredFunctions
    # Each function mapped to the `:lambda`s of its methods.
    lambdas::Dict{JL.IdTag,Vector{SyntaxTree}}
    # The `:lambda`s in `lambdas`, which are skipped where they are defined.
    lambda_set::Set{SyntaxTree}
    # Reads of a binding that neither call it nor pass it on, e.g. in its method definitions.
    ignored_reads::Set{SyntaxTree}
    # Each function mapped to the variables that its methods, or the functions they read,
    # assign.
    assigned::Dict{JL.IdTag,Set{JL.IdTag}}
end

DeferredFunctions() = DeferredFunctions(
    Dict{JL.IdTag,Vector{SyntaxTree}}(), Set{SyntaxTree}(), Set{SyntaxTree}(),
    Dict{JL.IdTag,Set{JL.IdTag}}())

# Where a `:lambda` of a deferred local function is defined: the blocks (one per copy of an
# enclosing finally body), and the implications and active conditions there.
struct DeferredDefinition
    blocks::BitSet
    cond_implies_defined::Dict{Set{JL.IdTag},Set{JL.IdTag}}
    active_cond_vars::Vector{Set{JL.IdTag}}
end

# The blocks of a linearized `:lambda` of the deferred local function `fid`, with the blocks
# where the `:lambda` is defined.
struct DeferredRange
    blocks::UnitRange{Int}
    fid::JL.IdTag
    definition_blocks::BitSet
end

# The state of linearizing the methods of the deferred local functions in `functions`.
mutable struct DeferredState
    const functions::DeferredFunctions
    # The functions read so far, in order, and the labels where their methods are entered
    # (see `linearize_deferred_functions!`).
    const order::Vector{JL.IdTag}
    const entry_labels::Dict{JL.IdTag,Int}
    # Where each `:lambda` in `functions` is defined.
    const definitions::Dict{SyntaxTree,DeferredDefinition}
    # The functions with a read outside any `try` body, from which an exception leaving their
    # methods leaves the lambda. Includes the functions read outside any `try` body in the
    # methods of the functions in this set.
    const unhandled::Set{JL.IdTag}
    # Each function mapped to those whose methods read it outside any `try` body.
    const unhandled_readers::Dict{JL.IdTag,Set{JL.IdTag}}
    # The function whose methods are being linearized, if any.
    current::Union{Nothing,JL.IdTag}
    # The blocks from this one on are in the methods of the functions.
    first_block::Int
    const ranges::Vector{DeferredRange}
    # The blocks where the methods of each function complete normally. They have no
    # successors, but return to a read rather than leave the lambda.
    const ends::BitSet
    # The blocks ending with a call that does not return (see `allow_noreturn_optimization`).
    const noreturn_blocks::BitSet
end

DeferredState(functions::DeferredFunctions) = DeferredState(
    functions, JL.IdTag[], Dict{JL.IdTag,Int}(), Dict{SyntaxTree,DeferredDefinition}(),
    Set{JL.IdTag}(), Dict{JL.IdTag,Set{JL.IdTag}}(), nothing, typemax(Int), DeferredRange[],
    BitSet(), BitSet())

mutable struct EventLinearizer
    const blocks::Vector{EventBlock}
    current_block::Int
    const label_to_block::Dict{Int,Int}
    # `(from_block, label_id)` — resolved into edges by `cfg_finalize!`.
    const pending_gotos::Vector{Tuple{Int,Int}}
    next_label::Int
    # Maps symbolic label names (e.g. "loop-exit", "loop-cont") to CFG label IDs
    # for handling `:symbolicblock` / `:break` pairs from lowered loops, together with
    # the depth of `finally_breaks` at the `:symbolicblock`.
    const break_targets::Dict{String,Tuple{Int,Int}}
    # Maps `@label name` / `@goto name` label names to CFG label IDs. Unlike
    # `break_targets`, these are not nested — `@label`/`@goto` reference each
    # other across the whole lambda body, and forward references are resolved
    # at finalization via `pending_gotos`.
    const goto_targets::Dict{String,Int}
    # Correlated condition analysis.  Maps a set of condition BindingId
    # var_ids to the set of variables definitely assigned in the true
    # branch.  Scoped via save/restore; invalidated on reassignment.
    # E.g. `if x` records Set([x]) → {y}, `if x && z` records Set([x,z]) → {y}.
    const cond_implies_defined::Dict{Set{JL.IdTag},Set{JL.IdTag}}
    # Stack of BindingId var_id sets for conditions whose true branch we are
    # currently inside.  Used by `undef_emit_cond_implied_hints!` so that
    # nested `if a; if b; ...` lookups see the combined condition Set([a,b]).
    const active_cond_vars::Vector{Set{JL.IdTag}}
    # For each direct child of each `:block` visited during
    # linearization, record `(before_block, after_block, statement)`:
    #   - before_block: `current_block` when we start processing the child
    #   - after_block:  `current_block` after the child has been processed
    # Used by `analyze_unreachable!`: a statement is unreachable iff BOTH blocks
    # are unreachable from block 1.
    #
    # Tracking after_block (not just before_block) matters for forms like
    # `:symboliclabel`, whose own block becomes reachable via a `:symbolicgoto` edge
    # resolved at finalization, even when the preceding fall-through (before_block) is
    # unreachable.
    const statement_blocks::Vector{StatementRecord}
    # Stack of the label IDs that a `return` jumps to, consulted by `:return`. Each
    # `:tryfinally` pushes one around its try body, so that a return inside `try` routes
    # through the innermost enclosing finally — modeling the runtime semantics of "finally
    # runs before the return takes effect" — and an assignment in the try body can correctly
    # reach a use in the finally body. An inlined closure pushes the end of its body, since
    # its `return` only leaves the closure. With none, a `return` leaves the lambda.
    const return_labels::Vector{Int}
    # Stack of label IDs of the exception handlers (catch or finally blocks) whose try body
    # is being linearized. Each is pushed only around its try body, so the innermost entry
    # is where an exception thrown at the current point is caught. Consulted by `:block`.
    const active_handler_labels::Vector{Int}
    # Stack with an entry per `:tryfinally` whose try body is being linearized: the
    # `break_targets` entries of the `:break`s leaving the try body, each mapped to the label
    # of the copy of the finally body that they go through.
    const finally_breaks::Vector{Vector{Pair{Tuple{Int,Int},Int}}}
    # The number of finally bodies being linearized around the current point.
    finally_depth::Int
    # Whether `cond_implies_defined` is recorded and used. It is not in the body of a lambda
    # with `@label`s, where a jump to a label may bypass the assignments that implications
    # are recorded from, and the conditions in `active_cond_vars`.
    use_cond_implies::Bool
    # Created only for a lambda with deferred local functions.
    const deferred::Union{Nothing,DeferredState}
    function EventLinearizer(
            use_cond_implies::Bool, deferred::Union{Nothing,DeferredFunctions} = nothing
        )
        blocks = EventBlock[EventBlock(1)]
        new(blocks, 1, Dict{Int,Int}(), Tuple{Int,Int}[], 0,
            Dict{String,Tuple{Int,Int}}(), Dict{String,Int}(),
            Dict{Set{JL.IdTag},Set{JL.IdTag}}(), Set{JL.IdTag}[],
            StatementRecord[], Int[], Int[], Vector{Pair{Tuple{Int,Int},Int}}[], 0,
            use_cond_implies, isnothing(deferred) ? nothing : DeferredState(deferred))
    end
end

function cfg_new_block!(lin::EventLinearizer)
    id = length(lin.blocks) + 1
    push!(lin.blocks, EventBlock(id))
    return id
end

function cfg_switch_to_block!(lin::EventLinearizer, id::Int)
    lin.current_block = id
end

function cfg_add_edge!(lin::EventLinearizer, from::Int, to::Int)
    if !(to in lin.blocks[from].succs)
        push!(lin.blocks[from].succs, to)
    end
end

function cfg_emit_event!(lin::EventLinearizer, event_kind::Symbol, var_id::JL.IdTag, st::SyntaxTree)
    lin.blocks[lin.current_block].event = BlockEvent(event_kind, var_id, st)
    # Create a new block to ensure proper ordering.
    # This allows the path-based analysis to track intra-block event order:
    # `x = 1; println(x)` becomes BB1(assign) → BB2(use), so the analysis
    # correctly detects that all paths to use go through assignment.
    next_block = cfg_new_block!(lin)
    cfg_add_edge!(lin, lin.current_block, next_block)
    cfg_switch_to_block!(lin, next_block)
end

function cfg_make_label!(lin::EventLinearizer)
    return lin.next_label += 1
end

function cfg_emit_label!(lin::EventLinearizer, label_id::Int)
    block_id = cfg_new_block!(lin)
    lin.label_to_block[label_id] = block_id
    cfg_add_edge!(lin, lin.current_block, block_id)
    cfg_switch_to_block!(lin, block_id)
    return block_id
end

function cfg_emit_goto!(lin::EventLinearizer, label_id::Int)
    push!(lin.pending_gotos, (lin.current_block, label_id))
    unreachable = cfg_new_block!(lin)
    cfg_switch_to_block!(lin, unreachable)
end

function cfg_emit_gotoifnot!(lin::EventLinearizer, false_label::Int)
    true_block = cfg_new_block!(lin)
    cfg_add_edge!(lin, lin.current_block, true_block)
    push!(lin.pending_gotos, (lin.current_block, false_label))
    cfg_switch_to_block!(lin, true_block)
end

# Add a jump from the current block to the `break_targets` entry `target`. If it leaves the
# try body of a `:tryfinally`, the jump goes through its finally body, as lowering does.
function cfg_add_break_goto!(lin::EventLinearizer, target::Tuple{Int,Int})
    (exit_label, depth) = target
    if depth < length(lin.finally_breaks)
        breaks = last(lin.finally_breaks)
        i = findfirst(((t, _),) -> t == target, breaks)
        if isnothing(i)
            label = cfg_make_label!(lin)
            push!(breaks, target => label)
        else
            label = breaks[i].second
        end
        push!(lin.pending_gotos, (lin.current_block, label))
    else
        push!(lin.pending_gotos, (lin.current_block, exit_label))
    end
end

function cfg_finalize!(lin::EventLinearizer)
    for (from_block, label_id) in lin.pending_gotos
        if haskey(lin.label_to_block, label_id)
            to_block = lin.label_to_block[label_id]
            cfg_add_edge!(lin, from_block, to_block)
        end
    end
end

function cfg_get_or_create_goto_label!(lin::EventLinearizer, name::String)
    existing = get(lin.goto_targets, name, nothing)
    isnothing(existing) || return existing
    label_id = cfg_make_label!(lin)
    lin.goto_targets[name] = label_id
    return label_id
end

# Save/restore for correlated condition implications.  Used to scope
# implications to the branch where they are recorded: implications
# created inside a conditional branch are discarded on exit, while
# invalidations (deletions due to condition-variable reassignment)
# are preserved across scopes.
function undef_save_cond_implied(lin::EventLinearizer)
    return copy(lin.cond_implies_defined)
end

function undef_restore_cond_implied!(
        lin::EventLinearizer, saved::Dict{Set{JL.IdTag},Set{JL.IdTag}};
        lift_with::Union{Nothing, Set{JL.IdTag}}=nothing
    )
    # Lift implications by combining with the outer condition.  Handles both
    # new keys (added during scope) and extended values (delta of existing keys).
    # E.g. if inside `if a`'s true branch we recorded Set([b]) → {y},
    # lift it to Set([a,b]) → {y} in the outer scope.
    lifted = Pair{Set{JL.IdTag}, Set{JL.IdTag}}[]
    if !isnothing(lift_with)
        for (key, implied) in lin.cond_implies_defined
            if !haskey(saved, key)
                push!(lifted, union(key, lift_with) => implied)
            else
                delta = setdiff(implied, saved[key])
                if !isempty(delta)
                    push!(lifted, union(key, lift_with) => delta)
                end
            end
        end
    end
    # Propagate invalidations: keys present in `saved` but deleted during
    # the scope must stay deleted after restore.
    for key in collect(keys(saved))
        haskey(lin.cond_implies_defined, key) || delete!(saved, key)
    end
    empty!(lin.cond_implies_defined)
    merge!(lin.cond_implies_defined, saved)
    for (lifted_key, implied) in lifted
        existing = get(lin.cond_implies_defined, lifted_key, nothing)
        lin.cond_implies_defined[lifted_key] =
            isnothing(existing) ? implied : union(existing, implied)
    end
end

# Walk the top-level operands of a condition expression, unwrapping
# EST `:block` wrappers and descending through `&&` chains (all
# operands must be true in the true branch).
function for_each_cond_operand(@specialize(callback), cond::SyntaxTree)
    traverse(cond) do node::SyntaxTree
        k = JS.head(node)
        if k == :&& || (k == :block && JS.numchildren(node) == 1)
            return # descend into children
        end
        callback(node)
        return traversal_no_recurse
    end
end

function undef_is_not_call(ctx3::JL.VariableAnalysisContext, cond::SyntaxTree)
    JS.head(cond) == :call || return false
    JS.numchildren(cond) == 2 || return false
    func = cond[1]
    JS.head(func) == :bindingid || return false
    binfo = JL.get_binding(ctx3, var_id(func))
    return binfo.kind === :global && binfo.name == "!"
end

function undef_emit_isdefined_hint!(
        lin::EventLinearizer, arg::SyntaxTree, candidates::Set{JL.IdTag}
    )
    JS.head(arg) == :bindingid || return
    vid = var_id(arg)
    vid in candidates && cfg_emit_event!(lin, :isdefined, vid, arg)
end

# Emit `:isdefined` hints for condition branches where `@isdefined(var)` is true.
function undef_emit_isdefined_hints!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext,
        cond::SyntaxTree, candidates::Set{JL.IdTag}, branch_value::Bool
    )
    k = JS.head(cond)
    if k == :block && JS.numchildren(cond) == 1
        undef_emit_isdefined_hints!(lin, ctx3, cond[1], candidates, branch_value)
    elseif undef_is_not_call(ctx3, cond)
        undef_emit_isdefined_hints!(lin, ctx3, cond[2], candidates, !branch_value)
    elseif branch_value && k == :&&
        for child in JS.children(cond)
            undef_emit_isdefined_hints!(lin, ctx3, child, candidates, true)
        end
    elseif !branch_value && k == :||
        for child in JS.children(cond)
            undef_emit_isdefined_hints!(lin, ctx3, child, candidates, false)
        end
    elseif branch_value && k == :isdefined && JS.numchildren(cond) >= 1
        undef_emit_isdefined_hint!(lin, cond[1], candidates)
    end
end

# Collect all BindingId var_ids asserted true by a condition.
# Returns `true` if every operand is a BindingId (for recording),
# `false` otherwise (lookup still uses the collected ids).
function undef_cond_binding_ids!(result::Vector{JL.IdTag}, cond::SyntaxTree)
    all_bindings = Ref(true)
    for_each_cond_operand(cond) do operand::SyntaxTree
        if JS.head(operand) == :bindingid
            push!(result, var_id(operand))
        else
            all_bindings[] = false
        end
    end
    return all_bindings[]
end

# Extract the variable id from a direct definition node (`=` or `function_decl`).
# Returns `nothing` when the node is not a definition or the LHS is not a BindingId.
# This is the single source of truth for "what counts as a local variable definition"
# used by both event linearization and correlated condition recording.
function undef_direct_assign_var_id(node::SyntaxTree)
    k = JS.head(node)
    if (k == :(=) || k == :function_decl) && JS.numchildren(node) >= 1
        lhs = node[1]
        if JS.head(lhs) == :bindingid
            return var_id(lhs)
        end
    end
    return nothing
end

# Collect variables that are definitely assigned (direct top-level assignments)
# in a branch. Only considers assignments at the top level of `:block` nodes and of
# `:tryfinally` nodes, whose children all run whenever they complete normally, not
# those nested inside conditionals/loops.
function undef_collect_branch_direct_assigns(
        branch::SyntaxTree, candidates::Set{JL.IdTag}
    )
    result = Set{JL.IdTag}()
    undef_scan_direct_assigns!(result, branch, candidates)
    return result
end

# Whether `node` contains a `@label` of the enclosing lambda. The labels of `:break` and
# `:symbolicblock` only name the blocks that `break` leaves.
function undef_has_symboliclabel(node::SyntaxTree)
    k = JS.head(node)
    k == :symboliclabel && return true
    (JS.is_leaf(node) || k == :lambda) && return false
    for (i, child) in enumerate(JS.children(node))
        i == 1 && (k == :break || k == :symbolicblock) && continue
        undef_has_symboliclabel(child) && return true
    end
    return false
end

function undef_scan_direct_assigns!(
        result::Set{JL.IdTag}, node::SyntaxTree, candidates::Set{JL.IdTag}
    )
    var_id = undef_direct_assign_var_id(node)
    if !isnothing(var_id)
        if var_id in candidates
            push!(result, var_id)
        end
    elseif JS.head(node) == :block || JS.head(node) == :tryfinally
        for child in JS.children(node)
            undef_scan_direct_assigns!(result, child, candidates)
        end
    end
    nothing
end

# Invalidate all condition implications that depend on a reassigned variable.
function undef_invalidate_cond_implies!(lin::EventLinearizer, var_id::JL.IdTag)
    isempty(lin.cond_implies_defined) && return
    for key in collect(keys(lin.cond_implies_defined))
        if var_id in key
            delete!(lin.cond_implies_defined, key)
        end
    end
end

# Emit `:implied` hints for variables implied by correlated conditions.
# Extracts all BindingId operands asserted true by the condition and checks
# if any recorded implication key is a subset.
function undef_emit_cond_implied_hints!(
        lin::EventLinearizer, cond::SyntaxTree, candidates::Set{JL.IdTag}
    )
    lin.use_cond_implies || return
    isempty(lin.cond_implies_defined) && return
    cond_vars = JL.IdTag[]
    undef_cond_binding_ids!(cond_vars, cond)
    # Include enclosing conditions from the active stack so that
    # nested `if a; if b; ...` sees the combined Set([a,b]).
    for active_key in lin.active_cond_vars
        union!(cond_vars, active_key)
    end
    isempty(cond_vars) && return
    cond_key = Set{JL.IdTag}(cond_vars)
    for (key, implied) in lin.cond_implies_defined
        key ⊆ cond_key || continue
        for var_id in implied
            if var_id in candidates
                cfg_emit_event!(lin, :implied, var_id, cond)
            end
        end
    end
end

# Record which variables are definitely assigned in the true branch of a condition.
# Both `if x` (key = Set([x])) and `if x && z` (key = Set([x,z])) are handled uniformly.
function undef_record_cond_implies!(
        lin::EventLinearizer, cond_key::Union{Nothing, Set{JL.IdTag}},
        direct_assigns::Set{JL.IdTag}
    )
    lin.use_cond_implies || return
    isnothing(cond_key) && return
    isempty(direct_assigns) && return
    existing = get(lin.cond_implies_defined, cond_key, nothing)
    lin.cond_implies_defined[cond_key] =
        isnothing(existing) ? direct_assigns : union(existing, direct_assigns)
end

function linearize_cfg_events!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext, ex3::SyntaxTree,
        candidates::Set{JL.IdTag}, allow_noreturn_optimization::Vector{Symbol}
    )
    k = JS.head(ex3)

    if k == :bindingid
        vid = var_id(ex3)
        if vid in candidates
            cfg_emit_event!(lin, :use, vid, ex3)
            cfg_branch_to_deferred_function!(lin, vid, ex3)
        end

    elseif k == :symbolicblock
        label_node = ex3[1]
        label_name = name_val(label_node)
        exit_label = cfg_make_label!(lin)
        # Save and set the break target for this label (handles nesting)
        outer_target = get(lin.break_targets, label_name, nothing)
        lin.break_targets[label_name] = (exit_label, length(lin.finally_breaks))
        if JS.numchildren(ex3) >= 2
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
        end
        if isnothing(outer_target)
            delete!(lin.break_targets, label_name)
        else
            lin.break_targets[label_name] = outer_target
        end
        cfg_emit_label!(lin, exit_label)

    elseif k == :break
        # Process value child if present (break label value)
        if JS.numchildren(ex3) >= 2
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
        end
        # Emit goto to matching symbolicblock exit if label is known
        if JS.numchildren(ex3) >= 1 && JS.head(ex3[1]) == :symboliclabel
            label_name = name_val(ex3[1])
            target = get(lin.break_targets, label_name, nothing)
            if !isnothing(target)
                cfg_add_break_goto!(lin, target)
                cfg_switch_to_block!(lin, cfg_new_block!(lin))
                return
            end
        end
        unreachable = cfg_new_block!(lin)
        cfg_switch_to_block!(lin, unreachable)

    elseif k == :symboliclabel
        # `@label name` — register a CFG label at the current position so any
        # `:symbolicgoto` referencing this name (forward or backward) can
        # land here. At `st3` this node is a leaf; the name lives on `name_val`.
        label_id = cfg_get_or_create_goto_label!(lin, name_val(ex3))
        cfg_emit_label!(lin, label_id)

    elseif k == :symbolicgoto
        # `@goto name` — unconditional jump to the matching `:symboliclabel`.
        # Forward references work because `pending_gotos` is resolved later in
        # `cfg_finalize!`.
        label_id = cfg_get_or_create_goto_label!(lin, name_val(ex3))
        cfg_emit_goto!(lin, label_id)

    elseif JS.is_leaf(ex3) || JL.is_quoted(ex3)
        # Nothing to do

    elseif k == :(=)
        # Process RHS first
        linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
        # Then record assignment
        lhs = ex3[1]
        if JS.head(lhs) == :bindingid
            vid = var_id(lhs)
            if vid in candidates
                cfg_emit_event!(lin, :assign, vid, lhs)
            end
            undef_invalidate_cond_implies!(lin, vid)
        end

    elseif k == :function_decl
        # Process the RHS first (method_defs)
        for i in 2:JS.numchildren(ex3)
            linearize_cfg_events!(lin, ctx3, ex3[i], candidates, allow_noreturn_optimization)
        end
        # Then emit the assign event for the function name
        lhs = ex3[1]
        if JS.head(lhs) == :bindingid
            vid = var_id(lhs)
            if vid in candidates
                cfg_emit_event!(lin, :assign, vid, lhs)
            end
            undef_invalidate_cond_implies!(lin, vid)
        end

    elseif k == :isdefined
        # @isdefined(var) checks if var is defined but doesn't actually use it
        # (won't cause UndefVarError), so don't emit use event for the BindingId inside

    elseif k == :lambda
        deferred = lin.deferred
        if !isnothing(deferred) && ex3 in deferred.functions.lambda_set
            record_deferred_definition!(lin, deferred, ex3)
        else
            linearize_closure!(lin, ctx3, ex3, candidates, allow_noreturn_optimization)
        end

    elseif k == :local
        # Scope resolution places these at the start of each scope, so entering the
        # scope again, e.g. in the next iteration of a loop, makes a fresh binding.
        if JS.numchildren(ex3) >= 1 && JS.head(ex3[1]) == :bindingid
            vid = var_id(ex3[1])
            vid in candidates && cfg_emit_event!(lin, :newvar, vid, ex3)
        end

    elseif k == :decl
        # decl nodes: the BindingId is declaration, not use; only visit type expression
        if JS.numchildren(ex3) >= 2
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
        end

    elseif k == :if || k == :elseif
        else_branch = JS.numchildren(ex3) >= 3 ? ex3[3] : nothing
        linearize_if!(lin, ctx3, ex3[1], ex3[2], else_branch, candidates, allow_noreturn_optimization)

    elseif k == :&& || k == :||
        # `a && b && c` runs as `if a && b; c; else false; end` and `a || b || c` as
        # `if a || b; true; else c; end`.
        ex3 = JL.flatten_ex(ex3)
        n = JS.numchildren(ex3)
        if n == 1
            linearize_cfg_events!(lin, ctx3, ex3[1], candidates, allow_noreturn_optimization)
        elseif n > 1
            # An `&&`/`||` of this kind, so that `linearize_cond_branch!` evaluates an
            # operand of the other kind, or a block ending in one, as a value.
            x1 = ex3[1]
            if JS.head(x1) == :block && JS.numchildren(x1) >= 1
                x1 = x1[end]
            end
            cond = n == 2 && JS.head(x1) ∉ (:&&, :||) ? ex3[1] :
                BS.@mknode(ex3; children=collect(ex3[1:end-1]))
            if k == :&&
                linearize_if!(lin, ctx3, cond, ex3[end], nothing, candidates, allow_noreturn_optimization)
            else
                linearize_if!(lin, ctx3, cond, nothing, ex3[end], candidates, allow_noreturn_optimization)
            end
        end

    elseif k == :_while
        top_label = cfg_make_label!(lin)
        end_label = cfg_make_label!(lin)

        cfg_emit_label!(lin, top_label)
        cond = ex3[1]
        if !(JS.head(cond) === :value && cond.value === true)
            linearize_cond_branch!(lin, ctx3, cond, end_label, candidates, allow_noreturn_optimization)
        end
        let saved = undef_save_cond_implied(lin)
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
            undef_restore_cond_implied!(lin, saved)
        end
        cfg_emit_goto!(lin, top_label)
        cfg_emit_label!(lin, end_label)

    elseif k == :_do_while
        top_label = cfg_make_label!(lin)
        end_label = cfg_make_label!(lin)

        cfg_emit_label!(lin, top_label)
        let saved = undef_save_cond_implied(lin)
            linearize_cfg_events!(lin, ctx3, ex3[1], candidates, allow_noreturn_optimization)
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
            undef_restore_cond_implied!(lin, saved)
        end
        cfg_emit_gotoifnot!(lin, end_label)
        cfg_emit_goto!(lin, top_label)
        cfg_emit_label!(lin, end_label)

    elseif k == :trycatchelse
        catch_label = cfg_make_label!(lin)
        end_label = cfg_make_label!(lin)

        # Try block can throw at any point
        cfg_emit_gotoifnot!(lin, catch_label)
        push!(lin.active_handler_labels, catch_label)
        let saved = undef_save_cond_implied(lin)
            linearize_cfg_events!(lin, ctx3, ex3[1], candidates, allow_noreturn_optimization)
            undef_restore_cond_implied!(lin, saved)
        end
        pop!(lin.active_handler_labels)
        # The `else` block runs only when the try body completes normally, and exceptions
        # thrown from it are not caught by this `catch`.
        if JS.numchildren(ex3) >= 3
            cfg_emit_exception_edge!(lin)
            let saved = undef_save_cond_implied(lin)
                linearize_cfg_events!(lin, ctx3, ex3[3], candidates, allow_noreturn_optimization)
                undef_restore_cond_implied!(lin, saved)
            end
        end
        cfg_emit_goto!(lin, end_label)

        cfg_emit_label!(lin, catch_label)
        cfg_emit_exception_edge!(lin)
        let saved = undef_save_cond_implied(lin)
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
            undef_restore_cond_implied!(lin, saved)
        end

        cfg_emit_label!(lin, end_label)

    elseif k == :tryfinally
        # The dynamic scope of e.g. `@with` is evaluated before the handler is entered.
        if JS.numchildren(ex3) >= 3
            linearize_cfg_events!(lin, ctx3, ex3[3], candidates, allow_noreturn_optimization)
        end
        finally_label = cfg_make_label!(lin)
        return_label = cfg_make_label!(lin)
        end_label = cfg_make_label!(lin)

        cfg_emit_gotoifnot!(lin, finally_label)
        # `return_labels` is consulted by `:return` (and only spans the try body
        # — `pop!` happens before linearizing the finally body so a `return` inside
        # `finally` is not redirected back to itself).
        push!(lin.return_labels, return_label)
        push!(lin.finally_breaks, Pair{Tuple{Int,Int},Int}[])
        push!(lin.active_handler_labels, finally_label)
        let saved = undef_save_cond_implied(lin)
            linearize_cfg_events!(lin, ctx3, ex3[1], candidates, allow_noreturn_optimization)
            undef_restore_cond_implied!(lin, saved)
        end
        pop!(lin.active_handler_labels)
        breaks = pop!(lin.finally_breaks)
        pop!(lin.return_labels)

        # Like lowering, linearize the finally body twice, since only the normal completion
        # of the try body continues after the statement. The other copy is entered at
        # `finally_label` by exceptions, which are rethrown to the enclosing handler after
        # it, or leave the lambda when there is none. Unlike lowering, the body is linearized
        # once more for the `return`s routed to `return_label`, which continue to the next
        # label in `return_labels` after it, or leave the lambda when there is none, and for
        # each target of the `break`s leaving the try body, so that only those `break`s
        # continue to the target.
        # The copies multiply with the nesting of `try`/`finally` in finally bodies, so a
        # finally body nested in `MAX_FINALLY_COPY_DEPTH` others is linearized only once,
        # entered by every way of leaving the try body and continuing to all of them.
        separate_copies = lin.finally_depth < MAX_FINALLY_COPY_DEPTH
        lin.finally_depth += 1
        saved = undef_save_cond_implied(lin)
        if separate_copies
            cfg_emit_exception_edge!(lin)
            linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
            after_normal = undef_save_cond_implied(lin)
            cfg_emit_goto!(lin, end_label)
            copy!(lin.cond_implies_defined, saved)
        end

        cfg_emit_label!(lin, finally_label)
        has_return = any(((_, label),) -> label == return_label, lin.pending_gotos)
        if !separate_copies
            lin.label_to_block[return_label] = lin.current_block
            for (_, label) in breaks
                lin.label_to_block[label] = lin.current_block
            end
        end
        cfg_emit_exception_edge!(lin)
        linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
        if !separate_copies
            push!(lin.pending_gotos, (lin.current_block, end_label))
            for (target, _) in breaks
                cfg_add_break_goto!(lin, target)
            end
            if has_return && !isempty(lin.return_labels)
                push!(lin.pending_gotos, (lin.current_block, last(lin.return_labels)))
            end
            # An uncaught exception, or a `return` with no label to continue to, leaves the
            # lambda, as the end of the separate copy does when nothing follows it.
            if isempty(lin.active_handler_labels) || (has_return && isempty(lin.return_labels))
                cfg_add_edge!(lin, lin.current_block, cfg_new_block!(lin))
            end
        end
        if !isempty(lin.active_handler_labels)
            push!(lin.pending_gotos, (lin.current_block, last(lin.active_handler_labels)))
        end
        if separate_copies
            if has_return
                copy!(lin.cond_implies_defined, saved)
                cfg_switch_to_block!(lin, cfg_new_block!(lin))
                cfg_emit_label!(lin, return_label)
                cfg_emit_exception_edge!(lin)
                linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
                if !isempty(lin.return_labels)
                    push!(lin.pending_gotos, (lin.current_block, last(lin.return_labels)))
                end
            end
            for (target, label) in breaks
                copy!(lin.cond_implies_defined, saved)
                cfg_switch_to_block!(lin, cfg_new_block!(lin))
                cfg_emit_label!(lin, label)
                cfg_emit_exception_edge!(lin)
                linearize_cfg_events!(lin, ctx3, ex3[2], candidates, allow_noreturn_optimization)
                cfg_add_break_goto!(lin, target)
            end
            copy!(lin.cond_implies_defined, after_normal)
        end
        lin.finally_depth -= 1
        cfg_switch_to_block!(lin, cfg_new_block!(lin))

        cfg_emit_label!(lin, end_label)

    elseif k == :return
        if JS.numchildren(ex3) >= 1
            linearize_cfg_events!(lin, ctx3, ex3[1], candidates, allow_noreturn_optimization)
            # The value may throw after an assignment in it, which the exception edge after the
            # statement cannot model, since that point is unreachable.
            cfg_emit_exception_edge!(lin)
        end
        if isempty(lin.return_labels)
            # Same pattern as `cfg_emit_goto!`, no-target `:break`, noreturn-call branch:
            # phantom has no incoming edges, so post-return code is unreachable.
            unreachable = cfg_new_block!(lin)
            cfg_switch_to_block!(lin, unreachable)
        else
            # `return` inside `try` runs the enclosing `finally` first, so route the edge
            # through it — otherwise an assignment preceding the return looks dead. In an
            # inlined closure, it continues after the closure.
            cfg_emit_goto!(lin, last(lin.return_labels))
        end

    elseif k == :block
        for child in JS.children(ex3)
            linearize_statement!(lin, ctx3, child, candidates, allow_noreturn_optimization)
        end

    else # Default: process all children
        for child in JS.children(ex3)
            linearize_cfg_events!(lin, ctx3, child, candidates, allow_noreturn_optimization)
        end

        if !isempty(allow_noreturn_optimization) &&
                is_noreturn_call(ctx3, ex3, allow_noreturn_optimization)
            deferred = lin.deferred
            isnothing(deferred) || push!(deferred.noreturn_blocks, lin.current_block)
            unreachable = cfg_new_block!(lin)
            cfg_switch_to_block!(lin, unreachable)
        end
    end
end

function linearize_if!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext, cond::SyntaxTree,
        then_branch::Union{Nothing,SyntaxTree}, else_branch::Union{Nothing,SyntaxTree},
        candidates::Set{JL.IdTag}, allow_noreturn_optimization::Vector{Symbol}
    )
    end_label = cfg_make_label!(lin)
    else_label = cfg_make_label!(lin)

    linearize_cond_branch!(lin, ctx3, cond, else_label, candidates, allow_noreturn_optimization)

    # Special case: if the condition implies @isdefined(var), the var is
    # definitely defined on that branch. This handles direct
    # `if @isdefined(var)`, `if ... && @isdefined(var)`, and negated
    # conditions like `if !(@isdefined(var)); ...; else ...`.
    undef_emit_isdefined_hints!(lin, ctx3, cond, candidates, true)

    undef_emit_cond_implied_hints!(lin, cond, candidates)

    cond_vars = JL.IdTag[]
    all_bindings = undef_cond_binding_ids!(cond_vars, cond)
    cond_key = (all_bindings && !isempty(cond_vars)) ? Set{JL.IdTag}(cond_vars) : nothing

    isnothing(cond_key) || push!(lin.active_cond_vars, cond_key)
    let saved = undef_save_cond_implied(lin)
        if !isnothing(then_branch)
            linearize_cfg_events!(lin, ctx3, then_branch, candidates, allow_noreturn_optimization)
        end
        undef_restore_cond_implied!(lin, saved; lift_with=cond_key)
    end
    isnothing(cond_key) || pop!(lin.active_cond_vars)

    # Record implications AFTER restore so they live in the outer scope.
    if !isnothing(then_branch)
        undef_record_cond_implies!(lin, cond_key, undef_collect_branch_direct_assigns(then_branch, candidates))
    end

    cfg_emit_goto!(lin, end_label)

    cfg_emit_label!(lin, else_label)
    undef_emit_isdefined_hints!(lin, ctx3, cond, candidates, false)
    let saved = undef_save_cond_implied(lin)
        if !isnothing(else_branch)
            linearize_cfg_events!(lin, ctx3, else_branch, candidates, allow_noreturn_optimization)
        end
        undef_restore_cond_implied!(lin, saved)
    end

    cfg_emit_label!(lin, end_label)
end

# Linearize a direct child `st` of a `:block`, recording it as a "statement" tagged with both
# the block where execution would arrive at it (before) and the block execution leaves it
# in (after). Used by reachability-based unreachable analysis: a statement is reachable iff
# EITHER block is reachable from the entry. Tracking the after-block matters for forms like
# `:symboliclabel` whose own block becomes reachable only via a `:symbolicgoto` edge resolved
# at finalization, even though fall-through from the previous statement is unreachable.
function linearize_statement!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext, st::SyntaxTree,
        candidates::Set{JL.IdTag}, allow_noreturn_optimization::Vector{Symbol}
    )
    before_block = lin.current_block
    linearize_cfg_events!(lin, ctx3, st, candidates, allow_noreturn_optimization)
    push!(lin.statement_blocks, StatementRecord(before_block, lin.current_block, st))
    # Inside a `try` body, model "exception thrown between statements escapes
    # to the enclosing handler" by branching to the innermost active catch or
    # finally at every statement boundary. Combined with the entry-bypass
    # `gotoifnot` of `:trycatchelse` and `:tryfinally`, and the same branch at
    # the start of their `catch`, `else` and `finally` bodies, this covers
    # exception escape at every point in the try body.
    cfg_emit_exception_edge!(lin)
end

function cfg_emit_exception_edge!(lin::EventLinearizer)
    if !isempty(lin.active_handler_labels)
        cfg_emit_gotoifnot!(lin, last(lin.active_handler_labels))
    end
end

# Linearize the condition `cond` of a branch to `false_label`, continuing where it holds.
# Like lowering, each operand of `&&` and `||` branches directly, so later operands are
# evaluated only if the earlier ones do not decide the branch.
function linearize_cond_branch!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext, cond::SyntaxTree,
        false_label::Int, candidates::Set{JL.IdTag}, allow_noreturn_optimization::Vector{Symbol}
    )
    k = JS.head(cond)
    if k == :block && JS.numchildren(cond) >= 1 && JS.head(cond[end]) in (:&&, :||)
        # The last statement decides the branch.
        for i in 1:JS.numchildren(cond)-1
            linearize_statement!(lin, ctx3, cond[i], candidates, allow_noreturn_optimization)
        end
        before_block = lin.current_block
        linearize_cond_branch!(
            lin, ctx3, cond[end], false_label, candidates, allow_noreturn_optimization)
        push!(lin.statement_blocks, StatementRecord(before_block, lin.current_block, cond[end]))
    elseif k == :&&
        for operand in JS.children(JL.flatten_ex(cond))
            linearize_cfg_events!(lin, ctx3, operand, candidates, allow_noreturn_optimization)
            cfg_emit_exception_edge!(lin) # as between statements
            cfg_emit_gotoifnot!(lin, false_label)
            undef_emit_isdefined_hints!(lin, ctx3, operand, candidates, true)
        end
    elseif k == :||
        cond = JL.flatten_ex(cond)
        true_label = cfg_make_label!(lin)
        for (i, operand) in enumerate(JS.children(cond))
            linearize_cfg_events!(lin, ctx3, operand, candidates, allow_noreturn_optimization)
            cfg_emit_exception_edge!(lin) # as between statements
            if i < JS.numchildren(cond)
                next_label = cfg_make_label!(lin)
                cfg_emit_gotoifnot!(lin, next_label)
                undef_emit_isdefined_hints!(lin, ctx3, operand, candidates, true)
                cfg_emit_goto!(lin, true_label)
                cfg_emit_label!(lin, next_label)
                undef_emit_isdefined_hints!(lin, ctx3, operand, candidates, false)
            else
                cfg_emit_gotoifnot!(lin, false_label)
                undef_emit_isdefined_hints!(lin, ctx3, operand, candidates, true)
            end
        end
        JS.numchildren(cond) == 0 && cfg_emit_goto!(lin, false_label)
        cfg_emit_label!(lin, true_label)
    else
        linearize_cfg_events!(lin, ctx3, cond, candidates, allow_noreturn_optimization)
        cfg_emit_exception_edge!(lin) # as between statements
        cfg_emit_gotoifnot!(lin, false_label)
    end
end

# Linearize the body of the closure `lambda` for the variables it captures from the enclosing
# lambda. Since it is unknown whether the closure runs, the body is in a branch that may skip
# it.
function linearize_closure!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext, lambda::SyntaxTree,
        candidates::Set{JL.IdTag}, allow_noreturn_optimization::Vector{Symbol}
    )
    JS.numchildren(lambda) >= 4 || return
    nested_lb = JL.lambda_bindings(lambda[1])
    any(is_capt && id in candidates for (id, is_capt) in nested_lb.locals_capt) || return
    skip_label = cfg_make_label!(lin)
    cfg_emit_gotoifnot!(lin, skip_label)
    push!(lin.return_labels, skip_label)
    # The closure's `@label`s are separate from the enclosing lambda's ones.
    outer_goto_targets = copy(lin.goto_targets)
    empty!(lin.goto_targets)
    outer_use_cond_implies = lin.use_cond_implies
    lin.use_cond_implies = !undef_has_symboliclabel(lambda[4])
    # A jump in the enclosing code may have bypassed what its implications and the
    # conditions in `active_cond_vars` assume, so a closure that uses implications
    # starts without them. Since the closure does not track their invalidations,
    # they are also dropped afterwards.
    fresh = !outer_use_cond_implies && lin.use_cond_implies
    outer_active_cond_vars = copy(lin.active_cond_vars)
    let saved = undef_save_cond_implied(lin)
        if fresh
            empty!(lin.cond_implies_defined)
            empty!(lin.active_cond_vars)
        end
        linearize_cfg_events!(lin, ctx3, lambda[4], candidates, allow_noreturn_optimization)
        fresh && empty!(lin.cond_implies_defined)
        undef_restore_cond_implied!(lin, saved)
    end
    copy!(lin.active_cond_vars, outer_active_cond_vars)
    lin.use_cond_implies = outer_use_cond_implies
    copy!(lin.goto_targets, outer_goto_targets)
    pop!(lin.return_labels)
    cfg_emit_label!(lin, skip_label)
end

# Branch from the current block to the methods of the deferred local function `fid`, if
# `read` may call it or pass it on.
function cfg_branch_to_deferred_function!(
        lin::EventLinearizer, fid::JL.IdTag, read::SyntaxTree
    )
    deferred = lin.deferred
    isnothing(deferred) && return
    functions = deferred.functions
    haskey(functions.lambdas, fid) || return
    read in functions.ignored_reads && return
    label = get(deferred.entry_labels, fid, nothing)
    if isnothing(label)
        label = deferred.entry_labels[fid] = cfg_make_label!(lin)
        push!(deferred.order, fid)
    end
    if isempty(lin.active_handler_labels)
        reader = deferred.current
        if isnothing(reader)
            push!(deferred.unhandled, fid)
        else
            push!(get!(Set{JL.IdTag}, deferred.unhandled_readers, fid), reader)
        end
    end
    cfg_emit_gotoifnot!(lin, label)
    # The methods may run from here on, reassigning the variables of the implications.
    for assigned in functions.assigned[fid]
        undef_invalidate_cond_implies!(lin, assigned)
    end
end

function record_deferred_definition!(
        lin::EventLinearizer, deferred::DeferredState, lambda::SyntaxTree
    )
    def = get(deferred.definitions, lambda, nothing)
    if isnothing(def)
        deferred.definitions[lambda] = DeferredDefinition(BitSet((lin.current_block,)),
            copy(lin.cond_implies_defined), copy(lin.active_cond_vars))
    else
        push!(def.blocks, lin.current_block)
        empty!(def.cond_implies_defined)
        empty!(def.active_cond_vars)
    end
end

# Linearize the methods of the deferred local functions read so far, after the enclosing code.
# Each function's methods are linearized once and entered from every read of it. They do not
# continue back to the reads: an execution entering from one read could otherwise continue
# after another one, bypassing the assignments in between.
function linearize_deferred_functions!(
        lin::EventLinearizer, ctx3::JL.VariableAnalysisContext,
        candidates::Set{JL.IdTag}, allow_noreturn_optimization::Vector{Symbol}
    )
    deferred = lin.deferred
    (isnothing(deferred) || isempty(deferred.order)) && return
    nstatements = length(lin.statement_blocks)
    deferred.first_block = length(lin.blocks) + 1
    i = 0
    # The methods may read functions not read before, which are appended to `order`.
    while i < length(deferred.order)
        i += 1
        fid = deferred.order[i]
        deferred.current = fid
        cfg_switch_to_block!(lin, cfg_new_block!(lin))
        cfg_emit_label!(lin, deferred.entry_labels[fid])
        for lambda in deferred.functions.lambdas[fid]
            # As when the methods were linearized where they are defined, the implications
            # there are assumed to hold.
            def = get(deferred.definitions, lambda, nothing)
            if isnothing(def)
                empty!(lin.cond_implies_defined)
                empty!(lin.active_cond_vars)
            else
                copy!(lin.cond_implies_defined, def.cond_implies_defined)
                copy!(lin.active_cond_vars, def.active_cond_vars)
            end
            first_block = length(lin.blocks) + 1
            linearize_closure!(lin, ctx3, lambda, candidates, allow_noreturn_optimization)
            push!(deferred.ranges, DeferredRange(first_block:length(lin.blocks), fid,
                isnothing(def) ? BitSet() : def.blocks))
        end
        push!(deferred.ends, lin.current_block)
    end
    deferred.current = nothing
    changed = true
    while changed
        changed = false
        for (fid, readers) in deferred.unhandled_readers
            if fid ∉ deferred.unhandled && any(in(deferred.unhandled), readers)
                push!(deferred.unhandled, fid)
                changed = true
            end
        end
    end
    # The analysis of the methods' own lambdas reports their unreachable statements.
    resize!(lin.statement_blocks, nstatements)
end

# Whether the use in `block` can be reported given `visited`, the blocks that an execution
# from the entry reaches while the variable is undefined. A use in a method of a deferred
# local function is reported only if the variable may also be undefined where the method is
# defined: a read enters every method of the function, including those defined after the
# read and those on paths where the function itself is undefined.
function deferred_use_reportable(deferred::DeferredState, block::Int, visited::BitSet)
    block < deferred.first_block && return true
    for range in deferred.ranges
        block in range.blocks && return any(in(visited), range.definition_blocks)
    end
    return true
end

# Whether `block`, which has no successors, leaves the lambda. The methods of a deferred
# local function return to a read, and an exception thrown in them goes to the handler of the
# read, which the exception edges of the read already reach, unless the read is outside any
# `try` body. A call that does not return is assumed to leave the lambda even inside a `try`
# body, as when the methods are not deferred: it may be `exit`, or run after the `try`.
function cfg_is_exit(lin::EventLinearizer, block::Int)
    deferred = lin.deferred
    (isnothing(deferred) || block < deferred.first_block) && return true
    block in deferred.noreturn_blocks && return true
    block in deferred.ends && return false
    for range in deferred.ranges
        block in range.blocks && return range.fid in deferred.unhandled
    end
    return true
end

# Check if `start` can reach any block in `targets` WITHOUT going through any block in `avoid`.
# `visited` is a caller-provided scratch `BitSet` that is cleared on entry.
function cfg_can_reach_avoiding(
        blocks::Vector{EventBlock}, start::Int, targets::BitSet, avoid::BitSet,
        visited::BitSet
    )
    empty!(visited)
    worklist = Int[start]
    while !isempty(worklist)
        block_id = pop!(worklist)
        block_id in visited && continue
        push!(visited, block_id)
        if block_id in targets
            return true
        end
        if block_id in avoid
            continue
        end
        for succ in blocks[block_id].succs
            if !(succ in visited)
                push!(worklist, succ)
            end
        end
    end
    return false
end

# Check if an execution from the entry can avoid reaching `use_blocks` while the variable is
# undefined, i.e. reach an exit, or an assignment after which the variable stays defined,
# first. Such an execution cannot pass `isdefined_blocks` either. Entering `newvar_blocks`
# makes the variable undefined again, so it stays defined only outside `renewable`, the
# blocks that can reach them. Executions that never reach either are not counted, even if
# they loop forever without the use.
function cfg_can_avoid_undef_use(
        blocks::Vector{EventBlock}, use_blocks::BitSet, assign_blocks::BitSet,
        isdefined_blocks::BitSet, newvar_blocks::BitSet, renewable::BitSet,
        exit_blocks::BitSet, visited_undef::BitSet, visited_def::BitSet
    )
    empty!(visited_undef)
    empty!(visited_def)
    worklist = Tuple{Int,Bool}[(1, false)]
    while !isempty(worklist)
        block_id, defined = pop!(worklist)
        if block_id in newvar_blocks
            defined = false
        elseif block_id in assign_blocks
            defined = true
        end
        if defined
            block_id in renewable || return true
            block_id in visited_def && continue
            push!(visited_def, block_id)
        else
            (block_id in use_blocks || block_id in isdefined_blocks) && continue
            block_id in exit_blocks && return true
            block_id in visited_undef && continue
            push!(visited_undef, block_id)
        end
        for succ in blocks[block_id].succs
            push!(worklist, (succ, defined))
        end
    end
    return false
end

function cfg_predecessors(blocks::Vector{EventBlock})
    preds = [Int[] for _ in blocks]
    for block in blocks, succ in block.succs
        push!(preds[succ], block.id)
    end
    return preds
end

# Collect into `reaching` the blocks that can reach any block in `targets`.
function cfg_blocks_reaching!(
        reaching::BitSet, preds::Vector{Vector{Int}}, targets::BitSet
    )
    empty!(reaching)
    worklist = collect(targets)
    while !isempty(worklist)
        block_id = pop!(worklist)
        block_id in reaching && continue
        push!(reaching, block_id)
        append!(worklist, preds[block_id])
    end
    return reaching
end

# Find all use blocks reachable from `start` avoiding `avoid`, sorted by block ID.
# `visited` is a caller-provided scratch `BitSet` that is cleared on entry.
function cfg_reachable_targets(
        blocks::Vector{EventBlock}, start::Int, targets::BitSet, avoid::BitSet,
        visited::BitSet
    )
    empty!(visited)
    worklist = Int[start]
    reached = Int[]
    while !isempty(worklist)
        block_id = pop!(worklist)
        block_id in visited && continue
        push!(visited, block_id)
        if block_id in targets
            push!(reached, block_id)
        end
        if block_id in avoid
            continue
        end
        for succ in blocks[block_id].succs
            if !(succ in visited)
                push!(worklist, succ)
            end
        end
    end
    sort!(reached)
    return reached
end

# Group `block_ids` by their event tree, in order of first appearance. An event in a
# finally body has a block per copy of the body (see `:tryfinally`).
function group_blocks_by_tree(block_ids, event_trees::Dict{Int,SyntaxTree})
    groups = Pair{SyntaxTree,BitSet}[]
    group_index = Dict{SyntaxTree,Int}()
    for block_id in block_ids
        i = get!(group_index, event_trees[block_id], length(groups) + 1)
        i > length(groups) && push!(groups, event_trees[block_id] => BitSet())
        push!(groups[i].second, block_id)
    end
    return groups
end

# Collect the local functions among `candidates` whose methods are linearized where the
# function is read instead of where they are defined, or `nothing` if there are none. A local
# function runs only through a read of its binding, so e.g. mutually recursive local
# functions, which read each other before both are defined, see each other defined when
# called after both definitions. Functions also assigned with `=` or given methods in a nested
# lambda stay where defined, as do those whose definition evaluates to a value that is used,
# e.g. anonymous functions: they are read where they are defined, and their methods
# linearized there continue to the code after them.
function collect_deferred_functions(body::SyntaxTree, candidates::Set{JL.IdTag})
    found = DeferredFunctions()
    excluded = Set{JL.IdTag}()
    scan_local_functions!(found, excluded, body, candidates, nothing, false)
    deferred = DeferredFunctions()
    for (fid, lambdas) in found.lambdas
        fid in excluded && continue
        any(lambdas) do lambda::SyntaxTree
            JS.numchildren(lambda) >= 4 || return false
            nested_lb = JL.lambda_bindings(lambda[1])
            return any(is_capt && id in candidates for (id, is_capt) in nested_lb.locals_capt)
        end || continue
        deferred.lambdas[fid] = lambdas
        union!(deferred.lambda_set, lambdas)
    end
    isempty(deferred.lambdas) && return nothing
    union!(deferred.ignored_reads, found.ignored_reads)

    reads = Dict{JL.IdTag,Set{JL.IdTag}}()
    for (fid, lambdas) in deferred.lambdas
        assigned = deferred.assigned[fid] = Set{JL.IdTag}()
        read = reads[fid] = Set{JL.IdTag}()
        for lambda in lambdas
            traverse(lambda) do st::SyntaxTree
                k = JS.head(st)
                if k == :(=) && JS.head(st[1]) == :bindingid
                    push!(assigned, var_id(st[1]))
                elseif k == :bindingid && haskey(deferred.lambdas, var_id(st)) &&
                        !(st in deferred.ignored_reads)
                    push!(read, var_id(st))
                end
                return nothing
            end
        end
    end
    changed = true
    while changed
        changed = false
        for (fid, read) in reads, other in read
            assigned = deferred.assigned[fid]
            n = length(assigned)
            union!(assigned, deferred.assigned[other])
            changed |= length(assigned) != n
        end
    end
    return deferred
end

# `defining` is the function whose `:method_defs` contains `node` outside its `:lambda`s, and
# `nested` tells if `node` is in a nested lambda.
function scan_local_functions!(
        found::DeferredFunctions, excluded::Set{JL.IdTag}, node::SyntaxTree,
        candidates::Set{JL.IdTag}, defining::Union{Nothing,JL.IdTag}, nested::Bool
    )
    (JS.is_leaf(node) || JL.is_quoted(node)) && return
    k = JS.head(node)
    if k == :lambda
        if !isnothing(defining)
            push!(get!(Vector{SyntaxTree}, found.lambdas, defining), node)
        end
        if JS.numchildren(node) >= 4
            scan_local_functions!(found, excluded, node[4], candidates, nothing, true)
        end
        return
    end
    if k == :(=) && JS.head(node[1]) == :bindingid && var_id(node[1]) in candidates
        push!(excluded, var_id(node[1]))
    elseif k in (:method_defs, :no_method_defs, :method, :function_type) &&
            JS.numchildren(node) >= 1 && JS.head(node[1]) == :bindingid
        push!(found.ignored_reads, node[1])
        if k == :method_defs && var_id(node[1]) in candidates
            if nested
                push!(excluded, var_id(node[1]))
            else
                defining = var_id(node[1])
            end
        end
    elseif k == :block
        for i in 1:JS.numchildren(node)-1
            add_discarded_read!(found.ignored_reads, node[i])
        end
        # The enclosing nodes are scanned first, so a discarded value is already ignored.
        value = definition_value(node)
        if !isnothing(value) && !(value in found.ignored_reads)
            push!(excluded, var_id(value))
        end
    end
    for child in JS.children(node)
        scan_local_functions!(found, excluded, child, candidates, defining, nested)
    end
end

# Add the read that is the value of the statement `st` whose value is discarded, like the
# function a definition statement evaluates to.
function add_discarded_read!(ignored_reads::Set{SyntaxTree}, st::SyntaxTree)
    k = JS.head(st)
    if k == :bindingid
        push!(ignored_reads, st)
    elseif (k == :removable || k == :block) && JS.numchildren(st) >= 1
        add_discarded_read!(ignored_reads, st[end])
    elseif k == :if || k == :elseif
        for i in 2:JS.numchildren(st)
            add_discarded_read!(ignored_reads, st[i])
        end
    end
end

# The read of the function that the definition statement `block` evaluates to, if it is one,
# or that it assigns, as in `cb = () -> ...`.
function definition_value(block::SyntaxTree)
    JS.numchildren(block) >= 2 || return nothing
    value = block[end]
    if JS.head(value) == :(=) && JS.numchildren(value) == 2
        value = value[2]
    end
    if JS.head(value) == :removable && JS.numchildren(value) >= 1
        value = value[1]
    end
    JS.head(value) == :bindingid || return nothing
    fid = var_id(value)
    for child in JS.children(block)
        if JS.head(child) == :function_decl && JS.numchildren(child) >= 1 &&
                JS.head(child[1]) == :bindingid && var_id(child[1]) == fid
            return value
        end
    end
    return nothing
end

# Collect candidate variables captured by any nested closure.  The CFG
# places closure uses/assigns at the closure *definition* site, or, for local
# functions, where they are read (inside an uncertain branch), not at the call
# site.  This means a use inside a closure does not correctly block assignments
# that come after the closure is placed, leading to false-positive dead store
# reports.  Variables identified here are excluded from dead store analysis.
function collect_closure_captured_vars(body::SyntaxTree, candidates::Set{JL.IdTag})
    result = Set{JL.IdTag}()
    traverse(body) do st::SyntaxTree
        JS.head(st) == :lambda || return nothing
        nested_lb = JL.lambda_bindings(st[1])
        for (id, is_capt) in nested_lb.locals_capt
            if is_capt && id in candidates
                push!(result, id)
            end
        end
        return nothing
    end
    return result
end

"""
    compute_reachable_blocks(blocks::Vector{EventBlock}) -> BitSet

Return the set of block ids reachable from block 1 (the lambda entry) by
following `succs` edges. Used by reachability-based unreachable-code
detection.
"""
function compute_reachable_blocks(blocks::Vector{EventBlock})
    reachable = BitSet()
    isempty(blocks) && return reachable
    push!(reachable, 1)
    queue = Int[1]
    while !isempty(queue)
        b = popfirst!(queue)
        for s in blocks[b].succs
            if !(s in reachable)
                push!(reachable, s)
                push!(queue, s)
            end
        end
    end
    return reachable
end

"""
    LambdaCFG

Per-lambda event-based CFG together with the indices the analyses in this file consume.
Build once via `build_lambda_cfg` and pass the result to `analyze_local_def_use!` and
`analyze_unreachable`.

Fields:
- `lin::EventLinearizer`: the constructed CFG
- `candidates::Set{JL.IdTag}`: local binding ids tracked for def-use
- `closure_captured::Set{JL.IdTag}`: subset of `candidates` captured by
  closures; excluded from dead-store analysis
- `var_events::Dict{JL.IdTag, Vector{VarEvent}}`: per-variable event list indexed by
  `var_id`, avoiding O(blocks × candidates) scans during analysis
- `exit_blocks::BitSet`: CFG blocks with no successors that leave the lambda (see
  `cfg_is_exit`), used for strict-undef queries during undef analysis
- `reachable::BitSet`: CFG blocks reachable from the lambda entry
"""
struct LambdaCFG
    lin::EventLinearizer
    candidates::Set{JL.IdTag}
    closure_captured::Set{JL.IdTag}
    var_events::Dict{JL.IdTag, Vector{VarEvent}}
    exit_blocks::BitSet
    reachable::BitSet
end

# Construct the `LambdaCFG` for `lambda_st3`.
# The returned CFG is shared between `analyze_local_def_use!` and `analyze_unreachable!`.
function build_lambda_cfg(
        ctx3::JL.VariableAnalysisContext, lambda_st3::SyntaxTree;
        allow_noreturn_optimization::Vector{Symbol} = Symbol[]
    )
    JS.head(lambda_st3) in (:lambda, :toplevel_lambda) || return nothing

    lambda_bindings = JL.lambda_bindings(lambda_st3[1])
    candidates = Set{JL.IdTag}()
    for (id, from_outer_lambda) in lambda_bindings.locals_capt
        from_outer_lambda && continue
        binfo = JL.get_binding(ctx3, id)
        if binfo.kind == :local
            push!(candidates, id)
        end
    end

    if JS.numchildren(lambda_st3) >= 4
        body = lambda_st3[4]
        closure_captured = collect_closure_captured_vars(body, candidates)
        deferred = isempty(closure_captured) ? nothing :
            collect_deferred_functions(body, candidates)
        lin = EventLinearizer(!undef_has_symboliclabel(body), deferred)
        linearize_cfg_events!(lin, ctx3, body, candidates, allow_noreturn_optimization)
        linearize_deferred_functions!(lin, ctx3, candidates, allow_noreturn_optimization)
    else
        closure_captured = Set{JL.IdTag}()
        lin = EventLinearizer(true)
    end
    cfg_finalize!(lin)

    # Pre-build var_id → event list index to avoid O(blocks × candidates)
    # scanning in the per-variable loop of `analyze_local_def_use!`.
    var_events = Dict{JL.IdTag, Vector{VarEvent}}()
    for block in lin.blocks
        evt = block.event
        isnothing(evt) && continue
        evt.var_id in candidates || continue
        evts = get!(Vector{VarEvent}, var_events, evt.var_id)
        push!(evts, VarEvent(evt.kind, block.id, evt.st))
    end

    # Pre-compute exit blocks (no successors) for strict-undef checks.
    exit_blocks = BitSet()
    for b in lin.blocks
        isempty(b.succs) && cfg_is_exit(lin, b.id) && push!(exit_blocks, b.id)
    end

    reachable = compute_reachable_blocks(lin.blocks)

    return LambdaCFG(lin, candidates, closure_captured, var_events, exit_blocks, reachable)
end

# Reachability-based unreachable-statement detection on a built CFG. Adds to
# `unreachable_statements` every recorded statement whose entry and exit CFG blocks are
# both unreachable from the lambda entry. A statement in a finally body has a record per
# copy of the body (see `:tryfinally`) and is added only when every copy is unreachable.
function analyze_unreachable!(
        unreachable_statements::Set{SyntaxTree}, cfg::LambdaCFG
    )
    is_reachable(rec::StatementRecord) =
        rec.before_block in cfg.reachable || rec.after_block in cfg.reachable
    all(is_reachable, cfg.lin.statement_blocks) && return unreachable_statements
    reachable_statements = Set{SyntaxTree}(
        rec.st for rec in cfg.lin.statement_blocks if is_reachable(rec))
    for rec in cfg.lin.statement_blocks
        rec.st in reachable_statements || push!(unreachable_statements, rec.st)
    end
    return unreachable_statements
end

"""
    UndefInfo

Information about a local variable's definition/use sites and undef status.

Fields:
- `defs::Vector{SyntaxTree}`: Definition sites (assignments, function declarations)
- `undef_uses::Vector{Pair{Bool,SyntaxTree}}`: Use sites on undef paths.
  Each entry is `is_strict => use_tree`:
  - `true => tree`: Variable is definitely undefined at `tree`
  - `false => tree`: Variable may be undefined at `tree`
"""
struct UndefInfo
    defs::Vector{SyntaxTree}
    undef_uses::Vector{Pair{Bool,SyntaxTree}}
end

UndefInfo() = UndefInfo(SyntaxTree[], Pair{Bool,SyntaxTree}[])

"""
    DeadStoreInfo

Information about dead store assignments for a local variable.

Fields:
- `dead_defs::Vector{SyntaxTree}`: Assignment sites whose values are
  never read on any CFG path (dead stores).
"""
struct DeadStoreInfo
    dead_defs::Vector{SyntaxTree}
end

# Run undef-analysis and dead-store analysis for every local binding tracked by
# `cfg.candidates`, sharing the precomputed event index and exit-block set on `cfg`.
function analyze_local_def_use!(
        undef_info::Dict{JL.BindingInfo, UndefInfo},
        dead_store_info::Dict{JL.BindingInfo, DeadStoreInfo},
        ctx3::JL.VariableAnalysisContext, cfg::LambdaCFG
    )
    isempty(cfg.candidates) && return

    visited = BitSet()
    visited_def = BitSet()
    renewable = BitSet()
    preds = nothing
    # Lowering omits the `newvar` of a variable assigned before any branch, which only a
    # `@goto` into its scope can observe, so `:newvar`s are ignored in lambdas with labels.
    ignore_newvars = !isempty(cfg.lin.goto_targets)
    for var_id in cfg.candidates
        binfo = JL.get_binding(ctx3, var_id)

        evts = get(cfg.var_events, var_id, nothing)
        if isnothing(evts)
            undef_info[binfo] = UndefInfo()
            continue
        end

        defs = SyntaxTree[]
        assign_blocks = BitSet()       # includes :isdefined and :implied
        real_assign_blocks = BitSet()  # only :assign
        newvar_blocks = BitSet()
        use_blocks = BitSet()
        event_trees = Dict{Int,SyntaxTree}()
        for evt in evts
            event_trees[evt.block_id] = evt.st
            if evt.kind === :assign
                push!(defs, evt.st)
                push!(assign_blocks, evt.block_id)
                push!(real_assign_blocks, evt.block_id)
            elseif evt.kind === :isdefined || evt.kind === :implied
                push!(assign_blocks, evt.block_id)
            elseif evt.kind === :newvar
                ignore_newvars || push!(newvar_blocks, evt.block_id)
            else # :use
                push!(use_blocks, evt.block_id)
            end
        end
        length(defs) > 1 && unique!(defs) # copies in finally bodies

        # --- Undef analysis ---
        if isempty(use_blocks)
            undef_info[binfo] = UndefInfo(defs, Pair{Bool,SyntaxTree}[])
        elseif isempty(assign_blocks)
            undef_uses = Pair{Bool,SyntaxTree}[
                true => use_tree for use_tree in unique(event_trees[ub] for ub in use_blocks)]
            undef_info[binfo] = UndefInfo(defs, undef_uses)
        else
            reached = cfg_reachable_targets(cfg.lin.blocks, 1, use_blocks, assign_blocks, visited)
            deferred = cfg.lin.deferred
            if !isnothing(deferred)
                filter!(ub -> deferred_use_reportable(deferred, ub, visited), reached)
            end
            if !isempty(reached)
                if isnothing(preds)
                    preds = cfg_predecessors(cfg.lin.blocks)
                end
                cfg_blocks_reaching!(renewable, preds, newvar_blocks)
                # An execution passes an `:isdefined` hint only after a real assignment.
                isdefined_blocks = BitSet(
                    evt.block_id for evt in evts if evt.kind === :isdefined)
                undef_uses = Pair{Bool,SyntaxTree}[]
                for (use_tree, ubs) in group_blocks_by_tree(reached, event_trees)
                    # Strict if every execution reaches the use while the variable is
                    # undefined.
                    is_strict = !cfg_can_avoid_undef_use(
                        cfg.lin.blocks, ubs, real_assign_blocks, isdefined_blocks,
                        newvar_blocks, renewable, cfg.exit_blocks, visited, visited_def)
                    push!(undef_uses, is_strict => use_tree)
                end
                undef_info[binfo] = UndefInfo(defs, undef_uses)
            else
                undef_info[binfo] = UndefInfo(defs, Pair{Bool,SyntaxTree}[])
            end
        end

        # --- Dead store analysis ---
        if var_id in cfg.closure_captured ||
           isempty(use_blocks) || isempty(real_assign_blocks)
            continue
        end
        dead_defs = SyntaxTree[]
        other_assigns = BitSet()
        reachable_def_blocks = Iterators.filter(in(cfg.reachable), real_assign_blocks)
        for (def_tree, def_block_ids) in group_blocks_by_tree(reachable_def_blocks, event_trees)
            is_dead = true
            for def_block_id in def_block_ids
                empty!(other_assigns)
                for ab in real_assign_blocks
                    ab != def_block_id && push!(other_assigns, ab)
                end
                if cfg_can_reach_avoiding(
                        cfg.lin.blocks, def_block_id, use_blocks, other_assigns, visited)
                    is_dead = false
                    break
                end
            end
            is_dead && push!(dead_defs, def_tree)
        end
        if !isempty(dead_defs)
            dead_store_info[binfo] = DeadStoreInfo(dead_defs)
        end
    end

    return
end

# Build the CFG for one `:lambda` and run all CFG-based analyses
# (undef, dead store, unreachable) on it, adding results directly
# to the caller-provided containers.
function analyze_lambda!(
        undef_info::Dict{JL.BindingInfo, UndefInfo},
        dead_store_info::Dict{JL.BindingInfo, DeadStoreInfo},
        unreachable_statements::Set{SyntaxTree},
        ctx3::JL.VariableAnalysisContext, lambda_st3::SyntaxTree,
        allow_noreturn_optimization::Vector{Symbol}
    )
    cfg = @something build_lambda_cfg(ctx3, lambda_st3; allow_noreturn_optimization) return
    analyze_local_def_use!(undef_info, dead_store_info, ctx3, cfg)
    analyze_unreachable!(unreachable_statements, cfg)
    return
end

"""
    analyze_all_lambdas(ctx3, st3; allow_noreturn_optimization=Symbol[])
        -> (; undef_info, dead_store_info, unreachable_statements)

Public entry point of `cfg-analysis.jl`. Walks `st3` and, for every
`:lambda` it encounters, builds a per-lambda event-based CFG and runs
all three CFG-aware analyses on it:

- **Undef analysis** — for each tracked local binding, report uses on
  CFG paths that do not pass through any of its defining sites.
  Encoded as `Dict{JL.BindingInfo, UndefInfo}`; each `UndefInfo` lists
  the binding's `defs` and any `undef_uses` (`is_strict => use_tree`,
  where `is_strict == true` means UndefVarError is guaranteed on the
  path that reaches `use_tree`).

- **Dead store (unused assignment) analysis** — for each tracked local
  binding, report assignments whose value cannot reach any use without
  being overwritten by another assignment. Encoded as
  `Dict{JL.BindingInfo, DeadStoreInfo}` listing the dead `defs`.

- **Unreachable-code analysis** — collects `:block` children whose
  CFG block is not reachable from the lambda entry. Returned as
  `Set{SyntaxTree}`. Because the CFG accurately models
  expression-nested control transfers, patterns like
  `return cnd ? @goto(fallback) : println("Return"); @label fallback; <code>`
  correctly keep `<code>` reachable via the goto edge.

Results from every visited lambda are merged into a single set of
result containers that are threaded through the traversal, so no
per-lambda intermediate dicts/sets are allocated and merged.

# Arguments
- `ctx3::JL.VariableAnalysisContext`: the variable-analysis context
  produced by JuliaLowering's scope-resolution pass.
- `st3::SyntaxTree`: scope-resolved syntax tree to analyze. Top-
  level (non-lambda) constructs are skipped.
- `allow_noreturn_optimization::Vector{Symbol}`: globals (typically
  function names) whose calls should be treated as guaranteed
  terminators by `:call` lowering — used to model `error(...)`-style
  helpers as block terminators when the user opts in.

# Notes
Macro-expanded code is best fed in after `_remove_macrocalls` for old-style macros
(see `src/utils/ast.jl`); raw macro output can place statements like `return` into
expression positions that this analysis is not designed to handle correctly.
"""
function analyze_all_lambdas(
        ctx3::JL.VariableAnalysisContext, st3::SyntaxTree;
        allow_noreturn_optimization::Vector{Symbol} = Symbol[]
    )
    undef_info = Dict{JL.BindingInfo, UndefInfo}()
    dead_store_info = Dict{JL.BindingInfo, DeadStoreInfo}()
    unreachable_statements = Set{SyntaxTree}()
    traverse(st3) do st3′::SyntaxTree
        if JS.head(st3′) in (:lambda, :toplevel_lambda)
            analyze_lambda!(
                undef_info, dead_store_info, unreachable_statements,
                ctx3, st3′, allow_noreturn_optimization)
        end
        return nothing
    end
    return (; undef_info, dead_store_info, unreachable_statements)
end
