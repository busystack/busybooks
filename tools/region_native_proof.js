// Runs inside the existing native engine harness, against the application renderer.
(async () => {
    const post = value => window.webkit.messageHandlers.busybooks.postMessage(JSON.stringify(value))
    const events = []
    window.busybooksProbe = event => events.push(event)
    const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
    const poll = async (test, message) => {
        for (let i = 0; i < 100; i++) {
            const value = test()
            if (value) return value
            await wait(25)
        }
        throw Error(message)
    }
    const assert = (value, message) => { if (!value) throw Error(message) }
    const geometry = node => {
        const {left, top, width, height} = node.getBoundingClientRect()
        return [left, top, width, height]
    }
    const view = document.querySelector('foliate-view')
    const mark = () => document.querySelector('.visual-region-mark')
    let annotation = window.nativeSavedProof?.annotations?.[0]
    if (annotation) {
        await poll(mark, 'Restored annotation did not paint after reopening')
    } else {
        const rotatedPage = document.querySelectorAll('.pdf-page').length === 8 ? 2 : null
        if (rotatedPage != null) {
            await busybooks.dispatch({action:'goto',anchor:{page:rotatedPage}})
            await poll(() => document.querySelector('.pdf-page[data-index="2"] canvas'),
                'Mixed PDF fixture did not render its rotated page')
        }
        const start = async () => {
            await busybooks.dispatch({action: 'beginRegion', request: 24})
            return document.querySelector('.visual-region-picker')
        }
        let picker = await start()
        if (!picker && view) {
            for (let index = 0; !picker && index < view.book.sections.length; index++) {
                await view.goTo(index)
                for (const part of busybooks.contents()) {
                    for (const img of part.doc.querySelectorAll('img')) await img.decode().catch(() => {})
                }
                picker = await start()
            }
        }
        assert(picker, 'No selectable page or illustration in fixture')
        const preview = geometry(picker.querySelector('.visual-region-selection'))
        picker.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', bubbles: true}))
        const selection = await poll(() => events.find(e => e.type === 'regionSelected' && e.request === 24),
            'Keyboard confirmation did not emit a region anchor')
        if (rotatedPage != null) assert(selection.anchor.page === rotatedPage, 'Region missed the rotated PDF page')
        annotation = {id: 'annotation-region-native', annotationKind: 'region',
            anchor: selection.anchor, color: 'blue', text: '', reference: selection.reference ?? ''}
        await busybooks.dispatch({action: 'annotations', value: [annotation]})
        const painted = geometry(await poll(mark, 'Saved annotation did not paint'))
        assert(painted.every((value, i) => Math.abs(value - preview[i]) <= 2),
            `Saved geometry differs from selection: ${JSON.stringify({painted, preview})}`)
        const position = [...events].reverse().find(e => e.type === 'location')?.anchor
        const {page, cfi, index, section, format} = selection.anchor
        const anchor = page != null ? position ?? {page} :
            format === 'fb2' ? {kind:'fb2',version:1,cfi,index,section} : {cfi,index}
        post({type:'formatSaved',anchor,annotations:[annotation]})
    }
    const before = geometry(await poll(mark, 'Annotation unavailable before resize'))
    post({type: 'formatResize'})
    await poll(() => innerWidth < 900, 'The native window did not resize')
    await wait(200)
    await busybooks.dispatch({action:'goto',anchor:annotation.anchor,request:25})
    const navigation = await poll(() => events.find(e => e.type === 'navigationResult' && e.request === 25),
        'Annotation navigation was not acknowledged')
    assert(!navigation.message, navigation.message)
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    const after = geometry(await poll(mark, 'Region unavailable after resizing and navigation'))
    assert(after[2] > 1 && after[3] > 1, 'Region is empty after resize')
    await busybooks.dispatch({action:'activateAnnotation',id:annotation.id})
    const activation = await poll(() => events.find(e => e.type === 'annotation' && e.id === annotation.id),
        'Visible region did not provide its activation bounds')
    const actual = [activation.rect.x,activation.rect.y,activation.rect.width,activation.rect.height]
    assert(after.every((value, i) => Math.abs(value - actual[i]) <= 2),
        `Activation bounds differ from the actual painted region: ${JSON.stringify({after,actual})}`)
    post({type:'formatProof',passed:true,kind:annotation.anchor.kind,before,after,
        restored:!!window.nativeSavedProof,anchor:annotation.anchor})
})().catch(error => window.webkit.messageHandlers.busybooks.postMessage(JSON.stringify({
    type:'formatProof',passed:false,message:String(error),stack:error.stack,
})))
