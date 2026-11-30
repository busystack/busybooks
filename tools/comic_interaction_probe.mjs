// Actual reader handlers with controlled event targets; native geometry is
// checked separately by formats_native_proof.js in WebKitGTK.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import vm from 'node:vm'

const source=readFileSync(new URL('../assets/reader/reader.js',import.meta.url),'utf8')
const marks=[],scroll=[],events=[]
class Target {
    dataset={};style={};listeners=new Map()
    addEventListener(type,handler){const list=this.listeners.get(type)??[];list.push(handler);this.listeners.set(type,list)}
    removeEventListener(type,handler){this.listeners.set(type,(this.listeners.get(type)??[]).filter(x=>x!==handler))}
    fire(type,data={}){const event={isTrusted:true,button:0,pointerId:1,screenX:200,screenY:200,clientX:200,clientY:200,detail:1,target:this,preventDefault(){},stopPropagation(){},...data};for(const handler of [...this.listeners.get(type)??[]])handler(event)}
    closest(){return this.dataset.regionId?this:null}
    setPointerCapture(){}
    setAttribute(){}
    getBoundingClientRect(){return {left:parseFloat(this.style.left)||0,top:parseFloat(this.style.top)||0,width:parseFloat(this.style.width)||0,height:parseFloat(this.style.height)||0}}
    remove(){const index=marks.indexOf(this);if(index>=0)marks.splice(index,1)}
}
const img=new Target(),doc=new Target(),body=new Target()
Object.assign(img,{offsetLeft:0,offsetTop:0,clientWidth:600,clientHeight:900,getBoundingClientRect:()=>({left:0,top:0,width:600,height:900})})
body.append=mark=>marks.push(mark)
Object.assign(doc,{body,querySelector:()=>img,querySelectorAll:()=>[...marks],createElement:()=>new Target()})
const context=vm.createContext({getContents:publication=>publication.renderer.getContents(),doc,document:doc,content:{clientWidth:600,clientHeight:900},strings:{},keys(){},isComic:()=>true,regionSelection:null,view:{renderer:{getContents:()=>[{doc,index:0}],scrollBy:delta=>scroll.push(delta)},book:{sections:[{pageId:'a'.repeat(64)}]}},annotations:[{id:'saved-region',annotationKind:'region',anchor:{page:0,pageId:'a'.repeat(64),region:[.1,.2,.3,.4]},color:'blue'}],colors:{blue:'blue'},emit:(type,data)=>events.push({type,...data}),setTimeout,clearTimeout})
vm.runInContext(source.slice(source.indexOf('let annotationActivation'),source.indexOf('function userNavigation'))+source.slice(source.indexOf('function setupComicPage'),source.indexOf('function beginRegion'))+source.slice(source.indexOf('function paintRegions'),source.indexOf('async function mountFoliate'))+';scheduleVisualRegions=()=>{};setupComicPage(doc,0)',context)
const mark=marks[0]
assert.equal(mark.style.pointerEvents,'none','The comic region cannot block the artwork hit target')
assert.equal(mark.listeners.size,0,'The marking has no pointer or keyboard actions')
doc.fire('pointerdown',{target:img})
img.fire('pointermove',{screenX:140,screenY:80})
img.fire('pointerup')
assert.equal(scroll.length,1)
assert.equal(scroll[0].left,60);assert.equal(scroll[0].top,120)
assert.equal(events.length,0,'Dragging across a mark pans without opening its editor')
doc.fire('pointerdown',{target:img})
img.fire('pointermove',{screenX:199,screenY:199})
img.fire('pointerup')
assert.equal(scroll.length,1,'Pointer jitter does not pan')
doc.fire('pointerdown',{target:img})
img.fire('pointermove',{screenX:180,screenY:170});img.fire('pointerup')
assert.equal(scroll.length,2,'Ordinary artwork drag remains panning')
console.log(JSON.stringify({status:'passed',checks:8,scope:'Comic border does not capture pointer input; original artwork drag and jitter behavior'}))
