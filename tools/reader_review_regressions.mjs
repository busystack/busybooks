// Actual adapter functions with controlled asynchronous rendering and geometry.
// Browser layout and publication loading are exercised by review_native_proof.js.
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import vm from 'node:vm'
import * as typography from '../assets/reader/typography.mjs'
import { validPage } from '../assets/reader/reading_geometry.mjs'
import * as geometry from '../assets/reader/region_geometry.mjs'
import { comicAnchor, normalizedRegion } from '../assets/reader/comic_book.mjs'
import { FixedLayoutIntegration, readerContents } from '../assets/reader/fixed_layout_integration.mjs'
import { literalRanges, literalTextMatches, excerptParts } from '../assets/reader/literal_search.mjs'

const source=(await fs.readFile(process.env.BUSYBOOKS_READER_SOURCE??new URL('../assets/reader/reader.js',import.meta.url),'utf8'))
    .replace(/^import .*\r?\n/gm,'').replaceAll('import.meta.url',"'https://busybooks.local/reader.js'")
function response(bytes){return {ok:true,body:new ReadableStream({start(controller){controller.enqueue(bytes);controller.close()}})}}
function indexResponse(resource){return response(new TextEncoder().encode(JSON.stringify({version:4,resources:{'chapter.xhtml':{maximumBytes:4194304,...resource}}})))}
const failures=[]
async function check(name,run){
    let timer
    try{await Promise.race([run(),new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('Controlled operation did not settle')),10000)})]);console.log(JSON.stringify({status:'passed',check:name}))}
    catch(error){failures.push(name);console.error(name+': '+error.stack)}
    finally{clearTimeout(timer)}
}
function adapter(){
    const events=[],content={scrollLeft:0,scrollTop:0,clientWidth:800,clientHeight:600,style:{},addEventListener(){},setAttribute(){},removeAttribute(){},replaceChildren(){}}
    const document={querySelectorAll:()=>[],querySelector:()=>content,addEventListener(){},getSelection:()=>null,body:{style:{setProperty(){}}}}
    const context=vm.createContext({...geometry,normalizedRegion,...typography,FixedLayoutIntegration,readerContents,literalRanges,literalTextMatches,excerptParts,AbortController,URL,console,Uint8Array,TextDecoder,TextEncoder,ReadableStream,crypto,setTimeout,clearTimeout,structuredClone,validPage,comicAnchor,performance,
        requestAnimationFrame:()=>{},pdfjs:{GlobalWorkerOptions:{}},ResizeObserver:class{observe(){}},document,
        window:{location:{href:'https://busybooks.local/?session=review'},chrome:{webview:{postMessage:x=>events.push(JSON.parse(x))}}}})
    vm.runInContext(source,context)
    const run=code=>vm.runInContext(code,context)
    run(`pdf={numPages:5};pages=Array.from({length:5},()=>({element:{offsetTop:0,offsetLeft:0,offsetHeight:1000,hidden:false},viewport:{convertToPdfPoint:(x,y)=>[x,y],convertToViewportPoint:(x,y)=>[x,y]}}));queuePage=async()=>true`)
    return {events,content,context,document,run}
}
await check('a highlighted link owns its tap without opening an annotation as well',async()=>{
    const {run,context,events,content}=adapter()
    Object.assign(content,{clientWidth:320,clientHeight:480})
    const rect={left:20,top:20,width:90,height:30,right:110,bottom:50}
    context.range={startContainer:{isConnected:true},getClientRects:()=>[rect]}
    context.tap={isTrusted:true,clientX:35,clientY:26,target:{
        closest(selector){assert.equal(selector,'a[href]');return {href:'#passage'}}
    }}
    run(`strings={confirmRegion:'Save'}
        annotations=[{id:'h',annotationKind:'highlight',anchor:{cfi:'cross-link'}}]`)
    events.length=0
    const activate=()=>run("activateTextAnnotation('cross-link',range,document,tap)")
    activate()
    assert.equal(events.length,0)
    context.tap.target={closest:()=>null}
    context.tap.isTrusted=false
    activate()
    assert.equal(events.length,0)
    context.tap.isTrusted=true
    activate()
    assert.equal(events.length,1)
    assert.equal(events[0].type,'annotation')
    assert.equal(events[0].id,'h')
})
await check('native selection drag cannot move or snap the EPUB paginator',async()=>{
    const {run,context}=adapter()
    const handlers=new Map()
    let range=false
    context.chapter={
        getSelection:()=>({rangeCount:range?1:0,isCollapsed:!range}),
        addEventListener(type,handler,options){
            assert.ok(options.capture&&(type==='mousedown'||options.passive))
            handlers.set(type,handler)
        },
    }
    run('view={};protectSelectionDrag(chapter,view)')
    run('strings={confirmRegion:"Save"};protectSelectionDrag(chapter,{isFixedLayout:true})')
    assert.equal(handlers.size,0)
    run('protectSelectionDrag(chapter,view)')
    function blocked(type,count=type==='touchend'?0:1){
        let stopped=false
        handlers.get(type)({type,touches:{length:count},stopPropagation(){stopped=true},
            preventDefault(){assert.fail('never cancel WebKit input')}})
        return stopped
    }
    assert.equal(blocked('touchstart'),false)
    assert.equal(blocked('touchmove'),false)
    assert.equal(blocked('touchmove',2),false)
    assert.equal(blocked('touchend'),false)
    range=true
    run('selectedDocument=chapter;selection={programmatic:true}')
    blocked('touchstart')
    assert.equal(blocked('touchmove'),false)
    assert.equal(blocked('touchend'),false)
    blocked('touchstart')
    run('selection.programmatic=false')
    assert.equal(blocked('touchend'),true,'long press must not snap')
    blocked('touchstart')
    range=false
    assert.equal(blocked('touchmove'),true)
    assert.equal(blocked('touchend'),true)
    blocked('touchstart')
    assert.equal(blocked('touchmove'),false,'ordinary swiping resumes')
    range=true
    assert.equal(blocked('touchmove'),true)
    assert.equal(blocked('touchcancel',0),true)
    run('view={}')
    assert.equal(blocked('touchmove'),false)
})
await check('handle fallback respects the current endpoints, gesture, session and viewport',async()=>{
    const {context,run,events}=adapter()
    const chapter={defaultView:{getComputedStyle:()=>({writingMode:'horizontal-tb',direction:'ltr'})}}
    const node={nodeType:3,ownerDocument:chapter,isConnected:true}
    const range={startContainer:node,startOffset:10,endContainer:node,endOffset:23,
        getClientRects:()=>[{width:90,height:22,left:100,right:190,top:10,bottom:32}]}
    const changes=[],handlers=new Map()
    chapter.getSelection=()=>({rangeCount:1,isCollapsed:false,getRangeAt:()=>range,
        setBaseAndExtent:(...args)=>changes.push(args)})
    chapter.caretPositionFromPoint=(x,y)=>({offsetNode:node,offset:x<100?4:30})
    chapter.addEventListener=(type,listener)=>handlers.set(type,listener)
    context.chapter=chapter
    run('view={};strings={confirmRegion:"Save"};protectSelectionDrag(chapter,view);selectedDocument=chapter;selection={programmatic:false}')
    function start(x=100,y=7){
        handlers.get('touchstart')({type:'touchstart',currentTarget:chapter,touches:[{clientX:x,clientY:y}],stopPropagation(){}})
        return events.at(-1)?.request
    }
    function finish(id,dx=-42){run('finishHandle({request:'+id+',dx:'+dx+',dy:4})')}
    start(60,7)
    assert.ok(!events.some(e=>e.type==='selectionHandle'),'away from either endpoint')
    const left=start()
    assert.equal(events.at(-1).type,'selectionHandle')
    let clicks=0
    handlers.get('mousedown')({clientX:101,clientY:7,preventDefault(){clicks++}})
    handlers.get('mousedown')({clientX:55,clientY:7,preventDefault(){clicks++}})
    assert.equal(clicks,1)
    finish(left)
    finish(left)
    finish(start(190,37),52)
    assert.deepEqual(changes,[[node,23,node,4],[node,10,node,30]])
    function releaseAt(x){
        handlers.get('touchend')({type:'touchend',touches:[],changedTouches:[{clientX:x,clientY:16}],stopPropagation(){}})
    }
    function mouseAt(x,y){handlers.get('mousedown')({clientX:x,clientY:y,preventDefault(){clicks++}})}
    start()
    releaseAt(43)
    mouseAt(100,7)
    mouseAt(100,7)
    assert.equal(clicks,2,'one compatibility click at the origin after touchend')
    start()
    releaseAt(43)
    mouseAt(43,16)
    assert.equal(clicks,3,'the same gesture can report the destination instead')
    start()
    releaseAt(43)
    handlers.get('pointerdown')()
    mouseAt(100,7)
    assert.equal(clicks,3,'a fresh pointer is never intercepted')
    const moved=start()
    range.startOffset=9
    finish(moved)
    const before=start()
    const after=start()
    finish(before)
    finish(after,0)
    const cancelled=start()
    handlers.get('touchcancel')({type:'touchcancel',touches:[],stopPropagation(){}})
    finish(cancelled)
    const pinch=start()
    handlers.get('touchstart')({type:'touchstart',touches:[{},{}],stopPropagation(){}})
    finish(pinch)
    for(const invalidate of ['selectionRevision++','selectionGeometryRevision++',
            'selection={programmatic:false}','view={}']){
        const id=start()
        run(invalidate)
        finish(id)
    }
    assert.equal(changes.length,2)
})
await check('chapter capture never replays navigation or targets a replaced web document',async()=>{
    const {document,run}=adapter()
    run('view={};strings={confirmRegion:"Save"};let jumps=0')
    document.visibilityState='visible'
    const move=()=>run('turnChapter(()=>++jumps)')
    await move()
    assert.equal(run('jumps'),1)
    document.startViewTransition=()=>{throw Error('unavailable')}
    await move()
    assert.equal(run('jumps'),2)
    document.startViewTransition=update=>({
        ready:Promise.reject(Error('capture skipped')),
        finished:Promise.resolve(),updateCallbackDone:Promise.resolve().then(update),
    })
    await move()
    assert.equal(run('jumps'),3)
    const obsolete=move()
    run('view={}')
    await obsolete
    assert.equal(run('jumps'),3)
    await assert.rejects(run("turnChapter(()=>{++jumps;throw Error('navigation')})"),/navigation/)
    assert.equal(run('jumps'),4)
    run('strings={}')
    document.startViewTransition=()=>assert.fail('desktop should not capture')
    await move()
    assert.equal(run('jumps'),5)
})
for(const kind of ['pdf-region','fixed-region','illustration-region','comic']){
    await check(kind+' keyboard creates, moves, resizes, validates and explicitly confirms a review',async()=>{
        const {run,context,events,document}=adapter()
        document.createElement=()=>({style:{},append(){},setAttribute(){},remove(){},
            focus(options){document.activeElement=this;this.preventScroll=options?.preventScroll},setPointerCapture(){},
            addEventListener(key,action){this[key]=action}})
        document.body.append=()=>{}
        document.querySelector=()=>null
        context.kind=kind
        run(`
            activeFormat=kind==='comic'?'cbz':kind==='pdf-region'?'pdf':'epub'
            strings={page:'Page',confirmRegion:'Save',cancelRegion:'Cancel'}
            const bounds=box(0,0,400,500)
            const image={localName:'img',getBoundingClientRect:()=>bounds}
            const doc={querySelector:()=>image,createRange:()=>({selectNodeContents(){},collapse(){}})}
            view={book:{format:activeFormat,sections:[{pageId:'comic-one'}]},getCFI:()=>'epubcfi(/6/2!)',
                renderer:{getContents:()=>[{doc,index:0}],focusView(){}}}
            location={anchor:{page:0}}
            const target={key:kind,kind,bounds,visible:bounds,doc,index:0,page:0,spineItem:'part',
                p:{viewport:{width:800,height:1000,viewBox:[0,0,800,1000],convertToPdfPoint:(x,y)=>[x,1000-y]}},
                ...(kind==='fixed-region'?{size:[800,1000]}:kind==='illustration-region'?{element:image,path:[1,2]}:{})}
            visualRegionTargets=()=>[target]
            paintRegions=()=>{}
            regionPopoverRect=()=>({x:1,y:1,width:1,height:1})
            const state=()=>regionSelection??visualRegionMode
            const key=(key,shiftKey=false)=>(regionSelection?regionKey:visualRegionKey)({key,shiftKey,preventDefault(){},stopPropagation(){}})
            beginRegion(11);key('Enter')
        `)
        const results=()=>events.filter(x=>x.type==='regionSelected')
        if(kind!=='comic')assert.match(run('state().mark.style.boxShadow'),/inset.*#111/)
        assert.equal(results().length,0,'an untouched default cannot be saved')
        run("forwardedRegionKey({request:10,key:'ArrowRight'})")
        assert.equal(run('state().save.disabled'),true,'ignore obsolete Flutter preview input')
        run("forwardedRegionKey({request:11,key:'ArrowRight'});forwardedRegionKey({request:11,key:'ArrowDown',shiftKey:true})")
        assert.deepEqual([...run('state().rect')],[.26,.25,.5,.51])
        assert.equal(run('state().save.disabled'),false)
        assert.equal(document.activeElement,run('state().save'))
        assert.equal(document.activeElement.preventScroll,true)
        assert.equal(run("reviewKey({key:'Enter',isComposing:true})"),undefined)
        assert.equal(run("reviewKey({key:'Unidentified',code:'NumpadEnter'})"),'Enter')
        run("key('Escape')")
        assert(events.some(e=>e.type==='regionDismissed'&&e.request===11))
        assert.equal(results().length,0)
        run("beginRegion(12);for(let n=0;n<50;n++)key('ArrowLeft',true);key('Enter')")
        assert.equal(run('state().save.disabled'),true,'minimum dimensions enforced')
        run("key('Escape');beginRegion(13);key('ArrowRight');key('ArrowDown',true);key('Return')")
        run("forwardedRegionKey({request:13,key:'Enter'})")
        assert.equal(results().length,1)
        const [{anchor,request}]=results()
        assert.equal(request,13)
        assert.equal(anchor.kind,kind)
        assert.deepEqual(anchor.region,kind==='pdf-region'?[208,240,400,510]:kind==='fixed-region'?[208,250,400,510]:[.26,.25,.5,.51])
        if(kind==='comic')assert.equal(anchor.pageId,'comic-one')
        if(kind==='illustration-region')assert.deepEqual(anchor.elementPath,[1,2])
        if(kind==='comic')return
        run(`
            beginRegion(14)
            const surface=state().overlay, press={pointerId:2,isPrimary:true,button:0,clientX:80,clientY:50,preventDefault(){}}
            surface.pointerdown(press);surface.pointermove({...press,clientX:220,clientY:260})
            key('Enter');surface.pointerup(press)
        `)
        assert.equal(results().length,1,'drag requires explicit review')
        run('state().save.onclick()')
        assert.equal(results().length,2)
        run('beginRegion(15);state().overlay.pointerdown(press);state().overlay.pointercancel(press)')
        assert.equal(results().length,2,'interrupted touch cannot commit')
    })
}
await check('an older PDF render cannot commit after a newer destination',async()=>{
    const {run,events}=adapter()
    run('pending={};queuePage=index=>new Promise(resolve=>pending[index]=resolve);older=gotoPdf({page:1});newer=gotoPdf({page:3})')
    await run('pending[3](true);newer')
    await run('pending[1](true);older')
    assert.deepEqual(events.filter(x=>x.type==='location').map(x=>x.anchor.page),[3])
    assert.equal(run('location.anchor.page'),3)
})
await check('two rapid relative PDF commands advance twice',async()=>{
    const {run,events}=adapter()
    run(`activeFormat='pdf';location={anchor:{page:0}};pending={};queuePage=index=>new Promise(resolve=>pending[index]=resolve);first=dispatch({action:'next'});second=dispatch({action:'next'})`)
    await new Promise(setImmediate)
    await run('pending[1](true);first')
    await new Promise(setImmediate)
    await run('pending[2]?.(true);second')
    assert.deepEqual(events.filter(x=>x.type==='location').map(x=>x.anchor.page),[1,2])
})
await check('flush drains comic navigation before its saved snapshot',async()=>{
    const {run,events}=adapter()
    run(`activeFormat='cbz';pdf=null;view={isFixedLayout:true,book:{format:'cbz',sections:[{pageId:'a'},{pageId:'b'}]},renderer:{getContents:()=>[],getBoundingClientRect:()=>({left:0,top:0})}};fixedLayout=new FixedLayoutIntegration(view,view.book,fixedContents,()=>{});location={anchor:comicAnchor(view.book,0)};gotoEpub=()=>new Promise(resolve=>release=()=>{reportLocation({anchor:comicAnchor(view.book,1)});resolve()});navigation=dispatch({action:'goto',anchor:{page:1}})`)
    await new Promise(setImmediate)
    run(`flushing=dispatch({action:'flush',request:5})`)
    await new Promise(setImmediate)
    assert.equal(events.some(x=>x.type==='flushed'),false)
    await run('release();navigation;flushing')
    assert.equal(events.at(-2).anchor.page,1)
    assert.equal(events.at(-1).type,'flushed')
})
await check('Fixed-layout Back and Forward retain their history target after source failure',async()=>{
    const {run,events}=adapter()
    run(`activeFormat='epub';pdf=null;view={isFixedLayout:true,book:{sections:[{},{},{}]}};fixedLayout={activeIndex:2,visibleContents:()=>[]};history=[{index:0},{index:1},{index:2}];historyIndex=2;location={anchor:{index:2}};fail=true;gotoEpub=async anchor=>{if(fail)throw Error('fixture source unavailable');location={anchor};fixedLayout.activeIndex=anchor.index}`)
    await run(`dispatch({action:'back'})`)
    assert.equal(run('historyIndex'),2);assert.equal(run('location.anchor.index'),2)
    assert(events.some(event=>event.type==='navigationError'&&event.message.includes('fixture source unavailable')))
    await run(`fail=false;dispatch({action:'back'})`)
    assert.equal(run('historyIndex'),1);assert.equal(run('location.anchor.index'),1)
    await run(`fail=true;dispatch({action:'forward'})`)
    assert.equal(run('historyIndex'),1);assert.equal(run('location.anchor.index'),1)
    await run(`fail=false;dispatch({action:'forward'})`)
    assert.equal(run('historyIndex'),2);assert.equal(run('location.anchor.index'),2)
})
await check('Fixed-layout footnote links queue exact passage reveal and retain owned history',async()=>{
    const {run,context}=adapter()
    context.destination={startContainer:{},getClientRects:()=>[{left:20,right:80,top:650,bottom:670}]}
    context.documents=[0,1].map(index=>({documentElement:{},querySelector:()=>null,defaultView:{
        focus:()=>{context.focused=index},frameElement:{clientWidth:600,clientHeight:800,getBoundingClientRect:()=>({left:0,top:0,width:600,height:800})},
    }}))
    run(`activeFormat='epub';pdf=null;prefs={spread:false};noteGeneration=1;revealed=[];scrolls=[];shown=0;
        view={isFixedLayout:true,book:{sections:[{},{}],rendition:{spread:'none'}},resolveNavigation:()=>({index:1,anchor:()=>destination}),
            renderer:{getSpreadOf:section=>({index:view.book.sections.indexOf(section),side:'center'}),style:{},setAttribute(){},
                goTo:async({index})=>{shown=index},getContents:()=>[{doc:documents[shown]}],clientWidth:600,clientHeight:600,
                getBoundingClientRect:()=>({left:0,top:0}),scrollBy:delta=>scrolls.push(delta)}};
        documents.forEach((doc,index)=>fixedContents.set(doc,{index}));
        fixedLayout=new FixedLayoutIntegration(view,view.book,fixedContents,({index,range})=>{location={anchor:{index}};revealed.push(range)});
        fixedLayout.prepare(prefs);location={anchor:{index:0}};history=[location.anchor];historyIndex=0;
        navigationTail=new Promise(resolve=>release=resolve);following=followFootnoteLink('chapter.xhtml#passage',0,null,view,1,session)`)
    await new Promise(setImmediate)
    assert.equal(run('revealed.length'),0,'Passage navigation waits for preceding fixed-layout work')
    await run('release();following')
    assert.equal(run('revealed[0]===destination'),true,'The resolved source range reaches the application integration')
    assert.equal(run('fixedLayout.activeIndex'),1)
    assert.equal(run('scrolls.some(delta=>delta.top>0)'),true)
    assert.deepEqual(JSON.parse(run('JSON.stringify(history)')),[{index:0},{index:1}])
    run('fixedLayout.focus()');assert.equal(context.focused,1)
})
await check('A superseded or abandoned footnote cannot navigate a replacement publication',async()=>{
    for(const stage of ['resolution','queue']){
        const {run,events}=adapter()
        run(`activeFormat='epub';pdf=null;noteGeneration=1;navigated=0;
            view={isFixedLayout:true,book:{sections:[{},{}]},resolveNavigation:async()=>({index:1})};
            fixedLayout={view,activeIndex:0,visibleContents:()=>[]};gotoEpub=async()=>{navigated++};location={anchor:{index:0}};history=[location.anchor];historyIndex=0`)
        if(stage==='resolution')run('view.resolveNavigation=()=>new Promise(resolve=>release=()=>resolve({index:1}))')
        else run('navigationTail=new Promise(resolve=>release=resolve)')
        run(`following=followFootnoteLink('chapter.xhtml#passage',0,null,view,1,session)`)
        await new Promise(setImmediate)
        if(stage==='resolution')run('view={book:{sections:[{}]}}')
        else run('noteGeneration++')
        await run('release();following')
        assert.equal(run('navigated'),0,stage)
        assert.equal(events.some(event=>event.type==='navigationJump'),false,stage)
        assert.equal(run('historyIndex'),0,stage)
    }
})
await check('Reflowable footnote links keep their public View navigation route',async()=>{
    const {run,events}=adapter()
    run(`activeFormat='epub';pdf=null;noteGeneration=1;navigated=[];fixedLayout=null;
        view={isFixedLayout:false,history:{canGoBack:false,canGoForward:false},renderer:{},
            resolveNavigation:async()=>({index:1}),goTo:async href=>navigated.push(href)};
        location={anchor:{index:0}};history=[location.anchor];historyIndex=0`)
    await run(`followFootnoteLink('chapter.xhtml#passage',0,null,view,1,session)`)
    assert.deepEqual(JSON.parse(run('JSON.stringify(navigated)')),['chapter.xhtml#passage'])
    assert.equal(events.filter(event=>event.type==='navigationJump').length,1)
})
await check('comic companion-page pan survives a saved-position round trip',async()=>{
    const {run,context,content,events}=adapter()
    let left=2200
    context.parts=[0,1].map(index=>({index,doc:{querySelector:()=>({}),defaultView:{frameElement:{getBoundingClientRect:()=>({left:index*1800-left,top:0,width:1800,height:2400})}}}}))
    context.scrollBy=delta=>{left+=delta.left}
    run(`activeFormat='cbz';pdf=null;view={book:{format:'cbz',sections:[{pageId:'a'},{pageId:'b'}]},renderer:{getContents:()=>parts,getBoundingClientRect:()=>({left:0,top:0,width:800,height:600}),scrollBy}};location={anchor:comicAnchor(view.book,0)}`)
    await run(`dispatch({action:'flush'})`)
    const anchor=events.findLast(x=>x.type==='location').anchor
    assert.equal(anchor.page,1)
    left=0;context.saved=anchor
    run('restoreComicPosition(saved)')
    assert(Math.abs(left-2200)<.001)
    assert.equal(content.scrollLeft,0)
})
await check('Comic fit spreads retain their selected page during capture',async()=>{
    const {run,context,events}=adapter()
    for(const height of [400,1200]){
        context.parts=[0,1].map(index=>({index,doc:{querySelector:()=>({}),defaultView:{frameElement:{getBoundingClientRect:()=>({left:100+index*300,top:-100,width:300,height})}}}}))
        run(`activeFormat='cbz';pdf=null;view={book:{format:'cbz',sections:[{pageId:'a'},{pageId:'b'}]},renderer:{getContents:()=>parts,getBoundingClientRect:()=>({left:0,top:0,width:800,height:600})}};location={anchor:comicAnchor(view.book,1)}`)
        await run(`dispatch({action:'flush'})`)
        const anchor=events.findLast(event=>event.type==='location').anchor
        assert.equal(anchor.page,1)
        assert(Math.abs(anchor.position[1]-100/height)<.00001)
    }
})
await check('PDF anchors retain both viewport axes',async()=>{
    const {run,content}=adapter()
    content.scrollLeft=450;content.scrollTop=250
    run('saved=pdfAnchor(0,.25)')
    content.scrollLeft=0;content.scrollTop=0
    await run('gotoPdf(saved)')
    assert.equal(content.scrollLeft,450);assert.equal(content.scrollTop,250)
})
await check('Previous from physical PDF page 2 reaches the first spread',async()=>{
    const {run,events}=adapter()
    run(`activeFormat='pdf';prefs={spread:true};location={anchor:{page:1}}`)
    await run(`dispatch({action:'previous'})`)
    assert.equal(events.findLast(x=>x.type==='location')?.anchor.page,0)
    assert.equal(events.some(x=>x.type==='navigationError'),false)
})
await check('annotation chunks commit atomically and obsolete transfers cannot repaint',async()=>{
    const {run,context}=adapter()
    run('pdf=null')
    const records=Array.from({length:400},(_,i)=>({id:String(i),text:'漢📘\u0001'.repeat(500),anchor:{page:i}})),encoded=JSON.stringify(records)
    for(let offset=0;offset<encoded.length;offset+=32768){
        const end=Math.min(encoded.length,offset+32768)
        context.command={action:'annotations',revision:1,offset,chunk:encoded.slice(offset,end),complete:end===encoded.length}
        await run('dispatch(command)')
        if(end<encoded.length)assert.equal(run('annotations.length'),0)
    }
    assert.deepEqual(JSON.parse(run('JSON.stringify(annotations)')),records)
    await run(`dispatch({action:'annotations',revision:2,offset:0,chunk:'[',complete:false})`)
    await run(`dispatch({action:'annotations',revision:3,value:[{id:'current'}]})`)
    await run(`dispatch({action:'annotations',revision:2,offset:1,chunk:']',complete:true})`)
    assert.equal(run('annotations[0].id'),'current')
    await run(`dispatch({action:'annotations',revision:4,value:[]})`)
    assert.equal(run('annotations.length'),0)
})
await check('opening with zero rendered documents reports failure',async()=>{
    const {run,context,document,events}=adapter()
    const book={sections:[{}],metadata:{}}
    const publication={isFixedLayout:false,renderer:{getContents:()=>[]},history:{addEventListener(){},canGoBack:false,canGoForward:false},addEventListener(){},open:async()=>{},init:async()=>{}}
    context.publication=publication;context.book=book;document.createElement=()=>publication
    run(`pdf=null;publication.book=book;theme=()=>{};applyAppearance=async()=>true;paintEpub=async()=>{};openFoliate=config=>mountFoliate(book,config)`)
    await run(`dispatch({action:'open',format:'epub'})`)
    assert.equal(events.some(x=>x.type==='opened'),false)
    assert(events.some(x=>x.type==='error'&&x.message.includes('first document')))
})
await check('text-search excerpts and ranges span formatting boundaries and exact endpoints',async()=>{
    const ranges=(strings,query)=>[...literalTextMatches(strings,query,(startIndex,startOffset,endIndex,endOffset)=>({startIndex,startOffset,endIndex,endOffset}))]
    for(const [strs,query] of [
        [['quick ','brown ','fox'],'quick brown fox'],[['same',' and ','same'],'same and same'],[['a','b','c'],'abc'],[['same'],'same'],[['ab','ab'],'aba'],[['','ABC',''],'ABC'],
    ]){
        const matches=ranges(strs,query),match=matches[0]
        assert.equal(match?.excerptParts.match,query,JSON.stringify({strs,query,matches}))
        const range=match.range,offset=index=>strs.slice(0,index).join('').length
        assert.equal(strs.join('').slice(offset(range.startIndex)+range.startOffset,offset(range.endIndex)+range.endOffset),query)
        assert.equal(match.excerptParts.pre+match.excerptParts.match+match.excerptParts.post,strs.join(''))
    }
    assert.deepEqual(ranges(['İABC'],'abc')[0].range,{startIndex:0,startOffset:1,endIndex:0,endOffset:4})
    assert.deepEqual(ranges(['I\u0307ABC'],'abc')[0].range,{startIndex:0,startOffset:2,endIndex:0,endOffset:5})
    assert.equal(ranges(['qui','ck'],'ick')[0]?.excerptParts.match,'ick')
    assert.deepEqual(ranges(['e','\u0301','clair'],'éclair'),[])
    assert.equal(ranges(['e','\u0301','clair'],'e\u0301clair')[0]?.excerptParts.match,'e\u0301clair')
    assert.equal(ranges(['📚','a.*','[x]'],'a.*[x]')[0]?.range.startOffset,0)
    assert.equal(ranges(['abababa'],'aba').length,2)
    assert.deepEqual(ranges(['text'],''),[])
})
await check('large Unicode events use bounded native frames and locations omit passage text',async()=>{
    const {run,context,events}=adapter()
    const text='📚'.repeat(400000)
    context.largeText=text
    run(`emit('selection',{text:largeText,anchor:{page:0,segments:[{page:0,start:0,length:largeText.length,boxes:[[0,0,10,10]]}]}})`)
    const frames=events.filter(e=>e.type==='bridgeChunk')
    assert(frames.length>1)
    for(const frame of frames)assert(Buffer.byteLength(JSON.stringify(frame))<=1048576)
    const message=JSON.parse(frames.map(e=>e.chunk).join(''))
    assert.equal(message.text,text);assert.equal(message.anchor.segments[0].length,text.length)
    events.length=0
    run(`reportLocation({anchor:{page:0},progress:.5,text:largeText});dispatch({action:'flush'})`)
    await new Promise(setImmediate)
    for(const event of events.filter(e=>e.type==='location'))assert.equal(Object.hasOwn(event,'text'),false)
    assert.equal(events.some(e=>e.type==='bridgeChunk'),false)
})
await check('a legacy oversized PDF goto reassembles before rendering and keeps its text length',async()=>{
    const {run,context,events}=adapter()
    context.request={action:'goto',session:'review',anchor:{page:1,segments:[{page:1,start:7,text:'📚'.repeat(400000),boxes:[[0,0,10,10]]}]}}
    const encoded=JSON.stringify(context.request)
    run(`selectedRange=null;selectPdfText=(page,start,length)=>selectedRange={page,start,length}`)
    for(let offset=0;offset<encoded.length;offset+=32768){
        const end=Math.min(encoded.length,offset+32768)
        context.frame={action:'bridgeChunk',session:'review',bridgeRevision:1,offset,total:encoded.length,chunk:encoded.slice(offset,end),complete:end===encoded.length}
        assert(Buffer.byteLength(JSON.stringify(context.frame))<1048576)
        await run('dispatch(frame)')
        if(end<encoded.length)assert.equal(events.some(e=>e.type==='location'),false)
    }
    assert.equal(run('selectedRange.length'),800000)
    assert.equal(run('selectedRange.start'),7)
    assert.equal(events.findLast(e=>e.type==='location').anchor.page,1)
    await run(`dispatch({action:'bridgeChunk',session:'review',bridgeRevision:2,offset:0,total:5,chunk:'{',complete:false});dispatch({action:'flush'})`)
    assert.equal(events.at(-1).type,'bridgeError')
})
await check('unavailable cached resources request recovery even when the loader catches errors',async()=>{
    const {run,context,events}=adapter()
    context.fetch=async path=>path==='book-index'?indexResponse({file:'abc',size:10}):{ok:false}
    context.makeEpubBook=async(index,loader)=>{context.publicationLoader=loader;try{await loader.loadText('chapter.xhtml')}catch{};return {}}
    run('mountFoliate=async()=>{};theme=()=>{}')
    await run(`openFoliate({format:'epub'})`)
    assert(events.some(e=>e.type==='error'&&e.cacheFailure===true&&e.message.includes('unavailable')))
})
await check('same-length cache corruption after preparation is rejected before document parsing',async()=>{
    const {run,context,events}=adapter()
    const original=new TextEncoder().encode('Readable original'),damaged=new TextEncoder().encode('Readable modified')
    assert.equal(original.byteLength,damaged.byteLength)
    const digest=[...new Uint8Array(await crypto.subtle.digest('SHA-256',original))].map(x=>x.toString(16).padStart(2,'0')).join('')
    context.fetch=async path=>path==='book-index'?indexResponse({file:'abc',size:original.byteLength,sha256:digest}):response(damaged)
    context.makeEpubBook=async(index,loader)=>{context.publicationLoader=loader;await loader.loadText('chapter.xhtml');return {}}
    run('mountFoliate=async()=>{};theme=()=>{}')
    await run(`dispatch({action:'open',format:'epub'})`)
    assert(events.some(e=>e.type==='error'&&e.cacheFailure===true&&e.message.includes('digest')),JSON.stringify(events))
    assert.equal(events.some(e=>e.type==='opened'),false)
})
await check('oversized text is rejected before fetching or materializing the resource',async()=>{
    const {run,context,events}=adapter();let requests=0
    context.fetch=async path=>{if(path==='book-index')return indexResponse({file:'abc',size:268435456});requests++;throw Error('Oversized resource must not be fetched')}
    context.makeEpubBook=async(index,loader)=>{context.publicationLoader=loader;await loader.loadText('chapter.xhtml');return {}}
    run('theme=()=>{};mountFoliate=async()=>{}')
    await run(`dispatch({action:'open',format:'epub'})`)
    assert.equal(requests,0)
    assert(events.some(e=>e.type==='error'&&e.message.includes('media limit')))
    assert.equal(events.some(e=>e.type==='opened'),false)
})
await check('actual response bytes are bounded even when the descriptor understates size',async()=>{
    const {run,context,events}=adapter();let cancelled=false
    context.fetch=async path=>path==='book-index'?indexResponse({file:'abc',size:10}):{ok:true,body:new ReadableStream({start(controller){controller.enqueue(new Uint8Array(65536))},cancel(){cancelled=true}})}
    context.makeEpubBook=async(index,loader)=>{context.publicationLoader=loader;await loader.loadText('chapter.xhtml');return {}}
    run('theme=()=>{};mountFoliate=async()=>{}')
    await run(`dispatch({action:'open',format:'epub'})`)
    assert(cancelled)
    assert(events.some(e=>e.type==='error'&&e.message.includes('declared size')))
})
if(failures.length){console.error(JSON.stringify({status:'failed',checks:failures}));process.exitCode=1}
