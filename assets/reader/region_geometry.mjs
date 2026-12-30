// Owned conversion helpers. All pixel boxes here are temporary presentation geometry.
export function box(left, top, width, height) {
    return {left, top, width, height, right:left+width, bottom:top+height}
}
export function intersection(a,b) {
    const left=Math.max(a.left,b.left),top=Math.max(a.top,b.top)
    const width=Math.min(a.right,b.right)-left,height=Math.min(a.bottom,b.bottom)-top
    return width>0&&height>0?box(left,top,width,height):null
}

// Place the button near the top edge of the visible mark. Spread coincident
// buttons across rows so that each annotation retains its own hit target.
export function regionIndicatorPosition(rect,viewport,occupied,size=18) {
    if(!rect)return null
    const gap=3,step=size+gap
    if(viewport.width<size||viewport.height<size)return null
    const right=viewport.right-size,bottom=viewport.bottom-size
    const startX=Math.max(viewport.left,Math.min(right,rect.right-size))
    const startY=Math.max(viewport.top,Math.min(bottom,rect.top-size-gap))
    const columns=Math.floor(viewport.width/step)+1
    const rows=Math.floor(viewport.height/step)+1
    for(let row=0;row<rows;row++){
        const y=startY+row*step<=bottom?startY+row*step:viewport.top+(row-Math.floor((bottom-startY)/step)-1)*step
        if(y>bottom)continue
        for(let column=0;column<columns;column++){
            const x=startX-column*step>=viewport.left?startX-column*step:right-(column-Math.floor((startX-viewport.left)/step)-1)*step
            if(x<viewport.left)continue
            const candidate=box(x,y,size,size)
            if(!occupied.some(other=>intersection(candidate,other)))return candidate
        }
    }
    return null
}
// Keep the larger touch buttons off the selected line and its native
// handles. Stack nearby marks vertically in the outside page margin.
export function touchIndicatorPosition(rect,viewport,occupied,bookmark) {
    const size=44
    if(!rect||!intersection(rect,viewport)||viewport.width<size)return null
    const top=bookmark?rect.top:rect.top+(rect.height-size)/2
    const column=box(viewport.right-size,viewport.top,size,viewport.height)
    return regionIndicatorPosition(box(column.left,top+size+3,size,0),column,occupied,size)
}
export function toAbsolute(rect,bounds) {
    return box(bounds.left+rect[0]*bounds.width,bounds.top+rect[1]*bounds.height,
        rect[2]*bounds.width,rect[3]*bounds.height)
}
export function toRelative(rect,bounds) {
    return [(rect.left-bounds.left)/bounds.width,(rect.top-bounds.top)/bounds.height,
        rect.width/bounds.width,rect.height/bounds.height]
}
export function pdfRegion(viewport,relative) {
    const [x,y,w,h]=relative
    const first=viewport.convertToPdfPoint(x*viewport.width,y*viewport.height)
    const last=viewport.convertToPdfPoint((x+w)*viewport.width,(y+h)*viewport.height)
    return [Math.min(first[0],last[0]),Math.min(first[1],last[1]),
        Math.abs(first[0]-last[0]),Math.abs(first[1]-last[1])]
}
export function renderedPdfRegion(viewport,region,bounds) {
    const [x,y,w,h]=region
    const [x1,y1,x2,y2]=viewport.convertToViewportRectangle([x,y,x+w,y+h])
    return toAbsolute([Math.min(x1,x2)/viewport.width,Math.min(y1,y2)/viewport.height,
        Math.abs(x2-x1)/viewport.width,Math.abs(y2-y1)/viewport.height],bounds)
}
export function structuralPath(root,element) {
    const path=[]
    while(element!==root){
        const parent=element.parentElement
        if(!parent)return null
        path.unshift([...parent.children].indexOf(element))
        element=parent
    }
    return path
}
export function structuralElement(root,path) {
    return path.reduce((node,index)=>node?.children[index],root)
}
export function fittedArtwork(container,naturalWidth,naturalHeight,fit,position='50% 50%') {
    if(!(naturalWidth>0&&naturalHeight>0)||fit==='fill')return container
    const contain=Math.min(container.width/naturalWidth,container.height/naturalHeight)
    const cover=Math.max(container.width/naturalWidth,container.height/naturalHeight)
    const scale=fit==='cover'?cover:fit==='none'?1:fit==='scale-down'?Math.min(1,contain):contain
    const width=naturalWidth*scale,height=naturalHeight*scale
    const [x='50%',y='50%']=position.split(/\s+/)
    const offset=(value,available)=>{
        if(value==='left'||value==='top')return 0
        if(value==='right'||value==='bottom')return available
        if(value==='center')return available/2
        const amount=parseFloat(value)
        return Number.isFinite(amount)?value.endsWith('%')?available*amount/100:amount:available/2
    }
    return box(container.left+offset(x,container.width-width),
        container.top+offset(y,container.height-height),width,height)
}
