# The precompile workload of JETLSCore checks this package. It must not add methods to
# functions of other packages, including Base, e.g. with `@enum`, since the package image of
# JETLSCore keeps them and features like signature help would show them.

"Bank accounts."
module PrecompileDemo

using Base64: Base64, base64encode
using Base.ScopedValues: ScopedValue, with
export Account, deposit!, total

module Kinds
struct Kind
    name::Symbol
end
const checking = Kind(:checking)
isliquid(kind::Kind) = kind === checking
function describe end
end
using .Kinds: Kinds, Kind, checking, isliquid
import .Kinds: describe

include("accounts.jl")

@static if VERSION ≥ v"1.12"
    token(a::AbstractAccount) = base64encode(owner(a))
else
    token(a::AbstractAccount) = Base64.base64encode(owner(a))
end

end # module PrecompileDemo
