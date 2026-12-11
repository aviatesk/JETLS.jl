# [Diagnostic](@id diagnostic)

JETLS reports various diagnostic messages (errors, warnings, hints) to help you
catch potential issues in your Julia code. Each diagnostic has a unique code
that identifies its category and type.

This document describes all available diagnostic codes, their meanings, default
severity levels, and how to configure them to match your project's needs.

## [Codes](@id diagnostic/code)

JETLS reports diagnostics using hierarchical, slash-separated codes, following
the [LSP specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnostic).
A code is a slash-separated path, `category/.../kind`, where:

- the first segment is a category (`syntax`, `lowering`, …), naming the
  [analysis stage](@ref diagnostic/stage) that produces the diagnostic;
- the last segment is the specific kind;
- optional intermediate segments group related diagnostics.

For example `syntax/parse-error`, or `inference/type-error/keyword` when nested.
This hierarchy allows fine-grained control over which diagnostics to show and
at what [severity level](@ref diagnostic/severity) through
[configuration](@ref config/diagnostic), from a whole category down to an
individual code.

All available diagnostic codes are listed below:

```@contents
Pages = ["diagnostic.md"]
Depth = 3:5
```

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
[configuring `diagnostic` section](@ref diagnostic/configuring).
Additionally, JETLS supports disabling diagnostics entirely using the special
severity value `"off"` (or `0`).

## [Sources](@id diagnostic/source)

JETLS uses different diagnostic channels to balance analysis accuracy with
response latency. Lightweight checks run as you edit for immediate feedback,
while deeper analysis runs when you open or save a file to avoid excessive
resource consumption.

Each diagnostic has a `source` field that identifies which diagnostic channel
it comes from. This section explains what each source means, helping you
understand when diagnostics update.
Additionally, some editors also allow filtering diagnostics by source.

!!! info
    This section contains references to LSP protocol details. You don't need
    to understand these details to use JETLS effectively - the key takeaway
    is simply that different diagnostics update at different times (as you
    edit, when you open or save a file, or when you run tests via
    [TestRunner integration](@ref testrunner)).

JETLS uses three diagnostic sources:

- **`JETLS/live`**: Diagnostics pushed via
  [`textDocument/publishDiagnostics`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_publishDiagnostics)
  as you edit, providing real-time feedback without requiring a file save.
  Open files are republished whenever their contents change, and unopened
  files (when [`diagnostic.all_files`](@ref config/diagnostic/all_files) is
  enabled) whenever their diagnostics may have changed, such as after an edit
  in a related file. Clients whose integration sets the
  [`pull_diagnostics`](@ref init-options/pull_diagnostics) initialization
  option (such as the VSCode extension) receive the diagnostics of open files
  through `textDocument/diagnostic` instead. Includes syntax errors and
  lowering-based analysis (`syntax/*`, `lowering/*`).
- **`JETLS/save`**: Diagnostics published by JETLS after [full analysis](@ref analysis/full),
  which runs when you open or save a file (see [When full analysis runs](@ref analysis/full/timing)),
  via the push model channel [`textDocument/publishDiagnostics`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_publishDiagnostics).
  These run full analysis including type inference and require loading your
  code. Includes top-level errors and inference-based analysis
  (`toplevel/*`, `inference/*`).
- **`JETLS/extra`**: Diagnostics from sources other than the analysis of your
  code: the TestRunner integration (`testrunner/*`) and the checks of the
  configuration file (`config/*`). Published via [`textDocument/publishDiagnostics`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_publishDiagnostics).

## [Analysis stages](@id diagnostic/stage)

JETLS produces diagnostics at different stages of analysis. Each stage owns a
code [category](@ref diagnostic/code) (the first segment of its codes) and
determines what is analyzed, which tool powers it, and through which
[source](@ref diagnostic/source) its diagnostics are delivered:

| Category                                               | Stage          | Powered by                               | Source        | Depends on                                      |
| ------------------------------------------------------ | -------------- | ---------------------------------------- | ------------- | ----------------------------------------------- |
| [`syntax/*`](@ref diagnostic/reference/syntax)         | Parsing        | JuliaSyntax.jl                           | `JETLS/live`  | —                                               |
| [`lowering/*`](@ref diagnostic/reference/lowering)     | Lowering       | JuliaLowering.jl                         | `JETLS/live`  | parsing, code loading[^code_loading_dependency] |
| [`toplevel/*`](@ref diagnostic/reference/toplevel)     | Code loading   | JuliaInterpreter.jl, LoweredCodeUtils.jl | `JETLS/save`  | parsing                                         |
| [`inference/*`](@ref diagnostic/reference/inference)   | Type inference | JET.jl                                   | `JETLS/save`  | code loading                                    |
| [`config/*`](@ref diagnostic/reference/config)         | Configuration  | JETLS                                    | `JETLS/extra` | —                                               |
| [`testrunner/*`](@ref diagnostic/reference/testrunner) | Test execution | TestRunner.jl                            | `JETLS/extra` | manual run                                      |

The first four stages belong to two cooperating layers, not a single linear
pipeline. Parsing and lowering make up [live analysis](@ref analysis/live),
and code loading and type inference make up [full analysis](@ref analysis/full).
Code-loading errors limit type inference and may leave live analysis without
a complete module context; context-independent live checks remain available.
See [Analysis](@ref analysis) for how the layers work together.

Test execution is separate and runs only when you trigger it. Configuration
checks are separate as well and only concern the configuration file.

Parsing and lowering (the live stages) report byte-precise source ranges, and
configuration checks report at the keys they concern. Type inference reports
byte-precise source ranges on Julia 1.14 and later, apart from most code within
macro calls, and line granularity otherwise. Code loading and test execution
report at line granularity.

###### [Parsing (`syntax/*`)](@id diagnostic/stage/syntax)

[JuliaSyntax.jl](https://github.com/JuliaLang/julia/tree/master/JuliaSyntax)
parses your source text into syntax trees. It runs on every edit without
executing your code, so `syntax/*` diagnostics are delivered through the
`JETLS/live` source and update as you type. Because every later stage builds on
the parse result, unparsable code yields only `syntax/*` diagnostics. Syntax
warnings, by contrast, do not prevent the later stages from analyzing the code.
See [`syntax/*`](@ref diagnostic/reference/syntax) for the diagnostic codes.

###### [Lowering (`lowering/*`)](@id diagnostic/stage/lowering)

[JuliaLowering.jl](https://github.com/JuliaLang/julia/tree/master/JuliaLowering)
lowers the parsed syntax tree into the intermediate representation JETLS
analyzes. `lowering/*` diagnostics are delivered through the `JETLS/live`
source and update as you edit.
Lowering relies on binding and scope information, not types, so it flags
undefined or unused variables, unreachable code, and the like — but not
type-level problems, which require [type inference](@ref diagnostic/stage/inference).
Macro expansion can execute macro code. Most checks are self-contained, but
macro expansion and global-name resolution need a module context, so they
additionally depend on
[code loading](@ref diagnostic/stage/toplevel)[^code_loading_dependency].
See [`lowering/*`](@ref diagnostic/reference/lowering) for the diagnostic codes.

[^code_loading_dependency]:
    The [`lowering/macro-expansion-error`](@ref diagnostic/reference/lowering/macro-expansion-error),
    [`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var),
    [`lowering/undef-export`](@ref diagnostic/reference/lowering/undef-export),
    [`lowering/undef-import`](@ref diagnostic/reference/lowering/undef-import),
    [`lowering/deprecated-binding`](@ref diagnostic/reference/lowering/deprecated-binding), and
    [`lowering/deprecated-function`](@ref diagnostic/reference/lowering/deprecated-function)
    checks are reported only after a full analysis has established that context,
    which JETLS refreshes diagnostics to pick up. See [Live analysis](@ref analysis/live)
    for details, and [Files without full analysis](@ref analysis/live/fallback)
    for files that full analysis does not cover.

###### [Code loading (`toplevel/*`)](@id diagnostic/stage/toplevel)

[JuliaInterpreter.jl](https://github.com/JuliaDebug/JuliaInterpreter.jl) and
[LoweredCodeUtils.jl](https://github.com/JuliaDebug/LoweredCodeUtils.jl) load
your code as the first step of [full analysis](@ref analysis/full).
`toplevel/*` diagnostics are delivered through the `JETLS/save` source.
Loading stops at the first [top-level error](@ref diagnostic/reference/toplevel/error),
and code after it is not analyzed. See [`toplevel/*`](@ref diagnostic/reference/toplevel)
for the diagnostic codes.

###### [Type inference (`inference/*`)](@id diagnostic/stage/inference)

[JET.jl](https://github.com/aviatesk/JET.jl) runs type inference over your
loaded code as the second step of [full analysis](@ref analysis/full).
`inference/*` diagnostics are delivered through the `JETLS/save` source.
Inference only covers code that loaded successfully: after a `toplevel/error`
(e.g. a missing dependency), JETLS skips inference of method bodies entirely and
reports `inference/*` diagnostics only for top-level code before the error. See
[How loaded code is inferred](@ref analysis/full/inference) for the code that
inference reaches, and [`inference/*`](@ref diagnostic/reference/inference) for
the diagnostic codes.

###### [Configuration (`config/*`)](@id diagnostic/stage/config)

JETLS checks the [`.JETLSConfig.toml`](@ref config) file at the workspace root,
reporting issues through the `JETLS/extra` source at the keys they concern.
They are reported when the server starts, update as you edit the file while it
is open in the editor, and when the file changes on disk otherwise.
Not all clients synchronize TOML files with JETLS, though. With such a client,
JETLS sees the file as unopened, so its diagnostics update only when the file
changes on disk, such as when you save it.
Whenever JETLS sees the file as unopened, its diagnostics are reported only if
[`diagnostic.all_files`](@ref config/diagnostic/all_files) is enabled.
See [`config/*`](@ref diagnostic/reference/config) for the diagnostic codes.

###### [Test execution (`testrunner/*`)](@id diagnostic/stage/testrunner)

[TestRunner.jl](https://github.com/aviatesk/JETLS.jl/tree/master/TestRunner) runs your tests via
the [TestRunner integration](@ref testrunner), reporting failures through the
`JETLS/extra` source. Unlike the other categories, these run only when you
trigger them manually, not automatically on edit or save. See
[`testrunner/*`](@ref diagnostic/reference/testrunner) for the diagnostic codes.

## [Reference](@id diagnostic/reference)

This section provides detailed explanations for each diagnostic code. For every
diagnostic, you'll find:

- A description of what the diagnostic detects
- Its default severity level and source
- Code examples demonstrating when the diagnostic is reported, displayed with
  the diagnostics that JETLS reports for them where possible; hover over a
  diagnostic to see its full message, related information, and quick fixes

Here is a summary table of the diagnostics explained in this section:

| Code                                                                                                           | Default Severity      | Source        | Description                                            |
| -------------------------------------------------------------------------------------------------------------- | --------------------- | ------------- | ------------------------------------------------------ |
| [`syntax/parse-error`](@ref diagnostic/reference/syntax/parse-error)                                           | `Error`               | `JETLS/live`  | Syntax parsing errors detected by JuliaSyntax.jl       |
| [`syntax/parse-warning`](@ref diagnostic/reference/syntax/parse-warning)                                       | `Warning`             | `JETLS/live`  | Syntax warnings detected by JuliaSyntax.jl             |
| [`lowering/error`](@ref diagnostic/reference/lowering/error)                                                   | `Error`               | `JETLS/live`  | General lowering errors                                |
| [`lowering/macro-expansion-error`](@ref diagnostic/reference/lowering/macro-expansion-error)                   | `Error/Warning`       | `JETLS/live`  | Issues detected during macro expansion                 |
| [`lowering/internal-error`](@ref diagnostic/reference/lowering/internal-error)                                 | `Information`         | `JETLS/live`  | Internal lowering errors, possibly from invalid code   |
| [`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var)                             | `Warning`             | `JETLS/live`  | References to undefined global variables               |
| [`lowering/undef-export`](@ref diagnostic/reference/lowering/undef-export)                                     | `Warning`             | `JETLS/live`  | Undefined names in `export` or `public` statements     |
| [`lowering/undef-import`](@ref diagnostic/reference/lowering/undef-import)                                     | `Warning`             | `JETLS/live`  | Undefined names in `import` or `using` statements      |
| [`lowering/undef-local-var`](@ref diagnostic/reference/lowering/undef-local-var)                               | `Warning/Information` | `JETLS/live`  | References to undefined local variables                |
| [`lowering/ambiguous-soft-scope`](@ref diagnostic/reference/lowering/ambiguous-soft-scope)                     | `Warning`             | `JETLS/live`  | Assignment in soft scope shadows a global variable     |
| [`lowering/deprecated-binding`](@ref diagnostic/reference/lowering/deprecated-binding)                         | `Information`         | `JETLS/live`  | Accesses to deprecated global bindings                 |
| [`lowering/deprecated-function`](@ref diagnostic/reference/lowering/deprecated-function)                       | `Information`         | `JETLS/live`  | Uses of functions whose methods are all deprecated     |
| [`lowering/captured-boxed-variable`](@ref diagnostic/reference/lowering/captured-boxed-variable)               | `Information`         | `JETLS/live`  | Variables captured by closures that require boxing     |
| [`lowering/unconstrained-static-parameter`](@ref diagnostic/reference/lowering/unconstrained-static-parameter) | `Warning`             | `JETLS/live`  | Static parameters not used in function parameter types |
| [`lowering/orphaned-docstring`](@ref diagnostic/reference/lowering/orphaned-docstring)                         | `Information`         | `JETLS/live`  | Docstrings not attached to any definition              |
| [`lowering/unused-argument`](@ref diagnostic/reference/lowering/unused-argument)                               | `Information`         | `JETLS/live`  | Function arguments that are never used                 |
| [`lowering/unused-local`](@ref diagnostic/reference/lowering/unused-local)                                     | `Information`         | `JETLS/live`  | Local variables that are never used                    |
| [`lowering/unused-assignment`](@ref diagnostic/reference/lowering/unused-assignment)                           | `Information`         | `JETLS/live`  | Assignments whose values are never read                |
| [`lowering/unused-import`](@ref diagnostic/reference/lowering/unused-import)                                   | `Information`         | `JETLS/live`  | Imported names that are never used                     |
| [`lowering/unused-global`](@ref diagnostic/reference/lowering/unused-global)                                   | `Information`         | `JETLS/live`  | Global bindings of a package that are never used       |
| [`lowering/unreachable-code`](@ref diagnostic/reference/lowering/unreachable-code)                             | `Information`         | `JETLS/live`  | Code after a block terminator that is never reached    |
| [`lowering/inactive-code`](@ref diagnostic/reference/lowering/inactive-code)                                   | `Hint`                | `JETLS/live`  | Code excluded by `@static` in the current environment  |
| [`lowering/unsorted-import-names`](@ref diagnostic/reference/lowering/unsorted-import-names)                   | `Hint`                | `JETLS/live`  | Import/export names not sorted alphabetically          |
| [`toplevel/error`](@ref diagnostic/reference/toplevel/error)                                                   | `Error`               | `JETLS/save`  | Errors during code loading                             |
| [`toplevel/missing-concretization`](@ref diagnostic/reference/toplevel/missing-concretization)                 | `Error`               | `JETLS/save`  | Top-level code needs a non-concretized binding value   |
| [`toplevel/concretization-timeout`](@ref diagnostic/reference/toplevel/concretization-timeout)                 | `Error`               | `JETLS/save`  | Concrete execution of top-level code exceeded its time limit |
| [`toplevel/method-overwrite`](@ref diagnostic/reference/toplevel/method-overwrite)                             | `Warning`             | `JETLS/save`  | Method definitions that overwrite previous ones        |
| [`toplevel/abstract-field`](@ref diagnostic/reference/toplevel/abstract-field)                                 | `Hint`                | `JETLS/save`  | Struct fields with abstract types                      |
| [`toplevel/unsupported-feature`](@ref diagnostic/reference/toplevel/unsupported-feature)                       | `Warning`             | `JETLS/save`  | Unsupported code analyzed with an approximation        |
| [`toplevel/analysis-skipped`](@ref diagnostic/reference/toplevel/analysis-skipped)                             | `Warning/Information` | `JETLS/save`  | Files skipped by full analysis                         |
| [`toplevel/analysis-stopped`](@ref diagnostic/reference/toplevel/analysis-stopped)                             | `Warning`             | `JETLS/save`  | Analysis units stopped at an excluded file             |
| [`inference/undef-global-var`](@ref diagnostic/reference/inference/undef-global-var)                           | `Warning`             | `JETLS/save`  | References to undefined global variables               |
| [`inference/field-error`](@ref diagnostic/reference/inference/field-error)                                     | `Warning`             | `JETLS/save`  | Access to non-existent struct fields                   |
| [`inference/bounds-error`](@ref diagnostic/reference/inference/bounds-error)                                   | `Warning`             | `JETLS/save`  | Out-of-bounds field access by index                    |
| [`inference/method-error`](@ref diagnostic/reference/inference/method-error)                                   | `Warning`             | `JETLS/save`  | No matching method found for function calls            |
| [`inference/undef-keyword`](@ref diagnostic/reference/inference/undef-keyword)                                 | `Warning`             | `JETLS/save`  | Missing required keyword argument                      |
| [`inference/type-error/keyword`](@ref diagnostic/reference/inference/type-error/keyword)                       | `Warning`             | `JETLS/save`  | Keyword argument value type mismatch                   |
| [`inference/type-error/invoke`](@ref diagnostic/reference/inference/type-error/invoke)                         | `Warning`             | `JETLS/save`  | Invalid signature or argument types for `invoke`       |
| [`inference/type-error/type-assert`](@ref diagnostic/reference/inference/type-error/type-assert)               | `Warning`             | `JETLS/save`  | Type assertion failures                                |
| [`inference/type-error/non-bool-cond`](@ref diagnostic/reference/inference/type-error/non-bool-cond)           | `Warning`             | `JETLS/save`  | Non-boolean value used in boolean context              |
| [`inference/failing-test`](@ref diagnostic/reference/inference/failing-test)                                   | `Warning`             | `JETLS/save`  | `@test` or `@test_throws` that always fails            |
| [`inference/deprecated-call`](@ref diagnostic/reference/inference/deprecated-call)                             | `Information`         | `JETLS/save`  | Calls to methods deprecated with `@deprecate`          |
| [`testrunner/test-failure`](@ref diagnostic/reference/testrunner/test-failure)                                 | `Error`               | `JETLS/extra` | Test failures from TestRunner integration              |
| [`config/deprecated-key`](@ref diagnostic/reference/config/deprecated-key)                                     | `Warning`             | `JETLS/extra` | Deprecated keys in `.JETLSConfig.toml`                 |
| [`config/deprecated-value`](@ref diagnostic/reference/config/deprecated-value)                                 | `Warning`             | `JETLS/extra` | Deprecated values in `.JETLSConfig.toml`               |

### [Syntax diagnostic (`syntax/*`)](@id diagnostic/reference/syntax)

Syntax diagnostics come from JuliaSyntax.jl's parser and are reported with
byte-precise ranges (see [Parsing](@ref diagnostic/stage/syntax)).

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

Lowering diagnostics come from JETLS's lowering-phase analysis and are reported
with byte-precise ranges (see [Lowering](@ref diagnostic/stage/lowering)).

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
[`lowering/undef-local-var`](@ref diagnostic/reference/lowering/undef-local-var)
and [`lowering/unused-local`](@ref diagnostic/reference/lowering/unused-local),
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

#### [Undefined global variable (`lowering/undef-global-var`)](@id diagnostic/reference/lowering/undef-global-var)

**Default severity**: `Warning`

References to undefined global variables, detected during lowering analysis.
This diagnostic provides immediate feedback as you type.

Example:

```@diagnostics; codes = ["lowering/undef-global-var"]
function undef_global_var()
    ret = sin(undefined_var)
    return ret
end
```

This diagnostic detects simple undefined global variable references. For more
comprehensive detection (including qualified references like `Base.undefvar`),
see [`inference/undef-global-var`](@ref diagnostic/reference/inference/undef-global-var)
(source: `JETLS/save`), which is not reported for the variables that this
diagnostic reports.

#### [Undefined export (`lowering/undef-export`)](@id diagnostic/reference/lowering/undef-export)

**Default severity**: `Warning`

Names listed in `export` or `public` statements that the module does not
define, which are often typos. Julia accepts such statements when it loads the
module, but code using the module throws an `UndefVarError` when it accesses
such a name.

Example:

```@diagnostics; codes = ["lowering/undef-export"]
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

#### [Undefined import (`lowering/undef-import`)](@id diagnostic/reference/lowering/undef-import)

**Default severity**: `Warning`

Names that `import` or `using` statements import from a module that does not
define them, which are often typos. Julia only warns when it runs such a
statement, and code using the name throws an `UndefVarError`, which
[`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var)
reports at each use.

Example:

```@diagnostics; codes = ["lowering/undef-import", "lowering/undef-global-var"]
module UndefImport
using Base: sinn

f(x) = sinn(x)
end
```

A name that the module defines only after the statement runs is not reported,
e.g. a function that a submodule imports from its parent module before the
parent module defines it:

> `defined-later.jl`
```@diagnostics; workspace = "undef-import", file = "defined-later.jl", absent_codes = ["lowering/undef-import", "lowering/undef-global-var"]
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

#### [Undefined local variable (`lowering/undef-local-var`)](@id diagnostic/reference/lowering/undef-local-var)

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

```@diagnostics; codes = ["lowering/undef-local-var"]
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
    ```@diagnostics; absent_codes = ["lowering/undef-local-var"]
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
    ```@diagnostics; absent_codes = ["lowering/undef-local-var"]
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
    ```@diagnostics; codes = ["lowering/undef-local-var"]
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
    ```@diagnostics; absent_codes = ["lowering/undef-local-var"]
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
    ```@diagnostics; absent_codes = ["lowering/undef-local-var"]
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
    ```@diagnostics; absent_codes = ["lowering/undef-local-var"]
    function guarded(x)
        if x > 0
            y = x
        else
            error("x must be positive")
        end
        return sin(y)  # No diagnostic: error() guarantees y is defined
    end
    ```
    See the [caveat on noreturn functions](@ref diagnostic/reference/lowering/unreachable-code)
    in the unreachable code section for limitations.

#### [Ambiguous soft scope (`lowering/ambiguous-soft-scope`)](@id diagnostic/reference/lowering/ambiguous-soft-scope)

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
```@diagnostics; workspace = "ambiguous-scope", file = "ambiguous-scope.jl", codes = ["lowering/ambiguous-soft-scope", "lowering/undef-local-var"]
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

!!! note "Why is `lowering/undef-local-var` also reported?"
    Since `i += 1` desugars to `i = i + 1`, the new local `i` is read
    before being assigned, which also triggers
    [`lowering/undef-local-var`](@ref diagnostic/reference/lowering/undef-local-var)
    and causes the `UndefVarError` shown above at runtime.

!!! tip "Code actions available"
    Two quick fixes are offered: "Insert `global i` declaration" (preferred)
    to assign to the existing global, and "Insert `local i` declaration" to
    explicitly mark the variable as local and suppress the warning.

!!! note "Notebook mode"
    This diagnostic is suppressed for [notebooks](@ref notebook), where soft
    scope semantics are enabled (matching REPL behavior).

#### [Deprecated binding (`lowering/deprecated-binding`)](@id diagnostic/reference/lowering/deprecated-binding)

**Default severity**: `Information`

Reported when code accesses a global binding deprecated with
`@deprecate_binding` or `Base.deprecate`, either by name or as
`Module.name`. The message includes the replacement suggested by
`@deprecate_binding`.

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
```@diagnostics; workspace = "deprecated-binding", file = "main.jl", codes = ["lowering/deprecated-binding"]
using Shapes

compute(p::Point) = sin(p.x)^2+cos(p.x)^2, sin(p.y)^2+cos(p.y)^2
@show compute(Point(rand(), rand()))
```

As with the warning Julia prints for deprecated bindings, a deprecated binding
imported explicitly, as with `using Module: name`, is reported at the import
rather than at its uses:

> `explicit-import.jl`
```@diagnostics; workspace = "deprecated-binding", file = "explicit-import.jl", codes = ["lowering/deprecated-binding"]
using Shapes: Point

compute(p::Point) = sin(p.x)^2+cos(p.x)^2, sin(p.y)^2+cos(p.y)^2
@show compute(Point(rand(), rand()))
```

Functions deprecated with `@deprecate` are reported as
[`lowering/deprecated-function`](@ref diagnostic/reference/lowering/deprecated-function)
instead, since `@deprecate` deprecates their methods rather than their
bindings.

#### [Deprecated function (`lowering/deprecated-function`)](@id diagnostic/reference/lowering/deprecated-function)

**Default severity**: `Information`

Reported when code uses a function whose methods are all deprecated with
`@deprecate`, either by name or as `Module.name`. The message is the
deprecation warning that Julia prints when the function is called, which
includes the suggested replacement.

Example, with a dependency `Geometry` that deprecates `distance` in favor of
`euclidean`:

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
```@diagnostics; workspace = "deprecated-function", file = "main.jl", codes = ["lowering/deprecated-function"]
using Geometry

nearest(p, points) = argmin(q -> distance(p, q), points)
```

Unlike deprecated bindings, a deprecated function imported explicitly, as with
`using Geometry: distance`, is reported at its uses rather than at the import,
since Julia warns when a deprecated method is called.

Functions with only some of their methods deprecated, such as `one`, of which
Base deprecates `one(::CartesianIndex)`, are reported by
[`inference/deprecated-call`](@ref diagnostic/reference/inference/deprecated-call)
instead, since whether a call reaches a deprecated method depends on the types
of its arguments.

#### [Captured boxed variable (`lowering/captured-boxed-variable`)](@id diagnostic/reference/lowering/captured-boxed-variable)

**Default severity**: `Information`

Reported when a variable is captured by a closure and requires "boxing" due to
being assigned multiple times. Captured boxed variables are stored in heap-allocated
containers (a.k.a. `Core.Box`), which can cause type instability and hinder
compiler optimizations.[^performance_tip]

[^performance_tip]:
    For detailed information about how captured variables affect performance,
    see Julia's [Performance Tips on captured variables](https://docs.julialang.org/en/v1/manual/performance-tips/#man-performance-captured).

Example:
```@diagnostics; codes = ["lowering/captured-boxed-variable"]
function captured_variable()
    x = 1
    f = () -> println(x)
    x = 2  # `x` is reassigned after capture
    return f
end
```

The diagnostic includes `relatedInformation` showing where the variable is
captured by closures and where else it is assigned:
```@diagnostics; codes = ["lowering/captured-boxed-variable"]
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
```@diagnostics; absent_codes = ["lowering/captured-boxed-variable"]
function not_boxed()
    x = 1
    f = () -> x  # OK: `x` is only assigned once
    return f
end
```

!!! tip "Workaround"
    When you need to capture a variable that changes, consider using a `let` block:
    ```@diagnostics; absent_codes = ["lowering/captured-boxed-variable"]
    function with_let()
        x = 1
        f = let x = x
            () -> x  # Captures the value of `x` at this point
        end
        x = 2
        return f()  # Returns 1, not 2
    end
    ```

    or mutable container like `Ref` to avoid direct assignment to the captured
    variable:
    ```@diagnostics; absent_codes = ["lowering/captured-boxed-variable"]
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

#### [Unconstrained static parameter (`lowering/unconstrained-static-parameter`)](@id diagnostic/reference/lowering/unconstrained-static-parameter)

**Default severity**: `Warning`

Static parameters that are declared by a method but do not appear in the type
of any function parameter. Such a type variable cannot be deduced when the
method is called and may be undefined when the method body or return type
annotation refers to it. This mirrors the warning Julia itself prints when
evaluating such a method definition.

Example:

```@diagnostics; codes = ["lowering/unconstrained-static-parameter"]
f(::T) where {T,S} = S
```

This diagnostic is about whether the type variable can be deduced at the call
site, not whether the static parameter is referenced in the method body. A
static parameter that appears in a function parameter type is not reported,
even if the body does not use it:

```@diagnostics; absent_codes = ["lowering/unconstrained-static-parameter"]
f(::T) where T = nothing  # OK: `T` appears in a function parameter type
```

Bounds on constrained type variables are also considered, but a bound reference
only constrains type variables declared earlier in the `where` clause:

```@diagnostics; codes = ["lowering/unconstrained-static-parameter"]
f(::T) where {S,T<:S} = S  # OK: `S` constrains the dispatched type variable `T`
f(::T) where {T<:S,S} = S
```

#### [Orphaned docstring (`lowering/orphaned-docstring`)](@id diagnostic/reference/lowering/orphaned-docstring)

**Default severity**: `Information`

Reported on string literals that look like docstrings but are not attached to
any definition, so they silently document nothing. Julia attaches a string
literal as a docstring only when:
- it appears at the top level, in a `module` body, in a `begin` block, or in a
  `struct` body (as a field docstring)
- the documented expression starts on the next line, without blank lines or
  comments in between
- it is a plain string literal, not a string macro such as `raw"..."`

Elsewhere, docstrings must be written with `@doc`, and docstrings in local
scope (e.g. in function bodies) are never attached.

Examples:

```@diagnostics; codes = ["lowering/orphaned-docstring"]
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

```@diagnostics; codes = ["lowering/orphaned-docstring"]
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

#### [Unused argument (`lowering/unused-argument`)](@id diagnostic/reference/lowering/unused-argument)

**Default severity**: `Information`

Function arguments that are declared but never used in the function body.
The argument is marked with the `Unnecessary` tag.[^unnecessary_tag]

By default, arguments with names starting with `_` are not reported; see
[`allow_unused_underscore`](@ref config/diagnostic/allow_unused_underscore).

Example:

```@diagnostics; codes = ["lowering/unused-argument"]
function unused_argument(x, y)
    return x + 1
end
```

!!! tip "Code action available"
    You can use the "Prefix with '_'" code action to quickly rename unused
    arguments, indicating they are intentionally unused.

#### [Unused local variable (`lowering/unused-local`)](@id diagnostic/reference/lowering/unused-local)

**Default severity**: `Information`

Local variables that are never used anywhere in their scope. The
variable is marked with the `Unnecessary` tag.[^unnecessary_tag]

By default, variables with names starting with `_` are not reported; see
[`allow_unused_underscore`](@ref config/diagnostic/allow_unused_underscore).

Example:

```@diagnostics; codes = ["lowering/unused-local"]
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

```@diagnostics; codes = ["lowering/unused-local"]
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

#### [Unused assignment (`lowering/unused-assignment`)](@id diagnostic/reference/lowering/unused-assignment)

**Default severity**: `Information`

Assignments to local variables whose values are never read. This
diagnostic targets individual assignments where the value is overwritten
or the function exits before the value is read. The assignment is
marked with the `Unnecessary` tag.[^unnecessary_tag]

This diagnostic does not overlap with
[`lowering/unused-local`](@ref diagnostic/reference/lowering/unused-local):
`unused-local` reports variables that are never used anywhere, while
`unused-assignment` reports specific assignments to variables that *are*
used elsewhere. For example:

```@diagnostics; codes = ["lowering/unused-assignment"]
function f(x::Bool)
    if x
        z = "Hi"
        println(z)  # z is used here, so `lowering/unused-local` is NOT reported
    end
    if x
        z = "Hey"   # but this assignment's value is never read → `lowering/unused-assignment`
    end
    return nothing
end
```

Compare with a fully unused variable, which only triggers `unused-local`:

```@diagnostics; codes = ["lowering/unused-local"]
function g()
    y = 42  # y is never used anywhere → `lowering/unused-local`
end
```

When the unused assignment expression is returned from tail position, the
diagnostic explains that the value is returned implicitly. For example, the
final assignment below returns the assignment expression's value, but the
binding `s` itself is not read after that assignment:

```@diagnostics; codes = ["lowering/unused-assignment"]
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

#### [Unused import (`lowering/unused-import`)](@id diagnostic/reference/lowering/unused-import)

**Default severity**: `Information`

Reported when an explicitly imported name is never used within the same module
space. This diagnostic helps identify unnecessary imports that can be removed
to keep your code clean. The unused name is marked with the `Unnecessary`
tag.[^unnecessary_tag]

Example:

```@diagnostics; codes = ["lowering/unused-import"]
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
    ```@diagnostics; codes = ["lowering/unused-import"]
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
    ```@diagnostics; absent_codes = ["lowering/unused-import"]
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
    ```@diagnostics; absent_codes = ["lowering/unused-import"]
    using Base: sin

    macro gencall(ex)
        :($(esc(ex)))
    end
    @gencall sin(42)  # `sin` is used here
    ```

#### [Unused global binding (`lowering/unused-global`)](@id diagnostic/reference/lowering/unused-global)

**Default severity**: `Information`

Reported when a package defines a global binding, such as a function, a type, a
constant, a macro, or a global variable, that is never used within the package.
Every definition of the binding is marked with the `Unnecessary`
tag.[^unnecessary_tag]

Example (`src/Geometry2D.jl`):

```@diagnostics-setup; workspace = "unused-global", file = "Project.toml"
name = "Geometry2D"
uuid = "3b8f2c1e-6d4a-4f7b-9e2c-5a1d8b3f7c60"
```

```@diagnostics; workspace = "unused-global", file = "src/Geometry2D.jl", codes = ["lowering/unused-global"]
module Geometry2D

export Point, norm2

struct Point
    x::Float64
    y::Float64
end

norm2(p::Point) = sq(p.x) + sq(p.y)
sq(x) = x * x

old_norm2(p::Point) = p.x * p.x + p.y * p.y

const ORIGIN = Point(0.0, 0.0)

end # module Geometry2D
```

This diagnostic scans all the source files of the package to detect usages, so
a binding is only reported when no file of the package uses it. The names
listed in `export` and `public` statements count as used, since they make up
the interface of the package, and so do the names that become public when the
package is loaded, e.g. with `@eval export $name`. The following definitions
are not reported either:

- Methods of the functions that the package does not own, such as
  `show(io::IO, p::Point)` after `import Base: show`, and `Base.show(io::IO, p::Point)`
- `__init__`, which Julia calls when it loads the module, and `main` defined
  with `@main`
- Definitions in quoted code, which may never be evaluated

This diagnostic is reported only for the [source files of a package](@ref analysis/full/files/package-source),
once full analysis has loaded all of them, since usages in the files that the
package does not include are not visible.

!!! warning "Limitations"
    - Usages outside the source files of the package, e.g. in its tests, its
      package extensions, or other packages, are not detected. Mark the
      bindings that are meant to be accessed from there as `public`, or turn
      off the diagnostic for them with [`diagnostic.patterns`](@ref config/diagnostic/patterns).
    - Names that the code builds at runtime are not detected as usages, e.g.
      `getfield(@__MODULE__, Symbol("handle_", kind))`. A quoted name such as
      `:name` in `getfield(@__MODULE__, :name)` counts as a usage of any
      binding of that name.
    - A binding used in its own definition, e.g. a recursive function that
      nothing else calls, is not reported. Neither is a binding used only by
      unused bindings, until they are removed.

#### [Unused label (`lowering/unused-label`)](@id diagnostic/reference/lowering/unused-label)

**Default severity**: `Information`

Reported when a `@label` is declared but never referenced by any `@goto`
in the same function body. The label is marked with the `Unnecessary`
tag.[^unnecessary_tag]

Example:

```@diagnostics; codes = ["lowering/unused-label"]
function unused_label()
    @label spare
    return 1
end
```

Because `@goto` cannot cross function boundaries, a `@label` in an outer
function is also unused even when an inner closure references the same
name:

```@diagnostics; codes = ["lowering/unused-label"]
function outer()
    @label here
    inner = () -> @goto here
    inner()
end
```

!!! tip "Code action available"
    Use the "Remove unused label" code action to delete the `@label` statement.

#### [Unreachable code (`lowering/unreachable-code`)](@id diagnostic/reference/lowering/unreachable-code)

**Default severity**: `Information`

Reported when code appears after a statement that always exits the
current block, making subsequent code unreachable. The code in the
`else` block of a `try` whose body always exits is also reported. The
unreachable code is marked with the `Unnecessary` tag.[^unnecessary_tag]

Example:

```@diagnostics; codes = ["lowering/unreachable-code"]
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

#### [Inactive code (`lowering/inactive-code`)](@id diagnostic/reference/lowering/inactive-code)

**Default severity**: `Hint`

Reported on `@static` branches that are not taken in the current environment.
JETLS evaluates `@static` conditions during analysis, so only the branch taken
on the analyzing machine (its OS, Julia version, etc.) is analyzed; the other
branches are excluded entirely, meaning LSP features such as diagnostics, hover,
and inlay hints are unavailable inside them. The inactive region is marked with
the `Unnecessary` tag,[^unnecessary_tag] so editors render it grayed out.

Example (analyzed on a non-Windows machine):

```@diagnostics; codes = ["lowering/inactive-code"]
function home_dir()
    @static if Sys.iswindows()
        ENV["USERPROFILE"]
    else
        ENV["HOME"]
    end
end
```

Unlike [`lowering/unreachable-code`](@ref diagnostic/reference/lowering/unreachable-code),
this does not indicate a problem: the branch is intentionally inactive here
and may be active in other environments, so no removal action is offered.

#### [Unsorted import names (`lowering/unsorted-import-names`)](@id diagnostic/reference/lowering/unsorted-import-names)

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

```@diagnostics; codes = ["lowering/unsorted-import-names"]
import Foo: c, a, b

export bar, @foo
```

!!! tip "Code action available"
    The "Sort import names" code action automatically fixes the ordering.
    When the sorted result exceeds 92 characters (
    [Julia's conventional maximum line length](https://docs.julialang.org/en/v1.14-dev/devdocs/contributing/formatting/#General-Formatting-Guidelines-for-Julia-code-contributions)),
    the code action wraps to multiple lines with 4-space continuation indent.

### [Top-level diagnostic (`toplevel/*`)](@id diagnostic/reference/toplevel)

Top-level diagnostics are reported by full analysis about how it loads your
code, at line granularity (see [Code loading](@ref diagnostic/stage/toplevel)).

#### [Top-level error (`toplevel/error`)](@id diagnostic/reference/toplevel/error)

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

```@diagnostics; codes = ["toplevel/error"]
struct ToplevelError
    x::Unexisting
end
```

```@diagnostics; codes = ["toplevel/error"]
using UnexistingPkg
```

JETLS stops loading your code as soon as it encounters a top-level error, so
code after the error is not analyzed, and
[Inference diagnostic](@ref diagnostic/reference/inference) for method bodies
will not be available until the error is resolved. Fixing the error may reveal
another one later in the code.

!!! tip "Check the package environment"
    A common case is an error indicating that a specific dependency cannot be
    loaded from the analyzed package's environment. This can happen when the
    environment has not been instantiated, or when `Project.toml` has changed
    but `Manifest.toml` has not been resolved. Run `Pkg.instantiate()` for an
    uninstantiated environment, or `Pkg.resolve()` when the manifest is out of
    date. Finally, verify that the package can be loaded successfully in a Julia
    REPL.

#### [Missing concretization (`toplevel/missing-concretization`)](@id diagnostic/reference/toplevel/missing-concretization)

**Default severity**: `Error`

A specialized top-level error reported when JET needs the actual value of a
top-level binding while loading code for analysis, but the binding was not
concretized. This often happens when a global binding is used to define a type
or method and JET cannot determine the binding's concrete value during analysis.
As with [`toplevel/error`](@ref diagnostic/reference/toplevel/error), JETLS
does not analyze the statement that needs the value or any code after it.
This diagnostic is specific to [script analysis](@ref analysis/full/modes/script).
Package analysis uses the catch-all concretization pattern `:(x_)` and
evaluates all top-level code.

For example, suppose `scripts/random-type.jl` contains:

```@diagnostics; file = "scripts/random-type.jl", codes = ["toplevel/missing-concretization"]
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
    `toplevel/missing-concretization` is reported when JET can track a required
    binding and determine that its concrete value is unavailable. An unevaluated
    top-level call may instead create or import bindings indirectly, for example
    through `@eval`. If JET cannot track those effects back to the call, it may
    only observe that the binding is undefined and report
    [`toplevel/error`](@ref diagnostic/reference/toplevel/error) with
    `UndefVarError`.

    For example, suppose `scripts/load-types.jl` contains:

    ```@diagnostics; file = "scripts/load-types.jl", codes = ["toplevel/error"]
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
    call and reports the generic `toplevel/error` instead.

    In this case, manually add the pattern to `.JETLSConfig.toml`:

    ```toml
    [[full_analysis.concretization_patterns]]
    pattern = "load_types()"
    path = "scripts/load-types.jl"
    ```

#### [Concretization timeout (`toplevel/concretization-timeout`)](@id diagnostic/reference/toplevel/concretization-timeout)

**Default severity**: `Error`

Reported when concretely executing a single top-level statement exceeds the
configured time limit (10 seconds by default). JETLS stops execution there and,
as with [`toplevel/error`](@ref diagnostic/reference/toplevel/error), does not
analyze that statement or any code after it. The diagnostic includes a stack
trace when available.
This is distinct from
[`toplevel/missing-concretization`](@ref diagnostic/reference/toplevel/missing-concretization):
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
    # (JETLS toplevel/concretization-timeout)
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

#### [Method overwrite (`toplevel/method-overwrite`)](@id diagnostic/reference/toplevel/method-overwrite)

**Default severity**: `Warning`

Reported when a method with the same signature is defined multiple times within
a package. This typically indicates an unintentional redefinition that
overwrites the previous method.

Example:

```@diagnostics; codes = ["toplevel/method-overwrite"]
function duplicate(x::Int)
    return x + 1
end

function duplicate(x::Int, y::Int=2)
    return x + y
end
```

The diagnostic includes a link to the original definition location via
`relatedInformation`, making it easy to navigate to the first definition.

#### [Abstract field type (`toplevel/abstract-field`)](@id diagnostic/reference/toplevel/abstract-field)

**Default severity**: `Hint`

Reported when a struct field has an abstract type, which can cause performance
issues due to type instability. Storing values in abstractly-typed fields
often prevents the compiler from generating optimized code.
Since abstract fields are often intentional, this diagnostic is reported as a
hint by default; raise its severity with
[pattern-based configuration](@ref config/diagnostic/patterns) to make it more
prominent.

Example:

```@diagnostics; codes = ["toplevel/abstract-field"]
struct MyStruct
    xs::Vector{Integer}
end

struct AnotherStruct
    data::AbstractVector{Int}
end
```

To fix this, use concrete types or parameterize your struct:

```@diagnostics; absent_codes = ["toplevel/abstract-field"]
struct MyStruct
    xs::Vector{Int}  # Concrete element type
end

struct AnotherStruct{T<:AbstractVector{Int}}
    data::T  # Parameterized field allows concrete types
end
```

!!! tip
    If you intentionally use abstract field types (e.g., in cases where data
    types are inherently only known at compile time[^nospecialize_tip]),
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

#### [Unsupported feature (`toplevel/unsupported-feature`)](@id diagnostic/reference/toplevel/unsupported-feature)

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

```@diagnostics; workspace = "unsupported-feature", file = "main.jl", codes = ["toplevel/unsupported-feature"]
rewrite(@nospecialize ex) = identity.(Ref{Any}(ex))
include(rewrite, "generated.jl")
```

#### [Analysis skipped (`toplevel/analysis-skipped`)](@id diagnostic/reference/toplevel/analysis-skipped)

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
  [top-level error](@ref diagnostic/reference/toplevel/error), since an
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
    [`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var)
    and [`inference/undef-global-var`](@ref diagnostic/reference/inference/undef-global-var).
    The diagnostic links to the excluded file as related information.

Skipped files receive no code-loading or inference diagnostics, apart from
this one. They also have no lowering diagnostics that require their module
context, such as
[`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var)
and [`lowering/unused-import`](@ref diagnostic/reference/lowering/unused-import)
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

```@diagnostics; workspace = "MyPkg", file = "ext/MyPkgSomeDepExt.jl", codes = ["toplevel/analysis-skipped"]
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

```@diagnostics; workspace = "MyPkg", file = "test/runtests.jl", codes = ["toplevel/analysis-skipped"]
using Test

@testset "MyPkg.jl" begin
    @testset "basics" include("test_basics.jl")
    @testset "expensive" include("test_expensive.jl")
    @testset "utilities" include("test_utilities.jl")
end
```

#### [Analysis stopped (`toplevel/analysis-stopped`)](@id diagnostic/reference/toplevel/analysis-stopped)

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
[`toplevel/analysis-skipped`](@ref diagnostic/reference/toplevel/analysis-skipped)).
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

```@diagnostics; workspace = "analysis-stopped", file = "main.jl", codes = ["toplevel/analysis-stopped"]
include("generated.jl")
```

### [Inference diagnostic (`inference/*`)](@id diagnostic/reference/inference)

Inference diagnostics come from JET.jl's type inference during full analysis.
On Julia 1.14 and later, they cover the code they report, apart from most code
within macro calls, and otherwise the whole line (see
[Type inference](@ref diagnostic/stage/inference)).

Each corresponds to a concrete Julia runtime error that JET detects statically,
before the code runs:

- [`inference/undef-global-var`](@ref diagnostic/reference/inference/undef-global-var) → `UndefVarError`
- [`inference/field-error`](@ref diagnostic/reference/inference/field-error) → `FieldError`
- [`inference/bounds-error`](@ref diagnostic/reference/inference/bounds-error) → `BoundsError`
- [`inference/method-error`](@ref diagnostic/reference/inference/method-error) → `MethodError` (no matching method, or an unsupported keyword argument)
- [`inference/undef-keyword`](@ref diagnostic/reference/inference/undef-keyword) → `UndefKeywordError`
- [`inference/type-error/*`](@ref diagnostic/reference/inference/type-error) → `TypeError` (failing type assertion, non-boolean condition, keyword-value type mismatch, or invalid `invoke` call)

In addition, [`inference/failing-test`](@ref diagnostic/reference/inference/failing-test)
reports a `@test` or `@test_throws` that always fails.

#### [Undefined global variable (`inference/undef-global-var`)](@id diagnostic/reference/inference/undef-global-var)

**Default severity**: `Warning`

References to undefined global variables, detected through full analysis. This
diagnostic can detect comprehensive cases including qualified references
(e.g., `Base.undefvar`). Position information is reported on a line basis.

Example:

```@diagnostics; codes = ["inference/undef-global-var"]
function undef_global_var(x)
    Base.Math.sinkernel(x)
end
```

For faster feedback while editing, see
[`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var)
(source: `JETLS/live`), which reports a subset of undefined variable cases with
accurate position information.

To avoid reporting the same problem twice, this diagnostic is not reported for
an undefined variable that `lowering/undef-global-var` reports in the same file
when full analysis completes. It is still reported when, under
[pattern-based configuration](@ref config/diagnostic/patterns),
`lowering/undef-global-var` is turned off or has a lower severity than this
diagnostic.

#### [Field error (`inference/field-error`)](@id diagnostic/reference/inference/field-error)

**Default severity**: `Warning`

Access to non-existent struct fields. This diagnostic is reported when code
attempts to access a field that doesn't exist on a struct type.

Example:

```@diagnostics; codes = ["inference/field-error"]
struct MyStruct
    property::Int
end
function field_error()
    x = MyStruct(42)
    return x.propert
end
```

#### [Bounds error (`inference/bounds-error`)](@id diagnostic/reference/inference/bounds-error)

**Default severity**: `Warning`

Out-of-bounds field access by index. This diagnostic is reported when code
attempts to access a struct field using an integer index that is out of bounds,
such as `getfield(x, i)` or tuple indexing `tpl[i]`.

!!! note
    This diagnostic is not reported for arrays, since the compiler doesn't
    track array shape information.

Example:

```@diagnostics; codes = ["inference/bounds-error"]
function bounds_error(tpl::Tuple{Int})
    return tpl[2]
end
```

#### [Method error (`inference/method-error`)](@id diagnostic/reference/inference/method-error)

**Default severity:** `Warning`

Function calls where no unique matching method can be found for the inferred
argument types. This diagnostic detects potential `MethodError`s that would
occur at runtime.

When no method matches, the diagnostic explains that the function exists but
has no method for the inferred combination of argument types. It also includes
up to three closest candidates:

```@diagnostics; codes = ["inference/method-error"]
sin('4')
```

When multiple union-split signatures fail to find matches, the diagnostic will
report all failed signatures:

```@diagnostics; codes = ["inference/method-error"]
only_int(x::Int) = 2x

function union_split_method_error(x::Union{Int,String})
    return only_int(x)
end
```

Passing a keyword argument that the called method does not accept, which
raises a `MethodError` at runtime, is also reported under this code:

```@diagnostics; codes = ["inference/method-error"]
kwfunc(; kw1=nothing, kw2=nothing) = (kw1, kw2)

kwfunc(; kw3=42)
```

Ambiguous calls are identified separately and include the conflicting methods
and, when available, a possible disambiguating signature:

```@diagnostics; codes = ["inference/method-error"]
ambiguous(x, y::Int) = x + y
ambiguous(x::Int, y) = x - y

ambiguous(1, 2)
```

Within a union-split call, ambiguous branches are reported separately from
branches where no method matches.

Calls with `invoke` are reported when no unique method is found for the
signature that they specify, since `invoke` looks up the method for that
signature instead of the argument types:

```@diagnostics; codes = ["inference/method-error"]
double(x::Int) = 2x

invoke_double(x::Int) = invoke(double, Tuple{Integer}, x)
```

#### [Undefined keyword (`inference/undef-keyword`)](@id diagnostic/reference/inference/undef-keyword)

**Default severity:** `Warning`

Calls that omit a required keyword argument (a keyword declared without a
default value). Julia raises an `UndefKeywordError` at runtime in this case.

Examples:

```@diagnostics; codes = ["inference/undef-keyword"]
required_keyword(pos; key) = (pos, key)

required_keyword(42)
```

To avoid false positives, this is only reported when the keyword is
statically known to be missing on every path; calls that forward keywords
dynamically (e.g. `f(; kwargs...)`) are not flagged.

#### [Type error (`inference/type-error`)](@id diagnostic/reference/inference/type-error)

All `inference/type-error/*` codes report a `TypeError` raised at runtime. They
share the `inference/type-error/` prefix, so a configuration pattern like
`inference/type-error/.*` adjusts the whole group at once.

##### [Keyword argument type error (`inference/type-error/keyword`)](@id diagnostic/reference/inference/type-error/keyword)

**Default severity:** `Warning`

Keyword arguments passed with a value whose type does not match the keyword's
declared type. Julia inserts a type assertion in the keyword sorter and raises
a `TypeError` at runtime in this case.

Examples:

```@diagnostics; codes = ["inference/type-error/keyword"]
typed_keyword(; key::Int=0) = key

typed_keyword(; key=1.0)
```

To avoid false positives, this is only reported when the value type can never
match the declared type; calls where the value may match for some runtime
values are not flagged.

##### [`invoke` type error (`inference/type-error/invoke`)](@id diagnostic/reference/inference/type-error/invoke)

**Default severity:** `Warning`

Calls with `invoke` whose signature argument is not a tuple type, or whose
arguments do not match that signature. Julia checks these before looking up
the method and raises a `TypeError` at runtime.

Examples:

```@diagnostics; codes = ["inference/type-error/invoke"]
invoke_sin1(x::Float64) = invoke(sin, Float64, x)

invoke_sin2(x::Float64) = invoke(sin, Tuple{Int}, x)
```

This is only reported when inference can prove that the call fails, e.g. not
when an argument may match the signature for some runtime values. When the
signature is valid but no unique method is found for it, the call is reported
as [`inference/method-error`](@ref diagnostic/reference/inference/method-error)
instead.

##### [Type assertion error (`inference/type-error/type-assert`)](@id diagnostic/reference/inference/type-error/type-assert)

**Default severity:** `Warning`

Type assertions that are guaranteed to fail. Julia raises a `TypeError` at
runtime when a value does not satisfy a type assertion like `x::T`.

Example:

```@diagnostics; codes = ["inference/type-error/type-assert"]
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

##### [Non-boolean condition (`inference/type-error/non-bool-cond`)](@id diagnostic/reference/inference/type-error/non-bool-cond)

**Default severity:** `Warning`

Non-boolean values used in boolean context, such as `if` or `while` conditions.
Julia requires conditions to be strictly `Bool`; using other types will raise a
`TypeError` at runtime.

Examples:

```@diagnostics; codes = ["inference/type-error/non-bool-cond"]
function non_boolean_example()
    x = 1
    if x
        return "truthy"
    end
end
```

When union-split types include non-boolean branches:

```@diagnostics; codes = ["inference/type-error/non-bool-cond"]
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

    ```@diagnostics; codes = ["inference/type-error/non-bool-cond"]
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

    ```@diagnostics; absent_codes = ["inference/type-error/non-bool-cond"]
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

###### [Legacy diagnostic code (`inference/non-boolean-cond`)](@id diagnostic/reference/inference/non-boolean-cond)

`inference/non-boolean-cond` is a deprecated code alias for
`inference/type-error/non-bool-cond`. It is kept for existing documentation
links and diagnostic pattern configurations for now, but this compatibility
support may be removed in a future release. A diagnostic pattern that matches
it literally is reported as
[`config/deprecated-value`](@ref diagnostic/reference/config/deprecated-value).

#### [Failing test (`inference/failing-test`)](@id diagnostic/reference/inference/failing-test)

**Default severity:** `Warning`

`@test`s whose expression is inferred to always evaluate to `false` or to a
non-boolean value. Test.jl records such a test as a failure whenever it runs.

Examples:

```@diagnostics; codes = ["inference/failing-test"]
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

```@diagnostics; codes = ["inference/failing-test"], absent_codes = ["inference/method-error"]
using Test

@testset "example" begin
    @test_throws ArgumentError parse(Int, 42)
end
```

Since the expression of `@test_throws` is expected to throw, the errors in it,
e.g. the `MethodError` of `parse(Int, 42)` above, are not reported by the
other inference diagnostics, nor are the undefined names in it by
[`lowering/undef-global-var`](@ref diagnostic/reference/lowering/undef-global-var).

Only the tests in top-level code, including the code in `@testset`s, are
reported, not those in function bodies. Tests expected to fail, i.e.
`@test_broken` and `@test ex broken=true`, are not reported. Note that
`@test false` is reported as well, so use e.g. `error("unreachable")` to mark
code that should not be reached.

JETLS analyzes test sets as if they were declared with `failfast=true`, where
a failing test aborts the test set. So it analyzes the code after `@test ex`
assuming that `ex` is `true`, and does not analyze the code after a test that
always fails:

```@diagnostics; codes = ["inference/failing-test"], absent_codes = ["inference/method-error"]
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

#### [Deprecated call (`inference/deprecated-call`)](@id diagnostic/reference/inference/deprecated-call)

**Default severity:** `Information`

Calls to methods deprecated with `@deprecate`. The message is the
deprecation warning that Julia prints when the method is called, which includes
the suggested replacement. This covers functions with only some of their
methods deprecated, since the inferred types of the arguments tell which
methods a call reaches:

```@diagnostics; codes = ["inference/deprecated-call"]
unit(i::CartesianIndex) = one(i)
```

When an argument has a `Union` of a few types, JETLS considers each of the types
separately, and reports the call if it matches only deprecated methods for any
of them. For example, the following call is reported because it calls the
deprecated `one(::CartesianIndex)` when `x` is a `CartesianIndex`, even though
it calls a method that is not deprecated when `x` is an `Int`:

```@diagnostics; codes = ["inference/deprecated-call"]
unit(x::Union{CartesianIndex,Int}) = one(x)
```

On the other hand, a call whose abstract argument types also match methods that
are not deprecated is not reported, since which of them the call reaches depends
on the runtime types of its arguments:

```@diagnostics; absent_codes = ["inference/deprecated-call"]
abstract type Shape end
struct Circle <: Shape end
struct Square <: Shape end
area(::Circle) = 1.0
area_of_square(::Square) = 1.0
@deprecate area(s::Square) area_of_square(s)

total_area(s::Shape) = area(s)
```

Such a call is still reported where JETLS analyzes the code with the arguments
of the deprecated types, e.g. when `total_area` is called with a `Square`.

Most uses of functions whose methods are all deprecated are reported by
[`lowering/deprecated-function`](@ref diagnostic/reference/lowering/deprecated-function)
instead.

### [Configuration diagnostic (`config/*`)](@id diagnostic/reference/config)

Configuration diagnostics report issues in the [`.JETLSConfig.toml`](@ref config)
file (see [Configuration](@ref diagnostic/stage/config)).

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
but the key may stop being recognized in a future release.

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
release.

```@diagnostics; file = ".JETLSConfig.toml", codes = ["config/deprecated-value"]
[full_analysis]
auto_instantiate = true
```

It is also reported on a deprecated diagnostic code that a
[diagnostic pattern](@ref config/diagnostic/patterns) matches literally with
`match_by = "code"` and `match_type = "literal"`:

```@diagnostics; file = ".JETLSConfig.toml", codes = ["config/deprecated-value"]
[[diagnostic.patterns]]
pattern = "inference/non-boolean-cond"
match_by = "code"
match_type = "literal"
severity = "off"
```

!!! tip "Code action available"
    Use the "Replace `…` with `…`" code action to replace the value with the
    new one.

### [TestRunner diagnostic (`testrunner/*`)](@id diagnostic/reference/testrunner)

TestRunner diagnostics come from manually running tests via the
[TestRunner integration](@ref testrunner), at line granularity
(see [Test execution](@ref diagnostic/stage/testrunner)).

#### [Test failure (`testrunner/test-failure`)](@id diagnostic/reference/testrunner/test-failure)

**Default severity**: `Error`

Test failures reported by [TestRunner integration](@ref testrunner) that happened during
running individual `@testset` blocks or `@test` cases.

Example of running the `@testset`:

```@diagnostics; file = "test/runtests.jl", codes = ["testrunner/test-failure"]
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

## [Configuration](@id diagnostic/configuring)

You can configure which diagnostics are shown and at what [severity level](@ref diagnostic/severity)
under the `[diagnostic]` section. This allows you to customize JETLS's
behavior to match your project's coding standards and preferences.

```@example
nothing # This is an internal comment for this documentation: # hide
nothing # Use H6 for subsections in this section so that the `@contents` block above works as intended. # hide
```

###### [Common use cases](@id diagnostic/configuring/common-use-cases)

Suppress specific macro expansion errors:

```toml
[[diagnostic.patterns]]
pattern = "Macro name `MyPkg.@mymacro` not found"
match_by = "message"
match_type = "literal"
severity = "off"
```

Diagnostic messages may change in any JETLS release, so such message patterns
may need updating after upgrading JETLS; see
[`[[diagnostic.patterns]]`](@ref config/diagnostic/patterns).

Apply different settings for test files:

```toml
# Downgrade unused arguments to hints in test files
[[diagnostic.patterns]]
pattern = "lowering/unused-argument"
match_by = "code"
match_type = "literal"
severity = "hint"
path = "test/**/*.jl"

# Disable all diagnostics for generated code
[[diagnostic.patterns]]
pattern = ".*"
match_by = "code"
match_type = "regex"
severity = "off"
path = "gen/**/*.jl"
```

Disable unused variable warnings during prototyping:

```toml
[[diagnostic.patterns]]
pattern = "lowering/(unused-argument|unused-local|unused-assignment)"
match_by = "code"
match_type = "regex"
severity = "off"
```

Make inference diagnostic less intrusive:

```toml
[[diagnostic.patterns]]
pattern = "inference/.*"
match_by = "code"
match_type = "regex"
severity = "hint"
```

For complete configuration options, severity values, pattern matching syntax,
and more examples, see the [`[diagnostic]` configuration](@ref config/diagnostic)
section in the [JETLS configuration](@ref config) page.

[^unnecessary_tag]: The `Unnecessary` [diagnostic tag](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnosticTag)
    indicates that the marked code is unnecessary or unused, which
    causes editors to display it as faded/grayed out.
