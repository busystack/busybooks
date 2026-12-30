// Fresh, application-owned interfaces around the application adapter. These
// fixtures do not load or replace any browser/engine implementation.
import assert from 'node:assert/strict'
import fs from 'node:fs/promises'
import vm from 'node:vm'
import * as publicationKeys from '../assets/reader/publication_keys.mjs'
const source=(await fs.readFile(new URL('../assets/reader/reader.js',import.meta.url),'utf8')).replace(/^import .*\r?\n/gm,'').replaceAll('import.meta.url',"'https://busybooks.local/reader.js'")
const events=[],frames=[],rootListeners=new Map(),listeners=new Map()
const target={closest:()=>null},content={clientWidth:900,clientHeight:600,style:{setProperty(){}},addEventListener(){},contains:value=>value===target}
let connected=true,selected=true,left=30
const container={get isConnected(){return connected}}
const range={startContainer:container,startOffset:0,endContainer:container,endOffset:7,getClientRects:()=>[{left,top:40,right:left+70,bottom:60}]}
const selectedText={get rangeCount(){return selected?1:0},get isCollapsed(){return !selected},getRangeAt:()=>range,toString:()=> 'library'}
const doc={addEventListener:(name,listener)=>{const group=listeners.get(name)??[];group.push(listener);listeners.set(name,group)},getSelection:()=>selectedText,defaultView:{frameElement:{clientWidth:800,clientHeight:600,getBoundingClientRect:()=>({left:10,top:20,width:800,height:600})}}}
const publication={parts:[{doc,index:0}]}
const document={querySelector:name=>name==='#content'?content:null,querySelectorAll:()=>[],addEventListener:(name,listener)=>rootListeners.set(name,listener),body:{style:{setProperty(){}}},getSelection:()=>({rangeCount:0,isCollapsed:true})}
const context=vm.createContext({...publicationKeys,URL,console,setTimeout,clearTimeout,performance:{now:()=>0},
 requestAnimationFrame:callback=>frames.push(callback),ResizeObserver:class{observe(){}},
 document,window:{location:{href:'https://busybooks.local/?session=focus-probe'},chrome:{webview:{postMessage:text=>events.push(JSON.parse(text))}}},
 pdfjs:{GlobalWorkerOptions:{}},noTypography:{fontFamily:false,textMetrics:false},TypographyWork:class{navigate(){}},
 readerContents:value=>value?.parts??[],fixtureDoc:doc,fixtureView:publication})
vm.runInContext(source,context)
vm.runInContext('view=fixtureView;observePublicationFocus(fixtureDoc,view)',context)
const pointer=listeners.get('pointerdown')[0],focus=listeners.get('focusin')[0]
const keys=vm.runInContext('keys',context)
function keyDown(key, options={}){
    events.length=0
    let prevented=false
    keys({key,currentTarget:doc,target,isTrusted:true,repeat:false,ctrlKey:false,altKey:false,shiftKey:false,metaKey:false,
        preventDefault(){prevented=true},...options})
    return prevented
}
for(const [key,options] of [
    ['F11',{isComposing:true}], ['F11',{keyCode:229}], ['F11',{defaultPrevented:true}],
    ['F11',{isTrusted:false}], ['F11',{currentTarget:{}}], ['F11',{target:{isContentEditable:true}}],
    ['s',{ctrlKey:true,getModifierState:name=>name==='AltGraph'}], ['a',{ctrlKey:true}],
    ['Insert',{ctrlKey:true}], ['F10',{shiftKey:true}], ['Control',{ctrlKey:true}],
]){
    assert.equal(keyDown(key,options),false,key)
    assert.equal(events.length,0,key)
}
assert.ok(keyDown('Home',{ctrlKey:true,code:'Home'}))
assert.deepEqual(events,[{type:'key',session:'focus-probe',key:'Home',code:'Home',
    control:true,alt:false,shift:false,meta:false,repeat:false}])
assert.ok(keyDown('Enter',{ctrlKey:true,code:'NumpadEnter',repeat:true}))
assert.deepEqual(events[0],{type:'key',session:'focus-probe',key:'Enter',code:'NumpadEnter',
    control:true,alt:false,shift:false,meta:false,repeat:true})
assert.ok(keyDown('Tab',{ctrlKey:true}))
assert.equal(events[0].type,'key','modified Tab is a chord, not publication traversal')
assert.ok(keyDown(' ',{shiftKey:true}))
assert.equal(events[0].shift,true)
const comic = { comic:true, dialogOpen:false }
const trusted = key => ({ key, isTrusted:true })
assert.equal(publicationKeys.publicationKey(trusted('Home'),comic),'comicEdge')
assert.equal(publicationKeys.publicationKey({...trusted('Home'),ctrlKey:true},comic),'command')
assert.equal(publicationKeys.publicationKey({...trusted('ArrowRight'),shiftKey:true},comic),'extend')
assert.equal(publicationKeys.publicationKey(trusted('Escape'),{dialogOpen:true}),'closeDialog')
assert.equal(publicationKeys.publicationKey(trusted('Tab'),{dialogOpen:true}),undefined)
assert.equal(publicationKeys.publicationKey(trusted('ArrowDown'),{}),'native')
assert.equal(publicationKeys.publicationKey(trusted('Tab'),{}),'tab')
const visibleLink = {getBoundingClientRect:()=>({left:0,top:0,width:80,height:15})}
const hiddenLink = {getBoundingClientRect:()=>({left:0,top:900,width:80,height:15})}
const frameDoc = {...doc,querySelectorAll:()=>[hiddenLink,visibleLink]}
const marker = {disabled:false}, indicators = new Map([['note',marker]])
assert.equal(publicationKeys.publicationTabTarget(frameDoc,false,content,indicators),visibleLink)
frameDoc.activeElement=visibleLink
assert.equal(publicationKeys.publicationTabTarget(frameDoc,false,content,indicators),marker)
assert.equal(publicationKeys.publicationTabTarget(frameDoc,true,content,indicators),null)
events.length=0
pointer({type:'pointerdown',isTrusted:false,target})
assert.equal(events.length,0,'synthetic probe input cannot impersonate native user focus')
pointer({type:'pointerdown',isTrusted:true,target})
assert.equal(events.at(-1).type,'contentFocus');assert.equal(events.at(-1).source,'pointer');assert.equal(events.at(-1).session,'focus-probe')
focus({type:'focusin',isTrusted:true,target});assert.equal(events.at(-1).source,'focus')
events.length=0
vm.runInContext('view={parts:[]}',context)
pointer({type:'pointerdown',isTrusted:true,target})
assert.equal(events.length,0,'a detached publication document cannot report focus for its replacement')
vm.runInContext('view=fixtureView',context)
publication.parts=[]
pointer({type:'pointerdown',isTrusted:true,target})
assert.equal(events.length,0,'a no-longer-visible fixed page cannot report focus')
publication.parts=[{doc,index:0}]
const anchor={cfi:'epubcfi(/6/2!/4/2,/1:53,/1:60)',index:0}
context.fixtureAnchor=anchor
vm.runInContext("selection={text:'library',anchor:fixtureAnchor,reference:'Chapter 1'};refreshSelectionGeometry()",context)
assert.deepEqual(events.at(-1).anchor,anchor,'resize preserves the original durable source coordinates')
assert.deepEqual(events.at(-1).rect,{x:40,y:60,width:70,height:20})
assert.notEqual(events.at(-1).settled,true,'resize must not request a selection popover')
left=80
events.length=0
vm.runInContext('scheduleSelectionGeometry();scheduleSelectionGeometry()',context)
while(frames.length)frames.shift()()
assert.equal(events.length,1,'a resize burst publishes only its latest geometry')
assert.equal(events[0].rect.x,90)
events.length=0
vm.runInContext('scheduleSelectionGeometry();view={parts:[]}',context)
while(frames.length)frames.shift()()
assert.equal(events.length,0,'late resize work cannot publish into a replacement renderer')
vm.runInContext('view=fixtureView',context)
// Reuse the same live Range and change a handle with no delay. A timer cannot
// distinguish this from the late selectionchange for a search result.
range.cloneRange=()=>({...range})
publication.getProgressOf=()=>({})
publication.getCFI=()=>'epubcfi(/6/2!/4/2,/1:53,/1:60)'
context.destination={...range}
vm.runInContext(`
    selectionIntent={view,index:0,revision:selectionRevision,anchor:()=>destination}
    reportEpubSelection(fixtureDoc,0,false)
    selectionIntent=null
    reportEpubSelection(fixtureDoc,0,false)
`,context)
assert.equal(events.at(-1).programmatic,true)
context.performance.now=()=>90000
vm.runInContext('refreshSelectionGeometry()',context)
assert.equal(events.at(-1).programmatic,true,'resizing preserves programmatic ownership indefinitely')
range.startOffset=1
vm.runInContext('reportEpubSelection(fixtureDoc,0,false)',context)
assert.equal(events.at(-1).programmatic,false,'dragging the same DOM Range is a user selection')
selectedText.setBaseAndExtent=()=>assert.fail('native handles must not be replaced')
vm.runInContext(`
    typographyWork.canRestore=()=>true
    const restore={selections:captureEpubSelections()}
    restoreEpubSelections(restore)
`,context)
assert.equal(events.at(-1).programmatic,false)
const size=events.length
vm.runInContext('reportEpubSelection({getSelection:()=>null},0);dropSelection({})',context)
assert.equal(events.length,size,'detached content cannot clear a different selection')
vm.runInContext(`
    selectionIntent={view,index:0,revision:selectionRevision-1,anchor:()=>fixtureDoc.getSelection().getRangeAt(0)}
    reportEpubSelection(fixtureDoc,0,false)
    selectionIntent=null
`,context)
assert.equal(events.at(-1).programmatic,false,'obsolete navigation cannot claim a handle adjustment')
connected=false
vm.runInContext('refreshSelectionGeometry()',context)
assert.equal(events.at(-1).anchor,null,'a detached range clears stale native selection')
// Check the actual capability message consumed by ReaderNavigation.
function navigation(setup) {
    events.length=0
    vm.runInContext(setup+';reportNavigation()',context)
    assert.equal(events.length,1)
    const [{type,session,...capabilities}]=events
    assert.equal(type,'navigation')
    assert.equal(session,'focus-probe')
    return capabilities
}
const finalSpread={back:true,forward:false,previous:true,next:false,speechNext:true}
assert.deepEqual(navigation(`
    view=null; pdf={numPages:4}; prefs={spread:true}; location={anchor:{page:2}}
    history=[{},{}]; historyIndex=1
`),finalSpread)
assert.deepEqual(navigation('location.anchor.page=3'),{...finalSpread,speechNext:false})
assert.deepEqual(navigation(`
    pdf=null; view={isFixedLayout:true,book:{sections:[{},{},{},{}]}}
    fixedLayout={visibleContents:()=>[{index:2},{index:3}]}; location={anchor:{index:2}}
`),finalSpread)
assert.deepEqual(navigation("activeFormat='cbz'"),{...finalSpread,speechNext:false})
assert.deepEqual(navigation(`
    activeFormat='epub'; fixedLayout=null
    view={history:{canGoBack:false,canGoForward:true},renderer:{atStart:true,atEnd:false}}
`),{back:false,forward:true,previous:false,next:true,speechNext:true})
console.log(JSON.stringify({status:'passed',scope:'Owned focus protocol: trusted input/current visible document only; bounded resize geometry retains exact source anchor, suppresses popovers, rejects replacement work and clears detached selection; native focus verified separately'}))
