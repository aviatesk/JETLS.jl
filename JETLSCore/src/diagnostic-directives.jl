# Comment directives that suppress diagnostics
# ============================================

const DIAGNOSTIC_DIRECTIVE_PREFIX_REGEX = r"^#[ \t]*jetls:"
const DIAGNOSTIC_DIRECTIVE_REGEX =
    r"^#[ \t]*jetls:[ \t]*(disable|expect)-(next|line)[ \t]*=(.*)$"
const DIAGNOSTIC_DIRECTIVE_REASON_REGEX = r"[ \t]--(?:[ \t]|$)"
# a code of the comma-separated list, without the whitespace around it
const DIAGNOSTIC_DIRECTIVE_CODE_REGEX = r"[^,\s](?:[^,]*[^,\s])?"

# Parse errors come without the other diagnostics, `test/failure` and `config/*` are not
# reported on Julia code, and the `directive/*` diagnostics would suppress themselves.
const DIRECTIVE_UNSUPPRESSIBLE_CODES = (
    SYNTAX_PARSE_ERROR_CODE, TEST_FAILURE_CODE, CONFIG_DEPRECATED_KEY_CODE,
    CONFIG_DEPRECATED_VALUE_CODE, DIRECTIVE_INVALID_CODE, DIRECTIVE_UNFULFILLED_CODE,
    DIRECTIVE_UNUSED_CODE)

# The codes whose directives live analysis judges, i.e. tells whether their diagnostics are
# reported, as only it reports them, and those whose directives full analysis judges.
# Neither judges `binding/undef/global` and `deprecation/method`, since only the
# diagnostics of both together tell whether a diagnostic of these codes is reported.
const LIVE_JUDGED_CODES = Set{String}((
    SYNTAX_PARSE_WARNING_CODE, LOWERING_ERROR_CODE, LOWERING_MACRO_EXPANSION_ERROR_CODE,
    LOWERING_INTERNAL_ERROR_CODE, BINDING_UNDEF_LOCAL_CODE, BINDING_UNDEF_EXPORT_CODE,
    BINDING_UNDEF_IMPORT_CODE, BINDING_UNUSED_ARGUMENT_CODE, BINDING_UNUSED_LOCAL_CODE,
    BINDING_UNUSED_ASSIGNMENT_CODE, BINDING_UNUSED_GLOBAL_CODE,
    BINDING_STATIC_PARAM_UNCONSTRAINED_CODE, BINDING_CAPTURED_BOX_CODE,
    BINDING_AMBIGUOUS_SOFT_SCOPE_CODE, IMPORT_UNUSED_CODE, IMPORT_UNSORTED_NAMES_CODE,
    CONTROL_UNREACHABLE_CODE, CONTROL_INACTIVE_CODE, CONTROL_UNUSED_LABEL_CODE,
    DOCSTRING_ORPHANED_CODE, DEPRECATION_BINDING_CODE))
const SAVE_JUDGED_CODES = Set{String}((
    CODE_LOADING_ERROR_CODE, CODE_LOADING_MISSING_CONCRETIZATION_CODE,
    CODE_LOADING_CONCRETIZATION_TIMEOUT_CODE, CODE_LOADING_UNSUPPORTED_FEATURE_CODE,
    CODE_LOADING_SKIPPED_CODE, CODE_LOADING_STOPPED_CODE, DEFINITION_METHOD_OVERWRITE_CODE,
    DEFINITION_ABSTRACT_FIELD_CODE, BINDING_UNDEF_STATIC_PARAM_CODE,
    CONTROL_NON_BOOL_COND_CODE, CALL_NO_METHOD_CODE, CALL_AMBIGUOUS_METHOD_CODE,
    CALL_INVALID_INVOKE_CODE, CALL_KEYWORD_MISSING_CODE, CALL_KEYWORD_UNSUPPORTED_CODE,
    CALL_KEYWORD_TYPE_MISMATCH_CODE, TYPE_ASSERTION_FAILURE_CODE, FIELD_READ_MISSING_CODE,
    FIELD_WRITE_MISSING_CODE, FIELD_WRITE_READONLY_CODE, INDEX_READ_BOUNDS_CODE,
    TEST_ALWAYS_FAILING_CODE))
# for the units that live analysis does not report `binding/unused/global` for (see
# `reports_unused_globals`)
const LIVE_JUDGED_CODES_WITHOUT_UNUSED_GLOBAL =
    setdiff(LIVE_JUDGED_CODES, (BINDING_UNUSED_GLOBAL_CODE,))

"""
    DiagnosticDirective

A `# jetls: disable-next=<codes>`, `# jetls: disable-line=<codes>`,
`# jetls: expect-next=<codes>`, or `# jetls: expect-line=<codes>` comment.
`disable-next` suppresses `codes` on the lines of the outermost syntax node that starts at
the first token after the comment, and `disable-line` on the line of the comment.
`expect-next` and `expect-line` suppress them likewise, and also expect a diagnostic of each
of them on those lines.
`lines` are 0-based, as the lines of diagnostic ranges.
"""
struct DiagnosticDirective
    codes::Vector{String}
    # byte ranges of `codes` in the comment
    code_ranges::Vector{UnitRange{Int}}
    lines::UnitRange{Int}
    # first byte of the token after a `*-next` comment, where the node it applies to
    # starts, `0` for `*-line`
    target_first_byte::Int
    comment_range::UnitRange{Int}
    # byte range of the code list, including the codes that the directive ignores
    codes_range::UnitRange{Int}
    expect::Bool
end

is_disable_next(directive::DiagnosticDirective) =
    !directive.expect && directive.target_first_byte != 0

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
                    "Invalid diagnostic directive; expected `disable-next=<codes>`, " *
                    "`disable-line=<codes>`, `expect-next=<codes>`, or `expect-line=<codes>`")
            end
            continue
        end
        codes, code_ranges, codes_range =
            parse_directive_codes!(diagnostics, fi, m, comment_range)
        action = m.captures[1]::SubString{String}
        placement = m.captures[2]::SubString{String}
        expect = action == "expect"
        verb = expect ? "expect" : "suppress"
        name_first_byte = first(comment_range) + m.offsets[1] - 1
        name_last_byte = first(comment_range) + m.offsets[2] + ncodeunits(placement) - 2
        name_range = name_first_byte:name_last_byte
        own_line = starts_line(textbuf, first(comment_range))
        if placement == "line"
            if own_line
                diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi, name_range,
                    "`$action-line` on a line of its own has no effect; use `$action-next` to " *
                    "$verb diagnostics in the code that follows"; replacement = "$action-next")
                continue
            end
            line = offset_to_xy(fi, first(comment_range)).line
            push!(directives, DiagnosticDirective(
                codes, code_ranges, line:line, 0, comment_range, codes_range, expect))
            continue
        end
        # `*-next` after code, likely meant as `*-line`, would silently apply to an unrelated
        # statement
        if !own_line
            diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi, name_range,
                "`$action-next` after code has no effect; use `$action-line` to $verb " *
                "diagnostics on this line"; replacement = "$action-line")
            continue
        end
        next_tc = next_tok(tc)
        while next_tc !== nothing && JS.kind(next_tc) in NON_SIGNIFICANT_TOKEN_KINDS
            next_tc = next_tok(next_tc)
        end
        if next_tc === nothing
            diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi, comment_range,
                no_directive_target_message(expect))
            continue
        end
        push!(directives, DiagnosticDirective(
            codes, code_ranges, 0:-1, -1, comment_range, codes_range, expect))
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
    codes_text = m.captures[3]::SubString{String}
    reason = findfirst(DIAGNOSTIC_DIRECTIVE_REASON_REGEX, codes_text)
    if reason !== nothing
        codes_text = SubString(codes_text, 1, prevind(codes_text, first(reason)))
    end
    codes_text = rstrip(codes_text)
    # `m.offsets[3]` is the index of the codes in the comment
    codes_first_byte = first(comment_range) + m.offsets[3] - 1
    codes = String[]
    code_ranges = UnitRange{Int}[]
    has_code = false
    for code_match in eachmatch(DIAGNOSTIC_DIRECTIVE_CODE_REGEX, codes_text)
        has_code = true
        code = code_match.match
        code_first_byte = codes_first_byte + code_match.offset - 1
        code_range = code_first_byte:(code_first_byte + ncodeunits(code) - 1)
        problem = directive_code_problem(code)
        if problem === nothing
            push!(codes, String(code))
            push!(code_ranges, code_range)
        elseif diagnostics !== nothing
            message, replacement = problem
            push_directive_diagnostic!(diagnostics, fi, code_range, message; replacement)
        end
    end
    if !has_code && diagnostics !== nothing
        push_directive_diagnostic!(diagnostics, fi, comment_range,
            "This diagnostic directive lists no diagnostic codes")
    end
    codes_range = codes_first_byte:(codes_first_byte + ncodeunits(codes_text) - 1)
    return codes, code_ranges, codes_range
end

no_directive_target_message(expect::Bool) =
    "No statement or expression follows this `$(expect ? "expect" : "disable")-next` directive"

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
        (; codes, code_ranges, codes_range, expect) = directives[p.index]
        if isempty(target)
            diagnostics === nothing || push_directive_diagnostic!(diagnostics, fi,
                p.comment_range, no_directive_target_message(expect))
            continue
        end
        # a node may end with whitespace that reaches the next line, as a row of a matrix
        # does with the indentation of the next row
        last_byte = last(target)
        while last_byte > p.token_first_byte && is_whitespace_byte(textbuf[last_byte])
            last_byte -= 1
        end
        lines = offset_to_xy(fi, p.token_first_byte).line:offset_to_xy(fi, last_byte).line
        directives[p.index] = DiagnosticDirective(
            codes, code_ranges, lines, p.token_first_byte, p.comment_range, codes_range, expect)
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
    apply_diagnostic_directives(
            diagnostics::Vector{Diagnostic}, fi::Union{FileInfo,SavedFileInfo};
            judged_source::Union{Nothing,String} = nothing,
            judged_codes::Set{String}
        ) -> Vector{Diagnostic}

Remove the diagnostics that the directives of `fi` suppress. `diagnostics` must be the
diagnostics of the text of `fi`. When `judged_source` (`DIAGNOSTIC_SOURCE_LIVE` or
`DIAGNOSTIC_SOURCE_SAVE`) is given, `diagnostics` must be all the diagnostics of that
source, and for each code of the directives that is in `judged_codes`, by default the codes
that the source judges, and that has no diagnostic on the lines of the directive, a
`directive/unfulfilled` diagnostic is added for an `expect-*` directive and a
`directive/unused` one for a `disable-*` directive.
`diagnostics` itself is never modified, and is returned as is when nothing is suppressed or
added.
"""
function apply_diagnostic_directives(
        diagnostics::Vector{Diagnostic}, fi::Union{FileInfo,SavedFileInfo};
        judged_source::Union{Nothing,String} = nothing,
        judged_codes::Set{String} = judged_source == DIAGNOSTIC_SOURCE_LIVE ?
            LIVE_JUDGED_CODES : SAVE_JUDGED_CODES
    )
    judged_source === nothing && isempty(diagnostics) && return diagnostics
    directives = @something parse_diagnostic_directives(fi) return diagnostics
    applied = diagnostics
    if any(d -> is_suppressed_by_directives(d, directives), diagnostics)
        applied = filter(d -> !is_suppressed_by_directives(d, directives), diagnostics)
    end
    judged_source === nothing && return applied
    static_lines = nothing
    for directive in directives
        for (code, code_range) in zip(directive.codes, directive.code_ranges)
            code in judged_codes || continue
            any(d -> d.code == code && d.range.start.line in directive.lines, diagnostics) &&
                continue
            # the branches that `@static` drops depend on the environment
            static_lines = @something static_lines static_macrocall_lines(fi)
            any(lines -> !isempty(intersect(lines, directive.lines)), static_lines) && break
            applied === diagnostics && (applied = copy(diagnostics))
            push!(applied, judged_directive_diagnostic(
                directive, code, code_range, fi, judged_source))
        end
    end
    return applied
end

function judged_directive_diagnostic(
        directive::DiagnosticDirective, code::String, code_range::UnitRange{Int},
        fi::Union{FileInfo,SavedFileInfo}, source::String
    )
    range = byte_range_to_range(code_range, fi)
    if directive.expect
        return Diagnostic(;
            range,
            severity = DiagnosticSeverity.Warning,
            message = "No `$code` diagnostic is reported where this directive expects one",
            source,
            code = DIRECTIVE_UNFULFILLED_CODE,
            codeDescription = diagnostic_code_description(DIRECTIVE_UNFULFILLED_CODE))
    end
    return Diagnostic(;
        range,
        severity = DiagnosticSeverity.Information,
        message = "This directive suppresses no `$code` diagnostic",
        source,
        code = DIRECTIVE_UNUSED_CODE,
        codeDescription = diagnostic_code_description(DIRECTIVE_UNUSED_CODE),
        tags = DiagnosticTag.Ty[DiagnosticTag.Unnecessary])
end

# The 0-based lines of the `@static` macro calls of `fi`. `ps.output` lists the nodes in
# post-order, so the first macro call after the `@static` name that contains it is its call.
function static_macrocall_lines(fi::Union{FileInfo,SavedFileInfo})
    textbuf = fi.parsed_stream.textbuf
    lines = UnitRange{Int}[]
    static_names = UnitRange{Int}[]
    next_byte = 1
    for node in fi.parsed_stream.output
        if !JS.is_non_terminal(node)
            next_byte += Int(node.byte_span)
            continue
        end
        range = (next_byte - Int(node.byte_span)):(next_byte - 1)
        if JS.kind(node) === JS.K"macro_name"
            # `Base.@static` has the macro name `@static`, but `@Base.static` has `@Base.static`
            name = @view textbuf[range]
            (name == b"@static" || name == b"@Base.static") && push!(static_names, range)
        elseif JS.kind(node) === JS.K"macrocall" && !isempty(static_names)
            n = length(static_names)
            filter!(name -> !(first(range) ≤ first(name) && last(name) ≤ last(range)), static_names)
            if length(static_names) < n
                push!(lines, offset_to_xy(fi, first(range)).line:offset_to_xy(fi, last(range)).line)
            end
        end
    end
    return lines
end

function apply_diagnostic_directives!(
        uri2diagnostics::URI2Diagnostics, lookup_file_info;
        judged_source::Union{Nothing,String} = nothing
    )
    for (uri, diagnostics) in uri2diagnostics
        judged_source === nothing && isempty(diagnostics) && continue
        fi = lookup_file_info(uri)
        fi isa FileInfo || fi isa SavedFileInfo || continue
        uri2diagnostics[uri] = apply_diagnostic_directives(diagnostics, fi; judged_source)
    end
    return uri2diagnostics
end
