abstract type AbstractAccount end

const REGISTRY = Dict{String,AbstractAccount}()
const COUNTER = Ref(0)
const LIMIT = ScopedValue(10)

macro logged(ex)
    return quote
        COUNTER[] += 1
        $(esc(ex))
    end
end

"An account of `owner`."
Base.@kwdef mutable struct Account{T<:Real} <: AbstractAccount
    const owner::String
    balance::T = 0.0
    kind::Kind = checking
    history::Vector{Pair{Symbol,T}} = Pair{Symbol,T}[]
end

struct Rate{N}
    values::NTuple{N,Float64}
    Rate(values::Vararg{Float64,N}) where N = new{N}(values)
end

struct Statement
    account::AbstractAccount
    lines::Vector
    limit::Union{Nothing,Int}
end

@inline owner(a::Account) = a.owner
owner(::AbstractAccount) = nothing

"Deposit `amount` to `a`."
function deposit!(a::Account{T}, amount::Real; note::Symbol = :deposit, strict::Bool = true) where T
    if strict && amount < 0
        throw(ArgumentError(lazy"negative amount: $amount"))
    end
    a.balance += convert(T, amount)
    push!(a.history, note => a.balance)
    return a
end

function total(accounts::AbstractVector{<:AbstractAccount}, rate::Rate = Rate(0.1, 0.2))
    s = sum(a -> a.balance, accounts; init = 0.0)
    for (i, v) in enumerate(rate.values)
        isodd(i) || continue
        s += v * length(accounts)
    end
    return s
end

function register!(a::Account, others::Account...)
    @logged REGISTRY[a.owner] = a
    foreach(register!, others)
    names = sort!([k for (k, v) in REGISTRY if v isa Account && isliquid(v.kind)]; by = lowercase)
    return join(names, ", ")
end

function load(path::AbstractString)
    accounts = Account{Float64}[]
    open(path) do io
        for line in eachline(io)
            local name, balance
            try
                name, balance = split(line, ','; limit = 2)
                push!(accounts, Account(; owner = String(name), balance = parse(Float64, balance)))
            catch err
                err isa ArgumentError || rethrow()
                @warn "Skipped a line" line exception = (err, catch_backtrace())
            finally
                COUNTER[] += 1
            end
        end
    end
    unused = length(accounts)
    return accounts
end

function checksum(a::Account)
    h = zero(UInt32)
    data = codeunits(a.owner)
    GC.@preserve data begin
        p = pointer(data)
        i = 1
        while i <= length(data)
            @inbounds h = (h << 5) ⊻ (h >> 2) ⊻ unsafe_load(p, i)
            i += 1
        end
    end
    return h % Int
end

function Kinds.describe(io::IO, a::Account)
    print(io, "Account(", repr(a.owner), ", ", undefined_name, ')')
end
nlines(s::Statement) = s.limit === nothing ? length(s.lines) : min(s.limit, length(s.lines))
next(s::Statement, i::Int = 1) = i > nlines(s) ? nothing : (s.lines[i], i + 1)

function describe(s::Statement)
    io = IOBuffer()
    limit = @something s.limit LIMIT[]
    if limit isa Int
        printstyled(io, limit, " lines"; color = :light_black)
    end
    state = next(s)
    while state !== nothing
        line, i = state
        println(io, line)
        state = next(s, i)
    end
    return String(take!(io))
end

@noinline function volatility(xs::Vector{Float64})
    isempty(xs) && return NaN
    m = sum(xs) / length(xs)
    v = map(x -> abs2(x - m), xs)
    return round(sqrt(sum(v) / length(v)); digits = 2)
end

function preview(s::Statement; limit::Int = 3)
    text = with(LIMIT => limit) do
        @invokelatest describe(s)
    end
    return (; text, limit)::@NamedTuple{text::String, limit::Int}
end

function classify(x)
    x isa Union{Int,Float64} && return :number
    y = x isa AbstractString ? tryparse(Int, x) : nothing
    return y === nothing ? :other : y > 0 ? :positive : :negative
end
issame(a::Account, b::Account) = a.owner == b.owner && a.balance == b.balance

for name in (:credit, :debit)
    sign = name === :credit ? 1 : -1
    @eval $name(a::Account, amount::Real) = deposit!(a, $sign * amount; strict = false)
end
