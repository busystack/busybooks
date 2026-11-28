// Owned conversion helpers. All pixel boxes here are temporary presentation geometry.
export function box(left, top, width, height) {
    return {left, top, width, height, right:left+width, bottom:top+height}
}
export function intersection(a,b) {
    const left=Math.max(a.left,b.left),top=Math.max(a.top,b.top)
    const width=Math.min(a.right,b.right)-left,height=Math.min(a.bottom,b.bottom)-top
    return width>0&&height>0?box(left,top,width,height):null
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
