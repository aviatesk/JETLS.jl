# Comment directives that suppress diagnostics
# ============================================

const DIAGNOSTIC_DIRECTIVE_REGEX =
    r"^#[ \t]*jetls:[ \t]*(disable-next|disable-line)[ \t]*=[ \t]*(.*)$"
const DIAGNOSTIC_DIRECTIVE_REASON_REGEX = r"[ \t]--(?:[ \t]|$)"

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
    parse_diagnostic_directives(fi::Union{FileInfo,SavedFileInfo}) -> Union{Nothing,Vector{DiagnosticDirective}}

Collect the diagnostic directives of `fi`, or return `nothing` if it has none.
"""
function parse_diagnostic_directives(fi::Union{FileInfo,SavedFileInfo})
    ps = fi.parsed_stream
    textbuf = ps.textbuf
    findfirst(b"jetls:", textbuf) === nothing && return nothing
    directives = DiagnosticDirective[]
    # `disable-next` directives with the last byte of the code before them, their comment's
    # last byte, and the first byte of the token after them, whose target nodes are found
    # in one pass over the tree below
    pending = Tuple{Int,Int,Int,Int}[]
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
        m = @something match(DIAGNOSTIC_DIRECTIVE_REGEX, comment) continue
        codes, codes_last_byte = parse_directive_codes(m, first(comment_range))
        isempty(codes) && continue
        if m.captures[1] == "disable-line"
            line = offset_to_xy(fi, first(comment_range)).line
            push!(directives, DiagnosticDirective(codes, line:line, 0, codes_last_byte))
            continue
        end
        # `disable-next` after code, likely meant as `disable-line`, would silently suppress
        # the diagnostics of an unrelated statement
        starts_line(textbuf, first(comment_range)) || continue
        next_tc = next_tok(tc)
        while next_tc !== nothing && JS.kind(next_tc) in NON_SIGNIFICANT_TOKEN_KINDS
            next_tc = next_tok(next_tc)
        end
        next_tc === nothing && continue
        push!(directives, DiagnosticDirective(codes, 0:-1, -1, codes_last_byte))
        push!(pending, (length(directives), code_last_byte, last(comment_range), JS.first_byte(next_tc)))
    end
    isempty(pending) || resolve_directive_targets!(directives, pending, fi)
    filter!(directive -> !isempty(directive.lines), directives)
    return isempty(directives) ? nothing : directives
end

function parse_directive_codes(m::RegexMatch{String}, comment_first_byte::Int)
    codes_text = m.captures[2]::SubString{String}
    reason = findfirst(DIAGNOSTIC_DIRECTIVE_REASON_REGEX, codes_text)
    if reason !== nothing
        codes_text = SubString(codes_text, 1, prevind(codes_text, first(reason)))
    end
    codes_text = rstrip(codes_text)
    codes = String[]
    for code in eachsplit(codes_text, ',')
        code = strip(code)
        isempty(code) || push!(codes, String(code))
    end
    # `m.offsets[2]` is the index of the codes in the comment, which starts at
    # `comment_first_byte`
    codes_last_byte = comment_first_byte + (m.offsets[2] - 1) + ncodeunits(codes_text) - 1
    return codes, codes_last_byte
end

# `ps.output` lists the nodes of the green tree in post-order, so a non-terminal node spans
# the bytes of the terminal nodes listed before it.
function resolve_directive_targets!(
        directives::Vector{DiagnosticDirective}, pending::Vector{Tuple{Int,Int,Int,Int}},
        fi::Union{FileInfo,SavedFileInfo}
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
        for (i, (_, code_last_byte, comment_last_byte, token_first_byte)) in enumerate(pending)
            lower_byte = is_block ? comment_last_byte : code_last_byte
            if lower_byte < first(range) ≤ token_first_byte ≤ last(range) &&
                    length(range) > length(targets[i])
                targets[i] = range
            end
        end
    end
    textbuf = fi.parsed_stream.textbuf
    for (i, (directive_idx, _, _, token_first_byte)) in enumerate(pending)
        target = targets[i]
        isempty(target) && continue
        # a node may end with whitespace that reaches the next line, as a row of a matrix
        # does with the indentation of the next row
        last_byte = last(target)
        while last_byte > token_first_byte && is_whitespace_byte(textbuf[last_byte])
            last_byte -= 1
        end
        (; codes, codes_last_byte) = directives[directive_idx]
        lines = offset_to_xy(fi, token_first_byte).line:offset_to_xy(fi, last_byte).line
        directives[directive_idx] = DiagnosticDirective(codes, lines, token_first_byte, codes_last_byte)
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
