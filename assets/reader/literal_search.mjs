// The application search contract is Unicode, case-insensitive literal
// substring matching. ECMAScript Unicode simple case folding agrees with
// Dart's RegExp(unicode: true, caseSensitive: false). Do not lowercase or
// normalize publication text: these offsets always refer to the original.
export function* literalRanges(text, query) {
    if (!query) return
    const escaped = query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
    const expression = new RegExp(escaped, 'giu')
    for (const match of text.matchAll(expression))
        yield { start: match.index, end: match.index + match[0].length }
}

export function excerptParts(text, { start, end }, context = 60, breaks) {
    // Avoid bisecting a supplementary character when clipping the context.
    const safe = offset => offset > 0 && offset < text.length
        && /[\uD800-\uDBFF]/.test(text[offset - 1])
        && /[\uDC00-\uDFFF]/.test(text[offset]) ? offset - 1 : offset
    const before = safe(Math.max(0, start - context)), after = safe(Math.min(text.length, end + context))
    // Separate adjacent blocks only in the visible context. Keep the match
    // and the source string byte-for-byte intact for range and CFI creation.
    const contextSlice = (from, to) => {
        if (!breaks?.size) return text.slice(from, to)
        let result = '', last = from
        for (let i = Math.max(before + 1, from); i <= to && i < after; i++) {
            if (breaks.has(i) && !/\s/.test(text[i - 1]) && !/\s/.test(text[i])) {
                result += text.slice(last, i) + ' '
                last = i
            }
        }
        return result + text.slice(last, to)
    }
    return { pre: (before ? '…' : '') + contextSlice(before, start),
        match: text.slice(start, end), post: contextSlice(end, after) + (after < text.length ? '…' : '') }
}

// Foliate's walker visits elements as well as text. Record structural
// boundaries in that same pass, without reading layout or modifying the DOM.
export function publicationMatches(doc, query, walk) {
    const breaks = new Set()
    let offset = 0, lineBreak = false, block
    const filter = node => {
        if (node.nodeType === 1) {
            const name = node.localName.toLowerCase()
            if (name === 'style' || name === 'script') return NodeFilter.FILTER_REJECT
            if (name === 'br' || name === 'hr') lineBreak = true
            return NodeFilter.FILTER_SKIP
        }
        if (node.length) {
            const current = node.parentElement?.closest(
                'p,h1,h2,h3,h4,h5,h6,li,dt,dd,td,th,div,section,article,blockquote,pre,figcaption')
            if (offset && (lineBreak || current !== block)) breaks.add(offset)
            block = current
            lineBreak = false
            offset += node.length
        }
        return NodeFilter.FILTER_ACCEPT
    }
    return walk(doc, (strings, makeRange) =>
        literalTextMatches(strings, query, makeRange, breaks), filter)
}

// Foliate's text walker supplies text nodes and a range factory. Joining the
// logical text lets literal phrases span inline markup without searching XML.
export function* literalTextMatches(strings, query, makeRange, breaks) {
    if (!strings.length || !query) return
    const text = strings.join(''), boundaries = [0]
    for (const string of strings) boundaries.push(boundaries.at(-1) + string.length)
    function position(offset, end) {
        let lo = 0, hi = strings.length - 1
        while (lo < hi) {
            const mid = (lo + hi) >>> 1
            if (end ? boundaries[mid + 1] < offset : boundaries[mid + 1] <= offset) lo = mid + 1
            else hi = mid
        }
        return [lo, offset - boundaries[lo]]
    }
    for (const match of literalRanges(text, query)) {
        const [startIndex, startOffset] = position(match.start, false)
        const [endIndex, endOffset] = position(match.end, true)
        // The reader counts every occurrence but asks only for the visible
        // window's excerpts. Avoid formatting the rest of a dense chapter.
        yield { range: makeRange(startIndex, startOffset, endIndex, endOffset),
            get excerptParts() { return excerptParts(text, match, 60, breaks) } }
    }
}
