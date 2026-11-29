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
    const drag=(left,top,right,bottom)=>post({type:'formatAnnotationInput',
        x:Math.round(left),y:Math.round(top),endX:Math.round(right),endY:Math.round(bottom)})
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
        post({type:'formatAnnotationInput',key:'Escape'})
        await poll(()=>!document.querySelector('.visual-region-picker'),
            'Native Escape did not release the selection layer')
        assert(!events.some(e=>e.type==='regionSelected'&&e.request===24),
            'Cancelling the region created an annotation')
        picker = await start()
        assert(picker, 'Region selection could not restart after Escape')
        const [left,top,width,height] = geometry(picker.querySelector('.visual-region-selection'))
        const x=Math.round(left+width*.15), y=Math.round(top+height*.15)
        const endX=Math.round(left+width*.85), endY=Math.round(top+height*.85)
        const preview=[x,y,endX-x,endY-y]
        drag(x,y,endX,endY)
        const selection = await poll(() => events.find(e => e.type === 'regionSelected' && e.request === 24),
            'Native pointer selection did not emit a region anchor')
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
        const saved=[annotation]
        if(view&&format==='epub'){
            const missingCfi=cfi.split(/[!)]/)[0]+'!/4/20000)'
            saved.push({id:'annotation-unresolved-highlight',annotationKind:'highlight',
                anchor:{cfi:missingCfi,index},color:'yellow',text:'Unavailable fixture passage',reference:''})
        }
        post({type:'formatSaved',anchor,annotations:saved})
    }
    const before = geometry(await poll(mark, 'Annotation unavailable before resize'))
    const pdfPage = () => document.querySelector(`.pdf-page[data-index="${annotation.anchor.page}"]`)
    const previousPage = pdfPage()
    post({type: 'formatResize'})
    await poll(() => innerWidth < 900, 'The native window did not resize')
    if (previousPage) {
        await poll(() => {
            const current = pdfPage()
            return current !== previousPage && current?.querySelector('canvas')
        }, 'The resized PDF did not replace and render its original page')
    } else {
        await wait(200)
    }
    await busybooks.dispatch({action:'goto',anchor:annotation.anchor,request:25})
    const navigation = await poll(() => events.find(e => e.type === 'navigationResult' && e.request === 25),
        'Annotation navigation was not acknowledged')
    assert(!navigation.message, navigation.message)
    await busybooks.dispatch({action:'activateAnnotation',id:annotation.id,request:26})
    const activation = await poll(() => events.find(e => e.type === 'annotationResult' && e.request === 26),
        'Visible region did not provide its activation bounds')
    assert(activation.outcome === 'activated', 'Region activation did not succeed')
    // The native popup subscribes after opening. A PDF refit can finish after
    // the initial activation response and publish a more recent rectangle.
    await busybooks.dispatch({action:'watchAnnotation',activation:activation.activation})
    const after = await poll(() => {
        const node = mark()
        if (!node) return null
        const latest = events.findLast(e => e.type === 'annotationGeometry' &&
            e.id === annotation.id && e.activation === activation.activation) ?? activation
        const rect = latest.rect
        if (!rect) return null
        const actual = [rect.x,rect.y,rect.width,rect.height]
        const painted = geometry(node)
        return painted[2] > 1 && painted[3] > 1 &&
            painted.every((value, i) => Math.abs(value - actual[i]) <= 2) ? painted : null
    }, 'Native popup geometry did not converge with the actual painted region')
    await busybooks.dispatch({action:'unwatchAnnotation',activation:activation.activation})
    const overlap={...annotation,id:'annotation-overlap',hasNote:true}
    await busybooks.dispatch({action:'annotations',value:[annotation,overlap]})
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
    const indicator=id=>document.querySelector(`.annotation-indicator[data-annotation-id="${id}"]`)
    const first=await poll(()=>indicator(annotation.id),'A region without a note needs an indicator')
    const second=await poll(()=>indicator(overlap.id),'An overlapping region needs its own indicator')
    for(const button of [first,second]){
        const [x,y,w,h]=geometry(button)
        assert(document.elementFromPoint(x+w/2,y+h/2)===button, 'Each overlapping region has a distinct browser hit target')
        assert(button.getAttribute('aria-label'),'Region indicator needs an accessible name')
    }
    const [x,y,w,h]=geometry(mark())
    assert(!document.elementFromPoint(x+w/2,y+h/2)?.matches('.visual-region-mark'),
        'The region interior must not intercept the document hit test')
    const [bx,by,bw,bh]=geometry(first)
    post({type:'formatAnnotationInput',x:Math.floor(bx+bw/2),y:Math.floor(by+bh/2)})
    await poll(()=>events.find(e=>e.type==='annotation'&&e.id===annotation.id),
        'Native pointer click did not open the note-less region')
    second.focus({preventScroll:true})
    post({type:'formatAnnotationInput',key:'Return'})
    await poll(()=>events.find(e=>e.type==='annotation'&&e.id===overlap.id),
        'Native keyboard activation did not open the overlapping region')
    const checks=['native-region-click','native-region-keyboard','overlap-hit-targets']
    if(!window.nativeSavedProof) checks.push('native-selection-cancel-and-drag')
    const unavailable=window.nativeSavedProof?.annotations?.find(a=>a.id==='annotation-unresolved-highlight')
    if(unavailable){
        await busybooks.dispatch({action:'annotations',value:[annotation,unavailable]})
        await busybooks.dispatch({action:'activateAnnotation',id:unavailable.id,request:31})
        const result=await poll(()=>events.find(e=>e.type==='annotationResult'&&e.request===31),
            'The unavailable highlight did not return a terminal result')
        assert(result.outcome==='unresolved','Invalid CFI did not resolve to an unavailable highlight')
        assert(mark(),'The saved region disappeared because a different annotation was unavailable')
        checks.push('unresolved-highlight-does-not-block-publication')
        await busybooks.dispatch({action:'goto',anchor:annotation.anchor})
    }
    const textSpan=[...document.querySelectorAll('.textLayer span')].find(span=>{
        const rect=span.getBoundingClientRect()
        return rect.width>60&&rect.top>12&&rect.right<innerWidth-8&&rect.bottom<innerHeight-12
    })
    if(textSpan){
        const r=textSpan.getBoundingClientRect()
        await busybooks.dispatch({action:'beginRegion',request:29})
        drag(r.left-3,r.top-2,r.left+r.width*.45,r.bottom+2)
        const captured=await poll(()=>events.find(e=>e.type==='regionSelected'&&e.request===29),
            'Native drag did not create a region over PDF text')
        const textRegion={...annotation,id:'annotation-text-overlap',anchor:captured.anchor}
        await busybooks.dispatch({action:'annotations',value:[textRegion]})
        await poll(()=>document.querySelector('.visual-region-mark[data-id="annotation-text-overlap"]'),
            'Region did not paint over PDF text')
        drag(r.left+4,r.top+r.height/2,r.left+r.width*.8,r.top+r.height/2)
        await poll(()=>document.getSelection()?.toString().trim(),
            'Native selection did not start inside and cross the PDF region')
        checks.push('native-PDF-selection-across-region')
        document.getSelection()?.removeAllRanges()
    }
    const pdfLink=[...document.querySelectorAll('.pdf-link')].find(link=>{
        const rect=link.getBoundingClientRect()
        return rect.width>40&&rect.height>18&&rect.top>14&&rect.bottom<innerHeight-10&&
            rect.left>4&&rect.right<innerWidth-4
    })
    if(pdfLink){
        const r=pdfLink.getBoundingClientRect(), middleX=r.left+r.width/2, middleY=r.top+r.height/2
        await busybooks.dispatch({action:'beginRegion',request:30})
        drag(middleX-16,middleY-7,middleX+16,middleY+7)
        const captured=await poll(()=>events.find(e=>e.type==='regionSelected'&&e.request===30),
            'Native drag did not create a region over a PDF link')
        await busybooks.dispatch({action:'annotations',value:[{
            ...annotation,id:'annotation-link-overlap',anchor:captured.anchor,
        }]})
        await poll(()=>document.querySelector('.visual-region-mark[data-id="annotation-link-overlap"]'),
            'Region did not paint over the PDF link')
        const offset=events.length
        post({type:'formatAnnotationInput',x:Math.round(middleX),y:Math.round(middleY)})
        await poll(()=>events.slice(offset).some(e=>e.type==='navigationJump'||e.type==='external'),
            'PDF link under a region did not receive the native click')
        await busybooks.dispatch({action:'goto',anchor:annotation.anchor})
        checks.push('native-PDF-link-through-region')
    }
    if(view&&annotation.anchor.kind==='illustration-region'){
        const part=busybooks.contents().find(part=>part.index===annotation.anchor.index)
        const frame=part.doc.defaultView.frameElement
        const rendered=frame.getBoundingClientRect()
        const localX=(x+w/2-rendered.left)*frame.clientWidth/rendered.width
        const localY=(y+h/2-rendered.top)*frame.clientHeight/rendered.height
        const link=part.doc.createElement('a')
        const href='https://example.invalid/busybooks-region-link-fixture'
        link.href=href
        link.textContent='Fixture link'
        Object.assign(link.style,{position:'fixed',left:`${localX-12}px`,top:`${localY-10}px`,
            width:'24px',height:'20px',zIndex:'1000'})
        part.doc.body.append(link)
        post({type:'formatAnnotationInput',x:Math.round(x+w/2),y:Math.round(y+h/2)})
        await poll(()=>events.find(e=>e.type==='external'&&e.url===href),
            'Publication link under a region did not receive the native click')
        link.remove()
        checks.push('native-illustration-link-through-region')
    }
    await busybooks.dispatch({action:'activateAnnotation',id:'missing-annotation',request:27})
    assert(events.find(e=>e.type==='annotationResult'&&e.request===27)?.outcome==='deleted',
        'Missing annotation must receive a terminal result')
    const anchor=annotation.anchor
    const broken=anchor.kind==='pdf-region'?{...anchor,pageBox:[1,...anchor.pageBox.slice(1)]}
        :anchor.kind==='fixed-region'?{...anchor,spineItem:'missing-spine'}
        :{...anchor,elementPath:[1000000]}
    await busybooks.dispatch({action:'annotations',value:[{...annotation,anchor:broken}]})
    await busybooks.dispatch({action:'activateAnnotation',id:annotation.id,request:28})
    assert(events.find(e=>e.type==='annotationResult'&&e.request===28)?.outcome==='unresolved',
        'An incompatible page or missing illustration must receive an unresolved result')
    post({type:'formatProof',passed:true,kind:annotation.anchor.kind,before,after,checks,
        restored:!!window.nativeSavedProof,anchor:annotation.anchor})
})().catch(error => window.webkit.messageHandlers.busybooks.postMessage(JSON.stringify({
    type:'formatProof',passed:false,message:String(error),stack:error.stack,
})))
