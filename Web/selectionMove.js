import {EditorSelection} from '@codemirror/state'
import {EditorView,ViewPlugin} from '@codemirror/view'
import {isolateHistory} from '@codemirror/commands'

const holdTime=300, slop=5
const clamp=(v,lo,hi)=>Math.max(lo,Math.min(hi,v))

// All offsets are in the original document. Keep the selected text in the
// document until release, including when dragging across a wrapped line.
export function moveSelection(state,pos) {
  const {main:range,ranges}=state.selection
  const {from,to,anchor,head}=range
  if(state.readOnly || ranges.length!==1 || range.empty || !Number.isInteger(pos) ||
     pos<0 || pos>state.doc.length || (pos>=from && pos<=to)) return null
  const delta=pos<from ? pos-from : pos-to
  return {
    changes:[{from,to},{from:pos,insert:state.doc.slice(from,to)}],
    selection:EditorSelection.single(anchor+delta,head+delta),
    effects:EditorView.scrollIntoView(from+delta,{y:'nearest'}),
    annotations:isolateHistory.of('full'),
    userEvent:'move.drop'
  }
}

class SelectionMove {
  constructor(view) { this.view=view }

  press(e) {
    this.cancel()
    const v=this.view, {selection,readOnly}=v.state
    if(e.button!==0 || e.detail>1 || e.metaKey || e.shiftKey || e.ctrlKey || e.altKey ||
       readOnly || !v.state.facet(EditorView.editable) || v.compositionStarted || selection.main.empty ||
       selection.ranges.length!==1) return false
    const x=e.clientX, y=e.clientY
    const hit=v.posAndSideAtCoords({x,y})
    if(!hit || hit.pos<selection.main.from || hit.pos>selection.main.to) return false
    // Check the painted selection as well. Trailing whitespace on a short
    // line can resolve to the same document offset as its last glyph.
    const boxes=v.scrollDOM.querySelectorAll('.cm-selectionBackground')
    if(!Array.from(boxes).some(box=>{
      const r=box.getBoundingClientRect()
      return x>=r.left && x<=r.right && y>=r.top && y<=r.bottom
    })) return false

    v.focus()
    this.clearFeedback()
    const listeners=new AbortController()
    const drag=this.drag={x,y,startX:x,startY:y,hit,listeners,mode:'pending'}
    const listen=(node,type,fn)=>node.addEventListener(type,fn,{capture:true,signal:listeners.signal})
    const cancel=()=>this.cancel()
    listen(window,'mousemove',event=>this.move(event))
    listen(window,'mouseup',event=>this.release(event))
    listen(window,'keydown',event=>{
      if(event.key==='Escape') { event.preventDefault(); event.stopPropagation() }
      cancel()
    })
    listen(window,'pointercancel',cancel)
    listen(window,'dragstart',event=>event.preventDefault())
    listen(v.contentDOM,'compositionstart',cancel)
    listen(v.contentDOM,'blur',cancel)
    window.addEventListener('blur',cancel,{signal:listeners.signal})
    listen(document,'visibilitychange',cancel)
    listen(v.scrollDOM,'scroll',()=>this.schedule())
    drag.timer=setTimeout(()=>this.lift(),holdTime)
    return true
  }

  lift() {
    const d=this.drag, v=this.view
    if(!d || d.mode!=='pending') return
    const {from,to}=v.state.selection.main
    d.mode='moving'
    const layer=this.layer=document.createElement('div')
    layer.className='cm-move-layer'
    layer.setAttribute('aria-hidden','true')
    layer.innerHTML='<div class="cm-move-caret" hidden></div><div class="cm-move-card"><span></span></div>'
    d.caret=layer.firstChild
    d.card=layer.lastChild
    const sample=v.state.sliceDoc(from,Math.min(to,from+80))
    d.card.firstChild.textContent=sample.replace(/\s*\n\s*/g,' ↵ ') + (to-from>80?'…':'')
    v.dom.append(layer)
    v.dom.classList.add('cm-moving-text')
    d.width=d.card.offsetWidth
    d.height=d.card.offsetHeight
    this.paint()
    layer.classList.add('lifted')
  }

  move(e) {
    if(!(e.buttons&1)) return this.cancel()
    const d=this.drag
    d.x=e.clientX
    d.y=e.clientY
    if(!d.moved) {
      if(Math.hypot(d.x-d.startX,d.y-d.startY)<slop) return
      d.moved=true
      clearTimeout(d.timer)
      // Moving before the hold threshold starts a fresh selection.
      if(d.mode==='pending') d.mode='selecting'
    }
    this.schedule()
  }

  schedule() {
    const d=this.drag
    if(!d || d.frame || d.mode==='pending') return
    d.frame=requestAnimationFrame(()=>{
      d.frame=0
      this.paint()
    })
  }

  target(x,y) {
    const v=this.view, clip=v.scrollDOM.getBoundingClientRect()
    const content=v.contentDOM.getBoundingClientRect()
    if(x<content.left || x>=content.right || y<clip.top || y>=clip.bottom) return null
    const hit=v.posAndSideAtCoords({x,y})
    const {from,to}=v.state.selection.main
    if(!hit || (hit.pos>=from && hit.pos<=to)) return null
    const rect=v.coordsAtPos(hit.pos,hit.assoc)
    return rect && {pos:hit.pos,rect}
  }

  paint() {
    const d=this.drag, v=this.view, scroller=v.scrollDOM
    const {x,y}=d, clip=scroller.getBoundingClientRect()
    if(!clip.height || !clip.width) return this.cancel()
    // Auto-scroll only while dragging, with speed set by edge proximity.
    if(d.moved && x>=clip.left && x<=clip.right) {
      const now=performance.now(), dt=clamp(now-(d.time??now-16),1,34)
      d.time=now
      const speed=clamp((y-clip.bottom+28)/28,0,1)-clamp((clip.top+28-y)/28,0,1)
      if(speed) {
        const old=scroller.scrollTop
        scroller.scrollTop+=Math.sign(speed)*Math.max(1,dt*.72*speed*speed)
        if(scroller.scrollTop!==old) this.schedule()
      }
    }
    if(d.mode==='selecting') return this.select(x,y)
    const box=v.dom.getBoundingClientRect()
    const left=clamp(x-box.left+12,5,box.width-d.width-5)
    const target=d.moved && this.target(x,y)
    const above=Math.min(y-14,target ? target.rect.top-5 : y)-d.height
    const below=Math.max(y+15,target ? target.rect.bottom+5 : y)
    const top=clamp((above<box.top+4 ? below : above)-box.top,4,box.height-d.height-4)
    d.card.style.transform='translate3d('+Math.round(left)+'px,'+Math.round(top)+'px,0)'
    d.caret.hidden=!target
    if(target) {
      const r=target.rect
      d.caret.style.transform='translate3d('+Math.round(r.left-box.left-1)+'px,'+Math.round(r.top-box.top)+'px,0)'
      d.caret.style.height=Math.round(r.bottom-r.top)+'px'
    }
  }

  select(x,y) {
    const v=this.view, anchor=this.drag.hit.pos
    const head=v.posAtCoords({x,y},false)
    const current=v.state.selection.main
    if(current.anchor!==anchor || current.head!==head)
      v.dispatch({selection:{anchor,head},userEvent:'select.pointer'})
  }

  release(e) {
    const d=this.drag, v=this.view
    if(e.button!==0) return this.cancel()
    e.preventDefault()
    let spec
    if(d.mode==='moving' && d.moved) {
      const target=this.target(e.clientX,e.clientY)
      if(target) spec=moveSelection(v.state,target.pos)
    } else if(d.mode==='selecting') {
      this.select(e.clientX,e.clientY)
    } else if(d.mode==='pending') {
      spec={selection:EditorSelection.create([EditorSelection.cursor(d.hit.pos,d.hit.assoc)]),userEvent:'select.pointer'}
    }
    this.cancel(!!spec && d.mode==='moving')
    if(spec) v.dispatch(spec)
  }

  clearFeedback() {
    clearTimeout(this.fade)
    this.layer?.remove()
    this.layer=null
    this.view.dom.classList.remove('cm-move-landed')
  }

  cancel(landed=false) {
    const d=this.drag
    if(!d) return
    this.drag=null
    clearTimeout(d.timer)
    cancelAnimationFrame(d.frame)
    d.listeners.abort()
    this.view.dom.classList.remove('cm-moving-text')
    if(landed && !matchMedia('(prefers-reduced-motion: reduce)').matches) {
      this.layer.classList.remove('lifted')
      this.view.dom.classList.add('cm-move-landed')
      this.fade=setTimeout(()=>this.clearFeedback(),135)
    } else this.clearFeedback()
  }

  update(u) {
    if(this.drag && (u.docChanged || (u.selectionSet && this.drag.mode!=='selecting'))) this.cancel()
  }
  destroy() { this.cancel(); this.clearFeedback() }
}

// Explicitly handle only a press inside an existing selection. CodeMirror
// owns normal mouse selection, multiple clicks and modified clicks.
export const selectionMove=ViewPlugin.fromClass(SelectionMove,{
  eventHandlers:{mousedown(e){return this.press(e)}}
})
