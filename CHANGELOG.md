# CHANGELOG

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

> [!note]
> JETLS uses date-based versioning (`YYYY-MM-DD`) rather than semantic versioning,
> as it is not registered in General due to environment isolation requirements.
>
> Each dated section below corresponds to a release that can be installed via
> `Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="YYYY-MM-DD")`
>
> To install the latest version regardless of date, re-run the installation command:
> ```bash
> julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="release")'
> ```

## Unreleased

- Commit: [`HEAD`](https://github.com/aviatesk/JETLS.jl/commit/HEAD)
- Diff: [`8db6aa3...HEAD`](https://github.com/aviatesk/JETLS.jl/compare/8db6aa3...HEAD)

### Announcement

> [!important]
> JETLS supports Julia 1.12.2 through 1.13.
> Until Julia 1.14 is released, JETLS supports it on a best-effort basis, and only its latest prerelease at the time of each JETLS release; earlier 1.14 prereleases are not supported.
> It also runs on Julia 1.15 nightly builds, but may break at any time as Julia changes.
> It does not support Julia 1.12.1 or earlier.

> [!tip]
> JETLS runs noticeably faster on Julia 1.14 than on Julia 1.13, and even faster on the [optimized builds of Julia 1.14](https://discourse.julialang.org/t/julia-v1-14-0-rc1-is-now-available/143977#p-653776-optimized-and-assertion-builds-experimental-1), which juliaup provides as the `+opt` channels:
> for example, compared with Julia 1.13, `jetls check` on an optimized build of Julia 1.14 takes about _50%_ less time on the JETLS repository ([scripts/selfcheck.sh](https://github.com/aviatesk/JETLS.jl/blob/master/scripts/selfcheck.sh)), and _35–50%_ less on mid-sized packages such as [JSON3.jl](https://github.com/quinnj/JSON3.jl), [DataStructures.jl](https://github.com/JuliaCollections/DataStructures.jl) and [Graphs.jl](https://github.com/JuliaGraphs/Graphs.jl).
> Most of this comes from Julia 1.14 itself, and the optimized build saves a few percent more.
> See [Prerequisites](https://aviatesk.github.io/JETLS.jl/release/#index/server-installation/prerequisites) for how to run `jetls` on one.

> [!warning]
> JETLS currently has a known memory leak issue where memory usage grows with each re-analysis (https://github.com/aviatesk/JETLS.jl/issues/357).
> As a temporary workaround, you can disable full-analysis for specific files using the [`analysis_overrides` initialization option](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/analysis_overrides):
> ```jsonc
> // VSCode settings.json example
> {
>   "jetls-client.initializationOptions": {
>     "analysis_overrides": [
>       { "path": "src/**/*.jl" },
>       { "path": "test/**/*.jl" }
>     ]
>   }
> }
> ```
> This disables full analysis for matched files; see [Files without full analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/live/fallback) for what remains available for them.
> Note that `analysis_overrides` is provided as a temporary workaround and may be removed or changed at any time. A proper fix is being worked on.
>
> Note: Path glob patterns use `/` as the separator on all platforms, including Windows; backslashes are not supported as separators.

### Fixed

- Fixed packages that write to `stdout` or read from `stdin` when full analysis loads them, e.g. in their `__init__` function, corrupting the [`stdio`](https://aviatesk.github.io/JETLS.jl/release/launching/#stdio) connection or making the analysis wait for input forever.
  Their output now goes to `stderr` with `stdio`, and `stdin` is now always empty for them.
  This only keeps JETLS running: packages that read from `stdin` when they are loaded are [discouraged and not supported](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/modes/package).
- Fixed false positive [`field/read/missing`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/read/missing) and [`field/write/missing`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/write/missing) diagnostics for types whose `getproperty` or `setproperty!` method accesses a field only if it exists and otherwise falls back to something else, such as `plot.colormap` on a Makie plot.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1174)

## 2026-12-29

- Commit: [`8db6aa3`](https://github.com/aviatesk/JETLS.jl/commit/8db6aa3)
- Diff: [`3c2566a...8db6aa3`](https://github.com/aviatesk/JETLS.jl/compare/3c2566a...8db6aa3)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-29")'
  ```

### Changed

- `JETLS/save` diagnostics are now also updated when `.jl` files change on disk without being saved in the editor, e.g. when a coding agent edits them or you switch Git branches.
  Previously they stayed outdated until you saved a file of the same package or script in the editor, and even then the edits made on disk to files open in the editor were not taken into account.
  Creating a file that an `include` failed to find, and deleting files, now update them too.
  See [When full analysis runs](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/timing) for the details.

- [`[full_analysis] debounce`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/debounce) is now the longest time to wait after a save before full analysis starts, and its default is now `5.0` instead of `1.0`.
  Full analysis still usually starts 1 second after the last save.
  Only when files are saved again right after a reanalysis does it also wait for as long as that reanalysis took, so that frequent saves, e.g. by a coding agent, no longer keep JETLS analyzing a large package all the time.
  With the same value, full analysis never starts later than before; set `debounce = 1.0` to keep the previous default behavior.

- Lowering-based diagnostics, semantic highlighting, references and rename are now faster on code with many quoted symbols such as `:name` or many macro calls in one top-level statement.
  This also removes the slowdown that the [`binding/unused/global`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/binding/unused/global) diagnostic added in 2026-12-18 on such code:
  for example, the lowering-based diagnostics of [JuliaInterpreter.jl](https://github.com/JuliaDebug/JuliaInterpreter.jl) now take about 25% less time than in [2026-12-18](#2026-12-18), and about 12% less than before it.

- The first method signature completion of a session now takes about a quarter of the time or less to show its return type and documentation:
  for example, about 0.2 seconds instead of 1.1 for `replace(` on Julia 1.13.

- `jetls check` now takes about 15–25% less time on small packages, since more of the code that analyzes packages is precompiled:
  for example, about 3.6 seconds instead of 4.6 for [OrderedCollections.jl](https://github.com/JuliaCollections/OrderedCollections.jl) on Julia 1.13.

- `jetls check` now starts about 0.2 seconds faster on files that don't belong to a project with a `Project.toml`:
  for example, a small script takes about 1.0 second instead of 1.2 on Julia 1.13.

- `jetls check` on a project now takes about 5–12% less time from the second run on, as long as the environment of the project doesn't change:
  for example, about 1.9 seconds instead of 2.2 for [Glob.jl](https://github.com/vtjnash/Glob.jl) on Julia 1.13.
  To do so, JETLS now records in the Julia depot which environments are ready for analysis.

### Fixed

- Fixed `client:supports_method(...)` returning `false` in Neovim's `LspAttach` event for LSP features such as inlay hints, code actions and formatting.
  Configurations that check it there, such as the inlay hint toggle of [kickstart.nvim](https://github.com/nvim-lua/kickstart.nvim) and the format-on-save example of `:help lsp-attach`, silently skipped their setup for JETLS.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1157)

- Fixed false [`binding/undef/global`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/binding/undef/global) reports on the arguments of a short-form inner constructor in a `@kwdef` struct:
  ```julia
  @kwdef struct A
      x::Int = 1
      A(y) = new(y)  # `y` was reported as undefined
  end
  ```
  Problems in the body of such a constructor, which were silently ignored, are now reported as well.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1158)

- Fixed false positive [`binding/unused/global`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/binding/unused/global) diagnostics for globals used only in quoted code, such as `helper` in `:($MyPkg.helper($x))` or in a macro's `quote` that also contains `const` or `struct`.

- Fixed false [`binding/unused/local`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/binding/unused/local) reports for local variables used only in quoted code within `Threads.@spawn`, such as `x` in `Threads.@spawn g(:(h($x)))`.

- Fixed completion, hover and inlay hints showing wrong or imprecise types in scripts, notebooks and tests for code that reads a constant that full analysis does not evaluate, such as `NAMES` below:
  ```julia
  const NAMES = readlines("names.txt")
  label(i::Int) = NAMES[i]
  first_label(ids::Vector{Int}) = first(Iterators.map(label, ids))  # the return type was shown as `Union{}`
  shout(ids::Vector{Int}) = [uppercase(name) for name in Iterators.map(label, ids)]  # `name` was shown as `Any`
  ```

- Fixed false diagnostics in scripts, notebooks and tests with the [`reuse_native_inference`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/reuse_native_inference) initialization option for code that reads a constant that full analysis does not evaluate, such as `NAMES` below:
  ```julia
  const NAMES = readlines("names.txt")
  label(i::Int) = i == 0 ? nothing : NAMES[i]
  println(map(label, (0, 0)))
  function first_name(ids::NTuple{2,Int})
      ids[1] > 0 || return ""
      names = map(label, ids)
      return names[1]::String  # reported as a value of type `Nothing`
  end
  ```

- Fixed references and rename missing the names interpolated into quoted code within many macro calls.
  For example, renaming `val` or `name` below changed only its definition and broke the code:
  ```julia
  macro m()
      val = gensym()
      return :(@views $val[1])
  end
  for name in (:f, :g)
      @eval Base.@constprop :none $name(x) = x
  end
  ```
  References and rename also missed the names used next to several interpolated arguments, such as `helper` in `:(f($a, $b) = helper($a, $b))`, and those interpolated into a quote within other quoted code, such as `x` in `@eval f(x) = :(g($x))`.

- Fixed hover and inlay hints showing `Core.CodeInfo` in the type of the body of a short-form method definition.
  For example, `x` in the body of `f(x::Int) = x` was shown as `Union{Int64, Core.CodeInfo}` instead of `Int64`.

- Fixed inlay hints on branching expressions, such as `if` blocks and `cond ? a : b`, including the return types of the closures defined inside them.
  For example, `b ? [string(x) for x in xs] : String[]` was shown as `Union{String, Vector{String}}` instead of `Vector{String}`.

- Fixed hover and inlay hints showing `Core.Box` for variables that are reassigned and captured by a closure, and for the `let` blocks that declare them.
  For example, the `let` block in `f(xs::Vector{Int}) = let s = 0; foreach(x -> s += x, xs); s; end` was shown as `Core.Box`.

- Fixed hover and inlay hints showing the types of internal variables for the argument of `x -> ...` when its type is unknown, and for the right-hand side of destructuring assignments.
  For example, `x` in `f(xs) = foreach(x -> println(x), xs)` was shown as `Core.OpaqueClosure{Tuple{Any}, Nothing}`, and `xs` in `a, b = xs` as `Union{Int64, Vector{Int64}}` instead of `Vector{Int64}`.

- Fixed hover on an unannotated vararg argument, such as `x` in `f(x...) = x`, showing `Core.TypeofVararg`.
  The inlay hint `x::TypeofVararg` on `(x...) -> x` is fixed as well.

- Fixed hover, inlay hints and other type-aware features treating a vararg argument as `Any` in the body of a method.
  For example, `x` and `x[1]` in `f(x::Int...) = x[1]` are now shown as `Tuple{Vararg{Int64}}` and `Int64`.

- Fixed hover, inlay hints and other type-aware features not working on code with a closure argument annotated with a fixed-length `Vararg`, such as `(xs::Vararg{Int,2}) -> xs`.
  With `(xs::Vararg{Int}) -> xs`, `xs` was shown as `Int64` instead of `Tuple{Vararg{Int64}}`.

- Fixed hover, inlay hints and other type-aware features not working on code that calls a local function with a wrong number of arguments when the types of its parameters can't be inferred, such as `f(y) = (g(x::typeof(y)) = x; g(1, 2))`.

- Fixed method signature completion not showing the return type of methods without a docstring.

- Fixed a memory leak where hover, inlay hints and other type-aware features kept a small amount of memory for each closure in the analyzed code every time they analyzed it, so that the memory usage of the server grew as you kept editing.

- Fixed top-level errors, such as [`code-loading/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/code-loading/error), not being reported anywhere when they occur in a file that full analysis did not reach before, such as a file that you have just added with `include`, or one after a top-level error that you have just fixed.
  Opening and saving the file did not show the error either.

## 2026-12-18

- Commit: [`3c2566a`](https://github.com/aviatesk/JETLS.jl/commit/3c2566a)
- Diff: [`5bd1876...3c2566a`](https://github.com/aviatesk/JETLS.jl/compare/5bd1876...3c2566a)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-18")'
  ```

### Added

- Added the [`binding/unused/global`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/binding/unused/global) diagnostic, which reports the global bindings that a package defines but never uses, such as functions, types, constants, macros, and global variables.
  It is reported for the source files of a package, and the names listed in `export` and `public` statements count as used.
  Usages outside the source files of the package, e.g. in its tests, are not detected yet; see the documentation for the limitations.

### Changed

- Full analysis and type-aware features such as hover and inlay hints are now faster on code that checks a field of a struct in a branch and then passes the struct, along with other arguments, to other functions.
  For example, `jetls check` on JETLS itself ([scripts/selfcheck.sh](https://github.com/aviatesk/JETLS.jl/blob/master/scripts/selfcheck.sh)) takes about 23% less time on Julia 1.13, and about 54% less on an optimized build of Julia nightly.
  In exchange, the functions called this way are no longer analyzed with what the branch found out about the field, so the results of these calls may be inferred less precisely.
  This changed no diagnostics on the JETLS repository, but can cause a false diagnostic like the one below:
  ```julia
  struct Node
      kind::Symbol
      value::Any
  end
  getvalue(node::Node, default::String) = node.kind === :int ? node.value::Int : default

  function increment(node::Node, default::String)
      if node.kind === :int
          # `getvalue(node, default)` is now inferred as `Union{Int,String}` instead of `Int`
          return getvalue(node, default) + 1 # no matching method found `+(::String, ::Int64)` (JETLS call/no-method)
      end
      return 0
  end
  ```
  Annotating the called method, `getvalue` here, with `Base.@constprop :aggressive` restores the previous precision.

- The [`reuse_native_inference`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/reuse_native_inference) initialization option now also applies to the type inference behind type-aware features such as hover, inlay hints and completion, so that it does not infer the code of dependencies again.

## 2026-12-16

- Commit: [`5bd1876`](https://github.com/aviatesk/JETLS.jl/commit/5bd1876)
- Diff: [`3157c3f...5bd1876`](https://github.com/aviatesk/JETLS.jl/compare/3157c3f...5bd1876)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-16")'
  ```

### Breaking

- Diagnostic codes are now named after the problem they report rather than the analysis that reports it, and grouped by domain, such as `binding/*`, `call/*`, `control/*`, and `code-loading/*`.
  For example, an undefined global variable is now reported as `binding/undef/global` both as you edit (formerly `lowering/undef-global-var`) and when you save (formerly `inference/undef-global-var`).
  The [source](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) of a diagnostic (`JETLS/live`, `JETLS/save`, or `JETLS/extra`) still tells which analysis reported it, and [Legacy codes](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/legacy-codes) lists how the old codes map to the new ones.
  - [Diagnostic patterns](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns) that match the old codes keep applying for now to the diagnostics they used to match: `lowering/undef-global-var` applies only to the `binding/undef/global` diagnostics reported as you edit.
    A pattern that matches an old code literally is reported as [`config/deprecated-value`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/config/deprecated-value), with a quick fix that replaces it with the new code, which may apply to more diagnostics than before.
  - `inference/method-error` is split into [`call/no-method`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/call/no-method), [`call/ambiguous-method`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/call/ambiguous-method), and [`call/keyword/unsupported`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/call/keyword/unsupported), and `inference/field-error` into [`field/read/missing`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/read/missing) and [`field/write/missing`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/write/missing); patterns that match them literally get no quick fix.
  - A regex pattern that matches any of the new codes is matched against the new codes only, so `^(?!toplevel/analysis-skipped$).*` now also applies to `code-loading/skipped`, the new code of `toplevel/analysis-skipped`. Update such patterns to the new codes, e.g. `^(?!code-loading/skipped$).*`.

### Added

- Added [comment directives](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/configuring/comment-directives) that suppress diagnostics at specific places in your code (Closed https://github.com/aviatesk/JETLS.jl/issues/414):
  ```julia
  function port(config::Dict{String,String})
      # jetls: disable-next=call/no-method -- `load_config` always sets "port"
      return parse(Int, get(config, "port", nothing))
  end

  on_click(event) = nothing  # jetls: disable-line=binding/unused/argument
  ```
  - `disable-next` on a line of its own covers the code that follows, such as a statement or an argument, and `disable-line` after code covers its own line.
    Codes are comma-separated, and a reason may follow `--` with a space on each side. Directives apply to the `JETLS/live` and `JETLS/save` diagnostics.
  - `expect-next` and `expect-line` also suppress diagnostics, but report [`directive/unfulfilled`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/directive/unfulfilled), a warning, when no diagnostic of a listed code is reported there, e.g. once JETLS stops reporting a false positive.
    For `disable-*` directives, such codes are reported as [`directive/unused`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/directive/unused) instead, at the `Information` severity, which does not fail `jetls check` by default.
  - Directives and codes that JETLS ignores, such as unknown or legacy codes and a `disable-next` directive after code, are reported as [`directive/invalid`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/directive/invalid).
  - The "Disable `<code>` for this statement" quick fix inserts a `disable-next` directive above the statement of a diagnostic, or adds the code to the one already there. Other quick fixes remove the codes reported as `directive/unfulfilled` or `directive/unused`.

- Added [`field/write/readonly`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/write/readonly) diagnostic that reports writes to fields that cannot be changed: fields of immutable structs, such as `p.x = 1` where `p` is a `struct` instance, and `const` fields of mutable structs.

### Changed

- [`field/write/missing`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/write/missing) is now also reported for writes to missing fields of immutable structs, for modifications of missing fields with `@atomic`, such as `@atomic x.a += 1`, and for each type that the receiver may be: `x.a = 1` where `x::Union{Nothing,T}` reports the `Nothing` case, as [`field/read/missing`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/field/read/missing) does for `x.a`.

- Completion in comments now offers only LaTeX symbols, emojis, and the names and codes of `# jetls:` directives.

### Fixed

- Fixed [`docstring/orphaned`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/docstring/orphaned) being reported on a field docstring separated from its field by blank lines or comments, which Julia still attaches to the field.
  Such field docstrings are now also listed among the discarded ones when the struct itself has no docstring.

## 2026-12-12

- Commit: [`3157c3f`](https://github.com/aviatesk/JETLS.jl/commit/3157c3f)
- Diff: [`1be817a...3157c3f`](https://github.com/aviatesk/JETLS.jl/compare/1be817a...3157c3f)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-12")'
  ```

### Changed

- Improved the analysis of code using `@time`, `@timev`, `@showtime`, `@elapsed`, `@allocated`, `@allocations`, `@timed`, `@boundscheck`, and `@evalpoly`.

### Fixed

- Fixed top-level code containing macro calls whose arguments are not valid Julia code on their own, such as `_` in the patterns of `@match`, being left out of the analysis of which bindings names refer to.
  References, rename, document highlights, and features on local bindings such as go-to-definition and hover did not work in such code, and names defined or used only in it could cause false diagnostics such as `lowering/unused-import`.
  For example, `sin` below was reported as an unused import, renaming `y` was not available, and renaming `f` from elsewhere left `f(y)` unrenamed:
  ```julia
  using MLStyle: @match
  using Base: sin
  function g(x, y)
      @match x begin
          Some(v) => sin(v)
          _ => f(y)
      end
  end
  ```
  As before, JETLS analyzes the arguments of macros it does not support natively, such as `@match`, only approximately, as if the macro calls were removed, and this now applies to the arguments that are not valid Julia code on their own as well. Since occurrences within these arguments may not refer to the renamed binding, rename now asks for confirmation before renaming them on clients that support [change annotations](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#changeAnnotation) (e.g. VS Code).
  For example, the pattern variable `a` below is distinct from the global `a`, but removing `@match` makes them appear to refer to the same binding, so renaming the global `a`, which previously changed the occurrences inside `@match` without notice, now asks for confirmation before changing them:
  ```julia
  using MLStyle: @match
  global a::Int = 1
  @match Some(2) begin
      Some(a) => a
  end
  ```
  When rename starts within such arguments, all resulting edits require confirmation, including edits outside the macro and in other files.
  This limitation should disappear once JuliaLowering's new-style macro API is published and `@match` opts in, allowing binding resolution on macro-expanded code with precise source locations.

- Fixed [`lowering/unused-argument`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-argument) not recognizing keyword arguments without a default value, such as `x` in `f(; x) = 1`:
  "Prefix with '_'" was offered for them, which renames the keyword, and `dtype` in `f(; dtype::Type{T}) where {T} = T` was reported as unused.

- Fixed `lowering/unused-local` not reporting unused local bindings declared with a type, such as `local x::Int = 1`.

- Fixed quick fixes for `lowering/unused-local` and `lowering/unused-assignment` that broke code or changed its behavior:
  "Delete assignment" now turns `local x = f()` into `f()`, not `local f()`, and `(; x, y) = row` gets "Delete binding", which turns it into `(; y) = row`, instead of "Prefix with '_'", which turned it into `(; _x, y) = row` and read `row._x`.

- Fixed rename changing the meaning of code where the variable's name also serves as the name of a named tuple field, a property, or a keyword argument.
  Renaming `x` to `y` now works as follows:
  - `(; x)` and `g(; x)` become `(; x = y)` and `g(; x = y)`, keeping the field and keyword names. They used to become `(; y)` and `g(; y)`.
  - For `x` bound by property destructuring, as in `(; x) = nt` or `for (; x) in rows`, rename fails with an error, since Julia has no syntax to bind the property `x` to a variable named `y`. It used to produce `(; y) = nt`, which reads `nt.y`.
  - For a keyword argument, such as `x` in `f(n; x = 1)`, rename fails with an error, since callers pass it by name. It used to rename it only within `f`, breaking call sites outside `f`.

## 2026-12-09

- Commit: [`1be817a`](https://github.com/aviatesk/JETLS.jl/commit/1be817a)
- Diff: [`7d45b17...1be817a`](https://github.com/aviatesk/JETLS.jl/compare/7d45b17...1be817a)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-09")'
  ```

### Fixed

- Fixed JETLS printing a warning and an error when it is loaded as a library from an environment that has TestRunner.jl only as an indirect dependency, e.g. to run `jetls check` through `JETLS.main` from a project of development tools.
  The TestRunner integration and `jetls test` now also work when JETLS is loaded from such an environment.

## 2026-12-08

- Commit: [`7d45b17`](https://github.com/aviatesk/JETLS.jl/commit/7d45b17)
- Diff: [`8215fb5...7d45b17`](https://github.com/aviatesk/JETLS.jl/compare/8215fb5...7d45b17)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-08")'
  ```

### Added

- Added the [`lowering/undef-export`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-export) diagnostic that reports names in `export` and `public` statements that the module does not define, such as typos (Closed https://github.com/aviatesk/JETLS.jl/issues/1036):
  ```julia
  module Greetings
  export greet, greeet     # `Greetings.greeet` is exported but not defined (JETLS lowering/undef-export)
  public farewell, farwell # `Greetings.farwell` is declared public but not defined (JETLS lowering/undef-export)

  greet() = "Hello"
  farewell() = "Goodbye"
  end
  ```
  An `export` or `public` statement nested in another expression, such as a branch of `if` or `@static if`, is checked only when full analysis has run it, i.e. only where the branch is taken.
  The "Remove from export list" and "Remove from public list" quick fixes delete the reported name.

- Added the [`lowering/undef-import`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-import) diagnostic that reports names that `import` and `using` statements import from a module that does not define them, such as typos:
  ```julia
  module UndefImport
  using Base: sinn # `Base.sinn` is imported but not defined (JETLS lowering/undef-import)

  f(x) = sinn(x)   # `Base.sinn` is not defined (JETLS lowering/undef-global-var)
  end
  ```
  An `import` or `using` statement nested in another expression, such as a branch of `if` or `@static if`, is checked only when full analysis has run it, i.e. only where the branch is taken.
  The "Remove undefined import" quick fix deletes the reported name.

### Changed

- `inference/*` diagnostics now highlight the code they report, such as the undefined name or the call without a matching method, instead of the whole line, on Julia 1.14 and later.
  Most code within macro calls is still highlighted line by line.

- `lowering/undef-global-var` now reports a use of a name imported from a module that does not define it as the name of that module, e.g. `Base.sinn` after `using Base: sinn`, as `inference/undef-global-var` does.

### Fixed

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) reports on local functions used in another local function defined before them, as in mutual recursion:
  ```julia
  function countdown(n)
      function a(k)
          return k <= 0 ? 0 : b(k - 1) # was reported as possibly undefined
      end
      function b(k)
          return a(k)
      end
      return a(n)
  end
  ```
  JETLS now reports a variable used in a named local function only if it may be undefined both where the function is defined and where the function is called or passed on.
  A variable assigned only in a local function that is never called or passed on is now reported as "used before it is defined" where it is used outside the function.
  Anonymous functions are still checked where they are defined.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1017)

- Fixed the uses of a name imported from a module that does not define it being reported by `inference/undef-global-var` as well as `lowering/undef-global-var`.

- Fixed the "Remove unused import" quick fix breaking the statement when the name to remove or the name after it is renamed with `as`, e.g. turning `using Base: sin as s, cos` into `using Base: sin as cos`.

- Fixed the "Remove unused import" quick fix deleting comments between the imported names, leaving the opening parenthesis of a parenthesized name, e.g. turning `import Base: (==), isequal` into `import Base: (isequal`, and leaving `@eval` without its argument in `@eval using Base: sin`.
  It now keeps the comments, or is not offered when it would have to delete one.

## 2026-12-03

- Commit: [`8215fb5`](https://github.com/aviatesk/JETLS.jl/commit/8215fb5)
- Diff: [`bfa71ef...8215fb5`](https://github.com/aviatesk/JETLS.jl/compare/bfa71ef...8215fb5)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-12-03")'
  ```

### Changed

- Updated JETLS for Julia runtimes where JuliaLowering is enabled, as it is by default on Julia 1.14-beta2 and 1.15 nightly builds.

- [`inference/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-global-var) is no longer reported for an undefined variable that [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var) reports in the same file, so the same problem is no longer reported both at the variable and on its whole line.
  `inference/undef-global-var` is still reported when, under [`diagnostic.patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns), `lowering/undef-global-var` is turned off or has a lower severity than `inference/undef-global-var`.

- [`diagnostic.patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns) entries with `match_by = "message"` now match against the first line of a diagnostic message only:
  a `"literal"` pattern written for the first line of a multi-line message, such as that of a method error, now matches it, while a pattern that matched only text after the first line, such as the candidate methods listed for a method error, no longer does.
  Note that diagnostic messages may change in any JETLS release, so prefer `match_by = "code"` patterns where possible.

## 2026-11-23

- Commit: [`bfa71ef`](https://github.com/aviatesk/JETLS.jl/commit/bfa71ef)
- Diff: [`8dbcea0...bfa71ef`](https://github.com/aviatesk/JETLS.jl/compare/8dbcea0...bfa71ef)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-11-23")'
  ```

### Added

- Added the [`lowering/internal-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/internal-error) diagnostic, reported with `Information` severity when lowering a statement fails with an internal error of JuliaLowering.jl or JETLS.
  Most lowering diagnostics for such a statement, e.g. for undefined or unused variables, were silently missing before.
  Such an error is often caused by invalid code that JuliaLowering.jl does not report properly yet, e.g. a method named `_`:
  ```julia
  _(x) = x # now reported at `_`: `expected identifier or BindingId`
  ```
  Internal errors during macro expansion, previously reported as [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error), are now reported as this diagnostic too.

### Changed

- [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) diagnostics on syntax errors that a macro reports in its arguments are now shown at the offending argument instead of the whole macro call, and their messages no longer include a copy of the source code:
  ```julia
  GC.@preserve 1 x # previously reported on the whole call
  #            ^ now reported here: `preserved variable must be a symbol`
  ```

### Fixed

- Fixed false [`inference/type-error/type-assert`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/type-assert) reports on type assertions to `Union{}`, which were reported as if `Union{}` were not a type.
  Such assertions are no longer reported, since they are a way to tell inference that a code path does not return:
  ```julia
  function Base.getproperty(s::S, f::Symbol)
      f === :x && return Int(getfield(s, :x))
      getfield(s, f)::Union{} # was reported
  end
  ```
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1086)

- Fixed missing lowering diagnostics such as [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var), [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var), and [`lowering/unused-local`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-local) for code inside `Base.ScopedValues.@with`:
  ```julia
  function f(c)
      c && (x = 1)
      @with sv => x begin # `x` may be undefined: was not reported
          y = 1           # unused: was not reported
          undefvar        # undefined: was not reported
      end
  end
  ```

- Fixed false diagnostics in [script analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/modes/script) when a macro reads a top-level `const` whose value JETLS can infer:
  ```julia
  const N = 1
  macro m() N end
  f() = (@m) + 1 # was reported as `inference/method-error`
  ```
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/1081 via https://github.com/aviatesk/JET.jl/pull/922)

- Fixed false [`inference/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-global-var) reports in [script analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/modes/script) on globals referenced as `Main.x`:
  ```julia
  global y = 1
  Main.y # was reported
  ```
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/1084 via https://github.com/aviatesk/JET.jl/pull/921)

- Fixed false [`toplevel/missing-concretization`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/missing-concretization) diagnostics (or [`toplevel/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/error) on Julia 1.13 and earlier) on `Base.Experimental.@overlay` definitions for a method table created by `Base.Experimental.@MethodTable`, which no longer need a `full_analysis.concretization_patterns` config entry:
  ```julia
  Base.Experimental.@MethodTable MT
  Base.Experimental.@overlay MT sin(x::Float64) = 1.0 # was reported
  ```
  An `@overlay` definition for a method table whose value JETLS does not know is now reported as `toplevel/missing-concretization` rather than silently defining an ordinary method.
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/1072 via https://github.com/aviatesk/JET.jl/pull/924)

## 2026-11-20

- Commit: [`8dbcea0`](https://github.com/aviatesk/JETLS.jl/commit/8dbcea0)
- Diff: [`56a6f4a...8dbcea0`](https://github.com/aviatesk/JETLS.jl/compare/56a6f4a...8dbcea0)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-11-20")'
  ```

### Fixed

- Fixed false positive [`inference/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-global-var) and [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var) diagnostics in [script analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/modes/script) for names imported by `Distributed.@everywhere using ...` at top level, or by another macro that expands to a block containing a `:toplevel` expression.
  Script analysis of such code also no longer crashes on assertion-enabled Julia builds:
  ```julia
  using Distributed
  @everywhere using Base64
  base64encode("a") # was reported: `base64encode` is not defined
  ```
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/1074 via https://github.com/aviatesk/JET.jl/pull/918)

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) reports on variables that are assigned in a `try` block and used after its `finally` block:
  ```julia
  function f(g)
      local x
      try
          x = g()
      finally
          println("cleanup")
      end
      return x # was reported as possibly undefined
  end
  ```
  JETLS now treats code after a `try`/`finally` as reached only when the `try` block completes without throwing.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1073)

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) warnings ("is used before it is defined") on variables used in a loop before an assignment that an earlier iteration may have run:
  ```julia
  function f(c)
      local x
      while true
          c && return x # was reported as used before it is defined
          x = 1
          c = true
      end
  end
  ```
  Such uses are now reported as "may be used before it is defined".

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) warnings ("is used before it is defined") on variables used in a later operand of `&&` or `||` in a condition, which is not evaluated on every path:
  ```julia
  function f(d)
      local x
      if d || x # was reported as used before it is defined
          return 1
      end
      x = true
      return x
  end
  ```
  Such uses are now reported as "may be used before it is defined".

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) reports on variables used in an operand of `&&` or `||` in a condition after an earlier operand checks them with `@isdefined`:
  ```julia
  function f(c)
      c && (x = 1)
      if @isdefined(x) && x > 0 # `x > 0` was reported as possibly undefined
          return x
      end
  end
  ```

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) reports on variables assigned in a `finally` block and used after a `break` or `continue` that leaves its `try` block:
  ```julia
  function f()
      local y
      while true
          try
              break
          finally
              y = 1
          end
      end
      return y # was reported as possibly undefined
  end
  ```
  The analyses now take into account that the `finally` block runs before `break` and `continue` take effect, as for `return`.

- Fixed false [`lowering/unused-assignment`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-assignment) reports on assignments in a `try` block that the first statement of its `catch`, `else` or `finally` block overwrites, although their values can still be read if that statement throws and an enclosing `try` catches the exception:
  ```julia
  function f(g)
      x = 0
      try
          try
              x = 1 # was reported as unused
          finally
              x = g()
          end
      catch
      end
      return x
  end
  ```

- Fixed [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) treating a `return` inside a closure as leaving the enclosing function, which made a later use of an unassigned variable reported only as "may be used before it is defined":
  ```julia
  function f(xs)
      local x
      n = length(xs)
      foreach(xs) do v
          v > n && return
          println(v)
      end
      println(x) # now reported as "is used before it is defined"
      x = 1
  end
  ```

## 2026-11-16

- Commit: [`56a6f4a`](https://github.com/aviatesk/JETLS.jl/commit/56a6f4a)
- Diff: [`40a5e9c...56a6f4a`](https://github.com/aviatesk/JETLS.jl/compare/40a5e9c...56a6f4a)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-11-16")'
  ```

### Changed

- [Script analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/modes/script) now keeps inferring the top-level code that follows a definition or a declaration within a block such as a loop or `let`, e.g. a loop body after a comprehension.
  Such code used to be left uninferred, so no [`inference/*` diagnostics](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference) were reported for it:
  ```julia
  for i in 1:3
      global xs = [sin(x) for x in 1:i]
      sum("julia") # now reported as `inference/method-error`
  end
  ```
  The code that follows a `const` declaration within the same block is also inferred with the type of the constant.

### Fixed

- Fixed false positive [`inference/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-global-var) diagnostics ("`X` is not defined") for the second and later names of a destructuring `const` declaration such as `const A, B = f()`, and for a `const` declared after another `const` within a top-level block such as `if`.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1003)

- Fixed false positive [`inference/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-global-var) diagnostics ("`#N#val` may be undefined") for definitions documented with an explicit `@doc` call, such as `@doc raw"..." f() = ...`, on Julia 1.13 and later.

- Fixed false positive [`inference/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-global-var) diagnostics ("`x` may be undefined") for a global variable or constant assigned within a top-level block such as `if`.
  A read that follows the assignment within the block is no longer reported.
  Neither is a later read if the block assigns the binding however it runs, e.g. under a condition that is known to be constant or in every branch, or if the block redeclares a constant that was already defined:
  ```julia
  if rand(Bool)
      x = 1
      println(x) # was reported: `x` may be undefined
  end
  ```
  On Julia 1.13 and later, this also fixes the "`#N#val` may be undefined" diagnostics for a docstring attached to a macro call that expands to a block, e.g. `Base.@kwdef struct ... end`.

- Fixed false positive [`inference/field-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/field-error) diagnostics on Julia 1.14 for a field access guarded by the kind of a type object, as in `T isa Union ? T.a : T` where `T` is a static parameter.

- Fixed find-references, document-highlight, rename, and the features on local bindings such as go-to-definition and hover not working within a definition that contains a macro call with arguments after `;`, splatted arguments, or a `do` block, such as `@mymacro(x; flag=true)`, `@printf(fmt, xs...)`, or `@mymacro(x) do ... end`, and [`lowering/unused-import`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-import) being falsely reported for names used only in such a definition.

## 2026-11-14

- Commit: [`40a5e9c`](https://github.com/aviatesk/JETLS.jl/commit/40a5e9c)
- Diff: [`2f6c9cc...40a5e9c`](https://github.com/aviatesk/JETLS.jl/compare/2f6c9cc...40a5e9c)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-11-14")'
  ```

### Fixed

- Fixed JETLS failing to precompile on Julia 1.14.0-beta1.
  JETLS no longer runs on Julia 1.14 alpha releases; use 1.14.0-beta1 or later.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1056)

- Fixed spurious [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) and [`inference/field-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/field-error) diagnostics on a value whose type is not precisely known, such as an untyped argument, after it is passed to a function with a few methods, as if the value could be of any of the argument types of those methods.
  For example, the following no longer reports a `FieldError` for `Square`:
  ```julia
  area(c::Circle) = π * c.r^2
  area(s::Square) = s.side^2
  function describe(c)
      a = area(c)
      return "r = $(c.r), area = $a"
  end
  ```

- Fixed identifiers interpolated into the docstring of a module being resolved outside the module rather than within it, which falsely reported the names of the module by [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var) and [`lowering/unused-import`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-import):
  ```julia
  """
  $(EXPORTS)
  """
  module Foo
  using DocStringExtensions: EXPORTS  # was reported as `lowering/unused-import`
  f(x) = 2x
  export f
  end
  ```
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1035)

- Fixed full-analysis diagnostics for code within a module with a docstring being reported at the `module` line instead of the code that caused them.

- Fixed [type inlay hints](https://aviatesk.github.io/JETLS.jl/release/features/#features/inlay-hint/types), hover, and other features that show inferred types failing on Julia 1.14 and later for code that uses `ccall`, such as the `Sockets` standard library.

- Fixed find-references, document-highlight, and rename treating the whole line of a command literal as an occurrence of an identifier interpolated into it, such as `a` in `` `echo $a` ``.
  These features, hover, and go-to-definition now work on such identifiers, and undefined ones are reported by [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var).
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1052)

- Fixed command literals and integer literals beyond `Int64` being targets of rename, which replaced every such literal with the new name, and of find-references, document-highlight, hover, and go-to-definition.

- Fixed find-references, document-highlight, and rename mislocating identifiers interpolated into some `lazy"..."` strings, e.g. a triple-quoted one whose closing `"""` is not on a line of its own, or `n` in `lazy"$(@time(string(n)))"`.

- Fixed `lazy"..."c`, the compact form of lazy strings added in Julia 1.14, being reported as a macro expansion error, with the names interpolated into it reported as unused.

## 2026-11-04

- Commit: [`2f6c9cc`](https://github.com/aviatesk/JETLS.jl/commit/2f6c9cc)
- Diff: [`c24f9a1...2f6c9cc`](https://github.com/aviatesk/JETLS.jl/compare/c24f9a1...2f6c9cc)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-11-04")'
  ```

### Changed

- Updated the compiler implementation, fixing inference errors that occur in specific cases on Julia 1.14 and nightly builds.

### Fixed

- Fixed diagnostics such as [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var), [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var), and [`lowering/unreachable-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unreachable-code) not being reported for the code within `@atomic`, `@atomicswap`, `@atomicreplace`, and `@atomiconce`, where hover, inlay hints, and other features that show inferred types did not work either:
  ```julia
  function add!(c::Counter, n::Int)
      @atomic c.count += m  # now reported as `lowering/undef-global-var`
  end
  ```
  Invalid uses of these macros are now also reported at the invalid part rather than at the whole macro call.
  This includes memory orderings written as literals that are unknown or invalid for the operation, e.g. `@atomic :release c.count` (`:release` is invalid for a load), which would throw `ConcurrencyViolationError` at runtime.

- Fixed false [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var) reports on `@atomic` fields of a `@kwdef` struct used in the default values of later fields:
  ```julia
  @kwdef mutable struct Counter
      @atomic count::Int
      limit::Int = count + 10  # `count` was reported as `lowering/undef-global-var`
  end
  ```

## 2026-10-26

- Commit: [`c24f9a1`](https://github.com/aviatesk/JETLS.jl/commit/c24f9a1)
- Diff: [`2b04cd5...c24f9a1`](https://github.com/aviatesk/JETLS.jl/compare/2b04cd5...c24f9a1)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-26")'
  ```

### Added

- Added Julia 1.14 compatibility, allowing JETLS to run on Julia 1.14 runtimes.

- Added best-effort compatibility with Julia 1.15 nightly builds, allowing JETLS to run on them.

- Added the [`inference/type-error/invoke`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/invoke) diagnostic: an `invoke` call whose signature argument is not a tuple type, or whose arguments do not match that signature, which raises `TypeError` at runtime, is now reported:
  ```julia
  invoke(sin, Float64, 1.0)  # TypeError: expected `Type{T} where T<:Tuple`, got Type{Float64} (JETLS inference/type-error/invoke)
  @invoke sin(1.0::Int)      # TypeError: argument type error, expected `Tuple{Int64}`, got a value of type `Tuple{Float64}` (JETLS inference/type-error/invoke)
  ```

### Fixed

- Fixed [`lowering/orphaned-docstring`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/orphaned-docstring) not reporting the discarded field docstrings of an undocumented struct defined with `@Base.kwdef`, as it does for `Base.@kwdef`.

- Fixed [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) reports on `invoke` or `@invoke` calls without a unique method sometimes persisting after a method for the specified signature is defined.

- Fixed the outline and other features based on document symbols, such as code lenses, failing for a whole file when a function assigns a local variable inside a macro call written as `@M.macro`, e.g. `@Base.time y = f(x)`.

- Fixed the document symbols of arguments wrapped in `Base.@nospecialize` or `@Base.nospecialize` (and their `@specialize` counterparts) missing the detail that `@nospecialize` arguments show, e.g. `@nospecialize arg`.

- Fixed signature help showing up right after a qualified string macro such as `Base.r"foo"` or a command literal such as `` `ls` ``, as it already did not after `r"foo"`.

- Fixed [`inference/type-error/non-bool-cond`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/non-bool-cond) and [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) not reporting call results that may be `missing` in common cases, e.g.:
  ```julia
  struct Row
      flag::Union{Missing,Bool}
  end
  check(r::Row) = r.flag ? 1 : 2  # now reported, as `r.flag` may be `missing`

  parse_flag(s::String) = s == "yes" ? true : s == "no" ? false : missing
  use_flag(s) = parse_flag(s) ? 1 : 2  # now reported, even for the untyped `s`
  ```

## 2026-10-21

- Commit: [`2b04cd5`](https://github.com/aviatesk/JETLS.jl/commit/2b04cd5)
- Diff: [`8888185...2b04cd5`](https://github.com/aviatesk/JETLS.jl/compare/8888185...2b04cd5)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-21")'
  ```

### Added

- Added the [`lowering/deprecated-binding`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/deprecated-binding) diagnostic that reports accesses to global bindings deprecated with `@deprecate_binding` or `Base.deprecate`, both by name and as `Module.name`:
  ```julia
  using Shapes # deprecates `Point` with `@deprecate_binding Point Point2D`

  origin() = Point(0, 0) # `Shapes.Point` is deprecated, use Point2D instead.
  ```
  As with the warning Julia prints, a deprecated binding imported explicitly, as with `using Shapes: Point`, is reported at the import rather than at its uses.
  Global completion also lists such bindings after the other candidates and marks them as deprecated, which editors typically render with a strikethrough.

- Added the [`lowering/deprecated-function`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/deprecated-function) diagnostic that reports uses of functions whose methods are all deprecated with `@deprecate`, both by name and as `Module.name`, with the warning Julia prints when they are called:
  ```julia
  using Geometry # deprecates `distance` with `@deprecate distance(p, q) euclidean(p, q)`

  nearest(p, points) = argmin(q -> distance(p, q), points) # `distance(p, q)` is deprecated, use `euclidean(p, q)` instead.
  ```
  Unlike deprecated bindings, such functions are reported at their uses even when imported explicitly, since Julia warns when they are called. Functions with only some of their methods deprecated are reported by `inference/deprecated-call` instead.
  Global completion also lists such functions after the other candidates and marks them as deprecated.

- Added the [`inference/deprecated-call`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/deprecated-call) diagnostic that reports calls to methods deprecated with `@deprecate`, with the warning Julia prints when they are called. It covers functions with only some of their methods deprecated, using the inferred types of the arguments:
  ```julia
  unit(i::CartesianIndex) = one(i) # `one(i::CartesianIndex)` is deprecated, use `oneunit(i)` instead.
  ```
  A call is reported when the methods that it matches are all deprecated, or, for a call split over a union of argument types, when the methods that it matches for some of the types are.
  Method signature completion also lists deprecated methods after the other candidates and marks them as deprecated.

- Added the [`config/deprecated-value`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/config/deprecated-value) warning on [diagnostic patterns](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns) that match the deprecated `inference/non-boolean-cond` code literally (`match_by = "code"` and `match_type = "literal"`), with a quick fix that replaces it with `inference/type-error/non-bool-cond`.
  Like other deprecated settings, such patterns are also listed in the message shown when JETLS loads the configuration, with a "Fix all" action.

### Changed

- [`lowering/unreachable-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unreachable-code) now also reports the code in the `else` block of a `try` whose body always exits, and its "Delete unreachable code" quick fix removes the whole `else` clause, including the `else` keyword:
  ```julia
  function f()
      try
          return compute()
      catch
          recover()
      else
          println("never runs") # now reported
      end
  end
  ```

- The messages of [`testrunner/test-failure`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/testrunner/test-failure) diagnostics now start with a summary of the failure instead of its location, e.g.:
  ```
  Test failed: evaluated to `(1, 12) == (1, 12, 0)`
  Test threw an exception: ArgumentError: invalid base 10 digit 'v' in "v1"
  ```
  The rest of the message shows what `Test` prints for the failure, such as the expression and the stack trace.

- [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) now also reports calls with `invoke` or `@invoke` when no unique method is found for the signature that they specify:
  ```julia
  double(x::Int) = 2x

  invoke_double(x::Int) = @invoke double(x::Integer) # MethodError: no matching method found `double(::Integer)`
  ```

- [`inference/failing-test`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/failing-test) now also reports a `@test_throws` that always fails, i.e. whose expression is inferred to throw only exceptions that do not match the expected one:
  ```julia
  @testset "foo" begin
      @test_throws ArgumentError parse(Int, 42) # this test always fails since its expression throws `MethodError`, not `ArgumentError`
  end
  ```
  The check is conservative: the exceptions inferred across function calls are often `Any`, which matches any expected exception, and message patterns are not checked.

- Full analysis no longer analyzes the code after `@test_warn`, `@test_nowarn`, `@inferred`, or `@testset let ... end` that always throws, since Test.jl does not catch exceptions in them.
  It also infers the values of `@test_warn`, `@test_nowarn`, and `@inferred` as those of their test expressions, e.g. `y` of `y = @inferred parse(Int, "1")` as `Int` instead of `Any`.

- Find references, document highlight, and rename on a global binding now also cover its uses qualified with a module, such as `Module.name` and `Module.@macro`.
  Invoking these features on such a qualified name itself is not supported yet (https://github.com/aviatesk/JETLS.jl/issues/1009).

### Fixed

- Fixed false [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var) reports on non-constant globals that a script imports from a module defined in the script.

- Fixed false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) reports on variables that are assigned before every `break` in a `while true` loop and used after the loop:
  ```julia
  function first_positive(xs)
      local i, x
      k = 0
      while true
          k += 1
          i = k
          x = xs[k]
          x > 0 && break
      end
      return i, x # `i` and `x` were reported as possibly undefined
  end
  ```
  JETLS now treats `while true` loops as left only through `break`, `return`, `throw`, or `@goto`, so [`lowering/unreachable-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unreachable-code) also reports code after a `while true` loop without `break`.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/998)

- Fixed false [`lowering/unused-assignment`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-assignment) reports on assignments in a `try` block whose value is read only in the `catch` block:
  ```julia
  function f(g)
      launched = false
      try
          launched = true # was reported as never used
          g()
      catch
          return launched
      end
      return false
  end
  ```
  (Closed https://github.com/aviatesk/JETLS.jl/issues/995)

- Fixed the diagnostics on `try`/`catch`/`else` blocks treating the `else` block as running after the `catch` block, instead of after the `try` block completes without throwing:
  [`lowering/unused-assignment`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-assignment) no longer reports assignments in the `try` block that are read in the `else` block,
  [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) now reports variables used in the `else` block that are assigned only in the `catch` block,
  and [`lowering/unreachable-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unreachable-code) now reports code after a `try` whose `catch` and `else` blocks both end with `return`.

- Fixed false [`lowering/unused-local`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-local) and [`lowering/unused-argument`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-argument) reports on variables used directly as the default value of an optional argument:
  ```julia
  function g(J)
      sens = J .+ 1 # `sens` was reported as unused
      Pf(s, sn = sens) = s * sn[1]
      return Pf(1.0)
  end

  f(x, y = x) = y # `x` was reported as unused
  ```
  Such uses are now also included in references, rename edits, and document highlights.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1002)

- Fixed false [`lowering/unused-assignment`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-assignment) reports on required keyword arguments of methods where a later keyword's default value refers to an earlier keyword:
  ```julia
  function f(; a, b, c, d = "x", e = string(d)) # `a` and `b` were reported as never used
      return (a, b, c, d, e)
  end
  ```
  (Closed https://github.com/aviatesk/JETLS.jl/issues/996)

- Fixed the messages of [`testrunner/test-failure`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/testrunner/test-failure) diagnostics losing their line breaks and formatting in clients that render diagnostic messages as Markdown, e.g. Sublime LSP: the expression and the stack trace are now shown in a code block.

- Fixed test runs of the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) never finishing when the tests write more than about 64 KB of output.

- Fixed [`lowering/inactive-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/inactive-code) hints on `@static` blocks that go through the expansion of a macro being shown on unrelated lines, such as lines that don't exist in the file or the branch that is actually active.
  Such blocks are no longer reported since their exact location is unknown.
  Likewise, [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) diagnostics on code written in a macro defined in another file are now shown at the macro call instead of an unrelated line.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/1000)

- Fixed [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) messages, e.g. for `@static` conditions that fail to evaluate, showing JETLS's internal module names such as `Main.var"##JETVirtualModule#142"` instead of the analyzed module.

- Fixed false [`lowering/unused-import`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-import) reports on `import`/`using` statements in quoted expressions or in two-argument `@eval`, which import names into the module that evaluates them:
  ```julia
  function sandbox_eval(ex)
      m = Module()
      Core.eval(m, :(using Base: cos, sin)) # `cos` and `sin` were reported as unused
      return Core.eval(m, ex)
  end

  @eval Main using Base: cos # `cos` was reported as unused
  ```
  (Closed https://github.com/aviatesk/JETLS.jl/issues/999)

- Fixed the logs of the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) missing the output that tests write to `stderr`, such as log messages of `@info` and `@warn` and deprecation warnings enabled by `--depwarn=yes`, which went to the server log instead.
  When a test run fails unexpectedly, e.g. by a segfault, the server log now shows the end of its output, including the report of the crash.

- Fixed false [`lowering/unreachable-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unreachable-code) reports on the code after Test.jl macros that catch the exception thrown by the tested expression, such as `@test_throws`, `@test_broken`, `@test_logs`, and nested `@testset`s, when the expression always throws.
  Hover, inlay hints, and other features that show inferred types also treated such code as unreachable:
  ```julia
  @testset "foo" begin
      @test_throws ErrorException error("boom")
      @test true # was reported as unreachable code
  end
  ```
  The expressions of `@test_throws`, `@test_warn`, `@inferred`, and similar Test.jl macros are now also analyzed in their own scope as in Test.jl, so assignments in them no longer define variables in the enclosing scope.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/997)

- Fixed false reports on the expressions of `@test_throws`, which are expected to throw, e.g. by [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) and [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var):
  ```julia
  @testset "foo" begin
      @test_throws MethodError sin("x")      # was reported as `inference/method-error`
      @test_throws UndefVarError undefined_x # was reported as `lowering/undef-global-var`
  end
  ```
  `inference/failing-test` reports such a test instead if it always fails.

- Fixed false [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) reports on `@test_throws extype pattern ex`, which Test.jl accepts in Julia 1.13 to also check the message of the thrown exception.

- Fixed false [`lowering/unused-import`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-import) reports on imports that are used only from other modules, which import the name in turn or access it as `Module.name`:
  ```julia
  module Parent
  module Impl
  const x = 1
  end
  using .Impl: x # was reported as unused

  module Child
  using ..Parent: x # or `Parent.x`
  f() = x
  end
  end # module Parent
  ```
  Accesses like `Parent.x` within `Parent` itself also count as uses now.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/971)

- Fixed rename producing invalid code for names written with `var"..."`: macro calls written as `@var"..."` lost their quotes, and renaming to a name that needs `var"..."`, such as a name with a space or an operator replacing a variable, left the occurrences written without `var"..."` unquoted:
  ```julia
  macro var"old macro"() end
  @var"old macro"() # was renamed to `@new macro()`, now to `@var"new macro"()`
  ```
  The ` as ...` alias that rename inserts into an import statement is also quoted in such a case.

## 2026-10-18

- Commit: [`8888185`](https://github.com/aviatesk/JETLS.jl/commit/8888185)
- Diff: [`64dd358...8888185`](https://github.com/aviatesk/JETLS.jl/compare/64dd358...8888185)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-18")'
  ```

### Added

- Added [`inference/failing-test`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/failing-test) diagnostic that reports a `@test` that always fails, i.e. whose expression is inferred to evaluate to `false` or to a non-boolean value:
  ```julia
  @testset "foo" begin
      v = [1, 2, 3]
      @test length(v)  # this test always fails since its expression evaluates to non-boolean `Int64`
  end
  ```
  `@test_broken`, `@test ex broken=true`, and tests in function bodies are not reported.
  ([aviatesk/JET.jl#896](https://github.com/aviatesk/JET.jl/pull/896))

- Added the [How loaded code is inferred](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/inference) section to the Analysis documentation, which explains which code full analysis infers and with which types: the methods your code defines are inferred from their signatures, the methods it calls are inferred with the argument types of the calls, and closures are analyzed where the types of their arguments are known.
  It also explains why some errors are not reported, e.g. those that depend on the types of arguments without declared types.

### Changed

- The examples in the [Diagnostic](https://aviatesk.github.io/JETLS.jl/release/diagnostic/) and [Analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/) documentation now show the diagnostics that JETLS reports for them as editors display them: each diagnostic is underlined with its message shown inline, and hovering it shows its full message, related information, and quick fixes.
  The examples are analyzed when the documentation is built, so they stay in sync with the actual diagnostics.

- Full analysis now analyzes test sets as if they were declared with `failfast=true`, so it analyzes the code after `@test ex` assuming that `ex` is `true`:
  ```julia
  @testset "foo" begin
      x = rand((0, nothing))
      @test x isa Int
      sin(x)  # no longer reported as `sin(::Nothing)`
  end
  ```
  The code after a test that always fails is not analyzed, while `inference/failing-test` reports such a test.
  Test sets that specify `failfast=false` and test sets of a custom type are analyzed as declared.
  ([aviatesk/JET.jl#895](https://github.com/aviatesk/JET.jl/pull/895), [aviatesk/JET.jl#896](https://github.com/aviatesk/JET.jl/pull/896))

- Hover, inlay hints, and other features that show inferred types now also infer the code after `@test ex` assuming that `ex` is `true`, so they show `x` as `Int64` after `@test x isa Int` in the example above.

- [Go to definition](https://aviatesk.github.io/JETLS.jl/release/features/#features/go-to-definition) on a string literal that names an existing file, such as the path in `include("utils/binding.jl")` or `joinpath(@__DIR__, "data.toml")`, now jumps to that file instead of to the definition of the function it is passed to.
  The path is resolved relative to the directory of the current file, and go to definition on `include` itself still jumps to the definition of `include`.

- [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) now reports logging macro calls whose positional arguments repeat a key, such as `@info "msg" x x` and `@info "msg" x x=1`, which Julia rejects with `syntax: field name "x" repeated in named tuple`.

- The [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) messages for invalid macro calls now quote macro names and code in backticks like other diagnostic messages, e.g. `` No arguments to `@testset` ``.
  Update any [`diagnostic.patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns) entries that match their previous message style.

- [`lowering/captured-boxed-variable`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/captured-boxed-variable) now also shows the other assignments to the boxed variable in its related information, which are what make the variable boxed:
  ```julia
  function captured_variable()
      x = 1  # `x` is captured and boxed
      f = () -> println(x)  # Captured by closure
      x = 2  # Assigned here
      return f
  end
  ```
  An assignment inside a closure, such as `x += 1` in `() -> (x += 1)`, is shown once as "Assigned in closure" instead of being listed twice as "Captured by closure".

### Fixed

- Fixed installation on Julia 1.12 and 1.13.0 failing with `Unsatisfiable requirements detected for package Preferences` when no registry is installed, e.g. in the managed installation of [`jetls-client`](https://marketplace.visualstudio.com/items?itemName=aviatesk.jetls-client).
  (Closed https://github.com/aviatesk/JETLS.jl/issues/988)

- Fixed false [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) diagnostics on `@doc` docstrings inside blocks such as `if` blocks and on `@doc` lookups such as `string(@doc sin)` when JETLS also analyzes code that loads [DocStringExtensions.jl](https://github.com/JuliaDocs/DocStringExtensions.jl), e.g. a `docs/make.jl` using Documenter.jl.

- Fixed missing references, rename edits, and [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var) diagnostics for docstrings that document a method signature:
  ```julia
  """
      someinterface(::Type{<:Integer})

  Docstring for `someinterface` on integer types.
  """
  someinterface(::Type{<:Integer})
  ```
  The documented signature on the last line now counts as a reference to `someinterface` and `Integer`, so renaming `someinterface` also updates it, and a misspelled argument type there is reported at its exact location.

- Fixed rename failing with an error when invoked on a long string literal such as a docstring.

- Fixed false [`inference/*`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference) diagnostics in closures for types that their arguments and the variables they capture never have:
  ```julia
  function check(proc::Base.Process)
      mktempdir() do _
          # previously reported: FieldError: type `Base.ProcessChain` has no field `exitcode`
          process_exited(proc) && proc.exitcode == 0
      end
  end
  ```
  Full analysis now analyzes a closure where the types of its arguments are known, with the types of the variables it captures:
  ```julia
  function f(name::String)
      foreach(1:3) do i                  # analyzed where `foreach` calls it, with `i::Int`
          println(name, i)
      end
      g = () -> sin(name)                # analyzed where it is created: reports `sin(::String)`
      h = (n::Integer) -> sin(name) + n  # likewise, since its argument type is declared
      k = n -> sin(name) + n             # analyzed only where the analyzed code calls it
      return g, h, k
  end
  ```

- Fixed the related information of [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) diagnostics, which lists the stack frames of the macro that threw:
  it no longer includes a frame of JETLS's internal macro invocation showing a module name such as `Main.var"##JETVirtualModule#142"`, and the frames of a macro defined in an unsaved buffer now point to the buffer instead of a nonexistent file.

- Fixed the stack traces of failed tests and errors in the related information of [`testrunner/test-failure`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/testrunner/test-failure) diagnostics, the output of [`jetls test`](https://aviatesk.github.io/JETLS.jl/release/testrunner/#testrunner/cli), and the logs of the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/):
  they no longer include the frames of TestRunner.jl itself and of the interpreter running the tests, and in the related information, the frames of functions defined in an unsaved buffer now point to the buffer instead of a nonexistent file.
  The stack traces of failed tests in test sets of a custom type, such as `@testset MyTestSet "name" begin ... end`, still include such frames.

- Fixed [`testrunner/test-failure`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/testrunner/test-failure) diagnostics and the output of [`jetls test`](https://aviatesk.github.io/JETLS.jl/release/testrunner/#testrunner/cli) not showing the exception that a test threw when the test is in a test set of a custom type, such as `@testset MyTestSet "name" begin ... end`.
  `Base.current_exceptions()` in a `catch` block of test code also returns the exceptions being handled now, instead of an empty stack.

## 2026-10-14

- Commit: [`64dd358`](https://github.com/aviatesk/JETLS.jl/commit/64dd358)
- Diff: [`ab294bc...64dd358`](https://github.com/aviatesk/JETLS.jl/compare/ab294bc...64dd358)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-14")'
  ```

### Added

- Added the `on_include` field to [`analysis_overrides`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/analysis_overrides) entries.
  With `on_include = "skip"`, full analysis skips an `include` of a matched file and continues with the rest of the analysis unit, reporting [`toplevel/analysis-skipped`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/analysis-skipped) as information at the call.
  This suits files whose definitions the rest of the unit does not use, such as an expensive test file included from `test/runtests.jl`:
  ```toml
  [[initialization_options.analysis_overrides]]
  path = "test/test_expensive.jl"
  on_include = "skip"
  ```
  The default `on_include = "stop"` stops the unit with `toplevel/analysis-stopped` (see the fix below).
  Like `analysis_overrides` itself, `on_include` is experimental and may be removed or changed at any time.

### Changed

- [`toplevel/abstract-field`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/abstract-field) is now reported as a hint instead of information, since abstract fields are often intentional.
  `jetls check` no longer shows it by default (use `--show-severity=hint` to show it), and editors render it less prominently.
  To restore the previous severity, configure it with [`diagnostic.patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns):
  ```toml
  [[diagnostic.patterns]]
  pattern = "toplevel/abstract-field"
  match_by = "code"
  match_type = "literal"
  severity = "info"
  ```

- Files excluded by [`analysis_overrides`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/analysis_overrides) now report [`toplevel/analysis-skipped`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/analysis-skipped) as information at their first line, naming the matched pattern, so that the exclusion is visible.
  The files of a package or its tests whose entry file is excluded report it as well, naming the entry file.
  Passing such files to `jetls check` now reports it along with the diagnostics that do not require full analysis, instead of failing with `could not find any files to analyze`.
  Package extension files keep reporting it as a warning.

- Files under the `src/` or `test/` directory of a package that no `include` from `src/<name>.jl` or `test/runtests.jl` reaches now report [`toplevel/analysis-skipped`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/analysis-skipped) as information at their first line, naming the entry file, since such files are often no longer used.
  Saving such a file no longer reanalyzes the whole package or its tests.

- Changing [`full_analysis.concretization_patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/concretization_patterns) now reanalyzes only the analysis units containing files the added or removed patterns apply to, instead of every analyzed unit.
  Package source analysis is no longer rerun, since it does not use the configured patterns.

- Reduced the startup latency of `jetls check` and of language server sessions by precompiling more of what they always run, such as loading the configuration, handling the `initialized` notification, publishing diagnostics, and full analysis.
  For example, `jetls check` on a small script now finishes in about 1.5 seconds instead of 2.8 seconds.

- The `jetls` commands that do not need the language server, namely `jetls --help`, `jetls --version`, `jetls schema`, and the `--help` of each command, now finish in about 0.1 seconds instead of 0.9 seconds.
  Clients that check the installed version before starting the server, such as [the Zed extension](https://github.com/JuliaEditorSupport/zed-julia), start it about 0.8 seconds faster accordingly.

### Fixed

- Fixed [`analysis_overrides`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/analysis_overrides) being ignored when full analysis reached an excluded file through `include`, or when the excluded file was the entry file of a package or its tests.
  Full analysis now stops that unit before loading the excluded file and reports the new [`toplevel/analysis-stopped`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/analysis-stopped) warning at the `include` call, unless the override sets `on_include = "skip"` (see above).
  Diagnostics from top-level code before the include are kept, but code after it and method bodies are not analyzed. Other analysis units are unaffected.
  Since this is a warning, it causes `jetls check` to fail by default.
  Like `analysis_overrides` itself, `toplevel/analysis-stopped` is experimental and may be removed or changed at any time.
  The files of a package or its tests whose entry file is excluded are no longer analyzed, and report `toplevel/analysis-skipped` instead.

- Fixed a `WARNING: Detected access to binding ... in a world prior to its definition world` message that full analysis could print for scripts that define a `global const` inside a `let` block and use it within the same block, e.g. during `jetls check`.

- Fixed the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) and [`jetls test`](https://aviatesk.github.io/JETLS.jl/release/testrunner/#testrunner/cli) running all tests in a test file whose module has a docstring, instead of only the selected ones.

- Fixed full-analysis diagnostics in code checked by Test.jl macros, such as the body of a `@testset` or a multi-line `@test` expression, being reported on the first line of the enclosing top-level statement, e.g. the outermost `@testset`, so that diagnostics with the same message on different lines were reported only once.
  They are now reported on the line of the code that causes them:
  ```julia
  f(x::Int) = x
  @testset "outer" begin    # previously, both `f` calls were reported here, only once
      @testset "inner" begin
          f("julia")        # now reported here
      end
      @test begin
          y = "julia"
          f(y) == 1         # and here
      end
  end
  ```

- Fixed diagnostics on an `include` call inside a block or a function being reported on the first line of the enclosing top-level statement instead of on the `include` call.

- Fixed full analysis failing without reporting any diagnostics when the analyzed code calls `include` with arguments that no `include` method accepts, such as `include(Symbol("file.jl"))`, or calls `Base.include(mapexpr, mod, path)`.
  The former is now reported as [`toplevel/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/error), and the latter as [`toplevel/unsupported-feature`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/unsupported-feature), with the included file analyzed in `mod` without applying `mapexpr`.

- Fixed full analysis of a package stopping with `ArgumentError: Module Main does not correspond to a loaded package!` at top-level uses of [Preferences.jl](https://github.com/JuliaPackaging/Preferences.jl) such as `@load_preference`, which left the rest of the package unanalyzed.
  `@load_preference` no longer reports [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) with the same error either.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/478)

- Fixed `pathof`, `pkgdir`, and `pkgversion` returning `nothing` for the module of the analyzed package and its submodules during full analysis, which stopped the analysis with errors such as `MethodError: no method matching dirname(::Nothing)` at code like `include(joinpath(dirname(pathof(@__MODULE__)), "file.jl"))` and left the rest of the package unanalyzed.
  They now return the location and version of the analyzed package, also when called from functions defined in the package.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/630)

- Fixed test files of a package with a `test/Project.toml`, e.g. a [`[workspace]`](https://pkgdocs.julialang.org/v1/toml-files/#Workspaces) member of the package, being analyzed on their own unless `test/runtests.jl` had been analyzed first, without what `test/runtests.jl` loads and defines before including them, which caused false diagnostics such as `` `@testset` not defined ``.
  They are now analyzed from `test/runtests.jl` in the environment of `test/Project.toml`, as [documented](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/files) for package test files.
  As for packages without a `test/Project.toml`, files under `test/` that `test/runtests.jl` does not include are not analyzed and report [`toplevel/analysis-skipped`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/analysis-skipped) instead.

## 2026-10-11

- Commit: [`ab294bc`](https://github.com/aviatesk/JETLS.jl/commit/ab294bc)
- Diff: [`53cd4a5...ab294bc`](https://github.com/aviatesk/JETLS.jl/compare/53cd4a5...ab294bc)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-11")'
  ```

### Added

- Added the [`jetls test`](https://aviatesk.github.io/JETLS.jl/release/testrunner/#testrunner/cli) command, which runs tests from the command line with the TestRunner.jl bundled with JETLS, as the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) does.
  It runs only the tests that match the given patterns, such as a testset name or a line range, applies the `[testrunner]` configuration of `.JETLSConfig.toml`, and accepts `--julia` and `--project` to select the Julia and the environment of the tests:
  ```bash
  jetls test test/runtests.jl "basic tests"
  jetls test --julia=/path/to/julia-nightly test/runtests.jl L15:25
  ```

### Fixed

- Fixed running a test set nested in other test sets with the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) reporting no results when a test set next to it, or next to one of its enclosing test sets, contains other test sets.
  For example, running `"a"` in the following code reported no results:
  ```julia
  @testset "outer" begin
      @testset "a" begin
          @test f() == 1
      end
      @testset "b" begin
          @testset "c" begin
              @test g() == 2
          end
      end
  end
  ```

## 2026-10-08

- Commit: [`53cd4a5`](https://github.com/aviatesk/JETLS.jl/commit/53cd4a5)
- Diff: [`3efdc63...53cd4a5`](https://github.com/aviatesk/JETLS.jl/compare/3efdc63...53cd4a5)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-08")'
  ```

### Added

- Added package directory input to [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/input):
  `jetls check /path/to/SomePkg` analyzes the package through its `src/SomePkg.jl`, and `jetls check` without paths analyzes the package in the current directory.
  When a single package directory is given, its `.JETLSConfig.toml` is loaded and paths are displayed relative to it, unless `--root` is specified.
  The `files` input of the [GitHub Action](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/github-actions) is now optional and defaults to the package at the repository root.

- Added stdin input to [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/input/stdin):
  `jetls check -` reads Julia source from stdin and analyzes it as a standalone script, like an unsaved buffer in the language server:
  ```bash
  echo 'f(x) = undefined_name + x' | jetls check -
  ```
  With the new [`--stdin-filename=<path>`](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/options/stdin-filename) option, the source is analyzed in place of the file at `<path>` instead: for a package source file, the package is analyzed with the source substituted for the file on disk.
  This allows checking changes to a package file before writing them, e.g. renaming `helper` to `helper2` in `src/utils.jl`:
  ```bash
  sed 's/helper/helper2/g' src/utils.jl | jetls check --stdin-filename=src/utils.jl -
  ```
  Without `--stdin-filename`, names defined in the other files of the package would be reported as undefined.

- Added the [`lowering/orphaned-docstring`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/orphaned-docstring) diagnostic, reported on docstrings that silently document nothing:
  - docstrings separated from the definition by a blank line or comment
  - docstrings in `if` blocks (including `@static if`) without `@doc`
  - `raw"..."` docstrings without `@doc`
  - docstrings in local scope such as function bodies
  - field docstrings of structs that have no docstring themselves (which Julia discards)

  For example, `area` below is left undocumented, since a `raw"..."` docstring needs `@doc`:
  ```julia
  raw"""
      area(r)

  Compute ``\pi r^2``.
  """  # (JETLS lowering/orphaned-docstring)
  area(r) = π * r^2
  ```
  The "Attach docstring to the following definition" code action fixes them by prefixing `@doc` and removing the blank lines as needed.
  This check was suggested in [JuliaLang/julia#63631](https://github.com/JuliaLang/julia/pull/63631), which fixed such docstrings in Julia itself.

- Added the [`config/deprecated-key`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/config/deprecated-key) and [`config/deprecated-value`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/config/deprecated-value) warnings on deprecated keys and values of `.JETLSConfig.toml`, with quick fixes that remove a key, move its value to the new key, or replace a value, while keeping the rest of the file, including comments, as it is.
  The warning message shown when JETLS loads such a file now also offers a "Fix all" action that applies these fixes to the file.
  The legacy `true` and `false` values of [`full_analysis.auto_instantiate`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/auto_instantiate) are now reported the same way, and also come with a warning when set through LSP settings.

- Added the [Analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/) documentation page, which explains the two layers of JETLS's analysis: full analysis, which loads your code with package analysis or script analysis, and live analysis, which builds on the module context that full analysis establishes.
  It also describes how each file is analyzed depending on its location and environment, when full analysis runs, and what remains available for files that full analysis does not cover.

- Added the [`toplevel/unsupported-feature`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/unsupported-feature) warning, reported when full analysis loads code that uses a feature JETLS does not support and analyzes it with an approximation instead.
  It is currently reported for `include(mapexpr, filename)` calls, whose included file is analyzed without applying `mapexpr`.

### Changed

- Package extension files (files under the `ext` directory of a package) are no longer full-analyzed, and the new [`toplevel/analysis-skipped`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/analysis-skipped) warning is reported at the top of each such file instead.
  They were previously analyzed as standalone scripts in the package environment, where weak dependencies are not installed, so their analysis typically stopped at a misleading `toplevel/error` with a message like `Package SomeDep not found in current path`.
  Since the new diagnostic is a warning, `jetls check` fails by default when package extension files are passed to it.

- Full analysis now stops at the first top-level error, such as [`toplevel/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/error), [`toplevel/missing-concretization`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/missing-concretization), or [`toplevel/concretization-timeout`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/concretization-timeout):
  code after the error is no longer loaded or analyzed, so follow-up errors caused by the incompletely loaded code are no longer reported.
  Diagnostics for top-level code before the error are still reported, and method bodies are analyzed again once the error is fixed.
  Code that cannot be lowered or whose macros fail to expand is now also reported as `toplevel/error` to show where full analysis stopped.

- Syntax warnings detected by JuliaSyntax.jl, such as `parentheses are not required here`, are now reported with the new [`syntax/parse-warning`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/syntax/parse-warning) code instead of [`syntax/parse-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/syntax/parse-error), so they can be configured separately from syntax errors.
  [`diagnostic.patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/patterns) entries matching the `syntax/parse-error` code no longer apply to them.

- The messages of [`toplevel/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/error), [`toplevel/missing-concretization`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/missing-concretization), and [`toplevel/concretization-timeout`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/concretization-timeout) now start with a one-line summary, followed by a blank line and the details.
  Errors raised while loading code are summarized with the first line of the error message, e.g. `JET could not execute this top-level code: UndefVarError: ...`.
  The details are wrapped at 90 columns, or at the terminal width in [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/) when the terminal is narrower.

- Running tests with the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) no longer runs the unselected tests nested in other code, such as in `let` blocks, or in files `include`d outside the selected tests, e.g. by a top-level `include("helpers.jl")`.
  For example, running `"b"` in the following code no longer runs `"a"` or the tests in `helpers.jl`, while `setup()` and the definitions in `helpers.jl` still run:
  ```julia
  include("helpers.jl")

  let x = setup()
      @testset "a" begin
          @test f(x) == 1
      end
  end

  @testset "b" begin
      @test g() == 2
  end
  ```
  See [Test selection](https://aviatesk.github.io/JETLS.jl/release/testrunner/#testrunner/test-selection) for what runs along with the selected tests.

- Completion of global names now also offers the names defined in open files, including unsaved edits, so definitions you have just written can be completed before full analysis loads them on save.
  For [files without full analysis](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/live/fallback), it now offers the global names the file itself defines in addition to the names of the fallback context.

- `textDocument/completion` and `completionItem/resolve` requests now stop partway when the client cancels them, e.g. when the editor requests completions again while you keep typing, or when VSCode moves the focus to another completion item before the details of the previous one are resolved.

### Fixed

- Fixed files with syntax warnings but no syntax errors getting no [`lowering/*`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering) diagnostics in the editor or from [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/), and not being reanalyzed by full analysis on save.

- Fixed [`toplevel/abstract-field`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/abstract-field) being reported on functions containing closures that capture a `@nospecialize`d argument, such as `f(@nospecialize x) = () -> x`.

- Fixed [`toplevel/abstract-field`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/abstract-field) and [`toplevel/method-overwrite`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/method-overwrite) never being reported by [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/), and not being reported in the editor for files that are not open, such as files `include`d by a package.

- Fixed running tests with the [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) in files that call `include` with `mapexpr`, e.g. `Base.include(mapexpr, mod, path)`, failing with an `unreachable` error or running the included file without applying `mapexpr`.

- Fixed running a test set nested in other test sets with the TestRunner integration skipping the code in the enclosing test sets that it doesn't use directly, such as `include` calls or settings of environment variables, which could cause errors such as `UndefVarError` or test failures.
  For example, running `"b"` in the following code skipped the `include` call and the `ENV` setting, so `helper()` was not defined and `run_mode()` did not see the setting:
  ```julia
  @testset "outer" begin
      include("helpers.jl")  # defines `helper`
      ENV["MODE"] = "fast"   # read by `run_mode`
      @testset "b" begin
          @test helper() == 1
          @test run_mode() == "fast"
      end
  end
  ```
  That code now always runs, as described in [Test selection](https://aviatesk.github.io/JETLS.jl/release/testrunner/#testrunner/test-selection).

- Fixed `@test_throws`, `@test_broken`, `@test_skip`, `@test_logs`, `@test_warn`, `@test_nowarn` and `@test_deprecated` written at the top level always running with the TestRunner integration, even when they were not selected.

- Fixed saving a file not updating diagnostics from full analysis in editors that do not include the document text in save notifications.

- Fixed a string at the end of a [notebook](https://aviatesk.github.io/JETLS.jl/release/notebook/) cell being treated as the docstring of the first expression in the next cell.

- Fixed full analysis aborting with an internal error, and reporting no diagnostics for the file, when a docstring is attached to an expression that cannot be documented, such as an `if` block.
  Such code is now reported as a [`toplevel/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/error) with the error Julia raises, `cannot document the following expression`.

- Fixed files under a package's `src/` and `test/` directories being analyzed on their own as scripts when another file in the same package environment, such as a script at the package root or a file under `docs/`, had been analyzed first.
  They are now analyzed through `src/<name>.jl` and `test/runtests.jl`, as described in [How each file is analyzed](https://aviatesk.github.io/JETLS.jl/release/analysis/#analysis/full/files).

- Fixed [`JETLS/save`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics not being shown until the next save when opening a file that full analysis has already analyzed, such as another file of an analyzed package or a file reopened after closing it, with [`diagnostic.all_files`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/all_files) disabled on clients that set the [`pull_diagnostics`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/pull_diagnostics) initialization option, such as the VSCode extension.

## 2026-10-04

- Commit: [`3efdc63`](https://github.com/aviatesk/JETLS.jl/commit/3efdc63)
- Diff: [`5ed21cb...3efdc63`](https://github.com/aviatesk/JETLS.jl/compare/5ed21cb...3efdc63)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-10-04")'
  ```

### Changed

- Full analysis of scripts, notebooks and test files now interprets code evaluated by `@eval` and `Core.eval` like other top-level code:
  methods defined in it are analyzed, including for [`toplevel/method-overwrite`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/method-overwrite), structs defined in it get [`toplevel/abstract-field`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/abstract-field), files `include`d by it are analyzed,
  [`full_analysis.concretization_timeout`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/concretization_timeout) can stop it, and the stack traces of [`toplevel/error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/error) and [`toplevel/concretization-timeout`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/concretization-timeout) diagnostics extend into it.
  The `__init__` functions of modules it evaluates still run natively and cannot be interrupted.
  Since this code no longer runs natively, `@eval` code doing heavy work may now exceed the timeout:
  add a [`full_analysis.concretization_patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/concretization_patterns) entry matching it to run it natively, or raise the timeout.
  Package source analysis, which runs calls natively, is unchanged.

### Fixed

- Fixed a crash that could occur when hover documentation, diagnostics, or error messages were rendered concurrently on Julia versions without the upstream display fix.

- Fixed [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics lagging one edit behind while typing on clients that set the [`pull_diagnostics`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/pull_diagnostics) initialization option, such as the VSCode extension:
  diagnostics shown after an edit now reflect that edit instead of the text before it.

- Fixed memory usage growing each time [type inlay hints](https://aviatesk.github.io/JETLS.jl/release/features/#features/inlay-hint/types) are computed, e.g. while editing a file with the hints shown.
  The memory retained after full-analysis is also reduced (related: https://github.com/aviatesk/JETLS.jl/issues/357).

- Fixed [`toplevel/method-overwrite`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/method-overwrite) diagnostics for method definitions whose body only returns a constant, such as `f() = 1`, being placed at an invalid location instead of the definition line.

## 2026-09-27

- Commit: [`5ed21cb`](https://github.com/aviatesk/JETLS.jl/commit/5ed21cb)
- Diff: [`906d919...5ed21cb`](https://github.com/aviatesk/JETLS.jl/compare/906d919...5ed21cb)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-09-27")'
  ```

### Added

- Added the [`testrunner.env`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/testrunner/env) and [`testrunner.julia_args`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/testrunner/julia_args) configurations for the Julia process that runs tests.
  `testrunner.env` sets its environment variables, where `JULIA_APPS_JULIA_CMD` or `JULIAUP_CHANNEL` runs tests with a Julia other than the one running JETLS:
  ```toml
  [testrunner]
  env = { JULIAUP_CHANNEL = "1.12" }
  julia_args = ["--threads=4"]
  ```

### Changed

- The [TestRunner integration](https://aviatesk.github.io/JETLS.jl/release/testrunner/) now uses the TestRunner.jl bundled with JETLS, so the `testrunner` executable no longer needs to be installed.
  Tests run with the Julia running JETLS by default, and the new [`testrunner.env`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/testrunner/env) configuration allows running them with another Julia via `JULIAUP_CHANNEL` or `JULIA_APPS_JULIA_CMD`.
  If you installed `testrunner` only for JETLS, you can uninstall it with `pkg> app rm TestRunner`.

- The `testrunner.executable` configuration is deprecated and no longer has any effect.

- Bumped JuliaSyntax and JuliaLowering revisions ([`c941fbc399`](https://github.com/JuliaLang/julia/commit/c941fbc399)), bringing several upstream JuliaLowering bug fixes (https://github.com/JuliaLang/julia/pull/63006, https://github.com/JuliaLang/julia/pull/63009).

### Fixed

- Fixed global function definitions such as `global f() = ...` and `global function f() end`, including those inside `let`/`for`/`while` blocks, not appearing in the document outline and workspace symbol search.
  For example, `sayhi` in the following code is now listed:
  ```julia
  let
      sentence = "Hi"
      global sayhi() = println(sentence)
  end
  ```
  Method definitions like `Base.show(io::IO, x::Foo) = ...` inside these blocks are now listed as well.

## 2026-09-25

- Commit: [`906d919`](https://github.com/aviatesk/JETLS.jl/commit/906d919)
- Diff: [`685e812...906d919`](https://github.com/aviatesk/JETLS.jl/compare/685e812...906d919)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-09-25")'
  ```

### Fixed

- Fixed spurious [`inference/type-error/non-bool-cond`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/non-bool-cond) and [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) diagnostics caused by values without type annotations possibly being `missing`, such as `if x == :flag` or `if x in (:a, :b)` for an untyped argument `x`.
  Code whose types involve `Missing`, like `xs[i] == 0` for `xs::Vector{Union{Missing,Int}}`, is still checked.

- Fixed spurious [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) diagnostics in numerical code using `complex`, such as `complex(x[1], x[2]) / 2` for a `x::StridedVector`.

- Fixed spurious [`inference/bounds-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/bounds-error) diagnostics for `ntuple` calls with an unknown length.
  For example, the following function no longer reports a spurious bounds error at index 5:
  ```julia
  prefix(t::NTuple{4,Float64}, n::Int) = 1 ≤ n ≤ 4 && ntuple(i -> t[i], n)
  ```

- Improved analysis accuracy for code that uses `Libdl.dlsym`.

- Improved analysis accuracy for code that uses `all` or `any` on vectors whose element types are not precisely known, when [`SparseArrays`](https://github.com/JuliaSparse/SparseArrays.jl) is loaded.

## 2026-09-23

- Commit: [`685e812`](https://github.com/aviatesk/JETLS.jl/commit/685e812)
- Diff: [`71fb0bf...685e812`](https://github.com/aviatesk/JETLS.jl/compare/71fb0bf...685e812)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-09-23")'
  ```

### Changed

- [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics of the file being edited are now republished as soon as typing pauses, even in large workspaces, instead of waiting until diagnostics of the whole workspace have been recomputed.

- Clients that opt into [`initialization_options.pull_diagnostics`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/pull_diagnostics) (such as the VSCode extension) are now asked to re-pull less often: once per batch of file changes on disk (e.g. after `git checkout`) instead of once per file.

### Fixed

- Fixed occasional segmentation faults of the language server, most likely to occur while [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics were being updated after edits.
  These were caused by a Julia codegen bug (https://github.com/JuliaLang/julia/issues/63320), which JETLS now works around.

- Fixed [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics of notebooks on clients that do not set the [`pull_diagnostics`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/pull_diagnostics) initialization option:
  false [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) and [`lowering/ambiguous-soft-scope`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/ambiguous-soft-scope) diagnostics for code relying on soft scope, e.g. `x = 0; for i in 1:3; x += i; end`, are no longer reported in notebook cells in such clients, and diagnostics of a deleted cell or of a cell turned into a markdown cell are now cleared.

- Fixed false [`lowering/unused-local`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-local) diagnostics for `@testset` loop variables used only in the description, e.g. `i` in `@testset "case $i" for i in 1:3`.
  Identifiers in `@testset` descriptions, options, and testset types are now analyzed like other code.

- Fixed missing [`lowering/unused-local`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-local) reports for unused variables of outer iteration specifications in `for` loops with multiple iteration specifications, e.g. `i` in `for i in xs, j in ys; println(j); end`.

## 2026-09-22

- Commit: [`71fb0bf`](https://github.com/aviatesk/JETLS.jl/commit/71fb0bf)
- Diff: [`2b51ac0...71fb0bf`](https://github.com/aviatesk/JETLS.jl/compare/2b51ac0...71fb0bf)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-09-22")'
  ```

### Added

- Added [`toplevel/concretization-timeout`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/concretization-timeout) diagnostics when concrete execution of a top-level statement exceeds its time limit during full analysis, including a stack trace when available.
  The limit defaults to 10 seconds and can be adjusted with [`full_analysis.concretization_timeout`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/concretization_timeout), or disabled with `"inf"`.
  Checks cover recursively interpreted callees, but cannot interrupt native calls, including those in pattern-selected blocks and package source analysis.

- Added live Pkg output to progress messages for environment instantiation triggered by [`full_analysis.auto_instantiate`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/auto_instantiate), showing the latest activity while resolving and installing dependencies.

### Changed

- [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check) now defaults to [`--show-severity=info`](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/options/show-severity), hiding hint diagnostics.
  With default diagnostic severities, this hides:
  - [`lowering/inactive-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/inactive-code): `@static` branches excluded in the current environment.
  - [`lowering/unsorted-import-names`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unsorted-import-names): names that are not sorted alphabetically in `import`, `using`, `export`, or `public` statements.

  The display threshold remains independent of [`--exit-severity`](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/options/exit-severity), and the summary includes counts of hidden diagnostics by severity.

  The output also suggests how to display hidden diagnostics and ends with a pass/fail result based on `--exit-severity`.

- The [`jetls check` GitHub Action](https://aviatesk.github.io/JETLS.jl/release/cli-check/#cli-check/github-actions) now uses Julia 1.13 by default instead of 1.12.
  Set `julia-version: "1.12"` if you want to keep analyzing your package against Julia 1.12.

- [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics are now pushed via [`textDocument/publishDiagnostics`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_publishDiagnostics) for open and unopened files alike; JETLS no longer offers [`workspace/diagnostic`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#workspace_diagnostic), and offers [`textDocument/diagnostic`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_diagnostic) only to clients that set the new [`pull_diagnostics`](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/pull_diagnostics) initialization option (as the [jetls-vscode](https://github.com/aviatesk/jetls-vscode) extension does).
  Open files are republished as you edit, tagged with the document version, and unopened files as soon as their diagnostics may have changed (full-analysis resolving module contexts, edits in the same analysis unit, watched-file or configuration changes, opening or closing a file).
  Every client sees the same diagnostics for open and closed files, and clients without pull diagnostics support now get `JETLS/live` diagnostics too.

- JETLS no longer spends CPU while idle on workspace diagnostics.
  Clients used to poll [`workspace/diagnostic`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#workspace_diagnostic) at a fixed interval, and each poll rescanned the workspace even when nothing had changed; the live diagnostics worker now wakes up only for events that can change the diagnostics and stays asleep otherwise.

- [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics are now refreshed as soon as full-analysis has resolved module contexts, before signature analysis finishes, instead of after the whole analysis completes.

### Fixed

- Fixed intermittent missing or incorrect completion suggestions and signature help after edits, including macro completions triggered by `@` and requests in notebook cells.

- Fixed spurious [`inference/field-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/field-error) diagnostics on parametric type definitions with inner constructors in script analysis mode.

- Fixed false [`lowering/macro-expansion-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/macro-expansion-error) diagnostics for `@static` conditions containing anonymous functions on Julia 1.12 and 1.13.

- Fixed [`toplevel/missing-concretization`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/missing-concretization) diagnostics for ordinary global assignments inside conditional branches in script analysis (aviatesk/JET.jl#866).

- Fixed a `WARNING: Detected access to binding ... in a world prior to its definition world` message that full analysis could print when analyzing calls with keyword arguments, e.g. during `jetls check`.

- Fixed [`JETLS/live`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source) diagnostics that depend on the module context, such as [`lowering/undef-global-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-global-var), not appearing for a freshly opened standalone file until it was edited: the refresh after full-analysis resolved the context was answered as unchanged.

- Fixed stale diagnostics not being cleared when a file is closed with [`diagnostic.all_files=false`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/all_files).

- Fixed a race in pull diagnostics ([`textDocument/diagnostic`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#textDocument_diagnostic)) where an edit arriving while a request was being handled could leave diagnostics computed from the previous document contents displayed until the next edit.

- Fixed a race during background analysis that could cause diagnostics and other language features to use outdated document contents after an edit.

- Fixed errors logged when in-flight requests or progress notifications finished during language server shutdown.

- Fixed requests for LSP requests the server does not support being left unanswered; they now receive a `MethodNotFound` error response.

- Fixed the [macro expansion](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-views/macro-expansion) and [type annotation](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-views/type-annotations) code views in notebook cells, which previously failed with a `Source document is not available` message and, in any code cell but the first, were offered for the wrong top-level form.

- Fixed diagnostics of a notebook being reported on the `.ipynb` file itself, at line numbers of the concatenated cells, when the notebook was closed while its analysis was still running.

## 2026-09-06

- Commit: [`2b51ac0`](https://github.com/aviatesk/JETLS.jl/commit/2b51ac0)
- Diff: [`9cebe8b...2b51ac0`](https://github.com/aviatesk/JETLS.jl/compare/9cebe8b...2b51ac0)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-09-06")'
  ```

### Added

- Added a quick fix for [`toplevel/abstract-field`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/abstract-field) diagnostics on `Ref{T}` fields that replaces `Ref` with `Base.RefValue`.

### Changed

- [`full_analysis.auto_instantiate`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/auto_instantiate) no longer runs `Pkg.resolve()` and `Pkg.instantiate()` on environments that are already instantiated with an up-to-date manifest.
  JETLS now inspects the environment first and leaves it untouched when its manifest is up to date and nothing is missing, so opening a project whose `Manifest.toml` was written by a different Julia version no longer rewrites it just to update the recorded `julia_version`.
  `Pkg.resolve()` is run only when the manifest is missing or out of date; otherwise only `Pkg.instantiate()` runs.

- [`full_analysis.auto_instantiate`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/auto_instantiate) is now a string option taking `"always"`, `"prompt"`, or `"never"`, and its default changed from `true` to `"prompt"`.
  With `"prompt"`, JETLS asks for confirmation via `window/showMessageRequest` before running `Pkg.resolve()` and `Pkg.instantiate()` on an environment that needs it, once per environment per server session.
  Alternatively, the environment can be instantiated manually while the prompt is open; after the operation finishes, choosing "Skip" makes JETLS recheck and use the updated environment without running Pkg itself.
  Choosing "Skip" while the environment is still incomplete analyzes the code with it as is.
  `"always"` restores the previous behavior of instantiating without asking, and `"never"` only warns.
  [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/) is unaffected: it has no client to ask, so `"prompt"` instantiates like `"always"` there, as the CLI already did before.
  For backward compatibility, the legacy values `true` and `false` are still accepted at runtime as aliases of `"always"` and `"never"`.
  Configuration schemas intentionally reject these legacy boolean values to prompt migration to the string form.

### Fixed

- Fixed the "environment has not been instantiated" warning shown when [`full_analysis.auto_instantiate`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/auto_instantiate) is disabled not appearing for environments without a `Manifest.toml`.
  The warning now also covers environments whose manifest is out of date with respect to `Project.toml`.

- [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/) now prints the messages that the language server would show in an editor (e.g. the warning about an uninstantiated environment, or configuration problems) to stderr as log messages instead of silently dropping them.
  `--quiet` suppresses the info and warning ones, as it does for other log messages.

## 2026-09-01

- Commit: [`9cebe8b`](https://github.com/aviatesk/JETLS.jl/commit/9cebe8b)
- Diff: [`8dab3d9...9cebe8b`](https://github.com/aviatesk/JETLS.jl/compare/8dab3d9...9cebe8b)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-09-01")'
  ```

### Changed

- `inference/method-error` now distinguishes ambiguous calls from calls with no matching method, lists the conflicting or closest candidate methods, and suggests a disambiguating signature when possible.

- `inference/method-error` no longer reports a redundant `Core.kwcall` method error when the unsupported keyword argument diagnostic already explains the failure.

- `inference/field-error` now reports field accesses whose receiver may be a type without the field: `x.regex` where `x::Union{Nothing,Regex}` reports a `FieldError` for the `Nothing` case, and accesses on fieldless receivers like `x.foo` where `x::Nothing` are reported as well.

- Updated JuliaSyntax.jl and JuliaLowering.jl revisions, bringing in JuliaLowering bugfixes for various lowering edge cases found in real-world packages ([JuliaLang/julia#62862](https://github.com/JuliaLang/julia/pull/62862)).

## 2026-08-29

- Commit: [`8dab3d9`](https://github.com/aviatesk/JETLS.jl/commit/8dab3d9)
- Diff: [`1b45195...8dab3d9`](https://github.com/aviatesk/JETLS.jl/compare/1b45195...8dab3d9)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-29")'
  ```

## 2026-08-28

- Commit: [`1b45195`](https://github.com/aviatesk/JETLS.jl/commit/1b45195)
- Diff: [`26d6318...1b45195`](https://github.com/aviatesk/JETLS.jl/compare/26d6318...1b45195)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-28")'
  ```

### Added

- Added `--pipe=<path>` as an alias for `jetls serve --pipe-connect=<path>`, following the flag convention of VSCode's LSP client.

## 2026-08-23

- Commit: [`26d6318`](https://github.com/aviatesk/JETLS.jl/commit/26d6318)
- Diff: [`29f138d...26d6318`](https://github.com/aviatesk/JETLS.jl/compare/29f138d...26d6318)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-23")'
  ```

### Changed

- JETLS now displays a warning when workspace analysis and folder-local configuration are unavailable because a server was started without a workspace folder, with an unsupported root URI scheme, or with multiple workspace folders. For multi-root workspaces, configure the editor to start one server per top-level folder.

- The `jetls version` command now starts faster even when precompile workloads are disabled.

- The `jetls version` output now uses the lowercase `jetls version ..., julia version ...` format, consistent with other Julia apps such as [`runic`](https://github.com/fredrikekre/Runic.jl) and [`juliac`](https://github.com/JuliaLang/Juliac.jl). (https://github.com/aviatesk/JETLS.jl/pull/830)

## 2026-08-07

- Commit: [`29f138d`](https://github.com/aviatesk/JETLS.jl/commit/29f138d)
- Diff: [`6dacc52...29f138d`](https://github.com/aviatesk/JETLS.jl/compare/6dacc52...29f138d)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-07")'
  ```

### Added

- Added a dedicated [`toplevel/missing-concretization`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/toplevel/missing-concretization) diagnostic for top-level bindings whose concrete values JET needs during full analysis.
  Users can configure now [`full_analysis.concretization_patterns`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/full_analysis/concretization_patterns) through `.JETLSConfig.toml` or LSP settings to evaluate selected top-level assignments in workspace files.
  The diagnostic offers a quick fix that creates or updates `.JETLSConfig.toml` with a pattern scoped to the assignment file, and JETLS automatically reanalyzes affected analysis units after the setting changes.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/464)

- Added the experimental `reuse_native_inference` [initialization option](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options) (disabled by default): when enabled, calls to methods defined outside the modules being analyzed reuse results from Julia's native inference cache instead of being analyzed recursively:
  ```toml
  # .JETLSConfig.toml example
  [initialization_options]
  reuse_native_inference = true
  ```
  This can substantially speed up full analysis of packages with large dependencies, provided those dependencies are precompiled, since the analysis then reuses the inference results cached in their precompiled images. Packages whose analysis time is dominated by their own code see little change. Note that analysis results may change slightly with this option, which can change the diagnostics that are reported.

### Changed

- Full analysis is now substantially faster for test files with many standard `Test` macros such as `@test` and `@testset`, while still analyzing the expressions inside them (https://github.com/aviatesk/JET.jl/pull/856).

- Text and notebook document synchronization now use dynamic registration when supported, allowing regular text synchronization to be scoped to supported Julia buffers and server-provided virtual documents. Static fallbacks remain available for other clients.

### Fixed

- Fixed type inlay hints for typed vector literals with splatted values, which now show the constructed vector type instead of an unrelated union containing tuple types.

- Fixed type inlay hints for matrix and multidimensional array literals, which now show the constructed array type without annotations for internal row dimensions. (Closed https://github.com/aviatesk/JETLS.jl/issues/841)

- Fixed the TestRunner integration treating failed or errored tests as an unexpected TestRunner execution failure instead of reporting their results.

- Fixed watched-file registration for clients that do not support relative glob patterns, while keeping handled file events scoped to the workspace root.

## 2026-08-05

- Commit: [`6dacc52`](https://github.com/aviatesk/JETLS.jl/commit/6dacc52)
- Diff: [`b74025b...6dacc52`](https://github.com/aviatesk/JETLS.jl/compare/b74025b...6dacc52)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-05")'
  ```

### Fixed

- Fixed crashes and incorrect synchronization state when language clients send text-document notifications for unsupported files, such as unrelated TOML files.

- Fixed delays when clients send `textDocument/*` requests for unsupported files. Such requests now return promptly once JETLS determines that the document is not supported for synchronization.

- Hover and completion no longer append Base's auto-generated type summary for global bindings, matching how local bindings have always been rendered.

- Fixed hover for script globals whose values full-analysis only tracks abstractly: hover no longer leaks the internal `JET.AbstractBindingState` placeholder and now shows the analyzed binding type (e.g. `release_commit :: String`) and any attached docstring.

- Fixed the same placeholder leaking into resolved completion items for such globals: completion documentation, kind, and detail now reflect the analyzed binding. Signature help, goto-definition, and dot-prefix completion also resolve these bindings now.

## 2026-08-02

- Commit: [`b74025b`](https://github.com/aviatesk/JETLS.jl/commit/b74025b)
- Diff: [`f64faec...b74025b`](https://github.com/aviatesk/JETLS.jl/compare/f64faec...b74025b)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-02")'
  ```

### Changed

- Function-definition hover now shows return types inferred from declared signature types alongside the source signature. For example, hovering over `pair` in:
  ```julia
  function pair(x::Int, y::AbstractString)
      return x => y
  end
  ```
  shows:
  ```julia
  pair(x::Int, y::AbstractString) :: Pair{Int64, <:AbstractString}
  ```

### Fixed

- Fixed diagnostic path patterns and `analysis_overrides` on Windows, allowing forward-slash glob patterns to match files under the workspace root.

- Fixed LaTeX/emoji completion in clients such as Zed and Helix whose completion filtering cannot handle the `\`/`^`/`:` characters: e.g. Unicode superscript completion like `\^a` now works (Closed https://github.com/aviatesk/JETLS.jl/issues/821).

- Fixed Go to Definition jumping to stale line positions when unsaved edits move method definitions in synchronized documents.

## 2026-08-01

- Commit: [`f64faec`](https://github.com/aviatesk/JETLS.jl/commit/f64faec)
- Diff: [`0d67c12...f64faec`](https://github.com/aviatesk/JETLS.jl/compare/0d67c12...f64faec)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-08-01")'
  ```

### Breaking

- Removed the experimental `n_analysis_workers` initialization option. Full-analysis requests are now processed serially, while signature analysis within each request remains parallel based on the available Julia threads. Existing client or `.JETLSConfig.toml` configurations must remove this option.

- `inference/non-boolean-cond` is now reported as [`inference/type-error/non-bool-cond`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/non-bool-cond). Existing diagnostic pattern configurations that match the old code continue to apply for now, but this compatibility support may be removed in a future release.

### Added

- Added Julia 1.13 compatibility, allowing JETLS to run on Julia 1.13 runtimes. JETLS selects pinned Compiler.jl sources for the active Julia runtime while retaining Julia 1.12 support.

- Added the [`inference/type-error/type-assert`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/type-assert) diagnostic for type assertions that inference can prove will fail:
  ```julia
  let x = rand()
      x::Int  # TypeError: expected Int64, got Float64 (JETLS inference/type-error/type-assert)
  end
  ```

- Added detection of unsupported keyword arguments: a call that passes a keyword argument the called method does not accept is now reported under the [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/method-error) diagnostic:
  ```julia
  kwfunc(; kw1=nothing) = kw1
  kwfunc(; kw3=42)  # unsupported keyword argument `kw3` (JETLS inference/method-error)
  ```

- Added the [`inference/undef-keyword`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/undef-keyword) diagnostic: a call that omits a required keyword argument (one declared without a default), which raises `UndefKeywordError` at runtime, is now reported:
  ```julia
  required_keyword(pos; key) = (pos, key)
  required_keyword(42)  # missing keyword argument `key` (JETLS inference/undef-keyword)
  ```

- Added the [`inference/type-error/keyword`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/type-error/keyword) diagnostic: a call that passes a keyword argument whose value type does not match the keyword's declared type, which raises `TypeError` at runtime, is now reported:
  ```julia
  typed_keyword(; key::Int=0) = key
  typed_keyword(; key=1.0)  # TypeError: expected `Int64`, got `Float64` (JETLS inference/type-error/keyword)
  ```

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl revisions, incorporating JuliaLowering's new standard-tree `SyntaxTree` representation ([JuliaLang/julia#62474](https://github.com/JuliaLang/julia/pull/62474)), which makes lowering — the backbone of most lowering-based LSP features — several times faster and reduces its memory footprint.

- Improved startup latency by precompiling the `initialize` request round-trip, so the first request is less likely to hit strict client `initialize` timeouts (such as Helix's 20-second default). On slower machines, raising the client-side timeout may still be needed. (xref: https://github.com/aviatesk/JETLS.jl/issues/784)

- Updated Compiler.jl API compatibility for the incoming Julia 1.12.7 release while retaining support for Julia pre-1.12.6 Compiler.jl APIs.

- JETLS servers started without a workspace root (i.e., when an LSP `InitializeRequest` specifies neither `workspaceFolders` nor `rootUri`) now analyze opened Julia files as standalone scripts instead of discovering nearby project environments. This avoids automatic environment setup and package-wide analysis in rootless LSP sessions.

- `inference/*` diagnostic related information now labels inference frames as `origin`, `via`, or `entry`, making it clearer where the error originated and which analysis entry reported it.

- `inference/type-error/*` now groups diagnostics for the subset of runtime `TypeError` cases that JETLS can infer, including non-`Bool` conditions and statically failing type assertions. Users can ignore or reconfigure this family together with a regex code match such as `inference/type-error/.*`.

- Reworked the [diagnostics documentation](https://aviatesk.github.io/JETLS.jl/release/diagnostic/): a new [Analysis stages](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/stage) section explains what produces each diagnostic category, which tool powers it, when it runs, and how the stages depend on one another. It also adds a [security caveat](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/stage/toplevel) that full analysis loads and runs your code (so JETLS should not be run on untrusted code), and documents how each [`inference/*` diagnostic](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference) corresponds to the Julia runtime error it predicts.

### Fixed

- Fixed false `lowering/macro-expansion-error` diagnostics when an old-style macro is nested inside a new-style macro. The failed expansion could also contaminate enclosing forms and produce repeated lowering diagnostics across a project, as reported for Makie. This incorporates [JuliaLang/julia#62221](https://github.com/JuliaLang/julia/pull/62221) and addresses [JuliaLang/JuliaLowering.jl#108](https://github.com/JuliaLang/JuliaLowering.jl/issues/108). (Closed https://github.com/aviatesk/JETLS.jl/issues/554)

- Fixed missing or incorrect references, rename edits, document highlights, and diagnostics around qualified or aliased macros such as `Test.@test`; unrelated user-defined macros with the same name are no longer mistaken for built-in macros.

- Fixed many missing references, rename edits, document highlights, and `lowering/unused-import` diagnostic results for identifiers inside quoted expressions used by helper functions, macros, and generated functions.

- Fixed a false `lowering/error` diagnostic for docstring signatures such as `someinterface(::Type{<:Integer})`.

- Fixed a false `lowering/unused-import` report for a name used only inside a `@static` condition or a branch not selected by the JETLS analysis process:
  ```julia
  using Base: VERSION
  @static if VERSION ≥ v"1.12"
      # `VERSION` is no longer misreported as an unused import
  end
  ```

- Fixed a false `lowering/unused-import` report for names imported only to extend methods without qualification:
  ```julia
  import Base: show  # no longer reported as an unused import
  struct A; x::Int; end
  show(io::IO, a::A) = print(io, "A with ", a.x)
  ```

- Document-highlight and rename now also cover identifiers used in `@static` branches not selected by the JETLS analysis process.

- Fixed false `lowering/unused-local`, `lowering/unused-argument`, and `lowering/unused-assignment` reports for a binding whose only use is in a `@static` branch not selected by the JETLS analysis process.

- Fixed `inference/field-error` diagnostics for direct transparent custom `getproperty` implementations that forward to `getfield(o, s)`, so missing-property errors point at the user's property access instead of the forwarding implementation as the primary diagnostic location. (Closed https://github.com/aviatesk/JETLS.jl/issues/469)

- Fixed missing diagnostics, references, rename, and document-highlight support for identifiers interpolated into `lazy"..."` strings.

- Fixed `textDocument/references` with `includeDeclaration=false` incorrectly including a `struct` definition as a reference.

- Fixed references, definition lookup, document highlights, and rename not recognizing `struct` inner constructor names as definitions of the struct binding.

- Fixed generated helpers and temporary bindings in new-style `@something`, `lazy"..."`, and `@assert` expansions resolving in the caller's scope, where shadowing could change macro behavior or capture user variables.

- Fixed `@static` conditions generated by another new-style macro resolving names in the generating macro's module instead of the caller's module.

- Fixed `@static false && expr` and `@static true || expr` expanding to `nothing` instead of `false` and `true`, respectively.

- Fixed document formatting and TestRunner execution hanging on large documents or test output. TestRunner cancellation now also waits for the child process to stop cleanly, and formatter and TestRunner failures include process exit details in the server log.

## 2026-06-26

- Commit: [`0d67c12`](https://github.com/aviatesk/JETLS.jl/commit/0d67c12)
- Diff: [`35c3262...0d67c12`](https://github.com/aviatesk/JETLS.jl/compare/35c3262...0d67c12)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-06-26")'
  ```

### Changed

- Updated JuliaSyntax.jl, JuliaLowering.jl, JET.jl and JuliaInterpreter.jl revisions, bringing in several lowering fixes and fixes for world-age-related analysis errors.

### Fixed

- Fixed `toplevel/error` diagnostics reporting `method too new to be called from this world context` when analyzing top-level `@eval` loops that generate methods. (Closed https://github.com/aviatesk/JETLS.jl/issues/341)

- Fixed hover on symbol literals such as `:foo` to show the literal expression (`:foo :: Symbol`) instead of the bare name with internal `Core.Const` details.

- Fixed stale methods from previous script or notebook analyses lingering after re-analysis or occasionally triggering `Method ... already disabled` cleanup errors.

- Fixed property completion (`obj.`) returning no suggestions in some contexts where the incomplete dot-access prevented type inference, such as inside `try`/`catch` blocks or on the right-hand side of an assignment (`out = obj.`).

## 2026-06-23

- Commit: [`35c3262`](https://github.com/aviatesk/JETLS.jl/commit/35c3262)
- Diff: [`d15f92f...35c3262`](https://github.com/aviatesk/JETLS.jl/compare/d15f92f...35c3262)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-06-23")'
  ```

### Fixed

- Fixed spurious `Any` type annotations caused by free static parameters left inside inferred method argument types, such as `Vector{T}` in `f(a::Vector{T}) where {T}`. (Closed https://github.com/aviatesk/JETLS.jl/issues/768)

- Fixed type annotation for script-mode files so inferred `const` globals use their actual type instead of an internal `JET.AbstractBindingState`, avoiding spurious annotations.

## 2026-06-20

- Commit: [`d15f92f`](https://github.com/aviatesk/JETLS.jl/commit/d15f92f)
- Diff: [`5643648...d15f92f`](https://github.com/aviatesk/JETLS.jl/compare/5643648...d15f92f)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-06-20")'
  ```

### Fixed

- Fixed false "not concretized" `toplevel/error` diagnostics on top-level `for` loops over `const` globals when the loop body contains a comprehension. (Fixed https://github.com/aviatesk/JETLS.jl/issues/555 via https://github.com/aviatesk/JET.jl/pull/830)

- Fixed type annotation for nested local closures that capture values already captured by an enclosing closure.

- Fixed type annotation results for methods whose signature contains static parameters such as `f(a::Vector{T}) where {T}` so reachable calls like `copy(a)` no longer collapse to `Union{}`. (Closed https://github.com/aviatesk/JETLS.jl/issues/764)

- Fixed the names introduced by `import`/`using`/`export`/`public` statements nested in a block (e.g. version-gated imports) not being recognized by document highlight, find references, rename, and semantic tokens.

## 2026-06-18

- Commit: [`5643648`](https://github.com/aviatesk/JETLS.jl/commit/5643648)
- Diff: [`a42a435...5643648`](https://github.com/aviatesk/JETLS.jl/compare/a42a435...5643648)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-06-18")'
  ```

### Added

- Added type inlay hints showing inferred types next to expressions (bindings, calls, function return types, branch results, etc.) so types are visible inline without hovering.
  Method bodies are inferred against their declared signature, and top-level chunks (e.g. standalone `let` blocks) are inferred independently.
  Hints are enabled by default; [`[inlay_hint.types] enabled`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/inlay_hint/types/enabled) toggles them.
  See the [Type hints](https://aviatesk.github.io/JETLS.jl/release/features/#features/inlay-hint/types) page for examples.

  <img width="976" height="637" alt="Inlay type hint demo" src="https://github.com/user-attachments/assets/baa2ff1b-df38-4304-a479-f2a2b4ba3e7b" />

- Added a macro expansion view that shows expanded macro code in a read-only document — served through the LSP 3.18 `workspace/textDocumentContent` request, or a temporary-file fallback for clients without that capability. It is triggered through code actions: one expands the macro call under the cursor, and one recursively expands every macro in the enclosing top-level form.
  See the [Macro expansion code view](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-views/macro-expansion) page for details.

- Added a type annotation view that shows a top-level form with its inferred types applied as explicit `::T` annotations in a read-only document — served through the LSP 3.18 `workspace/textDocumentContent` request, or a temporary-file fallback for clients without that capability. It is triggered through a code action on the enclosing top-level form.
  See the [Type annotation code view](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-views/type-annotations) page for details.

- Added [`lowering/inactive-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/inactive-code) diagnostic that marks `@static` branches not taken in the current environment (e.g. a Windows-only branch when analyzing on macOS) at `Hint` severity with the `Unnecessary` tag, so editors gray out code that is excluded from analysis.

- Added [`lowering/unconstrained-static-parameter`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unconstrained-static-parameter) diagnostic that warns when a method declares a static parameter that does not appear in the type of any function parameter, so its value cannot be deduced when the method is called.
  This matches the warning Julia itself emits when evaluating such a method definition.
  For example:
  ```julia
  f(::T) where {T,S} = S  # Method definition declares type variable `S` but does not use it in the type of any function parameter
                          # (JETLS lowering/unconstrained-static-parameter)
  ```

- Added support for the LSP 3.18 `textDocument/rangesFormatting` request so clients that advertise `textDocument.rangeFormatting.rangesSupport` can format multiple ranges in a single request.

### Changed

- Improved type precision for local closures with untyped parameters (`do x`, `x -> ...`): their parameter types are now inferred from the argument types observed at the closure's call sites instead of degrading to `Any`, so hover, inlay hints and other type-aware features show precise types in closure bodies, in comprehensions, and for results of higher-order calls like `map`. Parameter annotations other than `::Any` are always respected as-is.

- Added hover and inlay hints for unannotated parameters of local closures, showing the parameter types inferred from the closure's call sites (e.g. `map(xs) do x::Int` for `xs::Vector{Int}`, or `f = x::Union{Float64, Int} -> 2x` when `f` is called with both `Float64` and `Int`).
  This covers all local-closure forms — arrow and `do`-block lambdas, anonymous and named local closures.
  Destructuring parameters are annotated per component (e.g. `do (key::String, val::Int)`), consistent with for-loop iteration variables.
  Parameters whose type cannot be narrowed beyond `Any` are left without a hint.

- Hover headers now include inferred lattice details as a Julia comment when the displayed type hides more precise information.

- JETLS now performs correct scope resolution on identifiers used inside `@static` macrocalls, which previously could yield incorrect results in edge cases.
  Invalid `@static` usage (an unsupported expression shape, or a condition that fails to evaluate to a `Bool`) is now reported in place as `lowering/macro-expansion-error` while the code still flows through to analysis.

- The `"JuliaFormatter"` preset now supports `textDocument/rangeFormatting` and `textDocument/rangesFormatting`, which previously failed with a "JuliaFormatter does not support range formatting" error. This requires [JuliaFormatter v2.7.0](https://github.com/JuliaEditorSupport/JuliaFormatter.jl/releases/tag/v2.7.0) or later. See [the formatter integration docs](https://aviatesk.github.io/JETLS.jl/release/formatting/#formatting/prerequisites) for setup.

- Allows scope resolution for identifiers inside `@lock` blocks so language features distinguish bindings introduced in the protected body from surrounding bindings.

- Signature help now uses LSP 3.18 `activeParameter: null` for clients that support it, so editors can avoid highlighting a stale parameter after all known keywords have already been filled.

- Changed TestRunner log viewing to use readonly virtual documents when supported, and cleanup-enabled temporary files otherwise, avoiding empty `untitled:` log tabs and mismatched log file paths.

### Fixed

- Fixed language feature registrations so JETLS only targets supported Julia documents — saved files (`file:`), unsaved buffers (`untitled:` and `buffer:`), and notebook cells — while still keeping virtual documents from unsupported schemes (e.g. `jetls:`) from triggering diagnostics, code actions, and other file-backed features.

- Fixed language feature requests for unsupported document URIs (e.g. virtual documents, or any request from clients that ignore the registered document selectors) blocking for up to 10 seconds before returning an empty result; such requests now return immediately.

- Fixed `diagnostic.patterns` order handling so declaration order is preserved after configuration merging. When multiple matching rules have the same priority, later rules now override earlier rules.

- Fixed type information collapsing to `Any` inside closures defined in functions that have default positional arguments or keyword arguments. Hover, inlay hints and other type-aware features now show precise types for such closure bodies and their captured variables.

- Fixed renaming symbols inside Jupyter notebook cells on VS Code, which previously failed with a "The rename edit returned from the server is not valid anymore and cannot be applied." error.

- Fixed dot completion erroring (or offering nothing) when the prefix sits in code that inference proves unreachable, such as code after a non-returning call. Module and global-const prefixes such as `Base.` now resolve their members there as usual.

- Fixed hover on unannotated local closure parameters showing `Core.OpaqueClosure` internals instead of the inferred argument type.

- Fixed hover and other type-aware features inside local closure bodies losing constant-propagated details for captured values.

- Fixed false positive `lowering/undef-local-var` diagnostics for variables guarded by negated `@isdefined` conditions, including `&&` and `||` combinations where definedness is guaranteed.

- Fixed false positive `lowering/unused-assignment` diagnostics on phantom `struct` type parameters such as `struct MyVal{T} end`.

## 2026-06-03

- Commit: [`a42a435`](https://github.com/aviatesk/JETLS.jl/commit/a42a435)
- Diff: [`0b038c7...a42a435`](https://github.com/aviatesk/JETLS.jl/compare/0b038c7...a42a435)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-06-03")'
  ```

### Removed

- Removed the legacy `inlay_hint.block_end_min_lines` configuration alias. Use `inlay_hint.block_end.min_lines` instead.

- Removed support for the legacy `completion.method_signature.prepend_inference_result` configuration key.
  Inferred return types are now always shown in completion details and method signature documentation.

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest.

- Improved responsiveness for repeated requests against the same document version. After an edit, follow-up LSP features such as diagnostics, document highlights, code actions, hover, definition etc. now reuse the current file's prepared syntax tree instead of rebuilding it for each request.

- Improved performance of type-aware features on open files. Repeated hover, definition, declaration and type definition requests in the same top-level expression can now reuse prior analysis results instead of rerunning inference each time.

- Improved unused-variable diagnostic message for assignments returned from tail position.
  For both `lowering/unused-local` and `lowering/unused-assignment`, JETLS now explains when Julia is implicitly returning the assignment expression's value, suggests `return name` when the binding itself should be returned, and offers an "Insert explicit return" quick fix for simple tail assignments. (Closed https://github.com/aviatesk/JETLS.jl/issues/723)

### Fixed

- Fixed false `lowering/unused-argument` reports — and missed argument occurrences for find-references / document-highlight / rename — on `@generated` functions nested inside another construct (e.g. as an inner constructor in a `struct` body). (Closed https://github.com/aviatesk/JETLS.jl/issues/722)

## 2026-05-27

- Commit: [`0b038c7`](https://github.com/aviatesk/JETLS.jl/commit/0b038c7)
- Diff: [`72cc49c...0b038c7`](https://github.com/aviatesk/JETLS.jl/compare/72cc49c...0b038c7)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-05-27")'
  ```

### Added

- Added support for "Go to Type Definition" (`textDocument/typeDefinition`).
  Invoking it on an expression jumps to the definition of its inferred type — e.g. landing on a binding of type `Foo` jumps to the `struct Foo` definition.
  For `Union` types the response includes one location per constituent.
  (https://github.com/aviatesk/JETLS.jl/pull/686)

  <img width="1333" height="571" alt="type definition demo" src="https://github.com/user-attachments/assets/b469f0d7-73ba-47aa-86e5-7861535459fd" />

- Added property completion (`x.│` / `x.partial│`). Typing `.` after a typed expression now offers the properties that `propertynames(::T)` reports for the dot prefix's inferred type — both plain struct fields and types with a custom `propertynames` overload are handled uniformly.
  Each candidate's inferred property type (`x.field :: T`) is resolved lazily, only when the client requests details for a focused item. The resolved documentation also includes the per-field docstring attached to that field in its struct definition, when present.
  For union-typed prefixes the offered names are the union of each component's `propertynames`, so the common `Union{T, Nothing}` pattern still surfaces `T`'s properties even though `propertynames(::Nothing) == ()`; type details merge each component's per-property type at resolve time.

  https://github.com/user-attachments/assets/3f2887b4-4c1c-41f9-b091-4eea2b6128bc

### Changed

- `textDocument/hover` now surfaces inferred types alongside documentation.
  Any identifier, dot expression, call result, or indexing position can be queried — `func(x) :: Int`, `s[2] :: Float64`, `Base.Pair :: typeof(Pair)`, etc. — and the type is queried at the cursor's byte range so flow-sensitive type narrowing is reflected.
  Binding hovers additionally carry a kind tag — `(argument)`, `(local)`, `(static parameter)`, or `(global)` — before the name, making the binding's role in scope visible.
  Closures display as function-arrow signatures like `(x::Int, y::Int) -> Int`, with argument names recovered from the body when available.
  Documentation is gathered both from the binding's own docstring and from the docstring of whatever value the expression resolves to via type inference. So e.g. given `sv = Some(sin)`, hovering on `sv.value` shows `sin`'s docstring even though `sin` doesn't appear at the cursor. For dot expressions whose LHS is a struct instance (`x.y│`), the per-field docstring attached to `y` in its struct definition is also surfaced when present.
  When the cursor is on the callee identifier (e.g. `sin│(rand(Int))`, `Base.Math.sin│(x)`), the header is promoted to the full call expression (`sin(rand(Int)) :: Float64`) and the docstring is narrowed to the dispatched method's doc when dispatch resolves to a single method (`sin(::Real)`). When the cursor sits past a call-like surface's closing punctuation (`f(args)│`, `xs[i]│`, `[a, b]│`, …), only the `expr :: T` header is shown without any docstring body. Non-call cursors (`f│`) still show every overload's doc.
  (https://github.com/aviatesk/JETLS.jl/pull/687)

  | Hover on call    | <img width="1086" height="418" alt="Hover on call demo" src="https://github.com/user-attachments/assets/cf3d2eb8-3036-44e2-b075-b3c9ca09dc35" />    |
  | ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
  | Hover on closure | <img width="1086" height="418" alt="Hover on closure demo" src="https://github.com/user-attachments/assets/285de208-a704-4978-9a89-829654f561bc" /> |

- `textDocument/definition` on a call site (`f(arg)│` or `f│(arg)`) now narrows to the method dispatch picked for the inferred argument types — e.g. `sin│(42)` jumps to `sin(::Real)` only, not to every method of `sin`. Bare cursors on the function name (`sin│`) still return all definitions.

- `textDocument/signatureHelp` and method-signature completion (`textDocument/completion`) now narrow overloads using the inferred type of each argument at the call site, including arbitrary local-scope expressions.
  Previously only top-level globals and literal arguments contributed to filtering, so `let x = rand(); sin(x,│); end` showed every `sin` method;
  with the local `x :: Float64` now folded in, only `sin(::T) where T<:Union{Float32, Float64}` is offered.

- `textDocument/semanticTokens` now classifies type parameters declared in `struct` / `abstract type` / `primitive type` headers (and their use sites inside the type body) as `typeParameter`. Previously these identifiers were classified as plain `variable`.

- `lowering/undef-global-var` now suppresses reports as soon as a sibling file in the same analysis unit defines the referenced name. Previously, adding `foo = ...` to one file left `foo` references in other files of the same unit flagged as undefined until the next full-analysis cycle (typically triggered on save) caught up.

- `lowering/macro-expansion-error` no longer aborts analysis of the enclosing top-level form. Any misuse JETLS's stubs for `Base` macros detect — invalid threadpool literal in `Threads.@spawn`, duplicate kwarg in `@info`/`@warn`/…, `@test` with `skip` + `broken`, wrong argument count in `@assert`/`@invoke`/`@kwdef`/`@assume_effects`/…, non-call shape passed to `@invoke`, malformed `@testset` body, and so on — is now reported in place while the macrocall body still flows through to scope and type analysis.
  Previously any of these would propagate a `MacroExpansionError`, remove the entire macrocall from analysis, and take every other LSP feature requiring full lowering of the enclosing function (hover, inlay, signature help, undef-var, references, …) down with it.
  Reports come with `Error` severity when Base would reject the misuse and `Warning` severity when Base accepts it silently or only deprecates.

- Documenter admonitions (`!!! note`, `!!! tip`, `!!! warning`, `!!! danger`, `!!! info`, `!!! compat`) in docstrings now render as Markdown blockquotes with a category-emoji header (e.g. `> **💡 Tip**`) wherever JETLS surfaces docstrings (hover, completion documentation, signature help).
  Previously the `!!!` block leaked through verbatim, leaving the editor's Markdown view to render it in unintended ways.

- Hover and method-signature completion documentation no longer surface Base's "No documentation found for ..." placeholder paragraph for bindings that exist but carry no docstring. The auto-generated method / type summary that follows the placeholder is still shown, so the hover stays informative without the placeholder noise.

### Fixed

- Fixed spurious diagnostics like `` `{ }` outside of `where` is reserved for future use `` falsely appearing on Jupyter notebook (`.ipynb`) files in VS Code. (Fixed https://github.com/aviatesk/JETLS.jl/issues/703)

- Fixed `jetls check` failing with "could not find any files to analyze" on Windows when the current working directory's drive letter casing differed from the URI-normalized form (Closed https://github.com/aviatesk/JETLS.jl/issues/679).

- `jetls check` no longer rejects files outside the current working directory. Previously, paths such as `jetls check ../foo.jl` were classified as out-of-scope by the LSP-style workspace boundary guard and produced "could not find any files to analyze". The CLI now analyzes any file passed on the command line regardless of where it lives relative to the cwd.

- `jetls check` now reports parse errors. Previously, files with syntax errors (e.g. an unclosed parenthesis like `f(x) = println(x`) silently produced "No diagnostics found".

- Fixed spurious `WARNING: Detected access to binding ... in a world prior to its definition world` messages emitted by `jetls check` and other server analyses.

- Identifiers interpolated into docstrings (e.g. `$(TYPEDEF)` / `$(TYPEDSIGNATURES)` from [DocStringExtensions.jl](https://github.com/JuliaDocs/DocStringExtensions.jl)) are now treated as real references during scope resolution. As a result, `lowering/unused-import` no longer falsely reports imports that are only used through docstring interpolations, and `lowering/undef-global-var` flags interpolations of names that aren't actually in scope. Other LSP features (hover, go-to-definition, find-references, …) also work on identifiers inside docstring interpolations. (Fixed https://github.com/aviatesk/JETLS.jl/issues/699)

- Identifiers inside keyword arguments of `@test`, `@test_broken`, and `@test_skip` (e.g. `flag` in `@test x broken=flag`) are now picked up by scope resolution, so undef-var diagnostics and find-references work for them. Previously the keyword arguments were dropped during macro expansion.

- Identifiers inside `@show`, `@debug`, `@info`, `@warn`, `@error`, and `@logmsg` calls — including kwarg values (e.g. `flag` in `@info "msg" extra=flag`) and splatted operands (e.g. `kws` in `@info "msg" kws...`) — are now picked up by scope resolution, so undef-var diagnostics and find-references work for them. Previously the identifiers in these macros were silently ignored. For the logging macros, duplicate kwarg names also surface as `lowering/macro-expansion-error` anchored at the call site.

- Fixed completion items to honor the client's `completionItem.resolveSupport.properties` capability. Previously, properties such as `kind` and `labelDetails` were updated during `completionItem/resolve` regardless of whether the client advertised lazy support for them, which caused visible glitches in some clients (e.g. flickering completion lists in [cmp-nvim-lsp](https://github.com/hrsh7th/cmp-nvim-lsp)). (Closed https://github.com/aviatesk/JETLS.jl/issues/711)

## 2026-05-08

- Commit: [`72cc49c`](https://github.com/aviatesk/JETLS.jl/commit/72cc49c)
- Diff: [`732c537...72cc49c`](https://github.com/aviatesk/JETLS.jl/compare/732c537...72cc49c)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-05-08")'
  ```

### Fixed

- JETLS now performs correct scope resolution on identifiers used inside Test.jl macro calls (i.e., `@testset`, `@test`, `@test_throws`, `@test_broken`, `@test_skip`, `@test_warn`, `@test_nowarn`, `@test_logs`, `@test_deprecated`, and `@inferred`), which previously could yield incorrect results in edge cases.

- Fixed pull-model diagnostics (`textDocument/diagnostic` and `workspace/diagnostic`) to refresh after `[diagnostic]` configuration changes. Previously, changing settings such as `diagnostic.enabled`, `diagnostic.allow_unused_underscore`, or `diagnostic.patterns` did not invalidate the client's cached results, so stale diagnostics remained until the file was edited.

### Changed

- Configuration parse errors now point at the offending key with its full dotted path, e.g. ```Invalid value at `diagnostic.allow_unused_underscore`: expected Bool, got String``` for type mismatches and ```Configuration file at … contains an unknown key: \`diagnostic.unknown_field\` ``` for unrecognized keys. Previously these messages either omitted the location entirely or referenced only the immediate key.

- Dropped the dependency on Configurations.jl. Configuration parsing and validation are now handled in-tree, so JETLS pulls in fewer transitive packages on first install and load.

## 2026-05-06

- Commit: [`732c537`](https://github.com/aviatesk/JETLS.jl/commit/732c537)
- Diff: [`563fd7e...732c537`](https://github.com/aviatesk/JETLS.jl/compare/563fd7e...732c537)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-05-06")'
  ```

### Changed

- Block-end inlay hints now display as `#= … =#` block comments (e.g. `end #= module Foo =#`), so what's shown matches the text inserted when the hint is applied.

- `textDocument/diagnostic` now returns an unchanged report when neither the document nor its analysis-unit siblings have changed since the previous pull, skipping diagnostic recomputation. This reduces redundant work on clients that aggressively re-pull diagnostics across all open files on each edit (e.g., Zed).

- Test runner code lens / code action now runs against the current editor buffer rather than the saved file. JETLS pipes the live buffer to the `testrunner` subprocess over stdin, so unsaved edits (including brand-new `@testset` / `@test` cases) execute as-is and the previous "Save the file first to run tests" error no longer occurs.
  The integration also works for buffers (`untitled:` for VSCode / `buffer:` for Sublime Text) that have never been saved to disk: relative `include` calls in the buffer resolve from the workspace root.
  This requires upgrading the `testrunner` CLI to a version that understands the `--read-stdin` flag. Reinstall the latest release with:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/TestRunner.jl", rev="release")'
  ```
  and confirm the upgrade by running `testrunner --help` and checking that `--read-stdin` appears under `Options:`.

### Fixed

- `lowering/unused-assignment` no longer flags an assignment in a `try` (or `catch`) body as dead when the assigned variable is read in the enclosing `finally`, even if the assignment is followed by `return`. The `finally` block runs before the return takes effect, so the value is live.
  ```julia
  function f()
      local x::Float64
      try
          y = sin(rand((rand(), Inf)))
          x = y               # previously: dead store
          return 0
      catch
          x = 0.0             # previously: dead store
          return 1
      finally
          push!(xs, x)
      end
  end
  ```

- `lowering/unused-assignment` no longer flags intermediate assignments in a `try` body when a later statement might throw.
  Common state-tracking idioms like the following now keep `state = "step1 starting"` and `state = "step2 starting"` live with respect to `log(state)`:
  ```julia
  function process()
      state = "init"
      try
          state = "step1 starting"  # previously: dead store
          step1()
          state = "step2 starting"  # previously: dead store
          step2()
          state = "done"
      finally
          log(state)
      end
  end
  ```

## 2026-05-05

- Commit: [`563fd7e`](https://github.com/aviatesk/JETLS.jl/commit/563fd7e)
- Diff: [`28972ef...563fd7e`](https://github.com/aviatesk/JETLS.jl/compare/28972ef...563fd7e)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-05-05")'
  ```

### Added

- Added [`textDocument/semanticTokens`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#textDocument_semanticTokens) support.
  JETLS now emits `parameter`, `typeParameter`, and `variable` token types (with `declaration` / `definition` modifiers) so that themes can distinguish function arguments, type parameters, and local variables from generic identifiers. Global identifiers are also reported under a custom `jetls.unspecified` token type, which leaves the editor's syntactic color intact while still letting themes apply modifier styling to declaration/definition sites.
  Both full and range requests are supported.
  Because JETLS only emits identifier classifications and relies on the editor's syntactic highlighter for everything else, semantic tokens are only registered when the client advertises [`augmentsSyntaxTokens = true`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#semanticTokensClientCapabilities).
  See <https://aviatesk.github.io/JETLS.jl/release/features/#features/semantic-tokens> for details.

  <img width="969" height="343" alt="semantic tokens demo" src="https://github.com/user-attachments/assets/93f92c5a-2de2-499f-a87f-7dfcfec5d0b0" />

### Changed

- Significantly reduced latency on large files across most LSP features (hover, completion, diagnostics, inlay hint, code lens, …). For example, code lens generation on a file with 1000 `@testset` blocks dropped from ~590ms to ~1.4ms.

### Fixed

- Fixed `textDocument/inlayHint` for notebook cells, which previously misplaced hints (or rendered none at all) by treating the requested viewport and emitted hint positions as notebook-global coordinates rather than cell-local.

## 2026-05-02

- Commit: [`28972ef`](https://github.com/aviatesk/JETLS.jl/commit/28972ef)
- Diff: [`e784de8...28972ef`](https://github.com/aviatesk/JETLS.jl/compare/e784de8...28972ef)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-05-02")'
  ```

### Added

- `lowering/error` now reports `@goto` references that don't resolve to any `@label` in the same function body.
  For example:
  ```julia
  function f()
      @goto nonexist  # label `nonexist` referenced but not defined (JETLS lowering/error)
      println("foo")
  end
  ```

- Added the `lowering/unused-label` diagnostic, reported when a `@label` is declared but never referenced by any `@goto` in the same function body. The label is marked with the `Unnecessary` tag, so editors typically display it as faded/grayed out. A "Remove unused label" code action is also offered to drop the entire `@label` statement.
  For example:
  ```julia
  function f()
      @label spare  # Unused label `spare` (JETLS lowering/unused-label)
      return 1
  end
  ```

### Changed

- The reference count code lens is no longer shown for inner constructors of a `struct`.

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest, improving the performance of lowering-based LSP features (https://github.com/JuliaLang/julia/pull/61597).

### Fixed

- `lowering/unreachable-code` now uses control-flow reachability instead of syntactic block-walking, fixing several false positives and missed cases:
  - Code reachable via `@goto` nested inside an expression (e.g. `return cnd ? @goto(fallback) : println("Return"); @label fallback; ...`) is no longer reported as unreachable.
  - Code after `try ... finally ... end` whose `try` body always terminates is now correctly flagged as unreachable.

- Fixed `lowering/captured-box` related-information ("Captured by closure") highlighting the entire enclosing macrocall (e.g. a whole `@testset begin ... end` block) instead of the captured identifier when the captured reference lived inside a macro expansion.

- Fixed an "Unsupported URI" error that could occur when an unsaved (`untitled:`) buffer was edited and then closed in quick succession. Closing an unsaved buffer now also clears any analysis state associated with it, so previously analyzed top-level overloads no longer linger as ghost entries in completions or signature help.

- Fixed `textDocument/documentHighlight`, `textDoscument/references`, and `textDocument/rename` incorrectly treating same-named local arguments in disjoint scopes (e.g. two separate `do h ... end` blocks within the same `let` or function body) as the same binding.

- Fixed unused positional arguments with a default value (e.g. `bar` in `function f(x, bar="bar")`) being incorrectly treated as keyword arguments, suppressing the `"Prefix with '_' to indicate intentionally unused"` code action and skipping the unused-argument warning when the default's type annotation referenced a `where`-clause static parameter.

## 2026-04-28

- Commit: [`e784de8`](https://github.com/aviatesk/JETLS.jl/commit/e784de8)
- Diff: [`d1ebbb2...e784de8`](https://github.com/aviatesk/JETLS.jl/compare/d1ebbb2...e784de8)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-04-28")'
  ```

### Breaking

- Clients that previously handled the JETLS-defined `jetls.showReferences` command should switch to handling `editor.action.showReferences` instead. The new arguments are `[uriString, position, locations]`, where `locations` is the pre-resolved LSP `Location[]`, so clients no longer need to issue a `textDocument/references` request themselves. See the [Neovim setup section](https://aviatesk.github.io/JETLS.jl/release/#index/editor-setup/neovim) for an example handler.

### Added

- Added a [Features](https://aviatesk.github.io/JETLS.jl/release/features/) overview page to the documentation, providing a visual showcase of every LSP feature JETLS provides.

- Added `textDocument/declaration` ("go to declaration"). It jumps to the import site on an imported name (e.g. `using Base: sin`) and to the `local` line on a `local` declaration. When the symbol has no dedicated declaration site, the request falls back to the same logic as `textDocument/definition`.

- Added `textDocument/documentLink` support for `include("path")` and `include_dependency("path")` calls. The path string becomes a clickable link that opens the referenced file. Only non-interpolated string arguments whose path resolves to an existing file (relative to the current file's directory) are surfaced.

### Changed

- The [reference-count code lens](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-lens/references) now emits `editor.action.showReferences` (a VSCode convention command) directly, instead of the JETLS-defined `jetls.showReferences`. Editors that follow the VSCode convention (e.g. Zed) now dispatch the lens out of the box; editors that do not (e.g. Neovim) need to register a client-side handler.

- When a reference-count code lens is clicked on a file whose full analysis has not yet run, a warning notification (via `window/showMessage`) is now shown instead of an empty references peek.

- The reference-count code lens is no longer shown on closures and inner functions defined inside another function body (e.g. `f = x -> ...`, nested `function`s).

- Diagnostic messages are now sent as `MarkupContent` when the client advertises the [`textDocument.diagnostic.markupMessageSupport`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.18/specification/#diagnosticClientCapabilities) capability (LSP 3.18), so Markdown formatting such as inline code renders properly in supporting clients (e.g. recent Sublime LSP). (https://github.com/aviatesk/JETLS.jl/pull/633)

### Fixed

- Fixed `textDocument/references` so that `includeDeclaration=false` now correctly excludes method definitions and declarations of the target binding. As a side benefit, the [reference-count code lens](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-lens/references) now reports accurate counts.

- Fixed the reference-count code lens, `textDocument/references`, `textDocument/documentHighlight`, and `textDocument/rename` silently dropping results after a full analysis completes.

- Names listed in `export` and `public` statements are now treated as references to the surrounding module's global bindings, so `textDocument/documentHighlight`, `textDocument/references`, `textDocument/definition`, and `textDocument/rename` all work when the cursor is placed on an exported/public name.

- Locally-introduced names from `import`/`using` statements are now treated as local declarations. This covers every binding form, including `using A` / `import A`, `using A, B`, dotted paths (`using A.B`), relative paths (`using .Inner`), and explicit names (`using A: x, y` / `using A: x as y`).

- `textDocument/rename` on imported names now preserves the source-module name by introducing or updating an `as` alias. For example, renaming `sin` in `using Base: sin` produces `using Base: sin as newsin` plus `newsin` at use sites. Renaming an alias back to its source name drops the ` as …` suffix. In forms where Julia does not accept `as` (`using M`, `using M, N`, `using M.Sub`), rename falls back to a bare replacement.

- Fixed `textDocument/references`, `textDocument/documentHighlight`, `textDocument/definition`, `textDocument/declaration`, and `textDocument/rename` silently returning no results inside top-level definitions that combine a compound-assignment operator with a macro call (e.g. `x += @elapsed foo()`).

- By providing new-style macro definitions for JuliaLowering, LSP features (`textDocument/references`, `textDocument/rename`, `textDocument/documentHighlight`, `textDocument/definition`, `textDocument/declaration`) and diagnostics (`lowering/undef-global-var`, `lowering/unused-assignment`) now perform correct scope resolution on identifiers used inside `@__FUNCTION__`, `@ccall`, `@cfunction`, `@goto`, `@isdefined`, `@locals`, `@label`, and `Threads.@spawn` macrocalls, which previously could yield incorrect results in edge cases.

- Fixed false-positive `lowering/unused-assignment` reports for the assign-then-`@goto`-to-`@label` pattern, where the goto edge from `@goto done` to `@label done` was not modeled in the CFG so assignments before the `@goto` were incorrectly treated as overwritten by assignments after the `@label`.
  For example:
  ```julia
  function f(cond)
      local reports
      if cond
          reports = compute_cached()
          @goto done
      end
      reports = compute_default()
      @label done
      use(reports)
  end
  ```

- Fixed `lowering/unused-import` going stale in `workspace/diagnostic` when an explicit import in one file is consumed (or stops being consumed) by a sibling file in the same analysis unit. Closed files now refresh the diagnostic when a sibling edit could affect it.

- Fixed `textDocument/documentSymbol` and the reference-count code lens on the Jupyter notebook view in VSCode.

## 2026-04-14

- Commit: [`d1ebbb2`](https://github.com/aviatesk/JETLS.jl/commit/d1ebbb2)
- Diff: [`c954d83...d1ebbb2`](https://github.com/aviatesk/JETLS.jl/compare/c954d83...d1ebbb2)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-04-14")'
  ```

### Added

- Added [`inference/non-boolean-cond`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/inference/non-boolean-cond) diagnostic that detects non-boolean values used in boolean context (e.g. `if`, `while`, ternary `?:`, `&&`, `||`).
  ```julia
  function find_zero(xs::Vector{Union{Missing,Int}})
      for i in eachindex(xs)
          xs[i] == 0 && return i  # non-boolean `Missing` found in boolean context
      end
  end
  ```

### Changed

- The release script now sets `Project.toml` version to `YYYY.MM.DD` (converted from the `YYYY-MM-DD` release date), so `pkg> app status` displays a meaningful version (https://github.com/aviatesk/JETLS.jl/issues/629).

- Updated JuliaSyntax.jl and JuliaLowering.jl dependencies.

### Fixed

- Unreachable code after assignment with noreturn RHS (e.g. `y = error(x)`) is now correctly detected.

- Fixed errors when opening unsaved buffers in Sublime Text, which uses the `buffer:` URI scheme instead of VSCode's `untitled:` scheme convention (https://github.com/aviatesk/JETLS.jl/issues/626).

- Fixed false "macro name not found" diagnostics on macros like `@enumx` that internally generate baremodules
  (Closed https://github.com/aviatesk/JETLS.jl/issues/628).

## 2026-04-06

- Commit: [`c954d83`](https://github.com/aviatesk/JETLS.jl/commit/c954d83)
- Diff: [`8deefa8...c954d83`](https://github.com/aviatesk/JETLS.jl/compare/8deefa8...c954d83)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-04-06")'
  ```

### Added

- Extended noreturn optimization to recognize `error`, `rethrow`, and `exit` in addition to `throw`. These calls are now treated as block terminators for unreachable code detection and undef variable analysis, reducing false positives when these functions are used as guards. For example, the following code no longer produces a false "possibly undefined" warning on `y`:
  ```julia
  function f(x)
      if x > 0
          y = x
      else
          error("x must be positive")
      end
      return sin(y)  # no warning: error() guarantees y is defined
  end
  ```

- Noreturn detection now works for nested calls (e.g. `println(error(x))`) where a noreturn function appears in argument position.

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest.

### Fixed

- Fixed scope resolution for notebook cells to use soft scope semantics, so that assignments inside loops correctly resolve to existing globals instead of creating ambiguous locals.

- Fixed a crash during signature analysis (`AssertionError: invalid cache_argtypes`) that occurred when constant propagation encountered methods using `@nospecializeinfer` with varying varargs arities.
  Updated the bundled `Compiler.jl` revision with the upstream fix (https://github.com/JuliaLang/julia#61502) (Closed https://github.com/aviatesk/JETLS.jl/issues/618).

## 2026-04-04

- Commit: [`8deefa8`](https://github.com/aviatesk/JETLS.jl/commit/8deefa8)
- Diff: [`d14efce...8deefa8`](https://github.com/aviatesk/JETLS.jl/compare/d14efce...8deefa8)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-04-04")'
  ```

### Added

- Added [`lowering/unreachable-code`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unreachable-code) diagnostic that detects code after block terminators (`return`, `throw`, `break`, `continue`), including cases where all branches of `if`/`elseif`/`else` or `try`/`catch` contain a terminator.
  Unreachable code is displayed as faded/grayed out with the `Unnecessary` tag.
  A "Delete unreachable code" quick fix code action is also available.

- Added [`lowering/ambiguous-soft-scope`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/ambiguous-soft-scope) diagnostic that warns when a variable assignment inside a `for`/`while`/`try` block at the top level shadows an existing global variable.
  This matches the warning Julia itself emits at runtime for this pattern.
  Two code actions are offered: "Insert `global` declaration" (preferred) and "Insert `local` declaration".
  This diagnostic is suppressed for notebook cells, where soft scope semantics are enabled.

### Changed

- [`lowering/undef-local-var`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var) now recognizes correlated conditions to reduce false positives.
  When a variable is assigned under a condition (e.g. `if x; y = 42; end`) and later used under the same condition (`if x; println(y); end`), the diagnostic is no longer emitted.
  This also works with `&&` chains (`if x && z`), nested `if` blocks that are equivalent to `&&`, and combinations of both.

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest.
  The updated JuliaLowering pipeline is faster overall (https://github.com/JuliaLang/julia/pull/61425), improving performance of LSP features that rely on lowering such as diagnostics and document highlight.

- The JETLS's own def-use analysis (`analyze_def_use_all_lambdas`) is now ~5x faster (684ms → 127ms).
  Combined with the JuliaSyntax/JuliaLowering pipeline improvements above, the overall analysis pipeline time is reduced by ~2x (3649ms → 1772ms) on a large file ([`test/test_lowering_diagnostic.jl`](https://github.com/aviatesk/JETLS.jl/blob/f893ccfe/test/test_lowering_diagnostic.jl), ~1600 lines) (https://github.com/aviatesk/JETLS.jl/pull/612).

- The "Prefix with `_`" code action is no longer offered for unused keyword arguments, since renaming a keyword argument changes the function's calling convention.

### Fixed

- Fixed world age warnings (`WARNING: Detected access to binding 'xxx' in a world prior to its definition world. ...`) that could occur when the language server interacts with user-defined methods or types at a newer world age.
  This affected diagnostic printing, documentation lookup (hover, completions), and signature help display.
  (Closed https://github.com/aviatesk/JETLS.jl/issues/485)

- Fixed full analysis not working on unsaved (`untitled:`) buffers.
  Unlike saved files where analysis runs on save, unsaved buffers trigger
  analysis on each content change with a fixed 3-second debounce.

- Fixed lowering-based LSP features (document highlight, go-to-definition, find references, rename, hover) not working for functions with docstrings.

- Fixed go-to-definition, find references, rename, and code actions not working correctly in notebooks.

## 2026-03-20

- Commit: [`d14efce`](https://github.com/aviatesk/JETLS.jl/commit/d14efce)
- Diff: [`ea73622...d14efce`](https://github.com/aviatesk/JETLS.jl/compare/ea73622...d14efce)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-03-20")'
  ```

### Added

- Added process title setting so that `jetls serve` processes are distinguishable in `ps`/`htop` when multiple projects are open.
  The title includes JETLS version, workspace path, transport mode, and client process ID.

### Fixed

- Fixed false positive `lowering/unused-assignment` diagnostic for variables reassigned inside `while` loops with `break`/`continue`.

## 2026-03-19

- Commit: [`ea73622`](https://github.com/aviatesk/JETLS.jl/commit/ea73622)
- Diff: [`4280097...ea73622`](https://github.com/aviatesk/JETLS.jl/compare/4280097...ea73622)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-03-19")'
  ```

### Added

- Added `@main` function support across LSP features (document-symbol, document-highlight, references, rename, completions, diagnostic).

- Added `lowering/unused-assignment` diagnostic that detects assignments whose values are never read (dead stores).
  This complements the existing `lowering/unused-local` diagnostic: `lowering/unused-local` reports variables that are never used at all, while `lowering/unused-assignment` reports specific assignments to variables that *are* used elsewhere.
  For example:
  ```julia
  function f(x::Bool)
      if x
          z = "Hi"
          println(z)  # z is used, so no `unused-local`
      end
      if x
          z = "Hey"   # but this value is never read → `unused-assignment`
      end
  end
  ```

### Changed

- `lowering/undef-local-var` now reports a diagnostic for each use site on an undef path individually, rather than only reporting the first one.
- `lowering/undef-local-var` `@isdefined` propagation now recognizes `@isdefined(var)` within `&&` chains (e.g., `if cond && @isdefined(y)`), suppressing false positive diagnostics in the guarded branch.
- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest

### Fixed

- Fixed false positive `lowering/unused-binding` warning for keyword arguments that are only used in computing other keyword arguments' default values (Closed https://github.com/aviatesk/JETLS.jl/issues/592).
- Fixed false positive `lowering/unused-import` warning for imports used inside quoted expressions in macro bodies or helper functions (Closed https://github.com/aviatesk/JETLS.jl/issues/594).
- Fixed `lowering/undef-local-var` diagnostic being reported at the wrong location:
  when a variable had both defined and potentially-undefined uses, the diagnostic pointed to the first use in source order rather than the use that is actually on the undef path.
- Fixed signature-help error when displaying signatures for operator-like methods (e.g. `Base.:(==)`).
- Fixed "Delete assignment" code action removing the opening delimiter of string literals (e.g., `z = "Hey"` became `Hey"` instead of `"Hey"`).

## 2026-03-13

- Commit: [`4280097`](https://github.com/aviatesk/JETLS.jl/commit/4280097)
- Diff: [`d32f1cf...4280097`](https://github.com/aviatesk/JETLS.jl/compare/d32f1cf...4280097)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-03-13")'
  ```

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest

### Fixed

- Fixed crash in diagnostics when `@generated` functions use old-style macros
  (Closed https://github.com/aviatesk/JETLS.jl/issues/583).

- Fixed false `"Invalid type signature for @kwdef"` error when using `@kwdef`
  with subtype declarations (e.g. `@kwdef struct A <: B`)
  (Closed https://github.com/aviatesk/JETLS.jl/issues/587).

- Fixed false `unused-import` warnings for modules with docstrings
  (Closed https://github.com/aviatesk/JETLS.jl/issues/586).

- Fixed server hang when the client terminates abnormaly without sending an
  `exit` notification (e.g. Neovim)
  (Fixed https://github.com/aviatesk/JETLS.jl/pull/580).

## 2026-03-08

- Commit: [`d32f1cf`](https://github.com/aviatesk/JETLS.jl/commit/d32f1cf)
- Diff: [`5e1f0bb...d32f1cf`](https://github.com/aviatesk/JETLS.jl/compare/5e1f0bb...d32f1cf)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-03-08")'
  ```

### Changed

- Updated JuliaSyntax and JuliaLowering to their latest versions, fixing
  several errors caused by JuliaLowering
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/495,
  https://github.com/aviatesk/JETLS.jl/issues/518,
  https://github.com/aviatesk/JETLS.jl/issues/538).

### Fixed

- Fixed highlight range in `jetls check` (https://github.com/aviatesk/JETLS.jl/pull/574).
- Fixed false "unused argument" warnings for `@generated` functions.
  Arguments used inside quoted expressions (`:(...)`) are now correctly
  recognized. Document highlight, find references, and rename also work
  for these arguments
  (Closed https://github.com/aviatesk/JETLS.jl/issues/480).

## 2026-02-27

- Commit: [`5e1f0bb`](https://github.com/aviatesk/JETLS.jl/commit/5e1f0bb)
- Diff: [`ebcbd60...5e1f0bb`](https://github.com/aviatesk/JETLS.jl/compare/ebcbd60...5e1f0bb)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-02-27")'
  ```

### Added

- Added a GitHub composite action (`.github/actions/check/`) for running
  `jetls check` in CI pipelines. External packages can use it as:
  ```yaml
  - uses: aviatesk/JETLS.jl/.github/actions/check@release
    with:
      files: src/SomePkg.jl
  ```
  All `jetls check` command-line options are available as action inputs.

### Changes

- The previously deprecated behavior of running `jetls` without a subcommand
  to start the language server has been removed. Running `jetls` without a
  subcommand or with unrecognized arguments now shows the help message and
  exits. Use `jetls serve` instead
  (Closed https://github.com/aviatesk/JETLS.jl/issues/565).

## 2026-02-26

- Commit: [`ebcbd60`](https://github.com/aviatesk/JETLS.jl/commit/ebcbd60)
- Diff: [`e141508...ebcbd60`](https://github.com/aviatesk/JETLS.jl/compare/e141508...ebcbd60)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-02-26")'
  ```

### Added

- Added [`inference/method-error`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/inference/method-error)
  diagnostic that detects function calls where no matching method exists for
  the inferred argument types. This catches potential `MethodError`s that would
  occur at runtime. For union-split calls, the diagnostic reports only the
  failing branches with their count (e.g., "1/2 union split").

- Added `jetls schema` CLI command that prints the JSON Schema for JETLS
  configuration. Supports `--settings`, `--init-options`, and
  `--config-toml` options.
- Added schema generation infrastructure under `scripts/schema/` and
  committed generated schema files under `schemas/`. CI now checks that
  the schema files and `jetls-client/package.json` stay in sync with
  `src/types.jl`.

### Changed

- `textDocument/documentSymbol` now shows `for`, `let`, `while`, and
  `try`/`catch`/`else`/`finally` blocks inside functions as hierarchical
  `Namespace` symbols. Previously, all local bindings within a function were
  shown as flat children; now, bindings inside scope constructs are nested
  under the scope construct, matching the existing behavior for top-level
  scope constructs.

- `textDocument/documentSymbol` now strips redundant name prefixes from
  symbol details. (e.g., a symbol named `foo` with detail `foo = func(args...)`
  now shows ` = func(args...)` as the detail.

### Fixed

- Fixed `textDocument/rename` for macro bindings.

- Fixed bindings in `let`/`for`/`while` blocks inside nested functions
  not appearing as children of those functions in the document outline.

## 2026-02-16

- Commit: [`e141508`](https://github.com/aviatesk/JETLS.jl/commit/e141508)
- Diff: [`150f880...e141508`](https://github.com/aviatesk/JETLS.jl/compare/150f880...e141508)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-02-16")'
  ```

### Added

- Anonymous function assignments (`f = (x) -> x + 1` and
  `clos = function (y) ... end`) are now analyzed as `Function` symbols
  for `textDocument/documentSymbol`, with their arguments as children.

### Changed

- Enabled signature analysis for all analysis modes. Previously, signature
  analysis was only active in the package source analysis, meaning some
  potential errors within standalone scripts can be missed.
  This change ensures that diagnostics like `inference/field-error`
  can be detected from methods within standalone scripts.
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/479).

### Fixed

- Fixed `jetls check` failing to correctly activate user package environments
  during full analysis.

- Fixed `jetls check` resolving file path arguments relative to the current
  working directory instead of the `--root` directory when `--root` is specified.
  For example, `jetls check --root=/path/to/Pkg src/Pkg.jl` now correctly
  resolves to `/path/to/Pkg/src/Pkg.jl`.

- Fixed false positive `lowering/unused-import` diagnostics for symbols
  in a package file but used in `include`d files
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/547).

- Fixed rename/document-highlight/references failing for `@kwdef` structs with
  default values (Fixed https://github.com/aviatesk/JETLS.jl/issues/540).

- Fixed duplicate syntax error diagnostics by skipping `ParseErrorReport` from
  full-analysis, since syntax errors are already reported via
  `textDocument/diagnostic` or `workspace/diagnostic`
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/535).

- Fixed false positive unused argument diagnostic for keyword arguments whose
  type annotation constrains a `where`-clause static parameter that is used in
  the function body (e.g., `f(; dtype::Type{T}=Float32) where {T} = T.(xs)`)
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/481).

- Fixed various type instabilities across the codebase caught by the new
  `inference/method-error` diagnostic running on JETLS itself.

### Other

- Added GitHub issue templates for bug reports and feature requests.

## 2026-02-11

- Commit: [`150f880`](https://github.com/aviatesk/JETLS.jl/commit/150f880)
- Diff: [`9c00dfe...150f880`](https://github.com/aviatesk/JETLS.jl/compare/9c00dfe...150f880)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-02-11")'
  ```

### Added

- Added [`jetls check`](https://aviatesk.github.io/JETLS.jl/release/cli-check/) command
  for running JETLS diagnostics from the command line. This enables CI integration
  and command-line workflows without requiring an editor. Features include
  `--exit-severity` for controlling exit codes, `--show-severity` for filtering
  output, `--context-lines` for output formatting, and `--root` for configuration
  lookup. The CLI now uses a subcommand structure: `jetls serve` starts the
  language server (default), while `jetls check` runs diagnostics.

- Added [`lowering/unused-import`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unused-import)
  diagnostic that reports explicitly imported names that are never used within
  the same module space. The "Remove unused import" code action removes the
  unused name from the import statement.

- Added reference count code lens for top-level symbols (functions, structs,
  constants, abstract types, primitive types, modules). When enabled, a code
  lens showing "N references" appears above each symbol definition. Clicking it
  opens the references panel. This feature is opt-in and can be enabled via
  [`code_lens.references`](https://aviatesk.github.io/JETLS.jl/release/features/#features/code-lens/references)
  configuration.

- Added [`code_lens.testrunner`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/code_lens/testrunner)
  configuration option to enable or disable TestRunner code lenses. Some editors
  (e.g., Zed) display code lenses as code actions, causing duplication.
  The [aviatesk/zed-julia](https://github.com/aviatesk/zed-julia) extension
  automatically defaults this to `false`.

- Added document symbol support for `if` and `@static if` blocks. These blocks
  now appear in the document outline as `SymbolKind.Namespace` symbols, with
  all definitions from `if`/`elseif`/`else` branches flattened as children.

- Added document symbol support for `@testset` and `@test` macros. `@testset`
  blocks appear in the document outline with the test name, and `@test`
  expressions appear as children showing the test expression.

- Added inlay hints for block `end` keywords. For long blocks (`module`,
  `function`, `macro`, `struct`, `if`/`@static if`, `let`, `for`, `while`,
  `@testset`), an inlay hint is displayed at the `end` keyword showing what
  construct is ending, such as `module Foo` or `function bar`. The minimum
  block length can be configured via
  [`inlay_hint.block_end_min_lines`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/inlay_hint/block_end_min_lines)
  (default: 25 lines).

### Deprecated

- Running `jetls` without a subcommand (e.g., `jetls --stdio`) is deprecated.
  Use `jetls serve` instead. The support for `jetls` without a subcommand will
  be removed in a future release.

### Changed

- Namespace symbols (`if`/`let`/`for`/`while`/`@static if` blocks) are now
  excluded from workspace symbol search. These symbols exist only to provide
  hierarchical structure in the document outline, not to represent actual
  definitions.

- `textDocument/diagnostic` now supports cancellation, avoiding to compute
  staled diagnostics (https://github.com/aviatesk/JETLS.jl/pull/524)

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest,
  fixing the root causes of https://github.com/aviatesk/JETLS.jl/issues/492,
  and https://github.com/aviatesk/JETLS.jl/issues/508.

### Fixed

- Lowering diagnostics no longer report issues in macro-generated code that
  users cannot control. User-written identifiers processed by new-style macros
  are still reported, but old-style macros are not yet supported due to
  JuliaLowering limitations.

- Fixed false positive `lowering/unused-argument` and `lowering/unused-local`
  diagnostics that could appear before full-analysis completes when macros
  cannot be expanded. Fixed https://github.com/aviatesk/JETLS.jl/issues/522.

- Fixed diagnostic configuration pattern merging to use composite keys.
  Previously, patterns with the same `pattern` value but different `path` would
  overwrite each other.
  Now patterns are identified by `(match_by, match_type, path, pattern)`,
  allowing multiple rules for the same pattern with different paths.

- Fixed potential segfault on server exit by implementing graceful shutdown of
  worker tasks. All `Threads.@spawn`ed tasks are now properly terminated before
  the server exits. (xref: https://github.com/JuliaLang/julia/issues/32983, https://github.com/aviatesk/JETLS.jl/pull/523)

- Fixed thread-safety issue with cached syntax trees. Multiple threads accessing
  the same cached tree during lowering could cause data races and segfaults.
  Cached trees are now copied before use. (https://github.com/aviatesk/JETLS.jl/pull/525)

- Fixed cache not being generated in some cases in the experimental incremental
  analysis mode. The cache is now always created when `CodeInstance` is
  available, ensuring cache reuse works reliably.

- Fixed auto-instantiate creating unwanted versioned manifest files (e.g.,
  `Manifest-v1.12.toml`) via `touch`. A manifest is now only created when
  `Pkg.instantiate()` needs one.
  (https://github.com/aviatesk/JETLS.jl/issues/511,
   https://github.com/aviatesk/JETLS.jl/pull/536;
   thanks [visr](https://github.com/visr))

## 2026-01-23

- Commit: [`9c00dfe`](https://github.com/aviatesk/JETLS.jl/commit/9c00dfe)
- Diff: [`c8e2012...9c00dfe`](https://github.com/aviatesk/JETLS.jl/compare/c8e2012...9c00dfe)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-23")'
  ```

### Added

- Added [`workspace/diagnostic`](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#workspace_diagnostic)
  support to provide `JETLS/live` diagnostics (syntax errors and lowering-based
  analysis) for unopened files in the workspace.

- Added [`diagnostic.all_files`](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/diagnostic/all_files)
  configuration option to control whether diagnostics are reported for unopened
  files. Disabling this can be useful to reduce noise when there are many
  warnings across the workspace.

- Added [`lowering/unsorted-import-names`](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/unsorted-import-names)
  diagnostic that reports when names in `import`, `using`, `export`, or `public`
  statements are not sorted alphabetically. The "Sort import names" code action
  is available to automatically fix the ordering.

- `textDocument/documentHighlight` now supports macro bindings. Highlighting a
  macro name (either in the definition or at a call site) shows all occurrences
  of that macro within the document.

- `textDocument/references` now supports macro bindings. Finding references on
  a macro name (either in the definition or at a call site) shows all
  occurrences of that macro across the package.

### Changed

- Updated TestRunner.jl installation instructions to use the `#release` branch
  for vendored dependencies. TestRunner.jl should now be installed via
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/TestRunner.jl", rev="release")'
  ```
  (aviatesk/TestRunner.jl#14).

- Replaced `inference/undef-local-var` with new `lowering/undef-local-var`
  diagnostic. The new diagnostic uses CFG-aware analysis on lowered code,
  providing faster feedback via `textDocument/diagnostic` without waiting for
  full analysis, and offers precise source location information. See the
  [diagnostic reference](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/reference/lowering/undef-local-var)
  for details and workarounds.

- `textDocument/documentSymbol` now uses `SymbolKind.Object` for function
  arguments instead of `SymbolKind.Variable`. This visually distinguishes
  arguments from local variables in the document outline. Since LSP does not
  provide a dedicated `SymbolKind.Argument`, `Object` is used as a workaround.

- `workspace/symbol` now shows the parent function signature or struct name as
  the container name for arguments or fields respectively, making it clearer
  which function or struct they belong to during workspace symbol search.

- Diagnostic `source` field now uses distinct values to indicate which channel
  delivers the diagnostic: `JETLS/live` for on-change diagnostics, `JETLS/save`
  for on-save full analysis, and `JETLS/extra` for external sources like the
  TestRunner.jl integration. This helps users understand when diagnostics update
  and enables filtering by source in editors that support it. See the
  [Sources](https://aviatesk.github.io/JETLS.jl/release/diagnostic/#diagnostic/source)
  documentation for details.

- Yet more improved performance of `workspace/symbol`, `textDocument/references`,
`textDocument/rename`, and `textDocument/definition` by avoiding re-parsing of
  already analyzed files not opened in the editor.

- `workspace/configuration` requests now expect settings to be found under the
  top-level `"jetls"` key, such that a request with `section = "jetls"` produces
  the full configuration. This is to ensure compatibility with generic clients,
  e.g., the neovim client, which may not conform to JETLS's previous
  expectations about how requests with no `section` are handled.
  (https://github.com/aviatesk/JETLS.jl/pull/483; thanks [danielwe](https://github.com/danielwe))

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest.

### Fixed

- Fixed LSP features not working inside `@main` functions.

- Fixed false positive `lowering/captured-boxed-variable` diagnostic when a
  struct's inner constructor defines a local variable with the same name as a
  type parameter (e.g., `struct Foo{T}` with `T = typeof(x)` in the constructor).
  (https://github.com/aviatesk/JETLS.jl/issues/508)

- Fixed severe performance issue when analyzing test files containing many
  `@test` and `@testset` macros. The underlying JuliaLowering issue caused
  macro expansion to be 40-300x slower for test files compared to regular source
  files. (JuliaLang/julia#60756)

## 2026-01-17

- Commit: [`c8e2012`](https://github.com/aviatesk/JETLS.jl/commit/c8e2012)
- Diff: [`4cf9994...c8e2012`](https://github.com/aviatesk/JETLS.jl/compare/4cf9994...c8e2012)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-17")'
  ```

### Added

- `textDocument/definition` now supports global bindings. Previously,
  go-to-definition for global variables couldn't find their definition sites
  since runtime reflection doesn't provide binding location information.
  Now it uses binding occurrence analysis to find definition sites across
  the package, benefiting from the binding occurrences cache.

### Changed

- Improved `workspace/symbol` performance by enabling document symbol caching for
  files not currently open in the editor. Previously, only synced files (opened
  in editor) used the cache, causing repeated parsing for every workspace symbol
  search. The cache is now invalidated via `workspace/didChangeWatchedFiles`
  when unsynced files change on disk.

- Improved `textDocument/references`, `textDocument/rename`, and
  `textDocument/documentHighlight` performance for global bindings by caching
  binding occurrence analysis results per top-level expression. The cache
  persists across requests within the same package, so consecutive
  find-references, rename, or document highlight operations avoid redundant
  lowering.

## 2026-01-15

- Commit: [`4cf9994`](https://github.com/aviatesk/JETLS.jl/commit/4cf9994)
- Diff: [`54b3058...4cf9994`](https://github.com/aviatesk/JETLS.jl/compare/54b3058...4cf9994)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-15")'
  ```

### Added

- Implemented `textDocument/documentSymbol` for structured outline view in editors.
  Provides hierarchical symbol information including modules, functions, structs,
  and local variables with rich detail context.

  <img alt="textDocument/documentSymbol" src="https://github.com/user-attachments/assets/80b9d743-9a81-46e6-bb2b-692d8b6598b4" />

- Implemented `workspace/symbol` for workspace-wide symbol search, allowing
  quickly jumping to any function, type, or variable across the workspace.
  Results include rich context like function signatures for easier identification.

  <img alt="workspace/symbol" src="https://github.com/user-attachments/assets/7ed8b366-d72f-49ff-9dbd-5a18ef66c2b7" />

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest.

## 2026-01-11

- Commit: [`54b3058`](https://github.com/aviatesk/JETLS.jl/commit/54b3058)
- Diff: [`8b3c9db...54b3058`](https://github.com/aviatesk/JETLS.jl/compare/8b3c9db...54b3058)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-11")'
  ```

### Fixed

- Fixed cancellation not working properly for formatting requests
  (Fixed https://github.com/aviatesk/JETLS.jl/issues/465)

- Fixed diagnostic `relatedInformation` range not being localized for notebook cells

## 2026-01-10

- Commit: [`8b3c9db`](https://github.com/aviatesk/JETLS.jl/commit/8b3c9db)
- Diff: [`cbcdc3c...8b3c9db`](https://github.com/aviatesk/JETLS.jl/compare/cbcdc3c...8b3c9db)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-10")'
  ```

### Added

- Added `lowering/captured-boxed-variable` diagnostic that reports variables
  captured by closures requiring boxing. E.g.:
  ```julia
  function abmult1(r::Int)  # `r` is captured and boxed (JETLS lowering/captured-boxed-variable)
      if r < 0
          r = -r
      end
      f = x -> x * r        # RelatedInformation: Closure at L5:9 captures `r`
      return f
  end
  ``` (https://github.com/aviatesk/JETLS.jl/pull/452)

### Changed

- Keyword argument name completion items are now sorted according to their order
  in the method definition.

### Fixed

- Fixed `textDocument/diagnostic` for notebook cells.

- Fixed `textDocument/formatting` and `textDocument/rangeFormatting` for
  notebook cells (Fixed the first issue of https://github.com/aviatesk/JETLS.jl/issues/442).

- Return empty results instead of errors for LSP requests on documents that
  haven't been synchronized via `textDocument/didOpen`
  (Fixed the second issue of https://github.com/aviatesk/JETLS.jl/issues/442).

- Fixed `lowering/undef-global-var` diagnostic incorrectly reporting
  non-constant but defined symbols as undefined in the file-analysis mode.

- Fixed cancellation not working for requests that use server-initiated progress
  (e.g., `textDocument/formatting`, `textDocument/rename`, `textDocument/references`).
  Previously, these requests were marked as handled immediately when the handler
  returned, causing `$/cancelRequest` to be ignored.

- Fixed progress UI cancel button not being displayed for `textDocument/formatting`,
  `textDocument/rangeFormatting`, `textDocument/references`, and
  `textDocument/rename` requests. The server now properly handles both
  `$/cancelRequest` and `window/workDoneProgress/cancel` to abort these requests.

## 2026-01-09

- Commit: [`cbcdc3c`](https://github.com/aviatesk/JETLS.jl/commit/cbcdc3c)
- Diff: [`368e0a1...cbcdc3c`](https://github.com/aviatesk/JETLS.jl/compare/368e0a1...cbcdc3c)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-09")'
  ```

### Fixed

- Fixed `lowering/undef-global-var` diagnostic incorrectly reporting imported
  symbols from dependency packages as undefined.
  when `!JETLS_DEV_MODE`. (https://github.com/aviatesk/JETLS.jl/issues/457)

- Fixed false positive `lowering/undef-global-var` diagnostic for keyword slurp
  arguments with dependent defaults (e.g., `f(; a=1, b=a, kws...)`).
  (JuliaLang/julia#60600)

## 2026-01-08

- Commit: [`368e0a1`](https://github.com/aviatesk/JETLS.jl/commit/368e0a1)
- Diff: [`c5f3c0d...368e0a1`](https://github.com/aviatesk/JETLS.jl/compare/c5f3c0d...368e0a1)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-08")'
  ```

### Added

- Added `lowering/undef-global-var` diagnostic that reports undefined global
  variable references on document change (as you type). This provides faster
  feedback compared to `inference/undef-global-var`, which runs on save.
  The on-change diagnostic detects simple undefined references with accurate
  position information, while the on-save version detects a superset of
  undefined global binding references, including qualified references like
  `Base.undefvar`. (https://github.com/aviatesk/JETLS.jl/pull/450)

  <https://github.com/user-attachments/assets/7825c938-5dae-4bb8-9c84-b95e788461e8>

- Method signature completion for function calls. When typing inside a function
  call (triggered by `(`, `,`, or ` `), compatible method signatures are
  suggested based on already-provided arguments. Selecting a completion inserts
  remaining positional arguments as snippet placeholders with type annotations.
  When you select a completion item in the list, additional details such as
  inferred return type and documentation are displayed (resolved lazily for
  performance). (https://github.com/aviatesk/JETLS.jl/pull/428)

  <https://github.com/user-attachments/assets/19d320a6-459f-4788-9669-d3936920b625>

- Keyword argument name completion for function calls. When typing inside a
  function call (e.g., `func(; |)` or `func(k|)`), available keyword arguments
  are suggested with `=` appended. Already-specified keywords are excluded from
  suggestions, and the spacing around `=` follows the existing style in the call.
  (https://github.com/aviatesk/JETLS.jl/pull/427)

  <https://github.com/user-attachments/assets/d3cdecea-d2eb-4d14-9043-6bc62a6f2833>

- Added `completion.latex_emoji.strip_prefix` configuration option to control
  prefix stripping in LaTeX/emoji completions. Some editors (e.g., Zed) don't
  handle backslash characters in the LSP `sortText` field, causing incorrect
  completion order. Set to `true` to strip prefixes, `false` to keep them.
  If not set, JETLS auto-detects based on client. The auto-detection covers
  only a limited set of known clients, so users experiencing sorting issues
  should explicitly set this option.

- Added `completion.method_signature.prepend_inference_result` configuration
  option to control whether to prepend inferred return type information to the
  documentation of method signature completion items. In some editors (e.g., Zed),
  additional information like inferred return type displayed when an item is
  selected may be cut off in the UI when method signature text is long. Set to
  `true` to show return type in documentation. If not set, JETLS auto-detects
  based on client. The auto-detection covers only a limited set of known clients,
  so users experiencing visibility issues should explicitly set this option.

> [!tip]
> **Help improve auto-detection**:
>
> Some completion configuration options (e.g., `completion.latex_emoji.strip_prefix`,
> `completion.method_signature.prepend_inference_result`) use client-based
> auto-detection for default behavior. If explicitly setting these options clearly
> improves behavior for your client, consider submitting a PR to add your client
> to the [auto-detection](https://github.com/aviatesk/JETLS.jl/blob/14fdc847252579c27e41cd50820aee509f8fd7bd/src/completions.jl#L386) logic.

- Added code actions to delete unused variable assignments. For unused local
  bindings like `y = println(x)`, two new quick fix actions are now available:
  - "Delete assignment": removes `y = `, leaving just `println(x)`
  - "Delete statement": removes the entire assignment statement
  These actions are not shown for (named)tuple destructuring patterns like
  `x, y, z = func()` where deletion would change semantics.

### Changed

- Enhanced global completion items with detailed kind information (`[function]`,
  `[type]`, `[module]`, etc.). When you select a completion item, these
  details are displayed (resolved lazily for performance). The visibility of
  these enhancements varies by client: VSCode updates only the `CompletionItem.detail`
  field (shown above documentation), while Zed is able to update all fields including
  `CompletionItem.kind` for richer presentation with label highlighting
  (combined with https://github.com/aviatesk/zed-julia/pull/1). (https://github.com/aviatesk/JETLS.jl/pull/425)

  > Demo with [aviatesk/zed-julia](https://github.com/aviatesk/zed-julia)

  <https://github.com/user-attachments/assets/a39d7bc5-c46e-40c8-a9ee-0458b3abdcae>

- Improved signature help filtering when a semicolon is present in function calls.
  Methods that require more positional arguments than provided are now filtered
  out once the user enters the keyword argument region (e.g., `g(42;│)` no longer
  shows `g(x, y)` which requires 2 positional arguments). (https://github.com/aviatesk/JETLS.jl/pull/426)

- Signature help and method completion now use type-based filtering. Method
  candidates are filtered based on the inferred types of already-provided
  arguments. For example, signature help and method completions triggered by
  typing `sin(1,│` now shows only `sin(::Real)` instead of all `sin` methods.
  Global constants are also resolved (e.g., `sin(gx,│)` with `const gx = 42`
  correctly infers `Int`). Note that local variable types are not yet resolved,
  (e.g., `let x = 1; sin(x,│); end` would still show all `sin` methods). (https://github.com/aviatesk/JETLS.jl/pull/436)

- Signature help now displays the inferred argument type for the active
  parameter. The parameter documentation shows the passed argument expression
  and its type (e.g., `p ← (arg) :: Int64`).

  https://github.com/user-attachments/assets/a222a44d-9d46-435c-8759-8157005cfc38

- Updated JuliaSyntax.jl and JuliaLowering.jl dependency versions to latest.

- Updated Revise.jl dependency version to v3.13.

### Fixed

- Improved type resolver robustness, eliminating `UndefVarError` messages that
  could appear in server logs during signature help. Fixed https://github.com/aviatesk/JETLS.jl/issues/391. (https://github.com/aviatesk/JETLS.jl/pull/435)

- Fixed signature help parameter highlighting when cursor is not inside any
  argument. For positional arguments exceeding the parameter count, the last
  (vararg) parameter is now highlighted (e.g. `println(stdout,"foo","bar",│)`).
  For keyword arguments after a semicolon, the next unspecified keyword
  parameter is highlighted (e.g., `printstyled("foo"; bold=true,│)` highlights `italic`).

## 2026-01-01

- Commit: [`c5f3c0d`](https://github.com/aviatesk/JETLS.jl/commit/c5f3c0d)
- Diff: [`b61b6fa...c5f3c0d`](https://github.com/aviatesk/JETLS.jl/compare/b61b6fa...c5f3c0d)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2026-01-01")'
  ```

### Fixed

- Fixed method overwrite detection to handle both `Core.CodeInfo` and `Expr`
  source types, making the analysis more robust. (https://github.com/aviatesk/JETLS.jl/pull/421)
- Fixed `toplevel/abstract-field` diagnostic to report correct field locations
  for structs with `<:` subtyping syntax and `const` field modifiers. (https://github.com/aviatesk/JETLS.jl/pull/422)

## 2025-12-31

- Commit: [`b61b6fa`](https://github.com/aviatesk/JETLS.jl/commit/b61b6fa)
- Diff: [`afc5137...b61b6fa`](https://github.com/aviatesk/JETLS.jl/compare/afc5137...b61b6fa)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-31")'
  ```

### Added

- Added `diagnostic.allow_unused_underscore` configuration option (default: `true`).
  When enabled, unused variable diagnostics (`lowering/unused-argument` and
  `lowering/unused-local`) are suppressed for names starting with `_`.
  (https://github.com/aviatesk/JETLS.jl/pull/415)
- Added code action to prefix unused variables with `_`. When triggered on an
  unused variable diagnostic, this quickfix inserts `_` at the beginning of
  the variable name to suppress the warning.
  (https://github.com/aviatesk/JETLS.jl/pull/416)
- Added warning diagnostic for method overwrites (`toplevel/method-overwrite`).
  When a method with the same signature is defined multiple times within a
  package, a warning is reported at the overwriting definition with a link to
  the original definition. Addresses
  https://github.com/aviatesk/JETLS.jl/issues/387.
  (https://github.com/aviatesk/JETLS.jl/pull/417)

  <img alt="toplevel/method-overwrite showcase" src="https://github.com/user-attachments/assets/5c4aa6f7-ebd8-4e07-b3c6-ad6159a76508">

- Added information diagnostic for abstract field types (`toplevel/abstract-field`).
  Reports when a struct field has an abstract type (e.g., `Vector{Integer}` or
  `Pair{Int}`), which often causes performance issues such as dynamic dispatch.
  (https://github.com/aviatesk/JETLS.jl/pull/418, https://github.com/aviatesk/JETLS.jl/pull/419)

  <img alt="toplevel/abstract-field showcase" src="https://github.com/user-attachments/assets/b5f925bb-d518-4e6c-893d-2f91fb1965f6">

### Fixed

- Added patch to vendored JuliaLowering to support `@.` macro expansion.
  This was addressed with a specific patch for the `@.` case, but many of these
  JuliaLowering macro compatibility issues are planned to be resolved
  generically in the future. Fixed https://github.com/aviatesk/JETLS.jl/issues/409.

## 2025-12-19

- Commit: [`afc5137`](https://github.com/aviatesk/JETLS.jl/commit/afc5137)
- Diff: [`c9c5729...afc5137`](https://github.com/aviatesk/JETLS.jl/compare/c9c5729...afc5137)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-19")'
  ```

### Added

- Added CHANGELOG page to the documentation.

### Fixed

- Fixed `inference/undef-global-var` diagnostic being unintentially reported for
  undefined global bindings in dependency packages.
- Fixed syntax/lowering diagnostics not being refreshed when diagnostic
  configuration change via `.JETLSConfig.toml` or LSP configuration. The server
  now sends `workspace/diagnostic/refresh` request to prompt clients to re-pull
  diagnostics. Note that client support varies; e.g. VSCode refreshes
  `textDocument/diagnostic` in response, but Zed does not.

## 2025-12-18

- Commit: [`c9c5729`](https://github.com/aviatesk/JETLS.jl/commit/c9c5729)
- Diff: [`048d9a5...c9c5729`](https://github.com/aviatesk/JETLS.jl/compare/048d9a5...c9c5729)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-18")'
  ```

### Added

- Added `inference/field-error` diagnostic for detecting access to non-existent
  struct fields (e.g., `x.propert` when the field is `property`).
  Closed https://github.com/aviatesk/JETLS.jl/issues/392.
- Added `inference/bounds-error` diagnostic for detecting out-of-bounds field
  access by index (e.g., `tpl[2]` on a `tpl::Tuple{Int}`).
  Note that this diagnostic is for struct/tuple field access, not array indexing.
- Added completion support for Julia keywords.
  Closed https://github.com/aviatesk/JETLS.jl/issues/386.
- Added hover documentation for Julia keywords.
- Initialization options can now be configured via `.JETLSConfig.toml` using the
  `[initialization_options]` section. See the [documentation](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options/configure)
  for details.
- Added file rename support. When renaming a string literal that refers to a
  valid file path (e.g., in `include("foo.jl")`), JETLS now renames both the
  file on disk and updates the string reference in the source code.
  Note that this feature only works when initiating rename from within the
  Julia source code; renaming files externally (e.g., via editor file explorer)
  will not automatically update code references.

### Fixed

- Small adjustments for using JETLS with Julia v1.12.3
- Fixed false negative unused argument diagnostics for functions with keyword
  arguments. For example, `func(a; kw=nothing) = kw` now correctly reports
  `a` as unused. Fixed https://github.com/aviatesk/JETLS.jl/issues/390.
- Fixed stale diagnostics not being cleared when a file is closed or when test
  structure changes remove all diagnostics for a URI.
- Fixed wrong message for diagnostic with multiple stack frames.
  The diagnostic message could be incorrectly overwritten when there are multiple
  stack frames, causing "message must be set" errors in VSCode.
  Fixed https://github.com/aviatesk/JETLS.jl/issues/393.

### Changed

- Completions now return no results when the prefix type is unknown.
  Previously, irrelevant completions were shown for expressions like
  `obj.x` where `obj`'s type could not be resolved.
  Fixed https://github.com/aviatesk/JETLS.jl/issues/389.
- Invalid initialization options are now reported to the user via editor
  notifications instead of only being logged to the server.

## 2025-12-12

- Commit: [`048d9a5`](https://github.com/aviatesk/JETLS.jl/commit/048d9a5)
- Diff: [`9b39829...048d9a5`](https://github.com/aviatesk/JETLS.jl/compare/9b39829...048d9a5)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-12")'
  ```

### Added

- Added `textDocument/references` support for bindings. Both local and global
  bindings are supported, although currently the support for global references
  is experimental and has some notable limitations:
  - References can only be found within the same analysis unit. For example,
    when finding references to `somebinding` defined in `PkgA/src/somefile.jl`,
    usages in `PkgA/src/` can be found, but usages in `PkgA/test/` cannot be
    detected because test files are in a separate analysis unit.
  - Aliasing is not considered. Usages via `using ..PkgA: somebinding as otherbinding`
    or module-qualified access like `PkgA.somebinding` are not detected.
- Added `textDocument/rename` support for global bindings. Similar to global
  references, this feature is experimental and has the same limitations
  regarding analysis unit boundaries and aliasing.

### Fixed

- Fixed false positive unused variable diagnostics in comprehensions with filter
  conditions. For example, `[x for (i, x) in enumerate(xs) if isodd(i)]` no
  longer incorrectly reports `i` as unused.
  Fixes https://github.com/aviatesk/JETLS.jl/issues/360.

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl dependencies to the latest
  development versions, which fixes spurious lowering diagnostics that occurred
  in edge cases such as JuliaLang/julia#60309.

## 2025-12-08

- Commit: [`9b39829`](https://github.com/aviatesk/JETLS.jl/commit/9b39829)
- Diff: [`fd5f113...9b39829`](https://github.com/aviatesk/JETLS.jl/compare/fd5f113...9b39829)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-08")'
  ```

### Added

- Jupyter notebook support: JETLS now provides language features for Julia code
  cells in Jupyter notebooks. As shown in the demo below, all code cells are
  analyzed together as a single source, as if the notebook were a single Julia
  script. JETLS is aware of all cells, so features like go-to-definition,
  completions, and diagnostics work across cells just as they would in a
  regular Julia script.

  > JETLS × notebook LSP demo

  <https://github.com/user-attachments/assets/b5bb5201-d735-4a37-b430-932b519254ee>

### Fixed

- Fixed `UndefVarError` during full analysis by updating the vendored
  JuliaInterpreter.jl to v0.10.9.
- Fixed source location links in hover content to use comma-delimited format
  (`#L<line>,<character>`) instead of `#L<line>C<character>`. The previous
  format was not correctly parsed by VS Code - the column position was ignored.
  The new format follows VS Code's implementation and works with other LSP
  clients like Sublime Text's LSP plugin.
  Fixes https://github.com/aviatesk/JETLS.jl/issues/281.

## 2025-12-06

- Commit: [`fd5f113`](https://github.com/aviatesk/JETLS.jl/commit/fd5f113)
- Diff: [`c23409d...fd5f113`](https://github.com/aviatesk/JETLS.jl/compare/c23409d...fd5f113)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-06")'
  ```

### Fixed

- TestRunner code lenses and code actions now properly wait for file cache
  population before being computed.

### Changed

- Updated JuliaSyntax.jl and JuliaLowering to the latest development versions.

## 2025-12-05

- Commit: [`c23409d`](https://github.com/aviatesk/JETLS.jl/commit/c23409d)
- Diff: [`aae52f5...c23409d`](https://github.com/aviatesk/JETLS.jl/compare/aae52f5...c23409d)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-05")'
  ```

### Changed

- `diagnostic.patterns` from LSP config and file config are now merged instead
  of file config completely overriding LSP config. For patterns with the same
  `pattern` value, file config wins. Patterns unique to either source are preserved.

### Fixed

- Request handlers now wait for file cache to be populated instead of immediately
  returning errors. This fixes "file cache not found" errors that occurred when
  requests arrived before the cache was ready, particularly after opening files.
  (https://github.com/aviatesk/JETLS.jl/issues/273,
   https://github.com/aviatesk/JETLS.jl/issues/274,
   https://github.com/aviatesk/JETLS.jl/issues/327)
- Fixed glob pattern matching for `diagnostic.patterns[].path`: `**` now
  correctly matches zero or more directory levels (e.g., `test/**/*.jl` matches
  `test/testfile.jl`), and wildcards no longer match hidden files/directories.
  (https://github.com/aviatesk/JETLS.jl/pull/359)
- `.JETLSConfig.toml` is now only recognized at the workspace root.
  Previously, config files in subdirectories were also loaded, which was
  inconsistent with [the documentation](https://aviatesk.github.io/JETLS.jl/release/configuration/#config/file-based-config).
- Clean up methods from previous analysis modules after re-analysis to prevent
  stale overload methods from appearing in signature help or completions.

### Internal

- Added heap snapshot profiling support. Create a `.JETLSProfile` file in the
  workspace root to trigger a heap snapshot. The snapshot is saved as
  `JETLS_YYYYMMDD_HHMMSS.heapsnapshot` and can be analyzed using Chrome DevTools.
  See [DEVELOPMENT.md's Profiling](./DEVELOPMENT.md#profiling) section for details.

## 2025-12-02

- Commit: [`aae52f5`](https://github.com/aviatesk/JETLS.jl/commit/aae52f5)
- Diff: [`f9b2c2f...aae52f5`](https://github.com/aviatesk/JETLS.jl/compare/f9b2c2f...aae52f5)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-12-02")'
  ```

### Added

- Added support for LSP `initializationOptions` with the experimental
  `n_analysis_workers` option for configuring concurrent analysis worker tasks.
  See [Initialization options](https://aviatesk.github.io/JETLS.jl/release/launching/#init-options)
  for details.

### Changed

- Parallelized signature analysis phase using `Threads.@spawn`, leveraging the
  thread-safe inference pipeline introduced in Julia v1.12. This parallelization
  happens automatically when Julia is started with multiple threads, independent
  of the newly added `n_analysis_workers` initialization option.
  With 4 threads (`--threads=4,2` specifically), first-time analysis of CSV.jl
  improved from 30s to 18s (~1.7x faster), and JETLS.jl itself from 154s to 36s
  (~4.3x faster).

### Fixed

- Fixed handling of messages received before the initialize request per
  [LSP 3.17 specification](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#initialize).
- Fixed progress indicator not being cleaned up when analysis throws an error.

## 2025-11-30

- Commit: [`f9b2c2f`](https://github.com/aviatesk/JETLS.jl/commit/f9b2c2f)
- Diff: [`eda08b5...f9b2c2f`](https://github.com/aviatesk/JETLS.jl/compare/eda08b5...f9b2c2f)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-11-30")'
  ```

### Added

- JETLS now automatically runs `Pkg.resolve()` and `Pkg.instantiate()` for
  packages that have not been instantiated yet (e.g., freshly cloned repositories).
  This allows full analysis to work immediately upon opening such packages.
  When no manifest file exists, JETLS first creates a
  [versioned manifest](https://pkgdocs.julialang.org/v1/toml-files/#Different-Manifests-for-Different-Julia-versions)
  (e.g., `Manifest-v1.12.toml`).
  This behavior is controlled by the `full_analysis.auto_instantiate`
  configuration option (default: `true`). Set it to `false` to disable.
- When `full_analysis.auto_instantiate` is disabled, JETLS now checks if the
  environment is instantiated and warns the user if not.

### Fixed

- Fixed error when receiving notifications after shutdown request. The server
  now silently ignores notifications instead of causing errors from invalid
  property access (which is not possible for notifications).
- Fixed race condition in package environment detection when multiple files are
  opened simultaneously. Added global lock to `activate_do` to serialize
  environment switching operations. This fixes spurious "Failed to identify
  package environment" warnings.
- Fixed document highlight and rename not working for function parameters
  annotated with `@nospecialize` or `@specialize`.

### Internal

- Fixed Revise integration in development mode. The previous approach of
  dynamically loading Revise via `Base.require` didn't work properly because
  Revise assumes it's loaded from a REPL session. Revise is now a direct
  dependency that's conditionally loaded at compile time based on the
  `JETLS_DEV_MODE` flag.
- Significantly refactored the full-analysis pipeline implementation. Modified
  the full-analysis pipeline behavior to output more detailed logs when
  `JETLS_DEV_MODE` is enabled.

## 2025-11-28

- Commit: [`eda08b5`](https://github.com/aviatesk/JETLS.jl/commit/eda08b5)
- Diff: [`6ec51e1...eda08b5`](https://github.com/aviatesk/JETLS.jl/compare/6ec51e1...eda08b5)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-11-28")'
  ```

### Changed

- Pinned installation now uses release tags (`rev="YYYY-MM-DD"`) instead of
  branch names (`rev="releases/YYYY-MM-DD"`). The `releases/YYYY-MM-DD` branches
  will be deleted after merging since `[sources]` entries reference commit
  SHAs directly. Existing release branches (`releases/2025-11-24` through
  `releases/2025-11-27`) will be kept until the end of December 2025 for
  backward compatibility.

### Fixed

- Fixed false `lowering/macro-expansion-error` diagnostics appearing before
  initial full-analysis completes. These diagnostics are now skipped until
  module context is available, then refreshed via `workspace/diagnostic/refresh`.
  Fixes https://github.com/aviatesk/JETLS.jl/issues/279 and
  https://github.com/aviatesk/JETLS.jl/issues/290.
  (https://github.com/aviatesk/JETLS.jl/pull/333)

### Removed

- Removed the deprecated `runserver.jl` script. Users should use the `jetls`
  executable app instead. See the [2025-11-24](https://github.com/aviatesk/JETLS.jl/blob/master/CHANGELOG.md#2025-11-24)
  release notes for migration details.

## 2025-11-27

- Commit: [`6ec51e1`](https://github.com/aviatesk/JETLS.jl/commit/6ec51e1)
- Diff: [`6bc34f1...6ec51e1`](https://github.com/aviatesk/JETLS.jl/compare/6bc34f1...6ec51e1)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-11-27")'
  ```

### Added

- Added `--version` (`-v`) option to the `jetls` CLI to display version information.
  The `--help` output now also includes the version. Version is stored in the
  `JETLS_VERSION` file and automatically updated during releases.
- Automatic GitHub Release creation when release PRs are merged.
  You can view releases at <https://github.com/aviatesk/JETLS.jl/releases>.
  The contents are and will be extracted from this CHANGELOG.md.

### Changed

- Updated CodeTracking.jl, LoweredCodeUtils and JET.jl dependencies to the
  latest development versions.

### Internal

- Automation for release process: `scripts/prepare-release.sh` automates
  release branch creation, dependency vendoring, and PR creation.
- Automatic CHANGELOG.md updates via CI when release PRs are merged.

## 2025-11-26

- Commit: [`6bc34f1`](https://github.com/aviatesk/JETLS.jl/commit/6bc34f1)
- Diff: [`2be0cff...6bc34f1`](https://github.com/aviatesk/JETLS.jl/compare/2be0cff...6bc34f1)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-11-26")'
  ```

### Changed

- Updated JuliaSyntax.jl and JuliaLowering.jl dependencies to the latest
  development versions.
- Updated documentation deployment to use `release` as the default version.
  The documentation now has two versions in the selector: `release` (stable) and
  `dev` (development). The root URL redirects to `/release/` by default.
  The release documentation index page shows the release date extracted from
  commit messages.

## 2025-11-25

- Commit: [`2be0cff`](https://github.com/aviatesk/JETLS.jl/commit/2be0cff)
- Diff: [`fac4eaf...2be0cff`](https://github.com/aviatesk/JETLS.jl/compare/fac4eaf...2be0cff)
- Installation:
  ```bash
  julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="2025-11-25")'
  ```

### Added

- Added CI workflow for testing the vendored release environment.
  This validates that changes to master don't break the release branch.
  (https://github.com/aviatesk/JETLS.jl/pull/321)
- Added CI workflow for the `release` branch with tests and documentation deployment.
  Documentation for the `release` branch is now available at <https://aviatesk.github.io/JETLS.jl/release/>.
  (https://github.com/aviatesk/JETLS.jl/pull/321)

### Fixed

- Fixed vendoring script to remove unused weakdeps and extensions from vendored
  packages. These could interact with user's package environment unexpectedly.
  Extensions that are actually used by JETLS are preserved with updated UUIDs.
  Fixes https://github.com/aviatesk/JETLS.jl/issues/312.
  (https://github.com/aviatesk/JETLS.jl/pull/320)

## 2025-11-24

- Commit: [`fac4eaf`](https://github.com/aviatesk/JETLS.jl/commit/fac4eaf)

### Changed / Breaking

- Implemented environment isolation via dependency vendoring to prevent conflicts
  between JETLS dependencies and packages being analyzed.
  All JETLS dependencies are now vendored with rewritten UUIDs in the `release`
  branch, allowing JETLS to maintain its own isolated copies of dependencies.
  This resolves issues where version conflicts between JETLS and analyzed
  packages would prevent analysis.
  Users should install JETLS from the `release` branch using
  `Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="release")`.
  (https://github.com/aviatesk/JETLS.jl/pull/314)
  - For developers:
    See <https://github.com/aviatesk/JETLS.jl/blob/master/DEVELOPMENT.md#release-process>
    for details on the release process.
- Migrated the JETLS entry point from the `runserver.jl` script to the `jetls`
  [executable app](https://pkgdocs.julialang.org/dev/apps/) defined by JETLS.jl itself.
  This significantly changes how JETLS is installed and launched,
  while the new methods are generally simpler:
  (https://github.com/aviatesk/JETLS.jl/pull/314)
  - Installation: Install the `jetls` executable app using:
    ```bash
    julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="release")'
    ```
    This installs the executable to `~/.julia/bin/jetls`.
    Make sure `~/.julia/bin` is in your `PATH`.
  - Updating: Update JETLS to the latest version by re-running the installation command:
    ```bash
    julia -e 'using Pkg; Pkg.Apps.add(; url="https://github.com/aviatesk/JETLS.jl", rev="release")'
    ```
  - Launching: Language clients should launch JETLS using the `jetls` executable with appropriate options.
    See <https://aviatesk.github.io/JETLS.jl/release/launching/> for detailed launch options.
  - The VSCode language client `jetls-client` and Zed extension `aviatesk/zed-julia` has been updated accordingly.
- Changed diagnostic configuration schema from `[diagnostic.codes]` to
  `[[diagnostic.patterns]]` for more flexible pattern matching.
  (https://github.com/aviatesk/JETLS.jl/pull/299)
- Renamed configuration section from `[diagnostics]` to `[diagnostic]` for consistency.
  (https://github.com/aviatesk/JETLS.jl/pull/299)

### Added

- Added configurable diagnostic serveirty support with hierarchical diagnostic
  codes in `"category/kind"` format.
  Users can now control which diagnostics are displayed and their severity
  levels through fine-grained configuration.
  (https://github.com/aviatesk/JETLS.jl/pull/298)
- Added pattern-based diagnostic configuration supporting message-based
  matching in addition to code-based matching.
  Supports both `literal` and `regex` patterns with a four-tier priority system.
  (https://github.com/aviatesk/JETLS.jl/pull/299)
- Added file path-based filtering for diagnostic patterns.
  Users can specify glob patterns (e.g., `"test/**/*.jl"`) to apply diagnostic
  configurations to specific files or directories.
  (https://github.com/aviatesk/JETLS.jl/pull/313)
- Added LSP `codeDescription` implementation with clickable documentation links
  for diagnostics. (https://github.com/aviatesk/JETLS.jl/pull/298)
- Added this change log. (https://github.com/aviatesk/JETLS.jl/pull/316)

### Fixed

- Fixed UTF-8 position encoding to use byte offsets instead of character counts.
  This resolves misalignment issues in UTF-8-based editors like Helix while maintaining compatibility with UTF-16 editors like VS Code.
  (https://github.com/aviatesk/JETLS.jl/pull/306)
