# [Diagnostic](@id diagnostic)

```@raw html
<div data-sidebar-subsections hidden></div>
```

JETLS reports diagnostics (errors, warnings, information, and hints) to help
you catch potential issues in your Julia code. Each diagnostic has a unique
code that names the problem it reports.

This document describes all available diagnostic codes, their meanings, default
severity levels, and how to configure them to match your project's needs.

## [Codes](@id diagnostic/code)

JETLS reports diagnostics using hierarchical, slash-separated codes, following
the [LSP specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnostic).
A code is a slash-separated path that names the problem found in your code:

- the first segment is a domain (`binding`, `call`, `field`, …) naming what
  part of the code the diagnostic is about;
- the last segment is the specific kind;
- some codes have an intermediate segment that groups related diagnostics,
  such as `undef` for the undefined names in `binding/undef/global` and
  `binding/undef/local`.

For example, an undefined global variable is reported as
`binding/undef/global`, and a call with no matching method as
`call/no-method`.

A code does not tell which analysis stage found the problem; the
[source](@ref diagnostic/source) of a diagnostic tells when it was found. A few
codes are reported by more than one stage: for example,
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global) is
reported both by lowering as you edit and by type inference when you save. The
`syntax/*`, `lowering/*`, and `code-loading/*` domains are named after a stage,
since their diagnostics report that the stage itself fails or is limited.

This hierarchy allows fine-grained control over which diagnostics to show and
at what [severity level](@ref diagnostic/severity) through
[configuration](@ref config/diagnostic), from a whole domain down to an
individual code. For example, a `binding/unused/.*` pattern adjusts all the
diagnostics of unused bindings, and `call/keyword/.*` all the diagnostics of
keyword arguments.

All available diagnostic codes are listed below with their default severity
and source:

| Code                                                                                                     | Default severity      | Source                     | Description                                                  |
| -------------------------------------------------------------------------------------------------------- | --------------------- | -------------------------- | ------------------------------------------------------------ |
| [`syntax/parse-error`](@ref diagnostic/reference/syntax/parse-error)                                     | `Error`               | `JETLS/live`               | Syntax parsing errors detected by JuliaSyntax.jl             |
| [`syntax/parse-warning`](@ref diagnostic/reference/syntax/parse-warning)                                 | `Warning`             | `JETLS/live`               | Syntax warnings detected by JuliaSyntax.jl                   |
| [`lowering/error`](@ref diagnostic/reference/lowering/error)                                             | `Error`               | `JETLS/live`               | General lowering errors                                      |
| [`lowering/macro-expansion-error`](@ref diagnostic/reference/lowering/macro-expansion-error)             | `Error/Warning`       | `JETLS/live`               | Issues detected during macro expansion                       |
| [`lowering/internal-error`](@ref diagnostic/reference/lowering/internal-error)                           | `Information`         | `JETLS/live`               | Internal lowering errors, possibly from invalid code         |
| [`code-loading/error`](@ref diagnostic/reference/code-loading/error)                                     | `Error`               | `JETLS/save`               | Errors during code loading                                   |
| [`code-loading/missing-concretization`](@ref diagnostic/reference/code-loading/missing-concretization)   | `Error`               | `JETLS/save`               | Top-level code needs a non-concretized binding value         |
| [`code-loading/concretization-timeout`](@ref diagnostic/reference/code-loading/concretization-timeout)   | `Error`               | `JETLS/save`               | Concrete execution of top-level code exceeded its time limit |
| [`code-loading/unsupported-feature`](@ref diagnostic/reference/code-loading/unsupported-feature)         | `Warning`             | `JETLS/save`               | Unsupported code analyzed with an approximation              |
| [`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)                                 | `Warning/Information` | `JETLS/save`               | Files skipped by full analysis                               |
| [`code-loading/stopped`](@ref diagnostic/reference/code-loading/stopped)                                 | `Warning`             | `JETLS/save`               | Analysis units stopped at an excluded file                   |
| [`definition/method-overwrite`](@ref diagnostic/reference/definition/method-overwrite)                   | `Warning`             | `JETLS/save`               | Method definitions that overwrite previous ones              |
| [`definition/abstract-field`](@ref diagnostic/reference/definition/abstract-field)                       | `Hint`                | `JETLS/save`               | Struct fields with abstract types                            |
| [`binding/undef/global`](@ref diagnostic/reference/binding/undef/global)                                 | `Warning`             | `JETLS/live`, `JETLS/save` | References to undefined global variables                     |
| [`binding/undef/local`](@ref diagnostic/reference/binding/undef/local)                                   | `Warning/Information` | `JETLS/live`               | References to undefined local variables                      |
| [`binding/undef/export`](@ref diagnostic/reference/binding/undef/export)                                 | `Warning`             | `JETLS/live`               | Undefined names in `export` or `public` statements           |
| [`binding/undef/import`](@ref diagnostic/reference/binding/undef/import)                                 | `Warning`             | `JETLS/live`               | Undefined names in `import` or `using` statements            |
| [`binding/ambiguous-soft-scope`](@ref diagnostic/reference/binding/ambiguous-soft-scope)                 | `Warning`             | `JETLS/live`               | Assignment in soft scope shadows a global variable           |
| [`binding/captured-box`](@ref diagnostic/reference/binding/captured-box)                                 | `Information`         | `JETLS/live`               | Variables captured by closures that require boxing           |
| [`binding/static-param/unconstrained`](@ref diagnostic/reference/binding/static-param/unconstrained)     | `Warning`             | `JETLS/live`               | Static parameters not used in function parameter types       |
| [`binding/unused/argument`](@ref diagnostic/reference/binding/unused/argument)                           | `Information`         | `JETLS/live`               | Function arguments that are never used                       |
| [`binding/unused/local`](@ref diagnostic/reference/binding/unused/local)                                 | `Information`         | `JETLS/live`               | Local variables that are never used                          |
| [`binding/unused/assignment`](@ref diagnostic/reference/binding/unused/assignment)                       | `Information`         | `JETLS/live`               | Assignments whose values are never read                      |
| [`binding/unused/global`](@ref diagnostic/reference/binding/unused/global)                               | `Information`         | `JETLS/live`               | Global bindings of a package that are never used             |
| [`import/unused`](@ref diagnostic/reference/import/unused)                                               | `Information`         | `JETLS/live`               | Imported names that are never used                           |
| [`import/unsorted-names`](@ref diagnostic/reference/import/unsorted-names)                               | `Hint`                | `JETLS/live`               | Import/export names not sorted alphabetically                |
| [`docstring/orphaned`](@ref diagnostic/reference/docstring/orphaned)                                     | `Information`         | `JETLS/live`               | Docstrings not attached to any definition                    |
| [`control/unreachable`](@ref diagnostic/reference/control/unreachable)                                   | `Information`         | `JETLS/live`               | Code after a block terminator that is never reached          |
| [`control/inactive`](@ref diagnostic/reference/control/inactive)                                         | `Hint`                | `JETLS/live`               | Code excluded by `@static` in the current environment        |
| [`control/unused-label`](@ref diagnostic/reference/control/unused-label)                                 | `Information`         | `JETLS/live`               | Labels that no `@goto` jumps to                              |
| [`control/non-bool-cond`](@ref diagnostic/reference/control/non-bool-cond)                               | `Warning`             | `JETLS/save`               | Non-boolean value used in boolean context                    |
| [`call/no-method`](@ref diagnostic/reference/call/no-method)                                             | `Warning`             | `JETLS/save`               | No matching method found for function calls                  |
| [`call/ambiguous-method`](@ref diagnostic/reference/call/ambiguous-method)                               | `Warning`             | `JETLS/save`               | Calls with several applicable methods and no unique match    |
| [`call/invalid-invoke`](@ref diagnostic/reference/call/invalid-invoke)                                   | `Warning`             | `JETLS/save`               | Invalid signature or argument types for `invoke`             |
| [`call/keyword/missing`](@ref diagnostic/reference/call/keyword/missing)                                 | `Warning`             | `JETLS/save`               | Missing required keyword argument                            |
| [`call/keyword/unsupported`](@ref diagnostic/reference/call/keyword/unsupported)                         | `Warning`             | `JETLS/save`               | Keyword arguments the method does not accept                 |
| [`call/keyword/type-mismatch`](@ref diagnostic/reference/call/keyword/type-mismatch)                     | `Warning`             | `JETLS/save`               | Keyword argument value type mismatch                         |
| [`type-assertion/failure`](@ref diagnostic/reference/type-assertion/failure)                             | `Warning`             | `JETLS/save`               | Type assertion failures                                      |
| [`field/read/missing`](@ref diagnostic/reference/field/read/missing)                                     | `Warning`             | `JETLS/save`               | Reads of non-existent struct fields                          |
| [`field/write/missing`](@ref diagnostic/reference/field/write/missing)                                   | `Warning`             | `JETLS/save`               | Writes to non-existent struct fields                         |
| [`field/write/readonly`](@ref diagnostic/reference/field/write/readonly)                                 | `Warning`             | `JETLS/save`               | Writes to fields that cannot be changed                      |
| [`index/read/bounds`](@ref diagnostic/reference/index/read/bounds)                                       | `Warning`             | `JETLS/save`               | Out-of-bounds field access by index                          |
| [`deprecation/binding`](@ref diagnostic/reference/deprecation/binding)                                   | `Information`         | `JETLS/live`               | Accesses to deprecated global bindings                       |
| [`deprecation/method`](@ref diagnostic/reference/deprecation/method)                                     | `Information`         | `JETLS/live`, `JETLS/save` | Uses of functions or methods deprecated with `@deprecate`    |
| [`test/failure`](@ref diagnostic/reference/test/failure)                                                 | `Error`               | `JETLS/extra`              | Test failures from TestRunner integration                    |
| [`test/always-failing`](@ref diagnostic/reference/test/always-failing)                                   | `Warning`             | `JETLS/save`               | `@test` or `@test_throws` that always fails                  |
| [`config/deprecated-key`](@ref diagnostic/reference/config/deprecated-key)                               | `Warning`             | `JETLS/extra`              | Deprecated keys in `.JETLSConfig.toml`                       |
| [`config/deprecated-value`](@ref diagnostic/reference/config/deprecated-value)                           | `Warning`             | `JETLS/extra`              | Deprecated values in `.JETLSConfig.toml`                     |
| [`directive/invalid`](@ref diagnostic/reference/directive/invalid)                                       | `Warning`             | `JETLS/live`               | Invalid or misplaced diagnostic directives                   |
| [`directive/unfulfilled`](@ref diagnostic/reference/directive/unfulfilled)                               | `Warning`             | `JETLS/live`, `JETLS/save` | Unfulfilled `expect-*` diagnostic directives                 |
| [`directive/unused`](@ref diagnostic/reference/directive/unused)                                         | `Information`         | `JETLS/live`, `JETLS/save` | `disable-*` diagnostic directives that suppress nothing      |

Up to the [2026-12-12](@ref 2026-12-12) release, diagnostic codes were named
after the analysis stage that reported them; see
[Legacy codes](@ref diagnostic/legacy-codes) for how those codes map to the
ones above.

## [Severity levels](@id diagnostic/severity)

Each diagnostic has a severity level that indicates how serious the issue is.
JETLS supports four severity levels defined by the [LSP specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnosticSeverity):

- **`Error`** (`1`): invalid code that cannot be compiled or loaded
  (e.g. syntax errors, lowering errors)
- **`Warning`** (`2`): code that is likely a bug
  (e.g. undefined variables, type mismatches)
- **`Information`** (`3`): valid code that is probably unintentional
  (e.g. unused bindings, unreachable code)
- **`Hint`** (`4`): stylistic suggestions where the code works as
  intended but could be written more cleanly
  (e.g. unsorted import names)

The LSP specification does not prescribe how clients should render
each severity level, so the actual display varies by editor. In
practice, most editors display `Error`, `Warning`, and `Information`
with color-coded underlines (red, yellow, blue) and gutter markers,
while `Hint` is typically rendered with a more subtle indicator such as faded
text or an ellipsis (`...`).[^vscode_severity]

[^vscode_severity]: VS Code, which serves as the de facto reference for LSP
    client behavior, follows these conventions.
    In VS Code, `Hint` diagnostics are not listed in the Problems Panel.

You can change the severity of any diagnostic by
[configuring diagnostics](@ref diagnostic/configuring).
Additionally, JETLS supports disabling diagnostics entirely using the special
severity value `"off"` (or `0`).

## [Sources and analysis stages](@id diagnostic/source)

JETLS analyzes your code in several stages to balance analysis accuracy with
response latency: lightweight checks run as you edit for immediate feedback,
while deeper analysis runs when you open or save a file to avoid excessive
resource consumption. Each diagnostic has a `source` field that tells which
group of stages reported it, and thus when it updates. Some editors also allow
filtering diagnostics by source.

JETLS uses three diagnostic sources:

- **`JETLS/live`**: The diagnostics of [live analysis](@ref analysis/live),
  that is, [parsing](@ref diagnostic/stage/parsing) and
  [lowering](@ref diagnostic/stage/lowering), which update as you edit without
  requiring a file save. Open files are updated whenever their contents
  change, and unopened files (when
  [`diagnostic.all_files`](@ref config/diagnostic/all_files) is enabled)
  whenever their diagnostics may have changed, such as after an edit in a
  related file.
- **`JETLS/save`**: The diagnostics of [full analysis](@ref analysis/full),
  that is, [code loading](@ref diagnostic/stage/code-loading) and
  [type inference](@ref diagnostic/stage/inference), which run when you open or
  save a file, or a file changes on disk (see
  [When full analysis runs](@ref analysis/full/timing)), and require loading
  your code.
- **`JETLS/extra`**: The diagnostics of the stages other than the analysis of
  your code: [configuration checks](@ref diagnostic/stage/config) and
  [test execution](@ref diagnostic/stage/test-execution).

Live analysis and full analysis are two cooperating layers rather than a single
linear pipeline. Code-loading errors limit type inference and may leave live
analysis without a complete module context; context-independent live checks
remain available. See [Analysis](@ref analysis) for how the layers work
together.

The following table summarizes the stages:

| Stage                                                  | Powered by                               | Source        | Runs                        | Depends on                                                                                                             |
| ------------------------------------------------------ | ---------------------------------------- | ------------- | --------------------------- | ---------------------------------------------------------------------------------------------------------------------- |
| [Parsing](@ref diagnostic/stage/parsing)               | JuliaSyntax.jl                           | `JETLS/live`  | as you edit                 | —                                                                                                                      |
| [Lowering](@ref diagnostic/stage/lowering)             | JuliaLowering.jl                         | `JETLS/live`  | as you edit                 | [parsing](@ref diagnostic/stage/parsing), [code loading](@ref diagnostic/stage/code-loading)[^code_loading_dependency] |
| [Code loading](@ref diagnostic/stage/code-loading)     | JuliaInterpreter.jl, LoweredCodeUtils.jl | `JETLS/save`  | on open and save            | [parsing](@ref diagnostic/stage/parsing)                                                                               |
| [Type inference](@ref diagnostic/stage/inference)      | JET.jl                                   | `JETLS/save`  | on open and save            | [code loading](@ref diagnostic/stage/code-loading)                                                                     |
| [Configuration checks](@ref diagnostic/stage/config)   | JETLS                                    | `JETLS/extra` | on startup and file changes | —                                                                                                                      |
| [Test execution](@ref diagnostic/stage/test-execution) | TestRunner.jl                            | `JETLS/extra` | when you run tests          | —                                                                                                                      |

Parsing and lowering report byte-precise source ranges, and configuration
checks report at the keys they concern. Type inference reports byte-precise
source ranges on Julia 1.14 and later, and line granularity on earlier versions
and for most code within macro calls. Code loading and test execution report at
line granularity.

The rest of this section describes each stage: what it analyzes, what it
depends on, and which diagnostics it reports.

### [Parsing](@id diagnostic/stage/parsing)

[JuliaSyntax.jl](https://github.com/JuliaLang/julia/tree/master/JuliaSyntax)
parses your source text into syntax trees. It runs on every edit without
executing your code. Because every later stage builds on the parse result,
unparsable code yields only parse errors. Syntax warnings, by contrast, do not
prevent the later stages from analyzing the code.

This stage reports the [`syntax/*`](@ref diagnostic/reference/syntax)
diagnostics, and the [`directive/invalid`](@ref diagnostic/reference/directive/invalid)
diagnostics of [comment directives](@ref diagnostic/configuring/comment-directives).

### [Lowering](@id diagnostic/stage/lowering)

[JuliaLowering.jl](https://github.com/JuliaLang/julia/tree/master/JuliaLowering)
lowers the parsed syntax tree into the intermediate representation JETLS
analyzes.
Lowering relies on binding and scope information, not types, so it flags
undefined or unused variables, unreachable code, and the like — but not
type-level problems, which require [type inference](@ref diagnostic/stage/inference).
Macro expansion can execute macro code. Most checks are self-contained, but
macro expansion and global-name resolution need a module context, so they
additionally depend on
[code loading](@ref diagnostic/stage/code-loading)[^code_loading_dependency].

This stage reports the [`lowering/*`](@ref diagnostic/reference/lowering),
[`binding/*`](@ref diagnostic/reference/binding),
[`import/*`](@ref diagnostic/reference/import),
[`docstring/*`](@ref diagnostic/reference/docstring), and
[`deprecation/*`](@ref diagnostic/reference/deprecation) diagnostics, and the
[`control/*`](@ref diagnostic/reference/control) diagnostics other than
[`control/non-bool-cond`](@ref diagnostic/reference/control/non-bool-cond).
Type inference reports
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global) and
[`deprecation/method`](@ref diagnostic/reference/deprecation/method) as well.

[^code_loading_dependency]:
    The [`lowering/macro-expansion-error`](@ref diagnostic/reference/lowering/macro-expansion-error),
    [`binding/undef/global`](@ref diagnostic/reference/binding/undef/global),
    [`binding/undef/export`](@ref diagnostic/reference/binding/undef/export),
    [`binding/undef/import`](@ref diagnostic/reference/binding/undef/import),
    [`deprecation/binding`](@ref diagnostic/reference/deprecation/binding), and
    [`deprecation/method`](@ref diagnostic/reference/deprecation/method)
    checks are reported only after a full analysis has established that context,
    which JETLS refreshes diagnostics to pick up. See [Live analysis](@ref analysis/live)
    for details, and [Files without full analysis](@ref analysis/live/fallback)
    for files that full analysis does not cover.

### [Code loading](@id diagnostic/stage/code-loading)

[JuliaInterpreter.jl](https://github.com/JuliaDebug/JuliaInterpreter.jl) and
[LoweredCodeUtils.jl](https://github.com/JuliaDebug/LoweredCodeUtils.jl) load
your code as the first step of [full analysis](@ref analysis/full).
Loading stops at the first [top-level error](@ref diagnostic/reference/code-loading/error),
and code after it is not analyzed.

This stage reports the [`code-loading/*`](@ref diagnostic/reference/code-loading)
and [`definition/*`](@ref diagnostic/reference/definition) diagnostics.

### [Type inference](@id diagnostic/stage/inference)

[JET.jl](https://github.com/aviatesk/JET.jl) runs type inference over your
loaded code as the second step of [full analysis](@ref analysis/full).
Inference only covers code that loaded successfully: after a
[`code-loading/error`](@ref diagnostic/reference/code-loading/error)
(e.g. a missing dependency), JETLS skips inference of method bodies entirely and
reports the diagnostics of this stage only for top-level code before the error.
See [How loaded code is inferred](@ref analysis/full/inference) for the code that
inference reaches.

Most diagnostics of this stage correspond to errors that your code would raise
at runtime, which JET detects before the code runs. This stage reports the
[`call/*`](@ref diagnostic/reference/call),
[`type-assertion/*`](@ref diagnostic/reference/type-assertion),
[`field/*`](@ref diagnostic/reference/field), and
[`index/*`](@ref diagnostic/reference/index) diagnostics,
[`control/non-bool-cond`](@ref diagnostic/reference/control/non-bool-cond),
[`test/always-failing`](@ref diagnostic/reference/test/always-failing), and,
along with lowering,
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global) and
[`deprecation/method`](@ref diagnostic/reference/deprecation/method).

### [Configuration checks](@id diagnostic/stage/config)

JETLS checks the [`.JETLSConfig.toml`](@ref config) file at the workspace root,
reporting issues at the keys they concern.
They are reported when the server starts, and are updated as you edit the file
while it is open in the editor, or when the file changes on disk otherwise.
Not all clients synchronize TOML files with JETLS, though. With such a client,
JETLS sees the file as unopened, so its diagnostics update only when the file
changes on disk, such as when you save it.
Whenever JETLS sees the file as unopened, its diagnostics are reported only if
[`diagnostic.all_files`](@ref config/diagnostic/all_files) is enabled.

This stage reports the [`config/*`](@ref diagnostic/reference/config)
diagnostics.

### [Test execution](@id diagnostic/stage/test-execution)

[TestRunner.jl](https://github.com/aviatesk/JETLS.jl/tree/master/TestRunner) runs your tests via
the [TestRunner integration](@ref testrunner), reporting failures. Unlike the
other stages, it runs only when you trigger it manually, not automatically on
edit or save.

This stage reports [`test/failure`](@ref diagnostic/reference/test/failure).

## [Reference](@id diagnostic/reference)

This section provides detailed explanations for each diagnostic code, grouped
by domain. Each domain starts by naming the
[analysis stages](@ref diagnostic/source) that report its diagnostics, which
determine their source. For every diagnostic, you'll find:

- Its default severity level
- A description of what the diagnostic detects
- Code examples demonstrating when the diagnostic is reported, displayed with
  the diagnostics that JETLS reports for them where possible; hover over a
  diagnostic to see its full message, related information, and quick fixes

The table in [Codes](@ref diagnostic/code) summarizes the default severity and
source of every diagnostic.

### [Syntax diagnostic (`syntax/*`)](@id diagnostic/reference/syntax)

Syntax diagnostics come from JuliaSyntax.jl's parser (see
[Parsing](@ref diagnostic/stage/parsing)).

#### [Syntax parse error (`syntax/parse-error`)](@id diagnostic/reference/syntax/parse-error)

**Default severity**: `Error`

Syntax parsing errors detected by JuliaSyntax.jl. These indicate invalid Julia
syntax that prevents the code from being parsed.

Example:

```@diagnostics; codes = ["syntax/parse-error"]
function parse_error(x)
    println(x
end
```

#### [Syntax parse warning (`syntax/parse-warning`)](@id diagnostic/reference/syntax/parse-warning)

**Default severity**: `Warning`

Syntax warnings detected by JuliaSyntax.jl. These indicate code that parses
but is likely unintended or written in a discouraged form, such as redundant
parentheses or quoting. Unlike
[`syntax/parse-error`](@ref diagnostic/reference/syntax/parse-error), they do
not prevent the code from being analyzed further.

Example:

```@diagnostics; codes = ["syntax/parse-warning"]
import Base: (sin)
```

### [Lowering diagnostic (`lowering/*`)](@id diagnostic/reference/lowering)

Lowering diagnostics report code that lowering cannot process (see
[Lowering](@ref diagnostic/stage/lowering)).

#### [Lowering error (`lowering/error`)](@id diagnostic/reference/lowering/error)

**Default severity**: `Error`

General lowering errors that don't fit into more specific categories.

Examples:

```@diagnostics; codes = ["lowering/error"]
macro lowering_error(x)
    $(x)
end

function unresolved_goto()
    @label retry
    inner = () -> @goto retry  # `@goto` cannot cross function boundaries
    inner()
end
```

#### [Macro expansion error (`lowering/macro-expansion-error`)](@id diagnostic/reference/lowering/macro-expansion-error)

**Default severity**: `Error` or `Warning` (see below)

Issues detected during macro expansion. The macro name being unresolved
or a macro body throwing surfaces as `Error` severity:

```@diagnostics; codes = ["lowering/macro-expansion-error"]
function macro_expand_error()
    @undefined_macro ex
end
```

```@diagnostics; codes = ["lowering/macro-expansion-error"]
macro myinline(ex)
    Meta.isexpr(ex, :function) || error("Expected long function definition")
    return :(@inline $ex)
end
@myinline callsin(x) = sin(x)
```

For a subset of Base macros (`@spawn`, `@test`, `@info`, `@testset`, ...),
JETLS provides new-style stubs that validate arguments at expansion time
and report problems via a side channel *without* aborting expansion, so
downstream analyses (undef-var, references, hover, signature help, ...)
keep running on the rest of the macrocall. The severity mirrors what
Base would do — `Error` for cases Base rejects, `Warning` for cases Base
accepts silently or only deprecates:

```@diagnostics; codes = ["lowering/macro-expansion-error"]
using Test

# Error: Base also rejects.
Threads.@spawn :badname body

@info "msg" k=1 k=2

@test x skip=true broken=true

# Warning: Base accepts silently or only deprecates.
@testset "a" "b" begin end

@testset verbose=true verbose=false begin end
```

#### [Internal lowering error (`lowering/internal-error`)](@id diagnostic/reference/lowering/internal-error)

**Default severity**: `Information`

Lowering a top-level statement failed with an internal error of
JuliaLowering.jl or JETLS, rather than with an error describing a problem in
the code. JETLS then cannot report most lowering diagnostics for the
statement, such as
[`binding/undef/local`](@ref diagnostic/reference/binding/undef/local)
and [`binding/unused/local`](@ref diagnostic/reference/binding/unused/local),
and this diagnostic tells you why they are missing.

Such an error is often caused by invalid code that JuliaLowering.jl does not
report properly yet. For example, JuliaLowering.jl currently fails this way on
a method named `_`:

```julia
_(x) = x
```

The diagnostic is shown at the code the error points to, or at the first line
of the statement when it points to none. In editors that render diagnostic
messages as Markdown, the message also includes the full error in a code
block.

This diagnostic always indicates a bug, even if the code is invalid, since
JuliaLowering.jl should then report the problem in the code instead. Please
report it at the
[JETLS.jl issue tracker](https://github.com/aviatesk/JETLS.jl/issues), along
with the full error if available, after checking that it has not been reported
yet. The full error includes the file path and the code around the error, so
remove anything you cannot share publicly.

### [Code loading diagnostic (`code-loading/*`)](@id diagnostic/reference/code-loading)

Code loading diagnostics report errors and limitations in how
[full analysis](@ref analysis/full) loads your code (see
[Code loading](@ref diagnostic/stage/code-loading)).

#### [Top-level error (`code-loading/error`)](@id diagnostic/reference/code-loading/error)

**Default severity**: `Error`

A general wrapper for errors that occur while JETLS loads and evaluates
top-level code for analysis. This code identifies the phase in which the error
occurred—top-level code loading—rather than a specific kind of error. The
diagnostic message describes the underlying error.

Common examples include:

- Package-loading failures caused by missing, uninstantiated, or unresolved
  dependencies (the most frequent cause)
- Type definition failures
- References to undefined names at the top level
- Code that cannot be lowered or whose macros fail to expand
- Other errors during module evaluation

Examples:

```@diagnostics; codes = ["code-loading/error"]
struct ToplevelError
    x::Unexisting
end
```

```@diagnostics; codes = ["code-loading/error"]
using UnexistingPkg
```

JETLS stops loading your code as soon as it encounters a top-level error, so
code after the error is not analyzed, and the diagnostics of
[type inference](@ref diagnostic/stage/inference) for method bodies will not be
available until the error is resolved. Fixing the error may reveal another one
later in the code.

!!! tip "Check the package environment"
    A common case is an error indicating that a specific dependency cannot be
    loaded from the analyzed package's environment. This can happen when the
    environment has not been instantiated, or when `Project.toml` has changed
    but `Manifest.toml` has not been resolved. Run `Pkg.instantiate()` for an
    uninstantiated environment, or `Pkg.resolve()` when the manifest is out of
    date. Finally, verify that the package can be loaded successfully in a Julia
    REPL.

#### [Missing concretization (`code-loading/missing-concretization`)](@id diagnostic/reference/code-loading/missing-concretization)

**Default severity**: `Error`

A specialized top-level error reported when JET needs the actual value of a
top-level binding while loading code for analysis, but the binding was not
concretized. This often happens when a global binding is used to define a type
or method and JET cannot determine the binding's concrete value during analysis.
As with [`code-loading/error`](@ref diagnostic/reference/code-loading/error), JETLS
does not analyze the statement that needs the value or any code after it.
This diagnostic is specific to [script analysis](@ref analysis/full/modes/script).
Package analysis uses the catch-all concretization pattern `:(x_)` and
evaluates all top-level code.

For example, suppose `scripts/random-type.jl` contains:

```@diagnostics; file = "scripts/random-type.jl", codes = ["code-loading/missing-concretization"]
RandomType = rand((Bool, Int))

struct Container
    value::RandomType
end
```

JETLS needs the actual value of `RandomType` to analyze the definition of
`Container`. Adding `const` can fix this diagnostic in some cases. However,
JETLS can treat the value of a `const` binding as concrete only when its
right-hand side can be inferred as a single concrete value. In this example,
JETLS cannot infer a single concrete result for `rand((Bool, Int))`, so use the
[`full_analysis.concretization_patterns`](@ref config/full_analysis/concretization_patterns)
configuration to allow JETLS to evaluate the assignment during full analysis.

!!! tip "Code action available"
    Use the "Create `.JETLSConfig.toml` concretization pattern for
    `RandomType`" code action. If the configuration file already exists, the
    action starts with "Add" instead. It creates or updates the configuration
    with this entry:

    ```toml
    [[full_analysis.concretization_patterns]]
    pattern = "RandomType = x_"
    path = "scripts/random-type.jl"
    ```

    The generated `path` identifies the source file containing the assignment.
    This may differ from the file containing the diagnostic when the binding is
    defined in an included file. Scoping the pattern this way prevents it from
    affecting unrelated files. Here, `x_` matches any right-hand-side
    expression. See
    [`full_analysis.concretization_patterns`](@ref config/full_analysis/concretization_patterns)
    for details, including how patterns are matched and executed.

!!! note "`UndefVarError` can be caused by missing concretization"
    `code-loading/missing-concretization` is reported when JET can track a required
    binding and determine that its concrete value is unavailable. An unevaluated
    top-level call may instead create or import bindings indirectly, for example
    through `@eval`. If JET cannot track those effects back to the call, it may
    only observe that the binding is undefined and report
    [`code-loading/error`](@ref diagnostic/reference/code-loading/error) with
    `UndefVarError`.

    For example, suppose `scripts/load-types.jl` contains:

    ```@diagnostics; file = "scripts/load-types.jl", codes = ["code-loading/error"]
    const type_name = :SomeType
    load_types() = @eval using SomeModule: $type_name
    load_types()

    struct Container
        value::SomeType
    end
    ```

    Normal Julia execution calls `load_types()` and imports `SomeType`. During
    script analysis, however, the call is not evaluated unless selected for
    concretization. Because the binding would be imported indirectly through
    `@eval`, JET cannot associate the undefined `SomeType` with the unevaluated
    call and reports the generic `code-loading/error` instead.

    In this case, manually add the pattern to `.JETLSConfig.toml`:

    ```toml
    [[full_analysis.concretization_patterns]]
    pattern = "load_types()"
    path = "scripts/load-types.jl"
    ```

#### [Concretization timeout (`code-loading/concretization-timeout`)](@id diagnostic/reference/code-loading/concretization-timeout)

**Default severity**: `Error`

Reported when concretely executing a single top-level statement exceeds the
configured time limit (10 seconds by default). JETLS stops execution there and,
as with [`code-loading/error`](@ref diagnostic/reference/code-loading/error), does not
analyze that statement or any code after it. The diagnostic includes a stack
trace when available.
This is distinct from
[`code-loading/missing-concretization`](@ref diagnostic/reference/code-loading/missing-concretization):
the code was being executed, rather than a required binding value being
unavailable.

JETLS executes top-level code when needed to load method or type definitions,
handle `@eval`, or perform in-place updates of concretized values. Configured
[concretization patterns](@ref config/full_analysis/concretization_patterns)
also select code for execution, and package analysis executes all top-level code.
During script analysis, JETLS interprets the executed code and the functions it
calls using [JuliaInterpreter.jl](https://github.com/JuliaDebug/JuliaInterpreter.jl),
so even code that finishes quickly when run normally can exceed the limit.

For example, suppose `scripts/word-lookup.jl` contains:

```julia
using Downloads

const WORDS_URL =
    "https://raw.githubusercontent.com/dwyl/english-words/master/words_alpha.txt"

let # JET stopped the concrete execution of this top-level statement after 10.0 seconds (`concretization_timeout`).
    # [...]
    # Stacktrace:
    #   [...]
    #  [18] readlines(filename::String)
    #    @ Base io.jl:727
    # (JETLS code-loading/concretization-timeout)
    path = Downloads.download(WORDS_URL; timeout=5.0)
    words = Set(readlines(path))
    global is_known_word(word::AbstractString) = word in words
end
```

`is_known_word` captures the local `words`, so JETLS must execute the whole
`let` block to load the definition. The download completes within the limit,
but the stack trace shows that the time went into `readlines`: the word list
has hundreds of thousands of lines, and reading them in the interpreter takes
longer than 10 seconds.

To run the calls in this block natively, add a
[`full_analysis.concretization_patterns`](@ref config/full_analysis/concretization_patterns)
entry matching the `let` block to `.JETLSConfig.toml` in the workspace root:

```toml
[[full_analysis.concretization_patterns]]
pattern = """
let
    path = Downloads.download(WORDS_URL; timeout=timeout_)
    body__
end
"""
path = "scripts/word-lookup.jl"
```

`timeout_` matches any timeout value and `body__` matches the remaining
statements, so the pattern keeps matching when those change. With this entry,
JETLS executes the entire `let` block, including the download, and cannot
interrupt its calls. Keep network operations bounded in the program itself, as
the `timeout` keyword does here. Package source analysis already runs calls
natively and needs no such pattern.

If the code is slow even when run natively, raise
[`full_analysis.concretization_timeout`](@ref config/full_analysis/concretization_timeout).
See its configuration reference for timing rules and limitations; disabling it
with `"inf"` risks hanging analysis indefinitely.

If the code does not terminate, for example a loop that defines methods with
`@eval` on every iteration, move the definitions out of the loop so that JETLS
analyzes the loop instead of executing it.

#### [Unsupported feature (`code-loading/unsupported-feature`)](@id diagnostic/reference/code-loading/unsupported-feature)

**Default severity**: `Warning`

Reported when JETLS loads code that uses a feature it does not support. JETLS
continues the analysis with an approximation of the code, so diagnostics for
the affected code may not match its actual behavior.

Currently, this is reported for `include` calls with a `mapexpr` function:
JETLS analyzes the included file without applying the function.

Example:

```@diagnostics-setup; workspace = "unsupported-feature", file = "generated.jl"
generated() = nothing
```

```@diagnostics; workspace = "unsupported-feature", file = "main.jl", codes = ["code-loading/unsupported-feature"]
rewrite(@nospecialize ex) = identity.(Ref{Any}(ex))
include(rewrite, "generated.jl")
```

#### [Analysis skipped (`code-loading/skipped`)](@id diagnostic/reference/code-loading/skipped)

**Default severity**: `Warning` or `Information`

Reported when full analysis skips a file, either at the top of the file or at
the `include` call that would load it. The severity depends on why the file is
skipped:

- **`Warning`**: At the top of package extension files (under a package's
  `ext` directory), since full analysis of extensions is not supported yet.
  This causes [`jetls check`](@ref cli-check) to fail by default when such
  files are passed to it.
- **`Information`**: At the top of a file under a package's `src` or `test`
  directory that no `include` from the entry file of its analysis unit
  (`src/<name>.jl` or `test/runtests.jl`) reaches. The message names the entry
  file. Such a file is often no longer used. JETLS reports this once an
  analysis of the unit completes without a
  [top-level error](@ref diagnostic/reference/code-loading/error), since an
  analysis that stops early may not reach every file the unit `include`s.
- **`Information`**: For files skipped because of
  [`analysis_overrides`](@ref init-options/analysis_overrides):
  - At the top of an excluded file. The message names the matched pattern.
  - At the top of a file of a package or its tests whose entry file
    (`src/<name>.jl` or `test/runtests.jl`) is excluded, since its analysis
    unit cannot be loaded without the entry file. The message names the entry
    file.
  - At an `include` call of an excluded file whose override sets
    `on_include = "skip"`. Full analysis continues with the rest of the
    analysis unit without loading the file, so code after the `include` that
    depends on its definitions may get false diagnostics such as
    [`binding/undef/global`](@ref diagnostic/reference/binding/undef/global).
    The diagnostic links to the excluded file as related information.

Skipped files receive no code-loading or inference diagnostics, apart from
this one. They also have no lowering diagnostics that require their module
context, such as
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global)
and [`import/unused`](@ref diagnostic/reference/import/unused)
(see [Files without full analysis](@ref analysis/live/fallback)).

!!! warning
    The reports for `analysis_overrides` exist to make its effect visible.
    Like `analysis_overrides` itself, which is provided as a temporary
    workaround, they are experimental and may be removed or changed at any
    time.

Example (`ext/MyPkgSomeDepExt.jl`):

```@diagnostics-setup; workspace = "MyPkg", file = "Project.toml"
name = "MyPkg"
uuid = "5f3c8a2e-7b1d-4e6a-9c0f-2d8b4a6e1c37"
```

```@diagnostics-setup; workspace = "MyPkg", file = "src/MyPkg.jl"
module MyPkg end
```

```@diagnostics; workspace = "MyPkg", file = "ext/MyPkgSomeDepExt.jl", codes = ["code-loading/skipped"]
module MyPkgSomeDepExt

using MyPkg, SomeDep

end
```

Example (`test/runtests.jl`, where each test file runs its own test set and
the later tests do not depend on `test/test_expensive.jl`), with the following
`.JETLSConfig.toml`:

```@diagnostics-file; workspace = "MyPkg", file = ".JETLSConfig.toml"
[[initialization_options.analysis_overrides]]
path = "test/test_expensive.jl"
on_include = "skip"
```

```@diagnostics-setup; workspace = "MyPkg", file = "test/test_basics.jl"
@test true
```

```@diagnostics-setup; workspace = "MyPkg", file = "test/test_expensive.jl"
@test true
```

```@diagnostics-setup; workspace = "MyPkg", file = "test/test_utilities.jl"
@test true
```

```@diagnostics; workspace = "MyPkg", file = "test/runtests.jl", codes = ["code-loading/skipped"]
using Test

@testset "MyPkg.jl" begin
    @testset "basics" include("test_basics.jl")
    @testset "expensive" include("test_expensive.jl")
    @testset "utilities" include("test_utilities.jl")
end
```

#### [Analysis stopped (`code-loading/stopped`)](@id diagnostic/reference/code-loading/stopped)

**Default severity**: `Warning`

Reported at an `include` call when full analysis reaches a file excluded by
[`analysis_overrides`](@ref init-options/analysis_overrides) with
`on_include = "stop"` (the default). Full analysis stops the whole analysis
unit before loading the file, rather than skipping the include and continuing
with missing definitions. The diagnostic links to the excluded file as related
information.

Code after that point and method bodies are not analyzed. Diagnostics from
top-level code before it are kept, and other analysis units are unaffected.
Hiding this warning does not resume analysis; set `on_include = "skip"` for
the override to continue the analysis instead (see
[`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)).
Since its default severity is `Warning`, it causes
[`jetls check`](@ref cli-check) to fail by default.

!!! warning
    This diagnostic exists to make the effect of
    [`analysis_overrides`](@ref init-options/analysis_overrides) visible.
    Like `analysis_overrides` itself, which is provided as a temporary
    workaround, it is experimental and may be removed or changed at any time.

Example (`main.jl`), with the following `.JETLSConfig.toml`:

```@diagnostics-file; workspace = "analysis-stopped", file = ".JETLSConfig.toml"
[[initialization_options.analysis_overrides]]
path = "generated.jl"
```

```@diagnostics; workspace = "analysis-stopped", file = "main.jl", codes = ["code-loading/stopped"]
include("generated.jl")
```

### [Definition diagnostic (`definition/*`)](@id diagnostic/reference/definition)

Definition diagnostics report problems with the methods and types that your
code defines, found as full analysis loads your code (see
[Code loading](@ref diagnostic/stage/code-loading)).

#### [Method overwrite (`definition/method-overwrite`)](@id diagnostic/reference/definition/method-overwrite)

**Default severity**: `Warning`

Reported when a method with the same signature is defined multiple times within
a package. This typically indicates an unintentional redefinition that
overwrites the previous method.

Example:

```@diagnostics; codes = ["definition/method-overwrite"]
function duplicate(x::Int)
    return x + 1
end

function duplicate(x::Int, y::Int=2)
    return x + y
end
```

The diagnostic includes a link to the original definition location via
`relatedInformation`, making it easy to navigate to the first definition.

#### [Abstract field type (`definition/abstract-field`)](@id diagnostic/reference/definition/abstract-field)

**Default severity**: `Hint`

Reported when a struct field has an abstract type, which can cause performance
issues due to type instability. Storing values in abstractly-typed fields
often prevents the compiler from generating optimized code.
Since abstract fields are often intentional, this diagnostic is reported as a
hint by default; raise its severity with
[pattern-based configuration](@ref config/diagnostic/patterns) to make it more
prominent.

Example:

```@diagnostics; codes = ["definition/abstract-field"]
struct MyStruct
    xs::Vector{Integer}
end

struct AnotherStruct
    data::AbstractVector{Int}
end
```

To fix this, use concrete types or parameterize your struct:

```@diagnostics; absent_codes = ["definition/abstract-field"]
struct MyStruct
    xs::Vector{Int}  # Concrete element type
end

struct AnotherStruct{T<:AbstractVector{Int}}
    data::T  # Parameterized field allows concrete types
end
```

!!! tip
    If you intentionally use abstract field types (e.g., in cases where data
    types are inherently only known at runtime[^nospecialize_tip]),
    you can suppress this diagnostic using [pattern-based configuration](@ref config/diagnostic/patterns):
    ```toml
    [[diagnostic.patterns]]
    pattern = "`MyStruct` has abstract field `.*`"
    match_by = "message"
    match_type = "regex"
    severity = "off"
    ```
    Note that diagnostic messages may change in any JETLS release, so this
    pattern may need updating after upgrading JETLS.

[^nospecialize_tip]: For such cases, you can add `@nospecialize` to the use-site methods to allow them to handle abstract data types while avoiding excessive compilation.

### [Binding diagnostic (`binding/*`)](@id diagnostic/reference/binding)

Binding diagnostics report problems with the names that your code defines and
refers to, such as undefined or unused variables.
[Lowering](@ref diagnostic/stage/lowering) reports them as you edit, and
[type inference](@ref diagnostic/stage/inference) reports
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global) as
well.

#### [Undefined global variable (`binding/undef/global`)](@id diagnostic/reference/binding/undef/global)

**Default severity**: `Warning`

References to undefined global variables. Julia raises an `UndefVarError` at
runtime when such a reference is evaluated.

[Lowering](@ref diagnostic/stage/lowering) reports simple references to
undefined global variables at exact ranges as you edit (source: `JETLS/live`):

```@diagnostics; codes = ["binding/undef/global"]
function undef_global_var()
    ret = sin(undefined_var)
    return ret
end
```

[Type inference](@ref diagnostic/stage/inference) reports more cases when you
save, including qualified references like `Base.undefvar` (source:
`JETLS/save`):

```@diagnostics; codes = ["binding/undef/global"]
function undef_global_var(x)
    Base.Math.sinkernel(x)
end
```

To avoid reporting the same problem twice, type inference does not report an
undefined variable that lowering reports in the same file when full analysis
completes. A [diagnostic pattern](@ref config/diagnostic/patterns) that matches
this code applies to the diagnostics of both. To configure those of lowering
alone, match the legacy code `lowering/undef-global-var` instead (see
[Legacy codes](@ref diagnostic/legacy-codes)): when such a pattern turns them
off or makes them less severe than those of type inference, type inference
reports the variables again.

#### [Undefined local variable (`binding/undef/local`)](@id diagnostic/reference/binding/undef/local)

**Default severity**: `Warning` or `Information`

References to local variables that may be used before being defined. This
diagnostic provides immediate feedback based on CFG-aware analysis on lowered
code.

The severity depends on the certainty of the undefined usage:
- **`Warning`**: The variable is definitely used before any assignment (strict
  undef - guaranteed `UndefVarError` at runtime)
- **`Information`**: The variable may be undefined depending on control flow
  (e.g., assigned only in one branch of an `if` statement)

Examples:

```@diagnostics; codes = ["binding/undef/local"]
function strict_undef()
    println(x)
    x = 1
    return x
end

function maybe_undef(cond)
    if cond
        y = 1
    end
    return y
end
```

The diagnostic is reported at the first use location, with `relatedInformation`
pointing to definition sites to help understand the control flow.

!!! tip "Workaround: Using `@isdefined` guard"
    When a variable is conditionally assigned, you can rewrite the program logic
    using `@isdefined` so that the compiler can track the definedness:
    ```@diagnostics; absent_codes = ["binding/undef/local"]
    function guarded(cond)
        if cond
            y = 42
        end
        if @isdefined(y)
            return sin(y)  # No diagnostic: compiler knows `y` is defined here
        end
    end
    ```

!!! note "Correlated condition analysis"
    The analysis recognizes correlated conditions: if a variable is assigned
    under a condition and later used under the same condition, no diagnostic
    is emitted. This works with simple variables, `&&` chains, and nested
    `if` blocks:
    ```@diagnostics; absent_codes = ["binding/undef/local"]
    function correlated(cond)
        if cond
            y = 42
        end
        if cond
            return sin(y)  # No diagnostic: analysis tracks that `cond`
                           # is the same in both branches
        end
    end
    ```
    This is limited to conditions that are simple local variables or `&&`
    chains of local variables (e.g. `if x && z`). Compound expressions
    like `if x > 0` are not tracked as correlated conditions:
    ```@diagnostics; codes = ["binding/undef/local"]
    function compound_condition(x)
        if x > 0
            y = sin(x)
        end
        if x > 0
            return cos(y)
        end
    end
    ```
    To make such conditions correlated, assign the result of the compound
    expression to a local variable and use it as the conditions:
    ```@diagnostics; absent_codes = ["binding/undef/local"]
    function compound_condition(x)
        positive = x > 0
        if positive
            y = sin(x)
        end
        if positive
            return cos(y)  # No diagnostic: both branches check `positive`
        end
    end
    ```

!!! tip "Workaround: Using `@assert @isdefined` as a hint"
    There are cases where you know a variable is always defined at a
    certain point, but the analysis cannot prove it. This includes
    different conditions that are correlated at runtime (e.g. `x > 1`
    implies `x > 0`), complex control flow, or general runtime invariants
    that the compiler cannot figure out statically. In such cases, you can
    use `@assert @isdefined(var) "..."` as a hint:
    ```@diagnostics; absent_codes = ["binding/undef/local"]
    function implied_condition(x)
        if x > 0
            y = sin(x)
        end
        if x > 1
            @assert @isdefined(y) "compiler hint"
            return cos(y)  # No diagnostic after the assertion
        end
    end
    ```
    This hint allows the compiler to avoid generating unnecessary
    `UndefVarError` handling code, and also serves as documentation
    that you've verified the variable is defined at this point.

!!! tip "Noreturn functions as guards"
    Calls to `throw`, `error`, `rethrow`, and `exit` are recognized
    as noreturn. If an else branch calls one of these, the analysis
    knows code after the branch can only be reached when the variable
    is defined:
    ```@diagnostics; absent_codes = ["binding/undef/local"]
    function guarded(x)
        if x > 0
            y = x
        else
            error("x must be positive")
        end
        return sin(y)  # No diagnostic: error() guarantees y is defined
    end
    ```
    See the [caveat on noreturn functions](@ref diagnostic/reference/control/unreachable)
    in the unreachable code section for limitations.

#### [Undefined export (`binding/undef/export`)](@id diagnostic/reference/binding/undef/export)

**Default severity**: `Warning`

Names listed in `export` or `public` statements that the module does not
define, which are often typos. Julia accepts such statements when it loads the
module, but code using the module throws an `UndefVarError` when it accesses
such a name.

Example:

```@diagnostics; codes = ["binding/undef/export"]
module UndefExport
export greet, greeet
public farewell, farwell

greet() = "Hello"
farewell() = "Goodbye"
end
```

An `export` or `public` statement nested in another expression, such as a
branch of `if` or `@static if`, is checked only when
[full analysis](@ref analysis/full) has run it, i.e. only where the branch is
taken:

```julia
module PlatformAPI
export handle          # checked on every platform

if Sys.iswindows()
    export win_handle  # checked only on Windows
end
end
```

!!! tip "Code action available"
    Use the "Remove from export list" or "Remove from public list" code action
    to delete the name. If it's the only name in the statement, the entire
    statement is removed.

#### [Undefined import (`binding/undef/import`)](@id diagnostic/reference/binding/undef/import)

**Default severity**: `Warning`

Names that `import` or `using` statements import from a module that does not
define them, which are often typos. Julia only warns when it runs such a
statement, and code using the name throws an `UndefVarError`, which
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global)
reports at each use.

Example:

```@diagnostics; codes = ["binding/undef/import", "binding/undef/global"]
module UndefImport
using Base: sinn

f(x) = sinn(x)
end
```

A name that the module defines only after the statement runs is not reported,
e.g. a function that a submodule imports from its parent module before the
parent module defines it:

> `defined-later.jl`
```@diagnostics; workspace = "undef-import", file = "defined-later.jl", absent_codes = ["binding/undef/import", "binding/undef/global"]
module Shapes
module Render
using ..Shapes: area
describe(shape) = "area: $(area(shape))"
end

area(side) = side^2
end

println(Shapes.Render.describe(3))
```

Julia warns about it as well, but the code works, since the import refers to
the binding `Shapes.area` itself, which is defined by the time `describe`
calls it:

> `julia defined-later.jl`
```@diagnostics-run; workspace = "undef-import", file = "defined-later.jl"
```

An `import` or `using` statement nested in another expression, such as a
branch of `if` or `@static if`, is checked only when
[full analysis](@ref analysis/full) has run it, i.e. only where the branch is
taken:

```julia
module Compat
using Base: sin           # checked on every Julia version

@static if VERSION ≥ v"1.14"
    using Base: new_api   # checked only on Julia 1.14 and later
end
end
```

!!! tip "Code action available"
    Use the "Remove undefined import" code action to delete the name. If it's
    the only name in the statement, the entire statement is removed.

#### [Ambiguous soft scope (`binding/ambiguous-soft-scope`)](@id diagnostic/reference/binding/ambiguous-soft-scope)

**Default severity**: `Warning`

Reported when a variable is assigned inside a `for`, `while`, or
`try`/`catch` block at the top level of a file, and a global variable
with the same name already exists[^on_soft_scope]. This assignment is
ambiguous because it behaves differently depending on where the code
runs:
- In the REPL or notebooks: assigns to the existing global
- In a file: creates a new local variable, leaving the global
  unchanged

[^on_soft_scope]: See
    [On Soft Scope](https://docs.julialang.org/en/v1/manual/variables-and-scoping/#on-soft-scope)
    in the Julia manual.

Example ([A Common Confusion](https://docs.julialang.org/en/v1/manual/variables-and-scoping/#A-Common-Confusion-2479cb3548c466db) adapted from the Julia manual):

> `ambiguous-scope.jl`
```@diagnostics; workspace = "ambiguous-scope", file = "ambiguous-scope.jl", codes = ["binding/ambiguous-soft-scope", "binding/undef/local"]
# Print the numbers 1 through 5
global i = 0
while i < 5
    i += 1
    println(i)
end
```

This diagnostic matches the warning that Julia itself emits at runtime.
Running the example above as a file produces:

> `julia ambiguous-scope.jl`
```@diagnostics-run; workspace = "ambiguous-scope", file = "ambiguous-scope.jl"
```

!!! note "Why is `binding/undef/local` also reported?"
    Since `i += 1` desugars to `i = i + 1`, the new local `i` is read
    before being assigned, which also triggers
    [`binding/undef/local`](@ref diagnostic/reference/binding/undef/local)
    and causes the `UndefVarError` shown above at runtime.

!!! tip "Code actions available"
    Two quick fixes are offered: "Insert `global i` declaration" (preferred)
    to assign to the existing global, and "Insert `local i` declaration" to
    explicitly mark the variable as local and suppress the warning.

!!! note "Notebook mode"
    This diagnostic is suppressed for [notebooks](@ref notebook), where soft
    scope semantics are enabled (matching REPL behavior).

#### [Captured boxed variable (`binding/captured-box`)](@id diagnostic/reference/binding/captured-box)

**Default severity**: `Information`

Reported when a variable is captured by a closure and requires "boxing" due to
being assigned multiple times. Captured boxed variables are stored in heap-allocated
containers (a.k.a. `Core.Box`), which can cause type instability and hinder
compiler optimizations.[^performance_tip]

[^performance_tip]:
    For detailed information about how captured variables affect performance,
    see Julia's [Performance Tips on captured variables](https://docs.julialang.org/en/v1/manual/performance-tips/#man-performance-captured).

Example:
```@diagnostics; codes = ["binding/captured-box"]
function captured_variable()
    x = 1
    f = () -> println(x)
    x = 2  # `x` is reassigned after capture
    return f
end
```

The diagnostic includes `relatedInformation` showing where the variable is
captured by closures and where else it is assigned:
```@diagnostics; codes = ["binding/captured-box"]
function multi_capture()
    x = 1
    f = () -> println(x)
    g = () -> println(x + 1)
    x = 2
    return f, g
end
```

Variables captured by closures but assigned only once before closure definition
do not require boxing and are not reported:
```@diagnostics; absent_codes = ["binding/captured-box"]
function not_boxed()
    x = 1
    f = () -> x  # OK: `x` is only assigned once
    return f
end
```

!!! tip "Workaround"
    When you need to capture a variable that changes, consider using a `let` block:
    ```@diagnostics; absent_codes = ["binding/captured-box"]
    function with_let()
        x = 1
        f = let x = x
            () -> x  # Captures the value of `x` at this point
        end
        x = 2
        return f()  # Returns 1, not 2
    end
    ```

    or a mutable container like `Ref` to avoid direct assignment to the captured
    variable:
    ```@diagnostics; absent_codes = ["binding/captured-box"]
    function with_mut()
        x = Ref(1)
        f = () -> x[]
        x[] = 2
        return f()
    end
    ```

!!! warning "Box optimization difference from the flisp lowerer"
    The generation of captured boxes is an implementation detail of the code
    lowerer ([JuliaLowering.jl](https://github.com/JuliaLang/julia/tree/master/JuliaLowering))
    used internally by JETLS, and the conditions under which captured boxes are
    created may change in the future. The control flow dominance analysis used
    for captured variable detection in the current JuliaLowering.jl is quite
    primitive, so captured boxes may occur even when programmers don't expect
    them. Also note that the cases where the flisp lowerer (a.k.a. `code_lowered`)
    generates `Core.Box` do not necessarily match the cases where JETLS reports
    captured boxes.

#### [Unconstrained static parameter (`binding/static-param/unconstrained`)](@id diagnostic/reference/binding/static-param/unconstrained)

**Default severity**: `Warning`

Static parameters that are declared by a method but do not appear in the type
of any function parameter. Such a type variable cannot be deduced when the
method is called and may be undefined when the method body or return type
annotation refers to it. This mirrors the warning Julia itself prints when
evaluating such a method definition.

Example:

```@diagnostics; codes = ["binding/static-param/unconstrained"]
f(::T) where {T,S} = S
```

This diagnostic is about whether the type variable can be deduced at the call
site, not whether the static parameter is referenced in the method body. A
static parameter that appears in a function parameter type is not reported,
even if the body does not use it:

```@diagnostics; absent_codes = ["binding/static-param/unconstrained"]
f(::T) where T = nothing  # OK: `T` appears in a function parameter type
```

Bounds on constrained type variables are also considered, but a bound reference
only constrains type variables declared earlier in the `where` clause:

```@diagnostics; codes = ["binding/static-param/unconstrained"]
f(::T) where {S,T<:S} = S  # OK: `S` constrains the dispatched type variable `T`
f(::T) where {T<:S,S} = S
```

#### [Unused argument (`binding/unused/argument`)](@id diagnostic/reference/binding/unused/argument)

**Default severity**: `Information`

Function arguments that are declared but never used in the function body.
The argument is marked with the `Unnecessary` tag.[^unnecessary_tag]

By default, arguments with names starting with `_` are not reported; see
[`allow_unused_underscore`](@ref config/diagnostic/allow_unused_underscore).

Example:

```@diagnostics; codes = ["binding/unused/argument"]
function unused_argument(x, y)
    return x + 1
end
```

!!! tip "Code action available"
    You can use the "Prefix with '_'" code action to quickly rename unused
    arguments, indicating they are intentionally unused.

#### [Unused local variable (`binding/unused/local`)](@id diagnostic/reference/binding/unused/local)

**Default severity**: `Information`

Local variables that are never used anywhere in their scope. The
variable is marked with the `Unnecessary` tag.[^unnecessary_tag]

By default, variables with names starting with `_` are not reported; see
[`allow_unused_underscore`](@ref config/diagnostic/allow_unused_underscore).

Example:

```@diagnostics; codes = ["binding/unused/local"]
function unused_local()
    x = 10
    return println(10)
end
```

When an unused local is introduced by an assignment expression that is
returned from tail position, the diagnostic explains that the local binding
is not read. For example, the function below returns the assignment
expression's value by Julia's implicit return rule, but the binding `s`
itself is not read after the assignment:

```@diagnostics; codes = ["binding/unused/local"]
function wrapped(x)
    s = "($x)"  # consider `return s` to return the binding explicitly
end
```

!!! tip "Code action available"
    Several code actions are available for this diagnostic:
    - "Prefix with '_'" to indicate the variable is intentionally unused
    - "Insert explicit return" for simple tail assignments where the
      assigned binding should be returned explicitly
    - "Delete assignment" to remove only the left-hand side (keeping the
      right-hand side expression)
    - "Delete statement" to remove the entire assignment statement
    - "Delete binding" to remove a field of `(; x, y) = row` or a binding of
      `let`, which are deleted instead of being prefixed with `_`

#### [Unused assignment (`binding/unused/assignment`)](@id diagnostic/reference/binding/unused/assignment)

**Default severity**: `Information`

Assignments to local variables whose values are never read. This
diagnostic targets individual assignments where the value is overwritten
or the function exits before the value is read. The assignment is
marked with the `Unnecessary` tag.[^unnecessary_tag]

This diagnostic does not overlap with
[`binding/unused/local`](@ref diagnostic/reference/binding/unused/local):
`binding/unused/local` reports variables that are never used anywhere, while
`binding/unused/assignment` reports specific assignments to variables that
*are* used elsewhere. For example:

```@diagnostics; codes = ["binding/unused/assignment"]
function f(x::Bool)
    if x
        z = "Hi"
        println(z)  # z is used here, so `binding/unused/local` is NOT reported
    end
    if x
        z = "Hey"   # but this assignment's value is never read → `binding/unused/assignment`
    end
    return nothing
end
```

Compare with a fully unused variable, which only triggers `binding/unused/local`:

```@diagnostics; codes = ["binding/unused/local"]
function g()
    y = 42  # y is never used anywhere → `binding/unused/local`
end
```

When the unused assignment expression is returned from tail position, the
diagnostic explains that the value is returned implicitly. For example, the
final assignment below returns the assignment expression's value, but the
binding `s` itself is not read after that assignment:

```@diagnostics; codes = ["binding/unused/assignment"]
function build_string(xs)
    s = "("
    for x in xs
        s *= x
    end
    s *= ")"
end
```

!!! tip "Code action available"
    Several code actions are available for this diagnostic:
    - "Insert explicit return" for simple tail assignments where the
      assigned binding should be returned explicitly
    - "Delete assignment" to remove only the left-hand side (keeping the
      right-hand side expression)
    - "Delete statement" to remove the entire assignment statement
    - "Delete binding" to remove a field of `(; x, y) = row`

!!! note "Closure-captured variables"
    Variables captured by closures are excluded from this analysis to
    avoid false positives, since the CFG cannot precisely model when
    closures are called.

#### [Unused global binding (`binding/unused/global`)](@id diagnostic/reference/binding/unused/global)

**Default severity**: `Information`

Reported when a package defines a global binding, such as a function, a type, a
constant, a macro, or a global variable, that is never used within the package.
Every definition of the binding, including declarations such as `function f end`
and `global x`, is marked with the `Unnecessary` tag.[^unnecessary_tag]

Example (`src/Geometry2D.jl`):

```@diagnostics-setup; workspace = "unused-global", file = "Project.toml"
name = "Geometry2D"
uuid = "3b8f2c1e-6d4a-4f7b-9e2c-5a1d8b3f7c60"
```

```@diagnostics; workspace = "unused-global", file = "src/Geometry2D.jl", codes = ["binding/unused/global"]
module Geometry2D

import Base: show

export Point, norm2

struct Point
    x::Float64
    y::Float64
end

show(io::IO, p::Point) = print(io, "Point(", p.x, ", ", p.y, ")")
Base.isless(p::Point, q::Point) = norm2(p) < norm2(q)

norm2(p::Point) = sq(p.x) + sq(p.y)
sq(x) = x * x

old_norm2(p::Point) = p.x * p.x + p.y * p.y

const ORIGIN = Point(0.0, 0.0)

function translate end
translate(p::Point, dx, dy) = Point(p.x + dx, p.y + dy)

global tolerance::Float64
tolerance = 1e-9

__init__() = @debug "Geometry2D is loaded"

(@main)(args::Vector{String}) = println(norm2(Point(parse.(Float64, args)...)))

end # module Geometry2D
```

This diagnostic scans all the source files of the package to detect usages, so
a binding is only reported when no file of the package uses it. The names
listed in `export` and `public` statements count as used, since they make up
the interface of the package, and so do the names that become public when the
package is loaded, e.g. with `@eval export $name`. The following definitions
are not reported either:

- Methods of the functions that the package does not own, such as
  `show(io::IO, p::Point)` after `import Base: show`, and `Base.isless(p::Point, q::Point)`
- `__init__`, which Julia calls when it loads the module, `main` defined with
  `@main`, and the functions defined with `Base.@ccallable`, which C code calls
- Definitions in quoted code, which may never be evaluated

A method definition qualified with the module, such as `Geometry2D.area(p::Point) = 0.0`,
adds a method rather than using the function, so it doesn't count as a usage.
Thus a function declared with `function area end` for package extensions to
add methods to is reported unless the package calls it. Mark it as `public` if
the users of the package call it.

This diagnostic is reported only for the [source files of a package](@ref analysis/full/files/package-source),
once full analysis has loaded all of them, since usages in the files that the
package does not include are not visible.

!!! warning "Limitations"
    - Usages outside the source files of the package, e.g. in its tests, its
      package extensions, or other packages, are not detected. Mark the
      bindings that are meant to be accessed from there as `public`, or turn
      off the diagnostic for them with [`diagnostic.patterns`](@ref config/diagnostic/patterns).
    - Names that the code builds at runtime are not detected as usages, e.g.
      `getglobal(@__MODULE__, Symbol("handle_", kind))`. A quoted name such as
      `:name` in `getglobal(@__MODULE__, :name)` counts as a usage of any
      binding of that name.
    - A binding used in its own definition, e.g. a recursive function that
      nothing else calls, is not reported. Neither is a binding used only by
      unused bindings, until they are removed.

### [Import diagnostic (`import/*`)](@id diagnostic/reference/import)

Import diagnostics report problems with the names listed in `import`, `using`,
`export`, and `public` statements, found by
[lowering](@ref diagnostic/stage/lowering).

#### [Unused import (`import/unused`)](@id diagnostic/reference/import/unused)

**Default severity**: `Information`

Reported when an explicitly imported name is never used within the same module
space. This diagnostic helps identify unnecessary imports that can be removed
to keep your code clean. The unused name is marked with the `Unnecessary`
tag.[^unnecessary_tag]

Example:

```@diagnostics; codes = ["import/unused"]
using Base: sin, cos

examplefunc() = sin(1.0)  # Only `sin` is used
```

The diagnostic is reported for explicit imports (`using M: name` or
`import M: name`), not for bulk imports like `using M` which bring in all
exported names.

This diagnostic scans all files within the module space to detect usages, so an
import is only reported as unused if the name is not used anywhere in your
module.

!!! tip "Code action available"
    Use the "Remove unused import" code action to delete the unused name.
    If it's the only name in the statement, the entire statement is removed.

!!! warning "Limitation"
    A name used in macro-generated code is detected when the macro body refers
    to it in a quoted expression, e.g. `sin` in `:(sin($(esc(x))))`. Usages
    that cannot be traced back to the imported binding are not detected, such
    as a name that the macro builds from a `Symbol` value, a name in an
    `esc`-ed quoted expression, or a name in the code passed to two-argument
    `@eval`. For example, in the following code, `sin`, `cos`, and `tan` are
    reported as unused even though the generated code uses them:
    ```@diagnostics; codes = ["import/unused"]
    using Base: cos,
                sin,
                tan

    macro gensincall(x)
        Expr(:call, :sin, esc(x))  # `sin` is built from a `Symbol` value
    end
    macro gencoscall(x)
        esc(:(cos($x)))            # `cos` is in an `esc`-ed quoted expression
    end
    @eval (@__MODULE__) tan(42)    # `tan` is in two-argument `@eval`
    ```

    Workarounds include putting the bindings themselves into the generated
    code instead of their names, e.g. by interpolating them:
    ```@diagnostics; absent_codes = ["import/unused"]
    using Base: cos, sin, tan

    macro gensincall(x)
        Expr(:call, sin, esc(x))   # `sin` is used here
    end
    macro gencoscall(x)
        esc(:($cos($x)))           # `cos` is used here
    end
    @eval (@__MODULE__) $tan(42)   # `tan` is used here
    ```
    or passing the binding as part of the macro argument:
    ```@diagnostics; absent_codes = ["import/unused"]
    using Base: sin

    macro gencall(ex)
        :($(esc(ex)))
    end
    @gencall sin(42)  # `sin` is used here
    ```

#### [Unsorted import names (`import/unsorted-names`)](@id diagnostic/reference/import/unsorted-names)

**Default severity**: `Hint`

Reported when names in `import`, `using`, `export`, or `public` statements are
not sorted alphabetically. This is a style diagnostic that helps maintain
consistent ordering of imports and exports.

Expected sort order:
- Case-sensitive comparison (`A` < `Z` < `a` < `z`)
- For `as` expressions like `using Foo: bar as baz`, sorted by original name
  (`bar`), not the alias
- Relative imports: dots are included in the sort key
  (`..Base` < `Base` < `Core`)

Example:

```@diagnostics; codes = ["import/unsorted-names"]
import Foo: c, a, b

export bar, @foo
```

!!! tip "Code action available"
    The "Sort import names" code action automatically fixes the ordering.
    When the sorted result exceeds 92 characters (
    [Julia's conventional maximum line length](https://docs.julialang.org/en/v1.14-dev/devdocs/contributing/formatting/#General-Formatting-Guidelines-for-Julia-code-contributions)),
    the code action wraps to multiple lines with 4-space continuation indent.

### [Docstring diagnostic (`docstring/*`)](@id diagnostic/reference/docstring)

Docstring diagnostics report problems with docstrings, found by
[lowering](@ref diagnostic/stage/lowering).

#### [Orphaned docstring (`docstring/orphaned`)](@id diagnostic/reference/docstring/orphaned)

**Default severity**: `Information`

Reported on string literals that look like docstrings but are not attached to
any definition, so they silently document nothing. Julia attaches a string
literal as a docstring only when:

- it appears at the top level, in a `module` body, in a `begin` block, or in a
  `struct` body (as a field docstring)
- the documented expression starts on the next line, without blank lines or
  comments in between (field docstrings in a `struct` body are the exception:
  they are attached to the next field even with blank lines or comments in
  between)
- it is a plain string literal, not a string macro such as `raw"..."`

Elsewhere, docstrings must be written with `@doc`, and docstrings in local
scope (e.g. in function bodies) are never attached.

Examples:

```@diagnostics; codes = ["docstring/orphaned"]
"""
    foo()
"""

foo() = nothing

@static if Sys.iswindows()
    """
        bar()
    """
    bar() = nothing
end

raw"""
    baz(path)
"""
baz(path) = nothing

function qux()
    "Python-style docstring"
    nothing
end
```

Field docstrings are also reported when the struct itself has no docstring,
since Julia then discards them[^field_docstrings]. The diagnostic is reported
on the struct name, with the discarded field docstrings listed as related
information:

```@diagnostics; codes = ["docstring/orphaned"]
struct Point
    "The x coordinate"
    x::Float64
    "The y coordinate"
    y::Float64
end
```

Documenting the struct makes the field docstrings available. Adding a docstring
later with `@doc "..." Point` does not, since Julia collects field docstrings
only from the documented struct definition. Structs wrapped by macros other than
`@kwdef` are not checked, since such macros may handle field docstrings
themselves.

[^field_docstrings]: See [JuliaLang/julia#39825](https://github.com/JuliaLang/julia/issues/39825).

Strings whose value is used, such as the last expression of a function body,
are not reported. Neither are strings in `begin` blocks passed to macros, since
macros may give them a meaning (e.g. argument names in
`ArgParse.@add_arg_table!`), nor string macro calls other than `raw"..."`,
which may have side effects (e.g. `py"..."`).

!!! tip "Code action available"
    The "Attach docstring to the following definition" code action prefixes the
    docstring with `@doc` and removes the blank lines in between as needed.
    It is not offered when comments separate the docstring from the next
    expression, since the intended target is then unclear, nor for a string at
    the start of a file or module, which usually describes the whole file.

!!! note "Notebook mode"
    Top-level strings are not reported in [notebooks](@ref notebook), where
    the last expression of a cell is displayed.

### [Control flow diagnostic (`control/*`)](@id diagnostic/reference/control)

Control flow diagnostics report code that is never run or that controls the
flow in ways that do not work. [Lowering](@ref diagnostic/stage/lowering)
reports most of them, and [type inference](@ref diagnostic/stage/inference)
reports [`control/non-bool-cond`](@ref diagnostic/reference/control/non-bool-cond).

#### [Unreachable code (`control/unreachable`)](@id diagnostic/reference/control/unreachable)

**Default severity**: `Information`

Reported when code appears after a statement that always exits the
current block, making subsequent code unreachable. The code in the
`else` block of a `try` whose body always exits is also reported. The
unreachable code is marked with the `Unnecessary` tag.[^unnecessary_tag]

Example:

```@diagnostics; codes = ["control/unreachable"]
function after_return()
    return 1
    x = 2
    y = 3
end

function all_branches_return(x)
    if x > 0
        return 1
    else
        return -1
    end
    println("unreachable")
end

function after_continue()
    for i = 1:10
        continue
        println(i)
    end
end

function after_throw()
    throw(ErrorException("error"))
    cleanup()
end

function after_error()
    error("something went wrong")
    cleanup()
end

function after_rethrow()
    try
        do_something()
    catch
        rethrow()
        println("unreachable")
    end
end

function unreachable_else()
    try
        return do_something()
    catch
        recover()
    else
        println("unreachable")
    end
end
```

!!! tip "Code action available"
    A "Delete unreachable code" quick fix is available that removes
    the unreachable region along with surrounding whitespace, from
    the end of the terminating statement to the end of the dead code.
    For an unreachable `else` block, it removes the whole `else` clause,
    including the `else` keyword.

!!! note "Caveat on noreturn functions"
    The analysis assumes that `error`, `rethrow`, and `exit` never return.
    If any loaded code adds an overload that returns normally, the analysis may
    produce incorrect results.
    Such overloading is extremely unlikely in practice, and this possibility is
    accepted as a trade-off for better diagnostics.

#### [Inactive code (`control/inactive`)](@id diagnostic/reference/control/inactive)

**Default severity**: `Hint`

Reported on `@static` branches that are not taken in the current environment.
JETLS evaluates `@static` conditions during analysis, so only the branch taken
on the analyzing machine (its OS, Julia version, etc.) is analyzed; the other
branches are excluded entirely, meaning LSP features such as diagnostics, hover,
and inlay hints are unavailable inside them. The inactive region is marked with
the `Unnecessary` tag,[^unnecessary_tag] so editors render it grayed out.

Example (analyzed on a non-Windows machine):

```@diagnostics; codes = ["control/inactive"]
function home_dir()
    @static if Sys.iswindows()
        ENV["USERPROFILE"]
    else
        ENV["HOME"]
    end
end
```

Unlike [`control/unreachable`](@ref diagnostic/reference/control/unreachable),
this does not indicate a problem: the branch is intentionally inactive here
and may be active in other environments, so no removal action is offered.

#### [Unused label (`control/unused-label`)](@id diagnostic/reference/control/unused-label)

**Default severity**: `Information`

Reported when a `@label` is declared but never referenced by any `@goto`
in the same function body. The label is marked with the `Unnecessary`
tag.[^unnecessary_tag]

Example:

```@diagnostics; codes = ["control/unused-label"]
function unused_label()
    @label spare
    return 1
end
```

Because `@goto` cannot cross function boundaries, a `@label` in an outer
function is also unused even when an inner closure references the same
name:

```@diagnostics; codes = ["control/unused-label"]
function outer()
    @label here
    inner = () -> @goto here
    inner()
end
```

!!! tip "Code action available"
    Use the "Remove unused label" code action to delete the `@label` statement.

#### [Non-boolean condition (`control/non-bool-cond`)](@id diagnostic/reference/control/non-bool-cond)

**Default severity**: `Warning`

Non-boolean values used in boolean context, such as `if` or `while` conditions.
Julia requires conditions to be strictly `Bool`; using other types will raise a
`TypeError` at runtime.

Examples:

```@diagnostics; codes = ["control/non-bool-cond"]
function non_boolean_example()
    x = 1
    if x
        return "truthy"
    end
end
```

When union-split types include non-boolean branches:

```@diagnostics; codes = ["control/non-bool-cond"]
function is_enabled(flags::Dict{String,Bool}, name::String)
    if get(flags, name, nothing)
        return true
    end
    return false
end
```

!!! note "Possibly `missing` call results"
    Calls with loosely typed arguments can be inferred to return `missing` even
    though the code rarely sees it: with `x` inferred as `Any`, `x == :flag`
    also matches `==(::Missing, ::Any)` and is inferred as `Union{Bool,Missing}`.
    Likewise, `xs == ys` for `xs::Vector{Any}` is inferred as
    `Union{Bool,Missing}` by the three-valued logic of Base, since comparing the
    elements may return `missing`.
    JETLS does not report errors caused only by such results. It still reports
    them when the argument types of the call involve `Missing`, e.g. branching
    on `xs[i] == 0` for `xs::Vector{Union{Missing,Int}}`, as well as fields
    that may be `missing`, e.g. `r.flag` for `flag::Union{Missing,Bool}`, and
    `missing` returned by functions defined outside Base, even for untyped
    arguments:

    ```@diagnostics; codes = ["control/non-bool-cond"]
    parse_flag(s::String) = s == "yes" ? true : s == "no" ? false : missing

    function use_flag(s)
        if parse_flag(s)  # reported, since `parse_flag("maybe")` is `missing`
            return 1
        end
        return 2
    end
    ```

    As a limitation, `missing` returned by a callback passed to a function of
    Base is not reported when the argument types of the call do not involve
    `Missing`, e.g. `all(parse_flag, strs)` or `all(r -> r.flag, rows)`:

    ```@diagnostics; absent_codes = ["control/non-bool-cond"]
    parse_flag(s::String) = s == "yes" ? true : s == "no" ? false : missing

    function use_flags(strs::Vector{String})
        if all(parse_flag, strs)  # not reported
            return 1
        end
        return 2
    end
    ```

    Such a result is treated as `Any` from then on, so other uses of it, e.g. passing
    it to a function that accepts neither `Bool` nor `Missing`, are not checked either.

### [Call diagnostic (`call/*`)](@id diagnostic/reference/call)

Call diagnostics report function calls that would fail at runtime with a
`MethodError`, an `UndefKeywordError`, or a `TypeError`, found by
[type inference](@ref diagnostic/stage/inference).

#### [No matching method (`call/no-method`)](@id diagnostic/reference/call/no-method)

**Default severity**: `Warning`

Function calls where no method matches the inferred argument types. Julia
raises a `MethodError` at runtime in this case.

The diagnostic explains that the function exists but has no method for the
inferred combination of argument types. It also includes up to three closest
candidates:

```@diagnostics; codes = ["call/no-method"]
sin('4')
```

When multiple union-split signatures fail to find matches, the diagnostic will
report all failed signatures:

```@diagnostics; codes = ["call/no-method"]
only_int(x::Int) = 2x

function union_split_method_error(x::Union{Int,String})
    return only_int(x)
end
```

Calls with `invoke` are reported when no method is found for the signature that
they specify, since `invoke` looks up the method for that signature instead of
the argument types:

```@diagnostics; codes = ["call/no-method"]
double(x::Int) = 2x

invoke_double(x::Int) = invoke(double, Tuple{Integer}, x)
```

#### [Ambiguous method (`call/ambiguous-method`)](@id diagnostic/reference/call/ambiguous-method)

**Default severity**: `Warning`

Function calls that several methods match without any of them being the most
specific. Julia raises a `MethodError` at runtime in this case. The diagnostic
includes the conflicting methods and, when available, a possible
disambiguating signature:

```@diagnostics; codes = ["call/ambiguous-method"]
ambiguous(x, y::Int) = x + y
ambiguous(x::Int, y) = x - y

ambiguous(1, 2)
```

Within a union-split call, ambiguous branches are reported under this code,
separately from the branches where no method matches, which are reported as
[`call/no-method`](@ref diagnostic/reference/call/no-method).

#### [Invalid `invoke` call (`call/invalid-invoke`)](@id diagnostic/reference/call/invalid-invoke)

**Default severity**: `Warning`

Calls with `invoke` whose signature argument is not a tuple type, or whose
arguments do not match that signature. Julia checks these before looking up
the method and raises a `TypeError` at runtime.

Examples:

```@diagnostics; codes = ["call/invalid-invoke"]
invoke_sin1(x::Float64) = invoke(sin, Float64, x)

invoke_sin2(x::Float64) = invoke(sin, Tuple{Int}, x)
```

This is only reported when inference can prove that the call fails, e.g. not
when an argument may match the signature for some runtime values. When the
signature is valid but no unique method is found for it, the call is reported
as [`call/no-method`](@ref diagnostic/reference/call/no-method) or
[`call/ambiguous-method`](@ref diagnostic/reference/call/ambiguous-method) instead.

#### [Missing keyword argument (`call/keyword/missing`)](@id diagnostic/reference/call/keyword/missing)

**Default severity**: `Warning`

Calls that omit a required keyword argument (a keyword declared without a
default value). Julia raises an `UndefKeywordError` at runtime in this case.

Examples:

```@diagnostics; codes = ["call/keyword/missing"]
required_keyword(pos; key) = (pos, key)

required_keyword(42)
```

To avoid false positives, this is only reported when the keyword is
statically known to be missing on every path; calls that forward keywords
dynamically (e.g. `f(; kwargs...)`) are not flagged.

#### [Unsupported keyword argument (`call/keyword/unsupported`)](@id diagnostic/reference/call/keyword/unsupported)

**Default severity**: `Warning`

Calls that pass a keyword argument that the called method does not accept.
Julia raises a `MethodError` at runtime in this case.

```@diagnostics; codes = ["call/keyword/unsupported"]
kwfunc(; kw1=nothing, kw2=nothing) = (kw1, kw2)

kwfunc(; kw3=42)
```

#### [Keyword argument type mismatch (`call/keyword/type-mismatch`)](@id diagnostic/reference/call/keyword/type-mismatch)

**Default severity**: `Warning`

Keyword arguments passed with a value whose type does not match the keyword's
declared type. Julia inserts a type assertion in the keyword sorter and raises
a `TypeError` at runtime in this case.

Examples:

```@diagnostics; codes = ["call/keyword/type-mismatch"]
typed_keyword(; key::Int=0) = key

typed_keyword(; key=1.0)
```

To avoid false positives, this is only reported when the value type can never
match the declared type; calls where the value may match for some runtime
values are not flagged.

### [Type assertion diagnostic (`type-assertion/*`)](@id diagnostic/reference/type-assertion)

Type assertion diagnostics report type assertions that would fail at runtime,
found by [type inference](@ref diagnostic/stage/inference).

#### [Type assertion failure (`type-assertion/failure`)](@id diagnostic/reference/type-assertion/failure)

**Default severity**: `Warning`

Type assertions that are guaranteed to fail. Julia raises a `TypeError` at
runtime when a value does not satisfy a type assertion like `x::T`.

Example:

```@diagnostics; codes = ["type-assertion/failure"]
let x = rand()
    o = x::Int
    o
end
```

This diagnostic is reported when inference can prove that the asserted value's
inferred type has no overlap with the asserted type. Type assertions that may
succeed for some runtime values are not reported. Type assertions to
`Union{}`, such as `getfield(x, name)::Union{}`, are not reported either, since
they are a way to tell inference that a code path does not return.

### [Field diagnostic (`field/*`)](@id diagnostic/reference/field)

Field diagnostics report field accesses that would fail at runtime, such as
with a `FieldError`, found by [type inference](@ref diagnostic/stage/inference).

#### [Missing field read (`field/read/missing`)](@id diagnostic/reference/field/read/missing)

**Default severity**: `Warning`

Reads of non-existent struct fields. This diagnostic is reported when code
attempts to read a field that doesn't exist on a struct type.

Example:

```@diagnostics; codes = ["field/read/missing"]
struct MyStruct
    property::Int
end
function field_error()
    x = MyStruct(42)
    return x.propert
end
```

!!! note "Fields of mutable structs are not narrowed"
    When an object may be of several types, such as `x::Union{Nothing,T}`, a
    field read `x.f` is checked for each of them, and is reported for the
    `Nothing` case. Type inference does not narrow the type of a non-`const`
    field of a mutable struct when the field is read again, so after a check
    such as `node.next !== nothing`, a later `node.next.value` is still
    reported:

    ```@diagnostics; codes = ["field/read/missing"]
    mutable struct Node
        value::Int
        prev::Union{Nothing,Node}
        next::Union{Nothing,Node}
    end
    function next_value(node::Node)
        if node.next !== nothing
            return node.next.value
        end
        return nothing
    end
    ```

    Bind the field to a local variable to narrow it:

    ```@diagnostics; absent_codes = ["field/read/missing"]
    mutable struct Node
        value::Int
        prev::Union{Nothing,Node}
        next::Union{Nothing,Node}
    end
    function next_value(node::Node)
        next = node.next
        if next !== nothing
            return next.value
        end
        return nothing
    end
    ```

#### [Missing field write (`field/write/missing`)](@id diagnostic/reference/field/write/missing)

**Default severity**: `Warning`

Writes to non-existent struct fields. This diagnostic is reported when code
attempts to assign to a field that doesn't exist on a struct type.

Example:

```@diagnostics; codes = ["field/write/missing"]
mutable struct Counter
    count::Int
end
function reset!(c::Counter)
    c.cout = 0
    return c
end
```

!!! note "Fields of mutable structs are not narrowed"
    When an object may be of several types, such as `x::Union{Nothing,T}`, a
    field write `x.f = v` is checked for each of them, and is reported for the
    `Nothing` case. Type inference does not narrow the type of a non-`const`
    field of a mutable struct when the field is read again, so after a check
    such as `node.next !== nothing`, a later `node.next.prev = nothing` is still
    reported:

    ```@diagnostics; codes = ["field/write/missing"]
    mutable struct Node
        value::Int
        prev::Union{Nothing,Node}
        next::Union{Nothing,Node}
    end
    function unlink_next!(node::Node)
        if node.next !== nothing
            node.next.prev = nothing
        end
        return node
    end
    ```

    Bind the field to a local variable to narrow it:

    ```@diagnostics; absent_codes = ["field/write/missing"]
    mutable struct Node
        value::Int
        prev::Union{Nothing,Node}
        next::Union{Nothing,Node}
    end
    function unlink_next!(node::Node)
        next = node.next
        if next !== nothing
            next.prev = nothing
        end
        return node
    end
    ```

#### [Read-only field write (`field/write/readonly`)](@id diagnostic/reference/field/write/readonly)

**Default severity**: `Warning`

Writes to fields that cannot be changed. This diagnostic is reported when code
attempts to assign to a field of an immutable struct, or to a `const` field of
a mutable struct.

Example:

```@diagnostics; codes = ["field/write/readonly"]
struct Point
    x::Int
    y::Int
end
function move!(p::Point)
    p.x += 1
    return p
end

mutable struct Account
    const id::Int
    balance::Int
end
function reset!(a::Account)
    a.id = 0
    a.balance = 0
    return a
end
```

### [Index diagnostic (`index/*`)](@id diagnostic/reference/index)

Index diagnostics report indexing that would fail at runtime with a
`BoundsError`, found by [type inference](@ref diagnostic/stage/inference).

#### [Out-of-bounds read (`index/read/bounds`)](@id diagnostic/reference/index/read/bounds)

**Default severity**: `Warning`

Out-of-bounds field access by index. This diagnostic is reported when code
attempts to access a struct field using an integer index that is out of bounds,
such as `getfield(x, i)` or tuple indexing `tpl[i]`.

!!! note
    This diagnostic is not reported for arrays, since the compiler doesn't
    track array shape information.

Example:

```@diagnostics; codes = ["index/read/bounds"]
function bounds_error(tpl::Tuple{Int})
    return tpl[2]
end
```

### [Deprecation diagnostic (`deprecation/*`)](@id diagnostic/reference/deprecation)

Deprecation diagnostics report uses of deprecated bindings and methods.
[Lowering](@ref diagnostic/stage/lowering) reports them as you edit, and
[type inference](@ref diagnostic/stage/inference) reports
[`deprecation/method`](@ref diagnostic/reference/deprecation/method) as well.

#### [Deprecated binding (`deprecation/binding`)](@id diagnostic/reference/deprecation/binding)

**Default severity**: `Information`

Reported when code accesses a global binding deprecated with
`@deprecate_binding` or `Base.deprecate`, either by name or as
`Module.name`. The message includes the replacement suggested by
`@deprecate_binding`. The name is marked with the `Deprecated`
tag.[^deprecated_tag]

Example, with a dependency `Shapes` that deprecates `Point` in favor of
`Point2D`:

> `Shapes/src/Shapes.jl`
```@diagnostics-file; workspace = "deprecated-binding", file = "Shapes/src/Shapes.jl"
module Shapes

export Point2D

struct Point2D
    x::Float64
    y::Float64
end

@deprecate_binding Point Point2D

end
```

```@diagnostics-setup; workspace = "deprecated-binding", file = "Shapes/Project.toml"
name = "Shapes"
uuid = "8d6c1f4e-3a2b-4c5d-9e7f-1a2b3c4d5e6f"
```

```@diagnostics-setup; workspace = "deprecated-binding", file = "Project.toml"
[deps]
Shapes = "8d6c1f4e-3a2b-4c5d-9e7f-1a2b3c4d5e6f"

[sources]
Shapes = {path = "Shapes"}
```

> `main.jl`
```@diagnostics; workspace = "deprecated-binding", file = "main.jl", codes = ["deprecation/binding"]
using Shapes

compute(p::Point) = sin(p.x)^2+cos(p.x)^2, sin(p.y)^2+cos(p.y)^2
@show compute(Point(rand(), rand()))
```

As with the warning Julia prints for deprecated bindings, a deprecated binding
imported explicitly, as with `using Module: name`, is reported at the import
rather than at its uses:

> `explicit-import.jl`
```@diagnostics; workspace = "deprecated-binding", file = "explicit-import.jl", codes = ["deprecation/binding"]
using Shapes: Point

compute(p::Point) = sin(p.x)^2+cos(p.x)^2, sin(p.y)^2+cos(p.y)^2
@show compute(Point(rand(), rand()))
```

Functions deprecated with `@deprecate` are reported as
[`deprecation/method`](@ref diagnostic/reference/deprecation/method)
instead, since `@deprecate` deprecates their methods rather than their
bindings.

#### [Deprecated method (`deprecation/method`)](@id diagnostic/reference/deprecation/method)

**Default severity**: `Information`

Uses of methods deprecated with `@deprecate`. The message is the deprecation
warning that Julia prints when the method is called, which includes the
suggested replacement.

[Lowering](@ref diagnostic/stage/lowering) reports uses of a function whose
methods are all deprecated, either by name or as `Module.name`, as you edit
(source: `JETLS/live`). The name is marked with the `Deprecated`
tag.[^deprecated_tag] Example, with a dependency `Geometry` that deprecates
`distance` in favor of `euclidean`:

> `Geometry/src/Geometry.jl`
```@diagnostics-file; workspace = "deprecated-function", file = "Geometry/src/Geometry.jl"
module Geometry

export euclidean

euclidean(p, q) = sqrt(sum(abs2, p .- q))

@deprecate distance(p, q) euclidean(p, q)

end
```

```@diagnostics-setup; workspace = "deprecated-function", file = "Geometry/Project.toml"
name = "Geometry"
uuid = "917b6c12-8dd0-4f9d-99be-7ad30043c932"
```

```@diagnostics-setup; workspace = "deprecated-function", file = "Project.toml"
[deps]
Geometry = "917b6c12-8dd0-4f9d-99be-7ad30043c932"

[sources]
Geometry = {path = "Geometry"}
```

> `main.jl`
```@diagnostics; workspace = "deprecated-function", file = "main.jl", codes = ["deprecation/method"]
using Geometry

nearest(p, points) = argmin(q -> distance(p, q), points)
```

Unlike deprecated bindings, a deprecated function imported explicitly, as with
`using Geometry: distance`, is reported at its uses rather than at the import,
since Julia warns when a deprecated method is called.

[Type inference](@ref diagnostic/stage/inference) reports calls to methods
deprecated with `@deprecate` when you save (source: `JETLS/save`). This covers
functions with only some of their methods deprecated, such as `one`, of which
Base deprecates `one(::CartesianIndex)`, since the inferred types of the
arguments tell which methods a call reaches:

```@diagnostics; codes = ["deprecation/method"]
unit(i::CartesianIndex) = one(i)
```

On Julia 1.14 and later, the call is marked with the `Deprecated` tag as well.
A call that the diagnostic highlights by the whole line, such as most calls
within macro calls, is not marked, since editors would strike through the
whole line.

When an argument has a `Union` of a few types, JETLS considers each of the types
separately, and reports the call if it matches only deprecated methods for any
of them. For example, the following call is reported because it calls the
deprecated `one(::CartesianIndex)` when `x` is a `CartesianIndex`, even though
it calls a method that is not deprecated when `x` is an `Int`:

```@diagnostics; codes = ["deprecation/method"]
unit(x::Union{CartesianIndex,Int}) = one(x)
```

On the other hand, a call whose abstract argument types also match methods that
are not deprecated is not reported, since which of them the call reaches depends
on the runtime types of its arguments:

```@diagnostics; absent_codes = ["deprecation/method"]
abstract type Shape end
struct Circle <: Shape end
struct Square <: Shape end
area(::Circle) = 1.0
area_of_square(::Square) = 1.0
@deprecate area(s::Square) area_of_square(s)

total_area(s::Shape) = area(s)
```

Such a call is still reported where JETLS analyzes it with arguments that only
the deprecated method accepts, e.g. in `total_area` called with a `Square`.

Type inference does not report the calls that lowering reports, so it reports
a call to a function whose methods are all deprecated only where the function
is not written as a global name, e.g. where a function returned by another
call is called.

### [Test diagnostic (`test/*`)](@id diagnostic/reference/test)

Test diagnostics report failing tests.
[`test/failure`](@ref diagnostic/reference/test/failure) reports the failures
of manually running tests via the [TestRunner integration](@ref testrunner)
(see [Test execution](@ref diagnostic/stage/test-execution)), and
[`test/always-failing`](@ref diagnostic/reference/test/always-failing) reports
the tests that [type inference](@ref diagnostic/stage/inference) finds to fail
whenever they run, without running them.

#### [Test failure (`test/failure`)](@id diagnostic/reference/test/failure)

**Default severity**: `Error`

Test failures that [TestRunner integration](@ref testrunner) reports when it
runs individual `@testset` blocks or `@test` cases.

Example of running the `@testset`:

```@diagnostics; file = "test/runtests.jl", codes = ["test/failure"]
using Test

function parse_version(s::AbstractString)
    major, minor = split(s, '.')
    return (parse(Int, major), parse(Int, minor))
end

@testset "parse_version" begin
    @test parse_version("1.12") == (1, 12)
    @test parse_version("1.12.0") == (1, 12, 0)
    @test parse_version("v1.12") == (1, 12)
end
```

!!! note
    Diagnostics from `@test` cases automatically disappear after 10 seconds,
    while `@testset` diagnostics persist until you run the testset again,
    restructure testsets, or clear them manually.

#### [Always failing test (`test/always-failing`)](@id diagnostic/reference/test/always-failing)

**Default severity**: `Warning`

`@test`s whose expression is inferred to always evaluate to `false` or to a
non-boolean value. Test.jl records such a test as a failure whenever it runs.

Examples:

```@diagnostics; codes = ["test/always-failing"]
using Test

@testset "example" begin
    s = string(42)
    @test s isa Int
end

@testset "example" begin
    v = [1, 2, 3]
    @test length(v)
end
```

`@test_throws`s whose expression is inferred to throw only exceptions that do
not match the expected exception are reported as well:

```@diagnostics; codes = ["test/always-failing"], absent_codes = ["call/no-method"]
using Test

@testset "example" begin
    @test_throws ArgumentError parse(Int, 42)
end
```

Since the expression of `@test_throws` is expected to throw, the errors in it,
e.g. the `MethodError` of `parse(Int, 42)` above, are not reported by the
other diagnostics of type inference, nor are the undefined names in it by
[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global).

Only the tests in top-level code, including the code in `@testset`s, are
reported, not those in function bodies. Tests expected to fail, i.e.
`@test_broken` and `@test ex broken=true`, are not reported. Note that
`@test false` is reported as well, so use e.g. `error("unreachable")` to mark
code that should not be reached.

JETLS analyzes test sets as if they were declared with `failfast=true`, where
a failing test aborts the test set. So it analyzes the code after `@test ex`
assuming that `ex` is `true`, and does not analyze the code after a test that
always fails:

```@diagnostics; codes = ["test/always-failing"], absent_codes = ["call/no-method"]
using Test

@testset "example" begin
    x = rand((0, nothing))
    @test x isa Int
    @test sin(x) == 0  # `sin(::Nothing)` is not reported, since `x` is an `Int` here
    @test x isa String
    @test sin("julia") == "sin"  # not analyzed
end
```

Test sets that specify `failfast=false` and test sets of a custom type, e.g.
`@testset MyTestSet "example" begin ... end`, are analyzed as declared.

### [Configuration diagnostic (`config/*`)](@id diagnostic/reference/config)

Configuration diagnostics report issues in the [`.JETLSConfig.toml`](@ref config)
file (see [Configuration checks](@ref diagnostic/stage/config)).

The code actions for deprecated settings keep the rest of the file, including
comments, as it is. When the file has several deprecated settings, the "Fix
all deprecated settings" code action fixes them at once. When JETLS loads a
configuration file with deprecated settings, it also lists them in a message
with a "Fix all" action that applies the same fixes. This works even if your
editor does not show JETLS diagnostics for TOML files.

#### [Deprecated configuration key (`config/deprecated-key`)](@id diagnostic/reference/config/deprecated-key)

**Default severity**: `Warning`

Reported on a deprecated key of `.JETLSConfig.toml`. JETLS reads a deprecated
key that has a replacement as the replacement, and ignores one that has none,
but the key may stop being recognized in a future release. The key is marked
with the `Deprecated` tag.[^deprecated_tag]

```@diagnostics; file = ".JETLSConfig.toml", codes = ["config/deprecated-key"]
[testrunner]
executable = "testrunner"
```

!!! tip "Code action available"
    Use the "Remove deprecated `…`" code action to remove the key, along with
    any table it leaves empty. For a key that has a replacement, the
    "Replace `…` with `…`" code action moves its value to the new key instead.
    If the new key is already set, the key is removed and the value of the new
    key is kept.

#### [Deprecated configuration value (`config/deprecated-value`)](@id diagnostic/reference/config/deprecated-value)

**Default severity**: `Warning`

Reported on a deprecated value of a `.JETLSConfig.toml` setting. JETLS reads
the value as its replacement, but the value may stop being accepted in a future
release. The value is marked with the `Deprecated` tag.[^deprecated_tag]

```@diagnostics; file = ".JETLSConfig.toml", codes = ["config/deprecated-value"]
[full_analysis]
auto_instantiate = true
```

It is also reported on a [legacy diagnostic code](@ref diagnostic/legacy-codes)
that a [diagnostic pattern](@ref config/diagnostic/patterns) matches literally
with `match_by = "code"` and `match_type = "literal"`:

```@diagnostics; file = ".JETLSConfig.toml", codes = ["config/deprecated-value"]
[[diagnostic.patterns]]
pattern = "lowering/unused-argument"
match_by = "code"
match_type = "literal"
severity = "off"
```

!!! tip "Code action available"
    Use the "Replace `…` with `…`" code action to replace the value with the
    new one. A legacy diagnostic code may match fewer diagnostics than its
    new code, e.g. `lowering/undef-global-var` matches only the
    `binding/undef/global` diagnostics of lowering. A legacy diagnostic code
    split into several codes, such as `inference/method-error`, has no such
    code action.

### [Directive diagnostic (`directive/*`)](@id diagnostic/reference/directive)

Directive diagnostics report problems with
[comment directives](@ref diagnostic/configuring/comment-directives):
[`directive/invalid`](@ref diagnostic/reference/directive/invalid) reports the
directives and codes that JETLS ignores, and
[`directive/unfulfilled`](@ref diagnostic/reference/directive/unfulfilled) and
[`directive/unused`](@ref diagnostic/reference/directive/unused) report the
codes of `expect-*` and `disable-*` directives, respectively, that no
diagnostic is reported for.

[Parsing](@ref diagnostic/stage/parsing) reports `directive/invalid`. For
`directive/unfulfilled` and `directive/unused`, the analysis that reports the
diagnostics of a code judges whether any is reported for the code:

- The codes of `JETLS/live` diagnostics are judged as you edit (source:
  `JETLS/live`), except while live analysis uses the fallback module context,
  which lacks the diagnostics that depend on the module context (see
  [Files without full analysis](@ref analysis/live/fallback)).
- The codes of `JETLS/save` diagnostics are judged when
  [full analysis](@ref analysis/full) completes (source: `JETLS/save`), but not
  when it stops at a
  [top-level error](@ref diagnostic/reference/code-loading/error), since the
  code after the error is not analyzed, or when you cancel it.

[`binding/undef/global`](@ref diagnostic/reference/binding/undef/global) and
[`deprecation/method`](@ref diagnostic/reference/deprecation/method), which
both lowering and type inference report, each for some of the cases, are not
judged. Neither are the directives that cover `@static` code, of which the
analysis drops the branches not taken in the current environment (see
[`control/inactive`](@ref diagnostic/reference/control/inactive)).

#### [Invalid diagnostic directive (`directive/invalid`)](@id diagnostic/reference/directive/invalid)

**Default severity**: `Warning`

Reported on a `# jetls:` comment, or a part of it, that JETLS ignores:

- A comment that starts with `# jetls:` but is not written as one of the
  [comment directives](@ref diagnostic/configuring/comment-directives), or
  that lists no codes.
- A code that is unknown, a [legacy code](@ref diagnostic/legacy-codes), or
  the code of diagnostics that directives cannot suppress.
- A `disable-next` or `expect-next` directive after code or with no statement
  or expression after it, or a `disable-line` or `expect-line` directive on a
  line of its own.

```@diagnostics; codes = ["directive/invalid"]
# jetls: disable-next=call/nomethod
f() = sin(1, 2)

g(x) = 1  # jetls: disable-next=binding/unused/argument

# jetls: disable-next=lowering/unused-argument
h(x) = 1
```

Directives cannot suppress these diagnostics; use
[diagnostic patterns](@ref config/diagnostic/patterns) to turn them off.

!!! tip "Code action available"
    Use the "Replace with `…`" code action to replace a legacy code with its
    new code, or to switch a `disable-next` directive after code to
    `disable-line` and a `disable-line` directive on a line of its own to
    `disable-next`, and likewise for `expect-next` and `expect-line`. A legacy
    code split into several codes, such as `inference/method-error`, has no
    such code action.

#### [Unfulfilled expectation (`directive/unfulfilled`)](@id diagnostic/reference/directive/unfulfilled)

**Default severity**: `Warning`

Reported on a code of an `expect-next` or `expect-line`
[comment directive](@ref diagnostic/configuring/comment-directives) when no
diagnostic of the code is reported on the lines that the directive covers, such
as after the code that caused it has been fixed, or when JETLS no longer
reports a false positive there:

```@diagnostics; codes = ["directive/unfulfilled"]
# jetls: expect-next=binding/unused/argument
f(x) = x

# jetls: expect-next=call/no-method,binding/unused/argument
g(x, y) = sin(x)
```

Use `expect-*` directives for diagnostics that you want to know when they go
away, such as a false positive that JETLS may fix later. For other
diagnostics, use `disable-*` directives, for which JETLS reports
[`directive/unused`](@ref diagnostic/reference/directive/unused) at the
`Information` severity instead of this warning. This includes a diagnostic
that only some environments report, such as some Julia versions, since an
`expect-*` directive for it is unfulfilled in the others.

Directives cannot suppress these diagnostics; use
[diagnostic patterns](@ref config/diagnostic/patterns) to turn them off.

!!! tip "Code action available"
    Use the "Remove diagnostic code from directive" code action to remove the
    code from the directive, or the "Remove directive" code action to remove
    the directive when it lists no other code.

#### [Unused diagnostic directive (`directive/unused`)](@id diagnostic/reference/directive/unused)

**Default severity**: `Information`

Reported on a code of a `disable-next` or `disable-line`
[comment directive](@ref diagnostic/configuring/comment-directives) when no
diagnostic of the code is reported on the lines that the directive covers, so
that you can remove the code from the directive. The code is marked with the
`Unnecessary` tag.[^unnecessary_tag]

```@diagnostics; codes = ["directive/unused"]
# jetls: disable-next=binding/unused/argument
f(x) = x

# jetls: disable-next=call/no-method,binding/unused/argument
g(x, y) = sin(x)
```

Unlike
[`directive/unfulfilled`](@ref diagnostic/reference/directive/unfulfilled) for
`expect-*` directives, this diagnostic is at the `Information` severity, since
a `disable-*` directive does not expect the diagnostic, and so it does not
fail [`jetls check`](@ref cli-check/options/exit-severity) at its default
severity. Use an `expect-*` directive instead where you want to know when the
diagnostic goes away.

A directive for a diagnostic that only some environments report, such as some
Julia versions, is reported in the others; turn this diagnostic off with
[diagnostic patterns](@ref config/diagnostic/patterns) where you don't need
it. Directives cannot suppress these diagnostics.

!!! tip "Code action available"
    Use the "Remove diagnostic code from directive" code action to remove the
    code from the directive, or the "Remove directive" code action to remove
    the directive when it lists no other code.

## [Configuring diagnostics](@id diagnostic/configuring)

JETLS offers two ways to adjust the diagnostics it reports:

|             | [Diagnostic patterns](@ref diagnostic/configuring/patterns)                           | [Comment directives](@ref diagnostic/configuring/comment-directives) |
| ----------- | ------------------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Written in  | `.JETLSConfig.toml` or your editor's settings                                         | `# jetls:` comments in your code                                     |
| Scope       | All files, or the files that a `path` glob matches                                    | The code after the comment, or the line of the comment               |
| Matches     | Diagnostic codes or the first lines of messages, literally or by a regular expression | Diagnostic codes, exactly                                            |
| Effect      | Changes the [severity](@ref diagnostic/severity), or turns them off                   | Suppresses them, optionally expecting them to be reported            |
| Diagnostics | All [sources](@ref diagnostic/source)                                                 | `JETLS/live` and `JETLS/save`                                        |

Use [diagnostic patterns](@ref diagnostic/configuring/patterns) to adapt the
diagnostics to your project's coding standards and preferences, across the
project or for groups of files such as tests, and
[comment directives](@ref diagnostic/configuring/comment-directives) for a known
false positive or an intentional construct at a specific place.

### [Diagnostic patterns](@id diagnostic/configuring/patterns)

Diagnostic patterns are `[[diagnostic.patterns]]` entries of the
configuration, written in [`.JETLSConfig.toml`](@ref config/file-based-config)
or in [your editor's settings](@ref config/lsp-config). Each matches
diagnostics by their code or the first line of their message, literally or by
a regular expression, optionally only in the files that its `path` glob
matches, and sets their severity, where `"off"` turns them off:

```toml
# Show the diagnostics of unused bindings as hints in test files
[[diagnostic.patterns]]
pattern = "binding/unused/.*"
match_by = "code"
match_type = "regex"
severity = "hint"
path = "test/**/*.jl"

# Turn off all diagnostics in generated code
[[diagnostic.patterns]]
pattern = ".*"
match_by = "code"
match_type = "regex"
severity = "off"
path = "gen/**/*.jl"
```

Prefer `match_by = "code"`: diagnostic messages may change in any JETLS
release, after which a message pattern may stop matching.

See [`[[diagnostic.patterns]]`](@ref config/diagnostic/patterns) for the full
syntax, the severity values, which pattern applies when several match, and
more examples. The [`[diagnostic]`](@ref config/diagnostic) section of the
configuration also has settings for all diagnostics, for those of unopened
files, and for unused variables whose names start with `_`.

### [Comment directives](@id diagnostic/configuring/comment-directives)

You can also suppress diagnostics at specific places in your code with
`# jetls:` comments:

```julia
function port_number(config::Dict{String,String})
    # jetls: disable-next=call/no-method -- `load_config` always sets "port"
    return parse(Int,
                 get(config, "port", nothing))
end

function on_click(event, window)  # jetls: disable-line=binding/unused/argument
    return println("clicked at ", event)
end
```

- `# jetls: disable-next=<codes>`, on a line of its own, suppresses the
  diagnostics on the lines of the outermost syntax node that starts at the
  first token after the comment, such as a statement or an argument. A
  directive above a multi-line expression thus covers all of its lines, and a
  directive above a `function` definition covers its whole body. Blank lines
  and other comments may come in between. A `disable-next` directive after
  code has no effect.
- `# jetls: disable-line=<codes>`, after code, suppresses the diagnostics on
  its own line.

`# jetls: expect-next=<codes>` and `# jetls: expect-line=<codes>` suppress
diagnostics in the same way, and also expect them: when no diagnostic of a
listed code is reported on the lines that the directive covers, JETLS reports
[`directive/unfulfilled`](@ref diagnostic/reference/directive/unfulfilled), a
warning, on the code. For `disable-*` directives, it reports
[`directive/unused`](@ref diagnostic/reference/directive/unused) at the
`Information` severity instead. Use `expect-*` directives where the diagnostic
must be reported, such as for a false positive that you want to know when JETLS
fixes, and `disable-*` directives otherwise.

`<codes>` is a comma-separated list of the [diagnostic codes](@ref diagnostic/code),
which are matched exactly: patterns and [legacy codes](@ref diagnostic/legacy-codes)
are not supported. A reason may follow `--` with a space on each side. A
diagnostic is suppressed when its code is listed and its range starts on one
of the lines the directive covers. JETLS reports the directives and codes that
it ignores, such as unknown codes and misplaced directives, as
[`directive/invalid`](@ref diagnostic/reference/directive/invalid) diagnostics.

Type inference reports a diagnostic at the first line of its statement on
Julia 1.13 and earlier. On Julia 1.14 and later, it reports the diagnostic at
the code that causes it, except for most code within macro calls, which it
reports at line granularity (see [Sources and analysis stages](@ref diagnostic/source)).
A `disable-next` or `expect-next` directive above the statement applies to the
diagnostic in all of these cases, while a `disable-line` or `expect-line`
directive may not.

Directives suppress the [`JETLS/live`](@ref diagnostic/source) and
[`JETLS/save`](@ref diagnostic/source) diagnostics, except:

- [`syntax/parse-error`](@ref diagnostic/reference/syntax/parse-error) and the
  [`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)
  diagnostics at the top of files, which concern whole files; use
  [diagnostic patterns](@ref config/diagnostic/patterns) with `path` for those.
- The [`directive/*`](@ref diagnostic/reference/directive) diagnostics.

[Completion](@ref features/completion/comments) offers the directives and the
diagnostic codes as you write a `# jetls:` comment.

!!! tip "Code action available"
    Use the "Disable `<code>` for this statement" code action to insert a
    `# jetls: disable-next=<code>` comment above the innermost statement that
    contains the diagnostic and starts its line, or to add the code to the
    `disable-next` directive that is already there.

## [Legacy codes](@id diagnostic/legacy-codes)

Up to the [2026-12-12](@ref 2026-12-12) release, diagnostic codes were named
after the analysis stage that reported them (`lowering/*`, `toplevel/*`,
`inference/*`, `testrunner/*`). The
[diagnostic patterns](@ref config/diagnostic/patterns) that match these legacy
codes keep working for now, as follows. This support may be removed in a
future release.

- A legacy code matches the diagnostics of its new codes from the
  [source](@ref diagnostic/source) that reported it: `lowering/*` codes match
  the `JETLS/live` diagnostics, `toplevel/*` and `inference/*` codes match the
  `JETLS/save` diagnostics, and `testrunner/*` codes match the `JETLS/extra`
  diagnostics. For example, `lowering/undef-global-var` matches the
  [`binding/undef/global`](@ref diagnostic/reference/binding/undef/global)
  diagnostics of lowering but not those of type inference.
- A regex pattern that matches any of the new codes in the table below is
  matched against the new codes only, so that e.g.
  `^(?!code-loading/skipped$).*` does not match
  [`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)
  through its legacy code `toplevel/analysis-skipped`.
- A pattern that matches a legacy code literally is reported as
  [`config/deprecated-value`](@ref diagnostic/reference/config/deprecated-value).

| Legacy code                                                        | Code                                                                                                                                                                                                                          |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `lowering/undef-global-var`, `inference/undef-global-var`          | [`binding/undef/global`](@ref diagnostic/reference/binding/undef/global)                                                                                                                                                      |
| `lowering/undef-local-var`                                         | [`binding/undef/local`](@ref diagnostic/reference/binding/undef/local)                                                                                                                                                        |
| `lowering/undef-export`                                            | [`binding/undef/export`](@ref diagnostic/reference/binding/undef/export)                                                                                                                                                      |
| `lowering/undef-import`                                            | [`binding/undef/import`](@ref diagnostic/reference/binding/undef/import)                                                                                                                                                      |
| `lowering/ambiguous-soft-scope`                                    | [`binding/ambiguous-soft-scope`](@ref diagnostic/reference/binding/ambiguous-soft-scope)                                                                                                                                      |
| `lowering/captured-boxed-variable`                                 | [`binding/captured-box`](@ref diagnostic/reference/binding/captured-box)                                                                                                                                                      |
| `lowering/unconstrained-static-parameter`                          | [`binding/static-param/unconstrained`](@ref diagnostic/reference/binding/static-param/unconstrained)                                                                                                                          |
| `lowering/unused-argument`                                         | [`binding/unused/argument`](@ref diagnostic/reference/binding/unused/argument)                                                                                                                                                |
| `lowering/unused-local`                                            | [`binding/unused/local`](@ref diagnostic/reference/binding/unused/local)                                                                                                                                                      |
| `lowering/unused-assignment`                                       | [`binding/unused/assignment`](@ref diagnostic/reference/binding/unused/assignment)                                                                                                                                            |
| `lowering/unused-import`                                           | [`import/unused`](@ref diagnostic/reference/import/unused)                                                                                                                                                                    |
| `lowering/unsorted-import-names`                                   | [`import/unsorted-names`](@ref diagnostic/reference/import/unsorted-names)                                                                                                                                                    |
| `lowering/orphaned-docstring`                                      | [`docstring/orphaned`](@ref diagnostic/reference/docstring/orphaned)                                                                                                                                                          |
| `lowering/unreachable-code`                                        | [`control/unreachable`](@ref diagnostic/reference/control/unreachable)                                                                                                                                                        |
| `lowering/inactive-code`                                           | [`control/inactive`](@ref diagnostic/reference/control/inactive)                                                                                                                                                              |
| `lowering/unused-label`                                            | [`control/unused-label`](@ref diagnostic/reference/control/unused-label)                                                                                                                                                      |
| `lowering/deprecated-binding`                                      | [`deprecation/binding`](@ref diagnostic/reference/deprecation/binding)                                                                                                                                                        |
| `lowering/deprecated-function`, `inference/deprecated-call`        | [`deprecation/method`](@ref diagnostic/reference/deprecation/method)                                                                                                                                                          |
| `toplevel/error`                                                   | [`code-loading/error`](@ref diagnostic/reference/code-loading/error)                                                                                                                                                          |
| `toplevel/missing-concretization`                                  | [`code-loading/missing-concretization`](@ref diagnostic/reference/code-loading/missing-concretization)                                                                                                                        |
| `toplevel/concretization-timeout`                                  | [`code-loading/concretization-timeout`](@ref diagnostic/reference/code-loading/concretization-timeout)                                                                                                                        |
| `toplevel/unsupported-feature`                                     | [`code-loading/unsupported-feature`](@ref diagnostic/reference/code-loading/unsupported-feature)                                                                                                                              |
| `toplevel/analysis-skipped`                                        | [`code-loading/skipped`](@ref diagnostic/reference/code-loading/skipped)                                                                                                                                                      |
| `toplevel/analysis-stopped`                                        | [`code-loading/stopped`](@ref diagnostic/reference/code-loading/stopped)                                                                                                                                                      |
| `toplevel/method-overwrite`                                        | [`definition/method-overwrite`](@ref diagnostic/reference/definition/method-overwrite)                                                                                                                                        |
| `toplevel/abstract-field`                                          | [`definition/abstract-field`](@ref diagnostic/reference/definition/abstract-field)                                                                                                                                            |
| `inference/type-error/non-bool-cond`, `inference/non-boolean-cond` | [`control/non-bool-cond`](@ref diagnostic/reference/control/non-bool-cond)                                                                                                                                                    |
| `inference/method-error`                                           | [`call/no-method`](@ref diagnostic/reference/call/no-method), [`call/ambiguous-method`](@ref diagnostic/reference/call/ambiguous-method), or [`call/keyword/unsupported`](@ref diagnostic/reference/call/keyword/unsupported) |
| `inference/type-error/invoke`                                      | [`call/invalid-invoke`](@ref diagnostic/reference/call/invalid-invoke)                                                                                                                                                        |
| `inference/undef-keyword`                                          | [`call/keyword/missing`](@ref diagnostic/reference/call/keyword/missing)                                                                                                                                                      |
| `inference/type-error/keyword`                                     | [`call/keyword/type-mismatch`](@ref diagnostic/reference/call/keyword/type-mismatch)                                                                                                                                          |
| `inference/type-error/type-assert`                                 | [`type-assertion/failure`](@ref diagnostic/reference/type-assertion/failure)                                                                                                                                                  |
| `inference/field-error`                                            | [`field/read/missing`](@ref diagnostic/reference/field/read/missing) or [`field/write/missing`](@ref diagnostic/reference/field/write/missing)                                                                                |
| `inference/bounds-error`                                           | [`index/read/bounds`](@ref diagnostic/reference/index/read/bounds)                                                                                                                                                            |
| `inference/failing-test`                                           | [`test/always-failing`](@ref diagnostic/reference/test/always-failing)                                                                                                                                                        |
| `testrunner/test-failure`                                          | [`test/failure`](@ref diagnostic/reference/test/failure)                                                                                                                                                                      |

[`syntax/parse-error`](@ref diagnostic/reference/syntax/parse-error),
[`syntax/parse-warning`](@ref diagnostic/reference/syntax/parse-warning),
[`lowering/error`](@ref diagnostic/reference/lowering/error),
[`lowering/macro-expansion-error`](@ref diagnostic/reference/lowering/macro-expansion-error),
[`lowering/internal-error`](@ref diagnostic/reference/lowering/internal-error),
and the [`config/*`](@ref diagnostic/reference/config) codes are unchanged.

[^unnecessary_tag]: The `Unnecessary` [diagnostic tag](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnosticTag)
    indicates that the marked code is unnecessary or unused, which
    causes editors to display it as faded/grayed out.

[^deprecated_tag]: The `Deprecated` [diagnostic tag](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnosticTag)
    indicates that the marked code is deprecated or obsolete, which causes
    editors to display it with a strikethrough.
