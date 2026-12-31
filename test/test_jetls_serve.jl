"""
Test file for exercising the `jetls` executable app with raw JSON communication.

This test calls the top-level app directly for help behavior. It also spawns
actual server processes using `julia -m JETLS` and communicates with them via
stdin/stdout using raw JSON-RPC messages, testing:

1. Server startup and basic lifecycle (initialize, shutdown, exit)
2. Process management and graceful termination

To run this test independently:
    julia --startup-file=no -e 'using Test; @testset "jetls serve" include("test/test_jetls_serve.jl")'
"""
module test_jetls_serve

using Test
using JETLS
using JETLSCore
using Sockets: Sockets

# Test configuration
const JULIA_CMD = normpath(Sys.BINDIR, "julia")
const JETLS_DIR = pkgdir(JETLS)

# The server communicates via stdin/stdout unless `stdio = false`, and its log is shown only
# when `f` throws or the server does not exit with `exitcode`, to keep passing runs quiet.
# Returns the log.
function withserverprocess(f, args::Cmd=``; stdio::Bool=true, exitcode::Int=0)
    mktemp() do log_path, log_io
        serve_cmd = `$JULIA_CMD --startup-file=no --project=$JETLS_DIR -m JETLS serve $args`
        cmd = pipeline(serve_cmd; stderr=log_io)
        proc = stdio ? open(cmd; write=true, read=true) : run(cmd; wait=false)
        completed = false
        try
            f(proc)
            completed = true
            return read(log_path, String)
        finally
            exited = process_exited(proc)
            if !exited
                @error "Server process did not exit gracefully, killing it"
                kill(proc)
            end
            if !(completed && exited && proc.exitcode == exitcode)
                @error "Server log" log = read(log_path, String)
            end
        end
    end
end

function with_timeout(f, timeout, sth)
    elapsed = 0.0
    while true
        elapsed > timeout && error("Timeout waiting for " * sth)
        res = f(elapsed)
        if res !== nothing
            @debug "Waited $sth" elapsed
            return res
        end
        sleep(1.0)
        elapsed += 1.0
    end
end

# Kills `proc` after `timeout` seconds so that `f`, which reads its output, doesn't block forever
function with_kill_timer(f, proc::Base.Process, timeout::Int)
    timer = Timer(_ -> kill(proc, Base.SIGKILL), timeout)
    try
        return f()
    finally
        close(timer)
    end
end

function write_lsp_message(io, message)
    response_utf8 = transcode(UInt8, message)
    var"Content-Length" = length(response_utf8)
    write(io, "Content-Length: $(var"Content-Length")\r\n\r\n")
    write(io, message)
    flush(io)
    return nothing
end

function read_lsp_message(io)
    # Read headers with timeout
    header_regex = r"Content-Length: (\d+)"
    var"Content-Length" = let
        line = readuntil(io, "\r\n\r\n") # XXX may block
        m = match(header_regex, line)
        if isnothing(m) || length(m.captures) ≠ 1
            error("Failed to parse `Content-Length` header")
        end
        other = replace(line, header_regex=>"")
        @test isempty(other) # nothing but LSP messages gets into the channel
        parse(Int, something(only(m.captures)))
    end
    return String(read(io, var"Content-Length"))
end

read_lsp_response(io, id::Int) = read_lsp_message_with(io, "\"id\":$id")

function read_lsp_message_with(io, marker::String)
    preceding_messages = String[]
    while true
        message = read_lsp_message(io)
        if occursin(marker, message)
            return (; response=message, preceding_messages)
        end
        push!(preceding_messages, message)
    end
end

const DEFAULT_TIMEOUT = 10
const STARTUP_TIMEOUT = 60
const ANALYSIS_TIMEOUT = 120

function run_jetls_app(args::Vector{String})
    return mktemp() do stdout_path, stdout_io
        exitcode = redirect_stdout(stdout_io) do
            Int(JETLS.main(args))
        end
        flush(stdout_io)
        return (; exitcode, stdout=read(stdout_path, String))
    end
end

@testset "jetls without subcommand shows help" begin
    for args in (String[], ["--stdio"], ["--socket=8080"])
        let result = run_jetls_app(args)
            @test result.exitcode == 0
            @test occursin("Usage: jetls <COMMAND>", result.stdout)
            @test occursin("jetls serve", result.stdout)
        end
    end
end

# test a very simple, normal server lifecycle
withserverprocess() do proc; mktempdir() do root_dir
    # Send initialization request
    initialize_msg = """{
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "processId": $(getpid()),
            "capabilities": {},
            "workspaceFolders": [{
                "uri": "$(JETLSCore.LSP.URIs2.filepath2uri(root_dir))",
                "name": "test-workspace"
            }]
        }
    }"""
    write_lsp_message(proc, initialize_msg)
    initialization = read_lsp_response(proc, 1)
    @test isempty(initialization.preceding_messages)
    initialization_response = initialization.response
    @test occursin("\"id\":1", initialization_response)
    @test occursin("\"result\"", initialization_response)
    # @info "Server responded to initialize request successfully"

    # Send shutdown request
    shutdown_msg = """{
        "jsonrpc": "2.0",
        "id": 2,
        "method": "shutdown",
        "params": null
    }"""
    write_lsp_message(proc, shutdown_msg)
    shutdown = read_lsp_response(proc, 2)
    @test isempty(shutdown.preceding_messages)
    shutdown_response = shutdown.response
    @test occursin("\"id\":2", shutdown_response)
    @test occursin("\"result\":null", shutdown_response)
    # @info "Server responded to shutdown request"

    # Send exit notification
    exit_msg = """{
        "jsonrpc": "2.0",
        "method": "exit",
        "params": null
    }"""
    write_lsp_message(proc, exit_msg)

    @test with_timeout(#=timeout=#DEFAULT_TIMEOUT, "server process to shutdown") do _
        process_running(proc) && return nothing
        return true
    end
    @test process_exited(proc) && proc.exitcode == 0
end; end

# test a very simple, abnormal server lifecycle
withserverprocess(; exitcode=1) do proc; mktempdir() do root_dir
    # Send initialization request
    initialize_msg = """{
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "processId": $(getpid()),
            "capabilities": {},
            "workspaceFolders": [{
                "uri": "$(JETLSCore.LSP.URIs2.filepath2uri(root_dir))",
                "name": "test-workspace"
            }]
        }
    }"""
    write_lsp_message(proc, initialize_msg)
    initialization = read_lsp_response(proc, 1)
    @test isempty(initialization.preceding_messages)
    initialization_response = initialization.response
    @test occursin("\"id\":1", initialization_response)
    @test occursin("\"result\"", initialization_response)
    # @info "Server responded to initialize request successfully"

    # Send exit notification, before requesting shutdown request (invalid)
    exit_msg = """{
        "jsonrpc": "2.0",
        "method": "exit",
        "params": null
    }"""
    write_lsp_message(proc, exit_msg)

    @test with_timeout(#=timeout=#DEFAULT_TIMEOUT, "server process to shutdown") do _
        process_running(proc) && return nothing
        return true
    end
    @test process_exited(proc) && proc.exitcode == 1
end; end

# Has the server analyze a script that uses a package, which writes to `stdout` in several ways
# and reads from `stdin` when it is loaded, and then shuts the server down.
function analyze_package_using_stdio(io::IO, proc::Base.Process, root_dir::String)
    mkdir(joinpath(root_dir, "src"))
    write(joinpath(root_dir, ".JETLSConfig.toml"), """
        [full_analysis]
        auto_instantiate = "never"
        """)
    write(joinpath(root_dir, "Project.toml"), """
        name = "UsesStdio"
        uuid = "3a3f2b0e-6c0b-4c39-9d0c-2f1f0f6f7a51"
        version = "0.1.0"
        """)
    write(joinpath(root_dir, "src", "UsesStdio.jl"), """
        module UsesStdio
        function __init__()
            println("HELLO from Julia")
            display("HELLO from display")
            run(Sys.iswindows() ? `cmd /c echo HELLO from a child process` :
                `echo HELLO from a child process`)
            ccall(:puts, Cint, (Cstring,), "HELLO from C")
            Libc.flush_cstdio()
            atexit(() -> println("HELLO from atexit"))
            println("stdin: ", repr(readline()), " ", ccall(:getchar, Cint, ()))
        end
        greet(x::Int) = x
        end
        """)
    script_path = joinpath(root_dir, "script.jl")
    script = "using UsesStdio\\nmain() = UsesStdio.greet(:x)\\n"
    write(script_path, unescape_string(script))

    initialize_msg = """{
        "jsonrpc": "2.0",
        "id": 1,
        "method": "initialize",
        "params": {
            "processId": $(getpid()),
            "capabilities": {},
            "workspaceFolders": [{
                "uri": "$(JETLSCore.LSP.URIs2.filepath2uri(root_dir))",
                "name": "test-workspace"
            }]
        }
    }"""
    write_lsp_message(io, initialize_msg)
    read_lsp_response(io, 1)

    initialized_msg = """{
        "jsonrpc": "2.0",
        "method": "initialized",
        "params": {}
    }"""
    write_lsp_message(io, initialized_msg)

    didopen_msg = """{
        "jsonrpc": "2.0",
        "method": "textDocument/didOpen",
        "params": {
            "textDocument": {
                "uri": "$(JETLSCore.LSP.URIs2.filepath2uri(script_path))",
                "languageId": "julia",
                "version": 1,
                "text": "$script"
            }
        }
    }"""
    write_lsp_message(io, didopen_msg)
    # Reported only once the server has loaded `UsesStdio`, i.e. has run its `__init__`
    with_kill_timer(proc, ANALYSIS_TIMEOUT) do
        read_lsp_message_with(io, "call/no-method")
    end

    shutdown_msg = """{
        "jsonrpc": "2.0",
        "id": 2,
        "method": "shutdown",
        "params": null
    }"""
    write_lsp_message(io, shutdown_msg)
    shutdown = read_lsp_response(io, 2)
    @test occursin("\"result\":null", shutdown.response)

    exit_msg = """{
        "jsonrpc": "2.0",
        "method": "exit",
        "params": null
    }"""
    write_lsp_message(io, exit_msg)

    @test with_timeout(#=timeout=#DEFAULT_TIMEOUT, "server process to shutdown") do _
        process_running(proc) && return nothing
        return true
    end
    @test process_exited(proc) && proc.exitcode == 0
    return nothing
end

const STDOUT_SOURCES = ("Julia", "display", "a child process", "C", "atexit")

@testset "analyzed code stays away from the stdio channel" begin
    log = withserverprocess() do proc; mktempdir() do root_dir
        analyze_package_using_stdio(proc, proc, root_dir)
        @test isempty(read(proc, String))
    end; end
    for source in STDOUT_SOURCES
        @test occursin("HELLO from $source", log)
    end
    @test occursin("stdin: \"\" -1", log)
end

@testset "analyzed code doesn't wait for input with other channels" begin
    withserverprocess(`--socket=0`) do proc; mktempdir() do root_dir
        write(proc, "typed\n")
        close(proc.in)
        marker = with_kill_timer(() -> readuntil(proc, "</JETLS-PORT>"), proc, STARTUP_TIMEOUT)
        port = parse(Int, chopprefix(marker, "<JETLS-PORT>"))
        conn = Sockets.connect(port)
        try
            analyze_package_using_stdio(conn, proc, root_dir)
        finally
            close(conn)
        end
        output = read(proc, String)
        for source in STDOUT_SOURCES
            @test occursin("HELLO from $source", output)
        end
        @test occursin("stdin: \"\" -1", output)
    end; end
end

# test a normal server lifecycle over the pipe transport, exercising both
# `--pipe-connect` and its `--pipe` alias, the flag convention that stock
# LSP clients (e.g. vscode-languageclient) use
for pipe_flag in ("--pipe-connect", "--pipe")
    mktempdir() do pipe_dir; mktempdir() do root_dir
        pipe_name = "jetls-test-$(getpid())-$(lstrip(pipe_flag, '-'))"
        pipe_path = @static Sys.iswindows() ?
            "\\\\.\\pipe\\$pipe_name" : joinpath(pipe_dir, "$pipe_name.sock")
        server_socket = Sockets.listen(pipe_path)
        try
            withserverprocess(`$pipe_flag=$pipe_path`; stdio=false) do proc
                conn = nothing
                try
                    accept_task = @async Sockets.accept(server_socket)
                    conn = with_timeout(#=timeout=#STARTUP_TIMEOUT, "pipe connection") do _
                        process_exited(proc) &&
                            error("Server exited (code $(proc.exitcode)) before connecting")
                        istaskdone(accept_task) || return nothing
                        return fetch(accept_task)
                    end

                    initialize_msg = """{
                        "jsonrpc": "2.0",
                        "id": 1,
                        "method": "initialize",
                        "params": {
                            "processId": $(getpid()),
                            "capabilities": {},
                            "workspaceFolders": [{
                                "uri": "$(JETLSCore.LSP.URIs2.filepath2uri(root_dir))",
                                "name": "test-workspace"
                            }]
                        }
                    }"""
                    write_lsp_message(conn, initialize_msg)
                    initialization = read_lsp_response(conn, 1)
                    @test occursin("\"id\":1", initialization.response)
                    @test occursin("\"result\"", initialization.response)

                    shutdown_msg = """{
                        "jsonrpc": "2.0",
                        "id": 2,
                        "method": "shutdown",
                        "params": null
                    }"""
                    write_lsp_message(conn, shutdown_msg)
                    shutdown = read_lsp_response(conn, 2)
                    @test occursin("\"result\":null", shutdown.response)

                    exit_msg = """{
                        "jsonrpc": "2.0",
                        "method": "exit",
                        "params": null
                    }"""
                    write_lsp_message(conn, exit_msg)

                    @test with_timeout(#=timeout=#DEFAULT_TIMEOUT, "server shutdown") do _
                        process_running(proc) && return nothing
                        return true
                    end
                    @test process_exited(proc) && proc.exitcode == 0
                finally
                    isnothing(conn) || close(conn)
                end
            end
        finally
            close(server_socket)
        end
    end; end
end

end # module test_jetls_serve
