module test_registration

include("setup.jl")

using JETLSCore: JETLSCore
using JETLSCore: Registered, Registration, Unregistration, register, unregister
using JETLSCore.AtomicContainers: load

let capabilities = ClientCapabilities(;
        textDocument = TextDocumentClientCapabilities(;
            completion = CompletionClientCapabilities(;
                dynamicRegistration = true)))
    withserver(; capabilities) do (; server, readmsg)
        state = server.state
        reg = Registered(JETLSCore.COMPLETION_REGISTRATION_ID, JETLSCore.COMPLETION_REGISTRATION_METHOD)

        # test the completion is registered dynamically at the initialization
        @test reg in load(state.currently_registered)

        # test dynamic unregistration
        unregister(server, Unregistration(;
            id = JETLSCore.COMPLETION_REGISTRATION_ID,
            method = JETLSCore.COMPLETION_REGISTRATION_METHOD))
        (; raw_msg) = readmsg()
        @test raw_msg isa UnregisterCapabilityRequest
        @test reg ∉ load(state.currently_registered)

        # test dynamic re-registration
        register(server, JETLSCore.completion_registration())
        (; raw_msg) = readmsg()
        @test raw_msg isa RegisterCapabilityRequest
        @test reg in load(state.currently_registered)
    end
end

@testset "static registration for Neovim" begin
    capabilities = ClientCapabilities(;
        workspace = WorkspaceClientCapabilities(;
            didChangeConfiguration = DidChangeConfigurationClientCapabilities(;
                dynamicRegistration = true)),
        textDocument = TextDocumentClientCapabilities(;
            hover = HoverClientCapabilities(;
                dynamicRegistration = true),
            formatting = DocumentFormattingClientCapabilities(;
                dynamicRegistration = true),
            inlayHint = InlayHintClientCapabilities(;
                dynamicRegistration = true)))
    features = ("textDocument/hover", "textDocument/formatting", "textDocument/inlayHint")

    withserver(; capabilities, clientInfo = ClientInfo(; name = "Neovim")) do (;
            initialize_response,
            register_capability_request
        )
        server_capabilities = initialize_response.result.capabilities
        @test server_capabilities.hoverProvider isa HoverOptions
        @test server_capabilities.documentFormattingProvider isa DocumentFormattingOptions
        @test server_capabilities.inlayHintProvider isa InlayHintOptions
        methods = [reg.method for reg in register_capability_request.params.registrations]
        @test isdisjoint(features, methods)
        @test "workspace/didChangeConfiguration" in methods
    end

    withserver(; capabilities, clientInfo = ClientInfo(; name = "Visual Studio Code")) do (;
            initialize_response,
            register_capability_request
        )
        server_capabilities = initialize_response.result.capabilities
        @test isnothing(server_capabilities.hoverProvider)
        @test isnothing(server_capabilities.documentFormattingProvider)
        @test isnothing(server_capabilities.inlayHintProvider)
        methods = [reg.method for reg in register_capability_request.params.registrations]
        @test features ⊆ methods
    end
end

end # module test_registration
