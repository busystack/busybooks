// BusyBooks content adapter. Application UI, persistence and commands stay in Flutter.
import './vendor/foliate/view.js'
import { textWalker } from './vendor/foliate/text-walker.js'
import { literalRanges, publicationMatches, excerptParts } from './literal_search.mjs'
import { fitScale, validPage, cssColor } from './reading_geometry.mjs'
import { isTextInput, publicationKey, isNavigationKey, extendSelection, publicationTabTarget } from './publication_keys.mjs'
import { noTypography, reflowableTypography, createLocalFont, prepareLocalFont, installLocalFont, typographyCSS, protectSpecializedFonts, applyFontFamily, validateTypographyUpdate, TypographyWork } from './typography.mjs'
import * as CFI from './vendor/foliate/epubcfi.js'
import { makePreparedFB2 } from './prepared_book.mjs'
import { box,intersection,toAbsolute,toRelative,pdfRegion,renderedPdfRegion,structuralPath,structuralElement,fittedArtwork,regionIndicatorPosition,touchIndicatorPosition } from './region_geometry.mjs'
import { makeComicBook, comicAnchor, normalizedRegion, decodeComicImage } from './comic_book.mjs'
import { makeEpubBook } from './epub_integration.mjs'
import { FixedLayoutIntegration, readerContents } from './fixed_layout_integration.mjs'
import { PdfSelectionMemory, pageTextContent } from './pdf_selection.mjs'
import { Overlayer } from './vendor/foliate/overlayer.js'
import * as pdfjs from './vendor/pdfjs/pdf.mjs'
pdfjs.GlobalWorkerOptions.workerSrc = new URL('./vendor/pdfjs/pdf.worker.mjs', import.meta.url).href
const content = document.querySelector('#content')
const session = new URL(window.location.href).searchParams.get('session') ?? 'probe'
const bridgePayloadCharacters=16*1024*1024,bridgeChunkCharacters=32*1024
let bridgeRevision=0,commandTransfer=null,commandRevision=-1
function postBridge(json){
    if(window.webkit?.messageHandlers?.busybooks)window.webkit.messageHandlers.busybooks.postMessage(json)
    else window.chrome?.webview?.postMessage(json)
}
function emit(type,data={}){
    const message={type,session,...data},json=JSON.stringify(message)
    if(json.length>bridgePayloadCharacters){postBridge(JSON.stringify({type:'bridgeError',session,direction:'event',message:'Reader bridge payload limit exceeded'}));return false}
    if(utf8Length(json)<=131072)postBridge(json)
    else {
        const revision=++bridgeRevision
        for(let offset=0;offset<json.length;offset+=bridgeChunkCharacters){
            const end=Math.min(json.length,offset+bridgeChunkCharacters)
            postBridge(JSON.stringify({type:'bridgeChunk',session,bridgeRevision:revision,offset,total:json.length,chunk:json.slice(offset,end),complete:end===json.length}))
        }
    }
    if(window.busybooksProbe)window.busybooksProbe(message)
    return true
}
function receiveCommand(frame){
    if(frame.action!=='bridgeChunk'){
        if(commandTransfer){commandTransfer=null;throw Error('Incomplete reader bridge transfer')}
        return frame
    }
    const {bridgeRevision:revision,offset,total,chunk,complete}=frame
    const invalid=()=>{commandTransfer=null;throw Error('Invalid reader bridge transfer')}
    if(!Number.isSafeInteger(revision)||revision<0||!Number.isSafeInteger(offset)||!Number.isSafeInteger(total)||
        total<1||total>bridgePayloadCharacters||typeof chunk!=='string'||!chunk.length||chunk.length>bridgeChunkCharacters||typeof complete!=='boolean')invalid()
    if(revision<commandRevision||revision===commandRevision&&!commandTransfer)return null
    if(offset===0){if(revision<=commandRevision||commandTransfer)invalid();commandRevision=revision;commandTransfer={revision,total,size:0,chunks:[]}}
    const transfer=commandTransfer
    if(!transfer||revision!==transfer.revision||offset!==transfer.size||total!==transfer.total||transfer.size+chunk.length>total)invalid()
    transfer.chunks.push(chunk);transfer.size+=chunk.length
    if(complete!==(transfer.size===total))invalid()
    if(!complete)return null
    commandTransfer=null
    const command=JSON.parse(transfer.chunks.join(''))
    if(command.session!==session||command.action==='bridgeChunk')invalid()
    return command
}
let strings={}, chrome={}, spokenAnchor=null, currentRange=null, view, pdf, prefs = {}, location = {}, selection = null, annotations = [], pages = [], labels = []
const fixedContents=new WeakMap()
const observedComicRenderers=new WeakSet()
let fixedLayout=null
function getContents(publication=view){return readerContents(publication,fixedContents)}
function configureFixedRenderer(renderer){
    if(!isComic()||observedComicRenderers.has(renderer))return
    observedComicRenderers.add(renderer)
    const publication=view
    renderer.addEventListener('scroll',()=>{
        clearTimeout(window.comicScrollTimer)
        window.comicScrollTimer=setTimeout(()=>{
            if(view!==publication||view.renderer!==renderer||fixedLayout?.busy)return
            captureComicLocation();reportLocation(location)
        },200)
    },{passive:true})
}
let noteView=null,noteGeneration=0,cacheFailureReported=false
let typography=noTypography,localFont={family:'serif',faces:[]},fontSignature='',lastEpubRelocation=null,pinnedTypographyLocation=null
const typographyWork=new TypographyWork()
let appearanceOperation=Promise.resolve(),selectionOwners=new WeakMap(),selectionIntent=null,selectionRevision=0,selectedDocument=null
let annotationOperation=Promise.resolve(),annotationRevision=-1,annotationTransfer=null
function receiveAnnotations(command){
    const revision=command.revision??annotationRevision+1
    if(revision<annotationRevision)return
    let value=command.value
    if(typeof command.chunk==='string'){
        if(command.offset===0){annotationRevision=revision;annotationTransfer={revision,size:0,chunks:[]}}
        const transfer=annotationTransfer
        if(!transfer||transfer.revision!==revision)return
        if(command.offset!==transfer.size)throw Error('Incomplete annotation transfer')
        transfer.chunks.push(command.chunk);transfer.size+=command.chunk.length
        if(!command.complete)return
        value=JSON.parse(transfer.chunks.join(''))
    }
    if(!Array.isArray(value))throw Error('Invalid annotation snapshot')
    annotationRevision=revision;annotationTransfer=null
    const operation=annotationOperation.catch(()=>{}).then(async()=>{
        if(revision!==annotationRevision)return
        if(view)for(const a of annotations)if(a.anchor?.cfi&&a.annotationKind==='highlight'){
            for(const part of getContents(view))part.overlayer?.remove(a.anchor.cfi)
        }
        annotations=value
        scheduleVisualRegions()
        if(view){await paintEpub();if(noteView)await paintNote()}else if(pdf)paintPdf()
    })
    annotationOperation=operation;return operation
}
let annotationActivation=0,annotationTarget=null,annotationGeometryTimer=null
function annotationBounds(box,doc=document){
    if(!box?.width||!box.height)return null
    const frame=doc.defaultView?.frameElement,frameBox=frame?.getBoundingClientRect()
    if(doc!==document&&!frameBox)return null
    const sx=frameBox&&frame.clientWidth?frameBox.width/frame.clientWidth:1
    const sy=frameBox&&frame.clientHeight?frameBox.height/frame.clientHeight:1
    const x=(frameBox?.left??0)+box.left*sx,y=(frameBox?.top??0)+box.top*sy
    const clippedX=Math.max(x,frameBox?.left??0,0),clippedY=Math.max(y,frameBox?.top??0,0)
    const width=Math.min(x+box.width*sx,frameBox?.right??Infinity,content.clientWidth)-clippedX
    const height=Math.min(y+box.height*sy,frameBox?.bottom??Infinity,content.clientHeight)-clippedY
    return width>0&&height>0?{x:clippedX,y:clippedY,width,height}:null
}
function stopAnnotationGeometry(activation){
    if(activation!=null&&annotationTarget?.activation!==activation)return
    clearTimeout(annotationGeometryTimer)
    annotationGeometryTimer=null
    annotationTarget=null
}
function activateAnnotation(id,measure,report=true){
    if(!annotations.some(a=>a.id===id))return
    const rect=measure()
    if(!rect)return
    stopAnnotationGeometry()
    const activation=++annotationActivation
    annotationTarget={id,activation,measure,rect:JSON.stringify(rect)}
    const result={id,activation,rect}
    if(report)emit('annotation',result)
    return result
}
function annotationTap(event){
    // A highlight can span a link. Let the publication or footnote handler
    // own that tap, including taps on descendants of the anchor. The margin
    // marker and sidebar still expose the entire highlight.
    return event.isTrusted&&!(strings.confirmRegion&&event.target?.closest?.('a[href]'))
}
function activateTextAnnotation(cfi,range,doc,event){
    if(!annotationTap(event))return
    const annotation=annotations.find(a=>a.annotationKind==='highlight'&&a.anchor?.cfi===cfi)
    if(!annotation||!range)return
    const boxes=[...range.getClientRects()]
    const hit=boxes.findIndex(r=>event.clientX>=r.left&&event.clientX<=r.right&&event.clientY>=r.top&&event.clientY<=r.bottom)
    activateAnnotation(annotation.id,()=>{
        if(!range.startContainer.isConnected)return null
        const boxes=[...range.getClientRects()]
        return annotationBounds(boxes[hit],doc)??boxes.map(box=>annotationBounds(box,doc)).find(Boolean)??null
    })
}
function followAnnotationGeometry(activation){
    const target=annotationTarget
    if(!target||target.activation!==activation)return
    clearTimeout(annotationGeometryTimer)
    const update=()=>{
        if(annotationTarget!==target)return
        const rect=annotations.some(a=>a.id===target.id)?target.measure():null
        const encoded=JSON.stringify(rect)
        if(encoded!==target.rect){
            target.rect=encoded
            emit('annotationGeometry',{id:target.id,activation,rect})
        }
        if(rect)annotationGeometryTimer=setTimeout(update,80)
        else stopAnnotationGeometry(activation)
    }
    update()
}
function userNavigation(event){
    pendingHandle=null
    typographyWork.navigate();pinnedTypographyLocation=null
    selectionIntent=null
    ++selectionRevision
    clearTimeout(selectionTimer)
    if(event?.type==='pointerdown'||event?.type==='touchstart')selectionOwners.delete(event.currentTarget?.ownerDocument??event.currentTarget)
}
const focusDocuments=new WeakSet()
function observePublicationFocus(doc,publication=null){
    if(focusDocuments.has(doc))return
    focusDocuments.add(doc)
    const report=event=>{
        if(event.isTrusted!==true)return
        if(publication){
            if(publication!==view||!getContents(publication).some(part=>part.doc===doc))return
        }else if(!view&&!pdf)return
        else if(!content.contains(event.target)&&!event.target.closest?.('dialog'))return
        emit('contentFocus',{source:event.type==='pointerdown'?'pointer':'focus'})
    }
    doc.addEventListener('pointerdown',report,{capture:true,passive:true})
    doc.addEventListener('focusin',report,{capture:true})
}
function reportEpubLocation(data){
    lastEpubRelocation=data
    if(typographyWork.active&&typographyWork.canRestore(typographyWork.active))return
    const pin=pinnedTypographyLocation
    reportLocation(pin&&pin.view===view?{...data,anchor:pin.anchor,progress:pin.progress}:data)
}
let activeFormat='epub',navigationTail=Promise.resolve(),regionSelection=null
const isComic=()=>activeFormat==='cbz'||activeFormat==='cbr'
function textAnchor(cfi,index){
    const resolved=index??view.resolveCFI(cfi)?.index
    if(activeFormat==='fb2'){
        const section=view.book.sections[resolved];if(!section)throw Error('Invalid FB2 section')
        return {kind:'fb2',version:1,section:section.identity,index:resolved,cfi}
    }
    return {cfi,...(index!=null?{index}:{} )}
}
let generation = 0, history = [], historyIndex = -1
const colors = { yellow: '#f5d547', green: '#70c77d', blue: '#6ab7ed', pink: '#e997ba' }
let selectionTimer, navigatingPage=null, layingOut=false
function selectionRect(range, doc=document) {
    const frame=doc.defaultView?.frameElement,parent=frame?.getBoundingClientRect()
    const sx=parent&&frame.clientWidth?parent.width/frame.clientWidth:1,sy=parent&&frame.clientHeight?parent.height/frame.clientHeight:1
    const rects=[...range.getClientRects()].map(r=>({left:(parent?.left??0)+r.left*sx,top:(parent?.top??0)+r.top*sy,right:(parent?.left??0)+r.right*sx,bottom:(parent?.top??0)+r.bottom*sy}))
    const rect=rects.filter(r=>r.right>0&&r.bottom>0&&r.left<content.clientWidth&&r.top<content.clientHeight).at(-1)??{left:0,top:0,right:1,bottom:1}
    const x=Math.max(0,rect.left),y=Math.max(0,rect.top)
    return {x,y,width:Math.max(1,Math.min(content.clientWidth,rect.right)-x),height:Math.max(1,Math.min(content.clientHeight,rect.bottom)-y)}
}
// DOM Ranges are live. Keep immutable endpoint values so moving one handle
// of the same Range object immediately transfers ownership back to the user.
function ownRange(doc,range,programmatic){
    const {startContainer,startOffset,endContainer,endOffset}=range
    selectionOwners.set(doc,{startContainer,startOffset,endContainer,endOffset,programmatic})
}
function sameEndpoints(a,b){
    return a&&b&&a.startContainer===b.startContainer&&a.startOffset===b.startOffset&&
        a.endContainer===b.endContainer&&a.endOffset===b.endOffset
}
function rangeOrigin(doc,range,index){
    const intent=selectionIntent
    if(intent&&intent.view===view&&intent.index===index&&intent.revision===selectionRevision){
        if(sameEndpoints(range,intent.anchor(doc)))return true
    }
    const owner=selectionOwners.get(doc)
    return !!sameEndpoints(owner,range)&&owner.programmatic===true
}
// iPad WebKit can consume every move on a selection handle in an iframe
// and send a compatibility click at the original point instead. Arm a single
// release only for a touch at an endpoint. Never replace a native range edit.
let pendingHandle=null,handleRequest=0
function beginHandle(doc,touch){
    if(!touch)return
    const range=doc.getSelection().getRangeAt(0)
    const boxes=[...range.getClientRects()].filter(r=>r.width&&r.height)
    if(!boxes.length)return
    const a=boxes[0],b=boxes.at(-1),x=touch.clientX,y=touch.clientY
    const style=doc.defaultView.getComputedStyle(range.startContainer.parentElement)
    if(style.writingMode!=='horizontal-tb')return
    const rtl=style.direction==='rtl'
    const left=rtl?a.right:a.left,right=rtl?b.left:b.right
    const first=Math.hypot(x-left,y-a.top),last=Math.hypot(x-right,y-b.bottom)
    if(Math.min(first,last)>18)return
    const start=first<last,box=start?a:b,request=++handleRequest
    const {startContainer,startOffset,endContainer,endOffset}=range
    pendingHandle={doc,request,start,box,edge:start?left:right,owner:selection,
        revision:selectionRevision,geometry:selectionGeometryRevision,view,
        startContainer,startOffset,endContainer,endOffset}
    emit('selectionHandle',{request})
    return {x,y}
}
function finishHandle({request,dx,dy}){
    const drag=pendingHandle
    if(!drag||request!==drag.request)return
    pendingHandle=null
    const {doc,box,start}=drag
    if(view!==drag.view||selection!==drag.owner||selectedDocument!==doc||
        selectionRevision!==drag.revision||selectionGeometryRevision!==drag.geometry||
        !Number.isFinite(dx)||!Number.isFinite(dy)||Math.hypot(dx,dy)<8||
        !drag.startContainer.isConnected||!drag.endContainer.isConnected)return
    const value=doc.getSelection()
    if(!value?.rangeCount||!sameEndpoints(drag,value.getRangeAt(0)))return
    const x=drag.edge+dx,y=box.top+box.height/2+(Math.abs(dy)<box.height?0:dy)
    const caret=doc.caretPositionFromPoint?.(x,y)
    const fallback=caret?null:doc.caretRangeFromPoint?.(x,y)
    const node=caret?.offsetNode??fallback?.startContainer,offset=caret?.offset??fallback?.startOffset
    const fixed=start?drag.endContainer:drag.startContainer,at=start?drag.endOffset:drag.startOffset
    if(node?.nodeType!==3||node.ownerDocument!==doc||!node.isConnected||
        (node===fixed&&offset===at))return
    value.setBaseAndExtent(fixed,at,node,offset)
}
// The paginated renderer normally cancels single-finger touchmove and snaps
// on touchend. Keep those events out of its swipe handlers during native
// selection. Passive capture leaves WebKit's default handle drag intact.
function protectSelectionDrag(doc,publication){
    if(!strings.confirmRegion||publication.isFixedLayout)return
    let dragging=false,handle=null
    const active=()=>{
        if(selectedDocument!==doc||!selection||selection.programmatic)return false
        const current=doc.getSelection()
        return current?.rangeCount>0&&!current.isCollapsed
    }
    const route=event=>{
        if(publication!==view)return
        if(event.type==='touchstart'){
            handle=null
            if(event.touches.length===1){
                dragging=active()
                if(dragging){
                    // Run the same navigation invalidation before recording
                    // the owner. The bubble handler is skipped for this touch.
                    event.stopPropagation()
                    userNavigation(event)
                    handle=beginHandle(doc,event.touches[0])
                }
            }else pendingHandle=null
            return
        }
        // A long press can create the range after touchstart. Hold the drag
        // across a transient collapse when one handle crosses the other.
        dragging ||= active()
        if(dragging)event.stopPropagation()
        if(event.type==='touchcancel'){
            pendingHandle=null
            handle=null
        }else if(handle&&event.type==='touchend'){
            const end=event.changedTouches?.[0]
            if(end)handle.end={x:end.clientX,y:end.clientY}
        }
        if(event.type==='touchcancel'||event.touches.length===0)dragging=false
    }
    // Depending on WebKit, the compatibility mouse sequence can precede
    // or follow touchend. A new pointer always starts a separate gesture.
    doc.addEventListener('pointerdown',()=>{handle=null},{capture:true,passive:true})
    doc.addEventListener('mousedown',event=>{
        const hit=handle
        handle=null
        if(!hit||publication!==view||!active())return
        const at=point=>point&&Math.hypot(event.clientX-point.x,event.clientY-point.y)<2
        if(at(hit)||at(hit.end))event.preventDefault()
    },{capture:true})
    for(const type of ['touchstart','touchmove','touchend','touchcancel'])
        doc.addEventListener(type,route,{capture:true,passive:true})
}
function dropSelection(doc){
    selectionOwners.delete(doc)
    if(selectedDocument&&selectedDocument!==doc)return
    pendingHandle=null
    selectedDocument=null
    selection=null
    clearTimeout(selectionTimer)
    emit('selection',{text:'',anchor:null})
}
function selected(data,range,doc=document,settle=true) {
    const programmatic=data.programmatic??rangeOrigin(doc,range,data.order)
    ownRange(doc,range,programmatic)
    selectedDocument=doc
    const current=selection={...data,programmatic,rect:selectionRect(range,doc)}
    emit('selection',selection)
    clearTimeout(selectionTimer)
    const revision=selectionRevision
    if(settle&&!programmatic)selectionTimer=setTimeout(()=>{
        if(selection===current&&current.text&&revision===selectionRevision)emit('selection',{...current,settled:true})
    },450)
}
let selectionGeometryRevision=0
function refreshSelectionGeometry(){
    if(!selection?.anchor)return
    if(pdf&&pdfSelections?.hasSelection){
        if(pdfSelections.ownsPending)return
        if(!pdfSelections.expectedSelection()){
            if(pdfGeometryMayCollapse||pdfLayoutPaused)return
            pdfSelection();return
        }
    }
    const documents=selection.note||pdf?[document]:getContents(view).map(part=>part.doc)
    const doc=documents.find(doc=>(!selectedDocument||doc===selectedDocument)&&hasRange(doc))
    function hasRange(doc){const value=doc.getSelection?.();return value?.rangeCount&&!value.isCollapsed}
    const value=doc?.getSelection(),range=value?.rangeCount?value.getRangeAt(0):null
    if(!range?.startContainer.isConnected||value.toString()!==selection.text){
        dropSelection(selectedDocument??document);return
    }
    // The durable source anchor stays byte-for-byte identical. Only native
    // presentation geometry changes, and resizing never opens its popover.
    if(selectionOwners.has(doc)&&!sameEndpoints(selectionOwners.get(doc),range)){
        if(!pdf&&!selection.note)reportEpubSelection(doc,getContents(view).find(part=>part.doc===doc).index)
        return
    }
    selected(selection,range,doc,false)
}
function scheduleSelectionGeometry(){
    const revision=++selectionGeometryRevision,publication=view,sourcePdf=pdf
    requestAnimationFrame(()=>requestAnimationFrame(()=>{
        if(revision===selectionGeometryRevision&&publication===view&&sourcePdf===pdf)refreshSelectionGeometry()
    }))
}
function theme(value){
    chrome=value
    for(const [name,key] of [['canvas','canvas'],['foreground','foreground'],['selection','selection'],['accent','accent']])
        if(value[key]!=null)document.body.style.setProperty(`--${name}`,cssColor(value[key]))
    document.documentElement.style.colorScheme=value.dark?'dark':'light'
    document.documentElement.style.setProperty('--motion',value.reducedMotion?'0ms':'120ms')
}
const nextFrame = () => new Promise(resolve => requestAnimationFrame(resolve))
function flatten(items) {
    const entries=[],pending=(items??[]).map(item=>({item,depth:0})).reverse()
    while(pending.length){const {item,depth}=pending.pop();if(entries.length>=100000)throw Error('Outline exceeds its record limit')
        entries.push({id:`outline:${entries.length}`,label:item.label??item.title??'',href:item.href??'',depth})
        for(let i=(item.subitems?.length??0)-1;i>=0;i--)pending.push({item:item.subitems[i],depth:depth+1})
    }return entries
}
let outlineRevision=0
function utf8Length(text){let size=0;for(const c of text){const n=c.codePointAt(0);size+=n<128?1:n<2048?2:n<65536?3:4}return size}
function publishOutline(entries,revision){
    let chunk=[],bytes=0,offset=0
    for(const entry of entries){const size=utf8Length(JSON.stringify(entry))+1
        if(size>524288)throw Error('Outline entry exceeds its message limit')
        if(bytes+size>131072&&chunk.length){emit('metadata',{toc:chunk,tocOffset:offset,tocComplete:false,outlineRevision:revision});offset+=chunk.length;chunk=[];bytes=0}
        chunk.push(entry);bytes+=size
    }
    emit('metadata',{toc:chunk,tocOffset:offset,tocComplete:true,outlineRevision:revision})
}
async function resolveOutline(entries,resolve,revision,owner){
    let index=0,pending=[],incomplete=false
    const current=()=>owner===session&&revision===outlineRevision
    const publish=complete=>{if(current()&&(pending.length||complete)){emit('metadata',{tocUpdates:pending,outlineRevision:revision,tocResolved:complete,tocIncomplete:incomplete});pending=[]}}
    async function worker(){while(index<entries.length&&current()){
        const i=index++,entry=entries[i]
        try{const update=await resolve(entry,i);if(current()&&update){Object.assign(entry,update);pending.push({...entry})}}
        catch{incomplete=true} // Keep usable siblings visible, but protect a previous complete snapshot.
        if(pending.length>=128)publish(false)
        if(i%16===0)await new Promise(resolve=>setTimeout(resolve,0))
    }}
    await Promise.all([worker(),worker()]);publish(true)
}
async function enrichEpubOutline(book,owner){
    if(owner!==session||view?.book!==book)return
    const revision=++outlineRevision,entries=flatten(book.toc)
    publishOutline(entries,revision)
    if(isComic()){for(const entry of entries){entry.anchor=comicAnchor(book,Number(entry.href))}publishOutline(entries,revision);emit('metadata',{tocUpdates:[],outlineRevision:revision,tocResolved:true});return}
    if(activeFormat!=='fb2'&&!book.pageList?.length){emit('metadata',{tocUpdates:[],outlineRevision:revision,tocResolved:true});return}
    const documents=new Map()
    await resolveOutline(entries,async entry=>{
        if(!entry.href)return null
        const publication=view;if(!publication||publication.book!==book)return null
        const resolved=await publication.resolveNavigation(entry.href)
        if(!documents.has(resolved.index)){
            documents.set(resolved.index,book.sections[resolved.index].createDocument())
            while(documents.size>4)documents.delete(documents.keys().next().value)
        }
        const doc=await documents.get(resolved.index),fragment=resolved.anchor(doc)
        const range=fragment instanceof Range?fragment:doc.createRange()
        if(!(fragment instanceof Range))range.selectNodeContents(fragment||doc.body)
        range.collapse(true)
        const page=publication.getProgressOf(resolved.index,range).pageItem
        return {...(page?.label?{pageLabel:page.label}:{}),...(activeFormat==='fb2'?{anchor:textAnchor(publication.getCFI(resolved.index,range),resolved.index)}:{})}
    },revision,owner)
}
function reportLocation(data) {
    if(visualRegionMode&&!currentVisualSelectionTarget(visualRegionMode))cancelVisualRegion()
    scheduleVisualRegions()
    const {text,...position}=data
    location = position
    emit('location', position)
    reportNavigation()
}
function reportNavigation() {
    const index = location.anchor?.page ?? location.anchor?.index ?? 0
    const navigation = view && !fixedLayout
        ? { back: view.history.canGoBack, forward: view.history.canGoForward }
        : { back: historyIndex > 0, forward: historyIndex < history.length - 1 }

    if (view && !view.isFixedLayout) {
        navigation.previous = !view.renderer.atStart
        navigation.next = !view.renderer.atEnd
        navigation.speechNext = !isComic() && navigation.next
    } else {
        // A final spread may still have a second page to read aloud.
        const last = (view ? view.book.sections.length : pdf?.numPages ?? 0) - 1
        const shown = fixedLayout
            ? Math.max(index, ...fixedLayout.visibleContents().map(part => part.index))
            : index + (!view && prefs.spread ? 1 : 0)
        navigation.previous = index > 0
        navigation.next = shown < last
        navigation.speechNext = !isComic() && index < last
    }
    emit('navigation', navigation)
}
function fixedPageTextRange(index){
    const doc=getContents(view).find(part=>part.index===index)?.doc
    const root=doc?.body??doc?.documentElement
    if(!root)return null
    const walker=doc.createTreeWalker(root,NodeFilter.SHOW_TEXT)
    let first,last
    for(let node=walker.nextNode();node;node=walker.nextNode()){
        if(!node.data.trim()||node.parentElement?.closest('style, script, title, desc, defs, [hidden]'))continue
        if(!doc.body&&!node.parentElement?.closest('text'))continue
        first??=node
        last=node
    }
    if(!first)return null
    const range=doc.createRange()
    // Text endpoints survive a CFI round trip, including a whole-page passage.
    range.setStart(first,0)
    range.setEnd(last,last.length)
    return range
}
function reportFixedLocation({index,range}){
    currentRange=range
    if(isComic()){
        reportLocation({anchor:comicAnchor(view.book,index),progress:(index+1)/view.book.sections.length,reference:`${strings.page} ${index+1}`,text:'',noText:true})
        view.book.releaseExcept(new Set(getContents(view).map(part=>part.index)))
        paintRegions();return
    }
    const progress=view.getProgressOf(index,range),cfi=view.getCFI(index,range)
    const data={anchor:textAnchor(cfi,index),noText:!fixedPageTextRange(index),progress:view.getSectionFractions()[index]??0,chapter:progress.tocItem?.label??'',reference:progress.pageItem?.label?`${strings.printPage} ${progress.pageItem.label}`:progress.tocItem?.label??'',text:range?.toString()??'',tocHref:progress.tocItem?.href,tocId:progress.tocItem?.id==null?null:`outline:${progress.tocItem.id}`,printPage:progress.pageItem?.label}
    reportEpubLocation(data)
}
function remember() {
    if(isComic())captureComicLocation()
    if (historyIndex < 0 || JSON.stringify(history[historyIndex]) !== JSON.stringify(location.anchor)) {
        history.splice(historyIndex+1);history.push(structuredClone(location.anchor));historyIndex = history.length-1
    }
    reportNavigation()
}
function cacheResourceFailure(error){
    if(error?.name==='AbortError')throw error
    if(!cacheFailureReported){cacheFailureReported=true;emit('error',{message:String(error),cacheFailure:true})}
    throw Object.assign(error instanceof Error?error:Error(String(error)),{cacheFailureReported:true})
}
function safeDocument(data) {
    // Book documents are never script-capable application contexts. CSP also blocks
    // network requests; sanitize before EPUB resources become Blob URLs.
    const doc = new DOMParser().parseFromString(data,'application/xhtml+xml')
    if (doc.querySelector('parsererror')) cacheResourceFailure(Error('Invalid publication XHTML'))
    for (const el of doc.querySelectorAll('script,iframe,object,embed,form,base,meta[http-equiv],link[rel="preload"],link[rel="modulepreload"]')) el.remove()
    for (const el of doc.querySelectorAll('*')) for (const attr of [...el.attributes]) {
        if (/^on/i.test(attr.name) || /^(?:javascript|vbscript):/i.test(attr.value.trim())) el.removeAttribute(attr.name)
    }
    return new XMLSerializer().serializeToString(doc)
}
function reportEpubSelection(doc,index,settle=true){
    if(!getContents(view).some(part=>part.doc===doc&&part.index===index))return
    const s=doc.getSelection();if(!s?.rangeCount||s.isCollapsed){dropSelection(doc);return}
    const range=s.getRangeAt(0),progress=view.getProgressOf(index,range)
    selected({text:s.toString(),anchor:textAnchor(view.getCFI(index,range),index),reference:progress.pageItem?.label?`${strings.printPage} ${progress.pageItem.label}`:progress.tocItem?.label??location.reference??'',order:index},range,doc,settle)
}
function captureEpubSelections(){
    return (getContents(view)??[]).flatMap(({doc,index})=>{
        const s=doc?.getSelection();if(!s?.rangeCount||s.isCollapsed)return []
        const range=s.getRangeAt(0).cloneRange()
        return [{doc,index,range,programmatic:rangeOrigin(doc,range,index),cfi:view.getCFI(index,range),backwards:s.anchorNode===range.endContainer&&s.anchorOffset===range.endOffset,anchor:s.anchorNode,anchorOffset:s.anchorOffset,focus:s.focusNode,focusOffset:s.focusOffset}]
    })
}
function restoreEpubSelections(work){
    if(!typographyWork.canRestore(work))return
    for(const saved of work.selections??[]){
        let doc=saved.doc,range=saved.range,anchor=saved.anchor,anchorOffset=saved.anchorOffset,focus=saved.focus,focusOffset=saved.focusOffset
        if(!getContents(view).some(part=>part.doc===doc)||!range.startContainer.isConnected){
            if(!saved.cfi)continue
            doc=getContents(view).find(part=>part.index===saved.index)?.doc
            if(!doc)continue
            range=view.resolveCFI(saved.cfi).anchor(doc)
            anchor=saved.backwards?range.endContainer:range.startContainer;anchorOffset=saved.backwards?range.endOffset:range.startOffset
            focus=saved.backwards?range.startContainer:range.endContainer;focusOffset=saved.backwards?range.startOffset:range.endOffset
        }
        ownRange(doc,range,saved.programmatic)
        const s=doc.getSelection()
        // Selection mutation does not request native/WebView focus.
        if(!s.rangeCount||!sameEndpoints(s.getRangeAt(0),range))s.setBaseAndExtent(anchor,anchorOffset,focus,focusOffset)
        reportEpubSelection(doc,saved.index,false)
    }
}
async function boundedResourceBuffer(response,maximum,expected=null){
    if(!response.ok)throw Error('Publication resource is unavailable')
    if(!Number.isSafeInteger(maximum)||maximum<0||expected!=null&&(!Number.isSafeInteger(expected)||expected<0||expected>maximum))throw Error('Publication resource exceeds its media limit')
    const reader=response.body?.getReader()
    if(!reader)throw Error('Bounded publication resource streaming is unavailable')
    const chunks=[];let size=0
    try{
        for(;;){
            const {done,value}=await reader.read();if(done)break
            size+=value.byteLength
            if(size>maximum||expected!=null&&size>expected){await reader.cancel();throw Error('Publication resource exceeds its media limit or declared size')}
            chunks.push(value)
        }
    }finally{reader.releaseLock()}
    if(expected!=null&&size!==expected)throw Error('Publication resource size does not match its index')
    const buffer=new Uint8Array(size);let offset=0
    for(const chunk of chunks){buffer.set(chunk,offset);offset+=chunk.byteLength}
    return buffer.buffer
}
async function openFoliate(config) {
    const index=JSON.parse(new TextDecoder().decode(await boundedResourceBuffer(await fetch('book-index'),16*1024*1024))),sizes=index.resources
    if(config.format==='epub'&&index.version!==4)throw Error('Unsupported EPUB cache version')
    const resource=name=>'book/'+sizes[name].file
    const load=async(name,options,text=false)=>{
        if(!Object.hasOwn(sizes,name))return null
        try{
            const resourceMaximum=config.format==='epub'?sizes[name].maximumBytes:config.format==='fb2'?(name.startsWith('sections/')?4*1024*1024:16*1024*1024):64*1024*1024
            if(!Number.isSafeInteger(resourceMaximum)||resourceMaximum<0||resourceMaximum>64*1024*1024)throw Error('Invalid publication resource budget')
            const maximum=text?Math.min(4*1024*1024,resourceMaximum):resourceMaximum
            if(!Number.isSafeInteger(sizes[name].size)||sizes[name].size<0||sizes[name].size>maximum)throw Error('Publication resource exceeds its media limit')
            const buffer=await boundedResourceBuffer(await fetch(resource(name),options),maximum,sizes[name].size)
            const expected=sizes[name].sha256
            if(typeof expected!=='string'||!/^([a-f0-9]{64})$/.test(expected))throw Error('Publication resource digest is missing')
            const digest=await crypto.subtle.digest('SHA-256',buffer)
            const actual=[...new Uint8Array(digest)].map(byte=>byte.toString(16).padStart(2,'0')).join('')
            if(actual!==expected)throw Error('Publication resource digest does not match its index')
            return buffer
        }catch(error){cacheResourceFailure(error)}
    }
    const loadText=async(name,options)=>{
        const buffer=await load(name,options,true);if(buffer==null)return null
        const data=new Uint8Array(buffer)
        try{return new TextDecoder(data[0]===255&&data[1]===254||data[0]===60&&data[1]===0?'utf-16le':data[0]===254&&data[1]===255||data[0]===0&&data[1]===60?'utf-16be':'utf-8',{fatal:true}).decode(data)}
        catch(error){cacheResourceFailure(error)}
    }
    const loader={loadText,loadBlob:async(name,type,options)=>{const buffer=await load(name,options);return buffer==null?null:new Blob([buffer],{type:type??''})},getSize:name=>sizes[name]?.size??0}
    let book
    switch(config.format){
        case 'epub':book=await makeEpubBook(index,loader,safeDocument);break
        case 'fb2':book=await makePreparedFB2(index,loader,safeDocument);break
        case 'cbz':case 'cbr':book=makeComicBook(index,loader);break
        default:throw Error('Unsupported publication format')
    }
    try{await mountFoliate(book,config)}catch(error){
        // Cleanup of an uninitialized upstream paginator can fail independently.
        // Preserve the publication's original load error and discard this view.
        if(view?.book===book){
            const failed=view
            view=null;fixedLayout=null
            try{failed.close()}catch(cleanup){emit('diagnostic',{stage:'cleanup',message:String(cleanup)})}
            failed.remove()
        }
        try{book.destroy?.()}catch(cleanup){emit('diagnostic',{stage:'cleanup',message:String(cleanup)})}
        throw error
    }
}
async function verifyComicPage(){
    const current=view,parts=getContents(current).filter(x=>x.index===location.anchor?.page)
    if(!parts.length)throw Error('Comic page did not lay out')
    for(const {doc} of parts){const img=doc.querySelector('img');await img?.decode();if(current!==view||!img?.naturalWidth||!img.getBoundingClientRect().width)throw Error('Comic page failed to decode or lay out')}
    await nextFrame()
}
function captureComicLocation(){
    if(!view||location.anchor?.page==null)return
    const viewport=view.renderer.getBoundingClientRect()
    const parts=getContents(view).flatMap(part=>{
        const frame=part.doc.defaultView?.frameElement,bounds=frame?.getBoundingClientRect()
        if(!bounds?.width||!bounds.height||!part.doc.querySelector('img'))return []
        const x=Math.max(0,Math.min(bounds.width,viewport.left-bounds.left)),y=Math.max(0,Math.min(bounds.height,viewport.top-bounds.top))
        const distance=(bounds.left+x-viewport.left)**2+(bounds.top+y-viewport.top)**2
        return [{index:part.index,position:[x/bounds.width,y/bounds.height],distance,left:bounds.left,right:bounds.left+bounds.width}]
    })
    // When the spread fits horizontally, retain its explicitly selected page.
    // The viewport's left edge belongs to the companion even without panning.
    // An overflowing spread can instead save the page actually reached by pan.
    const overflow=parts.length&&Math.max(...parts.map(part=>part.right))-Math.min(...parts.map(part=>part.left))>viewport.width+1
    parts.sort((a,b)=>a.distance-b.distance||Number(b.index===location.anchor.page)-Number(a.index===location.anchor.page)||a.index-b.index)
    const part=(!overflow&&parts.find(part=>part.index===location.anchor.page))||parts[0];if(!part)return
    location={...location,anchor:comicAnchor(view.book,part.index,{position:part.position}),progress:(part.index+1)/view.book.sections.length,reference:`${strings.page} ${part.index+1}`}
}
function restoreComicPosition(anchor){
    const part=getContents(view).find(x=>x.index===(anchor?.page??location.anchor?.page)),frame=part?.doc.defaultView.frameElement
    if(!frame)return
    const bounds=frame.getBoundingClientRect(),viewport=view.renderer.getBoundingClientRect(),region=anchor?.region,position=anchor?.position
    if(region){normalizedRegion(region);view.renderer.scrollBy({left:bounds.left+(region[0]+region[2]/2)*bounds.width-(viewport.left+viewport.width/2),top:bounds.top+(region[1]+region[3]/2)*bounds.height-(viewport.top+viewport.height/2)})}
    else if(position)view.renderer.scrollBy({left:bounds.left+position[0]*bounds.width-viewport.left,top:bounds.top+position[1]*bounds.height-viewport.top})
}
function setupComicPage(doc,index){
    const img=doc.querySelector('img');if(!img)return
    doc.body.style.position='relative';doc.body.setAttribute('tabindex','0')
    doc.addEventListener('keydown',keys)
    doc.addEventListener('pointerdown',event=>{
        if(event.button!==0)return
        if(regionSelection){
            if(regionSelection.save){
                if(!event.isPrimary||regionSelection.pointer!=null){cancelRegion();return}
                regionSelection.save.disabled=true
            }
            if(regionSelection.index!==index)return
            event.preventDefault();const bounds=img.getBoundingClientRect(),x=Math.max(0,Math.min(1,(event.clientX-bounds.left)/bounds.width)),y=Math.max(0,Math.min(1,(event.clientY-bounds.top)/bounds.height))
            regionSelection.start=[x,y];regionSelection.rect=[Math.min(x,.999),Math.min(y,.999),.001,.001];regionSelection.pointer=event.pointerId;img.setPointerCapture(event.pointerId);paintRegions();return
        }
        // Drag panning belongs to the normal reader, outside selection mode.
        const target=img
        let x=event.screenX,y=event.screenY,moved=false
        try{target.setPointerCapture(event.pointerId)}catch{} // A cancelled/replaced pointer may already be gone.
        const move=e=>{if(!moved&&Math.hypot(x-e.screenX,y-e.screenY)<3)return;moved=true;view.renderer.scrollBy({left:x-e.screenX,top:y-e.screenY});x=e.screenX;y=e.screenY}
        const up=()=>{target.removeEventListener('pointermove',move);target.removeEventListener('pointerup',up);target.removeEventListener('pointercancel',up)}
        target.addEventListener('pointermove',move);target.addEventListener('pointerup',up);target.addEventListener('pointercancel',up);event.preventDefault()
    })
    img.addEventListener('pointermove',event=>{
        const state=regionSelection;if(!state||state.index!==index||state.pointer!==event.pointerId)return
        const bounds=img.getBoundingClientRect(),x=Math.max(0,Math.min(1,(event.clientX-bounds.left)/bounds.width)),y=Math.max(0,Math.min(1,(event.clientY-bounds.top)/bounds.height)),[sx,sy]=state.start
        state.rect=[Math.min(sx,x),Math.min(sy,y),Math.abs(sx-x),Math.abs(sy-y)];paintRegions()
    })
    img.addEventListener('pointerup',event=>{if(regionSelection?.pointer===event.pointerId){regionSelection.pointer=null;if(reviewEdit(regionSelection,img.getBoundingClientRect()))return;try{normalizedRegion(regionSelection.rect);confirmRegion()}catch{}}})
    img.addEventListener('pointercancel',event=>{if(regionSelection?.pointer===event.pointerId)cancelRegion()})
    doc.addEventListener('dragstart',e=>e.preventDefault())
    paintRegions()
}
let visualRegionMode=null, regionAvailability=null
let visualRegionLayer=null
const regionViewport=()=>box(0,0,content.clientWidth,content.clientHeight)
function frameBox(doc,local){
    const frame=doc.defaultView?.frameElement
    if(!frame)return null
    const outer=frame.getBoundingClientRect()
    if(!outer.width||!outer.height||!frame.clientWidth||!frame.clientHeight)return null
    const x=outer.width/frame.clientWidth,y=outer.height/frame.clientHeight
    return box(outer.left+local.left*x,outer.top+local.top*y,local.width*x,local.height*y)
}
function intrinsicSize(doc,frame){
    const svg=doc.documentElement.localName==='svg'?doc.documentElement:null
    const viewBox=svg?.viewBox?.baseVal
    if(viewBox?.width>0&&viewBox.height>0)return [viewBox.width,viewBox.height]
    const meta=doc.querySelector('meta[name="viewport"]')?.content??''
    const viewport=view.book.rendition?.viewport
    const fromMeta=key=>Number(meta.match(new RegExp(`(?:^|[,]\\s*)${key}\\s*=\\s*(\\d+(?:\\.\\d+)?)`))?.[1])
    const fromDefault=key=>typeof viewport==='string'?Number(viewport.match(new RegExp(`${key}\\s*=\\s*(\\d+)`))?.[1]):Number(viewport?.[key])
    const image=doc.querySelector('img')
    return [fromMeta('width')||fromDefault('width')||image?.naturalWidth||frame.clientWidth,
        fromMeta('height')||fromDefault('height')||image?.naturalHeight||frame.clientHeight]
}
function paragraphArtwork(doc,element){
    const outer=element.getBoundingClientRect()
    if(!(outer.width&&outer.height))return null
    const style=doc.defaultView.getComputedStyle(element)
    const scaleX=element.offsetWidth?outer.width/element.offsetWidth:1
    const scaleY=element.offsetHeight?outer.height/element.offsetHeight:1
    const size=(key,scale)=>(parseFloat(style[key])||0)*scale
    const left=size('paddingLeft',scaleX)+size('borderLeftWidth',scaleX)
    const right=size('paddingRight',scaleX)+size('borderRightWidth',scaleX)
    const top=size('paddingTop',scaleY)+size('borderTopWidth',scaleY)
    const bottom=size('paddingBottom',scaleY)+size('borderBottomWidth',scaleY)
    const contentBox=box(outer.left+left,outer.top+top,outer.width-left-right,outer.height-top-bottom)
    const artwork=element.localName==='img'?fittedArtwork(contentBox,element.naturalWidth,
        element.naturalHeight,style.objectFit,style.objectPosition):contentBox
    const visible=intersection(contentBox,artwork)
    return visible?{bounds:frameBox(doc,artwork),visible:frameBox(doc,visible)}:null
}
function regionSpineIdentity(index){
    const section=view.book.sections[index]
    return activeFormat==='fb2'?section?.identity:section?.id
}
function visualRegionTargets(){
    const targets=[]
    if(pdf){
        for(const [page,p] of pages.entries()){
            if(!p.viewport||!p.element.querySelector('canvas'))continue
            const r=p.element.getBoundingClientRect?.()
            if(!r?.width||!r.height)continue
            const bounds=box(r.left,r.top,r.width,r.height)
            if(!intersection(bounds,regionViewport()))continue
            targets.push({kind:'pdf-region',page,bounds,visible:bounds,p,
                key:`pdf:${page}`})
        }
    }else if(view&&!isComic()){
        for(const {doc,index} of getContents(view)){
            const frame=doc.defaultView?.frameElement
            const r=frame?.getBoundingClientRect()
            if(!r?.width||!r.height)continue
            const pageBox=box(r.left,r.top,r.width,r.height)
            if(!intersection(pageBox,regionViewport()))continue
            const spineItem=regionSpineIdentity(index)
            if(!spineItem)continue
            if(fixedLayout){
                targets.push({kind:'fixed-region',index,spineItem,doc,
                    size:intrinsicSize(doc,frame),bounds:pageBox,visible:pageBox,key:`fixed:${index}`})
                continue
            }
            const root=doc.body
            if(!root)continue
            for(const element of root.querySelectorAll('img,svg')){
                if(element.parentElement?.closest('svg')||element.localName==='img'&&!element.naturalWidth)continue
                const art=paragraphArtwork(doc,element)
                const visible=art?.visible&&intersection(art.visible,pageBox)
                if(!visible||!intersection(visible,regionViewport()))continue
                const path=structuralPath(root,element)
                if(path?.length)targets.push({kind:'illustration-region',index,spineItem,doc,element,
                    path,bounds:art.bounds,visible,key:`illustration:${index}:${path.join('.')}`})
            }
        }
    }
    return targets
}
function regionTarget(anchor,targets){
    const matches=targets.filter(target=>target.kind===anchor.kind)
    if(anchor.kind==='pdf-region'){
        return matches.find(t=>t.page===anchor.page&&t.p.viewport.viewBox.every((n,i)=>Math.abs(n-anchor.pageBox[i])<1e-6))
    }
    return matches.find(target=>target.index===anchor.index&&target.spineItem===anchor.spineItem&&
        (anchor.kind==='fixed-region'?target.size.every((n,i)=>Math.abs(n-anchor.intrinsicSize[i])<1e-6):
            target.element.localName===anchor.elementKind&&structuralElement(target.doc.body,anchor.elementPath)===target.element&&
            (anchor.format!=='fb2'||view.book.sections[target.index]?.identity===anchor.section)))
}
function visualRegionRect(annotation,targets=visualRegionTargets()){
    const a=annotation.anchor,t=regionTarget(a,targets)
    if(!t)return null
    let region=a.region,rendered
    if(a.kind==='pdf-region')rendered=renderedPdfRegion(t.p.viewport,region,t.bounds)
    else {
        if(a.kind==='fixed-region')region=region.map((n,i)=>n/t.size[i%2])
        rendered=toAbsolute(region,t.bounds)
    }
    const visible=intersection(rendered,t.visible)
    return visible&&intersection(visible,regionViewport())
}
function anchorForVisualRegion(target,rect){
    const base={kind:target.kind,version:1,format:activeFormat}
    if(target.kind==='pdf-region'){
        return {...base,page:target.page,pageBox:[...target.p.viewport.viewBox],region:pdfRegion(target.p.viewport,rect)}
    }
    const range=target.element?target.doc.createRange():null
    if(range){range.selectNodeContents(target.element);range.collapse(true)}
    const location=textAnchor(view.getCFI(target.index,range),target.index)
    return {...location,...base,spineItem:target.spineItem,
        ...(target.size?{intrinsicSize:target.size,region:rect.map((n,i)=>n*target.size[i%2])}:
            {elementPath:target.path,elementKind:target.element.localName,region:rect})}
}
const annotationIndicators=new Map()
let indicatorRevision=0
function indicationPosition(rect,bookmark){
    if(!rect)return null
    const target=bookmark?box(rect.right-24,rect.top+6,18,18):box(rect.right+3,rect.top,16,16)
    return intersection(target,regionViewport())??intersection(box(rect.left-18,rect.top,16,16),regionViewport())
}
function markerMeasurement(annotation){
    if(pdf){
        const p=pages[annotation.anchor.page]
        if(!p?.element?.querySelector('canvas'))return null
        if(annotation.kind==='bookmark'||annotation.annotationKind==='bookmark'){
            const r=p.element.getBoundingClientRect()
            return box(r.left,r.top,r.width,r.height)
        }
        const mark=[...p.element.querySelectorAll('.annotation-mark[data-id]')].find(mark=>mark.dataset.id===annotation.id)
        return mark?.getBoundingClientRect()
    }
    if(isComic()&&annotation.annotationKind==='bookmark'){
        const part=getContents(view).find(part=>part.index===annotation.anchor.page)
        if(!part||view.book.sections[part.index]?.pageId!==annotation.anchor.pageId)return null
        return part.doc.defaultView?.frameElement?.getBoundingClientRect()
    }
    return null
}
function comicRegionBounds(annotation) {
    const part=getContents(view).find(part=>part.index===annotation.anchor.page)
    const mark=part&&[...part.doc.querySelectorAll('[data-region-id]')].find(node=>node.dataset.regionId===annotation.id)
    return mark?annotationBounds(mark.getBoundingClientRect(),part.doc):null
}
function regionMeasurement(annotation,targets) {
    if(annotation.anchor.kind==='comic')return comicRegionBounds(annotation)
    const rect=visualRegionRect(annotation,targets)
    return rect?annotationBounds(rect):null
}
async function paintAnnotationIndicators(){
    const revision=++indicatorRevision
    const publication=view,rendererPdf=pdf
    const source=[...annotations.filter(a=>a.annotationKind!=='region'),...annotations.filter(a=>a.annotationKind==='region')]
    const owned=new Set()
    const occupied=[]
    const targets=isComic()?undefined:visualRegionTargets()
    for(const annotation of source){
        const region=annotation.annotationKind==='region'
        const regionRect=region?regionMeasurement(annotation,targets):null
        let rect=region?(regionRect&&box(regionRect.x,regionRect.y,regionRect.width,regionRect.height)):markerMeasurement(annotation)
        if(!rect&&!region&&publication&&!isComic()&&annotation.anchor.cfi){
            const part=getContents(publication).find(part=>part.index===annotation.anchor.index)
            if(!part)continue
            let local
            try{
                const resolved=await publication.resolveNavigation(annotation.anchor.cfi)
                local=resolved?.anchor?.(part.doc)?.getBoundingClientRect?.()
            }catch{continue}
            if(revision!==indicatorRevision||publication!==view||rendererPdf!==pdf)return
            if(local?.height>0)rect=frameBox(part.doc,box(local.left,local.top,Math.max(1,local.width),local.height))
        }
        const bookmark=annotation.annotationKind==='bookmark'
        const touch=!!strings.confirmRegion
        const placed=region?regionIndicatorPosition(rect,regionViewport(),occupied,touch?44:18)
            :touch?touchIndicatorPosition(rect,regionViewport(),occupied,bookmark):indicationPosition(rect,bookmark)
        if(!placed)continue
        occupied.push(placed)
        owned.add(annotation.id)
        let marker=annotationIndicators.get(annotation.id)
        if(!marker){
            marker=document.createElement('button')
            marker.className='annotation-indicator'
            marker.dataset.annotationId=annotation.id
            marker.addEventListener('click',event=>{
                if(!event.isTrusted)return
                event.preventDefault();event.stopPropagation()
                activateAnnotation(annotation.id,()=>{
                    if(region){
                        const current=annotations.find(a=>a.id===annotation.id)
                        return current?regionMeasurement(current):null
                    }
                    const node=annotationIndicators.get(annotation.id)
                    return node?annotationBounds(node.getBoundingClientRect()):null
                })
            })
            document.body.append(marker)
            annotationIndicators.set(annotation.id,marker)
        }
        marker.classList.toggle('touch-indicator',touch)
        marker.classList.toggle('annotation-bookmark',bookmark)
        marker.disabled=region&&(visualRegionMode!=null||regionSelection!=null)
        marker.classList.toggle('has-annotation-note',annotation.hasNote===true)
        const glyph=bookmark?'◆':annotation.hasNote?'✎':region?'□':'·'
        if(touch){
            marker.dataset.glyph=glyph
            marker.textContent=''
        }else marker.textContent=glyph
        const kind=bookmark?(strings.bookmark??'Bookmark'):region?(strings.region??'Region'):(strings.highlight??'Highlight')
        marker.setAttribute('aria-label',annotation.hasNote?`${kind}. ${strings.note??'Note'}`:kind)
        marker.style.setProperty('--annotation-color',colors[annotation.color]??colors.yellow)
        placeRegion(marker,placed)
    }
    for(const [id,marker] of annotationIndicators)if(!owned.has(id)){
        marker.remove()
        annotationIndicators.delete(id)
    }
}
let regionPaintPending=false
function scheduleVisualRegions(){
    if(regionPaintPending)return
    regionPaintPending=true
    requestAnimationFrame(()=>{
        regionPaintPending=false
        paintVisualRegions()
        paintAnnotationIndicators().catch(()=>{})
    })
}
function placeRegion(element,rect){
    Object.assign(element.style,{left:`${rect.left}px`,top:`${rect.top}px`,
        width:`${rect.width}px`,height:`${rect.height}px`})
}
function paintVisualRegions(){
    const targets=visualRegionTargets()
    const available=isComic()||targets.length>0
    if(available!==regionAvailability){
        regionAvailability=available
        emit('regionAvailability',{available})
    }
    let layer=visualRegionLayer
    const source=annotations.filter(a=>a.annotationKind==='region'&&a.anchor.kind!=='comic')
    if(!source.length){
        layer?.remove()
        visualRegionLayer=null
        return
    }
    if(!layer){
        layer=document.createElement('div')
        layer.id='busybooks-region-layer'
        visualRegionLayer=layer
        document.body.append(layer)
    }
    const current=new Map([...layer.children].map(node=>[node.dataset.id,node]))
    for(const a of source){
        const rect=visualRegionRect(a,targets)
        if(!rect)continue
        let mark=current.get(a.id)
        if(!mark){
            mark=document.createElement('div')
            mark.className='visual-region-mark'
            mark.dataset.id=a.id
            mark.setAttribute('aria-hidden','true')
            layer.append(mark)
        }
        current.delete(a.id)
        mark.style.borderColor=colors[a.color]??colors.yellow
        placeRegion(mark,rect)
    }
    for(const mark of current.values())mark.remove()
}
// Comic previews live inside the page document, outside reader.css.
// Keep both edges visible against ink and paper without tinting the selection.
function styleRegionPreview(mark){
    if(!strings.confirmRegion)return
    Object.assign(mark.style,{border:'3px solid white',
        boxShadow:'0 0 0 2px #111, inset 0 0 0 1px #111, 0 0 0 120vmax #0005'})
}
// Only the touch host supplies these labels. A drag is a preview until
// the same picker explicitly accepts it. Never persist viewport geometry.
function reviewRegion(state,hint,confirm){
    if(!strings.confirmRegion)return
    hint.className='touch-review'
    const cancel=document.createElement('button'),save=document.createElement('button')
    cancel.textContent=strings.cancelRegion
    save.textContent=strings.confirmRegion
    save.disabled=true
    hint.append(cancel,save)
    state.save=save
    cancel.onclick=cancelRegion
    save.onclick=()=>{if(!save.disabled&&(visualRegionMode===state||regionSelection===state))confirm()}
}
function validReview(state,bounds){
    return state.edited&&state.pointer==null&&bounds&&state.rect.every(Number.isFinite)&&
        state.rect[2]*bounds.width>=8&&state.rect[3]*bounds.height>=8
}
function comicBounds(state){
    return getContents(view).find(part=>part.index===state.index)?.doc.querySelector('img')?.getBoundingClientRect()
}
function reviewEdit(state,bounds){
    if(!state.save)return false
    state.edited=true
    state.save.disabled=!validReview(state,bounds)
    return true
}
function reviewKeyboardEdit(state,bounds){
    if(!reviewEdit(state,bounds)||state.save.disabled)return
    // Give Return a native button target as well as the request-scoped key
    // handler. Moving the keyboard focus must not pan the publication.
    if(document.activeElement!==state.save)state.save.focus({preventScroll:true})
}
function reviewKey(event){
    if(event.isComposing||event.keyCode===229)return
    if(event.key==='Return'||event.key==='\r'||event.code==='NumpadEnter'||event.code==='Enter')return 'Enter'
    return event.key
}
function beginVisualRegion(request){
    cancelVisualRegion()
    const target=visualRegionTargets()[0]
    if(!target)return
    const visible=intersection(target.visible,regionViewport())
    const viewport=toRelative(visible,target.bounds)
    const mark=document.createElement('div'),overlay=document.createElement('div')
    mark.className='visual-region-selection'
    styleRegionPreview(mark)
    overlay.className='visual-region-picker'
    overlay.tabIndex=0
    overlay.setAttribute('aria-label',strings.regionInstructions??'Select a region')
    overlay.append(mark)
    const hint=document.createElement('div')
    hint.id='region-hint'
    hint.setAttribute('role','status')
    hint.textContent=strings.regionInstructions??'Select a region. Arrows move; Shift+Arrows resize; Enter confirms; Escape cancels.'
    document.body.append(overlay,hint)
    const state=visualRegionMode={target,request,mark,overlay,hint,visible:viewport,
        rect:[viewport[0]+viewport[2]*.25,viewport[1]+viewport[3]*.25,viewport[2]*.5,viewport[3]*.5]}
    scheduleVisualRegions()
    reviewRegion(state,hint,confirmVisualRegion)
    const point=(event,limit)=>[Math.max(limit.left,Math.min(limit.right,event.clientX)),
        Math.max(limit.top,Math.min(limit.bottom,event.clientY))]
    overlay.addEventListener('pointerdown',event=>{
        if(event.button!==0)return
        if(state.save){
            if(!event.isPrimary||state.pointer!=null){cancelRegion();return}
            state.save.disabled=true
        }
        const owned=visualRegionTargets().find(t=>event.clientX>=t.visible.left&&event.clientX<=t.visible.right&&
            event.clientY>=t.visible.top&&event.clientY<=t.visible.bottom)
        const limit=owned&&intersection(owned.visible,regionViewport())
        if(!limit)return
        state.target=owned;state.start=point(event,limit);state.limit=limit;state.pointer=event.pointerId
        state.rect=toRelative(box(state.start[0],state.start[1],0,0),owned.bounds)
        state.mark.hidden=true
        overlay.setPointerCapture(event.pointerId)
        event.preventDefault()
    })
    overlay.addEventListener('pointermove',event=>{
        if(state.pointer!==event.pointerId)return
        const [x,y]=point(event,state.limit),[sx,sy]=state.start
        state.rect=toRelative(box(Math.min(x,sx),Math.min(y,sy),Math.abs(x-sx),Math.abs(y-sy)),state.target.bounds)
        refreshVisualSelection()
    })
    overlay.addEventListener('pointercancel',cancelVisualRegion)
    overlay.addEventListener('pointerup',event=>{
        if(state.pointer!==event.pointerId)return
        state.pointer=null
        if(!reviewEdit(state,state.target.bounds))confirmVisualRegion()
    })
    overlay.addEventListener('keydown',visualRegionKey)
    overlay.focus({preventScroll:true})
    refreshVisualSelection()
}
function refreshVisualSelection(){
    const state=visualRegionMode
    if(!state)return
    const rect=intersection(toAbsolute(state.rect,state.target.bounds),state.target.visible)
    state.mark.hidden=!rect
    if(rect)placeRegion(state.mark,rect)
}
function cancelVisualRegion(confirmed=false){
    const state=visualRegionMode
    if(!state)return
    visualRegionMode=null
    if(state.save&&confirmed!==true)emit('regionDismissed',{request:state.request})
    state.overlay.remove()
    state.hint.remove()
    scheduleVisualRegions()
}
function currentVisualSelectionTarget({target}){
    return visualRegionTargets().find(candidate=>candidate.key===target.key&&
        candidate.doc===target.doc&&candidate.p===target.p&&
        ['left','top','width','height'].every(key=>Math.abs(candidate.bounds[key]-target.bounds[key])<.5))
}
function confirmVisualRegion(){
    const state=visualRegionMode
    if(!state)return
    const rect=intersection(toAbsolute(state.rect,state.target.bounds),state.target.visible)
    if(!rect||rect.width<2||rect.height<2)return
    if(state.save&&(state.save.disabled||!validReview(state,state.target.bounds)||rect.width<8||rect.height<8))return
    const current=currentVisualSelectionTarget(state)
    if(!current){cancelVisualRegion();return}
    const anchor=anchorForVisualRegion(current,toRelative(rect,current.bounds))
    cancelVisualRegion(true)
    emit('regionSelected',{anchor,request:state.request,text:'',reference:current.kind==='pdf-region'?pdfReference(current.page):
        current.kind==='illustration-region'&&location.anchor?.index===current.index&&location.reference
            ?location.reference:`${strings.page} ${current.index+1}`})
}
function visualRegionKey(event){
    const state=visualRegionMode
    if(!state||event.isComposing)return false
    const key=reviewKey(event)
    if(!['Escape','Enter','ArrowLeft','ArrowRight','ArrowUp','ArrowDown'].includes(key))return false
    event.preventDefault();event.stopPropagation()
    if(key==='Escape'){cancelVisualRegion();return true}
    if(state.pointer!=null)return true
    if(key==='Enter'){confirmVisualRegion();return true}
    const axis=['ArrowLeft','ArrowRight'].includes(key)?0:1
    const increment=(event.ctrlKey?.001:.01)*(['ArrowLeft','ArrowUp'].includes(key)?-1:1)
    const visible=intersection(state.target.visible,regionViewport())
    if(!visible){cancelVisualRegion();return true}
    const bounds=toRelative(visible,state.target.bounds)
    const rect=state.rect,min=bounds[axis],max=min+bounds[axis+2]
    if(event.shiftKey)rect[axis+2]=Math.max(.001,Math.min(max-rect[axis],rect[axis+2]+increment))
    else rect[axis]=Math.max(min,Math.min(max-rect[axis+2],rect[axis]+increment))
    reviewKeyboardEdit(state,state.target.bounds)
    refreshVisualSelection()
    return true
}

function beginRegion(request){
    if(!isComic()){
        beginVisualRegion(request)
        if(strings.confirmRegion&&!visualRegionMode)emit('regionDismissed',{request})
        return
    }
    cancelRegion()
    const index=location.anchor?.page??0
    regionSelection={index,request,rect:[.25,.25,.5,.5]}
    const hint=document.createElement('div');hint.id='region-hint';hint.setAttribute('role','status');hint.textContent=strings.regionInstructions??'Select a region. Arrows move; Shift+Arrows resize; Enter confirms; Escape cancels.'
    reviewRegion(regionSelection,hint,confirmRegion)
    document.body.append(hint);paintRegions();if(fixedLayout)fixedLayout.focus();else view.renderer.focusView()
}
function cancelRegion(confirmed=false){
    cancelVisualRegion()
    if(!regionSelection)return
    if(regionSelection.save&&confirmed!==true)emit('regionDismissed',{request:regionSelection.request})
    regionSelection=null
    document.querySelector('#region-hint')?.remove()
    paintRegions()
}
function forwardedRegionKey(command){
    const state=visualRegionMode??regionSelection
    if(!state?.save||state.request!==command.request)return
    const event={key:command.key,shiftKey:command.shiftKey,ctrlKey:command.ctrlKey,preventDefault(){},stopPropagation(){}}
    if(visualRegionMode)visualRegionKey(event)
    else regionKey(event)
}
function regionPopoverRect(mark,doc){
    const range=doc.createRange();range.selectNode(mark)
    const rect=selectionRect(range,doc)
    // A full image region can leave no side large enough for a native popover.
    // Anchor its editor to the visible center; persistent geometry stays intact.
    return {x:rect.x+rect.width/2,y:rect.y+rect.height/2,width:1,height:1}
}
function confirmRegion(){
    const state=regionSelection;if(!state)return
    if(state.save&&(state.save.disabled||!validReview(state,comicBounds(state))))return
    const region=normalizedRegion(state.rect).slice(),part=getContents(view).find(x=>x.index===state.index),mark=part?.doc.querySelector('[data-region-selection]')
    const rect=regionPopoverRect(mark??part.doc.querySelector('img'),part.doc),anchor=comicAnchor(view.book,state.index,{region})
    cancelRegion(true);selection=null;emit('regionSelected',{anchor,request:state.request,text:'',reference:`${strings.page} ${state.index+1}`,rect})
}
function regionKey(event){
    const key=reviewKey(event)
    if(!['Escape','Enter','ArrowLeft','ArrowRight','ArrowUp','ArrowDown'].includes(key))return false
    event.preventDefault();event.stopPropagation()
    if(key==='Escape'){cancelRegion();return true}
    if(regionSelection.pointer!=null)return true
    if(key==='Enter'){confirmRegion();return true}
    const rect=regionSelection.rect,step=event.ctrlKey ? .001 : .01,axis=['ArrowLeft','ArrowRight'].includes(key)?0:1,delta=['ArrowLeft','ArrowUp'].includes(key)?-step:step
    if(event.shiftKey)rect[axis+2]=Math.max(.001,Math.min(1-rect[axis],rect[axis+2]+delta))
    else rect[axis]=Math.max(0,Math.min(1-rect[axis+2],rect[axis]+delta))
    if(regionSelection.save)reviewKeyboardEdit(regionSelection,comicBounds(regionSelection))
    paintRegions();return true
}
function paintRegions(){
    if(!isComic()||!view)return
    for(const {doc,index} of getContents(view)){
        if(!doc?.body)continue
        doc.querySelectorAll('[data-region-id],[data-region-selection]').forEach(x=>x.remove())
        const img=doc.querySelector('img');if(!img)continue
        if(strings.confirmRegion){
            img.style.touchAction=regionSelection?'none':''
            img.style.webkitTouchCallout=regionSelection?'none':''
        }
        img.style.cursor=regionSelection?'crosshair':'grab'
        const items=annotations.filter(a=>a.annotationKind==='region'&&a.anchor?.page===index&&a.anchor.pageId===view.book.sections[index]?.pageId)
        if(regionSelection?.index===index)items.push({id:null,anchor:{region:regionSelection.rect},color:'blue'})
        for(const annotation of items){
            const [x,y,w,h]=annotation.anchor.region,mark=doc.createElement('div')
            mark.setAttribute('aria-hidden','true')
            if(annotation.id)mark.dataset.regionId=annotation.id;else mark.dataset.regionSelection='true'
            Object.assign(mark.style,{position:'absolute',boxSizing:'border-box',left:`${img.offsetLeft+x*img.clientWidth}px`,top:`${img.offsetTop+y*img.clientHeight}px`,width:`${w*img.clientWidth}px`,height:`${h*img.clientHeight}px`,border:`3px solid ${colors[annotation.color]??colors.yellow}`,background:'transparent',padding:'0',pointerEvents:'none'})
            if(!annotation.id)styleRegionPreview(mark)
            doc.body.append(mark)
        }
    }
    scheduleVisualRegions()
}
async function mountFoliate(book,config){
    book.transformTarget?.addEventListener('data', e=>{
        if (/xhtml|html|svg/.test(e.detail.type)) e.detail.data=Promise.resolve(e.detail.data).then(async value=>safeDocument(typeof value==='string'?value:await value.text()))
    })
    view=document.createElement('foliate-view');content.className='';content.replaceChildren(view)
    const publication=view
    fixedLayout=book.rendition?.layout==='pre-paginated'
        ?new FixedLayoutIntegration(view,book,fixedContents,reportFixedLocation,configureFixedRenderer):null
    fixedLayout?.prepare(config.appearance??{},config.anchor?.page??config.anchor?.index??0)
    view.history.addEventListener('index-change',reportNavigation)
    view.addEventListener('load',({detail:{doc,index}})=>{
        observePublicationFocus(doc,publication)
        protectSelectionDrag(doc,publication)
        doc.addEventListener('pointerdown',userNavigation,{passive:true})
        doc.addEventListener('wheel',userNavigation,{passive:true})
        doc.addEventListener('touchstart',userNavigation,{passive:true})
        if(typography.fontFamily){
            const font=localFont,owner=view
            protectSpecializedFonts(doc).disabled=!!prefs.publisher
            applyFontFamily(doc,prefs.publisher?null:font.family)
            installLocalFont(doc,font,()=>owner===view&&font===localFont).then(async installed=>{
                if(!installed||owner!==view||font!==localFont||prefs.publisher)return
                await doc.fonts.ready
                if(font===localFont&&getContents(view).some(x=>x.doc===doc)){
                    view.renderer.render?.()
                    await paintEpub()
                }
            }).catch(error=>emit('navigationError',{message:String(error)}))
        }
        if(isComic()){fixedContents.set(doc,{index});setupComicPage(doc,index);return}
        if(view.isFixedLayout){
            const overlayer=new Overlayer();fixedContents.set(doc,{index,overlayer})
            doc.documentElement.append(overlayer.element)
            const observer=new ResizeObserver(()=>overlayer.redraw());observer.observe(doc.documentElement)
            doc.fonts?.ready?.then(()=>paintEpub());requestAnimationFrame(()=>paintEpub())
        }
        doc.addEventListener('selectionchange',()=>{
            if(typographyWork.active&&typographyWork.canRestore(typographyWork.active))return
            if(view===publication)reportEpubSelection(doc,index)
        })
        doc.addEventListener('click',e=>{
            if(!doc.getSelection()?.isCollapsed)return
            const part=getContents(view).find(x=>x.doc===doc),[cfi,range]=part?.overlayer?.hitTest({x:e.clientX,y:e.clientY})??[]
            if(cfi&&cfi!=='busybooks-speaking')activateTextAnnotation(cfi,range,doc,e)
        })
        doc.body?.setAttribute('tabindex','0');doc.addEventListener('keydown',keys)
        doc.addEventListener('dblclick',e=>{
            if(e.target.tagName?.toLowerCase()==='img'){
                const dialog=document.createElement('dialog'),img=document.createElement('img')
                img.src=e.target.src;img.alt=e.target.alt;dialog.append(img);dialog.addEventListener('close',()=>dialog.remove());dialog.addEventListener('click',()=>dialog.close());document.body.append(dialog);dialog.showModal()
            }
        })
    })
    view.addEventListener('relocate',({detail:d})=>{
        if(fixedLayout?.busy)return
        const index=view.resolveCFI(d.cfi)?.index??0
        currentRange=d.range
        if(isComic()){
            reportLocation({anchor:comicAnchor(book,index),progress:(index+1)/book.sections.length,reference:`${strings.page} ${index+1}`,text:'',noText:true})
            book.releaseExcept(new Set(getContents(view).map(x=>x.index)))
            paintRegions();return
        }
        reportEpubLocation({printPage:d.pageItem?.label,tocHref:d.tocItem?.href,tocId:d.tocItem?.id==null?null:`outline:${d.tocItem.id}`,anchor:textAnchor(d.cfi,index),progress:d.fraction??0,chapter:d.tocItem?.label??'',reference:d.pageItem?.label?`${strings.printPage} ${d.pageItem.label}`:[d.tocItem?.label,`${Math.round((d.fraction??0)*1000)/10}%`].filter(Boolean).join(' · '),text:d.range?.toString()??getContents(view).find(x=>x.index===index)?.doc?.body?.innerText??'',screenPage:d.location?.current,totalScreens:d.location?.total})
    })
    view.addEventListener('external-link',e=>{e.preventDefault();emit('external',{url:e.detail.href_})})
    view.addEventListener('link',e=>{
        userNavigation();emit('navigationJump');remember()
        const a=e.detail.a,type=a.getAttributeNS('http://www.idpf.org/2007/ops','type')??a.getAttribute('epub:type')??''
        if(type.split(/\s+/).includes('noteref')||a.getAttribute('role')==='doc-noteref'){
            e.preventDefault();showFootnote(e.detail.href,location.anchor?.index??0,null,a).catch(error=>emit('navigationError',{message:String(error)}))
        }else if(fixedLayout){
            e.preventDefault()
            queueNavigation(async()=>{await gotoEpub({href:e.detail.href});remember()}).catch(error=>emit('navigationError',{message:String(error)}))
        }
    })
    view.addEventListener('create-overlay',()=>paintEpub())
    view.addEventListener('draw-annotation',({detail:{draw,annotation}})=>draw(Overlayer.highlight,{color:colors[annotation.color]??colors.yellow}))
    await view.open(book)
    fixedLayout?.style()
    typography=view.isFixedLayout?noTypography:reflowableTypography
    emit('metadata',{title:book.metadata?.title,author:book.metadata?.author,fixed:view.isFixedLayout,typography,...(isComic()?{pages:book.sections.length,labels:book.sections.map((_,i)=>String(i+1))}:{})})
    await applyAppearance(config.appearance??{})
    if(isComic()&&config.anchor?.pageId&&book.sections[config.anchor.page]?.pageId!==config.anchor.pageId)throw Error('Saved comic page identity does not match')
    const saved=isComic()?{index:config.anchor?.page??0}:config.anchor?.cfi?epubNavigation(config.anchor):null
    if(fixedLayout){
        const target=saved??(config.anchor?.cfi?epubNavigation(config.anchor):{index:0})
        await fixedLayout.goTo(target)
    }
    else if(saved&&!saved.anchor){await view.renderer.goTo(saved);view.history.pushState(saved.index)}
    else await view.init({lastLocation:config.anchor?.cfi,showTextStart:!config.anchor?.cfi})
    if(!getContents(view).some(({doc})=>doc?.documentElement&&!doc.querySelector('parsererror')))
        throw book.takeLoadError?.()??Error('Publication did not produce a readable first document')
    await applyAppearance(config.appearance??{})
    annotations=config.annotations??annotations;await paintEpub()
    if(fixedLayout)remember()
    if(isComic()){await verifyComicPage();restoreComicPosition(config.anchor);paintRegions()}
    const owner=session;requestAnimationFrame(()=>setTimeout(()=>enrichEpubOutline(book,owner).catch(error=>{if(owner===session&&view?.book===book)emit('metadata',{outlineFailed:true});emit('diagnostic',{stage:'outline',message:'Publication outline unavailable'})}),0))
}
async function showFootnote(href,sourceIndex,selectedCFI,sourceLink=null){
    const epoch=++noteGeneration,publication=view,ownerSession=session
    for(const old of document.querySelectorAll('dialog.footnote[open]'))old.close()
    const resolved=await view.resolveNavigation(href),section=view.book.sections[resolved.index]
    const original=await section.createDocument()
    const doc=new DOMParser().parseFromString(safeDocument(new XMLSerializer().serializeToString(original)),'application/xhtml+xml')
    if(epoch!==noteGeneration)return
    const target=resolved.anchor(doc),node=target instanceof Range?target.commonAncestorContainer:target
    if(!node?.nodeType)throw Error('Footnote target is unavailable')
    const dialog=document.createElement('dialog'),urls=[];dialog.className='footnote';dialog.setAttribute('aria-label',strings.footnote??'')
    const root=node.nodeType===Node.TEXT_NODE?node.parentElement:node,article=document.createElement('article'),clone=document.importNode(root,true)
    const originals=new WeakMap(),copies=new WeakMap()
    function map(from,to){originals.set(to,from);copies.set(from,to);for(let i=0;i<from.childNodes.length;i++)map(from.childNodes[i],to.childNodes[i])}
    map(root,clone);clone.removeAttribute('hidden')
    const rootStyle=document.createElement('span').style
    rootStyle.cssText=clone.getAttribute('style')??'';rootStyle.removeProperty('display');clone.setAttribute('style',rootStyle.cssText)
    article.append(clone);article.dir=doc.documentElement.dir||view.book.dir||'ltr';article.lang=doc.documentElement.lang||view.language?.canonical||'';dialog.append(article)
    await styleFootnote(dialog)
    function toCopy(range){const result=document.createRange(),start=copies.get(range.startContainer),end=copies.get(range.endContainer);if(!start||!end)return null;result.setStart(start,range.startOffset);result.setEnd(end,range.endOffset);return result}
    const overlayer=new Overlayer();overlayer.element.style.position='fixed';dialog.append(overlayer.element)
    if(strings.confirmRegion)overlayer.element.setAttribute('aria-hidden','true')
    const state={dialog,doc,index:resolved.index,overlayer,toCopy,drawn:new Set()}
    function changed(){
        const s=document.getSelection();if(!s?.rangeCount||s.isCollapsed){if(selection?.note){dropSelection(document)}return}
        const range=s.getRangeAt(0);if(!article.contains(range.commonAncestorContainer))return
        const mapped=doc.createRange(),start=originals.get(range.startContainer),end=originals.get(range.endContainer)
        mapped.setStart(start??root,start?range.startOffset:0);mapped.setEnd(end??root,end?range.endOffset:root.childNodes.length)
        const progress=view.getProgressOf(resolved.index,mapped)
        selected({note:true,text:s.toString(),anchor:textAnchor(view.getCFI(resolved.index,mapped),resolved.index),reference:progress.pageItem?.label?`${strings.printPage} ${progress.pageItem.label}`:progress.tocItem?.label??location.reference??''},range)
    }
    document.addEventListener('selectionchange',changed)
    dialog.addEventListener('scroll',()=>overlayer.redraw(),{passive:true})
    const observer=new ResizeObserver(()=>overlayer.redraw());observer.observe(article)
    dialog.addEventListener('click',e=>{if(!document.getSelection()?.isCollapsed)return;const[cfi,range]=overlayer.hitTest({x:e.clientX,y:e.clientY});if(cfi&&cfi!=='busybooks-speaking')activateTextAnnotation(cfi,range,document,e)})
    for(const img of article.querySelectorAll('img[src]')){
        const path=section.resolveHref(img.getAttribute('src'));img.removeAttribute('srcset')
        if(view.book.isExternal(path)){img.removeAttribute('src');continue}
        const blob=await view.book.loadBlob(path,view.book.resourceTypes?.get(path))
        if(blob){const url=URL.createObjectURL(blob);urls.push(url);img.src=url}
    }
    const close=()=>{observer.disconnect();document.removeEventListener('selectionchange',changed);if(noteView===state)noteView=null;if(selection?.note){dropSelection(document)}for(const url of urls)URL.revokeObjectURL(url);dialog.remove()}
    dialog.addEventListener('close',close);dialog.addEventListener('cancel',close)
    dialog.addEventListener('click',async e=>{
        const a=e.target.closest('a[href]')
        if(!a){if(e.target===dialog)dialog.close();return}
        e.preventDefault();dialog.close()
        const href=section.resolveHref(a.getAttribute('href')),type=a.getAttributeNS('http://www.idpf.org/2007/ops','type')??a.getAttribute('epub:type')??''
        if(type.split(/\s+/).includes('backlink')||a.getAttribute('role')==='doc-backlink')return
        if(publication!==view||ownerSession!==session||epoch!==noteGeneration)return
        if(publication.book.isExternal(href)){emit('external',{url:href});return}
        try{
            await followFootnoteLink(href,sourceIndex,sourceLink,publication,epoch,ownerSession)
        }
        catch(error){emit('navigationError',{message:String(error)})}
    })
    if(epoch!==noteGeneration){close();return}
    document.body.append(dialog);dialog.showModal();noteView=state;await paintNote()
    if(selectedCFI){const resolved=await view.resolveNavigation(selectedCFI),range=toCopy(resolved.anchor(doc));if(range){ownRange(document,range,true);const s=document.getSelection();s.removeAllRanges();s.addRange(range)}}
}
async function followFootnoteLink(href,sourceIndex,sourceLink,publication,epoch,ownerSession){
    const current=()=>publication===view&&ownerSession===session&&epoch===noteGeneration
    if(!current())return
    const target=await publication.resolveNavigation(href)
    if(!current())return
    if(sourceLink&&target?.index===sourceIndex){
        const destination=target.anchor?.(sourceLink.ownerDocument)
        if(destination===sourceLink||destination===sourceLink.parentElement&&destination?.localName==='sup')return
    }
    const navigate=async()=>{
        if(!current())return
        userNavigation();emit('navigationJump');remember()
        if(fixedLayout?.view===publication){
            await gotoEpub({href})
            if(current())remember()
        }else await publication.goTo(href)
    }
    if(fixedLayout?.view===publication)await queueNavigation(navigate)
    else await navigate()
}
async function paintNote(){
    const state=noteView;if(!state)return
    for(const cfi of state.drawn)state.overlayer.remove(cfi);state.drawn.clear()
    for(const a of [...annotations.filter(item=>item.annotationKind==='highlight'),...(spokenAnchor?.cfi?[{anchor:spokenAnchor,color:'speech'}]:[])]){if(!a.anchor?.cfi||a.anchor.index!=null&&a.anchor.index!==state.index)continue
        const resolved=await view.resolveNavigation(a.anchor.cfi);if(noteView!==state)return
        if(resolved.index!==state.index)continue
        const range=state.toCopy(resolved.anchor(state.doc));if(range){const key=a.color==='speech'?'busybooks-speaking':a.anchor.cfi;state.overlayer.add(key,range,a.color==='speech'?Overlayer.underline:Overlayer.highlight,{color:a.color==='speech'?cssColor(chrome.accent):colors[a.color]??colors.yellow});state.drawn.add(key)}
    }
}
function epubNavigation(anchor){
    if(activeFormat==='fb2'&&(anchor.kind!=='fb2'||anchor.version!==1||view.book.sections[anchor.index]?.identity!==anchor.section))throw Error('FB2 locator section does not match this book')
    const parsed=CFI.parse(anchor.cfi),resolved=view.resolveNavigation(anchor.cfi)
    // The engine emits section-only CFIs for fixed pages without a text range.
    // Such a durable location has no in-document range for CFI.toRange().
    return (parsed.parent??parsed).length>1?resolved:{index:anchor.index??resolved.index}
}
// Foliate replaces the current iframe before the next chapter loads. On
// iPad, retain the outgoing pixels for the replacement, without animating
// or adding a second document. Navigation remains independent of capture.
async function turnChapter(navigate){
    if(!strings.confirmRegion||fixedLayout||!view||!document.startViewTransition||
        document.visibilityState!=='visible')return navigate()
    const publication=view,owner=session,revision=selectionRevision
    let work
    const update=()=>work??=Promise.resolve().then(()=>{
        if(view===publication&&session===owner&&revision===selectionRevision)return navigate()
    })
    let transition
    try{transition=document.startViewTransition(update)}
    catch{return update()}
    // A resize, hidden view or newer transition can skip capture. WebKit
    // still runs the update callback. Never repeat a failed navigation.
    transition.ready.catch(()=>{})
    transition.finished.catch(()=>{})
    const release=setTimeout(()=>transition.skipTransition(),450)
    try{await transition.updateCallbackDone}finally{clearTimeout(release)}
}
function epubHistory(direction){
    const publication=view
    if(!strings.confirmRegion||!document.startViewTransition)return publication.history[direction]()
    return turnChapter(async()=>{
        // History dispatches popstate synchronously. Listen for the resulting
        // renderer relocation, and release the listener even at a history edge.
        if(!(direction==='back'?publication.history.canGoBack:publication.history.canGoForward))return
        let release
        const relocated=new Promise(resolve=>{release=resolve})
        publication.addEventListener('relocate',release,{once:true})
        const fallback=setTimeout(release,450)
        try{publication.history[direction]();await relocated}
        finally{clearTimeout(fallback);publication.removeEventListener('relocate',release)}
    })
}
async function gotoEpub(anchor){
    view.book?.takeLoadError?.()
    if(isComic()){if(anchor.pageId&&view.book.sections[anchor.page]?.pageId!==anchor.pageId)throw Error('Comic page identity does not match');await fixedLayout.goTo({index:anchor.page??anchor.index??Number(anchor.href)},{preferences:prefs});await verifyComicPage();restoreComicPosition(anchor);paintRegions();return}
    const target=anchor.cfi??anchor.href??(anchor.fraction!=null?{fraction:anchor.fraction}:anchor.index)
    if(!anchor.cfi){
        if(fixedLayout){await fixedLayout.goTo(await view.resolveNavigation(target),{preferences:prefs});return}
        return turnChapter(async()=>{
            const resolved=await view.goTo(target)
            if(!resolved)throw view.book?.takeLoadError?.()??Error(strings.navigationInterrupted)
        })
    }
    const resolved=epubNavigation(anchor)
    if(!resolved.anchor){
        if(fixedLayout)await fixedLayout.goTo(resolved,{preferences:prefs})
        else if(!await view.goTo(resolved.index))throw view.book?.takeLoadError?.()??Error(strings.navigationInterrupted)
        return
    }
    const sourceView=view,revision=selectionRevision
    const original=await view.book.sections[resolved.index].createDocument()
    if(view!==sourceView||revision!==selectionRevision)return
    const doc=new DOMParser().parseFromString(safeDocument(new XMLSerializer().serializeToString(original)),'application/xhtml+xml'),range=resolved.anchor(doc)
    let node=range.startContainer.nodeType===Node.ELEMENT_NODE?range.startContainer:range.startContainer.parentElement
    for(;node;node=node.parentElement){const type=node.getAttributeNS('http://www.idpf.org/2007/ops','type')??node.getAttribute('epub:type')??'',role=node.getAttribute('role')
        if(type.split(/\s+/).some(x=>x==='footnote'||x==='endnote')||role==='doc-footnote'||role==='doc-endnote'){
            const note=doc.createRange();note.selectNodeContents(node);await showFootnote(view.getCFI(resolved.index,note),location.anchor?.index??0,target);return
        }
    }
    // Resolve against the live section, including selectionchange events
    // delivered before the asynchronous Foliate navigation returns.
    const intent=selectionIntent={view,index:resolved.index,anchor:resolved.anchor,revision}
    try{
        if(fixedLayout)await fixedLayout.goTo(resolved,{select:true,preferences:prefs})
        else{
            await view.select(target)
            const failure=sourceView.book?.takeLoadError?.();if(failure)throw failure
        }
        if(intent!==selectionIntent||view!==sourceView||revision!==selectionRevision)return
        const part=getContents(view).find(part=>part.index===resolved.index)
        if(part)reportEpubSelection(part.doc,resolved.index,false)
    }finally{if(selectionIntent===intent)selectionIntent=null}
}
async function paintEpub(){
    if(!view)return
    if(isComic()){paintRegions();return}
    for(const a of annotations)if(a.anchor?.cfi&&a.annotationKind==='highlight'){
        try{
            if(fixedLayout){
                const resolved=await view.resolveNavigation(a.anchor.cfi)
                const part=getContents(view).find(part=>part.index===resolved?.index)
                if(part?.overlayer){part.overlayer.remove(a.anchor.cfi);part.overlayer.add(a.anchor.cfi,resolved.anchor(part.doc),Overlayer.highlight,{color:colors[a.color]??colors.yellow})}
            }else await view.addAnnotation({value:a.anchor.cfi,color:a.color})
        }catch{
            // An old CFI may refer to nodes absent from this edition or frame.
            // The document must open so the sidebar can recover its note.
        }
    }
    await paintSpeaking()
}
async function paintSpeaking(){
    if(view){
        for(const part of getContents(view)){
            // Only the painted SVG rectangles are decorative. Keep the
            // underlying publication and the separate marker buttons exposed.
            if(strings.confirmRegion)part.overlayer?.element?.setAttribute('aria-hidden','true')
            part.overlayer?.remove('busybooks-speaking')
            if(!spokenAnchor?.cfi)continue
            const resolved=await view.resolveNavigation(spokenAnchor.cfi)
            if(resolved.index===part.index){const range=resolved.anchor(part.doc);part.overlayer?.add('busybooks-speaking',range,Overlayer.underline,{color:cssColor(chrome.accent),width:3,writingMode:getComputedStyle(part.doc.documentElement).writingMode})}
        }
    }else paintPdf()
    if(noteView)await paintNote()
}
async function styleFootnote(dialog){
    if(!typography.fontFamily&&!typography.textMetrics)return
    const font=localFont,appearance=prefs,owner=view,current=()=>font===localFont&&appearance===prefs&&owner===view
    if(typography.fontFamily&&!await installLocalFont(document,font,current))return false
    if(!current())return false
    let style=dialog.querySelector('style[data-busybooks-typography]')
    if(!style){style=document.createElement('style');style.setAttribute('data-busybooks-typography','');dialog.append(style)}
    style.textContent=typographyCSS(appearance,font.family,'.footnote article',typography)
    if(typography.fontFamily)applyFontFamily(dialog.querySelector('article'),appearance.publisher?null:font.family)
    return true
}
function resolvedPageColor(p){return p.color==='system'?(p.systemDark?'dark':'light'):p.color}
function pageTint(p,invert=true){
    const color=resolvedPageColor(p)
    return invert&&color==='dark'?'invert(1) hue-rotate(180deg)':color==='sepia'?'sepia(.3)':'none'
}
function css(p) {
    const color=resolvedPageColor(p),dark=color==='dark'
    const bg=dark?'#202124':color==='sepia'?'#f4ecd8':'#ffffff', fg=dark?'#eeeeec':'#242424'
    // PDF canvases and fixed pages share the effective page color. Reflowable
    // documents receive background/text CSS instead; comics keep their colors.
    document.body.style.setProperty('--book-bg',bg);document.body.style.setProperty('--book-foreground',fg)
    document.body.style.setProperty('--page-bg','#ffffff')
    document.body.style.setProperty('--page-tint',pageTint(p))
    // Foliate installs these styles before emitting section load. Family is
    // applied only through controlled properties AFTER specialist capture, so
    // the load handler always measures the publication's original families.
    return `:root,body{color-scheme:${dark?'dark':'light'};background:${bg}!important;color:${fg}!important;--overlayer-highlight-opacity:.3}${typographyCSS(p,localFont.family,'',{...typography,fontFamily:false})}img,svg{max-width:100%}::selection{background:${cssColor(chrome.selection??0x663584e4)}}`
}
async function applyAppearance(p,restoring=null){
    if(isComic())captureComicLocation()
    const owner=view,previousWork=typographyWork.active,work=typographyWork.begin(location.anchor),original=location
    work.selections=restoring?.selections??(previousWork?.navigation===work.navigation?previousWork.selections:captureEpubSelections())
    work.previous=restoring??previousWork?.previous??{prefs,localFont,fontSignature}
    const next={...prefs,...p}
    if(next.color==='system'&&next.systemDark===undefined)next.systemDark=matchMedia('(prefers-color-scheme: dark)').matches
    // Hosts without a local font resolver can still use CSS generic families.
    // Never interpolate a publication or user-supplied family name as CSS.
    const generic=['serif','sans-serif','monospace'].includes(next.font)?next.font:'serif'
    const signature=JSON.stringify([next.publisher,next.resolvedFont,generic])
    let font=restoring?.localFont??localFont
    if(!restoring&&typography.fontFamily&&signature!==fontSignature){
        font=next.publisher?{family:'serif',faces:[]}:next.resolvedFont
            ?createLocalFont(next.resolvedFont):{family:generic,faces:[]}
    }
    const current=()=>owner===view&&typographyWork.current(work)
    try{
        if(typography.fontFamily){
            const docs=(getContents(view)??[]).map(part=>part.doc)
            if(noteView)docs.push(document)
            await Promise.all(docs.map(doc=>prepareLocalFont(doc,font)))
            if(!current())return false
        }
        prefs=next;localFont=font;fontSignature=signature
        if(view){
            if(fixedLayout){
                const index=work.anchor?.page??work.anchor?.index??fixedLayout.activeIndex
                const target=work.anchor?.cfi?epubNavigation(work.anchor):{index}
                await fixedLayout.goTo(target,{preferences:prefs})
                if(!current())return false
            }
            const r=view.renderer
            view.style.setProperty('--page-tint',isComic()?'none':pageTint(prefs,view.isFixedLayout))
            r.setAttribute('gap',`${Math.min(30,((p.margin??32)*2/Math.max(1,content.clientWidth))*100)}%`);r.setAttribute('flow',p.flow??'paginated');r.setAttribute('margin',`${p.margin??32}px`)
            r.setAttribute('max-inline-size',`${p.width??720}px`);r.setAttribute('max-column-count',p.spread?'2':'1')
            r.setAttribute('zoom',p.zoom??'fit-page')
            if(typography.fontFamily||typography.textMetrics){
                for(const {doc} of getContents(view)){
                    if(typography.fontFamily){
                        const protectedStyle=protectSpecializedFonts(doc)
                        protectedStyle.disabled=!!p.publisher
                        applyFontFamily(doc,p.publisher?null:font.family)
                        await installLocalFont(doc,font,current)
                    }
                    if(!current())return false
                }
                r.setStyles?.(css(prefs))
                for(const {doc} of getContents(view)){
                    // FontFace readiness plus FontFaceSet.ready includes the
                    // document layout that consumes the new fonts. Force style
                    // evaluation before reading the current ready promise.
                    doc.documentElement.getBoundingClientRect()
                    await doc.fonts.ready
                    if(!current())return false
                }
                // Foliate's public render() expands columns synchronously.
                // renderer.goTo awaits anchor layout/scroll without history.pushState.
                r.render?.()
            }else css(prefs)
            if(isComic()&&work.anchor?.page!=null)restoreComicPosition(work.anchor)
            if(!fixedLayout&&typographyWork.canRestore(work)&&work.anchor?.cfi)await r.goTo(epubNavigation(work.anchor))
            if(!current())return false
            for(const dialog of document.querySelectorAll('dialog.footnote[open]'))await styleFootnote(dialog)
            if(!current())return false
            await paintEpub()
            if(!current())return false
            restoreEpubSelections(work)
            if(typographyWork.canRestore(work)&&lastEpubRelocation&&work.anchor){
                const settled={...lastEpubRelocation,anchor:work.anchor,progress:original.progress}
                pinnedTypographyLocation={view,anchor:work.anchor,progress:original.progress}
                typographyWork.finish(work);reportLocation(settled)
            }
        }else if(pdf){css(prefs);await relayoutPdf(work.anchor,true);if(!current())return false}
        return true
    }finally{typographyWork.finish(work)}
}
async function cancelAppearance(){
    const work=typographyWork.active
    if(!work)return true
    const previous={...work.previous,...(typographyWork.canRestore(work)?{selections:work.selections}:{})}
    typographyWork.finish(work)
    // Restore the last settled snapshot. Its faces are already prepared, and
    // restoration captures the current logical passage after any navigation.
    return applyAppearance(previous.prefs,previous)
}

async function openPdf(config){
    invalidatePdfSelection()
    content.className='pdf'
    pdf=await pdfjs.getDocument({data:new Uint8Array(await (await fetch('publication')).arrayBuffer()),isEvalSupported:false,enableXfa:false,cMapUrl:new URL('./vendor/pdfjs/cmaps/',import.meta.url).href,cMapPacked:true,standardFontDataUrl:new URL('./vendor/pdfjs/standard_fonts/',import.meta.url).href,wasmUrl:new URL('./vendor/pdfjs/wasm/',import.meta.url).href,iccUrl:new URL('./vendor/pdfjs/iccs/',import.meta.url).href}).promise
    pdfSelectionOwner={publication:pdf,session}
    labels=Array.from({length:pdf.numPages},(_,i)=>String(i+1))
    // Labels are optional and must not precede the required visible passage.
    // Get the saved passage onto the screen before optional metadata, a full
    // outline traversal or a second render of the cover. Large publications and
    // malformed optional entries must not hold first-page readiness hostage.
    const details={pages:pdf.numPages,fixed:true}
    emit('metadata',{...details,labels,labelsPending:true})
    annotations=config.annotations??annotations;prefs=config.appearance??{};css(prefs)
    let layout=relayoutPdf(config.anchor??{page:0,y:0}),usable=await layout
    while(!usable&&pdfLayout&&pdfLayout!==layout){layout=pdfLayout;usable=await layout}
    if(!usable)return false
    content.addEventListener('scroll',()=>{
        if(layingOut||pdfLayoutPaused)return
        const y=content.scrollTop, page=pages.findIndex(p=>p.element.offsetTop+p.element.offsetHeight>y+content.clientHeight*.25)
        if(page>=0){const p=pages[page];reportLocation({anchor:pdfAnchor(page,Math.max(0,(y-p.element.offsetTop)/p.element.offsetHeight)),progress:(page+1)/pdf.numPages,chapter:'',tocHref:pdfTocHref(page),tocId:pdfTocId(pdfAnchor(page,Math.max(0,(y-p.element.offsetTop)/p.element.offsetHeight))),reference:pdfReference(page),text:p.text??'',noText:p.text!=null&&!p.text.trim()})}
    },{passive:true})
    document.addEventListener('selectionchange',pdfSelection)
    document.addEventListener('click',e=>{
        if(!annotationTap(e)||!document.getSelection()?.isCollapsed)return
        for(const [index,p] of pages.entries())for(const mark of p.element.querySelectorAll('.annotation-mark[data-id]')){
            const r=mark.getBoundingClientRect()
            if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)continue
            const {id,box}=mark.dataset
            activateAnnotation(id,()=>{
                const marks=pages[index]?.element.querySelectorAll('.annotation-mark[data-id]')??[]
                const hit=[...marks].find(item=>item.dataset.id===id&&item.dataset.box===box)
                return hit?annotationBounds(hit.getBoundingClientRect()):null
            })
            return
        }
    })
    requestAnimationFrame(()=>setTimeout(()=>enrichPdf(details,config.generateCover!==false),0))
}
async function enrichPdf(details,generateCover){
    const optional=(stage,work)=>work().catch(error=>{if(stage==='outline')emit('metadata',{outlineFailed:true});emit('diagnostic',{stage,message:'Optional publication metadata unavailable'})})
    await Promise.all([
        optional('labels',async()=>{labels=await pdf.getPageLabels()??labels;emit('metadata',{labels})}),
        optional('metadata',async()=>{const {info={}}=await pdf.getMetadata();Object.assign(details,{title:info.Title,author:info.Author,language:info.Lang});emit('metadata',details)}),
        optional('outline',enrichPdfOutline),
        ...(generateCover?[optional('cover',async()=>{
            const page=await pdf.getPage(1),viewport=page.getViewport({scale:160/page.getViewport({scale:1}).width}),canvas=document.createElement('canvas')
            canvas.width=viewport.width;canvas.height=Math.min(1000,viewport.height)
            await page.render({canvasContext:canvas.getContext('2d'),viewport,intent:'print'}).promise
            details.cover=canvas.toDataURL();emit('metadata',details)
        })]:[]),
    ])
}
async function enrichPdfOutline(){
            const owner=session,publication=pdf,revision=++outlineRevision
            const sources=[],pending=(await publication.getOutline()??[]).map(item=>({item,depth:0})).reverse()
            while(pending.length){const {item,depth}=pending.pop();if(sources.length>=100000)throw Error('Outline exceeds its record limit')
                sources.push({item,depth});for(let i=(item.items?.length??0)-1;i>=0;i--)pending.push({item:item.items[i],depth:depth+1})}
            const toc=sources.map(({item,depth},i)=>({id:`outline:${i}`,label:item.title??'',href:'',depth}))
            if(owner!==session||pdf!==publication)return
            pdfToc=toc;pdfOutlinePositions.clear();publishOutline(toc,revision)
            await resolveOutline(toc,async(entry,i)=>{const dest=sources[i].item.dest;if(!dest)return null
                let position
                const anchor=await destinationAnchor(dest,value=>position=value)
                if(owner!==session||revision!==outlineRevision||pdf!==publication)return null
                if(!validPage(anchor.page,publication.numPages))throw Error('PDF outline destination outside publication')
                pdfOutlinePositions.set(entry.id,position)
                return {anchor,href:String(anchor.page)}
            },revision,owner)
            if(owner===session&&(pdf??view?.book)===publication&&location.anchor?.page!=null)reportLocation({...location,tocId:pdfTocId(location.anchor),tocHref:pdfTocHref(location.anchor.page)})

}
let pdfToc=[]
const pdfOutlinePositions=new Map()
function pdfTocHref(page){return pdfToc.filter(x=>x.href!==''&&Number(x.href)<=page).at(-1)?.href}
function pdfTocId(anchor){
    const page=anchor?.page;if(!Number.isInteger(page))return null
    const viewport=pages[page]?.viewport
    const point=target=>target.point??(target.rect?[target.rect[0],target.rect[3]]:null)
    const position=(target,id)=>target.page===page&&point(target)&&viewport
        ?viewport.convertToViewportPoint(...point(target))[1]/viewport.height
        :pdfOutlinePositions.get(id)??target.y??0
    const y=position(anchor);let chosen=null
    for(const entry of pdfToc){const target=entry.anchor;if(!target)continue
        if(target.page<page||(target.page===page&&position(target,entry.id)<=y+1e-6)){
            if(!chosen||target.page>chosen.anchor.page||(target.page===chosen.anchor.page&&position(target,entry.id)>=position(chosen.anchor,chosen.id)))chosen=entry
        }
    }return chosen?.id??null
}
function pdfReference(page){return `${strings.page} ${labels[page]||page+1}` }
async function destination(dest){
    if(typeof dest==='string') dest=await pdf.getDestination(dest)
    if(!dest)throw Error('PDF destination is unavailable')
    return typeof dest[0]==='number'?dest[0]:await pdf.getPageIndex(dest[0])
}
async function destinationAnchor(dest,position){
    if(typeof dest==='string')dest=await pdf.getDestination(dest)
    const index=await destination(dest),page=await pdf.getPage(index+1),mode=dest?.[1]?.name
    let anchor={page:index,y:0}
    if(mode==='XYZ')anchor={page:index,point:[dest[2]??page.view[0],dest[3]??page.view[3]]}
    else if(mode==='FitH'||mode==='FitBH')anchor={page:index,point:[page.view[0],dest[2]??page.view[3]]}
    else if(mode==='FitV'||mode==='FitBV')anchor={page:index,point:[dest[2]??page.view[0],page.view[3]]}
    else if(mode==='FitR'){
        const rect=dest.slice(2,6)
        if(rect.length!==4||!rect.every(Number.isFinite)||rect[0]>=rect[2]||rect[1]>=rect[3])throw Error('PDF destination is unavailable')
        anchor={page:index,rect}
    }
    if(anchor.point&&!anchor.point.every(n=>Number.isFinite(n)&&Math.abs(n)<=10000000))throw Error('PDF destination is unavailable')
    if(anchor.rect&&!anchor.rect.every(n=>Number.isFinite(n)&&Math.abs(n)<=10000000))throw Error('PDF destination is unavailable')
    if(position){const viewport=page.getViewport({scale:1}),point=anchor.point??(anchor.rect?[anchor.rect[0],anchor.rect[3]]:null)
        position(point?viewport.convertToViewportPoint(...point)[1]/viewport.height:anchor.y??0)}
    return anchor
}
function pdfAnchor(index,y=0){
    const p=pages[index],point=p.viewport?.convertToPdfPoint(Math.max(0,content.scrollLeft-p.element.offsetLeft),Math.max(0,y)*p.element.offsetHeight)
    return {page:index,ref:p.ref,y, ...(point?{point}:{})}
}
let observer, layoutGeneration=0, pdfNavigationGeneration=0, renderRunning=0
const renderQueue=[],renderTasks=new Set(),geometry=new Map()
function stopRendering(){
    for(const task of renderTasks)task.cancel()
    renderTasks.clear()
    for(const queued of renderQueue.splice(0))queued.resolve(false)
}
function queuePage(index,epoch=layoutGeneration){
    const data=pages[index];if(!data||data.epoch!==epoch)return Promise.resolve(false)
    if(data.rendering)return data.rendering
    data.rendering=new Promise((resolve,reject)=>{renderQueue.push({index,epoch,resolve,reject,data});pumpPages()})
    return data.rendering
}
async function pumpPages(){
    if(renderRunning>=2||!renderQueue.length)return
    const job=renderQueue.shift();renderRunning++
    try{await renderPage(job.index,job.epoch);job.resolve(job.epoch===layoutGeneration)}
    catch(error){
        job.data.rendering=null;job.data.element.replaceChildren?.()
        if(error?.name==='RenderingCancelledException'||job.epoch!==layoutGeneration)job.resolve(false)
        else job.reject(error)
    }
    finally{renderRunning--;pumpPages();trimPages()}
    pumpPages()
}
function trimPages(){
    const current=location.anchor?.page??0,range=document.getSelection()?.rangeCount?document.getSelection().getRangeAt(0):null,pinned=pdfSelections?.pinnedPages
    for(let i=0;i<pages.length;i++){
        const p=pages[i]
        if(i===navigatingPage||Math.abs(i-current)<=4||!p.element.childNodes.length||pinned?.has(i)||range?.intersectsNode(p.element))continue
        p.element.replaceChildren();p.rendering=null;p.text=null;geometry.get(i)?.cleanup()
    }
}
let pdfLayout,pdfViewport,pdfLayoutPaused=false,pdfLayoutVisibilityRevision=-1,pdfResizePending=false
let pdfSelections=null,pdfSelectionOwner=null,pdfGeometryMayCollapse=false
function invalidatePdfSelection(){
    pdfSelections?.invalidate();pdfGeometryMayCollapse=false
    clearTimeout(selectionTimer)
}
function clearPdfSelection(){
    invalidatePdfSelection()
    // Superseded ranges can remain connected while navigation waits. They
    // must not become eligible for capture as a new geometry selection.
    document.getSelection()?.removeAllRanges?.()
    dropSelection(document)
}
function rememberPdfSelection(){
    pdfSelections??=new PdfSelectionMemory({document,content,getOwner:()=>pdfSelectionOwner,getPages:()=>pages,
        onRestore:(data,range)=>selected(data,range,document,false)})
    pdfSelections.capture(selection)
}
function capturePendingPdfSelectionChange(){
    if(pdfSelections?.ownsPending||pdfGeometryMayCollapse||pdfSelections?.expectedSelection())return
    // A selection-editing gesture can leave the same DOM range in place (for
    // example a scrollbar click). Capture its current outcome, never the old
    // pending operation, if its browser selectionchange has not run yet.
    const native=document.getSelection()
    if(native?.rangeCount&&!native.isCollapsed||selection?.anchor?.segments)pdfSelection()
}
async function restorePdfGeometrySelection(work,epoch){
    if(!work)return
    await pdfSelections.restore(work,{ensurePage:index=>queuePage(index,epoch),
        isCurrent:()=>epoch===layoutGeneration&&pdfSelectionOwner?.publication===pdf})
}
const pdfResumeWaiters=new Set()
function waitForPdfResume(){
    return new Promise(resolve=>{
        let timer
        const finish=visible=>{clearTimeout(timer);pdfResumeWaiters.delete(finish);resolve(visible)}
        pdfResumeWaiters.add(finish)
        // Passage requests already have a bounded application lifetime. A
        // hidden pane must never revive an expired request on a later reveal.
        timer=setTimeout(()=>finish(false),10000)
    })
}
function capturePdfLocation(){
    if(layingOut||pdfLayoutPaused||location.anchor?.page==null)return
    const index=location.anchor.page,p=pages[index]
    if(p?.element.offsetHeight>0)location={...location,anchor:pdfAnchor(index,Math.max(0,content.scrollTop-p.element.offsetTop)/p.element.offsetHeight)}
}
function schedulePdfResize(){
    pdfResizePending=true
    clearTimeout(window.pdfResizeTimer)
    if(pdfLayoutPaused)return
    window.pdfResizeTimer=setTimeout(()=>queueNavigation(async()=>{
        // A timer can already have entered the navigation queue when a newer
        // visibility request pauses layout. Recheck at execution as well.
        if(pdfLayoutPaused)return
        pdfResizePending=false
        if(pdfViewport?.[0]===content.clientWidth&&pdfViewport?.[1]===content.clientHeight){
            const epoch=layoutGeneration
            try{
                if(pdfSelections?.hasSelection&&!pdfSelections.expectedSelection()){
                    await restorePdfGeometrySelection(pdfSelections.beginRelayout(),epoch)
                }
            }finally{
                if(epoch===layoutGeneration){pdfGeometryMayCollapse=false;refreshSelectionGeometry()}
            }
            return
        }
        await relayoutPdf(location.anchor,true)
        refreshSelectionGeometry()
    }).catch(error=>emit('navigationError',{message:String(error)})),150)
}
function layoutVisibility(command){
    const {revision,visible,request}=command
    if(!Number.isSafeInteger(revision)||revision<0||typeof visible!=='boolean'||!Number.isSafeInteger(request))throw Error('Invalid layout visibility request')
    if(revision<pdfLayoutVisibilityRevision){emit('layoutVisibility',{request,revision,visible});return}
    pdfLayoutVisibilityRevision=revision
    if(!pdf){emit('layoutVisibility',{request,revision,visible});return}
    if(visible){
        pdfLayoutPaused=false
        for(const resume of pdfResumeWaiters)resume(true)
        pdfResumeWaiters.clear()
        if(pdfResizePending||pdfViewport?.[0]!==content.clientWidth||pdfViewport?.[1]!==content.clientHeight)schedulePdfResize()
        emit('layoutVisibility',{request,revision,visible})
        return
    }
    capturePdfLocation()
    capturePendingPdfSelectionChange()
    // Hiding can collapse a native range even before a text layer is rebuilt.
    // Its logical source remains owned while input belongs to the other pane.
    pdfGeometryMayCollapse=pdfSelections?.hasSelection===true
    if(pdfGeometryMayCollapse)clearTimeout(selectionTimer)
    pdfLayoutPaused=true
    clearTimeout(window.pdfResizeTimer)
    pdfResizePending=true
    // The caller keeps the native surface visible until this acknowledgement.
    // No later automatic resize may append another frame-dependent render.
    return queueNavigation(async()=>{
        await appearanceOperation;await annotationOperation
        emit('layoutVisibility',{request,revision,visible})
    })
}
function relayoutPdf(anchor,preserveSelection=false){return pdfLayout=layoutPdf(anchor,preserveSelection)}
async function layoutPdf(anchor,preserveSelection=false){
    if(preserveSelection)capturePendingPdfSelectionChange()
    if(!preserveSelection)invalidatePdfSelection()
    const saved=preserveSelection?pdfSelections?.beginRelayout():null
    if(saved){clearTimeout(selectionTimer);pdfGeometryMayCollapse=true}
    const epoch=++layoutGeneration;layingOut=true;navigatingPage=anchor?.page??0
    try{
        stopRendering();observer?.disconnect();content.replaceChildren();pages=[]
        const initial=await pdf.getPage((anchor?.page??0)+1)
        if(epoch!==layoutGeneration)return false
        geometry.set(initial.pageNumber-1,initial)
        const fallback=initial.getViewport({scale:1,rotation:(initial.rotate+(prefs.rotation??0))%360})
        content.style.display=prefs.spread?'flex':'block';content.style.flexWrap='wrap';content.style.alignContent='start';content.style.justifyContent='center'
        for(let i=0;i<pdf.numPages;i++){
            const known=geometry.get(i)
            const base=known?.getViewport({scale:1,rotation:(known.rotate+(prefs.rotation??0))%360})??fallback
            const scale=fitScale(base.width,base.height,content.clientWidth,content.clientHeight,prefs.zoom,prefs.spread)
            const el=document.createElement('section');el.className='pdf-page';el.tabIndex=0;el.setAttribute('aria-label',pdfReference(i));el.style.width=`${base.width*scale}px`;el.style.height=`${base.height*scale}px`;el.dataset.index=i
            if(prefs.flow!=='scrolled'&&i!==(anchor?.page??0)&&!(prefs.spread&&i===(anchor?.page??0)+1))el.hidden=true
            content.append(el);pages.push({element:el,scale,epoch})
        }
        observer=new IntersectionObserver(entries=>{if(pdfLayoutPaused)return;for(const e of entries)if(e.isIntersecting)queuePage(Number(e.target.dataset.index),epoch).catch(error=>{if(epoch===layoutGeneration)emit('navigationError',{message:String(error)})})},{root:content,rootMargin:'400px'})
        for(const p of pages)observer.observe(p.element)
        const rendered=await queuePage(anchor?.page??0,epoch)
        if(!rendered||epoch!==layoutGeneration)return false
        const positioned=await gotoPdf(anchor??{page:0},epoch)
        if(positioned!==false&&epoch===layoutGeneration)await restorePdfGeometrySelection(saved,epoch)
        return positioned!==false&&epoch===layoutGeneration
    }finally{
        pdfSelections?.abandon(saved)
        if(epoch===layoutGeneration){
            layingOut=false;pdfGeometryMayCollapse=false;pdfViewport=[content.clientWidth,content.clientHeight]
            // Failed rebuilding can have suppressed the browser's collapsed
            // event. Reconcile only this current allocation, never a newer one.
            refreshSelectionGeometry()
        }
    }
}
async function renderPage(index,epoch){
    const data=pages[index];if(!data||data.epoch!==epoch)return
    const page=await pdf.getPage(index+1);if(epoch!==layoutGeneration)return
    geometry.set(index,page);data.ref=page.ref
    const base=page.getViewport({scale:1,rotation:(page.rotate+(prefs.rotation??0))%360})
    data.scale=fitScale(base.width,base.height,content.clientWidth,content.clientHeight,prefs.zoom,prefs.spread)
    const viewport=page.getViewport({scale:data.scale,rotation:(page.rotate+(prefs.rotation??0))%360});data.viewport=viewport
    const el=data.element
    // Correcting an estimated placeholder above the viewport must not move the
    // current passage. Every page is fitted against its own rotated geometry.
    const current=pages[location.anchor?.page],before=current?.element.offsetTop
    el.style.width=`${viewport.width}px`;el.style.height=`${viewport.height}px`
    if(before!=null)content.scrollTop+=current.element.offsetTop-before
    const canvas=document.createElement('canvas'),ratio=Math.min(2,window.devicePixelRatio||1,Math.sqrt(16777216/(viewport.width*viewport.height)),8192/Math.max(viewport.width,viewport.height))
    canvas.width=Math.ceil(viewport.width*ratio);canvas.height=Math.ceil(viewport.height*ratio);el.append(canvas)
    const task=page.render({canvasContext:canvas.getContext('2d'),viewport,transform:[ratio,0,0,ratio,0,0]});renderTasks.add(task)
    try{await task.promise}finally{renderTasks.delete(task)}
    if(epoch!==layoutGeneration)return
    const text=await pageTextContent(page);if(epoch!==layoutGeneration)return
    data.text=pdfText(text.items).text
    const layer=document.createElement('div');layer.className='textLayer';layer.style.setProperty('--scale-factor',data.scale);layer.style.setProperty('--total-scale-factor',data.scale);el.append(layer)
    const textTask=new pdfjs.TextLayer({textContentSource:text,container:layer,viewport});renderTasks.add(textTask)
    try{await textTask.render()}finally{renderTasks.delete(textTask)}
    if(epoch!==layoutGeneration)return
    const links=await page.getAnnotations();if(epoch!==layoutGeneration)return
    for(const a of links)if(a.subtype==='Link'){
        const box=viewport.convertToViewportRectangle(a.rect),link=document.createElement('a');link.href='#';link.className='pdf-link';link.tabIndex=0;link.setAttribute('aria-label',a.url??(a.dest?strings.page:''))
        Object.assign(link.style,{left:`${Math.min(box[0],box[2])}px`,top:`${Math.min(box[1],box[3])}px`,width:`${Math.abs(box[2]-box[0])}px`,height:`${Math.abs(box[3]-box[1])}px`})
        link.addEventListener('click',async e=>{
            e.preventDefault()
            try{
                if(a.url)emit('external',{url:a.url})
                else {clearPdfSelection();emit('navigationJump');await queueNavigation(async()=>{userNavigation();remember();await gotoPdf(await destinationAnchor(a.dest));remember()})}
            }catch(error){emit('navigationError',{message:String(error)})}
        })
        el.append(link)
    }
    if(location.anchor?.page===index)emit('pageText',{page:index,noText:!data.text.trim(),text:data.text})
    paintPdf()
}
async function gotoPdf(anchor,epoch=layoutGeneration){
    const index=typeof anchor==='number'?anchor:anchor.page
    if(!validPage(index,pdf.numPages)){emit('navigationError',{message:strings.invalidPage});return false}
    const navigation=++pdfNavigationGeneration,current=()=>navigation===pdfNavigationGeneration&&epoch===layoutGeneration
    navigatingPage=index
    let rendered;try{rendered=await queuePage(index,epoch)}catch(error){if(current())navigatingPage=null;throw error}
    if(!current())return false
    if(!rendered){navigatingPage=null;return false}const p=pages[index];if(!p){navigatingPage=null;return false}
    if(prefs.flow!=='scrolled')for(let i=0;i<pages.length;i++)pages[i].element.hidden=i!==index&&!(prefs.spread&&i===index+1)
    const pdfPoint=anchor.point??(anchor.rect?[anchor.rect[0],anchor.rect[3]]:null)
    const point=pdfPoint&&p.viewport?p.viewport.convertToViewportPoint(...pdfPoint):null
    const top=point?point[1]:(anchor.y??0)*p.element.offsetHeight
    // Persisted anchors include y and describe the viewport origin. Explicit
    // document destinations retain their reading inset.
    content.scrollLeft=point?Math.max(0,p.element.offsetLeft+point[0]-(anchor.y==null?content.clientWidth*.25:0)):0
    content.scrollTop=p.element.offsetTop+Math.max(0,top)
    if(anchor.textOffset!=null)selectPdfText(index,anchor.textOffset,anchor.textLength??1)
    else if(anchor.segments?.length)selectPdfText(index,anchor.segments[0].start,anchor.segments[0].length??anchor.segments[0].text?.length??1)
    reportLocation({anchor:pdfAnchor(index,Math.max(0,content.scrollTop-p.element.offsetTop)/p.element.offsetHeight),progress:(index+1)/pdf.numPages,reference:pdfReference(index),text:p.text??'',chapter:'',tocHref:pdfTocHref(index),tocId:pdfTocId(anchor),noText:p.text!=null&&!p.text.trim()});navigatingPage=null;return true
}
function pdfText(items){
    let text='',offset=0;const positions=[]
    for(const item of items){const str=item.str??'';for(let i=0;i<str.length;i++){text+=str[i];positions.push(offset+i)}offset+=str.length;if(item.hasEOL){text+=' ';positions.push(offset)}}
    positions.push(offset);return {text,positions}
}
function selectPdfText(index,start,length){
    const layer=pages[index]?.element.querySelector('.textLayer');if(!layer)return
    const walker=document.createTreeWalker(layer,NodeFilter.SHOW_TEXT),range=document.createRange();let node,offset=0,found=false
    while((node=walker.nextNode())){
        const end=offset+node.textContent.length
        if(!found&&start<=end){range.setStart(node,Math.max(0,start-offset));found=true}
        if(found&&start+length<=end){range.setEnd(node,Math.max(0,start+length-offset));break}offset=end
    }
    if(found){ownRange(document,range,true);const selected=document.getSelection();selected.removeAllRanges();selected.addRange(range);const rect=range.getBoundingClientRect();content.scrollTop+=rect.top-content.getBoundingClientRect().top-content.clientHeight*.35}
}
function pdfSelection(){
    const s=document.getSelection();if(!s?.rangeCount||s.isCollapsed){
        if(pdfSelections?.hasSelection&&(pdfSelections.ownsPending||pdfGeometryMayCollapse||pdfLayoutPaused))return
        invalidatePdfSelection();dropSelection(document);return
    }
    if(pdfSelections?.expectedSelection(s))return
    invalidatePdfSelection()
    const r=s.getRangeAt(0),segments=[]
    for(let i=0;i<pages.length;i++){
        const p=pages[i],layer=p.element.querySelector('.textLayer');if(!layer||!r.intersectsNode(layer))continue
        const all=document.createRange();all.selectNodeContents(layer)
        const piece=r.cloneRange();if(piece.compareBoundaryPoints(Range.START_TO_START,all)<0)piece.setStart(all.startContainer,all.startOffset)
        if(piece.compareBoundaryPoints(Range.END_TO_END,all)>0)piece.setEnd(all.endContainer,all.endOffset)
        const rect=p.element.getBoundingClientRect(),boxes=[...piece.getClientRects()].filter(x=>x.width&&x.height).map(x=>[...p.viewport.convertToPdfPoint(x.left-rect.left,x.top-rect.top),...p.viewport.convertToPdfPoint(x.right-rect.left,x.bottom-rect.top)])
        const before=all.cloneRange();before.setEnd(piece.startContainer,piece.startOffset)
        segments.push({page:i,ref:p.ref,boxes,start:before.toString().length,length:piece.toString().length})
    }
    if(!segments.length)return
    selected({text:s.toString(),anchor:{page:segments[0].page,segments},reference:pdfReference(segments[0].page),order:segments[0].page},r)
    rememberPdfSelection()
}
function paintPdf(){
    scheduleVisualRegions()
    for(const p of pages)p.element.querySelectorAll('.annotation-mark').forEach(x=>x.remove())
    for(const a of [...annotations,...(spokenAnchor?[{id:'busybooks-speaking',anchor:spokenAnchor,color:'speech'}]:[])])for(const s of a.anchor?.segments??[]){const p=pages[s.page];if(!p?.viewport||!p.element.querySelector('canvas'))continue
        for(const [index,box] of s.boxes.entries()){const [x1,y1,x2,y2]=p.viewport.convertToViewportRectangle(box),mark=document.createElement('div');mark.className='annotation-mark';mark.dataset.id=a.id;mark.dataset.box=String(index);mark.style.background=a.color==='speech'?'transparent':colors[a.color]??colors.yellow;if(a.color==='speech'){mark.style.borderBottom=`3px solid ${cssColor(chrome.accent)}`;mark.style.opacity='1';delete mark.dataset.id}
            Object.assign(mark.style,{left:`${Math.min(x1,x2)}px`,top:`${Math.min(y1,y2)}px`,width:`${Math.abs(x2-x1)}px`,height:`${Math.abs(y2-y1)}px`});p.element.append(mark)}
    }
}
let searchTail=Promise.resolve(),searchCommandRevision=-1,searchStartedRevision=-1
function acceptSearchCommand(queryId,starting){
    // Native method replies/evaluations can settle late after a focus handoff.
    // A cancel sent before its same-revision search cannot cancel that search
    // if delivery is delayed; closing uses a newer revision from Flutter.
    if(queryId==null)return true
    if(!Number.isSafeInteger(queryId)||queryId<0||queryId<searchCommandRevision||
        !starting&&queryId<=searchStartedRevision)return false
    searchCommandRevision=queryId
    if(starting)searchStartedRevision=queryId
    return true
}
function requestSearch(query,queryId,offset=0,limit=200){
    if(!acceptSearchCommand(queryId,true))return Promise.resolve()
    const token=++generation
    const operation=searchTail.catch(()=>{}).then(()=>token===generation?search(query,queryId,token,offset,limit):null)
    searchTail=operation;return operation
}
const searchYield=()=>new Promise(resolve=>setTimeout(resolve,0))
async function search(query,queryId,token,offset=0,limit=200){
    const sourceView=view,sourcePdf=pdf
    offset=Number.isSafeInteger(offset)&&offset>=0?offset:0
    limit=Number.isSafeInteger(limit)&&limit>0?Math.min(limit,500):200
    const current=()=>token===generation&&sourceView===view&&sourcePdf===pdf
    const result=(type,data={})=>{if(current())emit(type,{queryId,...data})}
    result('searchStart',{offset,limit})
    let batch=[],total=0
    const flush=()=>{if(batch.length){result('matches',{items:batch});batch=[]}}
    // Count every occurrence, but only materialize/transfer a bounded window.
    const match=make=>{const index=total++;if(index>=offset&&index<offset+limit){batch.push({...make(),index});if(batch.length>=100)flush()}}
    const excerpt=parts=>({excerpt:parts.pre+parts.match+parts.post,excerptParts:parts})
    try{
        if(isComic())throw Error('This image publication has no searchable text')
        if(!query){result('searchDone',{total:0,offset,limit});return}
        if(sourceView){
            // Supported publication and CFI APIs keep the application matcher
            // independent of Foliate's unchanged search implementation.
            const sections=sourceView.book.sections
            for(let index=0;index<sections.length;index++){
                if(!current())return
                const section=sections[index]
                if(section.createDocument){
                    const doc=await section.createDocument()
                    if(!current())return
                    let count=0
                    for(const item of publicationMatches(doc,query,textWalker)){
                        if(!current())return
                        match(()=>({anchor:textAnchor(sourceView.getCFI(index,item.range),index),...excerpt(item.excerptParts),reference:sourceView.getProgressOf(index,item.range).tocItem?.label??''}))
                        // A dense chapter must still yield for request cancellation.
                        if(++count%1000===0){flush();await searchYield();if(!current())return}
                    }
                }
                flush();result('searchProgress',{progress:(index+1)/sections.length});await searchYield()
            }
        }else if(sourcePdf)for(let i=0;i<sourcePdf.numPages;i++){
            if(!current())return
            const page=await sourcePdf.getPage(i+1),data=pdfText((await pageTextContent(page)).items)
            if(!current())return
            let count=0
            for(const range of literalRanges(data.text,query)){
                match(()=>({anchor:{page:i,textOffset:data.positions[range.start],textLength:data.positions[range.end]-data.positions[range.start]},...excerpt(excerptParts(data.text,range)),reference:pdfReference(i)}))
                if(++count%1000===0){flush();await searchYield();if(!current())return}
            }
            flush();result('searchProgress',{progress:(i+1)/sourcePdf.numPages});await searchYield()
        }else throw Error('The publication reader is not ready')
        flush();result('searchDone',{total,offset,limit})
    }catch(error){flush();result('searchError',{message:String(error),total,offset,limit,incomplete:true})}
}
function keys(event) {
    if (isTextInput(event) || event.isComposing) return
    const doc = event.currentTarget
    if (doc !== document && (!view || !getContents(view).some(part => part.doc === doc))) return
    if(reviewKey(event)==='Enter'&&event.target?.closest?.('#region-hint button'))return
    if (visualRegionMode && visualRegionKey(event)) return
    if (regionSelection && regionKey(event)) return

    const action = publicationKey(event, {
        comic: isComic(),
        dialogOpen: !!document.querySelector('dialog[open]'),
    })
    if (!action) return
    if(action==='extend')selectionOwners.delete(doc)
    if (action !== 'comicEdge' && isNavigationKey(event.key)) userNavigation()
    if (action === 'native') return
    event.preventDefault()
    switch (action) {
        case 'closeDialog':
            return [...document.querySelectorAll('dialog[open]')].at(-1).close()
        case 'comicEdge': {
            const page = event.key === 'Home' ? 0 : view.book.sections.length - 1
            dispatch({ action: 'goto', anchor: { page } })
            return
        }
        case 'extend': {
            const text = pdf ? pages[location.anchor?.page ?? 0]?.element.querySelector('.textLayer') : null
            return extendSelection(event, currentRange, text ?? doc.body ?? content)
        }
        case 'tab': {
            const target = publicationTabTarget(doc, event.shiftKey, content, annotationIndicators)
            if (target) target.focus({ preventScroll: true })
            else emit('focusChrome', { backwards: event.shiftKey })
            return
        }
        case 'command':
            emit('key', {
                key: event.key, code: event.code, repeat: event.repeat,
                control: event.ctrlKey, alt: event.altKey, shift: event.shiftKey, meta: event.metaKey,
            })
    }
}
document.addEventListener('keydown',keys)
document.addEventListener('pointerdown',event=>{
    if(pdf&&event.isTrusted&&event.button===0&&content.contains(event.target))invalidatePdfSelection()
},{capture:true,passive:true})
document.addEventListener('keydown',event=>{
    if(!pdf||!event.isTrusted||event.isComposing)return
    if(['ArrowLeft','ArrowRight','ArrowUp','ArrowDown','Home','End','PageUp','PageDown','Backspace','Delete'].includes(event.key)||
        (event.ctrlKey||event.metaKey)&&event.key.toLowerCase()==='a')invalidatePdfSelection()
},{capture:true})
observePublicationFocus(document)
content.addEventListener('pointerdown',userNavigation,{passive:true})
content.addEventListener('wheel',userNavigation,{passive:true})
content.addEventListener('touchstart',userNavigation,{passive:true})
new ResizeObserver(()=>{scheduleSelectionGeometry();if(pdf)schedulePdfResize()}).observe(content)
function emitPassage(request,ignoreSelection=false){
    if(isComic()){emit('passage',{request,text:'',anchor:location.anchor,reference:location.reference,selected:false});return}
        let passage=ignoreSelection?null:selection
        if(!passage&&view){
            const index=fixedLayout?location.anchor?.index??0:view.resolveCFI(location.anchor.cfi)?.index??0
            let range=fixedLayout?fixedPageTextRange(index):currentRange
            if(!range&&!fixedLayout){
                const doc=getContents(view).find(part=>part.index===index)?.doc
                if(doc){range=doc.createRange();range.selectNodeContents(doc.body??doc.documentElement)}
            }
            if(range){
                // A DOM range concatenates adjacent blocks without a separator.
                const rendered=fixedLayout?range.startContainer.ownerDocument.body?.innerText:null
                passage={text:rendered??range.toString(),anchor:textAnchor(view.getCFI(index,range),index),reference:location.reference}
            }
        }
        if(!passage&&pdf){const index=location.anchor?.page??0,p=pages[index],layer=p?.element.querySelector('.textLayer');if(layer){
            const rect=p.element.getBoundingClientRect(),top=Math.max(rect.top,content.getBoundingClientRect().top),spans=[...layer.querySelectorAll('span')].filter(s=>s.getBoundingClientRect().bottom>=top),text=spans.map(s=>s.textContent).join(' '),boxes=spans.map(s=>s.getBoundingClientRect()).map(r=>[...p.viewport.convertToPdfPoint(r.left-rect.left,r.top-rect.top),...p.viewport.convertToPdfPoint(r.right-rect.left,r.bottom-rect.top)])
            passage={text,anchor:{page:index,segments:[{page:index,boxes,start:0,length:text.length}]},reference:location.reference}
        }else if(p?.text){passage={text:p.text,anchor:location.anchor,reference:location.reference}}}
    emit('passage',{...(passage??{text:location.text??'',anchor:location.anchor,reference:location.reference}),request,selected:!ignoreSelection&&selection!=null})
}
function queueNavigation(operation){
    const work=navigationTail.catch(()=>{}).then(operation);navigationTail=work;return work
}
const navigationActions=['goto','back','forward','next','previous','advanceSpeech']
let annotationNavigationRevision=0
async function dispatch(c){
    if(c.session!=null&&c.session!==session)return
    try{c=receiveCommand(c);if(!c)return}catch(error){emit('bridgeError',{direction:'command',message:String(error)});return}
    if(c.action==='activateAnnotation'&&c.request!=null){
        const revision=++annotationNavigationRevision
        return queueNavigation(()=>openAnnotation(c,revision))
    }
    if(navigationActions.includes(c.action))++annotationNavigationRevision
    // Accepted navigation supersedes selection immediately, before a previous
    // geometry operation can finish and restore its obsolete source range.
    if(pdf&&['open','goto','back','forward','next','previous','advanceSpeech'].includes(c.action)){
        clearPdfSelection()
    }
    // Pause is accepted before entering the navigation queue. This fences any
    // resize callback that races the drain, and resume never waits behind work
    // whose display frames require the newly visible native surface.
    if(c.action==='layoutVisibility'){
        try{return await layoutVisibility(c)}catch(error){emit('layoutVisibility',{request:c.request,revision:c.revision,visible:c.visible,message:String(error)});return}
    }
    if(pdf&&pdfLayoutPaused&&['goto','back','forward','next','previous','advanceSpeech'].includes(c.action)){
        // Background speech can wait outside the render queue across a brief
        // pane resize. Stop, expiry or a different renderer abandons its jump.
        const resumed=c.action==='advanceSpeech'&&await waitForPdfResume()
        if(c.session!=null&&c.session!==session)return
        if(!resumed){
            const message=strings.navigationInterrupted??'Publication navigation is unavailable'
            if(c.action==='advanceSpeech')emit('passage',{request:c.request,text:'',message})
            else if(c.action==='goto'&&c.request!=null)emit('navigationResult',{request:c.request,message})
            else emit('navigationError',{message})
            return
        }
    }
    if((isComic()||fixedLayout||activeFormat==='pdf')&&['goto','back','forward','next','previous','advanceSpeech','appearance','cancelAppearance','flush'].includes(c.action)){
        return queueNavigation(()=>dispatchCommand(c))
    }
    return dispatchCommand(c)
}
async function measureAnnotation(annotation){
    if(annotation.annotationKind==='region')return ()=>regionMeasurement(annotation)
    if(annotation.annotationKind==='bookmark'){
        await paintAnnotationIndicators()
        return ()=>{
            const marker=annotationIndicators.get(annotation.id)
            return marker?annotationBounds(marker.getBoundingClientRect()):null
        }
    }
    if(pdf)return ()=>{
        for(const segment of annotation.anchor.segments??[{page:annotation.anchor.page}]){
            const page=pages[segment.page]
            const marks=page?.element.querySelectorAll('.annotation-mark[data-id]')??[]
            for(const mark of marks){
                if(mark.dataset.id!==annotation.id)continue
                const rect=annotationBounds(mark.getBoundingClientRect())
                if(rect)return rect
            }
        }
        return null
    }
    if(!view||!annotation.anchor.cfi)return null
    const resolved=await view.resolveNavigation(annotation.anchor.cfi)
    const part=resolved&&getContents(view).find(part=>part.index===resolved.index)
    const range=part&&resolved.anchor?.(part.doc)
    return range?.getClientRects?()=>[...range.getClientRects()].map(rect=>annotationBounds(rect,part.doc)).find(Boolean):null
}
async function openAnnotation(command,revision){
    const {id,request}=command
    const reply=(outcome,geometry)=>emit('annotationResult',{id,request,outcome,...geometry})
    const owns=()=>revision===annotationNavigationRevision
    if(!owns())return reply('superseded')
    const annotation=annotations.find(a=>a.id===id)
    if(!annotation)return reply('deleted')
    if(pdf&&pdfLayoutPaused)return reply('geometryUnavailable')
    if(pdf)clearPdfSelection()
    if(!await dispatchCommand({action:'goto',anchor:annotation.anchor,forAnnotation:true})){
        return reply(owns()?'unresolved':'superseded')
    }
    // Section mounting and PDF text/canvas painting can complete after goto.
    // Briefly allow those existing render jobs to produce visible geometry.
    for(let attempt=0;attempt<12;attempt++){
        if(!owns())return reply('superseded')
        if(!annotations.some(a=>a.id===id))return reply('deleted')
        try{
            const measure=await measureAnnotation(annotation)
            if(!owns())return reply('superseded')
            const geometry=measure&&activateAnnotation(id,measure,false)
            if(geometry)return reply('activated',geometry)
        }catch(error){return reply('unresolved')}
        await new Promise(resolve=>setTimeout(resolve,50))
    }
    return reply(owns()?'geometryUnavailable':'superseded')
}
async function dispatchCommand(c){
    if(c.session!=null&&c.session!==session)return
    try{
    if(['goto','back','forward','next','previous','advanceSpeech'].includes(c.action)){cancelRegion();userNavigation();noteGeneration++;for(const dialog of document.querySelectorAll('dialog[open]'))dialog.close()}
    switch(c.action){
    case 'activateAnnotation':{
        const annotation=annotations.find(a=>a.id===c.id)
        if(annotation){
            const measure=await measureAnnotation(annotation)
            if(measure)activateAnnotation(c.id,measure)
        }
        break
    }
    case 'watchAnnotation':followAnnotationGeometry(c.activation);break
    case 'unwatchAnnotation':stopAnnotationGeometry(c.activation);break
    case 'open':pendingHandle=null;selectionOwners=new WeakMap();selectedDocument=null;selectionIntent=null;++selectionRevision;selection=null;stopAnnotationGeometry();cancelVisualRegion();regionAvailability=null;await annotationOperation;cacheFailureReported=false;activeFormat=c.format;annotations=c.annotations??annotations;typography=noTypography;theme(c.chrome??{});strings=c.labels??{};content.className='loading';content.textContent=strings.loadingBook??'';content.setAttribute('aria-busy','true');content.setAttribute('aria-label',c.title??'');prefs=c.appearance??{};if(c.format==='pdf'){if(await openPdf(c)===false)return}else if(['epub','fb2','cbz','cbr'].includes(c.format))await openFoliate(c);else throw Error('Unsupported publication format');content.removeAttribute('aria-busy');emit('opened',{typography});break
    case 'beginRegion':
        // Finish the previous text interaction, including the native edit
        // menu, before the explicit region picker takes keyboard focus.
        if(strings.confirmRegion&&selection)await dispatchCommand({action:'clearSelection'})
        beginRegion(c.request)
        if((visualRegionMode??regionSelection)?.save)emit('regionReview',{request:c.request})
        break
    case 'selectionHandle':finishHandle(c);break
    case 'regionKey':forwardedRegionKey(c);break
    case 'chrome':theme(c.value);break
    case 'cancelAppearance':{
        const operation=cancelAppearance();appearanceOperation=operation.then(()=>true,()=>false)
        await operation;break
    }
    case 'appearance':{
        // The adapter rejects unsupported typography even if a caller bypasses
        // the shared controller. Fixed documents never install local FontFaces.
        if(!view&&!pdf)throw Error('Reader is unavailable')
        validateTypographyUpdate(c.value,typography)
        // Dispatch owns error feedback; flush only drains the latest layout task.
        const operation=applyAppearance(c.value);appearanceOperation=operation.then(()=>true,()=>false)
        const applied=await operation
        if(c.request!=null)emit('appearanceResult',{request:c.request,...(!applied?{cancelled:true,message:'Appearance change cancelled'}:{})})
        break
    }
    case 'clearSelection':
        if(pdf)clearPdfSelection()
        else {
            clearTimeout(selectionTimer)
            const documents=selection?.note?[document]:getContents(view).map(part=>part.doc)
            for(const doc of documents)doc.getSelection()?.removeAllRanges()
            selectionIntent=null;++selectionRevision
            dropSelection(selectedDocument??document)
        }
        break
    case 'speaking':if(c.anchor==null){for(const cancel of pdfResumeWaiters)cancel(false);pdfResumeWaiters.clear()}spokenAnchor=c.anchor;await paintSpeaking();break
    case 'next':if(fixedLayout){const shown=fixedLayout.visibleContents().map(part=>part.index);await gotoEpub(isComic()?{page:Math.min(view.book.sections.length-1,Math.max(fixedLayout.activeIndex,...shown)+1)}:{index:Math.min(view.book.sections.length-1,Math.max(fixedLayout.activeIndex,...shown)+1)})}else if(view)await view.next();else await gotoPdf({page:Math.min(pdf.numPages-1,(location.anchor?.page??0)+(prefs.spread?2:1))});break
    case 'previous':if(fixedLayout){const shown=fixedLayout.visibleContents().map(part=>part.index),index=Math.max(0,Math.min(fixedLayout.activeIndex,...shown)-1);await gotoEpub(isComic()?{page:index}:{index})}else if(view)await view.prev();else await gotoPdf({page:Math.max(0,(location.anchor?.page??0)-(prefs.spread?2:1))});break
    case 'goto':{
        const owner=session,source=c.anchor
        remember()
        if(view){
            const visual=source.kind==='illustration-region'||source.kind==='fixed-region'
            if(visual&&regionSpineIdentity(source.index)!==source.spineItem)throw Error(strings.navigationInterrupted)
            await gotoEpub(visual&&source.format==='fb2'?{...source,kind:'fb2'}:source)
            if(visual){
                const target=regionTarget(source,visualRegionTargets())
                if(!target){
                    const part=getContents(view).find(part=>part.index===source.index)
                    if(part&&source.kind==='illustration-region'&&
                        structuralElement(part.doc.body,source.elementPath)?.localName!==source.elementKind){
                        throw Error(strings.navigationInterrupted)
                    }
                    if(part&&source.kind==='fixed-region'&&!intrinsicSize(part.doc,part.doc.defaultView.frameElement)
                        .every((value,index)=>Math.abs(value-source.intrinsicSize[index])<1e-6)){
                        throw Error(strings.navigationInterrupted)
                    }
                    if(!c.forAnnotation)throw Error(strings.navigationInterrupted)
                }
                scheduleVisualRegions()
            }
            if(fixedLayout)remember()
        }else{
            let target=source
            if(source.kind==='pdf-region'){
                const page=await pdf.getPage(source.page+1)
                if(!page.view.every((n,i)=>Math.abs(n-source.pageBox[i])<1e-6))throw Error(strings.navigationInterrupted)
                const [x,y,w,h]=source.region
                target={page:source.page,point:[x+w/2,y+h/2]}
            }
            const usable=await gotoPdf(target)
            if(usable===false)throw Error(strings.navigationInterrupted)
            remember()
        }
        if(c.request!=null&&owner===session)emit('navigationResult',{request:c.request})
        return true
    }
    case 'back':if(fixedLayout){if(historyIndex>0){const target=historyIndex-1;await gotoEpub(history[target]);historyIndex=target;reportNavigation()}}else if(view)await epubHistory('back');else if(historyIndex>0){historyIndex--;await gotoPdf(history[historyIndex])}break
    case 'forward':if(fixedLayout){if(historyIndex<history.length-1){const target=historyIndex+1;await gotoEpub(history[target]);historyIndex=target;reportNavigation()}}else if(view)await epubHistory('forward');else if(historyIndex<history.length-1){historyIndex++;await gotoPdf(history[historyIndex])}break
    case 'search':await requestSearch(c.query,c.queryId,c.offset,c.limit);break
    case 'cancelSearch':if(acceptSearchCommand(c.queryId,false)){generation++;view?.clearSearch()}break
    case 'annotations':await receiveAnnotations(c);break
    case 'passage':emitPassage(c.request);break
    case 'advanceSpeech':if(fixedLayout)await gotoEpub({index:(location.anchor?.index??0)+1});else if(view)await view.next();else await gotoPdf({page:(location.anchor?.page??0)+1});emitPassage(c.request,true);break
    case 'focus':if(fixedLayout)fixedLayout.focus();else if(view)view.renderer.focusView();else content.focus();break
    case 'outline':if(view)await enrichEpubOutline(view.book,session);else if(pdf)await enrichPdfOutline().catch(()=>emit('metadata',{outlineFailed:true}));break
    case 'thumbnailWindow':setThumbnailWindow(c.pages,c.request);break
    case 'thumbnail':if((pdf||isComic())&&validPage(c.page,pdf?.numPages??view.book.sections.length))queueThumbnail(c.page,c.request);break
    case 'flush':await appearanceOperation;await annotationOperation;if(isComic())captureComicLocation();else if(pdf)capturePdfLocation();emit('location',location);emit('flushed',{request:c.request});break
    }}catch(e){if(c.forAnnotation)return false;if(isComic()&&view?.book?.releaseExcept)view.book.releaseExcept(new Set(getContents(view).map(x=>x.index)));if(c.action==='appearance'){if(c.request!=null)emit('appearanceResult',{request:c.request,message:String(e)});else emit('navigationError',{message:String(e)});return}if(c.action==='goto'&&c.request!=null)emit('navigationResult',{request:c.request,message:String(e)});if(e.cacheFailureReported||c.action==='open'&&cacheFailureReported)return;emit(['goto','back','forward','next','previous','advanceSpeech'].includes(c.action)?'navigationError':'error',{message:String(e),cacheFailure:c.action==='open'&&c.format!=='pdf'})}
}
const thumbnails=[],thumbnailPending=new Map(),thumbnailTasks=new Map();let thumbnailRunning=0,thumbnailEpoch=0,thumbnailRequest=0
function setThumbnailWindow(indices,request){
    thumbnailEpoch++;thumbnailRequest=request
    for(const task of thumbnailTasks.values())task.cancel();thumbnailTasks.clear();thumbnails.length=0;thumbnailPending.clear()
    for(const index of (Array.isArray(indices)?indices:[]).slice(0,12))if((pdf||isComic())&&validPage(index,pdf?.numPages??view.book.sections.length))queueThumbnail(index,request)
}
function queueThumbnail(index,request){
    if(request!==thumbnailRequest||thumbnailPending.has(index)||thumbnails.length>=12)return
    const job={index,request,epoch:thumbnailEpoch,publication:pdf??view?.book,owner:session};thumbnailPending.set(index,job);thumbnails.push(job);pumpThumbnails()
}
async function pumpThumbnails(){
    if(thumbnailRunning>=2||!thumbnails.length)return
    const job=thumbnails.shift(),{index,request,epoch,publication,owner}=job;thumbnailRunning++
    const owned=()=>owner===session&&epoch===thumbnailEpoch&&(pdf??view?.book)===publication
    const current=()=>owned()&&!job.cancelled
    let canvas,timer,cancel
    const aborted=new Promise(resolve=>{cancel=resolve})
    const controller=new AbortController()
    const work={task:null,cancel:()=>{job.cancelled=true;cancel();controller.abort();work.task?.cancel()}}
    thumbnailTasks.set(job,work)
    const render=async()=>{if(!current())return
        if(publication.comic){
            const data=await (await fetch('book/'+publication.sections[index].pageId,{signal:controller.signal})).blob();if(!current())return
            const decoded=await decodeComicImage(data,controller.signal)
            try{if(!current())return;canvas=document.createElement('canvas');const scale=Math.min(240/decoded.width,320/decoded.height);canvas.width=Math.max(1,Math.floor(decoded.width*scale));canvas.height=Math.max(1,Math.floor(decoded.height*scale));canvas.getContext('2d').drawImage(decoded.image,0,0,canvas.width,canvas.height);if(current())emit('thumbnail',{page:index,request,data:canvas.toDataURL(),width:canvas.width,height:canvas.height})}finally{decoded.release()}
            return
        }
        const page=await publication.getPage(index+1);if(!current())return
        const base=page.getViewport({scale:1}),viewport=page.getViewport({scale:Math.min(240/base.width,320/base.height)})
        canvas=document.createElement('canvas');canvas.width=Math.max(1,Math.floor(viewport.width));canvas.height=Math.max(1,Math.floor(viewport.height))
        work.task=page.render({canvasContext:canvas.getContext('2d'),viewport});await work.task.promise
        if(current())emit('thumbnail',{page:index,request,data:canvas.toDataURL(),width:canvas.width,height:canvas.height})
    }
    try{await Promise.race([render(),aborted,new Promise((_,reject)=>{
        timer=setTimeout(()=>{reject(Error('Page preview timed out'));job.cancelled=true;controller.abort();work.task?.cancel()},20000)
    })])}
    catch(error){if(owned()&&error?.name!=='RenderingCancelledException')emit('thumbnailError',{page:index,request,message:String(error)})}
    finally{clearTimeout(timer);if(canvas){canvas.width=0;canvas.height=0}thumbnailTasks.delete(job);if(thumbnailPending.get(index)===job)thumbnailPending.delete(index);thumbnailRunning--;pumpThumbnails()}
    pumpThumbnails()
}
window.busybooks={dispatch,contents:()=>getContents(view)};emit('ready')

// Application appearance is resolved in Flutter, including system changes.

window.addEventListener?.('pagehide',()=>{generation++;selectionIntent=null;selectionRevision++;selectionGeometryRevision++;invalidatePdfSelection();pdfSelectionOwner=null;thumbnailEpoch++;for(const task of thumbnailTasks.values())task.cancel();cancelRegion();view?.close();view?.book?.destroy?.();pdf?.destroy()},{once:true})
