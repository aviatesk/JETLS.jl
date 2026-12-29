abstract type ExtraDiagnosticsKey end
to_uri(key::ExtraDiagnosticsKey) = to_uri_impl(key)::URI
@eval to_key(key::ExtraDiagnosticsKey) = hash(key, $(rand(UInt)))

struct TestsetDiagnosticsKey <: ExtraDiagnosticsKey
    uri::URI
    testset_name::String
    testset_index::Int
end
to_uri_impl(key::TestsetDiagnosticsKey) = key.uri

struct ConfigDiagnosticsKey <: ExtraDiagnosticsKey
    uri::URI
end
to_uri_impl(key::ConfigDiagnosticsKey) = key.uri

struct TestsetResult
    result::TestRunnerResult
    key::TestsetDiagnosticsKey
end

struct TestsetInfo
    st0::SyntaxTree
    result::TestsetResult
    TestsetInfo(st0::SyntaxTree) = new(st0)
    TestsetInfo(st0::SyntaxTree, result::TestsetResult) = new(st0, result)
end

const EMPTY_TESTSETINFOS = TestsetInfo[]

"""
    LineStartsIndex

`Vector{Int}` of 1-based byte offsets where each line begins. `line_starts[i]` is
the byte at which line `i-1` (0-based, LSP convention) starts; `line_starts[1]`
is always `1`. Built once per textbuf by [`build_line_starts`](@ref) so position
↔ offset conversions on a [`FileInfo`](@ref) can locate the line in O(log N)
instead of O(N).
"""
const LineStartsIndex = Vector{Int}

"""
    build_line_starts(textbuf::Vector{UInt8}) -> LineStartsIndex

Walk `textbuf` once and return the byte offsets where each line begins. The first
entry is always `1`; each subsequent entry is the byte immediately after a `'\\n'`.
A trailing newline produces a phantom empty last line whose start is one past the
end of the buffer (matching how LSP positions can land just past a terminating
newline).
"""
function build_line_starts(textbuf::Vector{UInt8})
    starts = Int[1]
    @inbounds for i in 1:length(textbuf)
        if textbuf[i] == UInt8('\n')
            push!(starts, i + 1)
        end
    end
    return starts
end

# Side tables for the per-node analysis results `TypeAnnotation` records on the
# inferred tree. A fresh instance is created per inference pass (matching the
# pre-standard-tree behavior of starting each pass with empty `:type`/`:matches`
# graph attributes), and the final pass's instance is owned by
# `InferredTreeContext`, so annotations never outlive the analysis nor mutate
# nodes shared with other trees.
struct TreeAnnotations
    types::Dict{SyntaxTree,Any}
    matches::Dict{SyntaxTree,Vector{Core.MethodMatch}}
end
TreeAnnotations() = TreeAnnotations(
    Dict{SyntaxTree,Any}(), Dict{SyntaxTree,Vector{Core.MethodMatch}}())

struct InferredTreeContext
    inferred_tree::SyntaxTree
    annotations::TreeAnnotations
    # `byte_range => kind` for the surface node each lowered node was lowered
    # from (first element of `BS.flattened_provenance`). First-write-wins,
    # mirroring a `traverse`-then-pick-first lookup.
    surface_kind_index::Dict{UnitRange{Int}, Symbol}
    # Every lowered node keyed by its own `byte_range`, in preorder. The
    # preorder property is load-bearing for the "last `:call` wins"
    # semantics in `type_for_call`.
    by_byte_range::Dict{UnitRange{Int}, Vector{SyntaxTree}}
    # Result types from typed `:call` nodes whose first provenance is a
    # `:macrocall`, keyed by the macrocall's `byte_range`.
    macrocall_types::Dict{UnitRange{Int}, Vector{Any}}
    # Every `:return` node, in two parallel `Vector`s sorted by
    # `JS.first_byte` (so `searchsortedfirst` is valid on `return_first_bytes`).
    # User-vs-synthetic classification is derived per-query from
    # `user_return_form_ranges` below — @mlechu's idea.
    return_first_bytes::Vector{Int}
    return_nodes::Vector{SyntaxTree}
    # For each `:return` node in a method body, the byte range of the method definition,
    # closures included. Used by `type_for_branching` to exclude the `:return`s of the
    # closures defined inside the queried range.
    return_method_ranges::Dict{SyntaxTree,UnitRange{Int}}
    # Byte ranges of every user-written `:return` surface form in `st3`
    # (`st3` not `st0` so macro-expansion-introduced `:return`s are included).
    # Consumed by `type_for_branching`.
    user_return_form_ranges::Vector{UnitRange{Int}}
    # For each lowered node inside the body of some OC, the byte range of that OC's
    # `:opaque_closure_method`. Used by `tmerge_at_range` to filter OC construction
    # scaffolding sharing a byte range with the user's yield expression: a node is kept
    # only when the OC whose body it's in has the queried byte range — so inner-OC noise
    # inside an outer OC body (e.g. multi-`for` comprehension, closure-of-closure) is
    # filtered when querying at the inner OC's range.
    oc_body_scope::Dict{SyntaxTree,UnitRange{Int}}
    # Refined OC argument types keyed by argument binding byte range.
    oc_argument_binding_types::Dict{UnitRange{Int},Any}
end

const InferredContextCacheKey = Tuple{Module,UInt,UnitRange{Int}}
const InferredContextCacheData = Base.PersistentDict{
    InferredContextCacheKey,Union{Nothing,InferredTreeContext}}
const InferredContextCache = LWContainer{InferredContextCacheData,LWStats}

# Current text snapshot for both synchronized documents and on-demand unsynced workspace
# files, plus per-snapshot caches derived from the parsed stream.
struct FileInfo
    # Process-unique text snapshot ID, kept across metadata-only updates. Unlike `version`
    # (reused after reopen) or `objectid` (reused after GC), it can be hashed into
    # fingerprints that outlive this `FileInfo`.
    identity::String
    version::Int
    parsed_stream::JS.ParseStream
    filename::String
    encoding::LSP.PositionEncodingKind.Ty
    testsetinfos::Vector{TestsetInfo}
    # `st0` cache for synchronized documents, built from `parsed_stream` when the
    # constructor is given `cache_tree0=true`. Access through `build_syntax_tree`,
    # which shares this tree across requests, so it must never be mutated in place
    # (lowering builds new nodes instead). Unsynced files keep this `nothing`;
    # workspace-wide hot paths should rely on summary caches instead of retaining
    # `st0` for every file.
    syntax_tree0::Union{Nothing,SyntaxTree}
    # Intentionally unbounded within a `FileInfo`: synced documents usually receive
    # repeated type queries for the same top-level tree. Content updates replace the
    # whole `FileInfo`, and full-analysis updates clear this cache so old analysis
    # worlds can be released. Unlike the `syntax_tree0` cache, inferred
    # contexts are several times heavier; e.g. caching them for unsynced workspace
    # files would retain roughly 140 MiB for JETLS' own `src/`, so keep this `nothing`
    # outside synchronized documents.
    inferred_context_cache::Union{Nothing,InferredContextCache}
    # Cached line-starts index for the current `parsed_stream.textbuf`. `offset_to_xy`
    # / `xy_to_offset` are called heavily by every LSP feature, so amortizing the
    # O(N) line scan once per FileInfo (constructed on didOpen / didChange) is a
    # net win across the server.
    line_starts::LineStartsIndex

    function FileInfo(
            version::Int, parsed_stream::JS.ParseStream, filename::AbstractString,
            encoding::LSP.PositionEncodingKind.Ty = LSP.PositionEncodingKind.UTF16,
            testsetinfos::Vector{TestsetInfo} = EMPTY_TESTSETINFOS;
            cache_tree0::Bool = false,
            inferred_context_cache::Union{Nothing,InferredContextCache} = nothing
        )
        syntax_tree0 = cache_tree0 ?
            JS.build_tree(SyntaxTree, parsed_stream; filename) : nothing
        @static if JETLS_TEST_MODE
            syntax_tree0 === nothing || register_syntax_tree0!(syntax_tree0)
        end
        line_starts = build_line_starts(parsed_stream.textbuf)
        new(unique_id("FileInfo"), version, parsed_stream, filename, encoding,
            testsetinfos, syntax_tree0, inferred_context_cache, line_starts)
    end
end
@define_override_constructor FileInfo # For testsetinfos update

function FileInfo( # Constructor for production code (with URI)
        version::Int, parsed_stream::JS.ParseStream, uri::URI, args...; kwargs...
    )
    filename = uri2filename(uri)
    return FileInfo(version, parsed_stream, filename, args...; kwargs...)
end

function FileInfo( # Constructor for test code (with raw text input and filename)
        version::Int, s::Union{Vector{UInt8},AbstractString}, args...; kwargs...
    )
    return FileInfo(version, ParseStream!(s), args...; kwargs...)
end

# Secondary file cache representing on-disk state.
# Created on `textDocument/didOpen` and updated on `textDocument/didSave`.
# Used primarily for testrunner integration where consistency between on-disk state
# and editor state needs to be verified.
struct SavedFileInfo
    parsed_stream::JS.ParseStream
    syntax_node::JS.SyntaxNode
    encoding::LSP.PositionEncodingKind.Ty
    line_starts::LineStartsIndex

    function SavedFileInfo(parsed_stream::JS.ParseStream, uri::URI, encoding::LSP.PositionEncodingKind.Ty)
        filename = uri2filename(uri)
        syntax_node = JS.build_tree(JS.SyntaxNode, parsed_stream; filename)
        line_starts = build_line_starts(parsed_stream.textbuf)
        new(parsed_stream, syntax_node, encoding, line_starts)
    end
end

struct ConfigDocumentInfo
    version::Int
    text::String
    config_data::Union{Nothing,Dict{String,Any}}
end

# Notebook document synchronization
# =================================

struct NotebookCellInfo
    uri::URI
    kind::LSP.NotebookCellKind.Ty
    # The client-tracked text-document version of this cell. Each notebook cell is an
    # independent text document with its own version counter, distinct from the enclosing
    # `NotebookInfo.version` (the notebook-document version). This per-cell version is what
    # the client expects in `OptionalVersionedTextDocumentIdentifier` for cell edits.
    version::Int
    text::String
end

struct CellRange
    cell_uri::URI
    line_offset::Int  # 0-based line offset in concatenated source
end

struct ConcatenatedNotebook
    source::String
    cell_ranges::Vector{CellRange}
end

struct NotebookInfo
    version::Int
    notebookType::String
    encoding::LSP.PositionEncodingKind.Ty
    cells::Vector{NotebookCellInfo}
    concat::ConcatenatedNotebook
end
@define_override_constructor NotebookInfo

# Captured on the document-sync worker before any later document edits are applied.
struct DocumentSnapshot
    fi::FileInfo
    cache_uri::URI
    notebook::Union{Nothing,ConcatenatedNotebook}
end

struct SnapshotRequestMessage
    msg::Any
    snapshot::Union{Nothing,DocumentSnapshot}
end

abstract type AbstractCancelFlag end
function is_cancelled end

"""
    CancelFlag

A thread-safe cancellation flag used to signal that an operation should be cancelled.

Cancellation can occur via two LSP mechanisms:
1. `\$/cancelRequest` - Client cancels a request by its message ID
2. `window/workDoneProgress/cancel` - Client cancels a server-initiated progress by its token

When either notification arrives, the corresponding `CancelFlag` in `server.state.currently_handled`
is looked up (by message ID or progress token) and `cancel!` is called on it.
Long-running operations should periodically check `is_cancelled(cancel_flag)` and abort if true.
"""
mutable struct CancelFlag <: AbstractCancelFlag
    @atomic cancelled::Bool
end
const DUMMY_CANCEL_FLAG = CancelFlag(false)

function cancel!(cancel_flag::CancelFlag)
    @atomic :release cancel_flag.cancelled = true
end

is_cancelled(cancel_flag::CancelFlag) = @atomic :acquire cancel_flag.cancelled

"""
    CombinedCancelFlag

Combines two `CancelFlag`s so that `is_cancelled` returns true if either flag is cancelled.

This is used for server-initiated progress where cancellation can come from two sources:
- `flag1`: The original request's cancel flag (cancelled via `\$/cancelRequest`)
- `flag2`: The progress token's cancel flag (cancelled via `window/workDoneProgress/cancel`)

When using server-initiated progress, the original request's `CancelFlag` is stored in the
`RequestCaller` struct. When the progress response arrives, a `CombinedCancelFlag` is created
to check both the original request cancellation and the progress UI cancellation.
"""
struct CombinedCancelFlag <: AbstractCancelFlag
    flag1::CancelFlag
    flag2::CancelFlag
end
is_cancelled(cf::CombinedCancelFlag) = is_cancelled(cf.flag1) || is_cancelled(cf.flag2)

struct CancellableToken{T}
    token::T
    cancel_flag::CancelFlag
end

const URI2Diagnostics = Dict{URI,Vector{Diagnostic}}

struct AnalysisResult
    entry::AnalysisEntry
    uri2diagnostics::URI2Diagnostics
    analyzer::LSAnalyzer
    analyzed_file_infos::Dict{URI,JET.AnalyzedFileInfo}
    actual2virtual::JET.Actual2Virtual
    world::UInt
    # whether the analysis loaded the whole unit, so that `analyzed_file_infos` lists every
    # file that the entry file `include`s
    complete::Bool
    function AnalysisResult(
        @nospecialize(entry::AnalysisEntry), uri2diagnostics::URI2Diagnostics,
        analyzer::LSAnalyzer,analyzed_file_infos::Dict{URI,JET.AnalyzedFileInfo},
        actual2virtual::JET.Actual2Virtual, world::UInt, complete::Bool = false)
        return new(
            entry, uri2diagnostics, analyzer, analyzed_file_infos, actual2virtual, world,
            complete)
    end
end

analyzed_file_uris(analysis_result::AnalysisResult) = keys(analysis_result.analyzed_file_infos)

# A reanalysis stopped by a fatal error keeps `analyzed_file_infos` of the previous result, but
# reports the diagnostics of every file that it read, including those it was the first to read.
covered_file_uris(analysis_result::AnalysisResult) =
    union(analyzed_file_uris(analysis_result), keys(analysis_result.uri2diagnostics))

analyzed_file_info(analysis_result::AnalysisResult, uri::URI) = get(analysis_result.analyzed_file_infos, uri, nothing)

# `excluded_uri` is the file itself, or the entry file of the analysis unit it belongs to
struct AnalysisExclusion
    excluded_uri::URI
    pattern::String
end

# A file of a package or its tests that the complete analysis of its unit does not reach
# through `include` from the entry file
struct UnincludedFile
    entry_uri::URI
end

const AnalysisSkipReason = Union{AnalysisExclusion,UnincludedFile}

struct OutOfScope
    module_context::Union{Nothing,Module}
    skip_reason::Union{Nothing,AnalysisSkipReason}
    OutOfScope() = new(nothing, nothing) # really unknown context
    OutOfScope(module_context::Module) = new(module_context, nothing)
    OutOfScope(module_context::Union{Nothing,Module}, skip_reason::AnalysisSkipReason) =
        new(module_context, skip_reason)
end

# TODO support multiple analysis units, which can happen if this file is included from multiple different analysis_units
const AnalysisInfo = Union{AnalysisResult,OutOfScope}

"""
    AnalysisRequest

Queueable scheduling metadata for a full-analysis run.

An `AnalysisRequest` may cross debounce timers, `pending_analyses`, and the
worker queue before it executes. It therefore must not hold cache snapshots such
as the previous analysis result, which can become stale while the request is
waiting. Progress-token round trips keep only scheduling metadata and create the
request later, when the client confirms the token.

`start_after` and `start_by` are the earliest and the latest `time()` at which the analysis
should start. Between them it waits while the unit rests after its last analysis
(`AnalyzedGeneration`).
"""
struct AnalysisRequest
    entry::AnalysisEntry
    uri::URI
    generation::Int
    cancellable_token::Union{Nothing,CancellableToken}
    notify_diagnostics::Bool
    completion::Base.Event
    start_after::Float64
    start_by::Float64
    function AnalysisRequest(
            entry::AnalysisEntry,
            uri::URI,
            generation::Int,
            cancellable_token::Union{Nothing,CancellableToken},
            notify_diagnostics::Bool,
            completion::Base.Event = Base.Event();
            start_after::Float64 = 0.0,
            start_by::Float64 = 0.0
        )
        return new(
            entry, uri, generation, cancellable_token, notify_diagnostics, completion,
            start_after, start_by)
    end
end

# The generation that the last analysis of a unit covers, and the `time()` until which the
# unit rests after that analysis.
struct AnalyzedGeneration
    generation::Int
    rest_until::Float64
end

"""
    AnalysisExecution

Execution-time context for a full-analysis run.

`prev_result` is looked up at the start of `resolve_analysis_request` and is the
baseline result that this analysis run replaces. It is intentionally fixed for
the whole run: it is not a live view of the latest analysis cache. This keeps
intermediate and final results consistent even if the run itself updates the
cache before completion.
"""
mutable struct AnalysisExecution
    const request::AnalysisRequest
    const prev_result::Union{Nothing,AnalysisResult}
    context_refreshed::Bool
    AnalysisExecution(request::AnalysisRequest, prev_result::Union{Nothing,AnalysisResult}) =
        new(request, prev_result, false)
end

abstract type AbstractSignatureAnalysisJob end
signature_analysis_completion(job::AbstractSignatureAnalysisJob) =
    getfield(job, :completion)::Base.Event

const AnalysisCache = LWContainer{Dict{URI,AnalysisInfo}, LWStats}
const TrackedAnalysisEntries = CASContainer{Dict{AnalysisEntry,URI}, CASStats}
const PendingAnalyses = CASContainer{Dict{AnalysisEntry,Union{Nothing,AnalysisRequest}}, CASStats}
const CurrentGenerations = CASContainer{Dict{AnalysisEntry,Int}, CASStats}
const AnalyzedGenerations = CASContainer{Dict{AnalysisEntry,AnalyzedGeneration}, CASStats}
const DebouncedRequests = LWContainer{Dict{AnalysisEntry,Tuple{Timer,Base.Event}}, LWStats}
const InstantiatedEnvs = LWContainer{Set{String}, LWStats}

struct PendingAnalysisRequest
    uri::URI
    invalidate::Bool
    notify_diagnostics::Bool
    debounce::Float64
end

# `decision` is `:pending` while the `auto_instantiate = "prompt"` dialog is shown for the
# environment, then `:accepted` or `:declined`; `waiters` retains the latest deferred
# analysis request for each URI, including the request that opened the prompt.
struct InstantiationPrompt
    decision::Symbol
    waiters::Vector{PendingAnalysisRequest}
end
const InstantiationPrompts = LWContainer{Dict{String,InstantiationPrompt}, LWStats}

struct AnalysisManager
    cache::AnalysisCache
    pending_analyses::PendingAnalyses
    queue::Channel{Union{Nothing,AnalysisRequest}}
    signature_queue::Channel{Union{Nothing,AbstractSignatureAnalysisJob}}
    current_generations::CurrentGenerations
    analyzed_generations::AnalyzedGenerations
    debounced::DebouncedRequests
    tracked_entries::TrackedAnalysisEntries
    instantiated_envs::InstantiatedEnvs
    instantiation_prompts::InstantiationPrompts
    worker_task::Base.RefValue{Task}
    signature_worker_tasks::Vector{Task}
    function AnalysisManager()
        return new(
            AnalysisCache(),
            PendingAnalyses(),
            Channel{Union{Nothing,AnalysisRequest}}(Inf),
            Channel{Union{Nothing,AbstractSignatureAnalysisJob}}(Inf),
            CurrentGenerations(),
            AnalyzedGenerations(),
            DebouncedRequests(),
            TrackedAnalysisEntries(),
            InstantiatedEnvs(),
            InstantiationPrompts(),
            Ref{Task}(), # initialized by start_analysis_worker!
            Task[], # initialized by start_signature_analysis_workers!
        )
    end
end

abstract type RequestCaller end
cancellable_token(caller::RequestCaller) = cancellable_token_impl(caller)::Union{Nothing,ProgressToken}
cancellable_token_impl(::RequestCaller) = nothing

struct Registered
    id::String
    method::String
end

struct ExtraDiagnosticsData
    keys::Dict{UInt,ExtraDiagnosticsKey}
    values::Dict{UInt,URI2Diagnostics}
    ExtraDiagnosticsData(
        keys::Dict{UInt,ExtraDiagnosticsKey}, values::Dict{UInt,URI2Diagnostics}
    ) = new(keys, values)
end
ExtraDiagnosticsData() = ExtraDiagnosticsData(Dict{UInt,ExtraDiagnosticsKey}(), Dict{UInt,URI2Diagnostics}())
function ExtraDiagnosticsData(data::ExtraDiagnosticsData, (key, val)::Pair{<:ExtraDiagnosticsKey,URI2Diagnostics})
    new_data = copy(data)
    new_data[key] = val
    return new_data
end

Base.copy(extra_diagnostics::ExtraDiagnosticsData) = ExtraDiagnosticsData(copy(extra_diagnostics.keys), copy(extra_diagnostics.values))

Base.haskey(extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey) =
    haskey(extra_diagnostics.keys, to_key(key))
Base.getindex(extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey) =
    extra_diagnostics.values[to_key(key)]
function Base.setindex!(extra_diagnostics::ExtraDiagnosticsData, val::URI2Diagnostics, key::ExtraDiagnosticsKey)
    k = to_key(key)
    extra_diagnostics.keys[k] = key
    return extra_diagnostics.values[k] = val
end
function Base.get(extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey, default)
    if haskey(extra_diagnostics, key)
        return extra_diagnostics[key]
    end
    return default
end
function Base.get(f, extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey)
    if haskey(extra_diagnostics, key)
        return extra_diagnostics[key]
    end
    return f()
end
function Base.get!(extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey, default::URI2Diagnostics)
    if haskey(extra_diagnostics, key)
        return extra_diagnostics[key]
    end
    return extra_diagnostics[key] = default
end
function Base.get!(f, extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey)
    if haskey(extra_diagnostics, key)
        return extra_diagnostics[key]
    end
    return extra_diagnostics[key] = f()
end
Base.keys(extra_diagnostics::ExtraDiagnosticsData) = values(extra_diagnostics.keys)
Base.values(extra_diagnostics::ExtraDiagnosticsData) = values(extra_diagnostics.values)
function Base.push!(extra_diagnostics::ExtraDiagnosticsData, (key, val)::Pair{<:ExtraDiagnosticsKey,URI2Diagnostics})
    k = to_key(key)
    push!(extra_diagnostics.keys, k => key)
    push!(extra_diagnostics.values, k => val)
end
function Base.delete!(extra_diagnostics::ExtraDiagnosticsData, key::ExtraDiagnosticsKey)
    k = to_key(key)
    delete!(extra_diagnostics.keys, k)
    delete!(extra_diagnostics.values, k)
end

Base.length(extra_diagnostics::ExtraDiagnosticsData) = length(extra_diagnostics.keys)
Base.eltype(::Type{ExtraDiagnosticsData}) = Pair{ExtraDiagnosticsKey,URI2Diagnostics}
Base.keytype(::Type{ExtraDiagnosticsData}) = ExtraDiagnosticsKey
Base.valtype(::Type{ExtraDiagnosticsData}) = URI2Diagnostics
function Base.iterate(extra_diagnostics::ExtraDiagnosticsData, keysiter=(keys(extra_diagnostics.keys),))
    next = @something iterate(keysiter...) return nothing
    k, nextstate = next
    nextkeysiter = (keysiter[1], nextstate)
    key = extra_diagnostics.keys[k]
    val = extra_diagnostics.values[k]
    return (key => val, nextkeysiter)
end

"""
To extend configuration options, define new config structs here:

    @kwdef struct NewConfig <: ConfigSection
        field1::Maybe{Type1} = nothing
        field2::Maybe{Type2} = nothing
    end
    @define_eq_overloads NewConfig

All fields must be wrapped in `Maybe{}` to distinguish between cases of
"no configuration set" and those of "user has set some configuration",
which are important for our configuration notification system to work.

Note that `TypeX` should not be defined to include the possibility of being `nothing` like `Union{Nothing,TypeX}`.
In such cases, a further inner configuration level should be used.

For `ConfigSection` subtypes that appear in `Vector` fields, you must implement
`merge_key_value(::NewConfig) -> key_value`, which returns an object to use as key when
merging vectors. Elements with matching keys are merged together; others are preserved or added.

Finally, add the new config section to `JETLSConfig` struct below.
"""
abstract type ConfigSection end

const Maybe{T} = Union{Nothing,T}

function merge_key_value end

struct ConcretizationPattern <: ConfigSection
    pattern::Any
    path::Maybe{Glob.FilenameMatch{String}}
    __pattern_value__::String
end
@define_eq_overloads ConcretizationPattern
merge_key_value(pattern::ConcretizationPattern) = (pattern.path, pattern.__pattern_value__)

@kwdef struct FullAnalysisConfig <: ConfigSection
    debounce::Maybe{Float64} = nothing
    auto_instantiate::Maybe{String} = nothing
    concretization_patterns::Maybe{Vector{ConcretizationPattern}} = nothing
    concretization_timeout::Maybe{Float64} = nothing
end
@define_eq_overloads FullAnalysisConfig

const AUTO_INSTANTIATE_ALWAYS = "always"
const AUTO_INSTANTIATE_PROMPT = "prompt"
const AUTO_INSTANTIATE_NEVER = "never"
const AUTO_INSTANTIATE_VALUES = (
    AUTO_INSTANTIATE_ALWAYS,
    AUTO_INSTANTIATE_PROMPT,
    AUTO_INSTANTIATE_NEVER,
)

@kwdef struct TestRunnerConfig <: ConfigSection
    env::Maybe{Dict{String,String}} = nothing
    julia_args::Maybe{Vector{String}} = nothing
end
@define_eq_overloads TestRunnerConfig

const TESTRUNNER_RESERVED_ENV_KEYS = ("JULIA_DEPOT_PATH", "JULIA_LOAD_PATH", "JULIA_PROJECT")

@kwdef struct CustomFormatterConfig <: ConfigSection
    executable::Maybe{String} = nothing
    executable_range::Maybe{String} = nothing
end
@define_eq_overloads CustomFormatterConfig

# Tag used to distinguish `CustomFormatterConfig` from a plain string in the formatter
# field when serializing to / parsing from a config dict. With Configurations.jl this
# was provided by `@option "custom"`, but JETLS's hand-rolled `parse_config_from_dict` needs the tag
# stored explicitly.
const CUSTOM_FORMATTER_ALIAS = "custom"

const FormatterConfig = Union{String,CustomFormatterConfig}

function default_executable(formatter::String)
    if formatter == "Runic"
        return @static Sys.iswindows() ? "runic.bat" : "runic"
    elseif formatter == "JuliaFormatter"
        return @static Sys.iswindows() ? "jlfmt.bat" : "jlfmt"
    else
        return nothing
    end
end

const DIAGNOSTIC_SOURCE_LIVE = "JETLS/live"
const DIAGNOSTIC_SOURCE_SAVE = "JETLS/save"
const DIAGNOSTIC_SOURCE_EXTRA = "JETLS/extra"

const SYNTAX_PARSE_ERROR_CODE = "syntax/parse-error"
const SYNTAX_PARSE_WARNING_CODE = "syntax/parse-warning"
const LOWERING_ERROR_CODE = "lowering/error"
const LOWERING_MACRO_EXPANSION_ERROR_CODE = "lowering/macro-expansion-error"
const LOWERING_INTERNAL_ERROR_CODE = "lowering/internal-error"
const CODE_LOADING_ERROR_CODE = "code-loading/error"
const CODE_LOADING_MISSING_CONCRETIZATION_CODE = "code-loading/missing-concretization"
const CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE = "code-loading/concretization-timeout"
const CODE_LOADING_UNSUPPORTED_FEATURE_CODE = "code-loading/unsupported-feature"
const CODE_LOADING_SKIPPED_CODE = "code-loading/skipped"
const CODE_LOADING_STOPPED_CODE = "code-loading/stopped"
const DEFINITION_METHOD_OVERWRITE_CODE = "definition/method-overwrite"
const DEFINITION_ABSTRACT_FIELD_CODE = "definition/abstract-field"
const BINDING_UNDEF_GLOBAL_CODE = "binding/undef/global"
const BINDING_UNDEF_LOCAL_CODE = "binding/undef/local"
const BINDING_UNDEF_STATIC_PARAM_CODE = "binding/undef/static-param" # currently not reported
const BINDING_UNDEF_EXPORT_CODE = "binding/undef/export"
const BINDING_UNDEF_IMPORT_CODE = "binding/undef/import"
const BINDING_UNUSED_ARGUMENT_CODE = "binding/unused/argument"
const BINDING_UNUSED_LOCAL_CODE = "binding/unused/local"
const BINDING_UNUSED_ASSIGNMENT_CODE = "binding/unused/assignment"
const BINDING_UNUSED_GLOBAL_CODE = "binding/unused/global"
const BINDING_STATIC_PARAM_UNCONSTRAINED_CODE = "binding/static-param/unconstrained"
const BINDING_CAPTURED_BOX_CODE = "binding/captured-box"
const BINDING_AMBIGUOUS_SOFT_SCOPE_CODE = "binding/ambiguous-soft-scope"
const IMPORT_UNUSED_CODE = "import/unused"
const IMPORT_UNSORTED_NAMES_CODE = "import/unsorted-names"
const CONTROL_UNREACHABLE_CODE = "control/unreachable"
const CONTROL_INACTIVE_CODE = "control/inactive"
const CONTROL_UNUSED_LABEL_CODE = "control/unused-label"
const CONTROL_NON_BOOL_COND_CODE = "control/non-bool-cond"
const CALL_NO_METHOD_CODE = "call/no-method"
const CALL_AMBIGUOUS_METHOD_CODE = "call/ambiguous-method"
const CALL_INVALID_INVOKE_CODE = "call/invalid-invoke"
const CALL_KEYWORD_MISSING_CODE = "call/keyword/missing"
const CALL_KEYWORD_UNSUPPORTED_CODE = "call/keyword/unsupported"
const CALL_KEYWORD_TYPE_MISMATCH_CODE = "call/keyword/type-mismatch"
const TYPE_ASSERTION_FAILURE_CODE = "type-assertion/failure"
const FIELD_READ_MISSING_CODE = "field/read/missing"
const FIELD_WRITE_MISSING_CODE = "field/write/missing"
const FIELD_WRITE_READONLY_CODE = "field/write/readonly"
const INDEX_READ_BOUNDS_CODE = "index/read/bounds"
const DOCSTRING_ORPHANED_CODE = "docstring/orphaned"
const DEPRECATION_BINDING_CODE = "deprecation/binding"
const DEPRECATION_METHOD_CODE = "deprecation/method"
const TEST_FAILURE_CODE = "test/failure"
const TEST_ALWAYS_FAILING_CODE = "test/always-failing"
const CONFIG_DEPRECATED_KEY_CODE = "config/deprecated-key"
const CONFIG_DEPRECATED_VALUE_CODE = "config/deprecated-value"
const DIRECTIVE_INVALID_CODE = "directive/invalid"
const DIRECTIVE_UNFULFILLED_CODE = "directive/unfulfilled"
const DIRECTIVE_UNUSED_CODE = "directive/unused"

const ALL_DIAGNOSTIC_CODES = Set{String}(String[
    SYNTAX_PARSE_ERROR_CODE,
    SYNTAX_PARSE_WARNING_CODE,
    LOWERING_ERROR_CODE,
    LOWERING_MACRO_EXPANSION_ERROR_CODE,
    LOWERING_INTERNAL_ERROR_CODE,
    CODE_LOADING_ERROR_CODE,
    CODE_LOADING_MISSING_CONCRETIZATION_CODE,
    CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE,
    CODE_LOADING_UNSUPPORTED_FEATURE_CODE,
    CODE_LOADING_SKIPPED_CODE,
    CODE_LOADING_STOPPED_CODE,
    DEFINITION_METHOD_OVERWRITE_CODE,
    DEFINITION_ABSTRACT_FIELD_CODE,
    BINDING_UNDEF_GLOBAL_CODE,
    BINDING_UNDEF_LOCAL_CODE,
    BINDING_UNDEF_STATIC_PARAM_CODE,
    BINDING_UNDEF_EXPORT_CODE,
    BINDING_UNDEF_IMPORT_CODE,
    BINDING_UNUSED_ARGUMENT_CODE,
    BINDING_UNUSED_LOCAL_CODE,
    BINDING_UNUSED_ASSIGNMENT_CODE,
    BINDING_UNUSED_GLOBAL_CODE,
    BINDING_STATIC_PARAM_UNCONSTRAINED_CODE,
    BINDING_CAPTURED_BOX_CODE,
    BINDING_AMBIGUOUS_SOFT_SCOPE_CODE,
    IMPORT_UNUSED_CODE,
    IMPORT_UNSORTED_NAMES_CODE,
    CONTROL_UNREACHABLE_CODE,
    CONTROL_INACTIVE_CODE,
    CONTROL_UNUSED_LABEL_CODE,
    CONTROL_NON_BOOL_COND_CODE,
    CALL_NO_METHOD_CODE,
    CALL_AMBIGUOUS_METHOD_CODE,
    CALL_INVALID_INVOKE_CODE,
    CALL_KEYWORD_MISSING_CODE,
    CALL_KEYWORD_UNSUPPORTED_CODE,
    CALL_KEYWORD_TYPE_MISMATCH_CODE,
    TYPE_ASSERTION_FAILURE_CODE,
    FIELD_READ_MISSING_CODE,
    FIELD_WRITE_MISSING_CODE,
    FIELD_WRITE_READONLY_CODE,
    INDEX_READ_BOUNDS_CODE,
    DOCSTRING_ORPHANED_CODE,
    DEPRECATION_BINDING_CODE,
    DEPRECATION_METHOD_CODE,
    TEST_FAILURE_CODE,
    TEST_ALWAYS_FAILING_CODE,
    CONFIG_DEPRECATED_KEY_CODE,
    CONFIG_DEPRECATED_VALUE_CODE,
    DIRECTIVE_INVALID_CODE,
    DIRECTIVE_UNFULFILLED_CODE,
    DIRECTIVE_UNUSED_CODE,
])

# Codes that diagnostics had before codes were named after the problem rather than the
# analysis that reports it, by the source of the diagnostics that had them. A pattern that
# matches a legacy code applies only to the diagnostics of its new codes from that source.
const LEGACY_DIAGNOSTIC_CODES = Dict{String,Dict{String,Vector{String}}}(
    DIAGNOSTIC_SOURCE_LIVE => Dict{String,Vector{String}}(
        "lowering/undef-global-var" => [BINDING_UNDEF_GLOBAL_CODE],
        "lowering/undef-local-var" => [BINDING_UNDEF_LOCAL_CODE],
        "lowering/undef-export" => [BINDING_UNDEF_EXPORT_CODE],
        "lowering/undef-import" => [BINDING_UNDEF_IMPORT_CODE],
        "lowering/unused-argument" => [BINDING_UNUSED_ARGUMENT_CODE],
        "lowering/unused-local" => [BINDING_UNUSED_LOCAL_CODE],
        "lowering/unused-assignment" => [BINDING_UNUSED_ASSIGNMENT_CODE],
        "lowering/unconstrained-static-parameter" => [BINDING_STATIC_PARAM_UNCONSTRAINED_CODE],
        "lowering/captured-boxed-variable" => [BINDING_CAPTURED_BOX_CODE],
        "lowering/ambiguous-soft-scope" => [BINDING_AMBIGUOUS_SOFT_SCOPE_CODE],
        "lowering/unused-import" => [IMPORT_UNUSED_CODE],
        "lowering/unsorted-import-names" => [IMPORT_UNSORTED_NAMES_CODE],
        "lowering/unreachable-code" => [CONTROL_UNREACHABLE_CODE],
        "lowering/inactive-code" => [CONTROL_INACTIVE_CODE],
        "lowering/unused-label" => [CONTROL_UNUSED_LABEL_CODE],
        "lowering/orphaned-docstring" => [DOCSTRING_ORPHANED_CODE],
        "lowering/deprecated-binding" => [DEPRECATION_BINDING_CODE],
        "lowering/deprecated-function" => [DEPRECATION_METHOD_CODE],
    ),
    DIAGNOSTIC_SOURCE_SAVE => Dict{String,Vector{String}}(
        "toplevel/error" => [CODE_LOADING_ERROR_CODE],
        "toplevel/missing-concretization" => [CODE_LOADING_MISSING_CONCRETIZATION_CODE],
        "toplevel/concretization-timeout" => [CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE],
        "toplevel/unsupported-feature" => [CODE_LOADING_UNSUPPORTED_FEATURE_CODE],
        "toplevel/analysis-skipped" => [CODE_LOADING_SKIPPED_CODE],
        "toplevel/analysis-stopped" => [CODE_LOADING_STOPPED_CODE],
        "toplevel/method-overwrite" => [DEFINITION_METHOD_OVERWRITE_CODE],
        "toplevel/abstract-field" => [DEFINITION_ABSTRACT_FIELD_CODE],
        "inference/undef-global-var" => [BINDING_UNDEF_GLOBAL_CODE],
        "inference/undef-static-param" => [BINDING_UNDEF_STATIC_PARAM_CODE],
        "inference/field-error" => [FIELD_READ_MISSING_CODE, FIELD_WRITE_MISSING_CODE],
        "inference/bounds-error" => [INDEX_READ_BOUNDS_CODE],
        "inference/method-error" => [
            CALL_NO_METHOD_CODE, CALL_AMBIGUOUS_METHOD_CODE, CALL_KEYWORD_UNSUPPORTED_CODE],
        "inference/undef-keyword" => [CALL_KEYWORD_MISSING_CODE],
        "inference/type-error/non-bool-cond" => [CONTROL_NON_BOOL_COND_CODE],
        "inference/non-boolean-cond" => [CONTROL_NON_BOOL_COND_CODE],
        "inference/type-error/type-assert" => [TYPE_ASSERTION_FAILURE_CODE],
        "inference/type-error/keyword" => [CALL_KEYWORD_TYPE_MISMATCH_CODE],
        "inference/type-error/invoke" => [CALL_INVALID_INVOKE_CODE],
        "inference/failing-test" => [TEST_ALWAYS_FAILING_CODE],
        "inference/deprecated-call" => [DEPRECATION_METHOD_CODE],
    ),
    DIAGNOSTIC_SOURCE_EXTRA => Dict{String,Vector{String}}(
        "testrunner/test-failure" => [TEST_FAILURE_CODE],
    ),
)

# `(source, code) => legacy codes`
const DIAGNOSTIC_CODE_ALIASES = let aliases = Dict{Tuple{String,String},Vector{String}}()
    for (source, legacy_codes) in LEGACY_DIAGNOSTIC_CODES
        for (legacy_code, codes) in legacy_codes, code in codes
            push!(get!(Vector{String}, aliases, (source, code)), legacy_code)
        end
    end
    aliases
end

const DEPRECATED_DIAGNOSTIC_CODES = Dict{String,Vector{String}}(
    legacy_code => codes
    for legacy_codes in values(LEGACY_DIAGNOSTIC_CODES) for (legacy_code, codes) in legacy_codes)

const RENAMED_DIAGNOSTIC_CODES = Set{String}(
    code for codes in values(DEPRECATED_DIAGNOSTIC_CODES) for code in codes)

struct DiagnosticPattern <: ConfigSection
    pattern::Union{Regex,String}
    match_by::String
    match_type::String
    severity::Int
    path::Maybe{Glob.FilenameMatch{String}}
    __pattern_value__::String # used for updated setting tracking
end
@define_eq_overloads DiagnosticPattern
merge_key_value(pattern::DiagnosticPattern) =
    (pattern.match_by, pattern.match_type, pattern.path, pattern.__pattern_value__)

@kwdef struct DiagnosticConfig <: ConfigSection
    enabled::Maybe{Bool} = nothing
    all_files::Maybe{Bool} = nothing
    allow_unused_underscore::Maybe{Bool} = nothing
    patterns::Maybe{Vector{DiagnosticPattern}} = nothing
end
@define_eq_overloads DiagnosticConfig

# `module_name` and `full_analysis` are internal, undocumented options for JETLS development.
@kwdef struct AnalysisOverride <: ConfigSection
    path::Glob.FilenameMatch{String}
    on_include::String = "stop"
    module_name::Maybe{String} = nothing
    full_analysis::Bool = false
end
@define_eq_overloads AnalysisOverride
merge_key_value(analysis_override::AnalysisOverride) = analysis_override.path

# Static initialization options from `InitializeParams.initializationOptions`.
# These are set once during the initialize request and remain constant.
@kwdef struct InitOptions <: ConfigSection
    analysis_overrides::Maybe{Vector{AnalysisOverride}} = nothing
    reuse_native_inference::Maybe{Bool} = nothing
    configuration_section::Maybe{String} = nothing
    pull_diagnostics::Maybe{Bool} = nothing
end
@define_eq_overloads InitOptions
function Base.show(io::IO, init_options::InitOptions)
    print(io, "InitOptions(;")
    analysis_overrides = init_options.analysis_overrides
    analysis_overrides === nothing || print(io, " analysis_overrides=", analysis_overrides)
    reuse_native_inference = init_options.reuse_native_inference
    reuse_native_inference === nothing ||
        print(io, " reuse_native_inference=", reuse_native_inference)
    configuration_section = init_options.configuration_section
    configuration_section === nothing ||
        print(io, " configuration_section=", repr(configuration_section))
    pull_diagnostics = init_options.pull_diagnostics
    pull_diagnostics === nothing || print(io, " pull_diagnostics=", pull_diagnostics)
    print(io, ")")
end
const DEFAULT_INIT_OPTIONS = InitOptions(;
    analysis_overrides=AnalysisOverride[], reuse_native_inference=false,
    pull_diagnostics=false)

@kwdef struct LaTeXEmojiConfig <: ConfigSection
    strip_prefix::Maybe{Union{Missing,Bool}} = nothing # missing is used as sentinel for default setting value
end
@define_eq_overloads LaTeXEmojiConfig

@kwdef struct CompletionConfig <: ConfigSection
    latex_emoji::Maybe{LaTeXEmojiConfig} = nothing
end
@define_eq_overloads CompletionConfig

@kwdef struct CodeLensConfig <: ConfigSection
    references::Maybe{Bool} = nothing
    testrunner::Maybe{Bool} = nothing
end
@define_eq_overloads CodeLensConfig

@kwdef struct InlayHintBlockEndConfig <: ConfigSection
    enabled::Maybe{Bool} = nothing
    min_lines::Maybe{Int} = nothing
end
@define_eq_overloads InlayHintBlockEndConfig

@kwdef struct InlayHintTypesConfig <: ConfigSection
    enabled::Maybe{Bool} = nothing
end
@define_eq_overloads InlayHintTypesConfig

@kwdef struct InlayHintConfig <: ConfigSection
    block_end::Maybe{InlayHintBlockEndConfig} = nothing
    types::Maybe{InlayHintTypesConfig} = nothing
end
@define_eq_overloads InlayHintConfig

@kwdef struct JETLSConfig <: ConfigSection
    diagnostic::Maybe{DiagnosticConfig} = nothing
    full_analysis::Maybe{FullAnalysisConfig} = nothing
    testrunner::Maybe{TestRunnerConfig} = nothing
    formatter::Maybe{FormatterConfig} = nothing
    completion::Maybe{CompletionConfig} = nothing
    code_lens::Maybe{CodeLensConfig} = nothing
    inlay_hint::Maybe{InlayHintConfig} = nothing
    # This initialization options are read once at the server initialization and held in
    # `server.state.init_options`, so it might seem strange to hold them here also,
    # but they need to be set here for cases where initialization options are set in
    # .JETLSConfig.toml.
    initialization_options::Maybe{InitOptions} = nothing
end
@define_eq_overloads JETLSConfig

const DEFAULT_CONFIG = JETLSConfig(;
    diagnostic = DiagnosticConfig(true, true, true, DiagnosticPattern[]),
    full_analysis = FullAnalysisConfig(
        @static(JETLS_TEST_MODE ? 0.0 : 5.0),
        @static(JETLS_TEST_MODE ? AUTO_INSTANTIATE_ALWAYS : AUTO_INSTANTIATE_PROMPT),
        ConcretizationPattern[],
        JET.DEFAULT_CONCRETIZATION_TIMEOUT),
    testrunner = TestRunnerConfig(Dict{String,String}(), String[]),
    formatter = "Runic",
    completion = CompletionConfig(LaTeXEmojiConfig(missing)),
    code_lens = CodeLensConfig(false, true),
    inlay_hint = InlayHintConfig(
        InlayHintBlockEndConfig(true, 25),
        InlayHintTypesConfig(true)),
    initialization_options = DEFAULT_INIT_OPTIONS)

const EMPTY_CONFIG = JETLSConfig()

struct ConfigManagerData
    file_config::JETLSConfig
    lsp_config::JETLSConfig
    file_config_path::Union{Nothing,String}
    settings::JETLSConfig         # Current settings merged from two types of configuration
    filled_settings::JETLSConfig  # Current settings merged from two types of configuration, with `nothing` values filled with defaults
    initialized::Bool
    function ConfigManagerData(
            file_config::JETLSConfig,
            lsp_config::JETLSConfig,
            file_config_path::Union{Nothing,String},
            initialized::Bool
        )
        # Configuration priority:
        # 1. DEFAULT_CONFIG (base layer)
        # 2. LSP config via `workspace/configuration` (middle layer)
        # 3. File config from `.JETLSConfig.toml` (highest priority)
        #    - Allows client-agnostic configuration
        #    - Limited to project root scope only
        #    - Takes precedence since clients don't properly support
        #      hierarchical configuration via scopeUri
        settings = DEFAULT_CONFIG
        settings = merge_settings(settings, lsp_config)
        settings = merge_settings(settings, file_config)
        # Create setting structs without `nothing` values for use by `get_config`
        filled_settings = merge_settings(DEFAULT_CONFIG, settings)
        return new(file_config, lsp_config, file_config_path,
                   settings, filled_settings, initialized)
    end
end

ConfigManagerData() = ConfigManagerData(EMPTY_CONFIG, EMPTY_CONFIG, nothing, false)

# N.B. Can't use `@define_override_constructor` since the main constructor doesn't take all the fields
function ConfigManagerData(
        data::ConfigManagerData;
        file_config::JETLSConfig = data.file_config,
        lsp_config::JETLSConfig = data.lsp_config,
        file_config_path::Union{Nothing,String} = data.file_config_path,
        initialized::Bool = data.initialized
    )
    return ConfigManagerData(file_config, lsp_config, file_config_path, initialized)
end

struct BindingOccurrence
    tree::SyntaxTree
    kind::Symbol
end

# Types for binding occurrences cache.
# IMPORTANT: We must not cache full `SyntaxTree` or `JL.BindingInfo` objects
# as they hold references to large internal structures (syntax graphs, lowering
# contexts). Instead, we extract only the essential information needed for
# LSP features, i.e. mainly binding kind and location information.

struct BindingInfoKey
    mod::Union{Nothing,Module}
    name::String
    kind::Symbol
    BindingInfoKey(binfo::JL.BindingInfo) = new(binfo.mod, binfo.name, binfo.kind)
end

"""
    CachedSyntaxTree

A lightweight representation of syntax tree location information.
This struct stores only the byte range and source location, implementing the
minimum `SyntaxTree` API (`first_byte`, `last_byte`, `source_location`)
required by [`jsobj_to_range`](@ref) that convert syntax tree to LSP `Range` objects.
"""
struct CachedSyntaxTree
    fb::Int
    lb::Int
    line::Int
    column::Int
    function CachedSyntaxTree(st::SyntaxTree)
        return new(JS.first_byte(st), JS.last_byte(st), JS.source_location(st)...)
    end
end
JS.first_byte(cst::CachedSyntaxTree) = cst.fb
JS.last_byte(cst::CachedSyntaxTree) = cst.lb
JS.byte_range(cst::CachedSyntaxTree) = cst.fb:cst.lb
JS.source_location(cst::CachedSyntaxTree) = (cst.line, cst.column)

struct CachedBindingOccurrence
    tree::CachedSyntaxTree
    kind::Symbol
    # Whether the occurrence is within macro arguments that are resolved only
    # approximately, where it may not refer to the binding
    # (see `jl_lower_macro_removed_for_scope_resolution`)
    approximate::Bool
    function CachedBindingOccurrence(occurrence::BindingOccurrence, approximate::Bool)
        return new(CachedSyntaxTree(occurrence.tree), occurrence.kind, approximate)
    end
end

const BindingOccurrencesResult = Dict{BindingInfoKey,Set{CachedBindingOccurrence}}
const BindingOccurrencesRangeCache = Base.PersistentDict{UnitRange{Int},BindingOccurrencesResult}
struct BindingOccurrencesCacheEntry
    # `FileInfo.identity` of the text snapshot these entries were computed from
    file_identity::String
    by_range::BindingOccurrencesRangeCache
    # Complete file-level global summary; `nothing` means it has not been built
    # for this text snapshot. Range-cache misses currently discard it defensively,
    # although top-level ranges of the same snapshot should normally be stable.
    globals::Union{Nothing,BindingOccurrencesResult}
end

const AnyBindingOccurrence = Union{BindingOccurrence,CachedBindingOccurrence}

is_definition_occurrence(occ::AnyBindingOccurrence) = is_definition_occurrence_kind(occ.kind)
is_definition_occurrence_kind(kind::Symbol) =
    kind === :def || kind === :method_def || kind === :qualified_method_def

abstract type AbstractCompletionResolverInfo end

struct GlobalCompletionResolverInfo <: AbstractCompletionResolverInfo
    id::String
    context_module::Module
    world::UInt
    postprocessor::LSPostProcessor
end

struct MethodSignatureCompletionResolverInfo <: AbstractCompletionResolverInfo
    id::String
    world::UInt
    matches::CC.MethodLookupResult
    postprocessor::LSPostProcessor
end

# Lattice element of the dot prefix; held opaquely so resolver-time
# `getproperty(::T, Core.Const(name))` abstract-calls can rebuild the type
# detail per-item without re-running the parse / lowering pipeline.
struct PropertyCompletionResolverInfo <: AbstractCompletionResolverInfo
    id::String
    prefixtyp::Any
    world::UInt
    postprocessor::LSPostProcessor
end

# Type aliases for document-synchronization caches using `SWContainer` (sequential-only updates)
const SavedFileCache = LWContainer{Base.PersistentDict{URI,SavedFileInfo}, LWStats}
const RejectedTextDocuments = SWContainer{Base.PersistentDict{URI,Nothing}, SWStats}
const ConfigDocumentCache = SWContainer{Base.PersistentDict{URI,ConfigDocumentInfo}, SWStats}
const NotebookCache = SWContainer{Base.PersistentDict{URI,NotebookInfo}, SWStats}
const CellToNotebookMap = SWContainer{Base.PersistentDict{URI,URI}, SWStats} # cell URI -> notebook URI

# Type aliases for concurrent updates using CASContainer (lightweight operations)
const ExtraDiagnostics = CASContainer{ExtraDiagnosticsData, CASStats}
const CurrentlyRequested = CASContainer{Base.PersistentDict{String,RequestCaller}, CASStats}
const CurrentlyRegistered = CASContainer{Set{Registered}, CASStats}
const CompletionResolverInfo = CASContainer{Union{Nothing,AbstractCompletionResolverInfo}, CASStats}

# Type aliases for concurrent updates using LWContainer
# Full-analysis invalidation also replaces FileInfo, outside the document-sync worker.
const FileCache = LWContainer{Base.PersistentDict{URI,FileInfo}, LWStats}
const DocumentSymbolCacheData = Base.PersistentDict{URI,Vector{DocumentSymbol}}
const DocumentSymbolCache = LWContainer{DocumentSymbolCacheData, LWStats}
const BindingOccurrencesCacheData = Base.PersistentDict{URI,BindingOccurrencesCacheEntry}
const BindingOccurrencesCache = LWContainer{BindingOccurrencesCacheData, LWStats}
struct LoweringDiagnosticKey
    range::Range
    kind::Symbol
    name::String
end
struct DefUsedNames
    def::Set{String}
    used::Set{String}
    method_def::Set{String}
    qualified_method_def::Set{String}
    imported::Set{String}
    # the identifiers in the statements whose occurrences could not be computed
    unresolved::Set{String}
    DefUsedNames() = new(
        Set{String}(), Set{String}(), Set{String}(), Set{String}(), Set{String}(),
        Set{String}())
end
struct ImportInfo
    uri::URI
    name_range::Range
    delete_range::Union{Nothing,Range}
    import_kind::Symbol
end
# Undef-global candidate emitted by the per-file phase (with fresh `ctx3`),
# consumed by the cross-file phase (which only does a cheap def-name lookup).
# Everything needed for the final `Diagnostic` is pre-computed so the cache
# carries no reference to lowering contexts. The candidate is dropped when the
# analysis unit defines `name` in `bmod`, or `owner`, the binding that
# `bmod.name` is imported from.
struct UndefGlobalCandidate
    code::String
    bmod::Module
    name::String
    owner::GlobalRef
    range::Range
    message::String
    data::Union{Nothing,DeleteRangeData}
end
struct UnusedGlobalCandidate
    mod::Module
    name::String
    range::Range
end
struct PerFileDiagnosticsResult
    diagnostics::Vector{Diagnostic}
    undef_global_candidates::Vector{UndefGlobalCandidate}
    unused_global_candidates::Vector{UnusedGlobalCandidate}
    def_used_names::Dict{Module,DefUsedNames}
    explicit_imports::Dict{Module,Dict{String,Vector{ImportInfo}}}
end
# An older diagnostic snapshot can write after an edit invalidates the cache; document
# versions can also be reused after reopen, so match the exact text snapshot.
struct PerFileDiagnosticsCacheEntry
    file_identity::String
    result::PerFileDiagnosticsResult
end
const PerFileDiagnosticsCacheData = Base.PersistentDict{URI,PerFileDiagnosticsCacheEntry}
const PerFileDiagnosticsCache = LWContainer{PerFileDiagnosticsCacheData, LWStats}
const LoweringUndefGlobalsData = Base.PersistentDict{URI,Set{String}}
const LoweringUndefGlobals = LWContainer{LoweringUndefGlobalsData, LWStats}
# Deprecations of global names, per world; see `find_deprecated_global!` and
# `find_deprecated_function!`
struct DeprecatedBindingWorldCache
    bindings::Dict{Tuple{Module,Symbol},Union{Nothing,Core.Binding}}
    functions::Dict{Tuple{Module,Symbol},Union{Nothing,String}}
    DeprecatedBindingWorldCache() = new(
        Dict{Tuple{Module,Symbol},Union{Nothing,Core.Binding}}(),
        Dict{Tuple{Module,Symbol},Union{Nothing,String}}())
end
struct DeprecatedBindingCache
    lock::ReentrantLock
    worlds::Dict{UInt,DeprecatedBindingWorldCache}
    DeprecatedBindingCache() = new(ReentrantLock(), Dict{UInt,DeprecatedBindingWorldCache}())
end
const ConfigManager = LWContainer{ConfigManagerData, LWStats}
const UnsyncedFileCacheData = Base.PersistentDict{URI,FileInfo}
const UnsyncedFileCache = LWContainer{UnsyncedFileCacheData, LWStats}

struct TextDocumentContentEntry
    text::String
    opened::Bool
end
const TextDocumentContentCacheData = Base.PersistentDict{URI,TextDocumentContentEntry}
const TextDocumentContentCache = LWContainer{TextDocumentContentCacheData, LWStats}

const CurrentlyHandled = Dict{MessageId, CancelFlag}
const HandledHistory = FixedSizeQueue{MessageId}

struct HandledToken
    id::MessageId
end

"""
    WorkspaceLiveDiagnostics

`JETLS/live` diagnostics last pushed for a workspace file, keyed by
`compute_live_diagnostics_fingerprint` so a rescan can skip files whose inputs did not
change, and can skip the publish when a recomputation reproduces the same diagnostics.
`version` is the document version the diagnostics were computed from when the file is
open, `nothing` for unopened files. `diagnostics` are raw: `notify_diagnostics!` applies
the diagnostic configuration when publishing.
"""
struct WorkspaceLiveDiagnostics
    fingerprint::String
    version::Union{Nothing,Int}
    diagnostics::Vector{Diagnostic}
end
const WorkspaceLiveDiagnosticsData = Base.PersistentDict{URI,WorkspaceLiveDiagnostics}
const WorkspaceLiveDiagnosticsCache = LWContainer{WorkspaceLiveDiagnosticsData, LWStats}

"""
    WorkspaceDiagnosticsWorker

Background worker that pushes `JETLS/live` diagnostics via
`textDocument/publishDiagnostics`. `schedule_workspace_diagnostics!` sets `wakeup`
whenever those diagnostics may have changed and cancels `cancel_flag`, which is created
anew for each scan, so that a scan started on stale inputs is cut short and redone,
keeping only the results the change did not make stale.
`shutdown_flag` is only cancelled to stop the worker.
"""
mutable struct WorkspaceDiagnosticsWorker
    const wakeup::Base.Event
    const shutdown_flag::CancelFlag
    @atomic cancel_flag::CancelFlag
    const published::WorkspaceLiveDiagnosticsCache
    const worker_task::Base.RefValue{Task}
    WorkspaceDiagnosticsWorker() = new(
        Base.Event(#=autoreset=#true), CancelFlag(false), CancelFlag(false),
        WorkspaceLiveDiagnosticsCache(), Ref{Task}())
end

mutable struct ServerState
    const file_cache::FileCache # syntactic analysis cache (synced with `textDocument/didChange`)
    const saved_file_cache::SavedFileCache # syntactic analysis cache (synced with `textDocument/didSave` and `workspace/didChangeWatchedFiles`)
    # Prevent requests for documents rejected by `didOpen` from waiting for a `FileInfo`.
    const rejected_text_documents::RejectedTextDocuments
    const config_document_cache::ConfigDocumentCache
    const notebook_cache::NotebookCache # notebook document cache (synced with `notebookDocument/did*`), mapping notebook URIs to their notebook info
    const cell_to_notebook::CellToNotebookMap # maps cell URIs to their notebook URI
    # Cache for files not synced via document-synchronization (unsynced files).
    # Populated on-demand by `get_unsynced_file_info!`, invalidated by `workspace/didChangeWatchedFiles`.
    const unsynced_file_cache::UnsyncedFileCache
    # Per-file caches keyed on the canonical (notebook-aware) URI of a logical file.
    # All three are dropped together via `invalidate_per_file_caches!` on content change
    # (didChange/didOpen, notebook cell edits, watched-file events).
    # `binding_occurrences_cache` and `per_file_diagnostics_cache` are additionally
    # invalidated by `update_analysis_cache!` when full-analysis changes module context,
    # since both embed `binfo.mod`. `per_file_diagnostics_cache` is also cleared wholesale
    # on diagnostic-affecting config changes via `clear_per_file_diagnostics_cache!`.
    const document_symbol_cache::DocumentSymbolCache
    const binding_occurrences_cache::BindingOccurrencesCache
    const per_file_diagnostics_cache::PerFileDiagnosticsCache
    # The `lowering/undef-global-var` messages of each file as of its last full analysis,
    # which hide the `inference/undef-global-var` diagnostics with the same messages.
    const lowering_undef_globals::LoweringUndefGlobals
    # Cleared by `update_analysis_cache!`, since the entries hold the analyzed modules.
    const deprecated_binding_cache::DeprecatedBindingCache
    const text_document_content_cache::TextDocumentContentCache
    const analysis_manager::AnalysisManager
    const extra_diagnostics::ExtraDiagnostics
    const currently_handled::CurrentlyHandled
    const handled_history::HandledHistory
    const workspace_diagnostics_worker::WorkspaceDiagnosticsWorker
    const currently_requested::CurrentlyRequested
    const currently_registered::CurrentlyRegistered
    const config_manager::ConfigManager
    const completion_resolver_info::CompletionResolverInfo
    # When true, skip workspace-boundary guards intended for the LSP flow.
    # Files in CLI mode are explicitly named on the command line, so the
    # `state.root_path`-based "is this file inside the workspace?" check in
    # `find_analysis_env_path` would wrongly classify them as `OutOfScope`.
    const cli_mode::Bool

    # Lifecycle fields (set after initialization request)
    encoding::PositionEncodingKind.Ty
    init_options::InitOptions
    workspaceFolders::Vector{URI}
    root_path::String
    root_env_path::String
    init_params::InitializeParams
    function ServerState(; cli_mode::Bool=false)
        return new(
            #=file_cache=# FileCache(),
            #=saved_file_cache=# SavedFileCache(),
            #=rejected_text_documents=# RejectedTextDocuments(),
            #=config_document_cache=# ConfigDocumentCache(),
            #=notebook_cache=# NotebookCache(),
            #=cell_to_notebook=# CellToNotebookMap(),
            #=unsynced_file_cache=# UnsyncedFileCache(),
            #=document_symbol_cache=# DocumentSymbolCache(),
            #=binding_occurrences_cache=# BindingOccurrencesCache(),
            #=per_file_diagnostics_cache=# PerFileDiagnosticsCache(),
            #=lowering_undef_globals=# LoweringUndefGlobals(),
            #=deprecated_binding_cache=# DeprecatedBindingCache(),
            #=text_document_content_cache=# TextDocumentContentCache(),
            #=analysis_manager=# AnalysisManager(),
            #=extra_diagnostics=# ExtraDiagnostics(),
            #=currently_handled=# CurrentlyHandled(),
            #=handled_history=# HandledHistory(128),
            #=workspace_diagnostics_worker=# WorkspaceDiagnosticsWorker(),
            #=currently_requested=# CurrentlyRequested(),
            #=currently_registered=# CurrentlyRegistered(),
            #=config_manager=# ConfigManager(),
            #=completion_resolver_info=# CompletionResolverInfo(nothing),
            cli_mode,
            #=encoding=# PositionEncodingKind.UTF16, # initialize with UTF16 (for tests)
            #=init_options=# DEFAULT_INIT_OPTIONS, # initialize with defaults
        )
    end
end

struct ServerMessageRecorder
    received_queue::Channel{Any}
    sent_queue::Channel{Any}
    ServerMessageRecorder() = new(Channel{Any}(Inf), Channel{Any}(Inf))
    ServerMessageRecorder(received_queue::Channel{Any}, sent_queue::Channel{Any}) = new(received_queue, sent_queue)
end
function (callback::ServerMessageRecorder)(s::Symbol, @nospecialize(msg))
    if s === :received
        put!(callback.received_queue, msg)
    elseif s === :sent
        put!(callback.sent_queue, msg)
    end
end

struct Server
    endpoint::Endpoint
    state::ServerState
    message_queue::Channel{Any}
    callback::Union{Nothing,ServerMessageRecorder}
    function Server(
            endpoint::Endpoint;
            cli_mode::Bool = false,
            callback::Union{Nothing,ServerMessageRecorder} = nothing
        )
        return new(
            endpoint,
            ServerState(; cli_mode),
            Channel{Any}(Inf),
            callback)
    end
end
Server(; kwargs...) = Server(Endpoint(IOBuffer(), IOBuffer()); kwargs...) # used by tests
