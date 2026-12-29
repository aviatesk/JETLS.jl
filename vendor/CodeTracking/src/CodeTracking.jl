"""
CodeTracking can be thought of as an extension of InteractiveUtils, and pairs well with Revise.jl.

- `code_string`, `@code_string`: fetch the source code (as a string) for a method definition
- `code_expr`, `@code_expr`: fetch the expression for a method definition
- `definition`: a lower-level variant of the above
- `pkgfiles`: return information about the source files that define a package
- `whereis`: Return location information about methods (with Revise, it updates as you edit files)
- `signatures_at`: return the signatures (and the corresponding method table) of all methods whose definition spans the specified location
"""
module CodeTracking

using Base: PkgId
using Core: LineInfoNode, MethodTable
using Base.Meta: isexpr
using UUIDs
using InteractiveUtils

export code_expr, @code_expr, code_string, @code_string, whereis, definition, pkgfiles, signatures_at

# More recent Julia versions assign the line number to the line with the function declaration,
# not the first non-comment line of the body.
const line_is_decl = VERSION >= v"1.5.0-DEV.567"

include("pkgfiles.jl")
include("utils.jl")

### Global storage

# These values get populated by Revise

# `method_info[MethodInfoKey(mt, sig)]` is either:
#   - `missing`, to indicate that the method cannot be located
#   - a list of `(lnn,ex)` pairs. In almost all cases there will be just one of these,
#     but "mistakes" in moving methods from one file to another can result in more than
#     one definition. The last pair in the list is the currently-active definition.

struct MethodInfoKey
    mt::Union{Nothing, MethodTable}
    sig::Type
    MethodInfoKey(mt::Union{Nothing, MethodTable}, @nospecialize(sig::Type)) = new(mt, sig)
end

# Signatures that are equal as types belong to the same method, even if they are not `===`
# (e.g., if they differ in the names of their type variables).
# Here and in `hash`, `invoke` prevents invalidation by packages that define methods of `==`
# or `hash` for specific types, e.g. `hash(::Type{X}, ::UInt)`.
Base.:(==)(a::MethodInfoKey, b::MethodInfoKey) = a.mt === b.mt && invoke(==, Tuple{Type,Type}, a.sig, b.sig)

# `hash(key.sig)` alone would make lookup slow: it has the same value for thousands of the
# signatures in a typical session (e.g., many of those with a `Union` argument).
function Base.hash(key::MethodInfoKey, h::UInt)
    h = invoke(hash, Tuple{Type,UInt}, key.sig, hash(:MethodInfoKey, h))
    tt = Base.unwrap_unionall(key.sig)
    tt isa DataType || return h
    params = tt.parameters
    isempty(params) && return h
    return hash(callee_id(params[1]), hash(length(params), h))
end

# `T` for `Type{T}`
@static if isdefined(Base, :type_parameter)
    type_parameter(@nospecialize(T)) = Base.type_parameter(T)
else
    type_parameter(@nospecialize(T)) = T.parameters[1]
end

# An identifier for the type of the called object, for use in hashing: the same for types that
# are equal, and different for most that are not. For constructors it identifies the
# constructed type.
function callee_id(@nospecialize(T))
    T = Base.unwrap_unionall(T)
    if Base.isType(T)   # `T` is a `DataType` only on Julia < 1.14
        T = Base.unwrap_unionall(type_parameter(T))
    end
    T isa DataType || return UInt(0)
    return objectid(T.name)
end

function Base.iterate(mt_sig::MethodInfoKey, s::Union{Int,Nothing}=nothing)
    if s === nothing
        return mt_sig.mt, 1
    elseif s == 1
        return mt_sig.sig, 2
    else
        return nothing
    end
end

const method_info = Dict{MethodInfoKey,Union{Missing,Vector{Tuple{LineNumberNode,Expr}}}}()

const _pkgfiles = Dict{PkgId,PkgFiles}()

# Callback for method-lookup. `lookupfunc = method_lookup_callback[]` must have the form
#     ret = lookupfunc(method)
# where `ret` is either `nothing` or `(lnn, def)`. `lnn` is a LineNumberNode (or any valid
# input to `CodeTracking.fileline`) and `def` is the expression defining the method.
const method_lookup_callback = Ref{Any}(nothing)

# Callback for `signatures_at` (lookup by file/lineno). `lookupfunc = expressions_callback[]`
# must have the form
#    mod, exs_infos = lookupfunc(id, relpath)
# where
#    id is the PkgId of the corresponding package
#    relpath is the path of the file from the basedir of `id`
#    mod is the "active" module at that point in the source
#    exs_infos is a `ex => mt_sigs` dictionary, where `ex` is the source expression and `mt_sigs`
#        a list of `method_table => signature` pairs defined by that expression.
const expressions_callback = Ref{Any}(nothing)

const juliabase = joinpath("julia", "base")
const juliastdlib = joinpath("julia", "stdlib", "v$(VERSION.major).$(VERSION.minor)")

method_table(method::Method) = isdefined(method, :external_mt) ? method.external_mt::MethodTable : nothing
MethodInfoKey(method::Method) = MethodInfoKey(method_table(method), method.sig)

### Public API

"""
    filepath, line = whereis(method::Method)

Return the file and line of the definition of `method`.
"""
function whereis(method::Method)
    file, line = String(method.file), method.line
    startswith(file, "REPL[") && return file, line
    lin = get(method_info, MethodInfoKey(method), nothing)
    if lin === nothing
        f = method_lookup_callback[]
        if f !== nothing
            try
                Base.invokelatest(f, method)
                lin = get(method_info, MethodInfoKey(method), nothing)
            catch
            end
        end
    end
    if lin === nothing || ismissing(lin)
    else
        file, line = fileline(lin[end][1])
    end
    file = maybe_fix_path(file)
    return file, line
end

"""
    loc = whereis(sf::StackFrame)

Return location information for a single frame of a stack trace.
If `sf` corresponds to a frame that was inlined, `loc` will be `nothing`.
Otherwise `loc` will be `(filepath, line)`.
"""
function whereis(sf::StackTraces.StackFrame)
    sf.linfo === nothing && return nothing
    return whereis(sf, getmethod(sf.linfo))
end

"""
    filepath, line = whereis(lineinfo, method::Method)

Return the file and line number associated with a specific statement in `method`.
`lineinfo.line` should contain the line number of the statement at the time `method`
was compiled. The current location is returned.
"""
whereis(lineinfo, method::Method) = whereis((lineinfo.file, lineinfo.line), method)
function whereis((curfile, curline)::NTuple{2, Any}, method::Method)
    file, line1 = whereis(method)
    # We could be in an expanded macro. Apply the correction only if the filename checks out.
    # (We're not super-fastidious here because of symlinks and other path ambiguities)
    samefile = basename(file) == basename(String(curfile))
    if !samefile
        return maybe_fix_path(String(curfile)), curline
    end
    return file, curline - method.line + line1
end
function whereis(lineinfo::Core.LineInfoNode, method::Method)
    # With LineInfoNode we have certainty about whether we're in a macro expansion, but
    # we're still not guaranteed that the lineinfo points into the method otherwise
    # (e.g. from generated or programmatically defined methods)
    meth = lineinfo.method
    if isa(meth, WeakRef)
        meth = meth.value
    end
    if meth === Symbol("macro expansion")
        return maybe_fix_path(String(lineinfo.file)), lineinfo.line
    end
    return whereis((lineinfo.file, lineinfo.line), method)
end

"""
    mt_sigs = signatures_at(filename, line)

Return the `method_table => signature` pairs of all methods whose definition spans the specified location.

Returns `nothing` if there are no methods at that location.
"""
function signatures_at(filename::AbstractString, line::Integer)
    if !startswith(filename, "REPL[")
        filename = abspath(filename)
    end
    if occursin(juliabase, filename)
        rpath = postpath(filename, juliabase)
        id = PkgId(Base)
        return signatures_at(id, rpath, line)
    elseif occursin(juliastdlib, filename)
        rpath = postpath(filename, juliastdlib)
        spath = splitpath(rpath)
        libname = spath[1]
        project = Base.active_project()
        id = getpkgid(project, libname)
        return signatures_at(id, joinpath(spath[2:end]...), line)
    end
    if startswith(filename, "REPL[")
        id = PkgId("@REPL")
        return signatures_at(id, filename, line)
    end
    for (id, pkgfls) in _pkgfiles
        if startswith(filename, basedir(pkgfls)) || id.name == "Main"
            bdir = basedir(pkgfls)
            rpath = isempty(bdir) ? filename : relpath(filename, bdir)
            if rpath ∈ pkgfls.files
                return signatures_at(id, rpath, line)
            end
        end
    end
    throw(ArgumentError("$filename not found in internal data, perhaps the package is not loaded (or not loaded with `includet`)"))
end

"""
    mt_sigs = signatures_at(mod::Module, relativepath, line)

For a package that defines module `mod`, return the `method_table => signature` pairs of
all methods whose definition spans the specified location. `relativepath` indicates the
path of the file relative to the packages top-level directory, e.g., `"src/utils.jl"`.
`line` must correspond to a line in the method body (not the signature or final `end`).

Returns `nothing` if there are no methods at that location.
"""
function signatures_at(mod::Module, relpath::AbstractString, line::Integer)
    id = PkgId(mod)
    return signatures_at(id, relpath, line)
end

function signatures_at(id::PkgId, relpath::AbstractString, line::Integer)
    expressions = expressions_callback[]
    expressions === nothing && error("cannot look up methods by line number, try `using Revise` before loading other packages")
    try
        for (_, exs_infos) in Base.invokelatest(expressions, id, relpath)
            for (ex, mt_sigs) in exs_infos
                lr = linerange(ex)
                lr === nothing && continue
                line ∈ lr && return mt_sigs
            end
        end
    catch
    end
    return nothing
end

"""
    src, line1 = definition(String, method::Method)

Return a string with the code that defines `method`. Also return the first line of the
definition, including the signature (which may not be the same line number returned
by `whereis`). If the method can't be located (line number 0), then `definition`
instead returns `nothing.`

If `method` belongs to an anonymous function that does not start on a line of its own, then
`src` is the definition of the function that contains it.

Note this may not be terribly useful for methods that are defined inside `@eval` statements;
see [`definition(Expr, method::Method)`](@ref) instead.

See also [`code_string`](@ref).
"""
function definition(::Type{String}, method::Method)
    methodname = method.name
    if methodname == :kwcall # Julia 1.9+
        # it seems better to have nkw, but see https://github.com/JuliaLang/julia/issues/48786
        # The first `::typeof(f)` seems possibly unsafe because some kwargs could themselves function-typed
        # Nevertheless this is our best hope.
        p = Base.unwrap_unionall(method.sig).parameters
        for i = 2:length(p)
            T = p[i]
            isa(T, Core.TypeofVararg) && break # it's not our target, and there are no more arguments after this
            if T <: Function
                mstring = string(nameof(T))
                if startswith(mstring, '#')
                    methodname = Symbol(mstring[2:end])
                    break
                end
            end
        end
        methodname == :kwcall && error("could not identify method name in `Core.kwcall` (signature: $(method.sig))")
    end
    file, line = whereis(method)
    line == 0 && return nothing
    src = src_from_file_or_REPL(file)   # whole file contents
    src === nothing && return nothing
    src = replace(src, "\r"=>"")
    # Step forward to the definition of this method, keeping track of positions of newlines
    # Issue: in-code `'\n'`. To fix, presumably we'd have to parse the entire file.
    eol = isequal('\n')
    linestarts = Int[]
    istart = 1
    for _ = 1:line-1
        push!(linestarts, istart)
        istart = findnext(eol, src, istart)
        istart === nothing && return nothing   # unexpected EOF
        istart += 1
    end
    push!(linestarts, istart)
    hasgensym = is_gensym(method.name)   # true for closures and keyword-body methods
    # The function declaration may be on an earlier line than `line`, so allow some slop
    for startline in line:-1:max(1, line - 20)
        istart = linestarts[startline]
        ex, iend = Meta.parse(src, istart; raise=false)
        if isexpr(ex, :call) && length(ex.args) > 1 && first(ex.args) == :eval && isexpr(last(ex.args), :quote) && length(last(ex.args).args) > 0
            actual_ex = first(last(ex.args).args)
            if is_func_expr(actual_ex, method)
                return clean_source(string(actual_ex)), startline
            end
        end
        # A closure may be written inside another function's definition (issue #162)
        if is_func_expr(ex, method) ||
                (hasgensym && is_func_expr(get_func_expr(ex)) && contains_closure(ex, method))
            def = clean_source(src[istart:prevind(src, iend)])
            # A definition that ends before `line` is for some other closure with similar arguments
            hasgensym && startline + count(==('\n'), rstrip(def)) < line && continue
            return def, startline
        end
    end
    return nothing
end

function clean_source(src)
    src = strip(src, '\n')
    if endswith(src, ';')
        src = src[1:prevind(src, end)]
    end
    return src
end

"""
    ex = definition(Expr, method::Method)
    ex = definition(method::Method)

Return an expression that defines `method`. If the definition can't be found,
returns `nothing`.

See also [`code_expr`](@ref).
"""
function definition(::Type{Expr}, method::Method)
    file = String(method.file)
    def = startswith(file, "REPL[") ? nothing : get(method_info, MethodInfoKey(method), nothing)
    if def === nothing
        f = method_lookup_callback[]
        if f !== nothing
            try
                Base.invokelatest(f, method)
                def = get(method_info, MethodInfoKey(method), nothing)
            catch
            end
        end
    end
    return def === nothing || ismissing(def) ? nothing : copy(def[end][2])
end

definition(method::Method) = definition(Expr, method)

"""
    code_expr(f, types)

Returns the expression for the method definition for `f` with the specified types.

May return `nothing` if Revise isn't loaded. In such cases, calling
`Meta.parse(code_string(f, types))` can sometimes be an alternative.
"""
code_expr(f, t) = definition(Expr, which(f, t))
macro code_expr(ex0...)
    InteractiveUtils.gen_call_with_extracted_types_and_kwargs(__module__, :code_expr, ex0)
end

"""
    code_string(f, types)

Returns the code-string for the method definition for `f` with the specified types.
"""
function code_string(f, t)
    def = definition(String, which(f, t))
    return def === nothing ? nothing : def[1]
end
macro code_string(ex0...)
    InteractiveUtils.gen_call_with_extracted_types_and_kwargs(__module__, :code_string, ex0)
end

"""
    info = pkgfiles(name::AbstractString)
    info = pkgfiles(name::AbstractString, uuid::UUID)

Return a [`CodeTracking.PkgFiles`](@ref) structure with information about the files that
define the package specified by `name` and `uuid`.
Returns `nothing` if this package has not been loaded.
"""
pkgfiles(name::AbstractString, uuid::UUID) = pkgfiles(PkgId(uuid, name))
function pkgfiles(name::AbstractString)
    project = Base.active_project()
    @static if VERSION ≥ v"1.14.0-DEV.13"
        id = Base.package_get_here(project, name)
        id.uuid === nothing && error("no package ", name, " recognized")
    else
        id = Base.project_deps_get(project, name)
        id === nothing && error("no package ", name, " recognized")
    end
    return isa(id, PkgId) ? pkgfiles(id) : pkgfiles(name, id)
end
pkgfiles(id::PkgId) = get(_pkgfiles, id, nothing)

"""
    info = pkgfiles(mod::Module)

Return a [`CodeTracking.PkgFiles`](@ref) structure with information about the files that
were loaded to define the package that defined `mod`.
"""
pkgfiles(mod::Module) = pkgfiles(PkgId(mod))

if ccall(:jl_generating_output, Cint, ()) == 1
    precompile(Tuple{typeof(setindex!), Dict{PkgId,PkgFiles}, PkgFiles, PkgId})
end

end # module
