# Configuration
# =============

function parse_analysis_override(x::Dict{String,Any})
    haskey(x, "path") ||
        error(lazy"Missing required field `path` in analysis_override")
    path_value = x["path"]
    path_value isa String ||
        error(lazy"Invalid `path` value in analysis_override for `$path_value`. Must be a string, got `$(typeof(path_value))`")

    path_glob = try
        Glob.FilenameMatch(path_value, "dp")
    catch e
        error(lazy"Invalid glob pattern in analysis_override for \"$path_value\": $(sprint(locked_showerror, e))")
    end

    on_include = get(x, "on_include", "stop")
    if !(on_include == "stop" || on_include == "skip")
        error(lazy"Invalid `on_include` value found in analysis_override for `$path_value`. Must be \"stop\" or \"skip\", got `$on_include`")
    end

    module_name = get(x, "module_name", nothing)
    if module_name !== nothing && !(module_name isa String)
        error(lazy"Invalid `module_name` value found in analysis_override for `$path_value`. Must be a string, got `$(typeof(module_name))`")
    end

    full_analysis = get(x, "full_analysis", false)
    if !(full_analysis isa Bool)
        error(lazy"Invalid `full_analysis` value found in analysis_override for `$path_value`. Must be a boolean, got `$(typeof(full_analysis))`")
    end

    return AnalysisOverride(path_glob, on_include::String, module_name, full_analysis)
end

# Cache lookup
# ============

get_analysis_info(manager::AnalysisManager, uri::URI) = get(load(manager.cache), uri, nothing)
get_analysis_info(f, manager::AnalysisManager, uri::URI) = get(f, load(manager.cache), uri)

# Collect URIs to search: the current file and all files in the same analysis unit
function collect_search_uris(server::Server, uri::URI)
    this_uri = canonical_cache_uri(server.state, uri)
    analysis_info = get_analysis_info(server.state.analysis_manager, this_uri)
    return collect_search_uris(this_uri, analysis_info)
end

function collect_search_uris(this_uri::URI, analysis_info::Union{Nothing,AnalysisInfo})
    uris_to_search = Set{URI}((this_uri,))
    if analysis_info isa AnalysisResult
        for analyzed_uri in analyzed_file_uris(analysis_info)
            push!(uris_to_search, analyzed_uri)
        end
    elseif analysis_info isa OutOfScope && Revise !== nothing
        # TODO: This implementation should be revisited when Revise is integrated into full-analysis
        out_of_scope = analysis_info
        if out_of_scope.module_context === FallbackAnalysisContext
            return uris_to_search
        end
        pkgid = Base.PkgId(something(out_of_scope.module_context, Main))
        @lock Revise.revise_lock begin
            pkgdata = Revise.getpkgdata(pkgid)
            if pkgdata !== nothing
                basedir = Revise.basedir(pkgdata)
                for file in Revise.srcfiles(pkgdata)
                    tracked_uri = filepath2uri(joinpath(basedir, file))
                    push!(uris_to_search, tracked_uri)
                end
            end
        end
    end
    return uris_to_search
end

function lookup_out_of_scope!(state::ServerState, uri::URI)
    result = find_analysis_env_path(state, uri)
    if result isa OutOfScope
        outofscope = result
        cache_out_of_scope!(state.analysis_manager, uri, outofscope)
        return outofscope
    elseif result isa KnownModule
        return OutOfScope(result.mod)
    end
    return nothing
end
# `canonical_cache_uri` normalizes notebook cell URIs (e.g. `vscode-notebook-cell://...`)
# to the underlying notebook URI before they reach `find_analysis_env_path`, which only
# understands `file://` and unsaved-buffer URIs. Without this, any feature that calls
# `get_context_info` for a cell URI would crash with `Unsupported URI: ...` whenever the
# analysis cache misses (e.g. semantic tokens requested while full-analysis is still
# running after `didOpen`).
gen_lookup_out_of_scope!(state::ServerState, uri::URI) =
    () -> lookup_out_of_scope!(state, canonical_cache_uri(state, uri))

function cache_out_of_scope!(manager::AnalysisManager, uri::URI, outofscope::OutOfScope)
    store!(manager.cache) do cache
        if get(cache, uri, nothing) === outofscope
            cache, nothing
        else
            local new_cache = copy(cache)
            new_cache[uri] = outofscope
            new_cache, nothing
        end
    end
end

# No analysis runs to publish the diagnostic of why full analysis skips the file.
function handle_out_of_scope_request!(
        server::Server, uri::URI, outofscope::OutOfScope, notify_diagnostics::Bool
    )
    cache_out_of_scope!(server.state.analysis_manager, uri, outofscope)
    if notify_diagnostics && outofscope.skip_reason !== nothing
        notify_diagnostics!(server, Set{URI}((uri,)))
    end
    return nothing
end

# Progress support
# ================

struct InstantiationRequest
    env_path::String
    entry::AnalysisEntry
    root_path::Union{String,Nothing} # used for progress
end

struct InstantiationProgressCaller <: RequestCaller
    uri::URI
    ins_request::InstantiationRequest
    invalidate::Bool
    notify_diagnostics::Bool
    debounce::Float64
    token::ProgressToken
end

struct InstantiationPromptProgressCaller <: RequestCaller
    ins_request::InstantiationRequest
    token::ProgressToken
end

struct InstantiationPromptCaller <: RequestCaller
    ins_request::InstantiationRequest
    progress_token::Union{Nothing,ProgressToken}
end

struct AnalysisProgressCaller <: RequestCaller
    uri::URI
    invalidate::Bool
    entry::AnalysisEntry
    notify_diagnostics::Bool
    debounce::Float64
    token::ProgressToken
end
cancellable_token_impl(rc::AnalysisProgressCaller) = rc.token

function request_instantiation_progress!(
        server::Server, uri::URI, ins_request::InstantiationRequest,
        invalidate::Bool, notify_diagnostics::Bool, debounce::Float64
    )
    id = unique_id("WorkDoneProgressCreateRequest_instantiation")
    token = unique_id("InstantiationProgress")
    caller = InstantiationProgressCaller(
        uri, ins_request, invalidate, notify_diagnostics, debounce, token)
    addrequest!(server, id => caller)
    params = WorkDoneProgressCreateParams(; token)
    send(server, WorkDoneProgressCreateRequest(; id, params))
end

function handle_instantiation_progress_response(
        server::Server, caller::InstantiationProgressCaller
    )
    (; uri, ins_request, invalidate, notify_diagnostics, debounce, token) = caller
    entry = do_instantiation_with_progress(server, ins_request, token)
    # Now request a new progress token for the analysis phase
    request_analysis_progress!(
        server, uri, invalidate, entry, notify_diagnostics, debounce)
end

function handle_instantiation_prompt_progress_response(
        server::Server, msg::Dict{Symbol,Any}, caller::InstantiationPromptProgressCaller
    )
    instantiation_decision(server, caller.ins_request.env_path) === :pending || return nothing
    progress_token = haskey(msg, :error) ? nothing : caller.token
    if progress_token !== nothing
        send_progress(server, progress_token,
            WorkDoneProgressBegin(;
                title = "Waiting for environment instantiation",
                message = instantiation_message_path(caller.ins_request),
                cancellable = false))
    end
    send_instantiation_prompt!(server, caller.ins_request, progress_token)
end

function request_analysis_progress!(
        server::Server, uri::URI, invalidate::Bool, @nospecialize(entry::AnalysisEntry),
        notify_diagnostics::Bool, debounce::Float64
    )
    id = unique_id("WorkDoneProgressCreateRequest_analysis")
    token = unique_id("AnalysisProgress")
    caller = AnalysisProgressCaller(
        uri, invalidate, entry, notify_diagnostics, debounce, token)
    addrequest!(server, id => caller)
    params = WorkDoneProgressCreateParams(; token)
    send(server, WorkDoneProgressCreateRequest(; id, params))
end

function handle_analysis_progress_response(
        server::Server, caller::AnalysisProgressCaller, cancel_flag::CancelFlag
    )
    (; uri, invalidate, entry, notify_diagnostics, debounce, token) = caller
    if is_abandoned_analysis_target(server, uri, entry)
        @static JETLS_DEV_MODE && @info "Ignored delayed progress response for closed editor-managed document" entry=progress_title(entry) uri
        return nothing
    end
    cancellable_token = CancellableToken(token, cancel_flag)
    schedule_analysis!(server, uri, entry, invalidate;
        cancellable_token, notify_diagnostics, debounce)
end

# Analysis workers
# ================

function start_signature_analysis_workers!(server::Server)
    manager = server.state.analysis_manager
    worker_tasks = manager.signature_worker_tasks
    isempty(worker_tasks) || error("The server has already started signature analysis workers")
    n_workers = max(1, Threads.threadpoolsize(:default) - 1)
    @static JETLS_DEV_MODE && @info "Starting $n_workers signature analysis workers"
    resize!(worker_tasks, n_workers)
    for i = 1:n_workers
        worker_tasks[i] = Threads.@spawn :default try
            signature_analysis_worker(server)
        catch err
            @error "Critical error happened in signature analysis worker"
            locked_display_error(stderr, err, catch_backtrace())
        end
    end
    return worker_tasks
end

function signature_analysis_worker(server::Server)
    queue = server.state.analysis_manager.signature_queue
    while true
        job = @something take!(queue) break
        try
            @tryinvokelatest job(server)
        finally
            notify(signature_analysis_completion(job))
        end
        yield()
    end
end

function run_signature_analysis_jobs!(
        server::Server, jobs::Vector{<:AbstractSignatureAnalysisJob}
    )
    queue = server.state.analysis_manager.signature_queue
    foreach(job -> put!(queue, job), jobs)
    foreach(job -> wait(signature_analysis_completion(job)), jobs)
    return nothing
end

function stop_signature_analysis_workers(server::Server)
    manager = server.state.analysis_manager
    worker_tasks = manager.signature_worker_tasks
    for _ in worker_tasks
        put!(manager.signature_queue, nothing)
    end
    foreach(wait, worker_tasks)
    return nothing
end

function start_analysis_worker!(server::Server)
    @static JETLS_DEV_MODE && @info "Starting analysis worker"
    worker_task = server.state.analysis_manager.worker_task
    isassigned(worker_task) && error("The server has already started an analysis worker")
    task = Threads.@spawn :default try
        analysis_worker(server)
    catch err
        @error "Critical error happened in analysis worker"
        locked_display_error(stderr, err, catch_backtrace())
    end
    worker_task[] = task
    return task
end

# Analysis queue processing implementation (analysis serialized per AnalysisEntry)
function analysis_worker(server::Server)
    while true
        request = take!(server.state.analysis_manager.queue)
        request === nothing && break
        @tryinvokelatest resolve_analysis_request(server, request)
        GC.safepoint()
    end
end

function stop_analysis_worker(server::Server)
    manager = server.state.analysis_manager
    worker_task = manager.worker_task
    isassigned(worker_task) || return nothing
    task = worker_task[]
    istaskdone(task) || put!(manager.queue, nothing)
    wait(task)
    return nothing
end

# Analysis worker pipeline
# ========================

"""
    request_analysis!(server::Server, uri::URI, invalidate::Bool; wait::Bool=false, notify_diagnostics::Bool=true)

Driver function that requests full-analysis for a file.

When the client supports `window/workDoneProgress` and `wait=false`, this function issues
server-initiated progress tokens for both environment instantiation (if needed) and the
subsequent analysis phase, then returns immediately. The actual work is performed
asynchronously when the client confirms each progress token.

When `wait=true` or progress is not supported, the function performs the work synchronously
and blocks until analysis completes.

The `invalidate` parameter affects generation management: when `true`, the generation counter
is incremented to ensure analysis runs even if the file content hasn't changed since the
last analysis (useful for save-triggered re-analysis).

The `notify_diagnostics` parameter controls whether to send diagnostic notifications after
analysis completes (used by tests to suppress notifications).
"""
function request_analysis!(
        server::Server, uri::URI, invalidate::Bool;
        wait::Bool = false,
        notify_diagnostics::Bool = true,
        cancellable_token::Union{Nothing,CancellableToken} = nothing,
        debounce::Float64 = get_config(server, :full_analysis, :debounce),
    )
    manager = server.state.analysis_manager
    prev_info = get_analysis_info(manager, uri)

    if prev_info isa OutOfScope
        return handle_out_of_scope_request!(server, uri, prev_info, notify_diagnostics)
    end

    local entry::AnalysisEntry
    if prev_info isa AnalysisResult
        entry = prev_info.entry
    else
        # prev_info === nothing: fresh analysis
        phase1_result = lookup_analysis_entry(server, uri)
        if phase1_result isa OutOfScope
            return handle_out_of_scope_request!(server, uri, phase1_result, notify_diagnostics)
        elseif phase1_result isa InstantiationRequest
            if !wait && request_instantiation_prompt!(
                    server, uri, phase1_result, invalidate, notify_diagnostics, debounce)
                return nothing
            elseif (!wait && supports(server, :window, :workDoneProgress) &&
                    should_request_instantiation_progress(server, phase1_result.env_path))
                request_instantiation_progress!(
                    server, uri, phase1_result, invalidate, notify_diagnostics, debounce)
                return nothing
            else
                entry = do_instantiation(server, phase1_result)
            end
        else
            entry = phase1_result::AnalysisEntry
            unincluded = unincluded_file_out_of_scope(manager, uri, entry)
            if unincluded !== nothing
                return handle_out_of_scope_request!(server, uri, unincluded, notify_diagnostics)
            end
        end
    end

    if !wait && supports(server, :window, :workDoneProgress)
        request_analysis_progress!(
            server, uri, invalidate, entry, notify_diagnostics, debounce)
    else
        completion = Base.Event()
        schedule_analysis!(server, uri, entry, invalidate;
            completion, cancellable_token, notify_diagnostics, debounce)
        wait && Base.wait(completion)
    end
end

"""
    schedule_analysis!(
        server::Server, uri::URI, entry::AnalysisEntry, invalidate::Bool;
        ...)

Schedule analysis for a confirmed entry. This is called after entry lookup is complete.
Handles generation management, debouncing, and queueing.

The `pending_analyses` mechanism ensures that analyses for the same `AnalysisEntry` are
serialized (never run concurrently), which is essential for correctness when multiple
analysis workers exist. When a new request arrives while an entry is being analyzed,
it's stored as pending rather than queued, and processed after the current analysis
completes. This also provides optimization by coalescing rapid successive requests
(e.g., from frequent saves) - only the latest pending request is kept.

The `generation` check (`is_generation_analyzed`) is a related but separate optimization
that skips analysis when the file content hasn't changed since the last analysis.

An invalidating request starts 1 second after the last one for the entry, which merges
successive saves, but not before the unit has rested for as long as its last reanalysis took,
so that frequent saves don't keep a large unit under constant analysis. `debounce` limits the
whole wait.
"""
function schedule_analysis!(
        server::Server, uri::URI, @nospecialize(entry::AnalysisEntry), invalidate::Bool;
        completion::Base.Event = Base.Event(),
        cancellable_token::Union{Nothing,CancellableToken} = nothing,
        notify_diagnostics::Bool = true,
        debounce::Float64 = get_config(server, :full_analysis, :debounce),
    )
    manager = server.state.analysis_manager

    store!(manager.tracked_entries) do entries
        get(entries, entry, nothing) == uri && return entries, nothing
        new_entries = copy(entries)
        new_entries[entry] = uri
        return new_entries, nothing
    end

    generation = invalidate ? increment_generation!(manager, entry) : get_generation(manager, entry)

    if invalidate
        # Unsaved buffers are invalidated on every edit rather than on save
        settle = min(debounce, isunsaveduri(uri) ? 3.0 : 1.0)
        now = time()
        request = AnalysisRequest(
            entry, uri, generation, cancellable_token, notify_diagnostics, completion;
            start_after = now + settle, start_by = now + debounce)
        cancel_debounced_request!(manager, request)
        queue_request_when_due!(server, request)
    elseif haskey(load(manager.debounced), entry)
        # The analysis that waits there covers this request
        notify(completion)
    else
        request = AnalysisRequest(
            entry, uri, generation, cancellable_token, notify_diagnostics, completion)
        queue_request!(server, request)
    end
end

function analysis_start_time(manager::AnalysisManager, request::AnalysisRequest)
    analyzed = get(load(manager.analyzed_generations), request.entry, nothing)
    rest_until = analyzed === nothing ? 0.0 : analyzed.rest_until
    return min(max(request.start_after, rest_until), request.start_by)
end

function queue_request_when_due!(server::Server, request::AnalysisRequest)
    manager = server.state.analysis_manager
    delay = analysis_start_time(manager, request) - time()
    delay > 0 || return queue_request!(server, request)
    superseded = store!(manager.debounced) do debounced
        # Keep the timer of the newer request
        is_superseded_request(manager, request) && return debounced, true
        timer = Timer(delay) do timer
            pop_debounce_timer!(manager, request.entry, timer) || return
            # An analysis that finished in the meantime may have extended the wait
            queue_request_when_due!(server, request)
        end
        new_debounced = copy(debounced)
        new_debounced[request.entry] = timer, request.completion
        return new_debounced, false
    end
    superseded && notify(request.completion)
    return nothing
end

# Returns `false` if `timer` has been cancelled in the meantime.
function pop_debounce_timer!(manager::AnalysisManager, entry::AnalysisEntry, timer::Timer)
    return store!(manager.debounced) do debounced
        haskey(debounced, entry) && first(debounced[entry]) === timer || return debounced, false
        new_debounced = copy(debounced)
        delete!(new_debounced, entry)
        return new_debounced, true
    end
end

function cancel_debounced_request!(manager::AnalysisManager, request::AnalysisRequest)
    return store!(manager.debounced) do debounced
        haskey(debounced, request.entry) || return debounced, nothing
        is_superseded_request(manager, request) && return debounced, nothing
        debounce_timer, debounce_completion = debounced[request.entry]
        close(debounce_timer)
        @static JETLS_DEV_MODE && @info "Cancelled analysis debounce timer:" entry=progress_title(request.entry) uri=request.uri generation=request.generation
        notify(debounce_completion)
        new_debounced = copy(debounced)
        delete!(new_debounced, request.entry)
        return new_debounced, nothing
    end
end

function queue_request!(server::Server, request::AnalysisRequest)
    manager = server.state.analysis_manager
    if is_superseded_request(manager, request)
        @static JETLS_DEV_MODE && @info "Skipped superseded analysis request before queueing" entry=progress_title(request.entry) uri=request.uri generation=request.generation
        notify(request.completion)
        return nothing
    end
    # Check if already analyzing and handle pending requests.
    # This check must happen here (after debounce) rather than in request_analysis!,
    # otherwise multiple debounced requests for the same entry could all pass the check
    # and end up in the queue, causing duplicate analyses with multiple workers.
    should_queue, cancelled_request = store!(manager.pending_analyses) do analyses
        if haskey(analyses, request.entry)
            # Already analyzing - store as pending (replaces any older pending request)
            old_request = analyses[request.entry]
            if old_request !== nothing && old_request.generation >= request.generation
                return analyses, (false, request)
            end
            local new_analyses = copy(analyses)
            new_analyses[request.entry] = request
            return new_analyses, (false, old_request)
        else
            # Not analyzing - mark as analyzing and queue
            local new_analyses = copy(analyses)
            new_analyses[request.entry] = nothing
            return new_analyses, (true, nothing)
        end
    end
    if cancelled_request !== nothing
        @static JETLS_DEV_MODE && @info "Cancelled duplicated pending analysis request:" entry=progress_title(cancelled_request.entry) uri=cancelled_request.uri generation=cancelled_request.generation
        notify(cancelled_request.completion)
    end
    should_queue && put!(manager.queue, request)
    return nothing
end

function resolve_analysis_request(server::Server, request::AnalysisRequest)
    manager = server.state.analysis_manager

    if is_superseded_request(manager, request)
        @static JETLS_DEV_MODE && @info "Skipped superseded analysis request" entry=progress_title(request.entry) uri=request.uri generation=request.generation
        @goto next_request
    end

    if is_generation_analyzed(manager, request)
        # Skip if this generation was already analyzed (no new changes since last analysis)
        @static JETLS_DEV_MODE && @info "Skipped analysis for unchanged analysis unit" entry=progress_title(request.entry) uri=request.uri generation=get_generation(manager,request.entry)
        @goto next_request
    end

    if is_abandoned_request(server, request)
        @static JETLS_DEV_MODE && @info "Skipped analysis for closed editor-managed document" entry=progress_title(request.entry) uri=request.uri
        cleanup_analysis_entry_state!(manager, request.entry)
        @goto next_request
    end

    if is_taken_over_request(manager, request)
        @static JETLS_DEV_MODE && @info "Skipped analysis for script that another unit includes" entry=progress_title(request.entry) uri=request.uri
        cleanup_analysis_entry_state!(manager, request.entry)
        request.notify_diagnostics && notify_diagnostics!(server, Set{URI}((request.uri,)))
        @goto next_request
    end

    if is_entry_file_deleted(server, request.entry)
        @static JETLS_DEV_MODE && @info "Skipped analysis for deleted entry file" entry=progress_title(request.entry) uri=request.uri
        clear_analysis_result!(server, request)
        @goto next_request
    end

    execution = AnalysisExecution(request, current_analysis_result(manager, request))
    prev_result = execution.prev_result

    if has_any_parse_errors(server, execution)
        @static JETLS_DEV_MODE && @info "Requested analysis unit has parse errors" entry=progress_title(request.entry) uri=request.uri generation=get_generation(manager,request.entry)
        @goto next_request
    end

    cancellable_token = request.cancellable_token
    if cancellable_token !== nothing
        begin_full_analysis_progress(server, cancellable_token, request.entry, prev_result === nothing)
    end

    s = time()
    @static JETLS_DEV_MODE && @info "Executing analysis for:" entry=progress_title(request.entry) uri=request.uri generation=get_generation(manager,request.entry)
    local cleanup::Bool = local failed::Bool = false
    local prune::Bool = true
    analysis_result = try
        result, cleanup, prune = execute_analysis(server, execution)
        result
    catch err
        @error "Error in `execute_analysis` for " request
        locked_display_error(stderr, err, catch_backtrace())
        failed = true
    finally
        if cancellable_token !== nothing
            end_full_analysis_progress(server, cancellable_token)
        end
        if cleanup && prev_result !== nothing
            cleanup_prev_methods(prev_result)
        end
        clear_pkg_registry_cache!()
        failed && @goto next_request
    end
    @assert !(analysis_result isa Bool)

    tm = round(time() - s, digits=2)
    @static JETLS_DEV_MODE && @info "Analysis completed in $tm seconds:" entry=progress_title(request.entry) uri=request.uri generation=get_generation(manager,request.entry)

    if is_abandoned_request(server, request)
        @static JETLS_DEV_MODE && @info "Discarding analysis result for closed editor-managed document" entry=progress_title(request.entry) uri=request.uri
        discard_abandoned_analysis!(server, request, analysis_result)
        @goto next_request
    end

    pruned_uris = update_analysis_cache!(server.state, analysis_result; prune)
    # `didClose` may have run between the check above and this cache write, in which case
    # its `cleanup_analysis_state!` found nothing to pop.
    if is_abandoned_request(server, request)
        @static JETLS_DEV_MODE && @info "Discarding analysis result stored after its editor-managed document was closed" entry=progress_title(request.entry) uri=request.uri
        discard_abandoned_analysis!(server, request, analysis_result)
        @goto next_request
    end
    cache_unincluded_files!(server.state, request, analysis_result, prev_result)
    mark_analyzed_generation!(manager, request)
    update_lowering_undef_globals!(server, analysis_result)
    # The first analysis takes longer than the later ones, and saves rarely follow it closely
    if prev_result !== nothing
        now = time()
        rest_analyzed_unit!(manager, request.entry, #=rest_until=#now + (now - s))
    end
    request.notify_diagnostics && notify_diagnostics!(server)
    notify_pruned_uris!(server, request, pruned_uris)
    # Top-level errors can skip signature analysis and its intermediate context refresh.
    if !execution.context_refreshed
        request_diagnostic_refresh!(server)
        request_codelens_refresh!(server)
    end

    @label next_request

    notify(request.completion)

    # Check for pending request and re-queue if exist
    pending_request = store!(manager.pending_analyses) do analyses
        if haskey(analyses, request.entry)
            new_analyses = copy(analyses)
            pending = pop!(new_analyses, request.entry)
            return new_analyses, pending
        end
        return analyses, nothing
    end
    pending_request === nothing || queue_request_when_due!(server, pending_request)
    return nothing
end

function increment_generation!(manager::AnalysisManager, @nospecialize entry::AnalysisEntry)
    some = Some{AnalysisEntry}(entry)
    store!(manager.current_generations) do generations
        new_generations = copy(generations)
        generation = get(new_generations, some.value, 0) + 1
        new_generations[some.value] = generation
        return new_generations, generation
    end
end

get_generation(manager::AnalysisManager, @nospecialize entry::AnalysisEntry) =
    get(load(manager.current_generations), entry, 0)

is_superseded_request(manager::AnalysisManager, request::AnalysisRequest) =
    request.generation < get_generation(manager, request.entry)

function is_generation_analyzed(manager::AnalysisManager, request::AnalysisRequest)
    analyzed = @something get(load(manager.analyzed_generations), request.entry, nothing) return false
    return analyzed.generation == request.generation
end

function has_any_parse_errors(server::Server, execution::AnalysisExecution)
    prev_result = @something execution.prev_result return false
    return any(analyzed_file_uris(prev_result)) do uri
        (; parsed_stream) = @something (isunsaveduri(uri) ?
            get_file_info(server.state, uri) :
            get_saved_file_info(server.state, uri)) return false
        return JS.any_error(parsed_stream)
    end
end

# Analysis of a file with parse errors lowers the code recovered from them, which may fail
# with a syntax error. JETLS/live reports the parse errors, so this one is not reported.
function is_parse_error_recovery_report(interp::LSInterpreter, @nospecialize(report))
    report isa JET.LoweringErrorReport && !isdefined(report, :st) || return false
    isassigned(interp.current_node) || return false
    return contains_error_node(interp.current_node[])
end

function contains_error_node(node::JS.SyntaxNode)
    JS.is_error(JS.kind(node)) && return true
    JS.is_leaf(node) && return false
    return any(contains_error_node, JS.children(node))
end

function current_analysis_result(manager::AnalysisManager, request::AnalysisRequest)
    info = get_analysis_info(manager, request.uri)
    if info isa AnalysisResult && info.entry == request.entry
        return info
    end
    return find_entry_result(manager, request.entry)
end

function find_entry_result(manager::AnalysisManager, @nospecialize entry::AnalysisEntry)
    for (_, info) in load(manager.cache)
        info isa AnalysisResult && info.entry == entry && return info
    end
    return nothing
end

# A file that the complete analysis of its unit does not reach is not `include`d by the
# entry file: report that instead of analyzing the unit again for the file.
function unincluded_file_out_of_scope(
        manager::AnalysisManager, uri::URI, @nospecialize entry::AnalysisEntry
    )
    result = @something find_entry_result(manager, entry) return nothing
    (result.complete && uri ∉ analyzed_file_uris(result)) || return nothing
    return OutOfScope(FallbackAnalysisContext, UnincludedFile(entryuri(entry)))
end

# `prev_result` lists the files that the unit no longer `include`s, which the cache may
# already have dropped when the intermediate result was stored.
function cache_unincluded_files!(
        state::ServerState, request::AnalysisRequest, analysis_result::AnalysisResult,
        prev_result::Union{Nothing,AnalysisResult}
    )
    analysis_result.complete || return nothing
    manager = state.analysis_manager
    entry = analysis_result.entry
    candidates = Set{URI}((request.uri,))
    prev_result === nothing || union!(candidates, covered_file_uris(prev_result))
    for uri in candidates
        uri.scheme == "file" && isfile(uri2filepath(uri)::String) || continue
        uri in analyzed_file_uris(analysis_result) && continue
        get_analysis_info(manager, uri) === nothing || continue
        find_analysis_entry(state, uri) == entry || continue
        cache_out_of_scope!(manager, uri,
            OutOfScope(FallbackAnalysisContext, UnincludedFile(entryuri(entry))))
    end
    return nothing
end

is_method_disabled(m::Method) = m.dispatch_status == 0x00

# Delete methods defined in previous analysis modules.
# This doesn't free memory (Method objects remain in Core.methodtable), but removes them
# from reflection APIs like `methods()`, preventing stale methods from appearing in
# signature help or completions.
function cleanup_prev_methods(prev_result::AnalysisResult)
    prev_modules = IdSet{Module}()
    for analyzed_file_info in values(prev_result.analyzed_file_infos)
        for module_range_info in analyzed_file_info.module_range_infos
            push!(prev_modules, last(module_range_info))
        end
    end
    methods_to_delete = Method[]
    Base.visit(Core.methodtable) do m::Method
        if parentmodule(m) in prev_modules && !is_method_disabled(m)
            push!(methods_to_delete, m)
        end
    end
    for m in methods_to_delete
        is_method_disabled(m) && continue
        try
            Base.delete_method(m)
        catch e
            @static JETLS_DEV_MODE && @warn "Failed to delete method $m" disabled=is_method_disabled(m)
            @static JETLS_DEV_MODE && locked_showerror(stderr, e, catch_backtrace())
        end
    end
end

# An analysis target is "abandoned" once its document is no longer
# editor-managed: `file_cache` empty for an unsaved (`untitled:`/`buffer:`) URI,
# or `notebook_cache` empty for a notebook entry. Any remaining work would only
# re-populate caches that `didClose` has cleaned up.
function is_abandoned_analysis_target(server::Server, uri::URI, entry::AnalysisEntry)
    state = server.state
    if isunsaveduri(uri)
        return get_file_info(state, uri) === nothing
    end
    if (entry isa ScriptAnalysisEntry || entry isa ScriptInEnvAnalysisEntry) && entry.isnotebook
        # `uri` may be a script that the notebook `include`s
        return !is_notebook_uri(state, entryuri(entry))
    elseif is_notebook_uri(uri)
        return !is_notebook_uri(state, uri)
    end
    return false
end

is_abandoned_request(server::Server, request::AnalysisRequest) =
    is_abandoned_analysis_target(server, request.uri, request.entry)

# A script that another unit `include`s belongs to that unit, from which its own analysis
# would take it back, e.g. when the script was opened while that unit was being analyzed.
# The single analysis worker runs one analysis at a time, so no other unit can take the
# script over once its analysis has started.
function is_taken_over_request(manager::AnalysisManager, request::AnalysisRequest)
    entry = request.entry
    entry isa ScriptAnalysisEntry || entry isa ScriptInEnvAnalysisEntry || return false
    info = get_analysis_info(manager, entry.uri)
    return info isa AnalysisResult && info.entry != entry
end

# An open entry file is analyzed from its last saved content even after its deletion
function is_entry_file_deleted(server::Server, entry::AnalysisEntry)
    entry isa NewAnalysisEntry && return false
    uri = entryuri(entry)
    uri.scheme == "file" || return false
    get_saved_file_info(server.state, uri) === nothing || return false
    return !isfile(uri2filepath(uri)::String)
end

# Keeps the unit in `tracked_entries`, for it to be analyzed again once the entry file is back
function clear_analysis_result!(server::Server, request::AnalysisRequest)
    prev_result = @something find_entry_result(
        server.state.analysis_manager, request.entry) return nothing
    (; entry, analyzer, actual2virtual, world) = prev_result
    empty_result = AnalysisResult(entry, URI2Diagnostics(), analyzer,
        Dict{URI,JET.AnalyzedFileInfo}(), actual2virtual, world)
    removed_uris = update_analysis_cache!(server.state, empty_result)
    analyzed_by_interpreter(entry) && cleanup_prev_methods(prev_result)
    notify_pruned_uris!(server, request, removed_uris)
    request_diagnostic_refresh!(server)
    return nothing
end

# Drops what the analysis of a closed editor-managed document leaves behind: the methods
# it defined and the cache entry it wrote. `cleanup_analysis_state!` on `didClose` only
# pops what was cached at that time, so the intermediate result written mid-analysis
# (`cache_intermediate_analysis_result!`) or a final result stored right after the
# abandonment check would otherwise outlive the close and be published under the
# notebook URI, never localized to its cells.
function discard_abandoned_analysis!(
        server::Server, request::AnalysisRequest, analysis_result::AnalysisResult
    )
    manager = server.state.analysis_manager
    popped = pop_analysis_info!(manager, request.uri)
    popped isa AnalysisResult && popped !== analysis_result && cleanup_prev_methods(popped)
    cleanup_prev_methods(analysis_result)
    cleanup_analysis_entry_state!(manager, request.entry)
end

"""
    cleanup_analysis_state!(server::Server, uri::URI)

Drop the analysis state for `uri` when its editor-managed lifecycle ends —
unsaved (`untitled:`/`buffer:`) buffers and notebooks. These share two
properties that make cleanup both safe and necessary:

1. The analysis unit covers nothing but `uri` and the scripts that it `include`s,
   so removing it from `manager.cache` only leaves those scripts without analysis.
   They are published again, without the diagnostics of the removed unit.
2. Methods defined during analysis live in gensym'd virtual modules, so
   `cleanup_prev_methods` can safely `delete_method` them; otherwise they
   leak as ghost entries in completions/signature help.

For notebooks there is the additional motivation that the on-disk `.ipynb` JSON
is not directly analyzable as Julia source, so leaving the cache entry would
let the workspace diagnostics worker fall through and emit spurious diagnostics
for the raw JSON.

Saved `.jl` files are intentionally NOT cleaned up here. They violate both
properties: a `PackageSourceAnalysisEntry` covers every file in the package
(removing one would tear out siblings' cached analysis), and Revise-based
package analysis registers `module_range_infos` against the user's real
modules, so `cleanup_prev_methods` would delete the user's live methods.
Keeping the cache also lets the workspace diagnostics worker keep reporting
disk-based diagnostics after close.

This only handles state already known when `didClose` runs. Delayed progress
responses are ignored, while any in-flight or queued analysis is short-circuited
and cleaned up by `is_abandoned_request` checks in `resolve_analysis_request`.
"""
function cleanup_analysis_state!(server::Server, uri::URI)
    manager = server.state.analysis_manager
    prev_result = get_analysis_info(manager, uri)
    if prev_result isa AnalysisResult
        cleanup_analysis_entry_state!(manager, prev_result.entry)
    end
    popped_result = pop_analysis_info!(manager, uri)
    if popped_result isa AnalysisResult
        if !(prev_result isa AnalysisResult) || popped_result.entry != prev_result.entry
            cleanup_analysis_entry_state!(manager, popped_result.entry)
        end
        cleanup_prev_methods(popped_result)
        included_uris = filter(covered_file_uris(popped_result)) do covered_uri::URI
            covered_uri != uri && get_analysis_info(manager, covered_uri) === nothing
        end
        isempty(included_uris) || notify_diagnostics!(server, included_uris)
    end
end

function cleanup_analysis_entry_state!(manager::AnalysisManager, entry::AnalysisEntry)
    store!(manager.tracked_entries) do entries
        haskey(entries, entry) || return entries, nothing
        new_entries = copy(entries)
        delete!(new_entries, entry)
        return new_entries, nothing
    end
    store!(manager.debounced) do debounced
        haskey(debounced, entry) || return debounced, nothing
        timer, completion = debounced[entry]
        close(timer)
        notify(completion)
        new_debounced = copy(debounced)
        delete!(new_debounced, entry)
        return new_debounced, nothing
    end
    store!(manager.current_generations) do gens
        haskey(gens, entry) || return gens, nothing
        new_gens = copy(gens)
        delete!(new_gens, entry)
        return new_gens, nothing
    end
    store!(manager.analyzed_generations) do gens
        haskey(gens, entry) || return gens, nothing
        new_gens = copy(gens)
        delete!(new_gens, entry)
        return new_gens, nothing
    end
end

function pop_analysis_info!(manager::AnalysisManager, uri::URI)
    return store!(manager.cache) do cache
        prev_result = get(cache, uri, nothing)
        prev_result === nothing && return cache, nothing
        new_cache = copy(cache)
        if prev_result isa AnalysisResult
            # another unit may have taken over some files of `prev_result`
            for (cached_uri, info) in cache
                info isa AnalysisResult && info.entry == prev_result.entry || continue
                delete!(new_cache, cached_uri)
            end
        else
            delete!(new_cache, uri)
        end
        return new_cache, prev_result
    end
end

# `prune` drops the cached files of the same entry that `analysis_result` does not cover,
# which is valid only when it covers every file of the unit. Those without module context are
# always dropped, since the previous analysis added them only for their diagnostics.
function update_analysis_cache!(
        state::ServerState, analysis_result::AnalysisResult; prune::Bool = true
    )
    manager = state.analysis_manager
    covered_uris = covered_file_uris(analysis_result)
    prev_cache = load(manager.cache)
    removed_uris, superseded_results = store!(manager.cache) do cache
        new_cache = copy(cache)
        removed = URI[]
        for (uri, info) in cache
            if (info isa AnalysisResult && info.entry == analysis_result.entry &&
                uri ∉ covered_uris && (prune || !haskey(info.analyzed_file_infos, uri)))
                delete!(new_cache, uri)
                push!(removed, uri)
            end
        end
        displaced = AnalysisResult[]
        for uri in covered_uris
            info = get(cache, uri, nothing)
            if (info isa AnalysisResult && info.entry != analysis_result.entry &&
                !CC.contains_is(displaced, info))
                push!(displaced, info)
            end
            new_cache[uri] = analysis_result
        end
        superseded = filter(displaced) do result
            !any(values(new_cache)) do info
                info isa AnalysisResult && info.entry == result.entry
            end
        end
        return new_cache, (removed, superseded)
    end
    cleanup_superseded_units!(manager, superseded_results)
    clear_deprecated_binding_cache!(state)
    # Cached occurrences embed `binfo.mod` from the module context that was in effect when
    # they were computed. Analysis modes that use virtualized contexts
    # (scripts, old package mode) mint a fresh gensym'd virtual module on every successful
    # run, so the module identity changes between consecutive reanalyses.
    # Invalidate so lowering-based LSP handlers recompute under then current module context.
    # Revise-based analysis keeps module identity stable across runs, so we
    # skip invalidation when `module_range_infos` is unchanged.
    for uri in Iterators.flatten((covered_uris, removed_uris))
        clear_inferred_context_cache!(state, uri)
        if module_range_infos_unchanged(prev_cache, analysis_result, uri)
            continue
        end
        invalidate_binding_occurrences_cache!(state, uri)
        invalidate_per_file_diagnostics_cache!(state, uri)
    end
    return removed_uris
end

# Another unit now covers every file of these units, e.g. a script that `include`s a script
# analyzed alone before, and analyzing them again would take the files back. The state of a
# unit with a queued analysis is still in use; for a script, `is_taken_over_request` skips
# that analysis and cleans the state up instead.
function cleanup_superseded_units!(manager::AnalysisManager, superseded::Vector{AnalysisResult})
    isempty(superseded) && return nothing
    pending_analyses = load(manager.pending_analyses)
    for result in superseded
        # Revise-based analysis defines its methods in the user's real modules
        analyzed_by_interpreter(result.entry) && cleanup_prev_methods(result)
        haskey(pending_analyses, result.entry) && continue
        cleanup_analysis_entry_state!(manager, result.entry)
    end
    return nothing
end

# `notify_diagnostics!(server)` only publishes the files in the cache, so the files that
# `update_analysis_cache!` dropped would keep their published diagnostics.
function notify_pruned_uris!(server::Server, request::AnalysisRequest, pruned_uris::Vector{URI})
    request.notify_diagnostics && !isempty(pruned_uris) || return nothing
    notify_diagnostics!(server, Set{URI}(pruned_uris))
end

function module_range_infos_unchanged(
        prev_cache::Dict{URI,AnalysisInfo}, new_result::AnalysisResult, uri::URI,
    )
    prev_result = get(prev_cache, uri, nothing)
    prev_result isa AnalysisResult || return false
    prev_safi = @something analyzed_file_info(prev_result, uri) return false
    new_safi = @something analyzed_file_info(new_result, uri) return false
    return prev_safi.module_range_infos == new_safi.module_range_infos
end

function mark_analyzed_generation!(manager::AnalysisManager, request::AnalysisRequest)
    store!(manager.analyzed_generations) do generations
        new_generations = copy(generations)
        new_generations[request.entry] = AnalyzedGeneration(request.generation, #=rest_until=#0.0)
        return new_generations, nothing
    end
end

function rest_analyzed_unit!(
        manager::AnalysisManager, @nospecialize(entry::AnalysisEntry), rest_until::Float64
    )
    some = Some{AnalysisEntry}(entry)
    store!(manager.analyzed_generations) do generations
        # `didClose` may have dropped the entry since the analysis finished
        analyzed = @something get(generations, some.value, nothing) return (generations, nothing)
        new_generations = copy(generations)
        new_generations[some.value] = AnalyzedGeneration(analyzed.generation, rest_until)
        return new_generations, nothing
    end
end

function execute_analysis(server::Server, execution::AnalysisExecution)
    request = execution.request
    entry = request.entry

    if entry isa PackageExtensionAnalysisEntry
        return package_extension_analysis_result(server, entry), false, true
    end

    if entry isa NewAnalysisEntry
        env_path = entry.env_path
        result = if env_path === nothing
            analyze_package_with_revise(server, execution, entry.pkgid)
        else
            activate_with_early_release(env_path) do activation_done
                analyze_package_with_revise(server, execution, entry.pkgid, activation_done)
            end::AnalysisResult
        end
        return result, false, true
    end

    interp, result = if entry isa ScriptAnalysisEntry
        analyze_parsed_if_exist(server, execution)
    elseif entry isa ScriptInEnvAnalysisEntry
        activate_with_early_release(entry.env_path) do activation_done
            analyze_parsed_if_exist(server, execution; activation_done)
        end::Tuple{LSInterpreter,JET.JETToplevelResult}
    elseif entry isa PackageSourceAnalysisEntry
        activate_with_early_release(entry.env_path) do activation_done
            analyze_parsed_if_exist(server, execution, entry.pkgid; activation_done)
        end::Tuple{LSInterpreter,JET.JETToplevelResult}
    elseif entry isa PackageTestAnalysisEntry
        activate_with_early_release(entry.env_path) do activation_done
            analyze_parsed_if_exist(server, execution; activation_done)
        end::Tuple{LSInterpreter,JET.JETToplevelResult}
    else error("Unsupported analysis entry $entry") end

    return new_analysis_result(interp, result)
end

function begin_full_analysis_progress(
        server::Server, cancellable_token::CancellableToken,
        @nospecialize(entry::AnalysisEntry), initial_analysis::Bool,
    )
    title = (initial_analysis ? "Analyzing" : "Reanalyzing") * " " * progress_title(entry)
    send_progress(server, cancellable_token.token,
        WorkDoneProgressBegin(;
            title,
            cancellable = true,
            message = "Analysis started",
            percentage = 0))
    yield_to_endpoint()
end

function end_full_analysis_progress(server::Server, cancellable_token::CancellableToken)
    send_progress(server, cancellable_token.token,
        WorkDoneProgressEnd(; message = "Analysis completed"))
end

function analyze_parsed_if_exist(
        server::Server, execution::AnalysisExecution, args...;
        activation_done::Union{Nothing,Base.Event} = nothing
    )
    request = execution.request
    uri = entryuri(request.entry)
    jetconfigs = getjetconfigs(server, request.entry)
    interp = LSInterpreter(server, execution; activation_done)
    if isunsaveduri(uri)
        # Unsaved buffers (`untitled:`/`buffer:`) are never persisted to the
        # `saved_file_cache`; consult the live `file_cache` instead. When that is
        # also empty (e.g. the buffer was closed before a debounced analysis fired),
        # fall back to analyzing empty text so any methods previously defined by
        # this entry get cleaned up.
        filename = uri2filename(uri)
        fi = get_file_info(server.state, uri)
        if isnothing(fi)
            return interp, JET.analyze_and_report_text!(interp, "", filename, args...; jetconfigs...)
        else
            interp.analyzed_texts[uri] = fi
            syntax_node = JS.build_tree(JS.SyntaxNode, fi.parsed_stream; filename)
            return interp, JET.analyze_and_report_expr!(interp, syntax_node, filename, args...; jetconfigs...)
        end
    end
    fi = @something get_saved_file_info(server.state, uri) begin
        filepath = @something uri2filepath(uri) error(lazy"Unsupported URI: $uri")
        text = read(filepath, String)
        interp.analyzed_texts[uri] = text
        return interp, JET.analyze_and_report_text!(interp, text, filepath, args...; jetconfigs...)
    end
    interp.analyzed_texts[uri] = fi
    filename = uri2filename(uri)
    return interp, JET.analyze_and_report_expr!(interp, fi.syntax_node, filename, args...; jetconfigs...)
end

# update `AnalyzerState(analyzer).world` so that `analyzer` can infer any newly defined methods
function update_analyzer_world(analyzer::LSAnalyzer, world::UInt = Base.get_world_counter())
    state = JET.AnalyzerState(analyzer)
    newstate = JET.AnalyzerState(state; world)
    return JET.AbstractAnalyzer(analyzer, newstate)
end

# Publishing a new context must not discard completed diagnostics while analysis is pending.
function intermediate_analysis_diagnostics(
        execution::AnalysisExecution, analyzed_file_infos::Dict{URI,JET.AnalyzedFileInfo}
    )
    prev_result = execution.prev_result
    uri2diagnostics = URI2Diagnostics()
    for uri in keys(analyzed_file_infos)
        diagnostics = prev_result === nothing ? nothing : get(prev_result.uri2diagnostics, uri, nothing)
        uri2diagnostics[uri] = diagnostics === nothing ? Diagnostic[] : copy(diagnostics)
    end
    return uri2diagnostics
end

# The file info of the text of `uri` that the analysis read
function analyzed_file_info!(texts::AbstractDict, state::ServerState, uri::URI)
    text = get(texts, uri, nothing)
    text isa String || return text
    return texts[uri] = FileInfo(0, text, uri2filename(uri), state.encoding)
end

# The files that a reanalysis stopped by a fatal error was the first to read get no module
# context, since the modules and the world of `prev_result` lack their definitions. So those
# that another unit covers, e.g. a script analyzed alone, are left to it, unless the error is
# in one of its files, where that unit may not report the error.
function leave_files_to_other_units!(
        uri2diagnostics::URI2Diagnostics, manager::AnalysisManager,
        prev_result::AnalysisResult, error_uri::URI
    )
    error_info = get_analysis_info(manager, error_uri)
    return filter!(uri2diagnostics) do (uri, _)
        haskey(prev_result.analyzed_file_infos, uri) && return true
        info = get_analysis_info(manager, uri)
        info isa AnalysisResult && info.entry != prev_result.entry || return true
        return error_info isa AnalysisResult && info.entry == error_info.entry
    end
end

function new_analysis_result(
        interp::LSInterpreter, result::JET.JETToplevelResult; intermediate::Bool = false
    )
    execution = interp.execution
    request = execution.request
    analyzed_file_infos = Dict{URI,JET.AnalyzedFileInfo}(
        # `filepath` is an absolute path (since `path` is specified as absolute)
        filename2uri(filepath) => analyzed_file_info
        for (filepath, analyzed_file_info) in result.res.analyzed_files)

    result_world = Base.get_world_counter()

    if intermediate
        uri2diagnostics = intermediate_analysis_diagnostics(execution, analyzed_file_infos)
    else
        uri2diagnostics = URI2Diagnostics(uri => Diagnostic[] for uri in keys(analyzed_file_infos))
        postprocessor = JET.PostProcessor(result.res.actual2virtual)
        lookup_file_info = let state = interp.server.state, infos = analyzed_file_infos, texts = interp.analyzed_texts
            uri::URI -> haskey(infos, uri) ? analyzed_file_info!(texts, state, uri) : nothing
        end
        toplevel_warning_reports_to_diagnostics!(uri2diagnostics, interp.warning_reports, interp.server, postprocessor;
            lookup_file_info)
        jet_result_to_diagnostics!(uri2diagnostics, result, result_world, postprocessor;
            markdown_rendering = supports(interp.server, :textDocument, :diagnostic, :markupMessageSupport),
            displaysize = interp.server.state.cli_mode ? cli_message_displaysize() : nothing,
            ignore_toplevel_error_report = is_parse_error_recovery_report(
                interp, result.res.toplevel_error_report),
            lookup_file_info)
        # the diagnostics refer to the lines of the analyzed texts, not of the current ones
        directives_file_info = let texts = interp.analyzed_texts
            function (uri::URI)
                text = get(texts, uri, nothing)
                text isa String && !occursin("jetls:", text) && return nothing
                return lookup_file_info(uri)
            end
        end
        # an analysis that stops at a top-level error has no diagnostics of the code after it,
        # and a cancelled one none of the method bodies it did not analyze
        cancellable_token = execution.request.cancellable_token
        judged = result.res.toplevel_error_report === nothing &&
            (cancellable_token === nothing || !is_cancelled(cancellable_token.cancel_flag))
        apply_diagnostic_directives!(uri2diagnostics, directives_file_info;
            judged_source = judged ? DIAGNOSTIC_SOURCE_SAVE : nothing)
    end

    entry = request.entry
    prev_result = execution.prev_result
    report = result.res.toplevel_error_report
    # The files that other fatal errors keep the analysis from reaching may still belong to
    # the unit, unlike those after an excluded `include`.
    covers_unit = report === nothing || report isa AnalysisStoppedReport
    replace_analysis_result = covers_unit || prev_result === nothing
    if !replace_analysis_result
        prev_result = prev_result::AnalysisResult
        (; actual2virtual, analyzer, analyzed_file_infos) = prev_result
        cache_world = prev_result.world
        leave_files_to_other_units!(uri2diagnostics, interp.server.state.analysis_manager,
            prev_result, to_valid_uri((report::JET.ToplevelErrorReport).file))
    else
        actual2virtual = result.res.actual2virtual::JET.Actual2Virtual
        analyzer = update_analyzer_world(result.analyzer, result_world)
        cache_world = result_world
    end

    analysis_result = AnalysisResult(entry, uri2diagnostics, analyzer,
        analyzed_file_infos, actual2virtual, cache_world, #=complete=#report === nothing)
    return analysis_result, replace_analysis_result, covers_unit
end

function request_reanalysis_for_tracked_entries!(
        server::Server, tracker::ConfigChangeTracker
    )
    manager = server.state.analysis_manager
    unit_uris = Dict{AnalysisEntry,Vector{URI}}()
    for (uri, info) in load(manager.cache)
        info isa AnalysisResult && push!(get!(Vector{URI}, unit_uris, info.entry), uri)
    end
    pending_analyses = load(manager.pending_analyses)
    for (entry, uri) in load(manager.tracked_entries)
        affected_by_config_changes(server, entry, tracker,
            get(unit_uris, entry, nothing), haskey(pending_analyses, entry)) || continue
        request_reanalysis!(server, uri, entry, #=debounce=#0.0)
    end
    return nothing
end

function request_reanalysis_for_tracked_entries!(server::Server, changes::Vector{FileEvent})
    manager = server.state.analysis_manager
    # Loaded before the results, so as not to miss the units whose first analysis finishes now
    pending_analyses = load(manager.pending_analyses)
    results = Dict{AnalysisEntry,AnalysisResult}()
    for info in values(load(manager.cache))
        info isa AnalysisResult && (results[info.entry] = info)
    end
    debounce = get_config(server, :full_analysis, :debounce)
    for (entry, uri) in load(manager.tracked_entries)
        affected_by_file_changes(server.state, entry, get(results, entry, nothing), changes,
            haskey(pending_analyses, entry)) || continue
        request_reanalysis!(server, uri, entry, debounce)
    end
    return nothing
end

function request_reanalysis!(
        server::Server, uri::URI, entry::AnalysisEntry, debounce::Float64
    )
    if supports(server, :window, :workDoneProgress)
        request_analysis_progress!(
            server, uri, #=invalidate=#true, entry, #=notify_diagnostics=#true, debounce)
    else
        schedule_analysis!(server, uri, entry, #=invalidate=#true;
            debounce, notify_diagnostics = true)
    end
end

function affected_by_file_changes(
        state::ServerState, entry::AnalysisEntry, result::Union{Nothing,AnalysisResult},
        changes::Vector{FileEvent}, analyzing::Bool
    )
    if result === nothing
        # Which files an ongoing first analysis reads is not known yet
        analyzing && return true
        entry isa NewAnalysisEntry && return false
        return any(change -> change.uri == entryuri(entry), changes)
    end
    return any(changes) do change
        uri = change.uri
        haskey(result.analyzed_file_infos, uri) && return true
        # An analysis that stops at a top-level error keeps the file list of the previous one,
        # but reports the diagnostics of the files it has read
        haskey(result.uri2diagnostics, uri) && return true
        analyzed_by_interpreter(entry) || return false
        # The unit may `include` the new file, which was missing when the analysis stopped
        change.type == FileChangeType.Created && (analyzing || !result.complete) && return true
        # The ongoing analysis may have read a file that the previous one did not
        return analyzing && find_analysis_entry(state, uri) == entry
    end
end

# A unit none of whose files any changed pattern applies to sees the same patterns at every
# file it visits, so reanalyzing it would reproduce its cached result.
function affected_by_config_changes(
        server::Server, entry::AnalysisEntry, tracker::ConfigChangeTracker,
        unit_uris::Union{Nothing,Vector{URI}}, analyzing::Bool
    )
    analyzed_by_interpreter(entry) || return false
    tracker.concretization_timeout_changed && return true
    consults_configured_concretization_patterns(entry) || return false
    # An ongoing analysis may have read the old patterns for only some of its files
    (analyzing || unit_uris === nothing) && return true
    globs = tracker.changed_concretization_globs
    return any(unit_uris) do uri
        filename = uri2filename(uri)
        path_for_glob = @something relative_workspace_path_for_config(server, filename) return false
        return any(glob -> concretization_glob_matches(glob, path_for_glob), globs)
    end
end

concretization_glob_matches(glob::Maybe{Glob.FilenameMatch{String}}, path_for_glob::String) =
    glob === nothing || occursin(glob, path_for_glob)

# Revise-based package analysis
# =============================

struct SigAnalysisResult
    reports::Vector{JET.InferenceErrorReport}
    codeinst::CC.CodeInstance
end

@static if JETLS_DEV_MODE
# Revise is currently only loaded in JETLS_DEV_MODE
struct SigWorkItem
    file::String
    mod::Module
    rex::Revise.RelocatableExpr
    siginfo::Revise.SigInfo
    siginfos::Vector{Union{Revise.SigInfo,Revise.TypeInfo}}
    index::Int
end

function cache_sig_analysis!(workitem::SigWorkItem, result::SigAnalysisResult)
    @lock Revise.revise_lock begin
        checkbounds(Bool, workitem.siginfos, workitem.index) || return nothing
        current = workitem.siginfos[workitem.index]
        # Make sure the entry still holds the analyzed signature: attaching the result to a
        # different signature's entry would let it be reused for the wrong signature, which
        # the read-side validation cannot detect. On the other hand a stale result for the
        # same signature is fine since the read-side world range validation rejects it.
        if (current isa Revise.SigInfo &&
            current.mt === workitem.siginfo.mt && current.sig === workitem.siginfo.sig)
            workitem.siginfos[workitem.index] =
                Revise.replace_extended_data(current, :JETLS, result)
        end
    end
    return nothing
end

# Since JuliaLang/julia#62359, inference keeps `result.ci` local when the global cache already
# holds an equivalent `CodeInstance`, and only that published one gets `max_world = typemax(UInt)`.
published_codeinst(result::CC.InferenceResult) =
    @static hasfield(CC.InferenceResult, :replacement_ci) ? something(result.replacement_ci, result.ci) : result.ci

struct MethodDefinitionInfo
    file::String
    mod::Module
    rex::Revise.RelocatableExpr
end

mutable struct ReviseAnalysisProgress
    const reports::Vector{JET.InferenceErrorReport}
    const reports_lock::ReentrantLock
    @atomic done::Int
    @atomic analyzed::Int
    @atomic cached::Int
    const interval::Int
    @atomic next_interval::Int
    function ReviseAnalysisProgress(n_sigs::Int)
        interval = max(n_sigs ÷ 25, 1)
        new(JET.InferenceErrorReport[], ReentrantLock(), 0, 0, 0, interval, interval)
    end
end

struct ReviseSignatureAnalysisJob <: AbstractSignatureAnalysisJob
    workitem::SigWorkItem
    analyzer::LSAnalyzer
    progress::ReviseAnalysisProgress
    inf_world::UInt
    cancellable_token::Union{Nothing,CancellableToken}
    n_sigs::Int
    completion::Base.Event
end

function (job::ReviseSignatureAnalysisJob)(server::Server)
    (; workitem, analyzer, progress, inf_world, cancellable_token, n_sigs) = job
    siginfo = workitem.siginfo
    try
        if cancellable_token !== nothing && is_cancelled(cancellable_token.cancel_flag)
            return
        end
        ext = Revise.get_extended_data(siginfo, :JETLS)
        local reports::Vector{JET.InferenceErrorReport}
        if ext !== nothing && ext.data isa SigAnalysisResult
            prev_result = ext.data::SigAnalysisResult
            if (CC.cache_owner(analyzer) === prev_result.codeinst.owner &&
                prev_result.codeinst.max_world ≥ inf_world ≥ prev_result.codeinst.min_world)
                @atomic progress.cached += 1
                reports = prev_result.reports
                @goto gotreports
            end
        end
        # Create a new analyzer with fresh local caches (`inf_cache` and `analysis_results`)
        # to avoid data races between concurrent signature analysis tasks
        task_analyzer = JET.AbstractAnalyzer(analyzer,
            JET.AnalyzerState(JET.AnalyzerState(analyzer), #=refresh_local_cache=#true))
        match = signature_analysis_match(task_analyzer, siginfo.sig, inf_world)
        if match !== nothing
            result = JET.analyze_method_signature!(task_analyzer,
                match.method, match.spec_types, match.sparams)
            @atomic progress.analyzed += 1
            reports = JET.get_reports(task_analyzer, result)
            # Cache the result if CodeInstance is available
            if isdefined(result, :ci)
                cache_sig_analysis!(workitem, SigAnalysisResult(reports, published_codeinst(result)))
            else
                @static JETLS_DEV_MODE && @warn "Missing CodeInstance for method analysis instance for" siginfo.sig
            end
        else
            @static JETLS_DEV_MODE && @warn "Couldn't find a single matching method for the signature" siginfo.sig
            reports = JET.InferenceErrorReport[]
        end
        @label gotreports
        isempty(reports) || @lock progress.reports_lock append!(progress.reports, reports)
    catch err
        @error "Error analyzing method signature" siginfo.sig
        locked_showerror(stderr, err, catch_backtrace())
    finally
        done = (@atomic progress.done += 1)
        if cancellable_token !== nothing
            current_next = @atomic progress.next_interval
            if done >= current_next
                @atomicreplace progress.next_interval current_next =>
                    current_next + progress.interval
                percentage = min(round(Int, (done / n_sigs) * 100), 100)
                send_progress(server, cancellable_token.token,
                    WorkDoneProgressReport(;
                        cancellable = true,
                        message = "$done / $n_sigs [signature analysis]",
                        percentage))
            end
        end
    end
end

end # @static if JETLS_DEV_MODE

const empty_lines_range = typemax(Int) => typemin(Int)

function signature_method_slurps_keywords(m::Method)
    for name in Base.kwarg_decl(m)
        endswith(String(name), "...") && return true
    end
    return false
end

function abstract_kwsorter_signature(@nospecialize sig)
    sig′ = Base.unwrap_unionall(sig)
    sig′ isa DataType || return nothing
    sig′ <: Tuple || return nothing
    isempty(sig′.parameters) && return nothing
    kwsig = Tuple{typeof(Core.kwcall), NamedTuple, sig′.parameters...}
    return Base.rewrap_unionall(kwsig, sig)
end

# A keyword-forwarding method like `f(; kws...) = g(; kws...)` has the user-facing
# signature `Tuple{typeof(f)}`, at which inference specializes `kws` to the *empty* set.
# The forwarded call then looks like it omits `g`'s required keywords, producing spurious
# `call/keyword/missing` reports even though the keyword comes from `f`'s own caller.
# Analyze the keyword sorter `Core.kwcall(::NamedTuple, ::typeof(f), ...)` instead, so `kws`
# is an abstract `NamedTuple` ("any keywords") — the keyword analogue of how a positional
# `args::T...` stays `Vararg{T}` rather than collapsing to zero arguments.
function redirect_keyword_slurp_match(@nospecialize(analyzer), match::Core.MethodMatch, world::UInt)
    signature_method_slurps_keywords(match.method) || return match
    kwsig = @something abstract_kwsorter_signature(match.spec_types) return match
    method_table = CC.method_table(analyzer)
    return @something Base._which(kwsig; method_table, world, raise=false) match
end

# Signature analysis would infer the undeclared argument types of a closure method, and the
# variables the closure captures, as `Any`. So it skips such closure methods, which are
# analyzed where they are called, or where the closures are constructed if all their argument
# types are declared; see `CC.abstract_eval_new(::LSAnalyzer, ...)`.
function should_analyze_signature(@nospecialize sig)
    sig′ = Base.unwrap_unionall(sig)
    sig′ isa DataType || return true
    isempty(sig′.parameters) && return true
    selftype = sig′.parameters[1]
    is_closure_type(selftype) || return true
    return !is_parametric_closure_type(selftype) && declared_argtypes(sig) !== nothing
end

function signature_analysis_match(@nospecialize(analyzer), @nospecialize(sig), world::UInt)
    method_table = CC.method_table(analyzer)
    match = @something Base._which(sig; method_table, world, raise=false) return nothing
    return redirect_keyword_slurp_match(analyzer, match, world)
end

get_lines_in_ex(filepath::AbstractString, ex::Expr) = _get_lines_in_ex(empty_lines_range, filepath, ex)

function _get_lines_in_ex(lines::Pair{Int,Int}, filepath::AbstractString, @nospecialize ex)
    if ex isa Expr
        for i = 1:length(ex.args)
            lines = _get_lines_in_ex(lines, filepath, ex.args[i])
        end
    elseif ex isa LineNumberNode
        file = ex.file
        if file isa Symbol && paths_equal(filepath, String(file))
            return min(ex.line,first(lines)) => max(ex.line,last(lines))
        end
    end
    return lines
end

function get_lines_in_src(filepath::AbstractString, src::Core.CodeInfo)
    lines = empty_lines_range
    for pc in 1:length(src.code)
        lins = Base.IRShow.buildLineInfoNode(src.debuginfo, nothing, pc)
        for lin in lins
            if paths_equal(filepath, String(lin.file))
                lines = min(lin.line,first(lines)) => max(lin.line,last(lines))
            end
        end
    end
    return lines
end

function revise_module_range_infos(state::ServerState, uri::URI, filemod::Module, world::UInt)
    fi = @something get_saved_file_info(state, uri) get_unsynced_file_info!(state, uri) begin
        return Pair{UnitRange{Int},Module}[(1:typemax(Int)) => filemod]
    end
    st0_top = JS.build_tree(SyntaxTree, fi.parsed_stream; filename=uri2filename(uri))
    return collect_module_range_infos(st0_top, filemod, world)
end

# Same shape as the module ranges recorded by JET's toplevel analysis: the whole file maps
# to `filemod`, and each `module` block to its own module.
function collect_module_range_infos(st0_top::SyntaxTree, filemod::Module, world::UInt)
    module_range_infos = Pair{UnitRange{Int},Module}[(1:typemax(Int)) => filemod]
    collect_module_range_infos!(module_range_infos, st0_top, filemod, world)
    return module_range_infos
end

function collect_module_range_infos!(
        module_range_infos::Vector{Pair{UnitRange{Int},Module}}, st0::SyntaxTree,
        context_module::Module, world::UInt;
        range_st0::SyntaxTree = st0
    )
    if JS.head(st0) === :toplevel
        for i = 1:JS.numchildren(st0)
            collect_module_range_infos!(module_range_infos, st0[i], context_module, world)
        end
    elseif is_doc0_any(st0)
        for i = 2:JS.numchildren(st0)
            # the docstring of a module is evaluated within the module
            collect_module_range_infos!(module_range_infos, st0[i], context_module, world; range_st0 = st0)
        end
    elseif JS.head(st0) === :module
        module_name = @something module_name_node(st0) return nothing
        module_name === st0[end] && return nothing
        modconst = resolve_global_const(context_module, world, module_name)
        modconst isa Core.Const || return nothing
        mod = modconst.val
        mod isa Module || return nothing
        sourcefile = JS.sourcefile(st0)
        sourcefile isa JS.SourceFile || return nothing
        first_line = JS.source_line(sourcefile, JS.first_byte(range_st0))
        last_line = JS.source_line(sourcefile, JS.last_byte(st0))
        push!(module_range_infos, first_line:last_line => mod)
        body = st0[end]
        if JS.head(body) === :block
            for i = 1:JS.numchildren(body)
                collect_module_range_infos!(module_range_infos, body[i], mod, world)
            end
        end
    end
    return nothing
end

function analyze_package_with_revise(
        server::Server, execution::AnalysisExecution, pkgid::Base.PkgId,
        activation_done::Union{Nothing,Base.Event} = nothing
    )
    request = execution.request
    pkgmod = get(Base.loaded_modules, pkgid, nothing)
    pkgmod = try
        pkgmod === nothing ? Base.require(pkgid)::Module : pkgmod
    catch e
        show_error_message(server, "Failed to load package $(pkgid.name): $(sprint(locked_showerror, e))")
        error(lazy"Package $(pkgid.name) is not loadable") # TODO Make this top-level diagnostic?
    finally
        isnothing(activation_done) || notify(activation_done)
    end

    Revise.getpkgdata(pkgid) === nothing && Revise.watch_package(pkgid)
    revise_now!()

    local world, basedir, file_modules, workitems
    @lock Revise.revise_lock begin
        pkgdata = @something Revise.getpkgdata(pkgid) error(lazy"Package $(pkgid.name) is not analyzable by Revise")
        # If Revise hasn't instantiated signatures yet, populate that cache here
        for (file, fi) in zip(Revise.srcfiles(pkgdata), pkgdata.fileinfos)
            Revise.maybe_parse_from_cache!(pkgdata, file, fi)
            Revise.maybe_extract_sigs!(fi)
        end
        # Signature extraction may advance the world age, so capture it afterward
        world = Base.get_world_counter()

        basedir = Revise.basedir(pkgdata)
        file_modules = Pair{URI,Module}[]
        workitems = SigWorkItem[]
        for (file, fi) in zip(Revise.srcfiles(pkgdata), pkgdata.fileinfos)
            filepath = joinpath(basedir, file)
            uri = filepath2uri(filepath)
            # Revise guarantees the first key to be the module the file is `include`d into
            filemod, _ = first(fi.mod_exs_infos)
            push!(file_modules, uri => filemod)

            for (mod, exs_infos) in fi.mod_exs_infos, (rex, exinfos) in exs_infos
                isnothing(exinfos) && continue
                for (i, exinfo) in enumerate(exinfos)
                    if exinfo isa Revise.SigInfo
                        push!(workitems, SigWorkItem(file, mod, rex, exinfo, exinfos, i))
                    end
                end
            end
        end
    end

    analyzed_file_infos = Dict{URI,JET.AnalyzedFileInfo}()
    for (uri, filemod) in file_modules
        module_range_infos = revise_module_range_infos(server.state, uri, filemod, world)
        analyzed_file_infos[uri] = JET.AnalyzedFileInfo(module_range_infos)
    end

    analyzer = let analyzer # avoid captured boxes
        reuse_native_inference =
            get_init_option(server.state.init_options, :reuse_native_inference)
        analyzer = LSAnalyzer(request.entry;
            report_target_modules = ModuleTree(pkgmod), reuse_native_inference)
        newstate = JET.AnalyzerState(JET.AnalyzerState(analyzer); world)
        JET.AbstractAnalyzer(analyzer, newstate)
    end

    # Module contexts are known at this point, which is all live diagnostics need, so
    # expose them before signature analysis, like `cache_intermediate_analysis_result!`.
    let uri2diagnostics = intermediate_analysis_diagnostics(execution, analyzed_file_infos)
        intermediate_result = AnalysisResult(request.entry, uri2diagnostics, analyzer,
            analyzed_file_infos, pkgmod => pkgmod, world)
        pruned_uris = update_analysis_cache!(server.state, intermediate_result)
        notify_pruned_uris!(server, request, pruned_uris)
        request_diagnostic_refresh!(server)
        request_codelens_refresh!(server)
        execution.context_refreshed = true
    end

    # Detect method overwrites
    warning_reports = ToplevelWarningReport[]
    seen_sigs = IdDict{Revise.MethodInfoKey,MethodDefinitionInfo}()
    for workitem in workitems
        siginfo = workitem.siginfo
        key = Revise.MethodInfoKey(siginfo.mt, siginfo.sig)
        (; file, mod, rex) = workitem
        if haskey(seen_sigs, key)
            filepath = joinpath(basedir, file)
            lines = get_lines_in_ex(filepath, rex.ex)
            original_definition = seen_sigs[key]
            original_filepath = joinpath(basedir, original_definition.file)
            original_lines = get_lines_in_ex(original_filepath, original_definition.rex.ex)
            push!(warning_reports, MethodOverwriteReport(mod, siginfo.sig, filepath, lines, original_filepath, original_lines))
        else
            seen_sigs[key] = MethodDefinitionInfo(file, mod, rex)
        end
    end

    filter!(workitem -> should_analyze_signature(workitem.siginfo.sig), workitems)
    n_sigs = length(workitems)
    progress = ReviseAnalysisProgress(n_sigs)
    inf_world = CC.get_inference_world(analyzer)
    cancellable_token = request.cancellable_token
    if cancellable_token !== nothing
        if is_cancelled(cancellable_token.cancel_flag)
            @goto completed
        end
        send_progress(server, cancellable_token.token,
            WorkDoneProgressReport(;
                cancellable = true,
                message = "0 / $n_sigs [signature analysis]",
                percentage = 0))
        yield_to_endpoint()
    end

    jobs = ReviseSignatureAnalysisJob[]
    for workitem in workitems
        push!(jobs, ReviseSignatureAnalysisJob(
            workitem, analyzer, progress, inf_world, cancellable_token, n_sigs, Base.Event()))
    end
    run_signature_analysis_jobs!(server, jobs)

    @label completed

    uri2diagnostics = URI2Diagnostics(uri => Diagnostic[] for uri in keys(analyzed_file_infos))
    world = Base.get_world_counter()
    postprocessor = JET.PostProcessor()

    toplevel_warning_reports_to_diagnostics!(uri2diagnostics, warning_reports, server, postprocessor)
    inference_reports = collect_displayable_reports(progress.reports, keys(uri2diagnostics))
    unique!(JET.aggregation_policy(analyzer), inference_reports)
    jet_inference_error_reports_to_diagnostics!(uri2diagnostics, inference_reports, world, postprocessor)
    lookup_file_info = (uri::URI) -> @something(get_saved_file_info(server.state, uri),
        get_unsynced_file_info!(server.state, uri), Some(nothing))
    # without the top-level interpretation, this analysis reports neither `code-loading/*`
    # nor `definition/abstract-field`, so it does not judge the expectations of directives
    apply_diagnostic_directives!(uri2diagnostics, lookup_file_info)
    actual2virtual = pkgmod => pkgmod # No virtual module for Revise-based analysis

    newanalyzer = update_analyzer_world(analyzer, world)
    return AnalysisResult(request.entry, uri2diagnostics, newanalyzer,
        analyzed_file_infos, actual2virtual, world)
end

function collect_displayable_reports(
        reports::Vector{JET.InferenceErrorReport}, target_uris
    )
    filter(reports) do report
        stk = inference_error_report_stack(report)
        # An empty stack means the report was never re-rooted to a caller — e.g. an
        # `UndefKeywordErrorReport` from a required-keyword definition analyzed by its
        # positional signature, which has no call site to display. Suppressing it at
        # creation would leak `sv`'s context into the callee cache, so it is dropped here.
        isempty(stk) && return false
        topframe = report.vst[first(stk)]
        uri = @something jet_frame_to_uri(topframe) return false
        return uri in target_uris
    end
end

# Analysis entry lookup
# =====================

entryuri(entry::AnalysisEntry) = entryuri_impl(entry)::URI
progress_title(entry::AnalysisEntry) = progress_title_impl(entry)::String

# The module in which full analysis defines the modules that it analyzes code in. The
# precompile workload replaces it since `Main` is closed during precompilation.
const FULL_ANALYSIS_CONTEXT = Ref{Module}(Main)

function getjetconfigs(server::Server, entry::AnalysisEntry)
    jetconfigs = copy(getjetconfigs_impl(entry)::Dict{Symbol,Any})
    jetconfigs[:context] = FULL_ANALYSIS_CONTEXT[]
    jetconfigs[:concretization_timeout] = get_config(server, :full_analysis, :concretization_timeout)
    return jetconfigs
end

let default_jetconfigs = Dict{Symbol,Any}(
        :toplevel_logger => nothing,
        :analyze_from_definitions => true,
        # force concretization of documentation
        # `Any[]` in every entry, since the analysis is compiled for the configuration types
        :concretization_patterns => Any[:($(Base.Docs.doc!)(xs__))])
    global getjetconfigs_impl(::AnalysisEntry) = default_jetconfigs
end

# Only `LSInterpreter` reads the concretization settings
analyzed_by_interpreter(::AnalysisEntry) = true

# `:(x_)` matches every top-level block before any configured pattern is tried
consults_configured_concretization_patterns(entry::AnalysisEntry) =
    :(x_) ∉ get(getjetconfigs_impl(entry)::Dict{Symbol,Any}, :concretization_patterns, ())

struct ScriptAnalysisEntry <: AnalysisEntry
    uri::URI
    isnotebook::Bool
end
ScriptAnalysisEntry(uri::URI) = ScriptAnalysisEntry(uri, false)
entryuri_impl(entry::ScriptAnalysisEntry) = entry.uri
function progress_title_impl(entry::ScriptAnalysisEntry)
    suffix = entry.isnotebook ? " [notebook (no env)]" : " [script (no env)]"
    return basename(uri2filename(entry.uri)) * suffix
end

struct ScriptInEnvAnalysisEntry <: AnalysisEntry
    env_path::String
    uri::URI
    isnotebook::Bool
end
ScriptInEnvAnalysisEntry(env_path::String, uri::URI) = ScriptInEnvAnalysisEntry(env_path, uri, false)
entryuri_impl(entry::ScriptInEnvAnalysisEntry) = entry.uri
function progress_title_impl(entry::ScriptInEnvAnalysisEntry)
    suffix = entry.isnotebook ? " [notebook (in env)]" : " [script (in env)]"
    return basename(uri2filename(entry.uri)) * suffix
end

struct PackageSourceAnalysisEntry <: AnalysisEntry
    env_path::String
    pkgfileuri::URI
    pkgid::Base.PkgId
end
entryuri_impl(entry::PackageSourceAnalysisEntry) = entry.pkgfileuri
progress_title_impl(entry::PackageSourceAnalysisEntry) = entry.pkgid.name * ".jl [package]"
Analyzer.is_script_analysis(::PackageSourceAnalysisEntry) = false
let jetconfigs = Dict{Symbol,Any}(
        :toplevel_logger => nothing,
        :analyze_from_definitions => true,
        :concretization_patterns => Any[:(x_)])
    global getjetconfigs_impl(::PackageSourceAnalysisEntry) = jetconfigs
end

struct PackageTestAnalysisEntry <: AnalysisEntry
    env_path::String
    runtestsuri::URI
    pkgid::Base.PkgId
end
entryuri_impl(entry::PackageTestAnalysisEntry) = entry.runtestsuri
progress_title_impl(entry::PackageTestAnalysisEntry) = entry.pkgid.name * ".jl [package (test)]"

struct NewAnalysisEntry <: AnalysisEntry
    pkgid::Base.PkgId
    env_path::Union{Nothing,String}
    NewAnalysisEntry(pkgid::Base.PkgId, env_path::String) = new(pkgid, env_path)
    NewAnalysisEntry(pkgid::Base.PkgId) = new(pkgid, nothing)
end
entryuri_impl(::NewAnalysisEntry) = error("")
progress_title_impl(entry::NewAnalysisEntry) = entry.pkgid.name * ".jl [package (incremental)]"
analyzed_by_interpreter(::NewAnalysisEntry) = false
Analyzer.is_script_analysis(::NewAnalysisEntry) = false

struct PackageExtensionAnalysisEntry <: AnalysisEntry
    uri::URI
end
entryuri_impl(entry::PackageExtensionAnalysisEntry) = entry.uri
progress_title_impl(entry::PackageExtensionAnalysisEntry) =
    basename(uri2filename(entry.uri)) * " [package extension]"
analyzed_by_interpreter(::PackageExtensionAnalysisEntry) = false

function package_extension_analysis_result(
        server::Server, entry::PackageExtensionAnalysisEntry
    )
    uri = entry.uri
    diagnostic = package_extension_analysis_skipped_diagnostic(;
        markdown_rendering = supports(server, :textDocument, :diagnostic, :markupMessageSupport),
        displaysize = server.state.cli_mode ? cli_message_displaysize() : nothing)
    world = Base.get_world_counter()
    return AnalysisResult(entry,
        URI2Diagnostics(uri => Diagnostic[diagnostic]),
        LSAnalyzer(entry, world),
        Dict{URI,JET.AnalyzedFileInfo}(uri => JET.AnalyzedFileInfo()),
        Main => Main, world)
end

struct UserModule
    env_path::String
    pkg_name::String
    pkg_uuid::String
end

struct KnownModule
    mod::Module
    env_path::Union{Nothing,String}
end

"""
    lookup_analysis_entry(server, uri) -> AnalysisEntry | InstantiationRequest | OutOfScope

Phase 1 of analysis entry lookup. Returns immediately without blocking.
- If no instantiation is needed (cached or no env), returns an `AnalysisEntry` directly.
- If instantiation is needed, returns `InstantiationRequest` holding the entry to analyze
  once phase 2 (`do_instantiation` or `do_instantiation_with_progress`) has instantiated
  its environment.
- If the file is out of scope, returns `OutOfScope`.
"""
function lookup_analysis_entry(server::Server, uri::URI)
    state = server.state
    entry = find_analysis_entry(state, uri)
    entry isa OutOfScope && return entry
    env_path = entry_env_path(entry)
    if env_path === nothing || is_env_cached(server, env_path)
        return entry
    end
    root_path = isdefined(state, :root_path) ? state.root_path : nothing
    return InstantiationRequest(env_path, entry, root_path)
end

function find_analysis_entry(state::ServerState, uri::URI)
    result = find_analysis_env_path(state, uri)
    if result isa OutOfScope
        return result
    elseif result isa KnownModule
        pkgid = Base.PkgId(result.mod)
        env_path = result.env_path
        if env_path === nothing
            return NewAnalysisEntry(pkgid)
        else
            return NewAnalysisEntry(pkgid, env_path)
        end
    elseif result isa UserModule
        pkgid = Base.PkgId(Base.UUID(result.pkg_uuid), result.pkg_name)
        return NewAnalysisEntry(pkgid, result.env_path)
    end

    isnotebook = is_notebook_uri(state, uri)
    env_path = result
    if isnothing(env_path)
        return ScriptAnalysisEntry(uri, isnotebook)
    elseif isunsaveduri(uri) || isnotebook
        return ScriptInEnvAnalysisEntry(env_path, uri, isnotebook)
    end

    project_toml_dict = parse_project_toml(env_path)
    filepath = uri2filepath(uri)::String # uri.scheme == "file"
    pkg_env_path = env_path
    if isnothing(project_toml_dict) || isnothing(find_pkg_name(project_toml_dict))
        # `test/Project.toml` without a `name` is the test environment of the package in the
        # parent directory: the tests are analyzed as package tests, but in this environment,
        # which provides their dependencies
        envdir = dirname(env_path)
        basename(envdir) == "test" || return ScriptInEnvAnalysisEntry(env_path, uri)
        pkg_env_path = joinpath(dirname(envdir), "Project.toml")
        project_toml_dict = isfile(pkg_env_path) ? parse_project_toml(pkg_env_path) : nothing
        if isnothing(project_toml_dict) || isnothing(find_pkg_name(project_toml_dict))
            return ScriptInEnvAnalysisEntry(env_path, uri)
        end
    end

    filekind, filedir = find_package_directory(filepath, pkg_env_path)
    if filekind === :src || filekind === :test
        (; pkgid, pkgfile) = @something find_env_package(pkg_env_path, project_toml_dict) begin
            return ScriptInEnvAnalysisEntry(env_path, uri)
        end
        entryuri = filepath2uri(filekind === :src ? pkgfile : joinpath(filedir, "runtests.jl"))
        # the unit can only be loaded from its entry file
        entry_override = find_analysis_override(state, entryuri)
        if entry_override !== nothing && !entry_override.full_analysis
            return OutOfScope(FallbackAnalysisContext,
                AnalysisExclusion(entryuri, entry_override.path.pattern))
        end
        if filekind === :src
            return PackageSourceAnalysisEntry(env_path, entryuri, pkgid)
        else
            return PackageTestAnalysisEntry(env_path, entryuri, pkgid)
        end
    elseif filekind === :ext
        # TODO Analyze extensions with the Revise-based package analysis, loading their
        # trigger packages only when configured: loading weak dependencies unconditionally
        # is costly and may not even be resolvable in the analysis environment.
        return PackageExtensionAnalysisEntry(uri)
    else
        @assert filekind === :script
    end

    return ScriptInEnvAnalysisEntry(env_path, uri)
end

function entry_env_path(@nospecialize entry::AnalysisEntry)
    if entry isa ScriptInEnvAnalysisEntry
        return entry.env_path
    elseif entry isa PackageSourceAnalysisEntry
        return entry.env_path
    elseif entry isa PackageTestAnalysisEntry
        return entry.env_path
    elseif entry isa NewAnalysisEntry
        return entry.env_path
    else
        return nothing
    end
end

function is_env_cached(server::Server, env_path::String)
    instantiated_envs = server.state.analysis_manager.instantiated_envs
    return env_path in load(instantiated_envs)
end

# Environment instantiation
# =========================

const INSTANTIATE_ACTION_TITLE = "Instantiate"
const SKIP_INSTANTIATION_ACTION_TITLE = "Skip"

# Returns `true` when the analysis request has been deferred until the user answers the
# `auto_instantiate = "prompt"` dialog for this environment; the request is then replayed
# by `handle_instantiation_prompt_response`.
function request_instantiation_prompt!(
        server::Server, uri::URI, ins_request::InstantiationRequest,
        invalidate::Bool, notify_diagnostics::Bool, debounce::Float64
    )
    effective_auto_instantiate(server) == AUTO_INSTANTIATE_PROMPT || return false
    env_path = ins_request.env_path
    prompts = server.state.analysis_manager.instantiation_prompts
    haskey(load(prompts), env_path) || inspect_instantiation_needs(env_path).instantiate ||
        return false
    pending_request = PendingAnalysisRequest(uri, invalidate, notify_diagnostics, debounce)
    action = store!(prompts) do d
        prompt = get(d, env_path, nothing)
        if prompt === nothing
            new_d = copy(d)
            new_d[env_path] = InstantiationPrompt(:pending, PendingAnalysisRequest[pending_request])
            new_d, :send
        elseif prompt.decision === :pending
            new_d = copy(d)
            waiters = upsert_pending_analysis_request(prompt.waiters, pending_request)
            new_d[env_path] = InstantiationPrompt(:pending, waiters)
            new_d, :wait
        else
            d, :proceed
        end
    end
    action === :proceed && return false
    action === :wait && return true
    if supports(server, :window, :workDoneProgress)
        request_instantiation_prompt_progress!(server, ins_request)
    else
        send_instantiation_prompt!(server, ins_request)
    end
    return true
end

# `"prompt"` needs a client to ask; `jetls check` has none, so it instantiates like `"always"`.
function effective_auto_instantiate(server::Server)
    auto_instantiate = get_config(server, :full_analysis, :auto_instantiate)
    if auto_instantiate == AUTO_INSTANTIATE_PROMPT && server.state.cli_mode
        return AUTO_INSTANTIATE_ALWAYS
    end
    return auto_instantiate
end

function upsert_pending_analysis_request(
        waiters::Vector{PendingAnalysisRequest}, request::PendingAnalysisRequest
    )
    new_waiters = copy(waiters)
    index = findfirst(waiter -> waiter.uri == request.uri, new_waiters)
    if index === nothing
        push!(new_waiters, request)
    else
        new_waiters[index] = request
    end
    return new_waiters
end

function request_instantiation_prompt_progress!(
        server::Server, ins_request::InstantiationRequest
    )
    id = unique_id("WorkDoneProgressCreateRequest_instantiation_prompt")
    token = unique_id("InstantiationPromptProgress")
    caller = InstantiationPromptProgressCaller(ins_request, token)
    addrequest!(server, id => caller)
    params = WorkDoneProgressCreateParams(; token)
    send(server, WorkDoneProgressCreateRequest(; id, params))
end

function send_instantiation_prompt!(
        server::Server, ins_request::InstantiationRequest,
        progress_token::Union{Nothing,ProgressToken} = nothing
    )
    id = unique_id("ShowMessageRequest_instantiation")
    caller = InstantiationPromptCaller(ins_request, progress_token)
    addrequest!(server, id => caller)
    message = """
        Package environment at $(instantiation_message_path(ins_request)) has not been
        instantiated or is out of date.
        Instantiate it now? This runs `Pkg.resolve()` and `Pkg.instantiate()`, which may
        download packages, run build scripts, and modify the manifest.
        Alternatively, you can resolve and instantiate it manually while this prompt is
        open, then choose "Skip" after it finishes. JETLS will recheck the environment before
        analysis.
        Choosing "Skip" while the environment still needs instantiation analyzes the
        code as is, so missing dependencies will be reported as errors."""
    actions = MessageActionItem[
        MessageActionItem(; title = INSTANTIATE_ACTION_TITLE)
        MessageActionItem(; title = SKIP_INSTANTIATION_ACTION_TITLE)
    ]
    params = ShowMessageRequestParams(; type = MessageType.Info, message, actions)
    send(server, ShowMessageRequest(; id, params))
end

function should_request_instantiation_progress(server::Server, env_path::String)
    auto_instantiate = effective_auto_instantiate(server)
    return auto_instantiate == AUTO_INSTANTIATE_ALWAYS ||
        (auto_instantiate == AUTO_INSTANTIATE_PROMPT &&
         instantiation_decision(server, env_path) === :accepted)
end

function do_instantiation(
        server::Server, ins_request::InstantiationRequest;
        progress_io::Union{Nothing,InstantiationProgressIO} = nothing
    )
    ensure_instantiated_if_requested!(server, ins_request.env_path; progress_io)
    return ins_request.entry
end

function ensure_instantiated_if_requested!(
        server::Server, env_path::String;
        progress_io::Union{Nothing,InstantiationProgressIO} = nothing
    )
    instantiated_envs = server.state.analysis_manager.instantiated_envs
    activate_do(env_path) do
        if env_path in load(instantiated_envs)
            return
        end
        ensure_instantiated!(server, env_path; progress_io)
        store!(instantiated_envs) do cache
            if env_path in cache
                cache, nothing
            else
                push!(copy(cache), env_path), nothing
            end
        end
    end
end

function ensure_instantiated!(
        server::Server, env_path::String;
        progress_io::Union{Nothing,InstantiationProgressIO} = nothing
    )
    needs = inspect_instantiation_needs(env_path)
    if !needs.instantiate
        @static JETLS_DEV_MODE && @info "Package environment is already instantiated" env_path
        return
    end
    auto_instantiate = effective_auto_instantiate(server)
    if auto_instantiate == AUTO_INSTANTIATE_PROMPT
        decision = instantiation_decision(server, env_path)
        if decision === :accepted
            auto_instantiate = AUTO_INSTANTIATE_ALWAYS
        elseif decision === :declined
            @static JETLS_DEV_MODE && @info "Skipping environment instantiation as requested" env_path
            return
        end
    end
    if auto_instantiate == AUTO_INSTANTIATE_ALWAYS
        verbose = server.state.cli_mode || JETLS_DEV_MODE
        io = @something progress_io IOBuffer()
        start_time = time_ns()
        successed = false
        try
            if needs.resolve
                verbose && @info "Resolving package environment" env_path
                with_pkg(Pkg::Module -> Pkg.resolve(; io))
            end
            verbose && @info "Instantiating package environment" env_path
            with_pkg(Pkg::Module -> Pkg.instantiate(; io))
            successed = true
        catch e
            @error """Failed to instantiate package environment;
            Unable to instantiate the environment of the target package for analysis,
            so this package will be analyzed as a script instead.
            This may cause various features such as diagnostics to not function properly.
            It is recommended to fix the problem by referring to the following error""" env_path
            println(stderr, String(take!(io)))
            # Pkg, which defines how its errors are shown, may have been loaded just now
            @invokelatest locked_showerror(stderr, e, catch_backtrace())
            if !server.state.cli_mode
                show_warning_message(server, """
                    Failed to instantiate package environment at $env_path.
                    The package will be analyzed as a script, which may result in incomplete diagnostics.
                    See the language server log for details.
                    It is recommended to fix your package environment setup and restart the language server.""")
            end
        finally
            if successed && verbose
                elapsed = format_duration((time_ns() - start_time) / 1e9)
                @info "Package environment instantiation finished" env_path elapsed
                print(stderr, String(take!(io)))
            end
            clear_pkg_registry_cache!()
        end
    else
        rerun_hint = server.state.cli_mode ? "re-run `jetls check`" : "restart the language server"
        show_warning_message(server, """
            Package environment at $env_path has not been instantiated or is out of date
            (`full_analysis.auto_instantiate` is "$auto_instantiate").
            The package will be analyzed as a script, which may result in incomplete diagnostics.
            It is recommended to instantiate your package environment and $rerun_hint.""")
    end
end

function inspect_instantiation_needs(env_path::String)
    # The precompile workload checks an environment that is ready. Loading Pkg there would
    # record it as a dependency of the package image, which then loads it on every start.
    Base.generating_output() && return (; resolve = false, instantiate = false)
    is_recorded_ready(env_path) && return (; resolve = false, instantiate = false)
    activate_do(env_path) do
        try
            instantiation_needs(env_path; record_ready=true)
        catch e
            @error "Failed to inspect package environment" env_path
            @invokelatest locked_showerror(stderr, e, catch_backtrace())
            (; resolve = true, instantiate = true)
        finally
            clear_pkg_registry_cache!()
        end
    end
end

"""
    instantiation_needs(env_path::String; record_ready::Bool=false)
        -> (; resolve::Bool, instantiate::Bool)

Inspect the environment at `env_path` without mutating it. `resolve` is `true` when the
manifest is missing, has no recorded project hash, is known to be stale, or lacks a direct
dependency from `Project.toml`. `instantiate` is `true` when `resolve` is, or when some
dependency source or artifact has not been downloaded yet. If neither is and `record_ready`
is set, this is recorded for [`is_recorded_ready`](@ref).
"""
function instantiation_needs(env_path::String; record_ready::Bool=false)
    return with_pkg() do Pkg::Module
        inspection_start = time()
        env = Pkg.Types.EnvCache(env_path)
        manifest_current = Pkg.Operations.is_manifest_current(env)
        missing_direct_dep = any(uuid->!haskey(env.manifest,uuid), values(env.project.deps))
        resolve = !isfile(env.manifest_file) || manifest_current !== true || missing_direct_dep
        instantiate = resolve || !Pkg.Operations.is_instantiated(env)
        if record_ready && !instantiate
            record_ready_environment(Pkg, env, env_path, inspection_start)
        end
        return (; resolve, instantiate)
    end::@NamedTuple{resolve::Bool, instantiate::Bool}
end

function instantiation_decision(server::Server, env_path::String)
    prompts = server.state.analysis_manager.instantiation_prompts
    prompt = get(load(prompts), env_path, nothing)
    return prompt === nothing ? nothing : prompt.decision
end

instantiation_message_path(ins_request::InstantiationRequest) =
    isnothing(ins_request.root_path) ? ins_request.env_path :
    relpath(ins_request.env_path, dirname(ins_request.root_path))

# Pending prompts are meaningless once `auto_instantiate` is no longer `"prompt"`: drop
# them and replay their waiters under the new setting. A dialog that is still open cannot
# be withdrawn, so `handle_instantiation_prompt_response` ignores its late answer.
function apply_auto_instantiate_change!(server::Server)
    effective_auto_instantiate(server) == AUTO_INSTANTIATE_PROMPT && return nothing
    prompts = server.state.analysis_manager.instantiation_prompts
    dropped = store!(prompts) do d
        new_d = copy(d)
        local dropped = InstantiationPrompt[]
        for (env_path, prompt) in d
            prompt.decision === :pending || continue
            delete!(new_d, env_path)
            push!(dropped, prompt)
        end
        new_d, dropped
    end
    for prompt in dropped
        replay_pending_analysis_requests!(server, prompt.waiters)
    end
    return nothing
end

function replay_pending_analysis_requests!(
        server::Server, waiters::Vector{PendingAnalysisRequest}
    )
    state = server.state
    for waiter in waiters
        uri = waiter.uri
        # Documents closed while the prompt was open no longer need analysis
        is_synchronized(state, uri) || is_notebook_uri(state, uri) || continue
        request_analysis!(server, uri, waiter.invalidate;
            notify_diagnostics = waiter.notify_diagnostics, debounce = waiter.debounce)
    end
end

function handle_instantiation_prompt_response(
        server::Server, msg::Dict{Symbol,Any}, caller::InstantiationPromptCaller
    )
    env_path = caller.ins_request.env_path
    result = get(msg, :result, nothing)
    accepted = if handle_response_error(server, msg, "confirm environment instantiation")
        false
    else
        result isa Dict && get(result, "title", "") == INSTANTIATE_ACTION_TITLE
    end
    prompts = server.state.analysis_manager.instantiation_prompts
    waiters = store!(prompts) do d
        prompt = get(d, env_path, nothing)
        if prompt === nothing || prompt.decision !== :pending
            return d, nothing
        end
        new_d = copy(d)
        new_d[env_path] =
            InstantiationPrompt(accepted ? :accepted : :declined, PendingAnalysisRequest[])
        new_d, prompt.waiters
    end
    if caller.progress_token !== nothing
        message = if waiters === nothing
            nothing
        elseif accepted
            "Environment instantiation approved"
        elseif inspect_instantiation_needs(env_path).instantiate
            "Continuing without environment instantiation"
        else
            "Using manually instantiated environment"
        end
        send_progress(server, caller.progress_token, WorkDoneProgressEnd(; message))
    end
    if waiters === nothing
        if !haskey(msg, :error) && result isa Dict && get(result, "title", nothing) in
                (INSTANTIATE_ACTION_TITLE, SKIP_INSTANTIATION_ACTION_TITLE)
            show_info_message(server,
                """
                This environment instantiation prompt is no longer active.
                Your selection was not applied.
                """)
        end
        return nothing
    end
    replay_pending_analysis_requests!(server, waiters)
end

# Resolves the delayed environment instantiation with progress reporting.
# Called after receiving confirmation for server-initiated progress token.
function do_instantiation_with_progress(
        server::Server, ins_request::InstantiationRequest, token::ProgressToken
    )
    message_path = instantiation_message_path(ins_request)
    return with_instantiation_progress(server, token, message_path) do progress_io
        do_instantiation(server, ins_request; progress_io)
    end
end
