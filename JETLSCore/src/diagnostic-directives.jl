# Comment directives that suppress diagnostics
# ============================================

const DIAGNOSTIC_DIRECTIVE_PREFIX_REGEX = r"^#[ \t]*jetls:"
const DIAGNOSTIC_DIRECTIVE_REGEX =
    r"^#[ \t]*jetls:[ \t]*(disable-next|disable-line)[ \t]*=(.*)$"
const DIAGNOSTIC_DIRECTIVE_REASON_REGEX = r"[ \t]--(?:[ \t]|$)"
# a code of the comma-separated list, without the whitespace around it
const DIAGNOSTIC_DIRECTIVE_CODE_REGEX = r"[^,\s](?:[^,]*[^,\s])?"

# Parse errors come without the other diagnostics, `test/failure` and `config/*` are not
# reported on Julia code, and `directive/invalid` would suppress itself.
const DIRECTIVE_UNSUPPRESSIBLE_CODES = (
    SYNTAX_PARSE_ERROR_CODE, TEST_FAILURE_CODE, CONFIG_DEPRECATED_KEY_CODE,
    CONFIG_DEPRECATED_VALUE_CODE, DIRECTIVE_INVALID_CODE)

const DIRECTIVE_NO_TARGET_MESSAGE = "No statement or expression follows this `disable-next` directive"

"""
    DiagnosticDirective

A `# jetls: disable-next=<codes>` or `# jetls: disable-line=<codes>` comment.
`disable-next` suppresses `codes` on the lines of the outermost syntax node that starts at
the first token after the comment, and `disable-line` on the line of the comment.
`lines` are 0-based, as the lines of diagnostic ranges.
"""
struct DiagnosticDirective
    codes::Vector{String}
    lines::UnitRange{Int}
    # first byte of the token after a `disable-next` comment, where the node it applies to
    # starts, `0` for `disable-line`
    target_first_byte::Int
    # last byte of the code list, after which a code can be appended
    codes_last_byte::Int
end

is_disable_next(directive::DiagnosticDirective) = directive.target_first_byte != 0

# a `disable-next` directive whose target node is found in one pass over the tree
struct PendingDirective
    index::Int
    comment_range::UnitRange{Int}
    # last byte of the code before the comment
    code_last_byte::Int
    # first byte of the token after the comment
    token_first_byte::Int
end

const NON_SIGNIFICANT_TOKEN_KINDS = (JS.K"Whitespace", JS.K"NewlineWs", JS.K"Comment")

is_whitespace_byte(c::UInt8) =
    c == UInt8(' ') || c == UInt8('\t') || c == UInt8('\r') || c == UInt8('\n')

# the first byte after the UTF-8 byte order mark that a file may start with
first_text_byte(textbuf::Vector{UInt8}) =
    length(textbuf) ≥ 3 && textbuf[1] == 0xef && textbuf[2] == 0xbb && textbuf[3] == 0xbf ? 4 : 1

function starts_line(textbuf::Vector{UInt8}, byte::Int)
    for i = byte-1:-1:first_text_byte(textbuf)
        c = textbuf[i]
        c == UInt8('\n') && return true
        c == UInt8(' ') || c == UInt8('\t') || return false
    end
    return true
end

"""
    parse_diagnostic_directives(fi::Union{FileInfo,SavedFileInfo}; diagnostics=nothing) -> Union{Nothing,Vector{DiagnosticDirective}}

Collect the diagnostic directives of `fi`, or return `nothing` if it has none. The
directives keep only the codes they can suppress. When `diagnostics` is given, the
`directive/invalid` diagnostics of the directives and codes that have no effect are pushed
to it.
"""
function parse_diagnostic_directives(
        fi::Union{FileInfo,SavedFileInfo};
        diagnostics::Union{Nothing,Vector{Diagnostic}} = nothing
    )
    ps = fi.parsed_stream
    textbuf = ps.textbuf
    findfirst(b"jetls:", textbuf) === nothing && return nothing
    directives = DiagnosticDirective[]
    pending = PendingDirective[]
    code_last_byte = 0
    for tc in TokenCursor(ps)
        if !(JS.kind(tc) in NON_SIGNIFICANT_TOKEN_KINDS)
            code_last_byte = last(JS.byte_range(tc))
            continue
        end
        JS.kind(tc) === JS.K"Comment" || continue
        comment_range = JS.byte_range(tc)
        comment = String(textbuf[comment_range])
        isvalid(comment) || continue
        m = @something match(DIAGNOSTIC_DIRECTIVE_REGEX, comment) begin
            if diagnostics !== nothing && occursin(DIAGNOSTIC_DIRECTIVE_PREFIX_REGEX, comment)
                push_directive_diagnostic!(diagnostics, fi, comment_range,
                    "Invalid diagnostic directive; expected `disable-next=<codes>` or " *
                    "`disable-line=<codes>`")
            end
            continue
        end
        codes, codes_last_byte = parse_directive_codes!(diagnostics, fi, m, comment_range)
        name = m.captures[1]::SubString{String}
        name_first_byte = first(comment_range) + m.offsets[1] - 1
        name_range = name_first_byte:(name_first_byte + ncodeunits(name) - 1)
        own_line = starts_line(textbuf, first(comment_range))
        if name == "disable-line"
            if own_line
                diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi, name_range,
                    "`disable-line` on a line of its own has no effect; use `disable-next` to " *
                    "suppress diagnostics in the code that follows"; replacement = "disable-next")
                continue
            end
            line = offset_to_xy(fi, first(comment_range)).line
            push!(directives, DiagnosticDirective(codes, line:line, 0, codes_last_byte))
            continue
        end
        # `disable-next` after code, likely meant as `disable-line`, would silently suppress
        # the diagnostics of an unrelated statement
        if !own_line
            diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi, name_range,
                "`disable-next` after code has no effect; use `disable-line` to suppress " *
                "diagnostics on this line"; replacement = "disable-line")
            continue
        end
        next_tc = next_tok(tc)
        while next_tc !== nothing && JS.kind(next_tc) in NON_SIGNIFICANT_TOKEN_KINDS
            next_tc = next_tok(next_tc)
        end
        if next_tc === nothing
            diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi, comment_range,
                DIRECTIVE_NO_TARGET_MESSAGE)
            continue
        end
        push!(directives, DiagnosticDirective(codes, 0:-1, -1, codes_last_byte))
        push!(pending, PendingDirective(
            length(directives), comment_range, code_last_byte, JS.first_byte(next_tc)))
    end
    isempty(pending) || resolve_directive_targets!(directives, pending, fi, diagnostics)
    filter!(directive -> !isempty(directive.lines) && !isempty(directive.codes), directives)
    return isempty(directives) ? nothing : directives
end

function parse_directive_codes!(
        diagnostics::Union{Nothing,Vector{Diagnostic}}, fi::Union{FileInfo,SavedFileInfo},
        m::RegexMatch{String}, comment_range::UnitRange{Int}
    )
    codes_text = m.captures[2]::SubString{String}
    reason = findfirst(DIAGNOSTIC_DIRECTIVE_REASON_REGEX, codes_text)
    if reason !== nothing
        codes_text = SubString(codes_text, 1, prevind(codes_text, first(reason)))
    end
    codes_text = rstrip(codes_text)
    # `m.offsets[2]` is the index of the codes in the comment
    codes_first_byte = first(comment_range) + m.offsets[2] - 1
    codes = String[]
    has_code = false
    for code_match in eachmatch(DIAGNOSTIC_DIRECTIVE_CODE_REGEX, codes_text)
        has_code = true
        code = code_match.match
        problem = directive_code_problem(code)
        if problem === nothing
            push!(codes, String(code))
        elseif diagnostics !== nothing
            message, replacement = problem
            code_first_byte = codes_first_byte + code_match.offset - 1
            code_range = code_first_byte:(code_first_byte + ncodeunits(code) - 1)
            push_directive_diagnostic!(diagnostics, fi, code_range, message; replacement)
        end
    end
    if !has_code && diagnostics !== nothing
        push_directive_diagnostic!(diagnostics, fi, comment_range,
            "This diagnostic directive lists no diagnostic codes")
    end
    codes_last_byte = codes_first_byte + ncodeunits(codes_text) - 1
    return codes, codes_last_byte
end

# The message on `code` in a directive that cannot suppress it, with the code to replace
# it with if any, or `nothing` if the directive can suppress it
function directive_code_problem(code::AbstractString)
    if code in DIRECTIVE_UNSUPPRESSIBLE_CODES
        return "Diagnostic directives cannot suppress `$code` diagnostics", nothing
    elseif code in ALL_DIAGNOSTIC_CODES
        return nothing
    end
    new_codes = @something(get(DEPRECATED_DIAGNOSTIC_CODES, code, nothing),
        return "Unknown diagnostic code `$code`", nothing)
    message = "Legacy diagnostic code `$code` is not supported; " *
        renamed_diagnostic_code_hint(new_codes)
    return message, length(new_codes) == 1 ? only(new_codes) : nothing
end

function push_directive_diagnostic!(
        diagnostics::Vector{Diagnostic}, fi::Union{FileInfo,SavedFileInfo},
        byte_range::UnitRange{Int}, message::String;
        replacement::Union{Nothing,String} = nothing
    )
    return push!(diagnostics, Diagnostic(;
        range = byte_range_to_range(byte_range, fi),
        severity = DiagnosticSeverity.Warning,
        message,
        source = DIAGNOSTIC_SOURCE_LIVE,
        code = DIRECTIVE_INVALID_CODE,
        codeDescription = diagnostic_code_description(DIRECTIVE_INVALID_CODE),
        data = replacement === nothing ? nothing : InvalidDirectiveData(replacement)))
end

# `ps.output` lists the nodes of the green tree in post-order, so a non-terminal node spans
# the bytes of the terminal nodes listed before it.
function resolve_directive_targets!(
        directives::Vector{DiagnosticDirective}, pending::Vector{PendingDirective},
        fi::Union{FileInfo,SavedFileInfo}, diagnostics::Union{Nothing,Vector{Diagnostic}}
    )
    targets = UnitRange{Int}[0:-1 for _ in pending]
    next_byte = 1
    for node in fi.parsed_stream.output
        if JS.is_non_terminal(node)
            range = (next_byte - Int(node.byte_span)):(next_byte - 1)
        else
            range = next_byte:(next_byte + Int(node.byte_span) - 1)
            next_byte += Int(node.byte_span)
        end
        # keywords like `end` are trivia, while the forms they start are not
        (isempty(range) || JS.is_trivia(node)) && continue
        # the node of an element after a `,` starts before the comment, which it holds as
        # leading trivia; a block may start so too, but the directive applies to its statement
        is_block = JS.kind(node) === JS.K"block" || JS.kind(node) === JS.K"toplevel"
        for (i, p) in enumerate(pending)
            lower_byte = is_block ? last(p.comment_range) : p.code_last_byte
            if lower_byte < first(range) ≤ p.token_first_byte ≤ last(range) &&
                    length(range) > length(targets[i])
                targets[i] = range
            end
        end
    end
    textbuf = fi.parsed_stream.textbuf
    for (i, p) in enumerate(pending)
        target = targets[i]
        if isempty(target)
            diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi,
                p.comment_range, DIRECTIVE_NO_TARGET_MESSAGE)
            continue
        end
        # a node may end with whitespace that reaches the next line, as a row of a matrix
        # does with the indentation of the next row
        last_byte = last(target)
        while last_byte > p.token_first_byte && is_whitespace_byte(textbuf[last_byte])
            last_byte -= 1
        end
        (; codes, codes_last_byte) = directives[p.index]
        lines = offset_to_xy(fi, p.token_first_byte).line:offset_to_xy(fi, last_byte).line
        directives[p.index] = DiagnosticDirective(codes, lines, p.token_first_byte, codes_last_byte)
    end
    return directives
end

function is_suppressed_by_directives(
        diagnostic::Diagnostic, directives::Vector{DiagnosticDirective}
    )
    code = diagnostic.code
    code isa String || return false
    line = diagnostic.range.start.line
    return any(directive -> line in directive.lines && code in directive.codes, directives)
end

"""
    apply_diagnostic_directives(diagnostics::Vector{Diagnostic}, fi::Union{FileInfo,SavedFileInfo}) -> Vector{Diagnostic}

Remove the diagnostics that the directives of `fi` suppress. `diagnostics` must be the
diagnostics of the text of `fi`. `diagnostics` itself is never modified, and is returned
as is when nothing is suppressed.
"""
function apply_diagnostic_directives(
        diagnostics::Vector{Diagnostic}, fi::Union{FileInfo,SavedFileInfo}
    )
    isempty(diagnostics) && return diagnostics
    directives = @something parse_diagnostic_directives(fi) return diagnostics
    any(d -> is_suppressed_by_directives(d, directives), diagnostics) || return diagnostics
    return filter(d -> !is_suppressed_by_directives(d, directives), diagnostics)
end

function apply_diagnostic_directives!(
        uri2diagnostics::URI2Diagnostics, lookup_file_info
    )
    for (uri, diagnostics) in uri2diagnostics
        isempty(diagnostics) && continue
        fi = lookup_file_info(uri)
        fi isa FileInfo || fi isa SavedFileInfo || continue
        uri2diagnostics[uri] = apply_diagnostic_directives(diagnostics, fi)
    end
    return uri2diagnostics
end
