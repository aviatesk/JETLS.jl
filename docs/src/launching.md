# [Launching JETLS](@id launching)

This guide explains how to launch the JETLS language server using
`jetls serve` and describes the available communication channels.
See [The `jetls` executable](@ref cli) for the other commands and the Julia
runtime flags shared by all of them.

## [Command reference](@id launching/reference)

> `jetls serve --help`
```@eval
using JETLS
using Markdown
Markdown.parse('`'^3 * '\n' * JETLS.serve_help_message * '\n' * '`'^3)
```

## Communication channels

`jetls serve` supports multiple communication channels between the client and
server. Choose based on your environment and requirements:

### `pipe-connect` / `pipe-listen` (Unix domain socket / named pipe)

- **Advantages**: Complete isolation from `stdin`/`stdout`, preventing protocol
  corruption; fastest for local communication
- **Best for**: Local development, Remote SSH, WSL
- **Limitations**: Not suitable for cross-container communication
- **Note**: Client is responsible for socket file cleanup in both modes

`jetls serve` provides two pipe modes:

#### `pipe-connect`

Server connects to a client-created socket. This is the mode used by the
`jetls-client` VSCode extension and is generally easier to implement:

- Client creates and listens on the socket first
- Client spawns the server process
- Server immediately connects to the client's socket
- **No stdout monitoring required** - simpler client implementation

Example:
```bash
jetls serve --pipe-connect=/tmp/jetls.sock
```

`--pipe=<path>` is accepted as an alias for `--pipe-connect=<path>`. This
matches the flag convention stock LSP clients use for their pipe transport
(e.g. `vscode-languageclient` spawns the server with `--pipe=<name>`).

#### `pipe-listen`

Server creates and listens on a socket, then waits for the client to connect.
This is the traditional LSP server mode:

- Client spawns the server process
- Server creates socket and prints `<JETLS-PIPE-READY>/tmp/jetls.sock</JETLS-PIPE-READY>` to stdout
- **Client must monitor stdout** for the readiness notification
- Client connects to the socket after receiving notification

Example:
```bash
jetls serve --pipe-listen=/tmp/jetls.sock
```

### `socket` (TCP)

- **Advantages**: Complete isolation from `stdin`/`stdout`, preventing protocol
  corruption; works across network boundaries; supports port forwarding
- **Best for**: Manual remote connection across different machines (without
  VSCode Remote); shared server accessed by multiple developers
- **Limitations**: May require firewall configuration; potentially less secure
  than local alternatives

Example:
```bash
jetls serve --socket=7777
```

The server will print `<JETLS-PORT>7777</JETLS-PORT>` to stdout once it starts
listening. This is especially useful when using `--socket=0` for automatic port
assignment, as the actual port number will be announced:

```bash
jetls serve --socket=0
# Output: <JETLS-PORT>54321</JETLS-PORT>  (actual port assigned by OS)
```

Use with SSH port forwarding to connect from a different machine:
```bash
ssh -L 8080:localhost:8080 user@remote
# Then connect your local client to localhost:8080
```

### `stdio`

- **Advantages**: Simplest setup; maximum compatibility; works everywhere
- **Best for**: Dev containers; environments where `pipe` doesn't work
- **Limitations**: The output of code loaded for analysis goes to `stderr`
  instead of `stdout`

Example:
```bash
jetls serve --stdio
# or simply
jetls serve
```

Full analysis loads the packages that your code uses, which may run code that
writes to `stdout`, such as a `println` in the `__init__` function of a package.
In `stdio` mode, the server sends such output to `stderr`, which clients
typically show in the server log, so that it does not corrupt the LSP protocol.

Such code cannot read the LSP messages from the client either, since `stdin` is
always empty for it, regardless of the communication channel. Nevertheless,
packages that read from `stdin` when they are loaded are
[discouraged and not supported](@ref analysis/full/modes/package).

## Client process monitoring

The `--clientProcessId` option enables the server to monitor the client process
for crash detection, where the server periodically checks whether the specified
process is still alive. If the client crashes or terminates unexpectedly, the
server will automatically shut down, ensuring proper cleanup even when the
client cannot execute the normal LSP shutdown sequence.

!!! note
    When specified via command line, the process ID should match the
    `processId` field that the client sends in the LSP `initialize` request
    parameters.

## [Initialization options](@id init-options)

JETLS accepts static initialization options that are set once at server startup
and require a server restart to take effect. Unlike
[dynamic configuration](@ref config/schema) that can be changed at runtime,
these options configure fundamental server behavior.

### [Schema](@id init-options/schema)

A [JSON Schema](https://json-schema.org/) for initialization options is
available. See the [JSON Schema](@ref config/schema-cli) section for download
links.

### [How to configure initialization options](@id init-options/configure)

Initialization options can be configured via:
- [Editor-specific settings](@ref init-options/client-config)
- The `[initialization_options]` section in [`.JETLSConfig.toml`](@ref init-options/file-config)

When both sources are present, file-based configuration takes precedence
(file > client > default), as like [JETLS configuration priority](@ref config/priority).

#### [File-based configuration](@id init-options/file-config)

Configure initialization options in [`.JETLSConfig.toml`](@ref config/file-based-config)
at your project root:

```toml
[[initialization_options.analysis_overrides]]
path = "test/fixtures/**"
```

This method is client-agnostic and can be easily committed to version control.

#### [Client configuration](@id init-options/client-config)

The method and format for specifying initialization options varies by editor.
Consult your editor's documentation on how to configure LSP initialization
options. Below are examples for VSCode and Zed.

If your editor does not support specifying initialization options, use the
[file-based configuration](@ref init-options/file-config) instead.

##### [VSCode (`jetls-client` extension)](@id init-options/client-config/vscode)

Configure initialization options in VSCode's `settings.json`:

```json
{
  "jetls-client.initializationOptions": {
    "analysis_overrides": [
      {
        "path": "test/fixtures/**"
      }
    ]
  }
}
```

##### [Zed (`JuliaEditorSupport/zed-julia` extension)](@id init-options/client-config/zed)

Configure initialization options in Zed's `settings.json`:

```json
{
  "lsp": {
    "jetls": {
      "initialization_options": {
        "analysis_overrides": [
          {
            "path": "test/fixtures/**"
          }
        ]
      }
    }
  }
}
```

### [Options reference](@id init-options/reference)

- [`analysis_overrides`](@ref init-options/analysis_overrides)
- [`reuse_native_inference`](@ref init-options/reuse_native_inference)
- [`configuration_section`](@ref init-options/configuration_section)
- [`pull_diagnostics`](@ref init-options/pull_diagnostics)

#### [`analysis_overrides`](@id init-options/analysis_overrides)

- **Type**: array of tables
- **Default**: `[]`

Excludes the matched files from [full analysis](@ref analysis/full). This is
primarily a workaround for the
[known memory leak](https://github.com/aviatesk/JETLS.jl/issues/357), where
memory usage grows with each re-analysis: limiting costly analysis helps keep
the server usable until the leak is fixed.

Each entry requires a `path` field: a glob pattern selecting the files.
Patterns are matched against file paths relative to the workspace
root, and `**` matches directories recursively. Use `/` as the separator on all
platforms, including Windows; backslashes are not interpreted as separators.

```toml
# Exclude test fixtures from full analysis
[[initialization_options.analysis_overrides]]
path = "test/fixtures/**"
```

Matched files receive no code-loading or inference diagnostics. Instead, they
report [`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)
at their first line. Live analysis keeps working with a fallback module
context; see [Files without full analysis](@ref analysis/live/fallback) for
what remains available.

The exclusion also applies to files reached through `include`. The optional
`on_include` field selects what full analysis does at such an `include`:

- `"stop"` (default): full analysis reports
  [`code-loading/stopped`](@ref diagnostic/reference/code-loading/stopped)
  at the call site and stops that analysis unit before loading the excluded
  file.
- `"skip"`: full analysis reports
  [`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)
  at the call site and continues without loading the excluded file. Use this
  only when the code after the `include` does not depend on the excluded file,
  e.g. for a test file that runs its own test set; otherwise, the missing
  definitions cause false diagnostics in the rest of the unit.

```toml
# Analyze `test/runtests.jl` except for an expensive test file it includes
[[initialization_options.analysis_overrides]]
path = "test/test_expensive.jl"
on_include = "skip"
```

See [Excluding files from full analysis](@ref analysis/full/exclude).

!!! warning
    `analysis_overrides` is provided as a temporary workaround and may be
    removed or changed at any time.

#### [`reuse_native_inference`](@id init-options/reuse_native_inference)

- **Type**: boolean
- **Default**: `false`

When enabled, calls to methods defined outside the modules being analyzed reuse
results from Julia's native inference cache instead of being analyzed
recursively.
This applies both to [full analysis](@ref analysis/full) and to the type
inference behind type-aware features such as [hover](@ref features/hover),
[inlay type hints](@ref features/inlay-hint/types) and
[completion](@ref features/completion).

This may substantially speed up full analysis of packages with large
dependencies. The reused results come from the dependencies' precompiled
images, so the speedup requires those dependencies to be precompiled, and grows
with how much of their code precompilation covers. Packages whose analysis time
is dominated by their own code see little change, while those that spend much of
it in dependencies can become several times faster.

```toml
[initialization_options]
reuse_native_inference = true
```

Analysis results may change slightly when this option is enabled, since the
reused results come from Julia's compiler rather than the JETLS analyzer, and
that can change the diagnostics that are reported. Diagnostics for the modules
being analyzed are unaffected in practice, but this remains an experimental
option that may be removed or changed in future releases.

#### [`configuration_section`](@id init-options/configuration_section)

- **Type**: string
- **Default**: unset

A contract for language client implementors rather than for users: the
client declares the configuration section it stores JETLS settings under
(e.g. `"jetls-client.settings"` for the VSCode extension), and JETLS then
registers `workspace/didChangeConfiguration` with that `section` so the
client only sends the notification when the relevant settings actually
change. When unset, the notification is registered without a section filter.

#### [`pull_diagnostics`](@id init-options/pull_diagnostics)

- **Type**: boolean
- **Default**: `false`

A contract for language client implementors rather than for users: when set,
JETLS serves the [`JETLS/live`](@ref diagnostic/source) diagnostics of open
files through
[`textDocument/diagnostic`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_diagnostic)
(pull diagnostics) instead of pushing them via
[`textDocument/publishDiagnostics`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_publishDiagnostics)
so the client decides when they are computed and when they go away. This suits
clients that tie pulled diagnostics to their editor state: the VSCode extension
sets this option because VSCode clears pulled diagnostics as soon as a tab
closes, while
[`textDocument/didClose`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_didClose)
may arrive much later. Unopened files are pushed either way.

!!! note "Specification and client support"
    The `section` registration option is not documented in the prose LSP
    specification (it is defined only in the machine-readable
    `metaModel.json`), and in practice only `vscode-languageclient`-based
    editors honor it; other clients ignore the registration options.
