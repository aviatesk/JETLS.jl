const TESTRUNNER_RUN_TITLE = "▶ Run"
const TESTRUNNER_RERUN_TITLE = "▶ Rerun"
const TESTRUNNER_OPEN_LOGS_TITLE = "☰ Open logs"
const TESTRUNNER_CLEAR_RESULT_TITLE = "✓ Clear result"

const TEST_MACROS = [
    "@inferred",
    "@test",
    "@test_broken",
    "@test_deprecated",
    "@test_logs",
    "@test_nowarn",
    "@test_skip",
    "@test_throws",
    "@test_warn"
]

function summary_testrunner_result(result::TestRunnerResult)
    (; n_passed, n_failed, n_errored, n_broken, duration) = result.stats
    n_total = n_passed + n_failed + n_errored + n_broken
    summary = "[ Total: $n_total"
    iszero(n_passed)  || (summary *= " | Pass: $n_passed")
    iszero(n_failed)  || (summary *= " | Fail: $n_failed")
    iszero(n_errored) || (summary *= " | Error: $n_errored")
    iszero(n_broken)  || (summary *= " | Broken: $n_broken")
    duration_str = format_duration(duration)
    summary *= " | Time: $duration_str ]"
    return summary
end

testset_name(testsetinfo::TestsetInfo) = testset_name(testsetinfo.st0)
function testset_name(testset::SyntaxTree)
    desc = testset_description_node(testset)
    return isnothing(desc) ? "" : JS.sourcetext(desc)
end
testset_line(testsetinfo::TestsetInfo) = testset_line(testsetinfo.st0)
function testset_line(testset::SyntaxTree)
    desc = testset_description_node(testset)
    return isnothing(desc) ? JS.source_line(testset) : JS.source_line(desc)
end

# Find the description string node of a `@testset` macrocall.
# Returns a string literal for simple literals or a `:string` node for interpolated
# strings. Both include quotes in their sourcetext.
function testset_description_node(testset::SyntaxTree)
    for i = 2:JS.numchildren(testset)
        child = testset[i]
        if is_string_literal(child) || JS.head(child) === :string
            return child
        end
    end
    return nothing
end

"""
    compute_testsetinfos!(server::Server, st0::SyntaxTree, prev_testsetinfos::Vector{TestsetInfo})

Compute new testsetinfos from the syntax tree, preserving test results from
previous testsetinfos where testset names match. Clears extra diagnostics for
removed or renamed testsets.

Returns `(testsetinfos, any_deleted)` where `any_deleted` indicates whether any
diagnostics were cleared.
"""
function compute_testsetinfos!(
        server::Server, st0::SyntaxTree, prev_testsetinfos::Vector{TestsetInfo}
    )
    new_testsets = find_executable_testsets(st0)
    m = length(new_testsets)
    n = length(prev_testsetinfos)

    # Clear diagnostics for removed or renamed testsets
    any_deleted = false
    for i = 1:n
        prev_testsetinfoᵢ = prev_testsetinfos[i]
        if isdefined(prev_testsetinfoᵢ, :result)
            if i > m
                # testset was removed
                any_deleted |= clear_extra_diagnostics!(server, prev_testsetinfoᵢ.result.key)
            else
                # check if testset was renamed
                key = prev_testsetinfoᵢ.result.key
                if testset_name(new_testsets[i]) != key.testset_name
                    any_deleted |= clear_extra_diagnostics!(server, key)
                end
            end
        end
    end

    # Build new testsetinfos, preserving results where possible
    testsetinfos = if iszero(m)
        EMPTY_TESTSETINFOS
    else
        new_infos = Vector{TestsetInfo}(undef, m)
        for i = 1:m
            testsetᵢ = new_testsets[i]
            if i ≤ n
                prev_testsetinfoᵢ = prev_testsetinfos[i]
                if isdefined(prev_testsetinfoᵢ, :result)
                    key = prev_testsetinfoᵢ.result.key
                    if testset_name(testsetᵢ) == key.testset_name
                        new_infos[i] = TestsetInfo(testsetᵢ, prev_testsetinfoᵢ.result)
                    else
                        new_infos[i] = TestsetInfo(testsetᵢ)
                    end
                else
                    new_infos[i] = TestsetInfo(testsetᵢ)
                end
            else
                new_infos[i] = TestsetInfo(testsetᵢ)
            end
        end
        new_infos
    end

    return testsetinfos, any_deleted
end

function find_executable_testsets(st0_top::SyntaxTree)
    testsets = SyntaxList()
    traverse(st0_top) do st0::SyntaxTree
        if JS.head(st0) in (:function, :macro)
            # avoid visit inside function scope
            return traversal_no_recurse
        elseif JS.head(st0) === :macrocall && JS.numchildren(st0) ≥ 2
            macroname = st0[1]
            if get_name_val(macroname) == "@testset"
                if testset_description_node(st0) !== nothing
                    push!(testsets, st0)
                end
            end
        end
    end
    return testsets
end

function testrunner_code_lenses!(
        code_lenses::Vector{CodeLens}, uri::URI, fi::FileInfo
    )
    for (idx, testsetinfo) in enumerate(fi.testsetinfos)
        testrunner_code_lenses!(code_lenses, uri, fi, idx, testsetinfo)
    end
    return code_lenses
end

function testrunner_code_lenses!(
        code_lenses::Vector{CodeLens}, uri::URI, fi::FileInfo, idx::Int, testsetinfo::TestsetInfo
    )
    range = jsobj_to_range(testsetinfo.st0, fi)
    tsn = testset_name(testsetinfo)
    clear_arguments = run_arguments = Any[uri, idx, tsn]
    if isdefined(testsetinfo, :result)
        prev_result = testsetinfo.result.result
        let summary = summary_testrunner_result(prev_result)
            command = Command(;
                title = "$TESTRUNNER_RERUN_TITLE $tsn $summary",
                command = COMMAND_TESTRUNNER_RUN_TESTSET,
                arguments = run_arguments)
            push!(code_lenses, CodeLens(; range, command))
        end
        logs_arguments = Any[uri, idx, tsn]
        let command = Command(;
                title = TESTRUNNER_OPEN_LOGS_TITLE,
                command = COMMAND_TESTRUNNER_OPEN_LOGS,
                arguments = logs_arguments)
            push!(code_lenses, CodeLens(; range, command))
        end
        let command = Command(;
                title = TESTRUNNER_CLEAR_RESULT_TITLE,
                command = COMMAND_TESTRUNNER_CLEAR_RESULT,
                arguments = clear_arguments)
            push!(code_lenses, CodeLens(; range, command))
        end
    else
        command = Command(;
            title = "$TESTRUNNER_RUN_TITLE $tsn",
            command = COMMAND_TESTRUNNER_RUN_TESTSET,
            arguments = run_arguments)
        push!(code_lenses, CodeLens(; range, command))
    end
    return code_lenses
end

testrunner_code_lenses(args...) = # used by tests
    testrunner_code_lenses!(CodeLens[], args...)

function testrunner_code_actions!(
        code_actions::Vector{Union{CodeAction,Command}}, uri::URI, fi::FileInfo, action_range::Range
    )
    testrunner_testset_code_actions!(code_actions, uri, fi, action_range)
    testrunner_testcase_code_actions!(code_actions, uri, fi, action_range)
    return code_actions
end

testrunner_code_actions(args...) = # used by tests
    testrunner_code_actions!(Union{CodeAction,Command}[], args...)

# Unlike `overlap`, a selection that only touches the test range doesn't count,
# but a cursor right after the test (e.g. `@test ...│`) still does.
function testrunner_action_overlap(action_range::Range, test_range::Range)
    if action_range.start == action_range.var"end"
        return action_range.start ∈ test_range
    end
    return action_range.start < test_range.var"end" && test_range.start < action_range.var"end"
end

function testrunner_testset_code_actions!(
        code_actions::Vector{Union{CodeAction,Command}}, uri::URI, fi::FileInfo,
        action_range::Range
    )
    for (idx, testsetinfo) in enumerate(fi.testsetinfos)
        testrunner_testset_code_actions!(code_actions, uri, fi, idx, testsetinfo, action_range)
    end
    return code_actions
end

function testrunner_testset_code_actions!(
        code_actions::Vector{Union{CodeAction,Command}}, uri::URI, fi::FileInfo, idx::Int, testsetinfo::TestsetInfo, action_range::Range
    )
    tsr = jsobj_to_range(testsetinfo.st0, fi)
    testrunner_action_overlap(action_range, tsr) || return nothing
    tsn = testset_name(testsetinfo)
    clear_arguments = run_arguments = Any[uri, idx, tsn]
    if isdefined(testsetinfo, :result)
        prev_result = testsetinfo.result.result
        let summary = summary_testrunner_result(prev_result)
            title = "$TESTRUNNER_RERUN_TITLE $tsn $summary"
            command = Command(;
                title,
                command = COMMAND_TESTRUNNER_RUN_TESTSET,
                arguments = run_arguments)
            push!(code_actions, CodeAction(; title, command))
        end
        logs_arguments = Any[uri, idx, tsn]
        let title = TESTRUNNER_OPEN_LOGS_TITLE
            command = Command(;
                title,
                command = COMMAND_TESTRUNNER_OPEN_LOGS,
                arguments = logs_arguments)
            push!(code_actions, CodeAction(; title, command))
        end
        let title = TESTRUNNER_CLEAR_RESULT_TITLE
            command = Command(;
                title,
                command = COMMAND_TESTRUNNER_CLEAR_RESULT,
                arguments = clear_arguments)
            push!(code_actions, CodeAction(; title, command))
        end
    else
        title = "$TESTRUNNER_RUN_TITLE $tsn"
        command = Command(;
            title,
            command = COMMAND_TESTRUNNER_RUN_TESTSET,
            arguments = run_arguments)
        push!(code_actions, CodeAction(; title, command))
    end
    return code_actions
end

function testrunner_testcase_code_actions!(
        code_actions::Vector{Union{CodeAction,Command}}, uri::URI, fi::FileInfo, action_range::Range
    )
    st0_top = build_syntax_tree(fi)
    traverse(st0_top) do st0::SyntaxTree
        if JS.head(st0) in (:function, :macro)
            # avoid visit inside function scope
            return traversal_no_recurse
        elseif JS.head(st0) === :macrocall && JS.numchildren(st0) ≥ 1
            macroname = st0[1]
            if get_name_val(macroname) in TEST_MACROS
                tcr = jsobj_to_range(st0, fi)
                testrunner_action_overlap(action_range, tcr) || return nothing
                tcl = JS.source_line(st0)
                tct = backtick(JS.sourcetext(st0))
                run_arguments = Any[uri, tcl, tct]
                title = "$TESTRUNNER_RUN_TITLE $tct"
                command = Command(;
                    title,
                    command = COMMAND_TESTRUNNER_RUN_TESTCASE,
                    arguments = run_arguments)
                push!(code_actions, CodeAction(; title, command))
            end
        end
    end
    return code_actions
end

# Returns the workspace root to feed `testrunner` as `--root-path`, but only
# when needed: for unsaved (`untitled:`/`buffer:`) URIs the `filepath` we send
# has no `dirname`, so the runner needs an explicit base for relative
# `include` calls. Saved files have a real `dirname` and should rely on it.
function testrunner_root_path(state::ServerState, uri::URI)
    isunsaveduri(uri) || return nothing
    return isdefined(state, :root_path) ? state.root_path : nothing
end

# `julia -m TestRunner` resolves `TestRunner` by name like its Pkg app shim does, which
# requires the root project of the environment JETLS is loaded from. It is captured at load
# time since the server replaces `LOAD_PATH` afterwards (see `@with_cli_LOAD_PATH`).
# A missing environment is reported only when tests are run (see `testrunner_launcher`),
# since JETLS can also be loaded as a library without TestRunner, e.g. to run `jetls check`.
const testrunner_load_path = Ref{Union{Nothing,String}}(nothing)
push_init_hook!() do
    testrunner_load_path[] = try
        find_testrunner_load_path()
    catch err
        @error "Failed to locate the environment of TestRunner.jl"
        locked_display_error(stderr, err, catch_backtrace())
        nothing
    end
end

function find_testrunner_load_path()
    pkgid = Base.PkgId(TestRunner)
    (_, env) = @something (@lock Base.require_lock Base.locate_package_env(pkgid)) return nothing
    return find_testrunner_load_path(env, pkgid)
end

function find_testrunner_load_path(env::String, pkgid::Base.PkgId)
    project_file = Base.env_project_file(env)
    project_file isa String || return nothing
    manifest_file = @something Base.project_file_manifest_path(project_file) return nothing
    load_path = dirname(manifest_file)
    root_project_file = Base.env_project_file(load_path)
    root_project_file isa String || return nothing
    Base.explicit_project_deps_get(root_project_file, pkgid.name) == pkgid.uuid || return nothing
    return load_path
end

struct TestRunnerLauncher
    julia::Cmd
    julia_args::Vector{String}
    env::Vector{Pair{String,Union{Nothing,String}}}
end

# Selects the Julia executable in the same way as the managed installations of the clients:
# `JULIA_APPS_JULIA_CMD` names the executable, `JULIAUP_CHANNEL` selects a channel of the
# `julia` launcher, and tests run with the Julia running JETLS otherwise. `julia_exe`, given
# by `jetls test --julia`, takes precedence over them.
function testrunner_launcher(server::Server; julia_exe::Union{Nothing,String} = nothing)
    load_path = @something testrunner_load_path[] begin
        return "Failed to locate the environment of TestRunner.jl bundled with JETLS. " *
            "TestRunner.jl must be a direct dependency of the root project of the environment JETLS is loaded from."
    end
    env = get_config(server, :testrunner, :env)
    julia_cmd = if julia_exe !== nothing
        exe = @something Sys.which(julia_exe) return app_notfound_message(julia_exe)
        `$exe`
    elseif haskey(env, "JULIA_APPS_JULIA_CMD")
        julia = env["JULIA_APPS_JULIA_CMD"]
        exe = @something Sys.which(julia) begin
            return app_notfound_message(julia) * check_settings_message(:testrunner, :env)
        end
        `$exe`
    elseif haskey(env, "JULIAUP_CHANNEL")
        exe = @something Sys.which("julia") begin
            return app_notfound_message("julia") * check_settings_message(:testrunner, :env)
        end
        `$exe`
    else
        Base.julia_cmd()
    end
    julia_args = get_config(server, :testrunner, :julia_args)
    launcher_env = Pair{String,Union{Nothing,String}}[
        env...,
        "JULIA_LOAD_PATH" => load_path,
        "JULIA_PROJECT" => nothing]
    return TestRunnerLauncher(julia_cmd, julia_args, launcher_env)
end

# `julia_args` follows the options set here so that it can override them, e.g. the detected
# test environment. `nocolor` is for the commands whose output the server reads instead of
# a terminal: the test process would otherwise color it when this process runs with
# `--color=yes`, which `Base.julia_cmd` passes on, or with `FORCE_COLOR` set.
function testrunner_cmd(launcher::TestRunnerLauncher, test_env_path::Union{Nothing,String},
                        args::Cmd; nocolor::Bool = false)
    color_args = nocolor ? `--color=no` : ``
    project_args = isnothing(test_env_path) ? `` : `--project=$test_env_path`
    julia_args = `--startup-file=no $color_args $project_args $(launcher.julia_args)`
    cmd = `$(launcher.julia) $julia_args -m TestRunner $args`
    return addenv(cmd, launcher.env...)
end

# `@testset` execution
function testrunner_testset_cmd(launcher::TestRunnerLauncher, filepath::String, tsn::String, tsl::Int,
                                test_env_path::Union{Nothing,String},
                                root_path::Union{Nothing,String}, json_file::String)
    tsn = rlstrip(tsn, '"')
    # `--root-path` only matters when `filepath` is a virtual identifier
    # (no `dirname`); for saved files we omit it to avoid implying a
    # workspace-relative include base that doesn't apply.
    root_args = isnothing(root_path) ? `` : `--root-path=$root_path`
    return testrunner_cmd(launcher, test_env_path,
        `--verbose $root_args --json-file=$json_file --read-stdin $filepath $tsn --filter-lines=$tsl`;
        nocolor = true)
end

# `@test` execution
function testrunner_testcase_cmd(launcher::TestRunnerLauncher, filepath::String, tcl::Int,
                                 test_env_path::Union{Nothing,String},
                                 root_path::Union{Nothing,String}, json_file::String)
    # See `testrunner_testset_cmd` for the rationale behind `--root-path`.
    root_args = isnothing(root_path) ? `` : `--root-path=$root_path`
    return testrunner_cmd(launcher, test_env_path,
        `--verbose $root_args --json-file=$json_file --read-stdin $filepath L$tcl`;
        nocolor = true)
end

function testrunner_diagnostic_to_related_information(diagnostic::TestRunnerDiagnostic)
    relatedInformation = DiagnosticRelatedInformation[]
    for info in @something diagnostic.relatedInformation return nothing
        filename = stackframe_filename(info.filename)
        is_unknown_file(filename) && continue
        uri = to_valid_uri(filename)
        range = line_range(info.line)
        location = Location(; uri, range)
        message = info.message
        push!(relatedInformation, DiagnosticRelatedInformation(; location, message))
    end
    return relatedInformation
end

# As in the messages of top-level reports of JET, the summary is followed by a blank line and
# the details, which are put in a code block for Markdown rendering to keep their layout
function testrunner_diagnostic_message(
        diagnostic::TestRunnerDiagnostic; markdown_rendering::Bool = false
    )
    (; summary, details) = diagnostic
    isempty(details) && return summary
    return sprint() do io::IO
        print(io, summary, "\n\n")
        if markdown_rendering
            JET.print_markdown_codeblock(io, details)
        else
            print(io, details)
        end
    end
end

function testrunner_result_to_diagnostics(
        result::TestRunnerResult; markdown_rendering::Bool = false
    )
    uri2diagnostics = URI2Diagnostics()
    for diag in result.diagnostics
        uri = to_valid_uri(diag.filename)
        relatedInformation = testrunner_diagnostic_to_related_information(diag)
        diagnostic = Diagnostic(;
            range = line_range(diag.line),
            severity = DiagnosticSeverity.Error,
            message = testrunner_diagnostic_message(diag; markdown_rendering),
            source = DIAGNOSTIC_SOURCE_EXTRA,
            code = TESTRUNNER_TEST_FAILURE_CODE,
            codeDescription = diagnostic_code_description(TESTRUNNER_TEST_FAILURE_CODE),
            relatedInformation)
        push!(get!(Vector{Diagnostic}, uri2diagnostics, uri), diagnostic)
    end
    return uri2diagnostics
end

struct TestRunnerMessageRequestCaller2 <: RequestCaller
    testset_name::String
    logs::String
end

struct TestRunnerMessageRequestCaller4 <: RequestCaller
    testset_name::String
    uri::URI
    idx::Int
    logs::String
end

function show_testrunner_result_in_message(server::Server, result::TestRunnerResult,
                                           title::String, request_key::String=title;
                                           next_info=nothing,
                                           extra_message::Union{Nothing,String}=nothing)
    summary = summary_testrunner_result(result)
    message = "Test results for $title: $summary"
    if !isnothing(extra_message)
        message *= extra_message
    end

    (; n_failed, n_errored, n_broken) = result.stats
    msg_type = if n_failed > 0 || n_errored > 0
        MessageType.Error
    elseif n_broken > 0
        MessageType.Warning
    else
        MessageType.Info
    end

    if isnothing(next_info)
        actions = MessageActionItem[
            MessageActionItem(; title = TESTRUNNER_OPEN_LOGS_TITLE)
        ]
        request_caller = TestRunnerMessageRequestCaller2(request_key, result.logs)
    else
        actions = MessageActionItem[
            MessageActionItem(; title = TESTRUNNER_RERUN_TITLE)
            MessageActionItem(; title = TESTRUNNER_OPEN_LOGS_TITLE)
            MessageActionItem(; title = TESTRUNNER_CLEAR_RESULT_TITLE)
        ]
        (; uri, idx) = next_info
        request_caller = TestRunnerMessageRequestCaller4(request_key, uri, idx, result.logs)
    end

    id = unique_id("ShowMessageRequest")
    addrequest!(server, id=>request_caller)

    params = ShowMessageRequestParams(; type = msg_type, message, actions)
    send(server, ShowMessageRequest(; id, params))
end

function handle_test_runner_message_response2(
        server::Server, msg::Dict{Symbol,Any},
        request_caller::TestRunnerMessageRequestCaller2
    )
    if handle_response_error(server, msg, "show test action (logs)")
        return
    elseif haskey(msg, :result) && msg[:result] !== nothing
        selected = msg[:result] # ::MessageActionItem
        title = get(selected, "title", "")
        (; testset_name, logs) = request_caller
        if title == TESTRUNNER_OPEN_LOGS_TITLE
            open_testsetinfo_logs!(server, testset_name, logs)
        else
            error(lazy"Unknown action: $title")
        end
    end
    # If user cancelled (result is null), do nothing
end

function handle_test_runner_message_response4(
        server::Server, msg::Dict{Symbol,Any},
        request_caller::TestRunnerMessageRequestCaller4
    )
    if handle_response_error(server, msg, "show test actions")
        return
    elseif haskey(msg, :result) && msg[:result] !== nothing
        selected = msg[:result] # ::MessageActionItem
        title = get(selected, "title", "")
        (; testset_name, uri, idx, logs) = request_caller
        if title == TESTRUNNER_RERUN_TITLE
            error_msg = testrunner_run_testset_from_uri(server, uri, idx, testset_name)
            if error_msg !== nothing
                show_error_message(server, error_msg)
            end
        elseif title == TESTRUNNER_OPEN_LOGS_TITLE
            open_testsetinfo_logs!(server, testset_name, logs; source_uri=uri, testset_index=idx)
        elseif title == TESTRUNNER_CLEAR_RESULT_TITLE
            try_clear_testrunner_result!(server, uri, idx, testset_name)
        else
            error(lazy"Unknown action: $title")
        end
    end
    # If user cancelled (result is null), do nothing
end

function testrunner_run_testset(
        server::Server, uri::URI, fi::FileInfo, idx::Int, tsn::String, filepath::String;
        cancellable_token::Union{Nothing,CancellableToken} = nothing
    )
    launcher = testrunner_launcher(server)
    if launcher isa String
        show_error_message(server, launcher)
        if !isnothing(cancellable_token)
            send_progress(server, cancellable_token.token, WorkDoneProgressEnd(; message = "Failed to launch TestRunner"))
        end
        return
    end

    if !isnothing(cancellable_token)
        send_progress(server, cancellable_token.token,
            WorkDoneProgressBegin(;
                cancellable = true,
                title = "Running tests for $tsn"))
    end

    local result::String
    try
        result = _testrunner_run_testset(server, launcher, uri, fi, idx, tsn, filepath; cancellable_token)
    catch err
        result = sprint(locked_showerror, err, catch_backtrace())
        @error "Error from testrunner executor" err
        show_error_message(server, """
            An unexpected error occurred while setting up TestRunner.jl or handling the result:
            See the server log for details.
            """)
    finally
        @assert @isdefined(result) "`result` should be defined at this point"
        if !isnothing(cancellable_token)
            send_progress(server, cancellable_token.token, WorkDoneProgressEnd(; message = result))
        end
    end
end

# Check if the `@testset` mapping state in testsetinfos is still in the expected state
is_testsetinfo_valid(fi::FileInfo, idx::Int) = checkbounds(Bool, fi.testsetinfos, idx)
function is_testsetinfo_valid(server::Server, uri::URI, fi::FileInfo, idx::Int)
    current_fi = get_file_info(server.state, uri)
    current_fi === nothing && return false
    current_fi !== fi && return false
    return is_testsetinfo_valid(fi, idx)
end

function read_testrunner_output(
        testrunnerproc::Base.Process, output::Pipe,
        cancellable_token::Union{Nothing,CancellableToken}
    )
    cancelled = Ref(false)
    cancellation_task = if cancellable_token === nothing
        nothing
    else
        @async begin
            while process_running(testrunnerproc)
                if is_cancelled(cancellable_token.cancel_flag)
                    cancelled[] = true
                    kill(testrunnerproc)
                    break
                end
                sleep(0.1)
            end
            if is_cancelled(cancellable_token.cancel_flag)
                cancelled[] = true
            end
        end
    end
    try
        text = read(output, String)
        process_success = success(testrunnerproc)
        if cancellation_task !== nothing
            wait(cancellation_task; throw = false)
        end
        return (; output = text, process_success, cancelled = cancelled[])
    finally
        close(output)
        if process_running(testrunnerproc)
            kill(testrunnerproc)
        end
        wait(testrunnerproc)
        if cancellation_task !== nothing
            wait(cancellation_task; throw = false)
        end
    end
end

function log_testrunner_failure(
        cmd::Cmd, proc::Base.Process, output::String, reason::Symbol;
        parse_error::Union{Nothing,String} = nothing
    )
    details = (;
        cmd = Cmd(cmd.exec), # omit the environment, which may contain secrets
        exitcode = proc.exitcode,
        termsignal = proc.termsignal,
        output_bytes = ncodeunits(output),
        reason,
        parse_error,
    )
    @error "TestRunner execution failed" details output_tail = Text(last(output, 20_000))
    return nothing
end

# `make_cmd(json_file)` makes the command to run TestRunner with `--json-file=$json_file`.
# The output of the command, with stdout and stderr merged in order, becomes the logs of
# the result.
function read_testrunner_result(
        make_cmd::Function, server::Server, source::String;
        cancellable_token::Union{Nothing,CancellableToken} = nothing
    )
    return mktempdir() do dir
        json_file = joinpath(dir, "result.json")
        cmd = make_cmd(json_file)::Cmd
        output_pipe = Pipe()
        testrunnerproc = run(pipeline(cmd;
            stdin = IOBuffer(source), stdout = output_pipe, stderr = output_pipe); wait = false)
        close(output_pipe.in)
        (; output, process_success, cancelled) =
            read_testrunner_output(testrunnerproc, output_pipe, cancellable_token)
        cancelled && return "Test execution cancelled by user"

        result = try
            LSP.JSON3.read(read(json_file), TestRunnerResult)
        catch err
            if process_success
                parse_error = sprint(locked_showerror, err, catch_backtrace())
                log_testrunner_failure(cmd, testrunnerproc, output, :invalid_output; parse_error)
            else
                log_testrunner_failure(cmd, testrunnerproc, output, :process)
            end
            show_error_message(server, """
            An unexpected error occurred while executing TestRunner.jl:
            See the server log for details.
            """)
            return "Test execution failed"
        end

        expected_test_failure =
            testrunnerproc.termsignal == 0 &&
            testrunnerproc.exitcode == 1 &&
            (!iszero(result.stats.n_failed) || !iszero(result.stats.n_errored))
        if !process_success && !expected_test_failure
            log_testrunner_failure(cmd, testrunnerproc, output, :process)
            show_error_message(server, """
            An unexpected error occurred while executing TestRunner.jl:
            See the server log for details.
            """)
            return "Test execution failed"
        end
        return TestRunnerResult(;
            result.filename, result.patterns, result.stats, logs = output,
            result.diagnostics, result.testsets)
    end
end

function _testrunner_run_testset(
        server::Server, launcher::TestRunnerLauncher, uri::URI, fi::FileInfo,
        idx::Int, tsn::String, filepath::String;
        cancellable_token::Union{Nothing, CancellableToken} = nothing
    )
    if !is_testsetinfo_valid(server, uri, fi, idx)
        show_warning_message(server, """
            The test structure has changed significantly, so test execution is being cancelled.
            Please run the test again from the code lens or code actions currently displayed in the editor.
            """)
        return "Test execution cancelled"
    end

    tsl = testset_line(fi.testsetinfos[idx])
    test_env_path = find_uri_env_path(server.state, uri)
    root_path = testrunner_root_path(server.state, uri)
    source = String(document_text(fi))
    result = read_testrunner_result(server, source; cancellable_token) do json_file
        testrunner_testset_cmd(launcher, filepath, tsn, tsl, test_env_path, root_path, json_file)
    end
    result isa String && return result

    ret = summary_testrunner_result(result)

    # Update testsetinfos with the new result atomically
    key = TestsetDiagnosticsKey(uri, tsn, idx)
    updated = store!(server.state.file_cache) do cache
        current_fi = get(cache, uri, nothing)
        if current_fi === nothing || !is_testsetinfo_valid(current_fi, idx)
            return cache, false
        end
        new_infos = copy(current_fi.testsetinfos)
        new_infos[idx] = TestsetInfo(new_infos[idx].st0, TestsetResult(result, key))
        new_fi = FileInfo(current_fi; testsetinfos=new_infos)
        Base.PersistentDict(cache, uri => new_fi), true
    end
    if !updated
        # If the file state has changed during test execution, it's difficult to apply results to the file:
        # Simply show only the option to open logs
        show_testrunner_result_in_message(server, result, #=title=#tsn)
        return ret
    end

    if supports_text_document_content(server)
        log_uri = testsetinfo_logs_content_uri(uri, idx, String(rlstrip(tsn, '"')))
        update_text_document_content!(server, log_uri, result.logs)
    end

    if !isempty(result.diagnostics)
        markdown_rendering = supports(server, :textDocument, :diagnostic, :markupMessageSupport)
        val = testrunner_result_to_diagnostics(result; markdown_rendering)
        store!(server.state.extra_diagnostics) do data
            return ExtraDiagnosticsData(data, key=>val), nothing
        end
    else
        store!(server.state.extra_diagnostics) do data
            if haskey(data, key)
                new_data = copy(data)
                delete!(new_data, key)
                new_data, nothing
            else
                data, nothing
            end
        end
    end
    notify_diagnostics!(server; ensure_cleared=uri)

    if supports(server, :workspace, :codeLens, :refreshSupport)
        request_codelens_refresh!(server)
    end
    show_testrunner_result_in_message(server, result, #=title=#tsn; next_info=(; uri, idx))

    return ret
end

function testrunner_run_testcase(
        server::Server, uri::URI, tcl::Int, tct::String, filepath::String, source::String;
        cancellable_token::Union{Nothing,CancellableToken} = nothing
    )
    launcher = testrunner_launcher(server)
    if launcher isa String
        show_error_message(server, launcher)
        if !isnothing(cancellable_token)
            send_progress(server, cancellable_token.token, WorkDoneProgressEnd(; message = "Failed to launch TestRunner"))
        end
        return
    end

    if !isnothing(cancellable_token)
        send_progress(server, cancellable_token.token,
            WorkDoneProgressBegin(;
                cancellable = true,
                title = "Running test case $tct at L$tcl"))
    end

    local result::String
    try
        result = _testrunner_run_testcase(server, launcher, uri, tcl, tct, filepath, source; cancellable_token)
    catch err
        result = sprint(showerror, err, catch_backtrace())
        @error "Error from testrunner executor" err
        show_error_message(server, """
            An unexpected error occurred while setting up TestRunner.jl or handling the result:
            See the server log for details.
            """)
    finally
        @assert @isdefined(result) "`result` should be defined at this point"
        if !isnothing(cancellable_token)
            send_progress(server, cancellable_token.token, WorkDoneProgressEnd(; message = result))
        end
    end
end

function _testrunner_run_testcase(
        server::Server, launcher::TestRunnerLauncher, uri::URI, tcl::Int, tct::String,
        filepath::String, source::String;
        cancellable_token::Union{Nothing,CancellableToken} = nothing
    )
    test_env_path = find_uri_env_path(server.state, uri)
    root_path = testrunner_root_path(server.state, uri)
    result = read_testrunner_result(server, source; cancellable_token) do json_file
        testrunner_testcase_cmd(launcher, filepath, tcl, test_env_path, root_path, json_file)
    end
    result isa String && return result

    # Show the results of this `@test` case temporarily as diagnostics:
    # The `Server` (or `FileInfo`) doesn't track the state of each `@test`,
    # so we can't map editor state to diagnostics.
    # Show error information to the user as temporary diagnostics.
    markdown_rendering = supports(server, :textDocument, :diagnostic, :markupMessageSupport)
    uri2diagnostics = testrunner_result_to_diagnostics(result; markdown_rendering)
    notify_temporary_diagnostics!(server, uri2diagnostics)
    Threads.@spawn begin
        sleep(10)
        notify_diagnostics!(server; ensure_cleared=uri) # refresh diagnostics after 5 sec
    end

    extra_message = isempty(uri2diagnostics) ? nothing : """\n
        Test failures are shown as temporary diagnostics in the editor for 10 seconds.
        Open logs to view detailed error messages that persist."""

    show_testrunner_result_in_message(server, result, "$tct", #=request_key=#""; extra_message)

    return summary_testrunner_result(result)
end

is_testsetinfo_logs_filename_unsafe(c::Char) =
    isspace(c) || iscntrl(c) ||
    c in ('%', '/', '\\', '?', '#', '<', '>', ':', '"', '|', '*')

# This builds a filesystem name, not a URI component. Keep Unicode names as-is
# and let `filepath2uri` percent-encode the final path; putting literal `%XX`
# escapes in the filename would show up as `%25XX` in `file:` links.
function testsetinfo_logs_filename(tsn::AbstractString)
    io = IOBuffer()
    last_replaced = false
    for c in tsn
        if is_testsetinfo_logs_filename_unsafe(c)
            if !last_replaced
                print(io, '_')
                last_replaced = true
            end
        else
            print(io, c)
            last_replaced = false
        end
    end
    name = strip(String(take!(io)), '_')
    isempty(name) && (name = "testset")
    length(name) > 80 && (name = first(name, 80))
    return "TestRunner_$name.log"
end

function testsetinfo_logs_content_uri(source_uri::URI, idx::Int, tsn::AbstractString)
    query = LSP.URIs2.escapeuri((source=string(source_uri), index=idx, name=tsn))
    return URI(; scheme = TESTRUNNER_LOGS_SCHEME, path = "/testrunner/logs", query)
end

# Look up the logs of the testset at `idx` in `uri`. Returns `nothing` if the file or
# its result is gone (e.g. cleared, or the file changed since the code lens / action
# that carries this `idx` was generated), so the caller can degrade gracefully.
function get_testsetinfo_logs(state::ServerState, uri::URI, idx::Int)
    fi = @something get_file_info(state, uri) return nothing
    is_testsetinfo_valid(fi, idx) || return nothing
    testsetinfo = fi.testsetinfos[idx]
    isdefined(testsetinfo, :result) || return nothing
    return testsetinfo.result.result.logs
end

function open_testsetinfo_logs!(
        server::Server, tsn::String, logs::String;
        source_uri::Union{Nothing,URI} = nothing,
        testset_index::Union{Nothing,Int} = nothing
    )
    testset_name = String(rlstrip(tsn, '"'))
    content_uri = source_uri !== nothing && testset_index !== nothing ?
        testsetinfo_logs_content_uri(source_uri, testset_index, testset_name) : nothing
    return open_text_document_content!(server, content_uri,
        #=label=# "test logs for `$testset_name`",
        #=tempfile_name=# testsetinfo_logs_filename(testset_name),
        ProduceText(() -> logs))
end

struct TestRunnerTestsetProgressCaller <: RequestCaller
    uri::URI
    fi::FileInfo
    idx::Int
    testset_name::String
    filepath::String
    token::ProgressToken
end
cancellable_token_impl(rc::TestRunnerTestsetProgressCaller) = rc.token

"""
    testrunner_run_testset_from_uri(server::Server, uri::URI, idx::Int) -> Union{Nothing, String}

Run tests for the testset at the given index in the file specified by URI.
The current editor buffer is piped to TestRunner via stdin, so the file does not need to be saved.
Returns `nothing` if the test was started successfully, or an error message string otherwise.
"""
function testrunner_run_testset_from_uri(server::Server, uri::URI, idx::Int, tsn::String)
    fi = @something get_file_info(server.state, uri) begin
        return "File is no longer available in the editor"
    end
    filepath = uri2filename(uri)

    if supports(server, :window, :workDoneProgress)
        id = unique_id("WorkDoneProgressCreateRequest_testrunner")
        token = unique_id("TestRunnerProgress")
        addrequest!(server, id=>TestRunnerTestsetProgressCaller(uri, fi, idx, tsn, filepath, token))
        params = WorkDoneProgressCreateParams(; token)
        send(server, WorkDoneProgressCreateRequest(; id, params))
    else
        testrunner_run_testset(server, uri, fi, idx, tsn, filepath)
    end
    return nothing
end

function handle_testrunner_testset_progress_response(
        server::Server, msg::Dict{Symbol,Any},
        request_caller::TestRunnerTestsetProgressCaller, cancel_flag::CancelFlag
    )
    if handle_response_error(server, msg, "create work done progress")
        return
    end
    (; uri, fi, idx, testset_name, filepath, token) = request_caller
    cancellable_token = CancellableToken(token, cancel_flag)
    testrunner_run_testset(server, uri, fi, idx, testset_name, filepath; cancellable_token)
end

struct TestRunnerTestcaseProgressCaller <: RequestCaller
    uri::URI
    testcase_line::Int
    testcase_text::String
    filepath::String
    source::String
    token::ProgressToken
end
cancellable_token_impl(rc::TestRunnerTestcaseProgressCaller) = rc.token

function testrunner_run_testcase_from_uri(server::Server, uri::URI, tcl::Int, tct::String)
    fi = @something get_file_info(server.state, uri) begin
        return "File is no longer available in the editor"
    end
    filepath = uri2filename(uri)
    source = String(document_text(fi))

    if supports(server, :window, :workDoneProgress)
        id = unique_id("WorkDoneProgressCreateRequest_testrunner")
        token = unique_id("TestRunnerProgress")
        addrequest!(server, id=>TestRunnerTestcaseProgressCaller(uri, tcl, tct, filepath, source, token))
        params = WorkDoneProgressCreateParams(; token)
        send(server, WorkDoneProgressCreateRequest(; id, params))
    else
        testrunner_run_testcase(server, uri, tcl, tct, filepath, source)
    end
    return nothing
end

function handle_testrunner_testcase_progress_response(
        server::Server, msg::Dict{Symbol,Any},
        request_caller::TestRunnerTestcaseProgressCaller, cancel_flag::CancelFlag
    )
    if handle_response_error(server, msg, "create work done progress")
        return
    end
    (; uri, testcase_line, testcase_text, filepath, source, token) = request_caller
    cancellable_token = CancellableToken(token, cancel_flag)
    testrunner_run_testcase(server, uri, testcase_line, testcase_text, filepath, source; cancellable_token)
end

"""
    try_clear_testrunner_result!(server::Server, uri::URI, idx::Int, tsn::String)

Clear test results for the `@testset` whose name is `tsn` at the given `idx` in the file specified by `uri`.
Validates that the file exists and the `@testset` result can be mapped to the current editor state.
"""
function try_clear_testrunner_result!(server::Server, uri::URI, idx::Int, tsn::String)
    # Update testsetinfos to clear the result atomically
    updated = store!(server.state.file_cache) do cache
        fi = get(cache, uri, nothing)
        if fi === nothing || !is_testsetinfo_valid(fi, idx)
            # file is no longer open or has been modified, just do nothing
            return cache, false
        end
        new_infos = copy(fi.testsetinfos)
        new_infos[idx] = TestsetInfo(new_infos[idx].st0)
        new_fi = FileInfo(fi; testsetinfos=new_infos)
        Base.PersistentDict(cache, uri => new_fi), true
    end
    updated || return nothing

    if supports_text_document_content(server)
        log_uri = testsetinfo_logs_content_uri(uri, idx, String(rlstrip(tsn, '"')))
        delete_text_document_content!(server, log_uri)
    end

    if clear_extra_diagnostics!(server, TestsetDiagnosticsKey(uri, tsn, idx))
        notify_diagnostics!(server; ensure_cleared=uri)
    end

    # Also refresh code lens if supported
    if supports(server, :workspace, :codeLens, :refreshSupport)
        request_codelens_refresh!(server)
    end

    return nothing
end
