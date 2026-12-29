"""
    sig = signature(sigsv::SimpleVector)

Compute a method signature from a suitable `SimpleVector`: `sigsv[1]` holds the signature
and `sigsv[2]` the `TypeVar`s.

# Example:

For `f(x::AbstractArray{T}) where T`, the corresponding `sigsv` is constructed as

    T = TypeVar(:T)
    sig1 = Core.svec(typeof(f), AbstractArray{T})
    sig2 = Core.svec(T)
    sigsv = Core.svec(sig1, sig2)
    sig = signature(sigsv)
"""
function signature(sigsv::SimpleVector)
    sigp::SimpleVector, sigtv::SimpleVector = sigsv
    sig = Tuple{sigp...}
    for i = length(sigtv):-1:1
        sig = UnionAll(sigtv[i], sig)
    end
    return sig::Union{DataType,UnionAll}
end

function resolve_method_table(interp::Interpreter, frame::Frame, @nospecialize(arg))
    value = try
        lookup(interp, frame, arg)
    catch
        arg isa Expr || return nothing
        try
            Core.eval(moduleof(frame), arg)
        catch
            nothing
        end
    end
    return value isa Core.MethodTable ? value : nothing
end

"""
    (mt, sigt), lastpc = signature([interp::Interpreter=RecursiveInterpreter()], frame::Frame, pc::Int)

Compute the method table `mt` and signature-type `sigt` of a method whose definition in `frame` starts at `pc`.
Generally, `pc` should point to the `Expr(:method, methname)` statement, in which case
`lastpc` is the final statement number in `frame` that is part of the signature
(i.e, the line above the 3-argument `:method` expression).
Alternatively, `pc` can point to the 3-argument `:method` expression,
as long as all the relevant SSAValues have been assigned.
In this case, `lastpc == pc`.

If no 3-argument `:method` expression is found, `nothing` will be returned in place of `(mt, sigt)`.
"""
function signature(interp::Interpreter, frame::Frame, @nospecialize(stmt), pc::Int, name::Union{GlobalRef,Nothing}=nothing)
    lastpc = frame.pc = pc
    while !ismethod3(stmt)  # wait for the 3-arg :method or 4-arg define_method
        if isanonymous_typedef(stmt)
            lastpc = pc = step_through_methoddef(interp, frame, stmt, name)   # define an anonymous function
        else
            lastpc = pc
            pc = throw_if_breakpoint(step_expr!(interp, frame, stmt, true))
            pc === nothing && return nothing, lastpc
        end
        stmt = pc_expr(frame, pc)
    end
    isa(stmt, Expr) || return nothing, pc
    if is_define_method_call_4arg(stmt)
        mt = resolve_method_table(interp, frame, stmt.args[3])
    else
        mt = extract_method_table(frame, stmt)
    end
    if is_define_method_call_4arg(stmt)
        # define_method(mod, name, sigdata, codeinfo): sigdata is a svec(types, sparams, lnn)
        sigdata = lookup(interp, frame, stmt.args[4])::SimpleVector
        sigsv = Core.svec(sigdata[1], sigdata[2])
    else
        sigsv = lookup(interp, frame, stmt.args[2])::SimpleVector
    end
    sigt = signature(sigsv)
    return MethodInfoKey(mt, sigt), lastpc
end
signature(interp::Interpreter, frame::Frame, pc::Int) = signature(interp, frame, pc_expr(frame, pc), pc)
signature(frame::Frame, pc::Int) = signature(RecursiveInterpreter(), frame, pc)

# Return the first of the statements that compute `node`, which is used by statement `pc`, or
# `id` if that is lower. This follows SSAValues, and the slots assigned in the signature that
# `pc` belongs to (e.g., lowering assigns the `TypeVar` of `<:Integer` to a slot).
function minid(@nospecialize(node), stmts, id, pc)
    if isa(node, SSAValue)
        return minid(getrhs(stmts[node.id]), stmts, min(id, node.id), node.id)
    elseif isa(node, SlotNumber)
        for i = pc-1:-1:1
            stmt = stmts[i]
            # A slot assigned before the previous method definition is not part of this
            # signature, and the statements that follow it may have side effects
            ismethod(stmt) && break
            if isexpr(stmt, :(=)) && stmt.args[1] === node
                return minid(stmt.args[2], stmts, min(id, i), i)
            end
        end
    elseif isa(node, Expr)
        for a in node.args
            id = minid(a, stmts, id, pc)
        end
    end
    return id
end

function signature_top(frame, stmt::Expr, pc)
    @assert ismethod3(stmt)
    return minid(method_sig(stmt), frame.framecode.src.code, pc, pc)
end

# Define the type of an anonymous function and its first method. If that method is named `name`,
# it is the one whose signature is being computed: stop before defining it. This happens for
# anonymous functions with keyword arguments, whose first method can be the keyword body method.
function step_through_methoddef(interp::Interpreter, frame::Frame, @nospecialize(stmt), name::Union{GlobalRef,Nothing}=nothing)
    while true
        pc = throw_if_breakpoint(step_expr!(interp, frame, stmt, true))
        pc === nothing && error("frame terminated before reaching a `:method` expression")
        ismethod(stmt) && return pc  # `stmt` was the `:method` expression, so the method is now defined
        stmt = pc_expr(frame, pc)
        name !== nothing && ismethod3(stmt) && normalize_method_name(stmt, frame) === name && return pc
    end
end

"""
    MethodInfo(start, stop, refs)

Given a frame and its CodeInfo, `start` is the line of the first `Expr(:method, name)`,
whereas `stop` is the line of the last `Expr(:method, name, sig, src)` expression for `name`.
`refs` is a vector of line numbers of other references.
Some of these will be the location of the "declaration" of a method,
the `:thunk` expression containing a CodeInfo that just returns a 1-argument `:method` expression.
Others may be `:global` declarations.

In some cases there may be more than one method with the same name in the `start:stop` range.
"""
mutable struct MethodInfo
    start::Int
    stop::Int
    refs::Vector{Int}
end
MethodInfo(start) = MethodInfo(start, -1, Int[])

struct SelfCall
    linetop::Int
    linebody::Int
    callee::GlobalRef
    caller::Union{GlobalRef,Bool,Nothing}
end

"""
    methodinfos::Dict{GlobalRef,MethodInfo}, selfcalls::Vector{SelfCall} = identify_framemethod_calls(frame::Frame)

Analyze the code in `frame` to locate method definitions and "self-calls," i.e., calls
to methods defined in `frame` that occur within `frame`.

`methodinfos` is a Dict of `name=>info` pairs, where `info` is a [`MethodInfo`](@ref).

`selfcalls` is a list of `SelfCall(linetop, linebody, callee, caller)` that holds the location of
calls the methods defined in `frame`. `linetop` is the line in `frame` (top meaning "top level"),
which will correspond to a 3-argument `:method` expression containing a `CodeInfo` body.
`linebody` is the line within the `CodeInfo` body from which the call is made.
`callee` is the Symbol of the called method.
"""
function identify_framemethod_calls(frame::Frame)
    refs = Pair{GlobalRef,Int}[]
    methodinfos = Dict{GlobalRef,MethodInfo}()
    selfcalls = SelfCall[]
    for (i, stmt) in enumerate(frame.framecode.src.code)
        isa(stmt, Expr) || continue
        if stmt.head === :global && length(stmt.args) == 1
            key = normalize_defsig(stmt.args[1], frame)
            if isa(key, GlobalRef)
                # We don't know for sure if this is a reference to a method, but let's
                # tentatively cue it
                push!(refs, key=>i)
            end
        elseif stmt.head === :thunk && stmt.args[1] isa CodeInfo
            tsrc = stmt.args[1]::CodeInfo
            if length(tsrc.code) == 1
                tstmt = tsrc.code[1]
                if is_return(tstmt)
                    tex = tstmt.val
                    if isa(tex, Expr)
                        if tex.head === :method && (methname = tex.args[1]; isa(methname, Union{Symbol, GlobalRef}))
                            push!(refs, normalize_defsig(methname, frame)=>i)
                        end
                    end
                end
            end
        elseif ismethod1(stmt)
            key = method_name(stmt)
            mmod = method_module(stmt)
            key = normalize_defsig(key, mmod !== nothing ? mmod : moduleof(frame))
            key = key::GlobalRef
            mi = get(methodinfos, key, nothing)
            if mi === nothing
                methodinfos[key] = MethodInfo(i)
            else
                mi.stop == -1 && (mi.start = i) # advance the statement # unless we've seen the method3
            end
        elseif ismethod3(stmt)
            key = method_name(stmt)
            mmod = method_module(stmt)
            key = normalize_defsig(key, mmod !== nothing ? mmod : moduleof(frame))
            if key isa GlobalRef
                # XXX A temporary hack to fix https://github.com/JuliaDebug/LoweredCodeUtils.jl/issues/80
                #     We should revisit it.
                mi = get(methodinfos, key, MethodInfo(1))
                mi.stop = i
            elseif key isa Expr   # this is a module-scoped call. We don't have to worry about these because they are named
                continue
            end
            msrc = method_body(stmt)
            if msrc isa CodeInfo
                # XXX: Properly support interpolated `Core.MethodTable`. This will require using
                # `stmt.args[2]` instead of `stmt.args[1]` to identify the parent function.
                isa(key, Union{GlobalRef,Bool,Nothing}) || continue
                for (j, mstmt) in enumerate(msrc.code)
                    isa(mstmt, Expr) || continue
                    jj = j
                    if mstmt.head === :call
                        mkey = normalize_defsig(mstmt.args[1], frame)
                        if isa(mkey, SSAValue) || isa(mkey, Core.SSAValue)
                            refstmt = msrc.code[mkey.id]
                            if isa(refstmt, Union{Symbol, GlobalRef})
                                jj = mkey.id
                                mkey = normalize_defsig(refstmt, frame)
                            end
                        end
                        if is_global_ref(mkey, Core, :_apply_iterate)
                            ssaref = mstmt.args[end-1]
                            if isa(ssaref, JuliaInterpreter.SSAValue)
                                id = ssaref.id
                                has_self_call(msrc, msrc.code[id]) || continue
                            end
                            mkey = normalize_defsig(mstmt.args[end-2], frame)
                            if isa(mkey, GlobalRef)
                                haskey(methodinfos, mkey) && push!(selfcalls, SelfCall(i, jj, mkey, key))
                            end
                        elseif isa(mkey, GlobalRef)
                            haskey(methodinfos, mkey) && push!(selfcalls, SelfCall(i, jj, mkey, key))
                        end
                    elseif mstmt.head === :meta && mstmt.args[1] === :generated
                        newex = mstmt.args[2]
                        if isa(newex, Expr)
                            if newex.head === :new && length(newex.args) >= 3
                                mkey = is_global_ref(newex.args[1], Core, :GeneratedFunctionStub) ? newex.args[2] : newex.args[3]
                                if isa(mkey, Symbol)
                                    mkey = GlobalRef(moduleof(frame), mkey)
                                end
                                haskey(methodinfos, mkey) && push!(selfcalls, SelfCall(i, jj, mkey, key))
                            end
                        end
                    end
                end
            end
        end
    end
    for r in refs
        mi = get(methodinfos, r.first, nothing)
        mi === nothing || push!(mi.refs, r.second)
    end
    return methodinfos, selfcalls
end

# try to normalize `def` to `GlobalRef` representation
function normalize_defsig(@nospecialize(def), mod::Module)
    if def isa QuoteNode
        # A quoted Symbol (e.g. the callee of `:foo(x)`) is already a name; only
        # other wrapped values (functions, types, modules) need `nameof`.
        def = def.value isa Symbol ? def.value : nameof(def.value)
    end
    if def isa Symbol
        def = GlobalRef(mod, def)
    end
    return def
end
normalize_defsig(@nospecialize(def), frame::Frame) = normalize_defsig(def, moduleof(frame))

# The normalized name of the method defined by `stmt`
function normalize_method_name(@nospecialize(stmt), frame::Frame)
    mod = method_module(stmt)
    return normalize_defsig(method_name(stmt), mod !== nothing ? mod : moduleof(frame))
end

const CalledBy = Dict{GlobalRef,Union{GlobalRef,Bool,Nothing}}

function callchain(selfcalls)
    calledby = CalledBy()
    for sc in selfcalls
        startswith(String(sc.callee.name), '#') || continue
        caller = get(calledby, sc.callee, nothing)
        if caller === nothing
            calledby[sc.callee] = sc.caller
        elseif caller == sc.caller
        else
            error("unexpected multiple callers, ", caller, " and ", sc.caller)
        end
    end
    return calledby
end

function set_to_running_name!(interp::Interpreter, replacements::Dict{GlobalRef,GlobalRef}, frame::Frame,
                              methodinfos::Dict{GlobalRef,MethodInfo}, selfcall::SelfCall,
                              calledby::CalledBy, callee::GlobalRef, @nospecialize caller#=::Union{GlobalRef,Bool,Nothing}=#)
    if isa(caller, GlobalRef) && startswith(String(caller.name), '#')
        rep = get(replacements, caller, nothing)
        if rep === nothing
            parentcaller = get(calledby, caller, nothing)
            if parentcaller !== nothing
                set_to_running_name!(interp, replacements, frame, methodinfos, selfcall, calledby, caller, parentcaller)
            end
        else
            caller = rep
        end
    end
    # Back up to the beginning of the signature
    pc = selfcall.linetop
    stmt = pc_expr(frame, pc)
    while pc > 1 && !ismethod1(stmt)
        pc -= 1
        stmt = pc_expr(frame, pc)
    end
    @assert ismethod1(stmt)
    cname, _pc, _ = try
        get_running_name(interp, frame, pc+1, callee)
    catch err
        if isa(err, UndefVarError)
            # The function may not be defined, in which case there is nothing to replace
            return replacements
        end
        throw(err)
    end
    replacements[callee] = cname
    methodinfos[cname] = methodinfos[callee]
    src = frame.framecode.src
    replacename!(src, callee=>cname) # the method itself
    return replacements
end

"""
    methranges = rename_framemethods!([interp::Interpreter=RecursiveInterpreter()], frame::Frame)

Rename the gensymmed methods in `frame` to match those that are currently active.
The issues are described in https://github.com/JuliaLang/julia/issues/30908.
`frame` will be modified in-place as needed.

Returns a dictionary mapping each method's lowered `GlobalRef` to its [`MethodInfo`](@ref).
"""
function rename_framemethods! end

function _rename_framemethods!(interp::Interpreter, frame::Frame,
                               methodinfos::Dict{GlobalRef,MethodInfo}, selfcalls::Vector{SelfCall}, calledby::CalledBy)
    src = frame.framecode.src
    replacements = Dict{GlobalRef,GlobalRef}()
    for (callee, caller) in calledby
        (!startswith(String(callee.name), '#') || haskey(replacements, callee)) && continue
        idx = findfirst(sc->sc.callee === callee && sc.caller === caller, selfcalls)
        idx === nothing && continue
        try
            set_to_running_name!(interp, replacements, frame, methodinfos, selfcalls[idx], calledby, callee, caller)
        catch err
            @warn "skipping callee $callee (called by $caller) due to $err"
        end
    end
    for sc in selfcalls
        linetop, callee = sc.linetop, sc.callee
        cname = get(replacements, callee, nothing)
        if cname !== nothing && cname !== callee
            replacename!(method_body(src.code[linetop])::CodeInfo, callee=>cname)
        end
    end
    return methodinfos
end

function rename_framemethods!(interp::Interpreter, frame::Frame)
    pc0 = frame.pc
    methodinfos, selfcalls = identify_framemethod_calls(frame)
    calledby = callchain(selfcalls)
    _rename_framemethods!(interp, frame, methodinfos, selfcalls, calledby)
    frame.pc = pc0
    return methodinfos
end
rename_framemethods!(frame::Frame) = rename_framemethods!(RecursiveInterpreter(), frame)

"""
    pctop, isgen, pcmeth = find_name_caller_sig(interp::Interpreter, frame::Frame, pc::Int, name::GlobalRef)

Scans forward from `pc` in `frame` until a method is found that calls `name`.
`pctop` points to the beginning of that method's signature, and `pcmeth` to its 3-argument `:method` expression.
`isgen` is true if `name` corresponds to a generated-function stub.

Alternatively, this returns `nothing` if `pc` does not appear to point to either
a keyword or generated method.
"""
function find_name_caller_sig(interp::Interpreter, frame::Frame, pc::Int, name::GlobalRef)
    stmt = pc_expr(frame, pc)
    while true
        while !ismethod3(stmt)
            pc = next_or_nothing(interp, frame, pc)
            pc === nothing && return nothing
            stmt = pc_expr(frame, pc)
        end
        body = method_body(stmt)
        if normalize_defsig(method_name(stmt), frame) !== name && isa(body, CodeInfo)
            # This might be the GeneratedFunctionStub for a @generated method
            for (i, bodystmt) in enumerate(body.code)
                if isexpr(bodystmt, :meta) && (bodystmt::Expr).args[1] === :generated
                    return signature_top(frame, stmt, pc), true, pc
                end
                i >= 5 && break  # we should find this early
            end
            if length(body.code) > 1
                bodystmt = body.code[end-1]  # the line before the final return
                iscallto(bodystmt, moduleof(frame), name, body) && return signature_top(frame, stmt, pc), false, pc
            end
        end
        pc = next_or_nothing(interp, frame, pc)
        pc === nothing && return nothing
        stmt = pc_expr(frame, pc)
    end
end

"""
    replacename!(stmts, oldname=>newname)

Replace a Symbol `oldname` with GlobalRef `newname` in `stmts`.
"""
function replacename!(ex::Expr, pr)
    replacename!(ex.args, pr)
    return ex
end

replacename!(src::CodeInfo, pr) = replacename!(src.code, pr)

function replacename!(args::AbstractVector, pr)
    oldname, newname = pr
    for i = 1:length(args)
        a = args[i]
        if isa(a, Expr)
            replacename!(a, pr)
        elseif isa(a, CodeInfo)
            replacename!(a.code, pr)
        elseif isa(a, QuoteNode) && a.value === oldname
            args[i] = QuoteNode(newname)
        elseif isa(a, QuoteNode) && a.value === oldname.name
            args[i] = QuoteNode(newname.name)
        elseif isa(a, Vector{Any})
            replacename!(a, pr)
        elseif isa(a, ReturnNode) && isdefined(a, :val) && a.val isa Expr
            # there is something like `ReturnNode(Expr(:method, Symbol(...)))`
            replacename!(a.val::Expr, pr)
        elseif a === oldname
            args[i] = newname
        elseif a === oldname.name
            args[i] = newname.name
        end
    end
    return args
end

# The name of the generator of `meth`, or `nothing` if `meth` is not a generated method
function running_generator_name(meth::Method, mod::Module)
    isdefined(meth, :generator) || return nothing
    return GlobalRef(mod, nameof(meth.generator.gen))
end

# The name of the gensymmed method of `mod` that `meth` forwards to in its final statement, as the
# methods created for a keyword-argument definition do. Returns `nothing` if `meth` has any other form.
function running_body_name(meth::Method, mod::Module)
    isdefined(meth, :generator) && return nothing   # a forwarding method is never generated
    code = Base.uncompressed_ast(meth).code
    length(code) > 1 || return nothing
    bodystmt = code[end-1]
    isexpr(bodystmt, :call) || return nothing
    ref = getcallee(bodystmt)
    if isa(ref, SSAValue) || isa(ref, Core.SSAValue)
        ref = code[ref.id]
    end
    # An ordinary method can also end in a call, e.g. `f(x) = g(x)` or `(f::F)(x) = f(x, 1)` (issue #69)
    isa(ref, GlobalRef) && ref.mod === mod && startswith(String(ref.name), '#') || return nothing
    return ref
end

function get_running_name(interp::Interpreter, frame::Frame, pc::Int, name::GlobalRef)
    nameinfo = find_name_caller_sig(interp, frame, pc, name)
    if nameinfo === nothing
        pc = skip_until(@nospecialize(stmt)->ismethod3(stmt), frame, pc)
        pc === nothing && return name, nothing, nothing  # no `:method` remains in `frame`
        pc = next_or_nothing(interp, frame, pc)
        return name, pc, nothing
    end
    pctop, isgen, pcmeth = nameinfo
    methinfo, lastpcparent = signature(interp, frame, pctop)
    # Other methods may be defined among the statements of the caller's signature
    while methinfo !== nothing && frame.pc < pcmeth
        pcnext = next_or_nothing!(interp, frame)
        pcnext === nothing && break
        methinfo, lastpcparent = signature(interp, frame, pcnext)
    end
    methinfo === nothing && return name, pc, lastpcparent
    mt, sigtparent = methinfo
    # Resolve against the live method tables at the latest committed world, not `whichtt`'s
    # default (caller task) world, which may be older than the world this method was defined in.
    methparent = whichtt(sigtparent, mt; world=Base.get_world_counter())
    methparent === nothing && return name, pc, lastpcparent  # caller isn't defined, no correction is needed
    # `methparent` need not be the method defined in `frame`: it may merely cover `sigtparent`, or be
    # a different definition with the same signature. Then no running method corresponds to `name`.
    methparent.sig <: sigtparent && sigtparent <: methparent.sig || return name, pc, lastpcparent
    cname = isgen ? running_generator_name(methparent, moduleof(frame)) :
                    running_body_name(methparent, moduleof(frame))
    cname === nothing && return name, pc, lastpcparent
    return cname, pc, lastpcparent
end

"""
    nextpc = next_or_nothing([interp::Interpreter=RecursiveInterpreter()], frame::Frame, pc::Int)
    nextpc = next_or_nothing!([interp::Interpreter=RecursiveInterpreter()], frame::Frame)

Advance the program counter without executing the corresponding line.
If `frame` is finished, `nextpc` will be `nothing`.

`next_or_nothing!` still advances the world of `frame` for a `:latestworld` statement, so
that the statements that follow see the definitions made before it.
"""
next_or_nothing(frame::Frame, pc::Int) = next_or_nothing(RecursiveInterpreter(), frame, pc)
next_or_nothing(::Interpreter, frame::Frame, pc::Int) = pc < nstatements(frame.framecode) ? pc+1 : nothing
next_or_nothing!(frame::Frame) = next_or_nothing!(RecursiveInterpreter(), frame)
function next_or_nothing!(::Interpreter, frame::Frame)
    pc = frame.pc
    # Since Julia 1.12, top-level code advances its world only at `:latestworld`, which
    # JuliaInterpreter follows, so skipping one would leave later statements reading
    # bindings in a world prior to their definition. This is done here rather than by
    # selecting `:latestworld` in `lines_required!`, since a selected statement pulls in its
    # control flow and type definition, which would grow the slice by branch conditions,
    # loops, and types it does not need.
    isexpr(pc_expr(frame, pc), :latestworld) && (frame.world = Base.get_world_counter())
    if pc < nstatements(frame.framecode)
        return frame.pc = pc + 1
    end
    return nothing
end

# `step_expr!` and `next_until!` return a `BreakpointRef` when execution hits a breakpoint, or when
# `JuliaInterpreter.break_on(:error)`/`break_on(:throw)` is active and a statement throws.
# The method-definition walkers in this file are not debugger commands and cannot pause, so a
# `BreakpointRef` is never a valid program counter here: if it carries the error that triggered it,
# that error is rethrown (i.e., what would have propagated had `break_on` been inactive); otherwise
# an error is raised. Either way `pc` is narrowed to `Union{Int,Nothing}` for the callers.
function throw_if_breakpoint(pc)
    if pc isa BreakpointRef
        err = pc.err
        err === nothing && error("unexpected breakpoint while processing method definitions: ", pc)
        throw(err)
    end
    return pc
end

"""
    nextpc = skip_until(predicate, [interp::Interpreter=RecursiveInterpreter()], frame, pc)
    nextpc = skip_until!(predicate, [interp::Interpreter=RecursiveInterpreter()], frame)

Advance the program counter until `predicate(stmt)` return `true`.
"""
skip_until(predicate, frame::Frame, pc::Int) = skip_until(predicate, RecursiveInterpreter(), frame, pc)
function skip_until(predicate::F, interp::Interpreter, frame::Frame, pc::Int) where F
    stmt = pc_expr(frame, pc)
    while !predicate(stmt)
        pc = next_or_nothing(interp, frame, pc)
        pc === nothing && return nothing
        stmt = pc_expr(frame, pc)
    end
    return pc
end
skip_until!(predicate, frame::Frame) = skip_until!(predicate, RecursiveInterpreter(), frame)
function skip_until!(predicate::F, interp::Interpreter, frame::Frame) where F
    pc = frame.pc
    stmt = pc_expr(frame, pc)
    while !predicate(stmt)
        pc = next_or_nothing!(interp, frame)
        pc === nothing && return nothing
        stmt = pc_expr(frame, pc)
    end
    return pc
end

"""
    ret = methoddef!([interp::Interpreter=RecursiveInterpreter()], signatures, frame; define=true)

Compute the method table/signature pair of a method definition. `frame.pc` should point to a
`:method` expression. Upon exit, the new method table/signature pair will be added to `signatures`.

There are several possible return values:

    pc, pc3 = ret

is the typical return. `pc` will point to the next statement to be executed, or be `nothing`
if there are no further statements in `frame`. `pc3` will point to the 3-argument `:method`
expression.

Alternatively,

    pc = ret

occurs for "empty method" expressions, e.g., `:(function foo end)`. `pc` will be `nothing`.

By default the method will be defined (evaluated). You can prevent this by setting `define=false`.
This is recommended if you are simply extracting signatures from code that has already been evaluated.

`pc` is never a `BreakpointRef`: hitting a breakpoint while stepping (or a statement throwing while
`JuliaInterpreter.break_on(:error)` is active) raises an error instead.
"""
function methoddef!(interp::Interpreter, signatures::Vector{MethodInfoKey}, frame::Frame, @nospecialize(stmt), pc::Int; define::Bool=true)
    framecode = frame.framecode
    if ismethod3(stmt)
        pc3 = pc
        arg1 = method_name(stmt)
        methinfo, pc = signature(interp, frame, stmt, pc)
        mt, sigt = methinfo::MethodInfoKey  # `stmt` is already the 3-arg `:method`, so a signature is always found
        # Resolve the signature against the live method tables at the latest committed world.
        # `whichtt`'s default world is the caller's task world, which is too old here: the method
        # may have just been defined by `step_expr!` (advancing the world past `frame.world`), and
        # a caller may be driving this in a task pinned to an older world (e.g. Revise revising).
        meth = whichtt(sigt, mt; world=Base.get_world_counter())
        if isa(meth, Method) && (meth.sig <: sigt && sigt <: meth.sig)
            pc = define ? throw_if_breakpoint(step_expr!(interp, frame, stmt, true)) : next_or_nothing!(interp, frame)
        elseif define
            pc = throw_if_breakpoint(step_expr!(interp, frame, stmt, true))
            meth = whichtt(sigt, mt; world=Base.get_world_counter())
        end
        if isa(meth, Method) && (meth.sig <: sigt && sigt <: meth.sig)
            push!(signatures, MethodInfoKey(mt, meth.sig))
        else
            if arg1 === false || arg1 === nothing || isa(mt, MethodTable)
                # If it's anonymous and not defined, define it
                pc = throw_if_breakpoint(step_expr!(interp, frame, stmt, true))
                meth = whichtt(sigt, mt; world=Base.get_world_counter())
                isa(meth, Method) && push!(signatures, MethodInfoKey(mt, meth.sig))
                return pc, pc3
            else
                # guard against busted lookup, e.g., https://github.com/JuliaLang/julia/issues/31112
                code = framecode.src
                codeloc = codelocation(code, pc3)
                loc = linetable(code, codeloc)
                ft = Base.unwrap_unionall((Base.unwrap_unionall(sigt)::DataType).parameters[1])
                # `ft` may not be a `DataType`, e.g. `Type{T}` on Julia 1.14+ or a callable `Union`
                if !(ft isa DataType && startswith(String(ft.name.name), "##")) && loc !== nothing
                    @warn "file $(loc.file), line $(loc.line): no method found for $sigt"
                end
                if pc == pc3
                    pc = next_or_nothing!(interp, frame)
                end
            end
        end
        # `frame.pc` is already up to date: `step_expr!` and `next_or_nothing!` both advance it
        return pc, pc3
    end
    ismethod1(stmt) || Base.invokelatest(error, "expected method opening, got ", stmt)
    name = normalize_method_name(stmt, frame)
    if isa(name, Bool)
        error("not valid for anonymous methods")
    elseif name === missing
        Base.invokelatest(error, "given invalid definition: ", stmt)
    end
    name = name::GlobalRef
    # Is there a 3-arg method definition that completes this opening? If not, avoid the
    # risk of executing code that we shouldn't (fixes https://github.com/timholy/Revise.jl/issues/758).
    # A bare `function foo end` only forward-declares `foo`; its real definition (if any)
    # may be separated by unrelated top-level code. Marching to a far-away method via the
    # loop below would execute that intervening code, which is wrong when we are only
    # extracting signatures (https://github.com/timholy/Revise.jl/issues/706). So accept
    # the opening only when its matching `:method` is reached before any unrelated
    # top-level definition. Anonymous and gensymmed (`#…`) methods are the helper/inner
    # methods of this definition (closures, keyword bodies, generator stubs); a method
    # with an ordinary user-level name marks the start of an unrelated definition.
    found = false
    for i = pc+1:length(framecode.src.code)
        newstmt = framecode.src.code[i]
        if ismethod3(newstmt)
            if ismethod_with_name(framecode.src, newstmt, string(name.name))
                found = true
                break
            end
            othername = normalize_method_name(newstmt, frame)
            if isa(othername, GlobalRef) && !startswith(String(othername.name), '#')
                break
            end
        end
    end
    found || return nothing
    while true  # methods containing inner methods may need multiple trips through this loop
        methinfo, pc = signature(interp, frame, stmt, pc, name)
        stmt = pc_expr(frame, pc)
        while !ismethod3(stmt)
            pc = next_or_nothing(interp, frame, pc)  # this should not check define, we've probably already done this once
            pc === nothing && return nothing   # this was just `function foo end`, signal "no def"
            stmt = pc_expr(frame, pc)
        end
        pc3 = pc
        stmt = stmt::Expr
        name3 = normalize_method_name(stmt, frame)
        methinfo === nothing && error("expected a signature")
        mt, sigt = methinfo
        # Methods like f(x::Ref{<:Real}) that use gensymmed typevars will not have the *exact*
        # signature of the active method. So let's get the active signature.
        frame.pc = pc
        pc = define ? throw_if_breakpoint(step_expr!(interp, frame, stmt, true)) : next_or_nothing!(interp, frame)
        meth = whichtt(sigt, mt; world=Base.get_world_counter())
        # When `stmt` was not evaluated, `whichtt` can return a more general method that covers `sigt`;
        # its signature is not the one `stmt` defines.
        if isa(meth, Method) && (meth.sig <: sigt && sigt <: meth.sig)
            push!(signatures, MethodInfoKey(mt, meth.sig)) # inner methods are not visible
        end
        name === name3 && return pc, pc3     # if this was an inner method we should keep going
        # this was an inner method, so the frame must still contain the outer method
        pc === nothing && error("frame terminated after inner method ", name3, " without defining ", name)
        stmt = pc_expr(frame, pc)
    end
end
methoddef!(interp::Interpreter, signatures::Vector{MethodInfoKey}, frame::Frame, pc::Int; define::Bool=true) =
    methoddef!(interp, signatures, frame, pc_expr(frame, pc), pc; define)
function methoddef!(interp::Interpreter, signatures::Vector{MethodInfoKey}, frame::Frame; define::Bool=true)
    pc = frame.pc
    stmt = pc_expr(frame, pc)
    if !ismethod(stmt)
        pc = throw_if_breakpoint(next_until!(is_frame_at_method, interp, frame, true))
    end
    pc === nothing && error("pc at end of frame without finding a method")
    methoddef!(interp, signatures, frame, pc; define)
end
methoddef!(signatures::Vector{MethodInfoKey}, frame::Frame, pc::Int; define::Bool=true) =
    methoddef!(RecursiveInterpreter(), signatures, frame, pc_expr(frame, pc), pc; define)
methoddef!(signatures::Vector{MethodInfoKey}, frame::Frame; define::Bool=true) =
    methoddef!(RecursiveInterpreter(), signatures, frame; define)

"""
    ret = methoddefs!([interp::Interpreter=RecursiveInterpreter()], signatures, frame; define=true)

Process all method definitions at or after `frame.pc`, appending each method-table/signature
pair to `signatures`. As with [`methoddef!`](@ref), set `define=false` to extract signatures
without evaluating methods that are already defined. Returns the next program counter, normally
`nothing` after reaching the end of the frame.
"""
function methoddefs!(interp::Interpreter, signatures::Vector{MethodInfoKey}, frame::Frame, pc::Int; define::Bool=true)
    ret = methoddef!(interp, signatures, frame, pc; define)
    ret === nothing && return nothing
    pc = ret[1]
    return _methoddefs!(interp, signatures, frame, pc; define)
end
function methoddefs!(interp::Interpreter, signatures::Vector{MethodInfoKey}, frame::Frame; define::Bool=true)
    ret = methoddef!(interp, signatures, frame; define)
    ret === nothing && return nothing
    pc = ret[1]
    return _methoddefs!(interp, signatures, frame, pc; define)
end
methoddefs!(signatures::Vector{MethodInfoKey}, frame::Frame, pc::Int; define::Bool=true) =
    methoddefs!(RecursiveInterpreter(), signatures, frame, pc; define)
methoddefs!(signatures::Vector{MethodInfoKey}, frame::Frame; define::Bool=true) =
    methoddefs!(RecursiveInterpreter(), signatures, frame; define)

function _methoddefs!(interp::Interpreter, signatures::Vector{MethodInfoKey}, frame::Frame, pc::Union{Int,Nothing}; define::Bool=true)
    while pc !== nothing
        stmt = pc_expr(frame, pc)
        if !ismethod(stmt)
            pc = throw_if_breakpoint(next_until!(is_frame_at_method, interp, frame, true))
        end
        pc === nothing && break
        ret = methoddef!(interp, signatures, frame, pc; define)
        pc = ret === nothing ? ret : ret[1]
    end
    return pc
end

function is_self_call(@nospecialize(stmt), slotnames, argno::Integer=1)
    if isa(stmt, Expr)
        if stmt.head === :call
            a = stmt.args[argno]
            if isa(a, SlotNumber) || isa(a, Core.SlotNumber)
                sn = slotnames[a.id]
                if sn === Symbol("#self#") || sn === Symbol("") # allow empty to fix https://github.com/timholy/CodeTracking.jl/pull/48
                    return true
                end
            end
        end
    end
    return false
end

function has_self_call(src, stmt::Expr)
    # Check that it has a #self# call
    hasself = false
    for i = 2:length(stmt.args)
        hasself |= is_self_call(stmt, src.slotnames, i)
    end
    return hasself
end

"""
    mbody = bodymethod(m::Method)

Return the "body method" for a method `m`. `mbody` contains the code of the function body
when `m` was defined.
"""
function bodymethod(mkw::Method)
    Base.unwrap_unionall(mkw.sig).parameters[1] !== typeof(Core.kwcall) && isempty(Base.kwarg_decl(mkw)) && return mkw
    mths = methods(Base.bodyfunction(mkw))
    if length(mths) != 1
        @show mkw
        display(mths)
    end
    return only(mths)
end
