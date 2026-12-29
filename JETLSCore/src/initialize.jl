function supports_dynamic_registration(server::Server, paths::Symbol...)
    # Neovim fires `LspAttach` before it handles `client/registerCapability`, so the
    # `supports_method` checks that users write there miss dynamically registered features
    # (neovim/neovim#24229).
    getobjpath(server.state, :init_params, :clientInfo, :name) == "Neovim" && return false
    return supports(server, paths..., :dynamicRegistration)
end

"""
Receives `msg::InitializeRequest` and sets up the `server.state` based on `msg.params`.
As a response to this `msg`, it returns an `InitializeResponse` and performs registration of
server capabilities and server information that should occur during initialization.

For server capabilities, it's preferable to register those that support dynamic/static
registration in the `handle_InitializedNotification` handler using `RegisterCapabilityRequest`.
When the client does not support dynamic registration, or is better served by static
registration (see `supports_dynamic_registration`), the corresponding static capability
is returned from this handler instead.
"""
function handle_InitializeRequest(
        server::Server, msg::InitializeRequest;
        client_process_id::Union{Int,Nothing} = nothing,
        transport::String = "stdio"
    )
    state = server.state
    init_params = state.init_params = msg.params

    workspaceFolders = init_params.workspaceFolders
    if workspaceFolders !== nothing
        state.workspaceFolders = URI[uri for (; uri) in workspaceFolders]
    else
        rootUri = init_params.rootUri
        state.workspaceFolders = URI[]
        if rootUri !== nothing
            push!(state.workspaceFolders, rootUri)
        end
    end
    if isempty(state.workspaceFolders)
        @static if !JETLS_TEST_MODE
            @warn "No workspace folder in InitializeRequest - " *
                "some functionality will be limited"
        end
        show_warning_message(server,
            """
            JETLS started without a workspace folder.
            Workspace analysis and folder-local configuration are unavailable.
            Open a folder to enable full functionality.
            """)
    end

    # Update root information
    if isempty(state.workspaceFolders)
        # leave Refs undefined
    elseif length(state.workspaceFolders) == 1
        root_uri = only(state.workspaceFolders)
        root_path = uri2filepath(root_uri)
        if root_path !== nothing
            # Some clients (for example, Zed) send an opened standalone script path as
            # `workspaceFolders`, so normalize it to a folder here.
            isfile(root_path) && (root_path = dirname(root_path))
            state.root_path = root_path
            env_path = find_env_path(root_path)
            if env_path !== nothing
                state.root_env_path = env_path
            end
        else
            @static if !JETLS_TEST_MODE
                @warn "Root URI scheme not supported for workspace analysis" root_uri
            end
            show_warning_message(server,
                """
                JETLS cannot perform workspace analysis for the root URI scheme `$(root_uri.scheme):`.
                Some language features will be limited.
                """)
        end
    else
        @static if !JETLS_TEST_MODE
            @warn "Multiple workspaceFolders are not supported - " *
                "using limited functionality" state.workspaceFolders
        end
        show_warning_message(server,
            """
            JETLS does not support multiple workspace folders in a single server.
            Workspace analysis and folder-local configuration are unavailable.
            Configure your editor to start one JETLS server per workspace folder.
            """)
        # leave Refs undefined
    end

    @static if !JETLS_TEST_MODE
        client_pid = something(init_params.processId, client_process_id, Some(nothing))
        version = JETLS_VERSION[]
        if version == "dev"
            version *= " ($(pkgdir(JETLS_MODULE[])))"
        end
        workspace = isdefined(state, :root_path) ? state.root_path :
            isempty(state.workspaceFolders) ? "(no workspace)" : "(multi-root)"
        title = "jetls serve --$transport" *
                (client_pid !== nothing ? " --clientProcessId=$client_pid" : "") *
                " [version: $version, workspace: $workspace]"
        @ccall uv_set_process_title(title::Cstring)::Cint
    end

    # NOTE: Static server settings that require a server restart to take effect should be
    # accessed during server initialization via `state.init_params.initializationOptions`.
    # These settings differ from dynamic configuration options managed by `ConfigManager`
    # that can be changed at throughout server lifecycle.
    # Priority: file config > client config > default
    state.init_options = parse_init_options(server, init_params.initializationOptions)
    if isdefined(state, :root_path)
        config_path = joinpath(state.root_path, ".JETLSConfig.toml")
        load_file_init_options!(server, config_path)
    end

    start_signature_analysis_workers!(server)
    start_analysis_worker!(server)
    start_workspace_diagnostics_worker!(server)

    if supports_dynamic_registration(server, :textDocument, :completion)
        completionProvider = nothing # will be registered dynamically
    else
        completionProvider = completion_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/completion' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :signatureHelp)
        signatureHelpProvider = nothing # will be registered dynamically
    else
        signatureHelpProvider = signature_help_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/signatureHelp' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :declaration)
        declarationProvider = nothing # will be registered dynamically
    else
        declarationProvider = declaration_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/declaration' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :definition)
        definitionProvider = nothing # will be registered dynamically
    else
        definitionProvider = definition_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/definition' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :typeDefinition)
        typeDefinitionProvider = nothing # will be registered dynamically
    else
        typeDefinitionProvider = type_definition_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/typeDefinition' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :documentHighlight)
        documentHighlightProvider = nothing # will be registered dynamically
    else
        documentHighlightProvider = document_highlight_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/documentHighlight' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :documentSymbol)
        documentSymbolProvider = nothing # will be registered dynamically
    else
        documentSymbolProvider = document_symbol_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/documentSymbol' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :references)
        referencesProvider = nothing # will be registered dynamically
    else
        referencesProvider = references_options(server)
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/references' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :hover)
        hoverProvider = nothing # will be registered dynamically
    else
        hoverProvider = hover_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/hover' with `InitializeResponse`"
    end

    if !pull_diagnostics_enabled(server)
        diagnosticProvider = nothing
    elseif supports_dynamic_registration(server, :textDocument, :diagnostic)
        diagnosticProvider = nothing # will be registered dynamically
    else
        diagnosticProvider = diagnostic_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/diagnostic' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :codeLens)
        codeLensProvider = nothing # will be registered dynamically
    else
        codeLensProvider = code_lens_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/codeLens' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :documentLink)
        documentLinkProvider = nothing # will be registered dynamically
    else
        documentLinkProvider = document_link_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/documentLink' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :codeAction)
        codeActionProvider = nothing # will be registered dynamically
    else
        codeActionProvider = code_action_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/codeAction' with `InitializeResponse`"
    end

    # No support for dynamic registration
    executeCommandProvider = execute_command_options()
    @static JETLS_DEV_MODE && @info "Registering 'workspace/executeCommand' with `InitializeResponse`"

    if supports_dynamic_registration(server, :textDocument, :formatting)
        documentFormattingProvider = nothing # will be registered dynamically
    else
        documentFormattingProvider = formatting_options(server)
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/formatting' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :rangeFormatting)
        documentRangeFormattingProvider = nothing # will be registered dynamically
    else
        documentRangeFormattingProvider = range_formatting_options(server)
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/rangeFormatting' with `InitializeResponse`"
    end

    # if getcapability(server,
    #     :textDocument, :inlayHint, :dynamicRegistration) isa Bool
    #     inlayHintProvider = nothing # will be registered dynamically (static registration not supported)
    # NOTE Although `InlayHintRegistrationOptions` extends `StaticRegistrationOptions`
    # and ideally we would want to perform static registration, it seems that some
    # clients do not support static registration during `InitializedNotification` properly,
    # so we are forced to register here instead
    if supports_dynamic_registration(server, :textDocument, :inlayHint)
        inlayHintProvider = nothing # will be registered dynamically
    else
        inlayHintProvider = inlay_hint_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/inlayHint' with `InitializeResponse`"
    end

    # JETLS only emits identifier-level semantic tokens (parameter / typeParameter /
    # variable / unspecified), leaving keywords / operators / literals / comments /
    # macros to the client's syntactic highlighter. This only makes sense when the
    # client merges semantic tokens on top of its syntactic highlighting (i.e.
    # `augmentsSyntaxTokens = true`). For clients without that guarantee, we skip
    # registration entirely so that they fall back to syntactic highlighting alone.
    if !supports(server, :textDocument, :semanticTokens, :augmentsSyntaxTokens)
        semanticTokensProvider = nothing
    elseif supports_dynamic_registration(server, :textDocument, :semanticTokens)
        semanticTokensProvider = nothing # will be registered dynamically
    else
        semanticTokensProvider = semantic_tokens_options()
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/semanticTokens' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :textDocument, :rename)
        renameProvider = nothing # will be registered dynamically
    else
        renameProvider = rename_options(server)
        @static JETLS_DEV_MODE && @info "Registering 'textDocument/rename' with `InitializeResponse`"
    end

    if supports_dynamic_registration(server, :workspace, :symbol)
        workspaceSymbolProvider = nothing # will be registered dynamically
    else
        workspaceSymbolProvider = workspace_symbol_options(server)
        @static JETLS_DEV_MODE && @info "Registering 'workspace/symbol' with `InitializeResponse`"
    end

    if !supports_text_document_content(server)
        textDocumentContent = nothing
    elseif supports(server, :workspace, :textDocumentContent, :dynamicRegistration)
        textDocumentContent = nothing # will be registered dynamically
    else
        textDocumentContent = text_document_content_options()
        @static JETLS_DEV_MODE && @info "Registering 'workspace/textDocumentContent' with `InitializeResponse`"
    end
    workspace = textDocumentContent === nothing ? nothing : WorkspaceOptions(; textDocumentContent)

    positionEncodings = getcapability(state, :general, :positionEncodings)
    if isnothing(positionEncodings) || isempty(positionEncodings)
        positionEncoding = PositionEncodingKind.UTF16
    elseif PositionEncodingKind.UTF8 in positionEncodings
        positionEncoding = PositionEncodingKind.UTF8
    else
        positionEncoding = first(positionEncodings)
    end
    state.encoding = positionEncoding

    if supports(server, :textDocument, :synchronization, :dynamicRegistration)
        textDocumentSync = nothing
    else
        textDocumentSync = text_document_sync_options(server)
    end

    if supports(server, :notebookDocument, :synchronization, :dynamicRegistration)
        notebookDocumentSync = nothing
    else
        notebookDocumentSync = notebook_document_sync_options()
    end

    result = InitializeResult(;
        capabilities = ServerCapabilities(;
            positionEncoding,
            textDocumentSync,
            notebookDocumentSync,
            completionProvider,
            signatureHelpProvider,
            declarationProvider,
            definitionProvider,
            typeDefinitionProvider,
            referencesProvider,
            documentHighlightProvider,
            documentSymbolProvider,
            hoverProvider,
            diagnosticProvider,
            codeActionProvider,
            codeLensProvider,
            documentLinkProvider,
            documentFormattingProvider,
            documentRangeFormattingProvider,
            executeCommandProvider,
            inlayHintProvider,
            semanticTokensProvider,
            renameProvider,
            workspaceSymbolProvider,
            workspace,
        ),
        serverInfo = ServerInfo(;
            name = "JETLS",
            version = JETLS_VERSION[]))

    processId = init_params.processId
    if !isnothing(processId)
        process_id = processId # avoid captured box
        if client_process_id !== nothing
            if client_process_id != process_id
                @warn "Different client process IDs given" client_process_id process_id
            else
                @goto skip_monitoring
            end
        end
        @static JETLS_DEV_MODE && @info "Monitoring parent process ID" process_id
        Threads.@spawn while true
            # To handle cases where the client crashes and cannot execute the normal
            # server shutdown process, check every 60 seconds whether the `processId`
            # is alive, and if not, put a special message token `SelfShutdownNotification`
            # into the `endpoint` queue. See `runserver(server::Server)`.
            sleep(60)
            isopen(server.endpoint) || break
            if !iszero(@ccall uv_kill(process_id::Cint, 0::Cint)::Cint)
                put!(server.endpoint.in_msg_queue, self_shutdown_token)
                break
            end
        end
    elseif client_process_id === nothing
        @warn "No client process ID provided, zombie processes may occur if the client terminates abnormally"
    else
        # Monitoring for this client process is already being performed within `runserver`, so it can be skipped
        @label skip_monitoring
    end

    return send(server, InitializeResponse(; id = msg.id, result))
end

"""
Handler that performs the necessary actions when receiving an `InitializedNotification`.
Primarily, it registers LSP features that support dynamic/static registration and
should be enabled by default.
"""
function handle_InitializedNotification(server::Server)
    state = server.state

    isdefined(state, :init_params) || error("Initialization process not completed") # to exit the server loop

    # Load configurations: This needs to be done after the `InitializedNotification` is sent from the client
    # - Load .JETLSConfig.toml configuration
    loaded_config = nothing
    if !isdefined(state, :root_path)
        @static JETLS_DEV_MODE && @info "`server.state.root_path` is not defined, skip config registration at startup."
    else
        config_path = joinpath(state.root_path, ".JETLSConfig.toml")
        if isfile(config_path)
            # Null callback: Don't notify even if values different from defaults are loaded initially
            loaded_config = config_path => load_file_config!(Returns(nothing), server, config_path)
        end
    end
    # - Load LSP configuration
    load_lsp_config!(server, nothing, "[LSP] initialize"; on_init=true)

    registrations = Registration[]

    if supports(server, :textDocument, :synchronization, :dynamicRegistration)
        append!(registrations, text_document_sync_registrations(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering text document synchronization"
    end

    if supports(server, :notebookDocument, :synchronization, :dynamicRegistration)
        push!(registrations, notebook_document_sync_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering notebook synchronization"
    end

    if supports_dynamic_registration(server, :textDocument, :completion)
        push!(registrations, completion_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/completion' upon `InitializedNotification`"
    else
        # NOTE If completion's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `CompletionRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :signatureHelp)
        push!(registrations, signature_help_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/signatureHelp' upon `InitializedNotification`"
    else
        # NOTE If completion's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `SignatureHelpRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :declaration)
        push!(registrations, declaration_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/declaration' upon `InitializedNotification`"
    end

    if supports_dynamic_registration(server, :textDocument, :definition)
        push!(registrations, definition_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/definition' upon `InitializedNotification`"
    else
        # NOTE If definition's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `DefinitionRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :typeDefinition)
        push!(registrations, type_definition_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/typeDefinition' upon `InitializedNotification`"
    end

    if supports_dynamic_registration(server, :textDocument, :documentHighlight)
        push!(registrations, document_highlight_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/documentHighlight' upon `InitializedNotification`"
    else
        # NOTE If documentHighlight's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`.
    end

    if supports_dynamic_registration(server, :textDocument, :documentSymbol)
        push!(registrations, document_symbol_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/documentSymbol' upon `InitializedNotification`"
    else
        # NOTE If documentSymbol's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`.
    end

    if supports_dynamic_registration(server, :textDocument, :references)
        push!(registrations, references_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/references' upon `InitializedNotification`"
    else
        # NOTE If references's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`.
    end

    if supports_dynamic_registration(server, :textDocument, :hover)
        push!(registrations, hover_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/hover' upon `InitializedNotification`"
    else
        # NOTE If hover's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `HoverRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if (pull_diagnostics_enabled(server) &&
        supports_dynamic_registration(server, :textDocument, :diagnostic))
        push!(registrations, diagnostic_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/diagnostic' upon `InitializedNotification`"
    end

    if supports_dynamic_registration(server, :textDocument, :codeLens)
        push!(registrations, code_lens_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/codeLens' upon `InitializedNotification`"
    else
        # NOTE If codeLens's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `CodeLensRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :documentLink)
        push!(registrations, document_link_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/documentLink' upon `InitializedNotification`"
    else
        # NOTE If documentLink's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `DocumentLinkRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :codeAction)
        push!(registrations, code_action_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/codeAction' upon `InitializedNotification`"
    else
        # NOTE If codeAction's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `CodeActionRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :formatting)
        push!(registrations, formatting_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/formatting' upon `InitializedNotification`"
    else
        # NOTE If formatting's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `DocumentFormattingRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :rangeFormatting)
        push!(registrations, range_formatting_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/rangeFormatting' upon `InitializedNotification`"
    else
        # NOTE If rangeFormatting's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`,
        # since `DocumentRangeFormattingRegistrationOptions` does not extend `StaticRegistrationOptions`.
    end

    if supports_dynamic_registration(server, :textDocument, :rename)
        push!(registrations, rename_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/rename' upon `InitializedNotification`"
    else
        # NOTE If rename's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`.
    end

    # See the matching capability check in `handle_InitializeRequest` for why we
    # only register semantic tokens when `augmentsSyntaxTokens = true`.
    if (supports(server, :textDocument, :semanticTokens, :augmentsSyntaxTokens) &&
        supports_dynamic_registration(server, :textDocument, :semanticTokens))
        push!(registrations, semantic_tokens_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/semanticTokens' upon `InitializedNotification`"
    else
        # NOTE If semanticTokens's `dynamicRegistration` is not supported,
        # it needs to be registered along with initialization in the `InitializeResponse`.
    end

    if supports_dynamic_registration(server, :textDocument, :inlayHint)
        push!(registrations, inlay_hint_registration(#=static=#false))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'textDocument/inlayHint' upon `InitializedNotification`"
    # elseif getcapability(server,
    #     :textDocument, :inlayHint, :dynamicRegistration) === false
    #     # `InlayHintRegistrationOptions` extends `StaticRegistrationOptions`,
    #     # prefer it over the registration with `InitializeResponse` if the client supports it
    #     push!(registrations, inlay_hint_registration(#=static=#true))
    #     @static if JETLS_DEV_MODE
    #         @info "Statically registering 'textDocument/inlayHint' upon `InitializedNotification`"
    #     end
    end

    if supports_dynamic_registration(server, :workspace, :symbol)
        push!(registrations, workspace_symbol_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'workspace/symbol' upon `InitializedNotification`"
    end

    if supports(server, :workspace, :textDocumentContent, :dynamicRegistration)
        push!(registrations, text_document_content_registration())
        @static JETLS_DEV_MODE && @info "Dynamically registering 'workspace/textDocumentContent' upon `InitializedNotification`"
    end

    if supports(server, :workspace, :didChangeWatchedFiles, :dynamicRegistration)
        registration = did_change_watched_files_registration(server)
        if registration !== nothing
            push!(registrations, registration)
            @static JETLS_DEV_MODE && @info "Dynamically registering 'workspace/didChangeWatchedFiles' upon `InitializedNotification`"
        end
    else
        # NOTE `workspace/didChangeWatchedFiles` is not supported for static registration
        # so it must be registered dynamically
    end

    if supports(server, :workspace, :didChangeConfiguration, :dynamicRegistration)
        push!(registrations, did_change_configuration_registration(server))
        @static JETLS_DEV_MODE && @info "Dynamically registering 'workspace/didChangeConfiguration' upon `InitializedNotification`"
    end

    register(server, registrations)

    if loaded_config !== nothing
        config_path, deprecation_warnings = loaded_config
        report_deprecated_configs(server, config_path, deprecation_warnings)
        update_config_diagnostics!(server, filepath2uri(config_path))
    end

    @static JETLS_DEV_MODE && show_initialization_info(server, "Initialized JETLS with the following setup:")
end

function show_initialization_info(server::Server, msg::AbstractString)
    state = server.state
    (; init_options, workspaceFolders) = state
    root_path = isdefined(state, :root_path) ? state.root_path : nothing
    root_env_path = isdefined(state, :root_env_path) ? state.root_env_path : nothing
    Base.CoreLogging.with_logger(Base.CoreLogging.ConsoleLogger(stderr; show_limited=false)) do
        @info msg Sys.BINDIR pkgdir(JETLS_MODULE[]) Threads.nthreads() JETLS_VERSION=JETLS_VERSION[] JETLS_DEV_MODE JETLS_TEST_MODE init_options workspaceFolders root_path root_env_path
    end
end
