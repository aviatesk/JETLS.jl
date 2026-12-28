module test_did_change_watched_files

using Test
using JETLSCore

include("setup.jl")

# `workspace/didChangeWatchedFiles` does not support static registration,
# so we need to allow dynamic registration here to test it
const CLIENT_CAPABILITIES = ClientCapabilities(;
    workspace = WorkspaceClientCapabilities(;
        didChangeWatchedFiles = DidChangeWatchedFilesClientCapabilities(;
            dynamicRegistration = true)))

const DEBOUNCE_DEFAULT = JETLSCore.get_config(JETLSCore.ConfigManager(JETLSCore.ConfigManagerData()), :full_analysis, :debounce)
const TESTRUNNER_DEFAULT = JETLSCore.get_config(JETLSCore.ConfigManager(JETLSCore.ConfigManagerData()), :testrunner, :julia_args)

@testset "watched-file registration patterns" begin
    mktempdir() do dir
        root_uri = filepath2uri(dir)
        for relative_pattern_support in (false, true)
            capabilities = ClientCapabilities(;
                workspace = WorkspaceClientCapabilities(;
                    didChangeWatchedFiles = DidChangeWatchedFilesClientCapabilities(;
                        dynamicRegistration = true,
                        relativePatternSupport = relative_pattern_support)))
            withserver(; capabilities, rootUri = root_uri) do (;
                    register_capability_json_request
                )
                registration = only(
                    reg for reg in register_capability_json_request.params.registrations
                    if reg.method == "workspace/didChangeWatchedFiles")
                options = registration.registerOptions::Dict{String,Any}
                patterns = Any[watcher["globPattern"] for watcher in options["watchers"]]
                expected = if relative_pattern_support
                    [Dict{String,Any}(
                        "baseUri" => string(root_uri),
                        "pattern" => pattern)
                        for pattern in (JETLSCore.CONFIG_FILE, JETLSCore.PROFILE_TRIGGER_FILE, "**/*.jl")
                    ]
                else
                    [
                        JETLSCore.CONFIG_FILE_GLOB_PATTERN,
                        "**/$(JETLSCore.PROFILE_TRIGGER_FILE)",
                        "**/*.jl"
                    ]
                end
                @static if JETLSCore.JETLS_DEV_MODE
                    revise_pattern = relative_pattern_support ?
                        Dict{String,Any}(
                            "baseUri" => string(root_uri),
                            "pattern" => JETLSCore.SERVER_REVISE_TRIGGER_FILE
                        ) :
                        "**/$(JETLSCore.SERVER_REVISE_TRIGGER_FILE)"
                    push!(expected, revise_pattern)
                end
                @test patterns == expected
            end
        end
    end
end

# Test the full cycle of `DidChangeWatchedFilesNotification`:
# 1. Initialize with `.JETLSConfig.toml` file.
# 2. Change the keys that require reload
# 3. Add new keys
# 4. Change the keys that do not require reload
# 5. Delete `.JETLSConfig.toml` file
# 6. Re-create `.JETLSConfig.toml` file
# 7. Create a new file that is not a config file
@testset "DidChangeWatchedFilesNotification full-cycle" begin
    mktempdir() do tmpdir
        config_path = joinpath(tmpdir, ".JETLSConfig.toml")
        config_event_uri = filepath2uri(config_path)
        config_event_path = uri2filepath(config_event_uri)::String
        TESTRUNNER_STARTUP = "testrunner_startup"
        write(config_path, """
            [testrunner]
            julia_args = [\"$TESTRUNNER_STARTUP\"]
            """)
        rootUri = filepath2uri(tmpdir)
        withserver(; rootUri, capabilities=CLIENT_CAPABILITIES) do (; writereadmsg, server)
            manager = server.state.config_manager

            @test JETLSCore.get_config(manager, :testrunner, :julia_args) == [TESTRUNNER_STARTUP]

            write(config_path, """
                [testrunner]
                julia_args = [\"$TESTRUNNER_STARTUP\"]
                """)

            DEBOUNCE_V2 = 300.0
            # Add a new key `full_analysis.debounce`
            write(config_path, """
                [full_analysis]
                debounce = $DEBOUNCE_V2
                [testrunner]
                julia_args = [\"$TESTRUNNER_STARTUP\"]
                """)

            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Changed)]))
                (; raw_res) = writereadmsg(msg)
                @test raw_res isa ShowMessageNotification
                @test raw_res.params.type == MessageType.Info
                expected_changes_msg = JETLSCore.changed_settings_message([
                    JETLSCore.ConfigChange("full_analysis.debounce", DEBOUNCE_DEFAULT, DEBOUNCE_V2)
                ])
                @test occursin(expected_changes_msg, raw_res.params.message)
            end

            # `full_analysis.debounce` should be changed
            @test JETLSCore.get_config(manager, :full_analysis, :debounce) == DEBOUNCE_V2

            # Change `testrunner.julia_args`
            TESTRUNNER_V2 = "testrunner_v2"
            write(config_path, """
                [full_analysis]
                debounce = $DEBOUNCE_V2
                [testrunner]
                julia_args = [\"$TESTRUNNER_V2\"]
                """)

            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Changed)]))
                (; raw_res) = writereadmsg(msg)
                @test raw_res isa ShowMessageNotification
                @test raw_res.params.type == MessageType.Info
                expected_changes_msg = JETLSCore.changed_settings_message([
                    JETLSCore.ConfigChange("testrunner.julia_args", [TESTRUNNER_STARTUP], [TESTRUNNER_V2])
                ])
                @test occursin(expected_changes_msg, raw_res.params.message)
                @test !occursin("full_analysis.debounce", raw_res.params.message)
            end

            # `testrunner.julia_args` should be updated
            @test JETLSCore.get_config(manager, :testrunner, :julia_args) == [TESTRUNNER_V2]

            # unknown keys should be reported
            write(config_path, """
                [full_analysis]
                ___unknown_key___ = \"value\"
                """)
            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Changed)]))
                (; raw_res) = writereadmsg(msg)
                @test raw_res isa ShowMessageNotification
                @test raw_res.params.type == MessageType.Error
                expected_error_msg = JETLSCore.unmatched_key_in_config_file_msg(config_event_path, ["full_analysis", "___unknown_key___"])
                @test occursin(expected_error_msg, raw_res.params.message)
            end

            # Delete the config file
            rm(config_path)
            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Deleted)]))
                (; raw_res) = writereadmsg(msg; read=2)
                @test any(raw_res) do r
                    r isa ShowMessageNotification &&
                    r.params.type == MessageType.Info &&
                    occursin(JETLSCore.config_file_deleted_msg(config_event_path), r.params.message)
                end
                @test any(raw_res) do r
                    if r isa ShowMessageNotification && r.params.type == MessageType.Info
                        expected_changes = JETLSCore.changed_settings_message([
                            JETLSCore.ConfigChange("full_analysis.debounce", DEBOUNCE_V2, DEBOUNCE_DEFAULT),
                            JETLSCore.ConfigChange("testrunner.julia_args", [TESTRUNNER_V2], TESTRUNNER_DEFAULT)
                        ])
                        return occursin(expected_changes, r.params.message)
                    end
                    return false
                end
            end

            # After deletion, the debounce should be reverted to the default
            @test JETLSCore.get_config(manager, :full_analysis, :debounce) == DEBOUNCE_DEFAULT

            # re-create the config file
            TESTRUNNER_RECREATE = "testrunner_recreate"
            write(config_path, """
                [testrunner]
                julia_args = [\"$TESTRUNNER_RECREATE\"]
                """)

            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Created)]))
                (; raw_res) = writereadmsg(msg; read=2)
                @test any(raw_res) do r
                    r isa ShowMessageNotification &&
                    r.params.type == MessageType.Info &&
                    occursin(JETLSCore.config_file_created_msg(config_event_path), r.params.message)
                end
                @test any(raw_res) do r
                    if r isa ShowMessageNotification && r.params.type == MessageType.Info
                        expected_changes = JETLSCore.changed_settings_message([
                            JETLSCore.ConfigChange("testrunner.julia_args", TESTRUNNER_DEFAULT, [TESTRUNNER_RECREATE])
                        ])
                        return occursin(expected_changes, r.params.message)
                    end
                    return false
                end
            end

            # nested config file change (should be ignored)
            nested_dir = joinpath(tmpdir, "nested")
            mkpath(nested_dir)
            nested_config = joinpath(nested_dir, JETLSCore.CONFIG_FILE)
            write(nested_config, "[testrunner]\njulia_args = [\"nested\"]\n")
            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(;
                            uri = filepath2uri(nested_config),
                            type = FileChangeType.Changed)]))
                writereadmsg(msg; read=0)
            end
            @test JETLSCore.get_config(manager, :testrunner, :julia_args) == [TESTRUNNER_RECREATE]

            # non-config file change (should be ignored)
            other_file = joinpath(tmpdir, "other.txt")
            touch(other_file)
            let msg = DidChangeWatchedFilesNotification(;
                    params = DidChangeWatchedFilesParams(;
                        changes = [FileEvent(; uri=filepath2uri(other_file), type=FileChangeType.Changed)]))
                writereadmsg(msg; read=0)
            end
            # no effect on config
            @test JETLSCore.get_config(manager, :testrunner, :julia_args) == [TESTRUNNER_RECREATE]
        end
    end
end

@testset "concretization pattern changes trigger reanalysis" begin
    mktempdir() do tmpdir
        script_path = joinpath(tmpdir, "script.jl")
        script_uri = filepath2uri(script_path)
        write(script_path, "x = 1\n")
        rootUri = filepath2uri(tmpdir)

        withserver(; rootUri, capabilities=CLIENT_CAPABILITIES) do (; writereadmsg, server)
            (; raw_res) = writereadmsg(
                make_DidOpenTextDocumentNotification(script_uri, "x = 1\n"))
            @test raw_res isa PublishDiagnosticsNotification

            manager = server.state.analysis_manager
            analysis_info = JETLSCore.get_analysis_info(manager, script_uri)
            @test analysis_info isa JETLSCore.AnalysisResult
            generation = JETLSCore.get_generation(manager, analysis_info.entry)

            config_path = joinpath(tmpdir, ".JETLSConfig.toml")
            write(config_path, """
                [[full_analysis.concretization_patterns]]
                pattern = "x = x_"
                """)
            notification = DidChangeWatchedFilesNotification(;
                params = DidChangeWatchedFilesParams(;
                    changes = [FileEvent(;
                        uri=filepath2uri(config_path), type=FileChangeType.Created)]))
            writereadmsg(notification; read=3)

            @test JETLSCore.get_generation(manager, analysis_info.entry) == generation + 1
        end
    end
end

@testset "config changes requeue initial analysis" begin
    mktempdir() do tmpdir
        script_path = joinpath(tmpdir, "script.jl")
        script_uri = filepath2uri(script_path)
        write(script_path, "x = 1\n")
        rootUri = filepath2uri(tmpdir)

        withserver(; rootUri, capabilities=CLIENT_CAPABILITIES) do (; server)
            JETLSCore.stop_analysis_worker(server)
            manager = server.state.analysis_manager
            entry = JETLSCore.ScriptAnalysisEntry(script_uri)
            JETLSCore.schedule_analysis!(server, script_uri, entry, #=invalidate=#false;
                debounce=0.0, notify_diagnostics=false)

            @test JETLSCore.get_analysis_info(manager, script_uri) === nothing
            generation = JETLSCore.get_generation(manager, entry)
            tracker = JETLSCore.ConfigChangeTracker()
            push!(tracker.changed_concretization_globs, JETLSCore.Glob.FilenameMatch("other.jl", "dp"))
            JETLSCore.request_reanalysis_for_tracked_entries!(server, tracker)
            @test JETLSCore.get_generation(manager, entry) == generation + 1
        end
    end
end

@testset "changes on disk trigger reanalysis" begin
    mktempdir() do tmpdir
        script_path = joinpath(tmpdir, "script.jl")
        utils_path = joinpath(tmpdir, "utils.jl")
        script_uri = filepath2uri(script_path)
        utils_uri = filepath2uri(utils_path)
        script_code = "include(\"utils.jl\")\n"
        write(script_path, script_code)
        write(utils_path, "utils() = 1\n")
        file_changed(uri::URI, type::FileChangeType.Ty) = DidChangeWatchedFilesNotification(;
            params = DidChangeWatchedFilesParams(; changes = [FileEvent(; uri, type)]))
        settings = Dict{String,Any}("full_analysis" => Dict{String,Any}("debounce" => 1.0))

        withserver(;
                rootUri = filepath2uri(tmpdir), capabilities = CLIENT_CAPABILITIES, settings
            ) do (; writemsg, writereadmsg, server)
            manager = server.state.analysis_manager
            writereadmsg(make_DidOpenTextDocumentNotification(script_uri, script_code); read=2)
            entry = JETLSCore.get_analysis_info(manager, script_uri).entry
            generation = JETLSCore.get_generation(manager, entry)

            # `utils.jl` is not open
            write(utils_path, "utils() = sin(\"julia\")\n")
            let (; raw_res) = writereadmsg(file_changed(utils_uri, FileChangeType.Changed); read=2)
                utils_res = only(filter(res -> res.params.uri == utils_uri, raw_res))
                @test any(diag -> diag.source == JETLSCore.DIAGNOSTIC_SOURCE_SAVE, utils_res.params.diagnostics)
            end

            # `script.jl` is saved in the editor, and the watcher is the first to notify it
            new_script_code = script_code * "script() = utils()\n"
            write(script_path, new_script_code)
            writemsg(file_changed(script_uri, FileChangeType.Changed))
            @test timedwait(10.0) do
                JETLSCore.get_generation(manager, entry) == generation + 2
            end == :ok
            writereadmsg(DidSaveTextDocumentNotification(;
                params = DidSaveTextDocumentParams(;
                    textDocument = TextDocumentIdentifier(; uri = script_uri),
                    text = new_script_code)); read=2)
            @test JETLSCore.get_generation(manager, entry) == generation + 3
            @test isempty(JETLSCore.load(manager.debounced))

            # the diagnostics of a unit are cleared after the deletion of its entry file
            writereadmsg(DidCloseTextDocumentNotification(;
                params = DidCloseTextDocumentParams(;
                    textDocument = TextDocumentIdentifier(; uri = script_uri))); read=2)
            rm(script_path)
            let (; raw_res) = writereadmsg(file_changed(script_uri, FileChangeType.Deleted); read=2)
                @test Set(res.params.uri for res in raw_res) == Set((script_uri, utils_uri))
                @test all(res -> isempty(res.params.diagnostics), raw_res)
            end
        end
    end
end

@testset "DidChangeWatchedFilesNotification without config file" begin
    mktempdir() do tmpdir
        rootUri = filepath2uri(tmpdir)

        withserver(; rootUri, capabilities=CLIENT_CAPABILITIES) do (; writereadmsg, server)
            manager = server.state.config_manager

            config_path = joinpath(tmpdir, ".JETLSConfig.toml")
            config_event_uri = filepath2uri(config_path)
            config_event_path = uri2filepath(config_event_uri)::String
            TESTRUNNER_RECREATE = "testrunner_recreate"
            write(config_path, """
                [testrunner]
                julia_args = [\"$TESTRUNNER_RECREATE\"]
                """)
            creation_notification = DidChangeWatchedFilesNotification(;
                params = DidChangeWatchedFilesParams(;
                    changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Created)]))
            (; raw_res) = writereadmsg(creation_notification; read=2)
            @test any(raw_res) do r
                r isa ShowMessageNotification &&
                r.params.type == MessageType.Info &&
                occursin(JETLSCore.config_file_created_msg(config_event_path), r.params.message)
            end
            @test any(raw_res) do r
                if r isa ShowMessageNotification && r.params.type == MessageType.Info
                    expected_changes = JETLSCore.changed_settings_message([
                        JETLSCore.ConfigChange("testrunner.julia_args", TESTRUNNER_DEFAULT, [TESTRUNNER_RECREATE])])
                    return occursin(expected_changes, r.params.message)
                end
                return false
            end
            @test JETLSCore.get_config(manager, :testrunner, :julia_args) == [TESTRUNNER_RECREATE]

            # New config file change also should be watched
            TESTRUNNER_V2 = "testrunner_v2"
            write(config_path, """
                [testrunner]
                julia_args = [\"$TESTRUNNER_V2\"]
                """)
            change_notification = DidChangeWatchedFilesNotification(;
                params = DidChangeWatchedFilesParams(;
                    changes = [FileEvent(; uri=config_event_uri, type=FileChangeType.Changed)]))
            (; raw_res) = writereadmsg(change_notification)
            @test raw_res isa ShowMessageNotification
            @test raw_res.params.type == MessageType.Info
            @test JETLSCore.get_config(manager, :testrunner, :julia_args) == [TESTRUNNER_V2]
        end
    end
end

@testset "a batch of `.jl` file changes requests a single refresh" begin
    mktempdir() do tmpdir
        paths = [joinpath(tmpdir, "file$i.jl") for i in 1:3]
        foreach(path -> write(path, "x = 1\n"), paths)
        capabilities = ClientCapabilities(;
            workspace = WorkspaceClientCapabilities(;
                didChangeWatchedFiles = DidChangeWatchedFilesClientCapabilities(;
                    dynamicRegistration = true),
                diagnostics = DiagnosticWorkspaceClientCapabilities(; refreshSupport = true)))
        withserver(; rootUri = filepath2uri(tmpdir), capabilities,
                pull_diagnostics = true) do (; writereadmsg)
            msg = DidChangeWatchedFilesNotification(;
                params = DidChangeWatchedFilesParams(;
                    changes = [FileEvent(; uri = filepath2uri(path), type = FileChangeType.Changed)
                        for path in paths]))
            (; raw_res) = writereadmsg(msg)
            @test raw_res isa WorkspaceDiagnosticRefreshRequest
        end
    end
end

end # module test_did_change_watched_files
