// Appended to the end of the first-party bootstrap in the isolated test copy.
// No engine changes or replacement of Web APIs. Use real rendered documents.
;(() => {
    const session = new URL(location.href).searchParams.get('session')
    const send = data => window.webkit.messageHandlers.busybooks.postMessage(
        JSON.stringify({ type: 'qualification', session, ...data }))
    const delay = ms => new Promise(resolve => setTimeout(resolve, ms))

    async function isolation() {
        const violations = new Set()
        document.addEventListener('securitypolicyviolation', event => {
            if (event.blockedURI.startsWith('https:')) violations.add(event.effectiveDirective)
        })
        const remote = 'https://busybooks.invalid/denied'
        const blocked = async url => {
            try { return !(await fetch(url)).ok } catch { return true }
        }
        const denied = {}
        for (const name of ['settings.json','reading-data.sqlite','embedded.mobileprovision',
                'book/' + '0'.repeat(64), 'busybooks://other/book-index',remote]) {
            denied[name] = await blocked(name)
        }
        for (const tag of ['img', 'script', 'link', 'iframe']) {
            const node = document.createElement(tag)
            if (tag === 'link') { node.rel = 'stylesheet'; node.href = remote }
            else node.src = remote
            node.hidden = true
            document.body.append(node)
        }
        try { await new FontFace('OfflineProbe', 'url(' + remote + ')').load() }
        catch { /* The CSP violation event is the evidence. */ }
        await delay(180)
        send({denied, violations: [...violations].sort()})
    }

    async function inspect() {
        await delay(150)
        const part = window.busybooks.contents()?.[0]
        const source = part?.doc?.body ?? document.querySelector('.textLayer')
        const canvas = document.querySelector('canvas')
        send({streamIterator: typeof ReadableStream.prototype[Symbol.asyncIterator], mapInsert: typeof Map.prototype.getOrInsertComputed, chars: source?.textContent.length ?? 0,
            canvas: canvas && [canvas.width, canvas.height], frames: window.busybooks.contents()?.length})
        if (source) {
            const doc = source.ownerDocument
            const walker = doc.createTreeWalker(source, NodeFilter.SHOW_TEXT)
            for (let text; (text = walker.nextNode());) {
                if (text.data.trim().length < 5) continue
                const range = doc.createRange()
                range.setStart(text, 0)
                range.setEnd(text, Math.min(text.length, 14))
                const box = range.getBoundingClientRect()
                if (box.width <= 0 || box.height <= 0) continue
                const selection = doc.getSelection()
                selection.removeAllRanges()
                selection.addRange(range)
                send({selection: selection.toString(), box: [box.x, box.y, box.width, box.height]})
                break
            }
        }
        await isolation()
    }
    window.busybooksProbe = event => {
        if (event.type === 'opened') inspect().catch(error => send({failure: String(error)}))
    }
})()
