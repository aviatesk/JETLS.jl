# [JETLS configuration](@id config)

```@raw html
<div data-sidebar-subsections hidden></div>
```

JETLS supports various configuration options.
This documentation uses TOML format to describe the configuration schema.

JSON Schema files for all configuration surfaces are [also available](@ref config/schema-cli).

## [Configuration schema](@id config/schema)

The following schema lists all the available options.
An entry that is not commented out shows the option's default value, while a
commented-out entry is a form without a default value (an alternative form,
an array entry, or an option whose default is unset), shown with an example
value.

The leading `#:schema` directive is honored by TOML language servers such as
[tombi](https://github.com/tombi-toml/tombi), which use it to validate and
complete `.JETLSConfig.toml` against the [JSON Schema](@ref config/schema-cli).

```@eval
using JETLS
Base.include(@__MODULE__, joinpath(pkgdir(JETLS), "docs", "config-schema-block.jl"))
```

## [Configuration reference](@id config/reference)

- [`[full_analysis]`](@ref config/full_analysis)
  - [`[full_analysis] debounce`](@ref config/full_analysis/debounce)
  - [`[full_analysis] auto_instantiate`](@ref config/full_analysis/auto_instantiate)
  - [`[full_analysis] concretization_patterns`](@ref config/full_analysis/concretization_patterns)
  - [`[full_analysis] concretization_timeout`](@ref config/full_analysis/concretization_timeout)
- [`formatter`](@ref config/formatter)
- [`[diagnostic]`](@ref config/diagnostic)
  - [`[diagnostic] enabled`](@ref config/diagnostic/enabled)
  - [`[diagnostic] all_files`](@ref config/diagnostic/all_files)
  - [`[diagnostic] allow_unused_underscore`](@ref config/diagnostic/allow_unused_underscore)
  - [`[[diagnostic.patterns]]`](@ref config/diagnostic/patterns)
- [`[completion]`](@ref config/completion)
  - [`[completion.latex_emoji] strip_prefix`](@ref config/completion/latex_emoji/strip_prefix)
- [`[code_lens]`](@ref config/code_lens)
  - [`[code_lens] references`](@ref config/code_lens/references)
  - [`[code_lens] testrunner`](@ref config/code_lens/testrunner)
- [`[inlay_hint]`](@ref config/inlay_hint)
  - [`[inlay_hint.block_end]`](@ref config/inlay_hint/block_end)
    - [`[inlay_hint.block_end] enabled`](@ref config/inlay_hint/block_end/enabled)
    - [`[inlay_hint.block_end] min_lines`](@ref config/inlay_hint/block_end/min_lines)
  - [`[inlay_hint.types]`](@ref config/inlay_hint/types)
    - [`[inlay_hint.types] enabled`](@ref config/inlay_hint/types/enabled)
- [`[testrunner]`](@ref config/testrunner)
  - [`[testrunner] env`](@ref config/testrunner/env)
  - [`[testrunner] julia_args`](@ref config/testrunner/julia_args)

### [`[full_analysis]`](@id config/full_analysis)

#### [`[full_analysis] debounce`](@id config/full_analysis/debounce)

- **Type**: number (seconds)
- **Default**: `5.0`

Longest time in seconds to wait after a file save before starting
[full analysis](@ref analysis/full).
JETLS performs type-aware analysis using [JET.jl](https://github.com/aviatesk/JET.jl)
to detect potential errors. It usually starts 1 second after the last save.
When files are saved again right after a reanalysis, JETLS also waits for as
long as that reanalysis took, so that frequent saves don't keep it analyzing a
large package all the time. This setting limits the whole wait: higher values
reduce the analysis frequency on large packages (saving CPU) but may delay
diagnostic updates.

- `0` starts the analysis immediately after each save.
- `1.0` always waits for 1 second, regardless of the previous analysis.

```toml
[full_analysis]
debounce = 2.0  # Wait at most 2 seconds after save before analyzing
```

#### [`[full_analysis] auto_instantiate`](@id config/full_analysis/auto_instantiate)

- **Type**: string (`"always"`, `"prompt"`, or `"never"`)
- **Default**: `"prompt"`

Controls what JETLS does when the package environment of an analyzed file needs
instantiation, i.e. when its manifest is missing or out of date, or some
dependency has not been downloaded yet (e.g., freshly cloned repositories).
Environments that are already instantiated with an up-to-date manifest are
never touched.

- `"prompt"` asks for confirmation before instantiating, once per environment
  per server session. Clients that support work-done progress show
  "Waiting for environment instantiation" until the prompt is answered.
  [full analysis](@ref analysis/full) of the files in that environment is
  deferred until then, so if the notification is left unanswered (e.g. tucked
  away in VSCode's notification center), those files get no save-time
  diagnostics until you respond.
  Alternatively, you can resolve and instantiate the environment manually while
  the prompt is open, then choose "Skip" after the operation finishes.
  JETLS rechecks the environment before analysis and uses the updated
  environment without running `Pkg.resolve()` or `Pkg.instantiate()` itself.
  Choosing "Skip" while the environment still needs instantiation analyzes the
  code against it as is, in which case package-loading failures show up as
  [`code-loading/error`](@ref diagnostic/reference/code-loading/error)
  diagnostics.
- `"always"` runs `Pkg.resolve()` (only when the manifest is missing or out of
  date) and `Pkg.instantiate()` without asking. This can download packages and
  artifacts, run build scripts, precompile dependencies, and modify
  `Manifest.toml`, so enable it only for projects you trust.
- `"never"` leaves the environment untouched and shows a warning instead.

!!! note "`jetls check`"
    The CLI has no client to ask, so under `"prompt"` [`jetls check`](@ref cli-check)
    resolves and instantiates the environment just like `"always"` does. Set
    `auto_instantiate = "never"` in `.JETLSConfig.toml` to analyze against the
    environment as is.

For backward compatibility, JETLS still accepts the legacy values `true` and
`false` at runtime as aliases of `"always"` and `"never"`. Configuration
schemas intentionally accept only the string values above, so schema validation
reports legacy booleans as invalid and prompts migration to the new form.

```toml
[full_analysis]
auto_instantiate = "always"  # Instantiate without asking
```

#### [`[full_analysis] concretization_patterns`](@id config/full_analysis/concretization_patterns)

- **Type**: array of tables
- **Default**: `[]`

During [script analysis](@ref analysis/full/modes/script), JETLS
analyzes top-level code without evaluating every expression.
If it needs the value of a global binding to define a later
type or method, JETLS may report `code-loading/missing-concretization`.

By contrast, when analyzing package source code under `src/`, JETLS uses the
catch-all concretization pattern `:(x_)` and evaluates all top-level code.
Additional concretization patterns are therefore needed only for script analysis.

For example, suppose `scripts/random-type.jl` contains:

```@diagnostics; file = "scripts/random-type.jl", codes = ["code-loading/missing-concretization"]
RandomType = rand((Bool, Int))

struct Container
    value::RandomType
end
```

To analyze `Container`, JETLS must know whether `RandomType` is `Bool` or `Int`.
Declaring the binding as `const` can sometimes resolve this diagnostic: if JETLS
infers a concrete value for the right-hand side, it can safely reuse that value
later in the analysis. This does not help when the right-hand side cannot be
inferred as a single concrete value.

In this example, JETLS cannot infer a single concrete result for
`rand((Bool, Int))`, so the diagnostic's quick fix can add the following entry
to `.JETLSConfig.toml`:

```toml
[[full_analysis.concretization_patterns]]
pattern = "RandomType = x_"
path = "scripts/random-type.jl"
```

This tells JETLS to evaluate an assignment to `RandomType` while processing
`scripts/random-type.jl`. In the pattern, `x_` matches any right-hand-side
expression, including `rand((Bool, Int))` in this example.

Each table contains:

- `pattern` (required): A Julia expression pattern using
  [MacroTools.jl expression matching syntax](https://fluxml.ai/MacroTools.jl/stable/pattern-matching/).
- `path` (optional): A glob restricting the pattern to matching source files.
  Paths are relative to the workspace root. Each included file is matched using
  its own path, not the path of the file that included it. If `path` is omitted,
  the pattern applies to every analyzed file inside the workspace. For example,
  `path = "src/**/*.jl"` applies the pattern to Julia files under `src`.

  !!! note "Path separator on Windows"
      Use `/` as the path separator on all platforms, including Windows. Glob
      syntax does not treat `\` as a path separator.

Configured patterns apply only to files inside the workspace. Included files
outside the workspace use only JET's built-in patterns. These entries supplement
the built-in patterns; they do not replace them.

!!! warning "Concretization executes code"
    Concretization causes the JETLS analysis process to execute each matching
    top-level expression instead of only analyzing it. Any side effects of that
    expression, such as writing files, accessing the network, starting external
    processes, or mutating global state, can therefore occur during analysis.
    [full analysis](@ref analysis/full) may run again after a file is saved,
    so these effects may occur more than once.
    Keep both `pattern` and `path` as specific as possible.

#### [`[full_analysis] concretization_timeout`](@id config/full_analysis/concretization_timeout)

- **Type**: positive finite number (seconds) or the exact string `"inf"`
- **Default**: `10.0`

Limits concrete execution of each top-level statement during
[full analysis](@ref analysis/full) of both scripts and packages. This is not a
time limit for the overall analysis. Positive integers and floating-point values
are accepted; `0`, negative values, booleans, numeric `NaN`/`Inf`, and strings
other than `"inf"` are rejected.

When the limit is exceeded, JETLS reports
[`code-loading/concretization-timeout`](@ref diagnostic/reference/code-loading/concretization-timeout)
and stops the full analysis without analyzing that statement or any code after
it.
Timing starts after statement selection and interpreter frame setup. Time spent
in `include`s and module-loading statements handled by JET is excluded from the
caller's limit; each top-level statement in an included file has its own timeout.

```toml
[full_analysis]
concretization_timeout = 120.0  # Allow up to 120 seconds per statement
# concretization_timeout = "inf"  # Disable the timeout (risks hangs)
```

Timeout checks occur between interpreted statements, including recursively
interpreted callees and code passed to `Core.eval` (e.g. by `@eval`) during
normal script analysis. In blocks selected by
[`concretization_patterns`](@ref config/full_analysis/concretization_patterns),
calls execute natively, so checks occur only at interpreted top-level statement
boundaries. Package source analysis uses the catch-all pattern `:(x_)`, so its
callees also run natively.

Native calls, including `ccall`, builtins, and the `__init__` functions of
modules evaluated by `Core.eval`, cannot be interrupted.
If they never return, analysis can still hang despite a finite timeout.
Disabling the timeout with `"inf"` also risks indefinite hangs.

### [`formatter`](@id config/formatter)

- **Type**: string or table
- **Default**: `"Runic"`

Formatter configuration. Can be a preset name or a custom formatter object.

Preset options:

- `"Runic"` (default): Uses [Runic.jl](https://github.com/fredrikekre/Runic.jl)
  (`"runic"` or `"runic.bat"` on Windows)
- `"JuliaFormatter"`: Uses [JuliaFormatter.jl](https://github.com/domluna/JuliaFormatter.jl)
  (`"jlfmt"` or `"jlfmt.bat"` on Windows)

Custom formatter configuration:

- `formatter.custom.executable` (string, optional): Path to custom formatter
  executable for document formatting. The formatter should read Julia code from
  stdin and output formatted code to stdout.
- `formatter.custom.executable_range` (string, optional): Path to custom
  formatter executable for range formatting. Should accept `--lines=START:END`
  argument.

Examples:

```toml
# Use JuliaFormatter preset
formatter = "JuliaFormatter"

# Or use custom formatter (both fields optional)
[formatter.custom]
executable = "/path/to/custom-formatter"
executable_range = "/path/to/custom-range-formatter"
```

See [the formatter integration section](@ref formatting) for detailed configuration instructions and setup requirements.

### [`[diagnostic]`](@id config/diagnostic)

Configure how JETLS reports diagnostic messages (errors, warnings, infos, hints)
in your editor. JETLS uses hierarchical diagnostic codes in the format
`"category/kind"` (following the [LSP specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#diagnostic))
to allow fine-grained control over which diagnostics to show and at what
severity level.

See the [Diagnostic](@ref diagnostic) section for complete diagnostic reference
including all available codes, their meanings, and examples. To suppress
diagnostics at specific places in your code, see
[Comment directives](@ref diagnostic/configuring/comment-directives).

#### [`[diagnostic] enabled`](@id config/diagnostic/enabled)

- **Type**: boolean
- **Default**: `true`

Enable or disable all JETLS diagnostics. When set to `false`, no diagnostic
messages will be shown.

```toml
[diagnostic]
enabled = false  # Disable all diagnostics
```

#### [`[diagnostic] all_files`](@id config/diagnostic/all_files)

- **Type**: boolean
- **Default**: `true`

Enable or disable diagnostics for unopened files. When enabled, JETLS reports
diagnostics for all Julia files in the workspace that
[full analysis](@ref analysis/full) covers (see
[How each file is analyzed](@ref analysis/full/files)), as well as for the
[`.JETLSConfig.toml`](@ref diagnostic/stage/config). When disabled, diagnostics
are only reported for files currently open in the editor.

This setting affects all [diagnostic sources](@ref diagnostic/source). For
`JETLS/live`, lowering-based analysis for unopened files is skipped when
disabled (though the performance impact is minimal since lowering analysis is
usually pretty fast). For `JETLS/save`, full analysis still runs; only reporting
is suppressed. The same goes for `JETLS/extra`. Disabling this can be useful to
reduce noise when there are many warnings across the workspace.

```toml
[diagnostic]
all_files = false  # Disable diagnostics for unopened files
```

#### [`[diagnostic] allow_unused_underscore`](@id config/diagnostic/allow_unused_underscore)

- **Type**: boolean
- **Default**: `true`

When enabled, unused variable diagnostics
([`binding/unused/argument`](@ref diagnostic/reference/binding/unused/argument) and
[`binding/unused/local`](@ref diagnostic/reference/binding/unused/local)) are suppressed
for names starting with `_` (underscore). This follows the common convention
in many programming languages where `_`-prefixed names indicate intentionally
unused variables.

```toml
[diagnostic]
allow_unused_underscore = false  # Report all unused variables
```

#### [`[[diagnostic.patterns]]`](@id config/diagnostic/patterns)

Fine-grained control over diagnostics through pattern matching against either
[diagnostic codes](@ref diagnostic/code) or messages.

See the [diagnostic reference](@ref diagnostic/reference) section for
a complete list of all available diagnostic codes, their default severity
levels, and detailed explanations with examples.

##### Configuration syntax

Each pattern is defined as a table array entry with the following fields:

```toml
[[diagnostic.patterns]]
pattern = "pattern-value"  # string: the pattern to match
match_by = "code"          # string: "code" or "message"
match_type = "literal"     # string: "literal" or "regex"
severity = "hint"          # string or number: severity level
path = "src/**/*.jl"       # string (optional): restrict to specific files
```

- `pattern` (**Type**: string): The pattern to match. For code matching, use diagnostic
  codes like `"binding/unused/argument"`. For message matching, use text
  patterns like `"Macro name .* not found"`. This value is also used as the key
  when [merging configurations](@ref config/merge) from different sources.
- `match_by` (**Type**: string): What to match against
  - `"code"`: Match against [diagnostic code](@ref diagnostic/code) (e.g., `"binding/unused/argument"`)
  - `"message"`: Match against the first line of the diagnostic message. The
    rest of the message, such as the candidate methods listed for a method
    error, is not matched. See the warning below before using this.
- `match_type` (**Type**: string): How to interpret the pattern
  - `"literal"`: Exact string match
  - `"regex"`: Regular expression match
- `severity` (**Type**: string or number): Severity level to apply
- `path` (**Type**: string, optional): Glob pattern to restrict this
  configuration to specific files.
  Patterns are matched against _file paths relative to the workspace root_.
  Supports globstar (`**`) for matching directories recursively.
  If omitted, the pattern applies to all files.

  !!! note "Path separator on Windows"
      Use `/` as the path separator on all platforms, including Windows. Glob
      syntax does not treat `\` as a path separator.

!!! warning "Diagnostic messages are not stable"
    JETLS does not guarantee that diagnostic messages stay the same across
    versions: their wording may change in any release, after which a
    `match_by = "message"` pattern may stop matching the diagnostic it was
    written for, or start matching other ones. Prefer `match_by = "code"`, and
    use message patterns only for diagnostic instances that codes cannot
    single out (e.g. a particular macro name that is not found), reviewing
    them after updating JETLS.

##### Severity values

[Severity level](@ref diagnostic/severity) to apply.
Can be specified using either string or number values:

- `"error"` or `1`: Critical issues that prevent code from working correctly
- `"warning"` or `"warn"` or `2`: Potential problems that should be reviewed
- `"information"` or `"info"` or `3`: Informational messages about code that may benefit from attention
- `"hint"` or `4`: Suggestions for improvements or best practices
- `"off"` or `0`: Disable the diagnostic

String values are case-insensitive. The numeric values correspond to the
[LSP specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#diagnosticSeverity),
while `"off"`/`0` is a JETLS-specific extension for disabling diagnostics.

##### Pattern matching priority

When multiple patterns match the same diagnostic, more specific patterns take
precedence. The priority order (highest to lowest) is:

1. `message` literal match
2. `message` regex match
3. `code` literal match
4. `code` regex match

This priority strategy allows message-based patterns to override code-based
patterns, enabling fine-grained control for specific diagnostic instances.
When multiple matching patterns have the same priority, the later entry takes
precedence.

Example showing priority:

```toml
# Lower priority: matches all unused binding diagnostics
[[diagnostic.patterns]]
pattern = "binding/unused/.*"
match_by = "code"
match_type = "regex"
severity = "error"

# Higher priority: matches specific message
[[diagnostic.patterns]]
pattern = "Unused argument `x`"
match_by = "message"
match_type = "literal"
severity = "off"

# Highest priority among code patterns: exact code match
[[diagnostic.patterns]]
pattern = "binding/unused/argument"
match_by = "code"
match_type = "literal"
severity = "hint"
```

!!! note
    When [`diagnostic.enabled`](@ref config/diagnostic/enabled) is `false`,
    all diagnostics are disabled regardless of pattern settings.

#### `[diagnostic]` configuration examples

```toml
[diagnostic]
enabled = true

# Pattern matching against diagnostic code
[[diagnostic.patterns]]
pattern = "binding/.*"
match_by = "code"
match_type = "regex"
severity = "warning"

# Disable call diagnostics entirely
[[diagnostic.patterns]]
pattern = "call/.*"
match_by = "code"
match_type = "regex"
severity = "off"

# Show unused arguments as hints (overrides the `binding/.*` setting)
[[diagnostic.patterns]]
pattern = "binding/unused/argument"
match_by = "code"
match_type = "literal"
severity = "hint"

# Completely disable unused local variable diagnostics using integer value
[[diagnostic.patterns]]
pattern = "binding/unused/local"
match_by = "code"
match_type = "literal"
severity = 0

# Pattern matching against diagnostic message
[[diagnostic.patterns]]
pattern = "Macro name `@interface` not found"
match_by = "message"
match_type = "literal"
severity = "off"

# Suppress all macro not found errors using regex
[[diagnostic.patterns]]
pattern = "Macro name `.*` not found"
match_by = "message"
match_type = "regex"
severity = "off"

# File path-based filtering: downgrade unused arguments in test files
[[diagnostic.patterns]]
pattern = "binding/unused/argument"
match_by = "code"
match_type = "literal"
severity = "hint"
path = "test/**/*.jl"

# Disable all diagnostics for generated files
[[diagnostic.patterns]]
pattern = ".*"
match_by = "code"
match_type = "regex"
severity = "off"
path = "gen/**/*.jl"
```

### [`[completion]`](@id config/completion)

Configure completion behavior.

#### [`[completion.latex_emoji] strip_prefix`](@id config/completion/latex_emoji/strip_prefix)

- **Type**: boolean
- **Default**: (unset) auto-detect based on client

Controls whether to strip the `\` or `:` prefix from LaTeX/emoji completion item
labels.

Some editors (e.g., Zed) don't handle backslash characters in the LSP `sortText`
field, falling back to sorting by `label`. This can cause the expected completion
item to not appear at the top when typing sequences like `\le` for `≤`.

When set to `true`, JETLS strips the prefix from the label (e.g., `\le` becomes
`le`), allowing these editors to sort completions correctly.

When set to `false`, JETLS keeps the full label with the prefix, which works
correctly in editors (e.g., VSCode) that properly handle backslash characters
in the `sortText` field.

When not set (default), JETLS auto-detects based on the client name and applies
the appropriate behavior. Note that the auto-detection only covers a limited set
of known clients, so if you experience LaTeX/emoji completion sorting issues
(e.g., expected items not appearing at the top), try explicitly setting this
option.

```toml
[completion.latex_emoji]
strip_prefix = true  # Force prefix stripping for clients with sortText issues
```

!!! tip "Help improve auto-detection"
    If explicitly setting this option clearly improves behavior for your client,
    consider submitting a PR to add your client to the [auto-detection](https://github.com/aviatesk/JETLS.jl/blob/14fdc847252579c27e41cd50820aee509f8fd7bd/src/completions.jl#L386) logic.

### [`[code_lens]`](@id config/code_lens)

Configure code lens behavior.

#### [`[code_lens] references`](@id config/code_lens/references)

- **Type**: boolean
- **Default**: `false`

Enable or disable the [reference-count code lens](@ref features/code-lens/references).
When enabled, JETLS displays a code lens above each top-level symbol
(functions, structs, constants, abstract/primitive types, modules) showing
how many times it is referenced in the codebase.

```toml
[code_lens]
references = true  # Enable reference count code lenses
```

#### [`[code_lens] testrunner`](@id config/code_lens/testrunner)

- **Type**: boolean
- **Default**: `true`

Enable or disable [TestRunner code lenses](@ref testrunner/features/code-lens).
When enabled, JETLS shows "Run" and "Debug" code lenses above `@testset` blocks
for running individual tests.

Some editors (e.g., Zed) display code lenses as code actions, which can cause
duplication when both code lenses and code actions are shown for the same
functionality. In such cases, you may want to disable this setting.

```toml
[code_lens]
testrunner = false  # Disable TestRunner code lenses
```

### [`[inlay_hint]`](@id config/inlay_hint)

Configure inlay hint behavior.

#### [`[inlay_hint.block_end]`](@id config/inlay_hint/block_end)

Inlay hints displayed at block `end` keywords.
See [Block-end hints](@ref features/inlay-hint/block-end) for details.

##### [`[inlay_hint.block_end] enabled`](@id config/inlay_hint/block_end/enabled)

- **Type**: boolean
- **Default**: `true`

Enable or disable block-end inlay hints.

```toml
[inlay_hint.block_end]
enabled = false  # Disable block-end inlay hints
```

##### [`[inlay_hint.block_end] min_lines`](@id config/inlay_hint/block_end/min_lines)

- **Type**: integer
- **Default**: `25`

Minimum number of lines a block must span before its `end`-tag inlay hint is displayed.

```toml
[inlay_hint.block_end]
min_lines = 10  # Show hints for blocks with 10+ lines
```

#### [`[inlay_hint.types]`](@id config/inlay_hint/types)

Inferred-type inlay hints displayed next to expressions.
See [Type hints](@ref features/inlay-hint/types) for details.

##### [`[inlay_hint.types] enabled`](@id config/inlay_hint/types/enabled)

- **Type**: boolean
- **Default**: `true`

Enable or disable type inlay hints.

```toml
[inlay_hint.types]
enabled = false  # Hide type hints; keep `end`-tag hints
```

### [`[testrunner]`](@id config/testrunner)

Configure the Julia process that runs tests for the
[TestRunner integration](@ref testrunner) and
[`jetls test`](@ref testrunner/cli).

#### [`[testrunner] env`](@id config/testrunner/env)

- **Type**: table of strings
- **Default**: `{}`

Environment variables for the Julia process that runs tests.
By default, tests run with the Julia running JETLS. The following variables
select another Julia, in the same way as the managed installations of the
VSCode and Zed extensions do:

- `JULIA_APPS_JULIA_CMD`: path to the Julia executable to run tests with
- `JULIAUP_CHANNEL`: [juliaup](https://github.com/JuliaLang/juliaup) channel to
  run tests with; this takes effect when the `julia` command resolves to the
  juliaup launcher, and is ignored when `JULIA_APPS_JULIA_CMD` is set

```toml
[testrunner]
env = { JULIAUP_CHANNEL = "1.12", JULIA_NUM_THREADS = "4" }
```

`JULIA_DEPOT_PATH`, `JULIA_LOAD_PATH`, and `JULIA_PROJECT` cannot be set, since
JETLS uses them to load TestRunner.jl. The environment of the tests is the
nearest `Project.toml` of the test file, which can be overridden with
[`julia_args`](@ref config/testrunner/julia_args).

!!! note
    The first test run with a Julia other than the one running JETLS
    precompiles TestRunner.jl and its dependencies for that Julia, which may
    take a while. TestRunner.jl requires Julia 1.12 or later, and any Julia
    version from 1.12 on can be selected.

!!! note "Overriding with `jetls test --julia`"
    The [`--julia`](@ref testrunner/cli/options/julia) option of
    [`jetls test`](@ref testrunner/cli) takes precedence over the Julia selected
    by these variables.

#### [`[testrunner] julia_args`](@id config/testrunner/julia_args)

- **Type**: array of strings
- **Default**: `[]`

Additional command-line options for the Julia process that runs tests.
These take precedence over the options set by JETLS; for example,
`--project=/path/to/env` overrides the environment detected from the test file.

```toml
[testrunner]
julia_args = ["--threads=4", "--project=/path/to/env"]
```

Options that affect precompilation, such as `--check-bounds=yes`, make the
first test run precompile TestRunner.jl and its dependencies for them.

!!! note "Overriding with `jetls test --project`"
    The [`--project`](@ref testrunner/cli/options/project) option of
    [`jetls test`](@ref testrunner/cli) takes precedence over `--project` given
    here.

## How to configure JETLS

### [Method 1: File-based configuration](@id config/file-based-config)

Create a `.JETLSConfig.toml` file in your project root.
This configuration method works client-agnostically, thus allows projects to
commit configuration to VCS without writing JETLS configurations in various
formats that each client can understand.

> Example `.JETLSConfig.toml`:

```toml
# Use JuliaFormatter instead of Runic
formatter = "JuliaFormatter"

# Wait at most 2 seconds after save before running full analysis
[full_analysis]
debounce = 2.0

# Suppress unused argument warnings
[[diagnostic.patterns]]
pattern = "binding/unused/argument"
match_by = "code"
match_type = "literal"
severity = "off"

[testrunner]
# Run tests with Julia 1.12 via juliaup
env = { JULIAUP_CHANNEL = "1.12" }
# Run tests with 4 threads
julia_args = ["--threads=4"]
```

### [Method 2: Editor configuration via LSP](@id config/lsp-config)

If your client supports [`workspace/configuration`](#workspace-configuration-support),
you can configure JETLS in a client-specific manner.
As examples, we show the configuration methods for the VSCode extension
[`jetls-client`](https://marketplace.visualstudio.com/items?itemName=aviatesk.jetls-client), and the Zed extension
[`JuliaEditorSupport/zed-julia`](https://github.com/JuliaEditorSupport/zed-julia).

#### [VSCode (`jetls-client` extension)](@id config/lsp-config/vscode)

Configure JETLS in VSCode's settings.json file with `jetls-client.settings`
section:

> Example `.vscode/settings.json`:

```jsonc
{
  "jetls-client.settings": {
    // Wait at most 2 seconds after save before running full analysis
    "full_analysis": {
      "debounce": 2.0
    },
    // Use JuliaFormatter instead of Runic
    "formatter": "JuliaFormatter",
    // Change the severity of specific diagnostics
    "diagnostic": {
      "patterns": [
        // Suppress call diagnostics in test folder
        {
          "pattern": "call/.*",
          "match_by": "code",
          "match_type": "regex",
          "severity": "off",
          "path": "test/**/*.jl"
        }
      ]
    },
    "testrunner": {
      // Run tests with Julia 1.12 via juliaup
      "env": {
        "JULIAUP_CHANNEL": "1.12"
      },
      // Run tests with 4 threads
      "julia_args": ["--threads=4"]
    }
  }
}
```

See [`package.json`](https://github.com/aviatesk/JETLS.jl/blob/master/package.json)
for the complete list of available VSCode settings and their descriptions.

#### [Zed (`JuliaEditorSupport/zed-julia` extension)](@id config/lsp-config/zed)

Configure JETLS in Zed's settings.json file with the `lsp.jetls.settings`
section:

> Example `.zed/settings.json`:

```jsonc
{
  "lsp": {
    "jetls": {
      "settings": {
        // Wait at most 2 seconds after save before running full analysis
        "full_analysis": {
          "debounce": 2.0,
        },
        // Use JuliaFormatter instead of Runic
        "formatter": "JuliaFormatter",
        // Change the severity of specific diagnostics
        "diagnostic": {
          "patterns": [
            // Suppress call diagnostics in test folder
            {
              "pattern": "call/.*",
              "match_by": "code",
              "match_type": "regex",
              "severity": "off",
              "path": "test/**/*.jl",
            },
          ],
        },
        "testrunner": {
          // Run tests with Julia 1.12 via juliaup
          "env": {
            "JULIAUP_CHANNEL": "1.12",
          },
          // Run tests with 4 threads
          "julia_args": ["--threads=4"],
        },
      },
    },
  },
}
```

#### [Server-agnostic clients (e.g., neovim, emacs lsp-mode, helix)](@id config/lsp-config/server-agnostic)

Settings should be placed under the `"jetls"` key, such that a request for the
`"jetls"` section produces an instance of the JETLS configuration
[schema](@ref config/schema). For example, neovim's built-in LSP client may be
configured as follows:

```lua
vim.lsp.config("jetls", {
  settings = {
    jetls = {
      -- Wait at most 2 seconds after save before running full analysis
      full_analysis = {
        debounce = 2.0,
      },
      -- Use JuliaFormatter instead of Runic
      formatter = "JuliaFormatter",
      -- Change the severity of specific diagnostics
      diagnostic = {
        patterns = {
          -- Suppress call diagnostics in test folder
          {
            pattern = "call/.*",
            match_by = "code",
            match_type = "regex",
            severity = "off",
            path = "test/**/*.jl",
          },
        },
      },
      testrunner = {
        -- Run tests with Julia 1.12 via juliaup
        env = { JULIAUP_CHANNEL = "1.12" },
        -- Run tests with 4 threads
        julia_args = { "--threads=4" },
      },
    },
  },
})
```

## [Configuration priority](@id config/priority)

When multiple configuration sources are present, they are merged in priority
order (highest first):

1. File-based configuration (`.JETLSConfig.toml`)
2. Editor configuration via LSP (`workspace/configuration`)
3. Built-in defaults

File-based configuration (`.JETLSConfig.toml`) takes precedence as it provides
a **client-agnostic** way to configure JETLS that works consistently across all
editors.

### [Configuration merging](@id config/merge)

For array-of-tables configuration fields (such as [`diagnostic.patterns`](@ref config/diagnostic/patterns)),
entries from both LSP config and file config are merged rather than one
completely overriding the other. Entries with same keys are merged with file
config taking precedence, while entries unique to either source are preserved.
Other values, including [`[testrunner] env`](@ref config/testrunner/env) and
[`[testrunner] julia_args`](@ref config/testrunner/julia_args), are overridden
as a whole.

## [JSON schema](@id config/schema-cli)

JETLS ships pre-generated [JSON Schema](https://json-schema.org/) files for
all configuration surfaces. These can be used to enable IDE validation and
auto-completion when editing configuration files or editor settings.

| Schema                                                                                                               | Description                                        |
| -------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- |
| [`config-toml.schema.json`](https://github.com/aviatesk/JETLS.jl/releases/latest/download/config-toml.schema.json)   | Complete schema for `.JETLSConfig.toml`            |
| [`settings.schema.json`](https://github.com/aviatesk/JETLS.jl/releases/latest/download/settings.schema.json)         | Settings schema (LSP `workspace/configuration`)    |
| [`init-options.schema.json`](https://github.com/aviatesk/JETLS.jl/releases/latest/download/init-options.schema.json) | [Initialization options](@ref init-options) schema |

You can also print any schema to stdout using the `jetls schema` CLI command:

### Command reference

> `jetls schema --help`
```@eval
using JETLS
using Markdown
Markdown.parse('`'^3 * '\n' * JETLS.schema_help_message * '\n' * '`'^3)
```
