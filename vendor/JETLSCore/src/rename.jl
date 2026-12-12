const RENAME_REGISTRATION_ID = "jetls-rename"
const RENAME_REGISTRATION_METHOD = "textDocument/rename"

function is_macrocall_use_site(fi::FileInfo, tree)
    fb = JS.first_byte(tree)
    return !iszero(fb) && fi.parsed_stream.textbuf[fb] == UInt8('@')
end

# The range of the name that `tree` writes, excluding the `@` of a macro name and the
# quotes of `@var"..."` that it includes, whether the name is written in `var"..."`, and
# whether it is written as an operator
function rename_name_range(fi::FileInfo, tree; ismacro::Bool = false)
    fb, lb = JS.first_byte(tree), JS.last_byte(tree)
    adjust_first = ismacro && is_macrocall_use_site(fi, tree) ? 1 : 0
    adjust_last = 0
    quoted = operator = false
    if !iszero(fb) && !iszero(lb)
        buf = fi.parsed_stream.textbuf
        nfb = fb + adjust_first
        if (fb > 4 && lb < length(buf) &&
            view(buf, fb-4:fb-1) == b"var\"" && buf[lb+1] == UInt8('"'))
            # also `var"@m"` referring to the function of a macro, whose `@` is skipped
            quoted = true
        elseif lb - nfb ≥ 4 && view(buf, nfb:nfb+3) == b"var\"" && buf[lb] == UInt8('"')
            adjust_first += 4
            adjust_last = -1
            quoted = true
        else
            operator = Base.isoperator(String(buf[nfb:lb]))
        end
    end
    range = jsobj_to_range(tree, fi; adjust_first, adjust_last)
    return (; range, quoted, operator)
end

# The text that renames a name to `newName`: within the quotes of `var"..."` if `quoted`,
# or else with `var"..."` added unless `newName` is a valid identifier, or an operator that
# replaces a name written as an `operator`. An operator replacing an identifier needs
# `var"..."` as an operand, as in `var"⊕" + 1`, while one replacing an operator must be
# written as is to keep working as an infix operator, as in `1 ⊕ 2`.
rename_name_text(newName::String; quoted::Bool = false, operator::Bool = false) =
    quoted ? Base.escape_raw_string(newName) :
    Base.isidentifier(newName) || (operator && Base.isoperator(newName)) ? newName :
    string("var\"", Base.escape_raw_string(newName), '"')

# The ancestors of the occurrence of a binding at `range`, starting from its name, within
# the top-level statement that contains it
function occurrence_ancestors(st0_top::SyntaxTree, range::UnitRange{Int})
    st0 = @something lowerable_toplevel_at(st0_top, first(range)) st0_top
    return byte_ancestors(st0, range)
end

# The error for renaming the binding that the occurrence at `ancestors[1]` defines as the
# property of the same name, e.g. `x` of `(; x) = v` or `for (; x) in xs`, since no syntax
# binds a property to a variable of another name
function property_destructuring_rename_error(kind::Symbol, ancestors::SyntaxList, name::String)
    kind !== :use && is_property_field(ancestors, declaration_index(ancestors)) || return nothing
    return ResponseError(;
        code = ErrorCodes.RequestFailed,
        message = "Cannot rename `$name`: property destructuring `(; $name)` binds it to the " *
            "property of the same name.")
end

# No syntax binds a keyword argument to a variable of another name either, and callers pass
# it by name
keyword_argument_rename_error(name::String) = ResponseError(;
    code = ErrorCodes.RequestFailed,
    message = "Cannot rename `$name`: it is a keyword argument, which callers pass by name.")

# The field of a named tuple or the keyword argument that is named after the binding used at
# `ancestors[1]`, i.e. `x` of `(; x)`, `(y = v, x)` or `g(; x)`, or `M.x` of `(; M.x)`
function shorthand_field(kind::Symbol, ancestors::SyntaxList)
    n = length(ancestors)
    kind === :use && n ≥ 2 && JS.head(ancestors[1]) === :identifier || return nothing
    i = 1
    if n ≥ 3 && JS.head(ancestors[2]) === :inert && JS.head(ancestors[3]) === :. &&
            JS.numchildren(ancestors[3]) == 2 && same_syntax_range(ancestors[3][2], ancestors[2])
        i = 3
    end
    i < n || return nothing
    parent = ancestors[i+1]
    if JS.head(parent) === :parameters
        i+1 < n || return nothing
        container = ancestors[i+2]
        JS.head(container) in (:call, :tuple) || return nothing
    elseif JS.head(parent) === :tuple
        any(child -> JS.head(child) === :(=), JS.children(parent)) || return nothing
    else
        return nothing
    end
    return ancestors[i]
end

# The range and the text that rename the binding `oldName` at its occurrence `tree` to
# `newName`. A shorthand `field` (see `shorthand_field`) keeps the name of the field or the
# keyword argument, e.g. `(; x)` becomes `(; x = y)` and `(; M.x)` becomes `(; x = M.y)`.
function rename_occurrence_edit(
        fi::FileInfo, tree, oldName::String, newName::String;
        ismacro::Bool = false, field::Union{Nothing,SyntaxTree} = nothing
    )
    name = rename_name_range(fi, tree; ismacro)
    newText = rename_name_text(newName; name.quoted, name.operator)
    field === nothing && return name.range, newText
    buf = fi.parsed_stream.textbuf
    fb = JS.first_byte(field)
    if fb > 4 && view(buf, fb-4:fb-1) == b"var\"" # the node of `var"x"` may exclude `var"`
        fb -= 4
    end
    prefix = String(buf[fb:xy_to_offset(fi, name.range.start)-1])
    range = Range(; start = offset_to_xy(fi, fb), var"end" = name.range.var"end")
    # keep `var"..."` as written, which keywords such as `var"end"` need even though
    # `isidentifier` holds for them
    fieldName = name.quoted ? string("var\"", Base.escape_raw_string(oldName), '"') : oldName
    return range, string(fieldName, " = ", prefix, newText)
end

# Resolve the document version to attach to a `TextDocumentEdit` targeting `edit_uri`.
# For a notebook cell the concat-source `FileInfo.version` (passed as `fallback`) is the
# *notebook* version, which does not match the client's per-cell version and makes the
# client reject the whole edit; use the cell's own version instead. For regular files
# `edit_uri` is not a notebook cell, so `fallback` (the file's version) is used as-is.
function rename_edit_version(state::ServerState, edit_uri::URI, fallback::Union{Int,Null})
    cell_version = notebook_cell_version(state, edit_uri)
    return cell_version === nothing ? fallback : cell_version
end

const RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID = "jetls-rename-in-macro-arguments"

# Occurrences within macro arguments that are resolved only approximately (see
# `jl_lower_macro_removed_for_scope_resolution`) may not refer to the renamed binding, e.g.
# the pattern variable `a` in `@match x begin (a, _) => a end`. When the client supports
# change annotations, their edits are collected in `approximate_edits` and ask for
# confirmation. If the selected binding is approximate, all edits need confirmation.
# Without annotation support, `approximate_edits` is `nothing` and edits apply normally.
supports_rename_change_annotations(server::Server) =
    supports(server, :workspace, :workspaceEdit, :documentChanges) &&
    getcapability(server, :workspace, :workspaceEdit, :changeAnnotationSupport) !== nothing

annotate_rename_edits(::URI, edits::Vector{TextEdit}, ::Nothing) = edits
function annotate_rename_edits(
        edit_uri::URI, edits::Vector{TextEdit}, approximate_edits::Set{Tuple{URI,TextEdit}}
    )
    return Union{TextEdit,AnnotatedTextEdit}[
        (edit_uri, edit) in approximate_edits ?
            AnnotatedTextEdit(; edit.range, edit.newText,
                annotationId = RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID) :
            edit
        for edit in edits]
end

rename_change_annotations(::Nothing) = nothing
function rename_change_annotations(approximate_edits::Set{Tuple{URI,TextEdit}})
    isempty(approximate_edits) && return nothing
    return Dict(RENAME_IN_MACRO_ARGUMENTS_ANNOTATION_ID => ChangeAnnotation(;
        label = "Rename involving macro arguments",
        needsConfirmation = true,
        description = "The rename target or these occurrences are in macro arguments " *
            "analyzed only approximately, so they may not refer to the same binding."))
end

struct RenameProgressCaller <: RequestCaller
    uri::URI
    fi::FileInfo
    pos::Position
    newName::String
    msg_id::MessageId
    token::ProgressToken
    cancel_flag::CancelFlag
end
cancellable_token_impl(caller::RenameProgressCaller) = caller.token

function rename_options(server::Server)
    return RenameOptions(;
        prepareProvider = true,
        workDoneProgress = supports(server, :window, :workDoneProgress))
end

function rename_registration(server::Server)
    return Registration(;
        id = RENAME_REGISTRATION_ID,
        method = RENAME_REGISTRATION_METHOD,
        registerOptions = RenameRegistrationOptions(;
            documentSelector = DEFAULT_DOCUMENT_SELECTOR,
            prepareProvider = true,
            workDoneProgress = supports(server, :window, :workDoneProgress)))
end

function handle_PrepareRenameRequest(
        server::Server, msg::PrepareRenameRequest, cancel_flag::CancelFlag)
    state = server.state
    uri = msg.params.textDocument.uri
    pos = adjust_position(state, uri, msg.params.position)

    result = get_file_info(state, uri, cancel_flag)
    if isnothing(result)
        return send(server, PrepareRenameResponse(; id = msg.id, result = null))
    elseif result isa ResponseError
        return send(server, PrepareRenameResponse(; id = msg.id, result = nothing, error = result))
    end
    fi = result

    (; context_module, world) = get_context_info(state, uri, pos)
    soft_scope = is_notebook_cell_uri(state, uri)
    return send(server,
        PrepareRenameResponse(;
            id = msg.id,
            result = @something(
                prepare_local_binding_rename(state, uri, fi, pos, context_module, world; soft_scope),
                prepare_global_binding_rename(state, uri, fi, pos, context_module, world; soft_scope),
                prepare_file_rename(state, uri, fi, pos),
                null)))
end

function prepare_local_binding_rename(
        state::ServerState, uri::URI, fi::FileInfo, pos::Position,
        context_module::Module, world::UInt;
        soft_scope::Bool = false,
    )
    st0_top = build_syntax_tree(fi)
    offset = xy_to_offset(fi, pos)

    (; ctx3, binding) = @something begin
        select_target_binding(st0_top, offset, context_module, world; soft_scope)
    end return nothing

    binfo = JL.get_binding(ctx3, binding)
    if is_local_binding(binfo)
        _, range = unadjust_range(state, uri, jsobj_to_range(binding, fi))
        return (; range, placeholder = binfo.name)
    else
        return nothing
    end
end

function prepare_global_binding_rename(
        state::ServerState, uri::URI, fi::FileInfo, pos::Position,
        context_module::Module, world::UInt;
        soft_scope::Bool = false
    )
    st0_top = build_syntax_tree(fi)
    offset = xy_to_offset(fi, pos)

    (; ctx3, binding) = @something begin
        select_target_binding(st0_top, offset, context_module, world; soft_scope)
    end return nothing

    binfo = JL.get_binding(ctx3, binding)
    if binfo.kind === :global
        ismacro = startswith(binfo.name, '@')
        _, range = unadjust_range(state, uri, rename_name_range(fi, binding; ismacro).range)
        placeholder = ismacro ? String(lstrip(binfo.name, '@')) : binfo.name
        return (; range, placeholder)
    else
        return nothing
    end
end

function prepare_file_rename(
        state::ServerState, uri::URI, fi::FileInfo, pos::Position,
    )
    st0_top = build_syntax_tree(fi)
    offset = xy_to_offset(fi, pos)

    string_node = @something select_target_string(st0_top, offset) return nothing

    resolved = @something(
        resolve_path_string_literal(string_node, dirname(uri2filename(uri))),
        return nothing)
    payload = @something string_literal_payload_range(string_node) return nothing
    _, range = unadjust_range(state, uri, byte_range_to_range(payload, fi))
    return (; range, placeholder = resolved.value)
end

function handle_RenameRequest(
        server::Server, msg::RenameRequest, cancel_flag::CancelFlag)
    state = server.state
    uri = msg.params.textDocument.uri
    pos = adjust_position(state, uri, msg.params.position)
    newName = msg.params.newName

    result = get_file_info(state, uri, cancel_flag)
    if isnothing(result)
        return send(server, RenameResponse(; id = msg.id, result = null))
    elseif result isa ResponseError
        return send(server, RenameResponse(; id = msg.id, result = nothing, error = result))
    end
    fi = result

    workDoneToken = msg.params.workDoneToken
    if workDoneToken !== nothing
        do_rename(server, uri, fi, pos, newName, msg.id, cancel_flag; token = workDoneToken)
    elseif supports(server, :window, :workDoneProgress) &&
        # Helix 25.07.1 has a bug where it blocks its application loop while waiting for rename,
        # so it cannot respond to `window/workDoneProgress/create` (aviatesk/JETLS.jl#820).
        # Avoid that deadlock until Helix handles rename asynchronously.
        getobjpath(state, :init_params, :clientInfo, :name) != "helix"
        id = unique_id("WorkDoneProgressCreateRequest_rename")
        token = unique_id("RenameProgress")
        addrequest!(server, id => RenameProgressCaller(uri, fi, pos, newName, msg.id, token, cancel_flag))
        params = WorkDoneProgressCreateParams(; token)
        send(server, WorkDoneProgressCreateRequest(; id, params))
    else
        do_rename(server, uri, fi, pos, newName, msg.id, cancel_flag)
    end

    return nothing
end

function handle_rename_progress_response(
        server::Server, msg::Dict{Symbol,Any}, request_caller::RenameProgressCaller,
        progress_cancel_flag::CancelFlag)
    if handle_response_error(server, msg, "create work done progress")
        return
    end
    (; uri, fi, pos, newName, msg_id, token, cancel_flag) = request_caller
    combined_flag = CombinedCancelFlag(cancel_flag, progress_cancel_flag)
    do_rename(server, uri, fi, pos, newName, msg_id, combined_flag; token)
end

function do_rename(
        server::Server, uri::URI, fi::FileInfo, pos::Position,
        newName::String, msg_id::MessageId, cancel_flag::AbstractCancelFlag;
        token::Union{Nothing,ProgressToken} = nothing)
    (; context_module, world) = get_context_info(server.state, uri, pos)
    soft_scope = is_notebook_cell_uri(server.state, uri)
    (; result, error) = @something(
        get_local_binding_rename(server, uri, fi, pos, context_module, world, newName; soft_scope),
        get_global_binding_rename(server, uri, fi, pos, context_module, world, newName; token, cancel_flag, soft_scope),
        get_file_rename(server, uri, fi, pos, newName),
        (; result = null, error = nothing))
    return send(server, RenameResponse(; id = msg_id, result, error))
end

function get_local_binding_rename(
        server::Server, uri::URI, fi::FileInfo, pos::Position,
        context_module::Module, world::UInt, newName::String;
        soft_scope::Bool = false
    )
    state = server.state
    st0_top = build_syntax_tree(fi)
    offset = xy_to_offset(fi, pos)

    (; ctx3, st3, st0, binding, target_range, approximate_ranges) = @something begin
        select_target_binding(st0_top, offset, context_module, world; soft_scope)
    end return nothing

    binfo = JL.get_binding(ctx3, binding)
    is_local_binding(binfo) || return nothing
    if !Base.isidentifier(newName)
        error = ResponseError(;
            code = ErrorCodes.RequestFailed,
            message = "This variable name cannot be used. Change the name or use var\"...\" syntax.")
        pt = @something(
            prev_nontrivia(fi.parsed_stream, JS.first_byte(binding); strict=true),
            return (; result = nothing, error))
        ppt = @something prev_tok(pt) return (; result = nothing, error)
        if !(JS.kind(pt) === JS.K"\"" && JS.kind(ppt) === JS.K"var")
            return (; result = nothing, error)
        end
    end

    binding_occurrences = compute_binding_occurrences(ctx3, st3, st0, world)
    haskey(binding_occurrences, binfo) ||
        return (; result = nothing,
            error = ResponseError(;
                code = ErrorCodes.RequestFailed,
                message = "Could not compute information for this local binding."))
    seen_edits = Set{Tuple{URI,TextEdit}}()
    approximate_edits = supports_rename_change_annotations(server) ?
        Set{Tuple{URI,TextEdit}}() : nothing
    target_is_approximate = within_approximate_ranges(target_range, approximate_ranges)
    _, kwarg_locations = compute_kwarg_type_annotation_names(
        @something lowerable_toplevel_at(st0_top, offset) st0_top)
    for occurrence in binding_occurrences[binfo]
        ancestors = occurrence_ancestors(st0_top, JS.byte_range(occurrence.tree))
        error = property_destructuring_rename_error(occurrence.kind, ancestors, binfo.name)
        error === nothing || return (; result = nothing, error)
        if occurrence.kind !== :use && JS.source_location(occurrence.tree) in kwarg_locations
            return (; result = nothing, error = keyword_argument_rename_error(binfo.name))
        end
        range, newText = rename_occurrence_edit(fi, occurrence.tree, binfo.name, newName;
            field = shorthand_field(occurrence.kind, ancestors))
        adjusted_uri, range = unadjust_range(state, uri, range)
        edit = (adjusted_uri, TextEdit(; range, newText))
        push!(seen_edits, edit)
        if (approximate_edits !== nothing &&
            (target_is_approximate ||
             within_approximate_ranges(JS.byte_range(occurrence.tree), approximate_ranges)))
            push!(approximate_edits, edit)
        end
    end
    edits_by_uri = Dict{URI,Vector{TextEdit}}()
    for (edit_uri, edit) in seen_edits
        push!(get!(Vector{TextEdit}, edits_by_uri, edit_uri), edit)
    end

    if supports(server, :workspace, :workspaceEdit, :documentChanges)
        documentChanges = TextDocumentEdit[
            TextDocumentEdit(;
                textDocument = OptionalVersionedTextDocumentIdentifier(;
                    uri = edit_uri, version = rename_edit_version(state, edit_uri, fi.version)),
                edits = annotate_rename_edits(edit_uri, edits, approximate_edits))
            for (edit_uri, edits) in edits_by_uri]
        result = WorkspaceEdit(; documentChanges,
            changeAnnotations = rename_change_annotations(approximate_edits))
    else
        result = WorkspaceEdit(; changes = edits_by_uri)
    end

    return (; result, error = nothing)
end

function get_global_binding_rename(
        server::Server, uri::URI, fi::FileInfo, pos::Position,
        context_module::Module, world::UInt, newName::String;
        token::Union{Nothing,ProgressToken} = nothing,
        cancel_flag::AbstractCancelFlag = DUMMY_CANCEL_FLAG,
        soft_scope::Bool = false
    )
    st0_top = build_syntax_tree(fi)
    offset = xy_to_offset(fi, pos)

    (; ctx3, binding, target_range, approximate_ranges) = @something begin
        select_target_binding(st0_top, offset, context_module, world; soft_scope)
    end return nothing

    binfo = JL.get_binding(ctx3, binding)
    binfo.kind === :global || return nothing
    target_is_approximate = within_approximate_ranges(target_range, approximate_ranges)

    if startswith(binfo.name, '@') && startswith(newName, '@')
        newName = String(lstrip(newName, '@'))
    end

    if !Base.isidentifier(newName)
        error = ResponseError(;
            code = ErrorCodes.RequestFailed,
            message = "This variable name cannot be used. Change the name or use var\"...\" syntax.")
        pt = @something(
            prev_nontrivia(fi.parsed_stream, JS.first_byte(binding); strict=true),
            return (; result = nothing, error))
        ppt = @something prev_tok(pt) return (; result = nothing, error)
        if !(JS.kind(pt) === JS.K"\"" && JS.kind(ppt) === JS.K"var")
            return (; result = nothing, error)
        end
    end

    uris_to_search = collect_search_uris(server, uri)
    if token !== nothing
        send_progress(server, token,
            WorkDoneProgressBegin(; title = "Renaming symbol", cancellable = true, percentage = 0))
    end
    if supports(server, :workspace, :workspaceEdit, :documentChanges)
        changes = TextDocumentEdit[]
    else
        changes = Dict{URI,Vector{TextEdit}}()
    end
    approximate_edits = supports_rename_change_annotations(server) ?
        Set{Tuple{URI,TextEdit}}() : nothing
    local completed = local errored = false
    try
        completed = collect_global_rename_edits!(
            changes, approximate_edits, server, uris_to_search, binfo, newName,
            cancel_flag, token; target_is_approximate)
    catch err
        @error "Error in `global_binding_rename`"
        locked_display_error(stderr, err, catch_backtrace())
        errored = true
    finally
        if token !== nothing
            send_progress(server, token,
                WorkDoneProgressEnd(;
                    message = errored || completed isa ResponseError ? "Failed renaming symbol" :
                        !completed ? "Cancelled renaming symbol" :
                        "Completed renaming symbol"))
        end
    end
    if errored
        return (; result = nothing, error = request_failed_error("global_binding_rename failed"))
    elseif completed isa ResponseError
        return (; result = nothing, error = completed)
    elseif !completed
        return (; result = nothing, error = request_cancelled_error("global_binding_rename cancelled"))
    end
    if changes isa Vector{TextDocumentEdit}
        result = WorkspaceEdit(; documentChanges = changes,
            changeAnnotations = rename_change_annotations(approximate_edits))
    else
        result = WorkspaceEdit(; changes)
    end
    return (; result, error = nothing)
end

# Returns `true` when completed, `false` when cancelled, or the error if the binding cannot
# be renamed
function collect_global_rename_edits!(
        changes::Union{Vector{TextDocumentEdit},Dict{URI,Vector{TextEdit}}},
        approximate_edits::Union{Nothing,Set{Tuple{URI,TextEdit}}},
        server::Server, uris_to_search::Set{URI}, binfo::JL.BindingInfo, newName::String,
        cancel_flag::AbstractCancelFlag, token::Union{Nothing,ProgressToken};
        target_is_approximate::Bool = false
    )
    state = server.state
    n_files = length(uris_to_search)
    seen_edits = Set{Tuple{URI,TextEdit}}()
    for (i, uri) in enumerate(uris_to_search)
        if is_cancelled(cancel_flag)
            return false
        end

        if token !== nothing
            percentage = round(Int, 100 * (i - 1) / n_files)
            message = "Searching $(basename(uri2filename(uri))) ($i/$n_files)"
            send_progress(server, token,
                WorkDoneProgressReport(; cancellable = true, message, percentage))
        end

        fi = get_file_info(state, uri)
        if fi === nothing
            fi = get_unsynced_file_info!(server.state, uri)
            fi === nothing && continue
            version = null
        else
            version = fi.version
        end
        search_st0_top = build_syntax_tree(fi)
        empty!(seen_edits)
        error = collect_global_rename_edits_in_file!(
            seen_edits, approximate_edits, state, uri, fi, search_st0_top, binfo, newName;
            target_is_approximate)
        error === nothing || return error
        isempty(seen_edits) && continue

        # Group edits by URI (for notebooks, occurrences may map to different cell URIs)
        edits_by_uri = Dict{URI,Vector{TextEdit}}()
        for (loc_uri, edit) in seen_edits
            push!(get!(Vector{TextEdit}, edits_by_uri, loc_uri), edit)
        end
        if changes isa Vector{TextDocumentEdit}
            for (edit_uri, edits) in edits_by_uri
                textDocument = OptionalVersionedTextDocumentIdentifier(;
                    uri = edit_uri, version = rename_edit_version(state, edit_uri, version))
                push!(changes, TextDocumentEdit(; textDocument,
                    edits = annotate_rename_edits(edit_uri, edits, approximate_edits)))
            end
        else
            for (edit_uri, edits) in edits_by_uri
                append!(get!(Vector{TextEdit}, changes, edit_uri), edits)
            end
        end
    end
    return true
end

function collect_global_rename_edits_in_file!(
        seen_edits::Set{Tuple{URI,TextEdit}},
        approximate_edits::Union{Nothing,Set{Tuple{URI,TextEdit}}},
        state::ServerState, uri::URI, fi::FileInfo,
        st0_top::SyntaxTree, binfo::JL.BindingInfo, newName::String;
        target_is_approximate::Bool = false
    )
    ismacro = startswith(binfo.name, '@')
    for occurrence in find_global_binding_occurrences_from_tree!(state, uri, fi, st0_top, binfo)
        id_byte_range = JS.byte_range(occurrence.tree)
        ancestors = occurrence_ancestors(st0_top, id_byte_range)
        error = property_destructuring_rename_error(occurrence.kind, ancestors, binfo.name)
        error === nothing || return error
        classification = classify_import_rename(st0_top, id_byte_range, occurrence.kind)
        if classification === :needs_as
            # Insert ` as <newname>` right after the full identifier (including any
            # leading `@`), keeping the source name intact.
            full_range = jsobj_to_range(occurrence.tree, fi)
            adjusted_uri, insert_range =
                unadjust_range(state, uri, Range(; start=full_range.var"end", var"end"=full_range.var"end"))
            name_text = rename_name_text(newName; operator = true) # e.g. `using M: f as ⊕`
            newText = ismacro ? " as @$name_text" : " as $name_text"
            edit = (adjusted_uri, TextEdit(; range = insert_range, newText))
        elseif classification === :alias && begin
                collapse = collapse_alias_to_source(st0_top, id_byte_range, fi, newName, ismacro)
                collapse !== nothing
            end
            # Renaming an alias back to its source name — drop the ` as <alias>` suffix
            # so the import simplifies to `using M: <source>` instead of `<source> as <source>`.
            adjusted_uri, collapse_range = unadjust_range(state, uri, collapse)
            edit = (adjusted_uri, TextEdit(; range = collapse_range, newText = ""))
        else
            range, newText = rename_occurrence_edit(fi, occurrence.tree, binfo.name, newName;
                ismacro, field = shorthand_field(occurrence.kind, ancestors))
            adjusted_uri, range = unadjust_range(state, uri, range)
            edit = (adjusted_uri, TextEdit(; range, newText))
        end
        push!(seen_edits, edit)
        if approximate_edits !== nothing && (target_is_approximate || occurrence.approximate)
            push!(approximate_edits, edit)
        end
    end
    return nothing
end

# Classify a `:decl` occurrence sitting inside an `import`/`using` statement.
# Returns one of:
# - `:regular`        — not in an `import`/`using`; treat as a normal rename.
# - `:alias`          — the identifier is the alias of an `:as` node (`using M: foo as bar`);
#                       a standard replace renames only the alias.
# - `:needs_as`       — the identifier is a bare source name in an `import`/`using` form that
#                       accepts `as` (any `import` form, or `using M: name` inside a colon list);
#                       we rewrite `name` → `name as newname` and rename local uses as usual.
# - `:implicit_bare`  — bare source name in `using M`, `using M, N`, or `using M.N` where
#                       `using ... as ...` is not legal syntax; fall back to a standard replace
#                       (breaks code, but matches the rename policy for implicit imports).
function classify_import_rename(st0_top::SyntaxTree, id_byte_range::UnitRange{Int}, kind::Symbol)
    kind === :decl || return :regular
    bas = byte_ancestors(st0_top, id_byte_range)
    import_stmt_idx = findfirst(b::SyntaxTree -> JS.head(b) in (:import, :using), bas)
    isnothing(import_stmt_idx) && return :regular
    has_colon = false
    for i = 1:import_stmt_idx-1
        k = JS.head(bas[i])
        if k === :as
            as_node = bas[i]
            if JS.numchildren(as_node) >= 2 && JS.byte_range(as_node[2]) == id_byte_range
                return :alias
            end
            return :regular
        elseif k === :(:)
            has_colon = true
        end
    end
    import_kind = JS.head(bas[import_stmt_idx])
    if import_kind === :import || has_colon
        return :needs_as
    end
    return :implicit_bare
end

# If the alias occurrence is being renamed back to the source name of its
# surrounding `:as` node, return the LSP range covering ` as <alias>` so a
# single empty-text edit can delete it. Otherwise return `nothing`.
function collapse_alias_to_source(
        st0_top::SyntaxTree, id_byte_range::UnitRange{Int}, fi::FileInfo,
        newName::String, ismacro::Bool
    )
    bas = byte_ancestors(st0_top, id_byte_range)
    as_idx = @something findfirst(b::SyntaxTree -> JS.head(b) === :as, bas) return nothing
    as_node = bas[as_idx]
    JS.numchildren(as_node) >= 2 || return nothing
    source_path = as_node[1]
    source_id = @something get_local_import_identifier(source_path) return nothing
    source_name = @something get_name_val(source_id) return nothing
    effective_new = ismacro ? "@" * newName : newName
    source_name == effective_new || return nothing
    source_range = jsobj_to_range(source_path, fi)
    alias_range = jsobj_to_range(as_node[2], fi)
    return Range(; start=source_range.var"end", var"end"=alias_range.var"end")
end

function get_file_rename(
        server::Server, uri::URI, fi::FileInfo, pos::Position, newName::String
    )
    state = server.state
    st0_top = build_syntax_tree(fi)
    offset = xy_to_offset(fi, pos)

    string_node = @something select_target_string(st0_top, offset) return nothing

    basedir = dirname(uri2filename(uri))
    resolved = @something(
        resolve_path_string_literal(string_node, basedir),
        return nothing)
    newPath = joinpath(basedir, newName)

    oldUri = filename2uri(resolved.path)
    newUri = filename2uri(newPath)
    renameFile = RenameFile(; oldUri, newUri)

    payload = @something string_literal_payload_range(string_node) return nothing
    _, range = unadjust_range(state, uri, byte_range_to_range(payload, fi))
    textEdit = TextEdit(; range, newText = newName)

    if supports(server, :workspace, :workspaceEdit, :documentChanges)
        textDocument = OptionalVersionedTextDocumentIdentifier(;
            uri, version = rename_edit_version(state, uri, fi.version))
        textDocumentEdit = TextDocumentEdit(; textDocument, edits = [textEdit])
        result = WorkspaceEdit(; documentChanges = [textDocumentEdit, renameFile])
    else
        result = WorkspaceEdit(; changes = Dict(uri => [textEdit]))
    end

    return (; result, error = nothing)
end
