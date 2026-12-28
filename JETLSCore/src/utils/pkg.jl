function find_loaded_module(module_name::String)
    names = split(module_name, '.'; keepempty=true)
    any(isempty, names) && return nothing

    topname = first(names)
    topmod = nothing
    for (pkgid, mod) in Base.loaded_modules
        if pkgid.name == topname
            topmod = mod
            break
        end
    end
    topmod === nothing && return nothing
    for i = 2:length(names)
        name = Symbol(names[i])
        isdefinedglobal(topmod, name) || return nothing
        submod = getglobal(topmod, name)
        submod isa Module || return nothing
        topmod = submod
    end
    return topmod
end

function find_analysis_override_module(module_name::String)
    module_name == "JETLSTestModule" && return JETLSTestModule
    return find_loaded_module(module_name)
end

const JULIA_DIR = let
    p1 = normpath(Sys.BINDIR, "..", "..")
    p2 = normpath(Sys.BINDIR, Base.DATAROOTDIR, "julia")
    ispath(normpath(p1, "base")) ? p1 : p2
end

function find_analysis_override(state::ServerState, uri::URI)
    uri.scheme == "file" || return nothing
    analysis_overrides = @something state.init_options.analysis_overrides return nothing
    filepath = uri2filepath(uri)::String
    root_path = isdefined(state, :root_path) ? state.root_path : nothing
    path_for_glob = glob_candidate_path(filepath, root_path)
    for override in analysis_overrides
        occursin(override.path, path_for_glob) && return override
    end
    return nothing
end

function find_analysis_env_path(state::ServerState, uri::URI)
    if uri.scheme == "file"
        filepath = uri2filepath(uri)::String
        override = find_analysis_override(state, uri)
        if override !== nothing
            module_name = override.module_name
            if !override.full_analysis
                exclusion = AnalysisExclusion(uri, override.path.pattern)
                if module_name === nothing || module_name == ""
                    @static JETLS_DEV_MODE && @info "Analysis for this file is disabled" path=filepath
                    return OutOfScope(FallbackAnalysisContext, exclusion)
                end
                mod = @something find_analysis_override_module(module_name) begin
                    @warn "Analysis module override specified but module not found" module_name path=filepath
                    return OutOfScope(nothing, exclusion)
                end
                @static if JETLS_DEV_MODE
                    path = filepath
                    @info "Analysis module overridden" module_name=>nameof(mod) path _id=path maxlog=1
                end
                return OutOfScope(mod, exclusion)
            elseif module_name === nothing || module_name == ""
                env_path = @something find_env_path(filepath) begin
                    @warn "Analysis for this file is disabled, since Project.toml was not found" path=filepath
                    return OutOfScope()
                end
                pkg_name = @something find_pkg_name(env_path) begin
                    @warn "Full analysis is not supported for non-package code" path=filepath
                    return OutOfScope()
                end
                pkg_uuid = @something find_pkg_uuid(env_path) begin
                    @warn "Full analysis is not supported for non-package code" path=filepath
                    return OutOfScope()
                end
                return UserModule(env_path, pkg_name, pkg_uuid)
            else
                mod = @something find_analysis_override_module(module_name) begin
                    @warn "Analysis module override specified but module not found" module_name path=filepath
                    return OutOfScope()
                end
                @static if JETLS_DEV_MODE
                    path = filepath
                    @info "Full analysis module overridden" module_name=>nameof(mod) path _id=path maxlog=1
                end
                return KnownModule(mod, find_env_path(filepath))
            end
        end
        # HACK: we should support Base files properly
        if issubdir(filepath, joinpath(JULIA_DIR, "base"))
            return OutOfScope(Base)
        elseif issubdir(filepath, joinpath(JULIA_DIR, "Compiler", "src"))
            return OutOfScope(CC)
        end
        # Files in CLI mode are explicitly passed on the command line, so they may discover
        # their own environments regardless of `state.root_path`. In the LSP flow, require an
        # explicit workspace root before discovering an environment; rootless documents are
        # analyzed as standalone scripts instead.
        if !state.cli_mode
            isdefined(state, :root_path) || return nothing
            if !issubdir(dirname(filepath), state.root_path)
                return OutOfScope()
            end
        end
        return find_env_path(filepath)
    elseif isunsaveduri(uri)
        # try to analyze untitled editors using the root environment
        return isdefined(state, :root_env_path) ? state.root_env_path : nothing
    end
    error(lazy"Unsupported URI: $uri")
end

function find_uri_env_path(state::ServerState, uri::URI)
    if uri.scheme == "file"
        filepath = uri2filepath(uri)::String
        return find_env_path(filepath)
    elseif isunsaveduri(uri)
        # try to analyze untitled editors using the root environment
        return isdefined(state, :root_env_path) ? state.root_env_path : nothing
    end
    error(lazy"Unsupported URI: $uri")
end

find_pkg_name(env_path::AbstractString) =
    find_pkg_name(@something parse_project_toml(env_path) return nothing)

function find_pkg_name(project_toml_dict::Dict{String})
    pkg_name = get(project_toml_dict, "name", nothing)
    return pkg_name isa String ? pkg_name : nothing
end

find_pkg_uuid(env_path::AbstractString) =
    find_pkg_uuid(@something parse_project_toml(env_path) return nothing)

function find_pkg_uuid(project_toml_dict::Dict{String})
    pkg_uuid = get(project_toml_dict, "uuid", nothing)
    return pkg_uuid isa String ? pkg_uuid : nothing
end

"""
    find_env_package(env_path::String, project_toml_dict::Dict{String})
        -> Union{Nothing,@NamedTuple{pkgid::Base.PkgId,pkgfile::String}}

Identify the package defined by the project file at `env_path` and its entry file, as
`Base` does when loading the active project itself. Neither requires the environment to be
instantiated. Returns `nothing` when the project does not define a package or the entry
file does not exist.
"""
function find_env_package(env_path::String, project_toml_dict::Dict{String})
    pkgname = @something find_pkg_name(project_toml_dict) return nothing
    pkguuid = find_pkg_uuid(project_toml_dict)
    uuid = pkguuid === nothing ? Base.dummy_uuid(env_path) :
        @something tryparse(Base.UUID, pkguuid) return nothing
    entryfile = get(project_toml_dict, "path", nothing)
    if !(entryfile isa String)
        entryfile = get(project_toml_dict, "entryfile", nothing)
    end
    if !(entryfile isa String)
        entryfile = joinpath("src", pkgname * ".jl")
    end
    pkgfile = normpath(joinpath(dirname(env_path), entryfile))
    safe_isfile(pkgfile) || return nothing
    return (; pkgid = Base.PkgId(uuid, pkgname), pkgfile)
end

function parse_project_toml(env_path::AbstractString)
    try
        return TOML.parsefile(env_path)
    catch err
        err isa TOML.ParserError || rethrow(err)
        return nothing
    end
end

const PKG_ACTIVATION_LOCK = ReentrantLock()

const PKG_PKGID = Base.PkgId(Base.UUID("44cfe95a-1eb2-52ea-b672-e2afdf69b78f"), "Pkg")

"""
    with_pkg(func)

Call `func(Pkg::Module)`, loading Pkg first if it isn't loaded yet. Loading Pkg takes about a
quarter of a second, so JETLS loads it only when it inspects or instantiates an environment.
"""
function with_pkg(func)
    # Deactivate the environment being analyzed, which may have a development version of Pkg
    Pkg = activate_do(() -> Base.require(PKG_PKGID), nothing)
    return @invokelatest func(Pkg)
end

function clear_pkg_registry_cache!()
    Base.root_module_exists(PKG_PKGID) || return nothing
    # HACK This is a terrible hack to reduce Pkg.jl's memory footprint.
    # This behavior should really be implemented as an environment variable that
    # Pkg.jl understands, or perhaps this cache itself should be optimized.
    @lock PKG_ACTIVATION_LOCK with_pkg(Pkg::Module -> empty!(Pkg.Registry.REGISTRY_CACHE))
    return nothing
end

"""
    activate_do(func, env_path::Union{Nothing,String})

Temporarily activate the environment at `env_path`, or none if it is `nothing`, execute
`func`, and restore the previous environment. Uses a global lock to prevent concurrent
environment switching.
"""
activate_do(func, env_path::Union{Nothing,String}) = @lock PKG_ACTIVATION_LOCK begin
    old = Base.ACTIVE_PROJECT[]
    Base.ACTIVE_PROJECT[] = env_path
    try
        func()
    finally
        Base.ACTIVE_PROJECT[] = old
    end
end

# Loading Pkg and inspecting an environment with it takes a new process 0.3 seconds or more.
# JETLS therefore records the environments that Pkg found ready for analysis, along with what
# that depends on, and doesn't ask Pkg again until some of it changes.

# `Pkg.gc` removes this directory, since `scratch_usage.toml` doesn't list it. That keeps the
# records of deleted environments from piling up.
function environment_record_path(env_path::String, depot::String)
    uuid = string(Base.PkgId(@__MODULE__).uuid)
    version = "v$(VERSION.major).$(VERSION.minor)"
    filename = string(Base._crc32c(env_path); base=16, pad=8) * ".toml"
    return joinpath(depot, "scratchspaces", uuid, "ready-environments", version, filename)
end

const ENVIRONMENT_RECORD_FORMAT = 1

function environment_record_key(env_path::String)
    workspace = something(Base.base_project(env_path), "")
    depots = join(DEPOT_PATH, '\n')
    return """
        $ENVIRONMENT_RECORD_FORMAT
        $VERSION $(Base.GIT_VERSION_INFO.commit) $(Sys.MACHINE)
        $env_path
        $(realpath(env_path))
        $workspace
        $depots"""
end

function file_content_id(path::String)
    isfile(path) || return "missing"
    content = read(path)
    return string(length(content), "-", string(Base._crc32c(content); base=16, pad=8))
end

"""
    is_recorded_ready(env_path::String, depot::String=first(DEPOT_PATH)) -> Bool

Return whether [`record_ready_environment`](@ref) has recorded the environment at `env_path`
and nothing that the record depends on has changed since. This doesn't load Pkg.
"""
function is_recorded_ready(env_path::String, depot::String=first(DEPOT_PATH))
    try
        record_path = environment_record_path(env_path, depot)
        isfile(record_path) || return false
        record = TOML.parsefile(record_path)
        return record["key"] == environment_record_key(env_path) &&
            record["manifest"] == Base.project_file_manifest_path(env_path) &&
            all(isdir, record["directories"]::Vector{String}) &&
            all(((path, id),) -> file_content_id(path) == id, record["files"]::Dict{String,Any})
    catch e
        @static JETLS_DEV_MODE && @warn "Failed to read environment record" env_path exception=e
        return false
    end
end

function write_environment_record(
        env_path::String, manifest_path::String, directories::Vector{String},
        files::Dict{String,String}, depot::String
    )
    record_path = environment_record_path(env_path, depot)
    mkpath(dirname(record_path))
    mktemp(dirname(record_path)) do temp_path::String, io::IOStream
        TOML.print(io, Dict{String,Any}(
            "key" => environment_record_key(env_path),
            "manifest" => manifest_path,
            "directories" => directories,
            "files" => files))
        close(io)
        Base.rename(temp_path, record_path)
    end
    return nothing
end

"""
    record_ready_environment(
        Pkg::Module, env, env_path::String, inspection_start::Float64,
        depot::String=first(DEPOT_PATH))

Record for [`is_recorded_ready`](@ref) that Pkg found `env`, the `EnvCache` of `env_path`
created at `inspection_start` or later, ready for analysis. This is only an optimization, so
an environment that can't be recorded, e.g. since the depot is read-only, is left out.
"""
function record_ready_environment(
        Pkg::Module, env, env_path::String, inspection_start::Float64,
        depot::String=first(DEPOT_PATH)
    )
    try
        # The record is checked without Pkg, which may take another file as the manifest
        manifest_path = @something Base.project_file_manifest_path(env_path) return nothing

        project_dir = dirname(env.project_file)
        directories = String[project_dir]
        # Unlike installed packages, these may change without the manifest changing
        developed = Set{String}((project_dir,))
        union!(developed, map(dirname, collect(keys(env.workspace))))
        for entry in values(env.manifest)
            entry.path === nothing || push!(developed, Pkg.Operations.source_path(env.manifest_file, entry))
        end
        # `[sources]` may override the paths in the manifest
        for pkg in Pkg.Operations.load_all_deps_loadable(env)
            source = Pkg.Operations.source_path(env.manifest_file, pkg)
            push!(directories, source)
            pkg.path === nothing || push!(developed, source)
        end

        # What a selector picks may depend on anything, such as the hardware
        selector = joinpath(".pkg", "select_artifacts.jl")
        any(dir -> isfile(joinpath(dir, selector)), directories) && return nothing
        for source in copy(directories), (_, artifacts) in Pkg.Operations.collect_artifacts(source)
            for meta in values(artifacts)
                push!(directories, Pkg.Artifacts.artifact_path(Base.SHA1(meta["git-tree-sha1"])))
            end
        end

        paths = Set{String}((env_path, manifest_path))
        union!(paths, Pkg.Artifacts.artifacts_dirs("Overrides.toml"))
        for dir in developed, name in (Base.project_names..., Pkg.Artifacts.artifact_names..., selector)
            push!(paths, joinpath(dir, name))
        end
        files = Dict{String,String}(path => file_content_id(path) for path in paths)

        # Leave out an environment that has changed since Pkg looked at it
        if (samefile(manifest_path, env.manifest_file) && all(isdir, directories) &&
            all(path -> mtime(path) < inspection_start, paths))
            write_environment_record(env_path, manifest_path, directories, files, depot)
        end
    catch e
        @static JETLS_DEV_MODE && @warn "Failed to record environment" env_path exception=e
    end
    return nothing
end

"""
    activate_with_early_release(func, env_path::String)

Temporarily activate the environment at `env_path` and execute `func(activation_done)`.
Unlike [`activate_do`](@ref), this allows early release of `PKG_ACTIVATION_LOCK` before `func`
completes: the caller can `notify(activation_done)` to signal that the activated environment
is no longer needed, allowing the environment to be restored and the lock released while
`func` continues executing. `func` is allowed to return without notifying, in which case
the event is automatically notified in the `finally` block.
"""
function activate_with_early_release(func, env_path::String)
    activation_done = Base.Event()
    t = activate_do(env_path) do
        local t = Threads.@spawn try
            func(activation_done)
        finally
            notify(activation_done)
        end
        wait(activation_done)
        return t
    end
    return fetch(t)
end

function find_package_directory(path::String, env_path::String)
    env_dir = dirname(env_path)
    src_dir = joinpath(env_dir, "src")
    test_dir = joinpath(env_dir, "test")
    ext_dir = joinpath(env_dir, "ext")
    dir = dirname(path)
    while dir != env_dir
        dir == src_dir && return :src, src_dir
        dir == test_dir && return :test, test_dir
        dir == ext_dir && return :ext, ext_dir
        dir = dirname(dir)
    end
    return :script, path
end
