import {EditorView,minimalSetup} from 'codemirror'
import {EditorState,EditorSelection,Compartment} from '@codemirror/state'
import {keymap,lineNumbers,highlightActiveLineGutter,highlightActiveLine,dropCursor,placeholder} from '@codemirror/view'
import {indentWithTab,undo,redo} from '@codemirror/commands'
import {syntaxHighlighting,bracketMatching,syntaxTree} from '@codemirror/language'
import {search,openSearchPanel,closeSearchPanel,findNext,findPrevious,searchKeymap} from '@codemirror/search'
import {ink,texLanguage,sourceMarkdown,fileLanguage} from './syntax.js'
import {autocompletion} from '@codemirror/autocomplete'
import {sourcePanel,previewFinder} from './find.js'
import {renderArticle,revealDetails} from './markdown.js'
import {scrollMap} from './scroll.js'
import {texCompletionSource,definition} from './texComplete.js'
import {
  commitActiveTableDraft,
  editObject,
  performTableAction,
  revealDisclosuresAt,
  writingExtensions
} from './writing.js'
import {inspector} from './writingInspector.js'
import {tableComposing} from './writingTable.js'
import {disclosureStateField, restoreDisclosureEffect} from './writingFold.js'
import {toggleInlineMark,buildTableMarkdown,imagePathRanges} from './writingRanges.js'
import {createOutlineTracker} from './writingOutline.js'
import 'katex/dist/katex.min.css'

const send=(type,args={})=>window.webkit.messageHandlers.clio.postMessage({type,...args})
const el=id=>document.getElementById(id)
const preview=el('preview'), selectionLayer=el('selectionLayer'), article=preview.querySelector('article'), main=document.querySelector('main')
const finder=previewFinder(preview,article)
let session=0, revision=0, fileExtension='', writingMode=false
const writingCompartment=new Compartment()
const outlineTracker=createOutlineTracker(send)
// Local object inputs are unsaved edits even before blur. Mirror their exact
// result for native Save/Close, while committing one step to the CM history.
let hasDraft = false
function sendDraft(owner,changes,composing = false) {
  if (owner !== view) return
  const pending = changes.length > 0 || !!composing
  if (!hasDraft && !pending) return
  hasDraft = pending
  const value = view.state.changes(changes).apply(view.state.doc)
  send('change',{session,revision:++revision,text:value.toString(),composing:!!composing,line:cursorLine()})
}
function commitWritingDraft(keepCellFocus=false, onChange) {
  const editor = inspector(view)
  if (editor?.composing) return false
  const changes = editor?.commit()
  if (changes) onChange?.(changes)
  return commitActiveTableDraft(view, keepCellFocus, onChange)
}
// Native menus, drops and outline clicks target positions in the displayed
// document. Committing a draft above the target may move those positions.
function commitAndMap(from,to=from) {
  if (!view) return null
  const length=view.state.doc.length
  from=Math.min(length,Math.max(0,from))
  to=Math.min(length,Math.max(from,to ?? from))
  const ok=commitWritingDraft(false, changes=>{
    const start=changes.mapPos(from,1)
    to=from===to ? start : Math.max(start,changes.mapPos(to,-1))
    from=start
  })
  return ok ? {from,to} : null
}
const writingCallbacks={
  onDraft:sendDraft,
  onLinkOpen:href=>{
    if(!href) return
    if(href.startsWith('#')) {
      if(dirtyPreview) paint()
      try {
        const target=el('clio-'+decodeURIComponent(href.slice(1)).toLowerCase())
        if(target?.dataset.line) {
          const n=+target.dataset.line
          jumpToHeading(line(n).from,n)
        }
      } catch {}
    } else send('link',{href})
  },
  onContextMenu:info=>send('writingContext',info),
  onTableContext:info=>send('writingTableContext',info),
  onImageContext:info=>send('writingImageContext',info),
  onImageRelocate:info=>send('writingImageRelocate',info),
  onPasteImage:(from,to)=>send('pasteImage',{from,to})
}
let view, kind, linked=true, active='source', paintQueued=false, frame, previous, dirtyPreview=false
let anchors=[], sourceAnchors=[]
let suppress={source:null,preview:null}, syncTimer, queued, curve, tex
let texIdx={labels:[],cites:[]}, diskRestoreTicket=0

const cursorLine=()=>view.state.doc.lineAt(view.state.selection.main.head).number
const line=n=>view.state.doc.line(Math.max(1,Math.min(view.state.doc.lines,n)))
function focusPane(name) {
  if(active===name) return
  active=name
  send('focus',{preview:name==='preview'})
}
function clearSuppress() { suppress.source=null; suppress.preview=null }
function silence(name,ms=180,top=null) {
  suppress[name]={
    top,
    height:name==='source' && view ? view.scrollDOM.scrollHeight : 0,
    until:performance.now()+ms
  }
}
function isEcho(name) {
  const s=suppress[name]
  if(!s || performance.now()>=s.until) return false
  // A real scroll can arrive before the other pane has finished laying out.
  // Ignore only our exact destination, including WebKit's pixel rounding.
  if(s.top==null) return true
  const current=name==='source'?view.scrollDOM.scrollTop:preview.scrollTop
  return Math.abs(current-s.top)<1.5
}
function userGesture(name) {
  cancelRestore()
  diskRestoreTicket++
  suppress[name]=null
  if(queued && queued.name!==name) resetSync()
}
function focusSource() {
  if(main.dataset.mode==='2') return
  focusPane('source')
  if(!el('editor').contains(document.activeElement) || !document.activeElement.matches('input,textarea,.cm-md-cell-text')) view.focus()
}
function focusPreview() {
  if(main.dataset.mode==='0') return
  focusPane('preview')
  if(!finder.bar.contains(document.activeElement)) preview.focus({preventScroll:true})
}

// Explicit jump from the cursor to the closest preceding Markdown block.
function anchorIndex(predicate,list=anchors) {
  let a=0,b=list.length
  while(a<b) {
    const i=(a+b)>>1
    if(predicate(list[i])) a=i+1
    else b=i
  }
  return a
}
function locateLine(n) {
  if(dirtyPreview) paint()
  const index=anchorIndex(a=>a.line<=n,sourceAnchors)
  locate(sourceAnchors[Math.max(0,index-1)]?.node)
}
// Hidden rows have zero client rects. They are valid jump destinations, but
// must not participate in scrolling, screenshot anchors or hit testing.
function inClosedDetails(el) {
  if(!el) return false
  const summary=el.closest('summary')
  if(summary) return !!summary.parentElement?.parentElement?.closest('details:not([open])')
  return !!el.closest('details:not([open])')
}
// Move a folded endpoint to the nearest selected text that is still
// readable. Keep the original direction and never extend the selection.
function trimFoldedSelection(details) {
  const sel=getSelection(), range=previewRange()
  if(!range || !range.intersectsNode(details)) return
  const hidden=node=>inClosedDetails(node.nodeType===1 ? node : node.parentElement)
  const start=range.startContainer, end=range.endContainer
  const trimStart=hidden(start), trimEnd=hidden(end)
  if(!trimStart && !trimEnd) return
  const walker=document.createTreeWalker(article,NodeFilter.SHOW_TEXT)
  function nextVisible(from,forward) {
    // Step over the newly hidden body in one go. In reverse the summary
    // itself may still be part of the selection.
    if(details.contains(from)) {
      if(forward) {
        from=details
        while(from.lastChild) from=from.lastChild
      } else from=details.firstElementChild?.nextSibling||from
    }
    walker.currentNode=from
    let t
    while((t=forward ? walker.nextNode() : walker.previousNode())) {
      if(!range.intersectsNode(t)) break
      if(!hidden(t) && t.data.trim() && !t.parentElement.closest('.katex-mathml'))return t
    }
  }
  const first=trimStart ? nextVisible(start,true) : start
  const last=trimEnd ? nextVisible(end,false) : end
  if(!first || !last) { sel.removeAllRanges(); return }
  const a=trimStart ? 0 : range.startOffset, b=trimEnd ? last.length : range.endOffset
  if(sel.anchorNode===start && sel.anchorOffset===range.startOffset)
    sel.setBaseAndExtent(first,a,last,b)
  else sel.setBaseAndExtent(last,b,first,a)
}
function refreshAnchors() {
  curve=null
  anchors=article.querySelector('details:not([open])')
    ? sourceAnchors.filter(a=>!a.node.parentElement.closest('details:not([open])'))
    : sourceAnchors
}
article.addEventListener('toggle',e=>{
  refreshAnchors()
  if(e.target.matches('details:not([open])')) trimFoldedSelection(e.target)
  hideTools()
  scheduleSelectionPaint()
},true)

// The PDF should contain the complete notes, regardless of reading state.
let printClosed
window.addEventListener('beforeprint',()=>{
  if(kind!=='md' || printClosed) return
  printClosed=article.querySelectorAll('details:not([open])')
  for(const node of printClosed) node.open=true
})
window.addEventListener('afterprint',()=>{
  if(!printClosed) return
  for(const node of printClosed) node.open=false
  printClosed=null
})
// Source and preview share one continuous coordinate system. Cache expensive
// layout reads until wrapping, content or viewport dimensions change.
function mapping(src,srcMax,outMax) {
  const pdf=kind==='tex'
  const key=[srcMax,src.clientWidth,src.clientHeight,outMax,
    pdf?tex.ratio:preview.clientHeight,pdf?0:preview.clientWidth]
  if(curve && key.every((v,i)=>v===curve.key[i])) return curve
  const list=pdf?tex.points:anchors
  const pad=view.documentPadding.top-src.clientHeight*0.24
  const offset=pdf?0:preview.scrollTop-preview.getBoundingClientRect().top-preview.clientHeight*0.24
  const points=[]
  const stride=Math.max(1,Math.ceil(list.length/1024))
  const doc=view.state.doc
  let start=0,end=1
  if(pdf) {
    start=Math.min(1,tex.range[0]/(1-tex.ratio))
    end=Math.max(0,(tex.range[1]-tex.ratio)/(1-tex.ratio))
    if(end<=start) {
      // A short included file can fit entirely within a single viewport.
      const center=Math.min(1,Math.max(0,((tex.range[0]+tex.range[1])-tex.ratio)/(2*(1-tex.ratio))))
      start=end=center
    }
  }
  if(end===start) return curve={key,map:scrollMap([]),start,end}
  for(let i=0;i<list.length;i+=stride) {
    const a=list[i]
    if(pdf && a[0]>doc.lines) break
    const sourceY=view.lineBlockAt(line(pdf?a[0]:a.line).from).top+pad
    const dest=pdf ? (a[1]-tex.ratio*0.24)/(1-tex.ratio)
                   : (a.node.getBoundingClientRect().top+offset)/outMax
    points.push([sourceY/srcMax,(dest-start)/(end-start)])
  }
  return curve={key,map:scrollMap(points),start,end}
}
function sync(from,force=false) {
  if(!view || restoring || !linked || (!force && isEcho(from))) return
  const pdf=kind==='tex'
  if(pdf ? (!tex || tex.ratio>=1) : (kind!=='md' || main.dataset.mode!=='1')) return
  const src=view.scrollDOM
  const srcMax=src.scrollHeight-src.clientHeight
  const outMax=pdf?1:preview.scrollHeight-preview.clientHeight
  if(srcMax<1 || outMax<=0 || !src.clientHeight) return
  const {map,start,end}=mapping(src,srcMax,outMax)
  if(from==='source' && pdf) {
    const progress=start+map(src.scrollTop/srcMax)*(end-start)
    send('scroll',{generation:tex.generation,progress,revision:tex.revision})
    return
  }
  const target=from==='source'?preview:src
  if(end===start) return
  const output=pdf?tex.progress:preview.scrollTop/outMax
  const next=from==='source'?map(src.scrollTop/srcMax)*outMax
    :map((output-start)/(end-start),true)*srcMax
  if(Math.abs(target.scrollTop-next)<0.5) return
  target.scrollTop=next
  silence(from==='source'?'preview':'source',240,target.scrollTop)
}
function resetSync() {
  cancelAnimationFrame(frame)
  clearTimeout(syncTimer)
  frame=undefined
  queued=null
}
function requestSync(name,force=false) {
  if(!linked || (!force && isEcho(name))) return
  queued={name,force}
  if(frame!=null) return
  const perform=()=>{
    const work=queued
    resetSync()
    if(work) sync(work.name,work.force)
  }
  frame=requestAnimationFrame(perform)
  syncTimer=setTimeout(perform,34)
}
function texMap(generation,points,range,ratio,revision,align) {
  resetSync()
  curve=null
  tex={generation,points,range,ratio,revision,progress:0}
  if(align) requestSync('source',true)
}
function texViewport(generation,ratio,revision,progress) {
  if(!tex || generation!==tex.generation) return
  tex.ratio=ratio
  tex.revision=revision
  if(progress==null || !linked) return
  tex.progress=progress
  requestSync('pdf')
}
function bindScroller(node,name) {
  // WebKit can clamp the offset while CodeMirror replaces its viewport
  // during a large jump. Keep the incoming event's real offset through
  // that synchronous reflow. A genuine scroll to the top starts at zero.
  let incoming=0, height=0
  if(name==='source') node.addEventListener('scroll',()=>{
    incoming=node.scrollTop
    height=node.scrollHeight
  },{capture:true,passive:true})
  node.onscroll=()=>{
    viewChanged()
    if(restoring)return
    if(name==='source' && incoming>1 && node.clientHeight) {
      // A partially visible virtual spacer can clamp to a non-zero value
      // too. Preserve normal line-height adjustments and real user input.
      const drift=Math.abs(node.scrollTop-incoming)
      if(!node.scrollTop || drift>Math.abs(node.scrollHeight-height)+4)
        node.scrollTop=Math.min(incoming,node.scrollHeight-node.clientHeight)
    }
    // WebKit already batches DOM scroll events at the rendering step. A
    // second animation frame here can drop an intermediate source position.
    if(kind==='md') {
      if(name==='source' && main.dataset.mode!=='2') {
        const block=view.lineBlockAtHeight(node.scrollTop+36)
        outlineTracker.updateActive(session,view.state.doc.lineAt(block.from).number)
      } else if(name==='preview' && main.dataset.mode==='2') {
        outlineTracker.updateActive(session,lineAtPreview(preview.getBoundingClientRect().top+36))
      }
    }
    if(!linked || isEcho(name)) return
    resetSync()
    sync(name)
  }
  for(const event of ['wheel','pointerdown','keydown'])
    node.addEventListener(event,()=>userGesture(name),{passive:true})
  node.addEventListener('pointerdown',()=>focusPane(name))
}
// Yield to WebKit at the end of the editor transaction. A single message
// drains the latest edit, including after background timers get throttled.
const painter=new MessageChannel()
painter.port1.onmessage=()=>{
  paintQueued=false
  if(view && !view.composing && main.dataset.mode!=='0') paint()
}
function paint() {
  if(kind!=='md' || !dirtyPreview)return
  const y=preview.scrollTop
  previous=renderArticle(article,view.state.doc.toString(),previous)
  dirtyPreview=false
  sourceAnchors=[]
  for(const node of article.querySelectorAll('[data-line]')) {
    const n=Number(node.dataset.line)
    if(n>0 && n>(sourceAnchors.at(-1)?.line||0)) sourceAnchors.push({line:n,node})
  }
  refreshAnchors()
  preview.scrollTop=y
  finder.update()
  paintSelection()
  if(active==='source' && main.dataset.mode==='1') requestSync('source',true)
}
function notify(v,changes) {
  curve=null
  const n=v.state.doc.lineAt(v.state.selection.main.head).number
  const info={composing:v.composing,line:n,session,revision:++revision}
  if(!hasDraft && changes && changes.length>64000) {
    const edits=[]
    changes.iterChanges((from,to,_x,_y,insert)=>edits.push([from,to,insert.toString()]))
    if(edits.length<96) Object.assign(info,{edits,base:changes.length,size:changes.newLength})
  }
  hasDraft=false
  if(!info.edits) info.text=v.state.doc.toString()
  send('change',info)
  if(kind==='md') {
    dirtyPreview=true
    outlineTracker.schedule(v,session)
    if(!v.composing && main.dataset.mode!=='0' && !paintQueued) {
      paintQueued=true
      painter.port2.postMessage(0)
    }
  }
}
function create(text,k,mode,token=0,extension='',writing=false) {
  fileExtension=extension
  cancelRestore()
  session=token
  hasDraft=false
  revision=0
  resetSync()
  writingEdgeObserver.disconnect()
  view?.destroy()
  savedDisclosures=null
  kind=k
  writingMode=k==='md' && !!writing && mode===0
  finder.close()
  clearSelectionLayer()
  active=mode===2?'preview':'source'
  curve=null
  tex=null
  clearSuppress()
  main.dataset.mode=mode
  main.dataset.writing=writingMode?'true':'false'
  main.dataset.kind=k
  const ext=[
    minimalSetup, EditorView.lineWrapping, dropCursor(), bracketMatching(),
    search({top:true,literal:true,createPanel:v=>sourcePanel(v,vw=>revealDisclosuresAt(vw,vw.state.selection.main.from))}),keymap.of([...searchKeymap,indentWithTab]),
    EditorView.contentAttributes.of({'aria-label':'文档编辑区',spellcheck:'false',autocorrect:'off',autocapitalize:'off'}),
    EditorView.updateListener.of(u=>{
      if(u.selectionSet||u.docChanged)viewChanged()
      if(u.docChanged) notify(u.view,u.changes)
      else if(kind==='md' && syntaxTree(u.startState)!==syntaxTree(u.state)) outlineTracker.schedule(u.view,session)
      else if(u.geometryChanged) {
        curve=null
        const s=suppress.source
        if(s && performance.now()<s.until && s.top!=null) {
          const top=u.view.scrollDOM.scrollTop, h=u.view.scrollDOM.scrollHeight
          if(Math.abs(top-s.top)<=Math.max(Math.abs(h-s.height)+4,160)) {
            s.top=top
            s.height=h
          }
        }
      }
    }),
    syntaxHighlighting(ink),
    EditorState.phrases.of({Find:'查找',Replace:'替换','next':'下一个','previous':'上一个'})
  ]
  if(k==='md') ext.push(highlightActiveLine(),sourceMarkdown(),placeholder('开始写作…'),
    writingCompartment.of(writingMode?writingExtensions(writingCallbacks):[]))
  else ext.push(lineNumbers(),highlightActiveLineGutter(),highlightActiveLine())
  if(k==='txt' && fileLanguage(extension))ext.push(fileLanguage(extension))
  if(k==='tex') {
    ext.push(
      texLanguage,
      autocompletion({override:[texCompletionSource(()=>texIdx)],icons:false,maxRenderedOptions:40}),
      placeholder('输入TeX源码…')
    )
  }
  view=new EditorView({doc:text,extensions:ext,parent:el('editor')})
  bindScroller(view.scrollDOM,'source')
  if(k==='md') {
    writingEdgeObserver.observe(view.contentDOM)
    writingEdgeObserver.observe(view.scrollDOM)
    writingEdgeObserver.observe(el('editor'))
  }
  const mounted=view
  // In a newly attached or background tab WebKit can defer the first
  // animation frame. Resolve the initial font metrics before a jump.
  setTimeout(()=>{if(view===mounted && mounted.scrollDOM.clientWidth)mounted.coordsAtPos(0)},38)
  view.contentDOM.addEventListener('compositionend',()=>{
    const current=view
    if(current && !current.composing) notify(current)
    setTimeout(()=>{if(view===current && !current.composing) notify(current)},0)
  })
  if(k==='tex'||k==='md') {
    const locateSource=e=>{
      if(writingMode || e.button!==0 || view.composing || (e.type==='dblclick' ? e.metaKey : !e.metaKey)) return
      // Use the line under the pointer even if a recent pane resize hasn't
      // reached CodeMirror's height map yet. Coordinates refine the column.
      const row=e.target.closest?.('.cm-line')
      if(!row || !view.contentDOM.contains(row)) return
      const l=view.state.doc.lineAt(view.posAtDOM(row,0))
      if(e.type==='dblclick') {
        if(!l.text.trim()) return
        const range=document.createRange()
        range.selectNodeContents(row)
        const onText=Array.from(range.getClientRects()).some(box=>
          box.width>0 && e.clientX>=box.left-3 && e.clientX<=box.right+3 &&
          e.clientY>=box.top-4 && e.clientY<=box.bottom+4)
        if(!onText) return
      }
      const hit=view.posAtCoords({x:e.clientX,y:e.clientY})
      const pos=hit!=null && hit>=l.from && hit<=l.to ? hit : l.from
      resetSync()
      if(k==='tex' && e.metaKey) {
        const target=definition(l.text,pos-l.from,texIdx)
        if(target) {send('definition',{file:target.file,line:target.line||1});return}
      }
      send('jump',{line:l.number,column:pos-l.from+1})
    }
    view.contentDOM.addEventListener('click',locateSource)
    view.contentDOM.addEventListener('dblclick',locateSource)
  }
  dirtyPreview=k==='md'
  outlineTracker.reset()
  if(k==='md') outlineTracker.flush(view,session,true)
  if(mode!==0) paint()
}
function jump(n,select=true) {
  cancelRestore()
  if(!view) return
  resetSync()
  const l=line(n)
  silence('source',320)
  const effect=EditorView.scrollIntoView(l.from,{y:select?'center':'start',yMargin:select?8:Math.round(view.scrollDOM.clientHeight*.16)})
  view.dispatch({...(select?{selection:EditorSelection.range(l.from,l.to)}:{}),effects:effect})
  if(select) view.focus()
  view.coordsAtPos(l.from)
}
function locate(p) {
  cancelRestore()
  if(!p) return
  resetSync()
  silence('preview',360)
  if(p.matches('details')) p=p.firstElementChild
  revealDetails(p)
  p.scrollIntoView({block:'center',inline:'nearest'})
  if(!matchMedia('(prefers-reduced-motion: reduce)').matches)
    p.animate([{backgroundColor:'var(--selected)'},{backgroundColor:'transparent'}],{duration:720})
}
let anchorRestoreToken=0
// Align the visible content rather than the inter-block space measured by CM.
function writingRowTop(row) {
  return row.getBoundingClientRect().top + (parseFloat(getComputedStyle(row).paddingTop) || 0)
}
function captureSwitchAnchor(fromMode,fromWriting) {
  if(!view) return null
  const scroller=view.scrollDOM
  const inPreview=fromMode===2 || (fromMode===1 && active==='preview')
  const host=inPreview?preview:scroller
  if(host.scrollTop<=1) return {line:1,pos:0,offsetY:0,fromTop:true}
  const top=host.getBoundingClientRect().top
  if(inPreview) {
    // anchorIndex expects a TRUE prefix. Testing bottom >= target selected
    // the very first or the very last chapter of long documents.
    const i=anchorIndex(a=>a.node.getBoundingClientRect().top<=top+32,anchors)
    let a=anchors[Math.max(0,i-1)]
    if(a && a.node.getBoundingClientRect().bottom<top && i<anchors.length) a=anchors[i]
    if(!a) return null
    return {line:a.line,pos:line(a.line).from,offsetY:a.node.getBoundingClientRect().top-top}
  }
  // Use the actual visible paragraph, even when the caret has been left on
  // another page. A signed offset retains progress in long wrapped paragraphs.
  if(fromWriting) {
    for(const child of view.contentDOM.children) {
      if(child.matches('.cm-gap,.cm-md-blank,.cm-md-setext-mark,.cm-md-details-close')) continue
      const rect=child.getBoundingClientRect()
      if(!rect.height || rect.bottom<=top+24) continue
      const pos=view.posAtDOM(child,0)
      return {line:view.state.doc.lineAt(pos).number,pos,offsetY:writingRowTop(child)-top}
    }
  }
  const block=view.lineBlockAtHeight(scroller.scrollTop+32-view.documentPadding.top)
  const head=view.state.selection.main.head
  const coords=view.coordsAtPos(head)
  const pos=coords && coords.top>=top && coords.bottom<=top+host.clientHeight ? head : block.from
  return {line:view.state.doc.lineAt(pos).number,pos,
    offsetY:view.lineBlockAt(pos).top+view.documentPadding.top-scroller.scrollTop}
}
function restoreSwitchAnchor(anchor,toMode) {
  if(!anchor || !view) return
  const token=++anchorRestoreToken, current=view
  if(toMode===2) {
    const node=anchors[Math.max(0,anchorIndex(a=>a.line<=anchor.line,anchors)-1)]?.node
    if(!node) return
    // WebKit truncates fractional scroll offsets. Round the displacement
    // symmetrically in both directions to prevent drift across round trips.
    const delta=node.getBoundingClientRect().top-preview.getBoundingClientRect().top-anchor.offsetY
    preview.scrollTop=anchor.fromTop ? 0 : preview.scrollTop+Math.round(delta)
    silence('preview',200,preview.scrollTop)
    return
  }
  const host=current.scrollDOM
  if(anchor.fromTop) {
    host.scrollTop=0
    silence('source',200,0)
    return
  }
  const pos=Math.min(current.state.doc.length,Math.max(0,anchor.pos))
  // First ask CM to materialize the right viewport. Do not set the selection
  // or derive a pixel offset from the old (hidden) editor's height map.
  current.dispatch({effects:EditorView.scrollIntoView(pos,{y:'start',yMargin:Math.max(0,anchor.offsetY)})})
  // Finish CM's pending scroll first. Writing scrollTop from requestMeasure
  // would otherwise race the final scrollTarget applied *after* its writes.
  const align=()=>{
    if(view!==current || token!==anchorRestoreToken || !host.clientHeight) return
    current.coordsAtPos(pos)
    if(pos<current.viewport.from || pos>current.viewport.to) return
    const dom=current.domAtPos(pos)
    let row=dom.node
    if(row===current.contentDOM) row=row.childNodes[dom.offset]
    while(row && row.parentNode!==current.contentDOM) row=row.parentNode
    if(!row?.getBoundingClientRect || row.classList.contains('cm-gap')) return
    const rowTop=writingMode ? writingRowTop(row) : row.getBoundingClientRect().top
    const delta=rowTop-host.getBoundingClientRect().top-anchor.offsetY
    if(Math.abs(delta)>=.5) host.scrollTop-=Math.round(-delta)
    silence('source',200,host.scrollTop)
  }
  align()
  requestAnimationFrame(align)
}
let savedDisclosures=null
function foldChoices() {
  if(writingMode) {
    const field=view.state.field(disclosureStateField)
    return new Map(field.disclosures.map(d=>[view.state.doc.lineAt(d.openFrom).number,field.openSet.has(d.openFrom)]))
  }
  if(main.dataset.mode==='0') return savedDisclosures?.doc===view.state.doc ? savedDisclosures.choices : null
  return new Map([...article.querySelectorAll('details[data-line]')].map(el=>[+el.dataset.line,el.open]))
}
function setPresentation(n,writing) {
  if(view && !commitWritingDraft()) {
    document.activeElement?.blur()
    if(!commitWritingDraft()) return
  }
  cancelRestore()
  sendView()
  const old=Number(main.dataset.mode)
  const oldWriting=writingMode
  const nextWriting=kind==='md' && !!writing && n===0
  const anchor=captureSwitchAnchor(old,oldWriting)
  const folds=kind==='md' && (oldWriting!==nextWriting || old===0 || n===0) ? foldChoices() : null
  savedDisclosures=!nextWriting && n===0 && folds?.size ? {doc:view.state.doc, choices:folds} : null
  if(n===0) finder.close()
  if(n===2) closeSearchPanel(view)
  main.dataset.mode=n
  main.dataset.writing=nextWriting?'true':'false'
  if(nextWriting!==writingMode) {
    writingMode=nextWriting
    if(view && kind==='md') {
      view.dispatch({effects:writingCompartment.reconfigure(writingMode?writingExtensions(writingCallbacks):[])})
      if(writingMode && folds?.size) view.dispatch({effects:restoreDisclosureEffect.of(folds)})
    }
  }
  if(n===2) active='preview'
  if(n===0) {
    active='source'
    clearSelectionLayer()
  } else {
    if(dirtyPreview && !view.composing) paint()
    if(folds?.size) {
      for(const el of article.querySelectorAll('details[data-line]'))
        if(folds.has(+el.dataset.line)) el.open=folds.get(+el.dataset.line)
      refreshAnchors()
    }
    scheduleSelectionPaint()
  }
  view.requestMeasure()
  if(anchor) restoreSwitchAnchor(anchor,n)
  else if(!linked||n!==1) {
    if(old===0&&n!==0)preview.scrollTop=lastPreview
    if(old===2&&n!==2)view.scrollDOM.scrollTop=writingMode?lastWriting:lastSource
  }
  if(n===1) requestSync(active,true)
}
function toggleMode(n) {
  setPresentation(n,false)
}
function format(name) {
  if(!view || !commitWritingDraft()) return
  if(writingMode && ['insertLink','inlineMath','displayMath'].includes(name)) {
    editObject(view,name)
    return
  }
  if(name==='bold') {
    view.dispatch({...toggleInlineMark(view.state,'**','__'),scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='italic') {
    view.dispatch({...toggleInlineMark(view.state,'*','_'),scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='strike') {
    view.dispatch({...toggleInlineMark(view.state,'~~'),scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='inlineCode') {
    view.dispatch({...toggleInlineMark(view.state,'`'),scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='insertLink') {
    const {from,to}=view.state.selection.main
    const before=view.state.sliceDoc(from,to)
    {
      const str=before||'链接文字'
      const selection=before ? EditorSelection.range(from+str.length+3,from+str.length+11) : EditorSelection.range(from+1,from+1+str.length)
      view.dispatch({changes:{from,to,insert:`[${str}](https://)`},selection,scrollIntoView:true,userEvent:'input'})
    }
    view.focus(); return
  }
  if(name==='inlineMath') {
    const {from,to}=view.state.selection.main
    const sel=view.state.sliceDoc(from,to)
    view.dispatch({changes:{from,to,insert:`$${sel}$`},selection:{anchor:from+1,head:from+1+sel.length},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='displayMath') {
    const {from,to}=view.state.selection.main
    const sel=view.state.sliceDoc(from,to)
    const l=view.state.doc.lineAt(from)
    const lead=l.text.trim() && from>l.from ? '\n\n' : (from===0 ? '' : '\n')
    const insert=`${lead}$$\n${sel||' '}\n$$\n`
    const caret=from+lead.length+3
    view.dispatch({changes:{from,to,insert},selection:{anchor:caret,head:caret+(sel?sel.length:1)},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='taskList') {
    const l=view.state.doc.lineAt(view.state.selection.main.from)
    view.dispatch({changes:{from:l.from,to:l.from,insert:'- [ ] '},selection:{anchor:l.from+6},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='codeBlock') {
    const {from,to}=view.state.selection.main
    const sel=view.state.sliceDoc(from,to)
    const lead=from===0 ? '' : '\n\n'
    const insert=`${lead}\`\`\`\n${sel}\n\`\`\`\n`
    const caret=from+lead.length+4
    view.dispatch({changes:{from,to,insert},selection:{anchor:caret,head:caret+sel.length},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='quote') {
    const l=view.state.doc.lineAt(view.state.selection.main.from)
    view.dispatch({changes:{from:l.from,to:l.from,insert:'> '},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='bulletList') {
    const l=view.state.doc.lineAt(view.state.selection.main.from)
    view.dispatch({changes:{from:l.from,to:l.from,insert:'- '},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(name==='orderedList') {
    const l=view.state.doc.lineAt(view.state.selection.main.from)
    view.dispatch({changes:{from:l.from,to:l.from,insert:'1. '},scrollIntoView:true,userEvent:'input'})
    view.focus(); return
  }
  if(/^heading[1-6]$/.test(name)) {
    const level=Number(name.slice(7))
    const l=view.state.doc.lineAt(view.state.selection.main.from)
    const stripped=l.text.replace(/^ {0,3}#{1,6}[ \t]+/,'')
    const insert='#'.repeat(level)+' '+stripped
    view.dispatch({changes:{from:l.from,to:l.to,insert},scrollIntoView:true,userEvent:'input'})
    view.focus()
  }
}
function insertTable(cols,rows) {
  if(!view || !commitWritingDraft()) return
  const pos=view.state.selection.main.from
  const l=view.state.doc.lineAt(pos)
  const md=buildTableMarkdown(cols,rows)
  const lead=l.text.trim() ? '\n\n' : ''
  const insert=lead+md+'\n\n'
  const firstCell=l.to+lead.length+2
  view.dispatch({changes:{from:l.to,to:l.to,insert},selection:{anchor:firstCell,head:firstCell+2},scrollIntoView:true,userEvent:'input'})
  view.focus()
}
function jumpToHeading(from,lineNum) {
  const targetRange=commitAndMap(from)
  if(!targetRange) return
  cancelRestore()
  if(main.dataset.mode==='2') {
    if(dirtyPreview) paint()
    const target=article.querySelector(`[data-line="${lineNum}"]`)
    if(target) locate(target)
    return
  }
  const pos=targetRange.from
  revealDisclosuresAt(view,pos)
  silence('source',320)
  view.dispatch({
    selection:{anchor:pos},
    effects:EditorView.scrollIntoView(pos,{y:'start',yMargin:28})
  })
  view.focus()
  if(main.dataset.mode==='1' && linked) requestSync('source',true)
}

function setZoom(pane,value) {
  main.style.setProperty(pane==='preview'?'--preview-zoom':'--source-zoom',String(value))
  curve=null
  view?.requestMeasure()
  if(pane==='preview') scheduleSelectionPaint()
  if(linked && main.dataset.mode==='1') requestSync(active,true)
}
function bindPinch(node,pane) {
  node.addEventListener('wheel',e=>{
    if(!e.ctrlKey) return
    e.preventDefault()
    const factor=Math.max(0.75,Math.min(1.35,Math.exp(-e.deltaY*0.01)))
    const target=pane==='source' && writingMode ? 'preview' : pane
    send('zoom',{pane:target,factor})
  },{passive:false})
}
bindPinch(el('editor'),'source')
bindPinch(preview,'preview')
bindScroller(preview,'preview')
el('editor').addEventListener('focusin',()=>focusPane('source'))
el('previewDock').addEventListener('focusin',()=>focusPane('preview'))
preview.addEventListener('load',()=>{curve=null;scheduleSelectionPaint();if(active==='source')requestSync('source')},true)
preview.addEventListener('click',e=>{
  const link=e.target.closest('a')
  if(link) {
    e.preventDefault()
    const href=link.getAttribute('href')||''
    if(href.startsWith('#')) {
      try { locate(el('clio-'+decodeURIComponent(href.slice(1)).toLowerCase())) } catch {}
    } else send('link',{href})
    return
  }
  const node=e.target.closest('[data-line]')
  if(node && e.metaKey) {
    if(node.matches('summary')) e.preventDefault()
    if(main.dataset.mode==='2') send('source',{line:Number(node.dataset.line)})
    else jump(+node.dataset.line)
  }
})
preview.addEventListener('dblclick',e=>{
  if(e.button || e.metaKey || e.target.closest('a,summary'))return
  const formula=formulaSource(e.target)
  if(formula){e.preventDefault();window.getSelection()?.removeAllRanges();send('formula',{text:formula});return}
  const target=e.target.closest('[data-line]')
  if(!target)return
  resetSync()
  send('source',{line:Number(target.dataset.line)})
})
const drag=el('drag')
drag.title='拖动调整分栏，双击平分'
let grabDelta=0
function splitAt(percent) {
  const min=Math.min(45,Math.max(20,285/main.clientWidth*100))
  const fraction=Math.max(min,Math.min(100-min,percent))
  viewChanged()
  main.style.setProperty('--split',fraction+'%')
  drag.setAttribute('aria-valuenow',Math.round(fraction))
}
const endDrag=()=>{
  if(!document.body.classList.contains('resizing')) return
  document.body.classList.remove('resizing')
  requestSync(active,true)
}
drag.onpointerdown=e=>{
  if(e.button!==0)return
  grabDelta=e.clientX-drag.getBoundingClientRect().left-drag.offsetWidth/2
  drag.setPointerCapture(e.pointerId)
  document.body.classList.add('resizing')
  e.preventDefault()
}
drag.onpointermove=e=>{if(drag.hasPointerCapture(e.pointerId))splitAt((e.clientX-grabDelta)/main.clientWidth*100)}
drag.onpointerup=endDrag
drag.onpointercancel=endDrag
drag.onlostpointercapture=endDrag
drag.ondblclick=()=>{splitAt(50);requestSync(active,true)}
drag.onkeydown=e=>{
  if(e.key==='ArrowLeft' || e.key==='ArrowRight') {
    e.preventDefault()
    splitAt(+drag.getAttribute('aria-valuenow')+(e.key==='ArrowLeft'?-4:4))
  }
}

// The saved width is a preference in CSS pixels. CSS clamps it to the pane
// while the user is working in a narrower split. Zero means fit the pane.
const edges=el('readingEdges'), handle=el('readingHandle')
let readingWidth=0, resizingText=null
function availableWidth() {
  return Math.max(0,Math.floor(preview.clientWidth-2*parseFloat(getComputedStyle(preview).paddingLeft)))
}
function setReadingWidth(width) {
  readingWidth=width
  if(width) main.style.setProperty('--reading-width',width+'px')
  else main.style.removeProperty('--reading-width')
  curve=null
  view?.requestMeasure()
}
function resizeText(width) {
  if(width===readingWidth) return
  hideTools()
  resetSync()
  const y=preview.getBoundingClientRect().top+preview.clientHeight*.24
  const node=anchors[Math.max(0,anchorIndex(a=>a.node.getBoundingClientRect().top<=y)-1)]?.node
  const top=node?.getBoundingClientRect().top
  setReadingWidth(width)
  if(node && preview.scrollTop>0) preview.scrollTop+=node.getBoundingClientRect().top-top
  silence('preview',200,preview.scrollTop)
  viewChanged()
  scheduleSelectionPaint()
}
function resizeBy(initial,delta) {
  const available=availableWidth()
  const width=Math.max(160,Math.round(initial+delta))
  resizeText(width>=available-1 ? 0 : width)
}
handle.onpointerdown=e=>{
  if(e.button!==0 || resizingText) return
  e.preventDefault()
  handle.setPointerCapture(e.pointerId)
  resizingText={x:e.clientX,width:article.clientWidth}
  document.body.classList.add('measuring')
}
handle.onpointermove=e=>{
  if(resizingText && handle.hasPointerCapture(e.pointerId))
    resizeBy(resizingText.width,2*(e.clientX-resizingText.x))
}
handle.onlostpointercapture=()=>{
  resizingText=null
  document.body.classList.remove('measuring')
  sendView()
}
handle.ondblclick=()=>{resizeText(0);sendView()}
handle.onkeydown=e=>{
  if(e.key==='ArrowLeft' || e.key==='ArrowRight')
    resizeBy(article.clientWidth,(e.key==='ArrowLeft'?-1:1)*(e.shiftKey?80:16))
  else if(e.key==='Enter' || e.key==='Home') resizeText(0)
  else return
  e.preventDefault()
}
const edgeObserver=new ResizeObserver(()=>{
  const max=availableWidth(), width=edges.clientWidth
  if(!max || !width) return
  handle.setAttribute('aria-valuenow',Math.min(100,Math.round(width/max*100)))
  handle.setAttribute('aria-valuetext',width<max ? width+'像素' : '铺满')
  scheduleSelectionPaint()
})
edgeObserver.observe(edges)
edgeObserver.observe(preview)
const writingEdges=el('writingEdges'), writingHandle=el('writingHandle')
// Match the text edges even with permanent scroll bars or a find panel.
function writingAvailableWidth() {
  const host=view.scrollDOM, style=getComputedStyle(host)
  return Math.floor(host.clientWidth-parseFloat(style.paddingLeft)-parseFloat(style.paddingRight))
}
const writingEdgeObserver=new ResizeObserver(()=>{
  if(!writingMode || !view?.scrollDOM.clientWidth) return
  const text=view.contentDOM.getBoundingClientRect(), host=el('editor').getBoundingClientRect()
  const scroll=view.scrollDOM.getBoundingClientRect(), max=writingAvailableWidth()
  if(!max || !text.width) return
  Object.assign(writingEdges.style,{left:text.left-host.left+'px',width:text.width+'px',
    top:scroll.top-host.top+'px',height:scroll.height+'px'})
  writingHandle.setAttribute('aria-valuenow',Math.min(100,Math.round(text.width/max*100)))
  writingHandle.setAttribute('aria-valuetext',text.width<max-1 ? Math.round(text.width)+'像素' : '铺满')
})
function resizeWriting(width) {
  const w=width>=writingAvailableWidth()-1 ? 0 : Math.max(160,Math.round(width))
  if(w===readingWidth) return
  const anchor=captureSwitchAnchor(0,true)
  setReadingWidth(w)
  if(!anchor?.fromTop) restoreSwitchAnchor(anchor,0)
  viewChanged()
}
let resizingWriting=null
writingHandle.onpointerdown=e=>{
  if(e.button!==0 || resizingWriting || !writingMode) return
  e.preventDefault()
  writingHandle.setPointerCapture(e.pointerId)
  resizingWriting={x:e.clientX,width:view.contentDOM.clientWidth}
  document.body.classList.add('measuring')
}
writingHandle.onpointermove=e=>{
  if(resizingWriting && writingHandle.hasPointerCapture(e.pointerId))
    resizeWriting(resizingWriting.width+2*(e.clientX-resizingWriting.x))
}
writingHandle.onlostpointercapture=()=>{
  resizingWriting=null
  document.body.classList.remove('measuring')
  sendView()
}
writingHandle.ondblclick=()=>{resizeWriting(Infinity);sendView()}
writingHandle.onkeydown=e=>{
  if(e.key==='ArrowLeft' || e.key==='ArrowRight')
    resizeWriting(view.contentDOM.clientWidth+(e.key==='ArrowLeft'?-1:1)*(e.shiftKey?80:16))
  else if(e.key==='Enter' || e.key==='Home') resizeWriting(Infinity)
  else return
  e.preventDefault()
}

function nextMatch(direction) {
  if(!finder.bar.hidden && active==='preview') finder.step(direction)
  else if(main.dataset.mode==='2'||active==='preview') finder.open()
  else (direction>0?findNext:findPrevious)(view)
}
function command(action) {
  if(['undo','redo','find','jump'].includes(action) && !commitWritingDraft()) return
  switch(action) {
  case 'find': finder.close(); openSearchPanel(view);break
  case 'findPreview': closeSearchPanel(view); finder.open();break
  case 'closeFind': finder.close(); closeSearchPanel(view); break
  case 'undo': undo(view);break
  case 'redo': redo(view);break
  case 'jump':
    if(kind==='md') locateLine(cursorLine())
    else if(kind==='tex') send('jump',{line:cursorLine()})
    break
  case 'focus':focusSource();break
  case 'focusPreview':focusPreview();break
  case 'bold':case 'italic':case 'strike':case 'inlineCode':case 'insertLink':
  case 'inlineMath':case 'displayMath':case 'taskList':case 'codeBlock':
  case 'quote':case 'bulletList':case 'orderedList':
  case 'heading1':case 'heading2':case 'heading3':case 'heading4':case 'heading5':case 'heading6':
    if(kind==='md') format(action);break
  }
}
function inputComposing() {
  return view?.composing || inspector(view)?.composing || tableComposing(view)
}
function matchesRevision(expected,version) {
  return !!view && !hasDraft && !inputComposing() && session===expected && revision===version
}
// Keep only positions and split proportions in the native document record.
// No source text, HTML or selections are sent with these updates.
let lastSource=0, lastPreview=0, lastWriting=0, lastCursor=0, stateTimer, restoring=0, restoreSequence=0
function viewChanged() {
  if(!view || restoring || stateTimer!=null)return
  stateTimer=setTimeout(()=>{
    stateTimer=null
    sendView()
  },80)
}
function sendView() {
  if(!view || restoring)return
  const src=view.scrollDOM
  if(src.clientHeight) {
    if(writingMode) lastWriting=src.scrollTop
    else lastSource=src.scrollTop
  }
  if(preview.clientHeight)lastPreview=preview.scrollTop
  lastCursor=view.state.selection.main.head
  send('position',{session,cursor:lastCursor,source:lastSource,preview:lastPreview,writing:lastWriting,readingWidth,
    split:parseFloat(main.style.getPropertyValue('--split'))||50})
}
function resumeView(cursor,sourceY,previewY,percent,width=0,writingY=0) {
  if(!commitWritingDraft()) return
  lastSource=sourceY
  lastPreview=previewY
  lastWriting=writingY
  lastCursor=Math.min(view.state.doc.length,Math.max(0,cursor))
  main.style.setProperty('--split',percent+'%')
  drag.setAttribute('aria-valuenow',Math.round(percent))
  if(kind==='md') setReadingWidth(width)
  const current=view, ticket=++restoreSequence
  restoring=ticket
  clearTimeout(stateTimer)
  stateTimer=null
  resetSync()
  current.dispatch({selection:{anchor:lastCursor}})
  function place() {
    if(current!==view||restoring!==ticket)return
    resetSync()
    if(current.scrollDOM.clientHeight)current.scrollDOM.scrollTop=writingMode?lastWriting:lastSource
    if(preview.clientHeight)preview.scrollTop=lastPreview
  }
  place()
  view.requestMeasure()
  // A font load or CodeMirror viewport replacement can move either scroller.
  // Cancel this work on the first explicit gesture.
  setTimeout(()=>{
    if(current!==view||restoring!==ticket)return
    place()
    restoring=0
    silence('source',180,current.scrollDOM.scrollTop)
    silence('preview',180,preview.scrollTop)
  },90)
}
function cancelRestore() {
  anchorRestoreToken++
  if(!restoring)return
  restoring=0
  resetSync()
}
function mdRect() {
  const r=preview.getBoundingClientRect()
  return {x:r.left,y:r.top,width:preview.clientWidth,height:preview.clientHeight}
}
function previewRange() {
  if(kind!=='md' || main.dataset.mode==='0')return null
  const sel=window.getSelection()
  if(!sel?.rangeCount || sel.isCollapsed || !article.contains(sel.anchorNode) || !article.contains(sel.focusNode))return null
  return sel.getRangeAt(0)
}
// The toolbar, context menu and capture must use the same visible fragments.
// A native Range also includes portions outside horizontally scrolled content.
function visibleSelection(range,point) {
  if(selectionFrame || range!==paintedRange) paintSelection()
  const pr=preview.getBoundingClientRect()
  let x=Infinity,y=Infinity,right=-Infinity,bottom=-Infinity,hit=!point
  for(const node of selectionLayer.children) {
    const r=node.getBoundingClientRect()
    if(r.bottom<=pr.top || r.top>=pr.bottom)continue
    if(point && point.clientX>=r.left-2 && point.clientX<=r.right+2 &&
       point.clientY>=r.top-2 && point.clientY<=r.bottom+2)hit=true
    x=Math.min(x,r.left); y=Math.min(y,Math.max(pr.top,r.top))
    right=Math.max(right,r.right); bottom=Math.max(bottom,Math.min(pr.bottom,r.bottom))
  }
  return hit && right>x && bottom>y ? {x,y,width:right-x,height:bottom-y} : null
}
function selectionInfo(point) {
  const range=previewRange()
  if(!range)return null
  const text=getSelection().toString()
  if(!text)return null
  const area=visibleSelection(range,point)
  if(point && !area)return null
  const sc=range.startContainer
  const startEl=sc.nodeType===1 ? (sc.childNodes[range.startOffset]||sc) : sc.parentElement
  const node=(startEl.nodeType===1 ? startEl : startEl.parentElement)?.closest('[data-line]')
  return {text,line:Number(node?.dataset.line)||lineAtPreview((area?.y??0)+1),...area}
}
function lineAtPreview(y) {
  const i=anchorIndex(a=>a.node.getBoundingClientRect().top<=y+2)
  return anchors[Math.max(0,i-1)]?.line||1
}
let selectionVisible=false, draggingPreview=false
let selectionFrame=0, selectionClipped=false, selectionNested=false, paintedRange=null
function hideSelectionLayer() {
  if(selectionLayer.childNodes.length) selectionLayer.textContent=''
  selectionLayer.style.display='none'
}
function clearSelectionLayer() {
  if(selectionFrame) { cancelAnimationFrame(selectionFrame); selectionFrame=0 }
  hideSelectionLayer()
  paintedRange=null
  selectionClipped=false
  selectionNested=false
}
function scheduleSelectionPaint() {
  if(selectionFrame) return
  if(document.hidden) { paintSelection(); return }
  selectionFrame=requestAnimationFrame(()=>{
    selectionFrame=0
    paintSelection()
  })
}
function paintSelection() {
  if(selectionFrame) { cancelAnimationFrame(selectionFrame); selectionFrame=0 }
  const range=previewRange()
  if(!range) { clearSelectionLayer(); return }
  const pr=preview.getBoundingClientRect()
  if(!pr.width || !pr.height) { clearSelectionLayer(); return }
  paintedRange=range
  const ox=preview.scrollLeft-pr.left, oy=preview.scrollTop-pr.top
  const visTop=pr.top-pr.height, visBot=pr.bottom+pr.height
  selectionClipped=false
  selectionNested=false
  const boxes=[], seenKatex=new Set(), sub=document.createRange()

  const clips=new Map()
  const pushBox=(rect,element,pad)=>{
    if(rect.bottom<visTop || rect.top>visBot) { selectionClipped=true; return }
    if(rect.width<=0.5 || rect.height<=0.5)return
    let l=rect.left,t=rect.top-pad,r=rect.right,b=rect.bottom+pad
    for(let p=element;p && p!==article;p=p.parentElement) {
      if(!p.matches('pre,table,.katex-display')) continue
      selectionNested=true
      if(!clips.has(p))clips.set(p,p.getBoundingClientRect())
      const cr=clips.get(p)
      l=Math.max(l,cr.left); t=Math.max(t,cr.top)
      r=Math.min(r,cr.right); b=Math.min(b,cr.bottom)
      if(r-l<=0.5 || b-t<=0.5) return
    }
    boxes.push({l,t,r,b,cell:element.closest('td,th')})
  }
  const collectLines=element=>{
    for(const rect of sub.getClientRects()) {
      if(rect.top>visBot) { selectionClipped=true; break }
      pushBox(rect,element,Math.min(2.5,Math.max(1,rect.height*0.11)))
    }
  }
  const collectTextNode=node=>{
    if(!node.length || !range.intersectsNode(node)) return
    const s=node===range.startContainer ? range.startOffset : 0
    const e=node===range.endContainer ? range.endOffset : node.length
    if(s>=e) return
    const p=node.parentElement
    if(!p || p.closest('.katex-mathml') || inClosedDetails(p)) return
    const k=p.closest('.katex')
    if(k) {
      if(!seenKatex.has(k)) {
        seenKatex.add(k)
        pushBox((k.querySelector('.katex-html')||k).getBoundingClientRect(),k,1.5)
      }
      return
    }
    sub.setStart(node,s)
    sub.setEnd(node,e)
    collectLines(p)
  }
  const collectContainer=root=>{
    if(root.nodeType===1 && root.matches('details:not([open])')) {
      const summary=root.firstElementChild
      if(summary?.matches('summary')) collectContainer(summary)
      return
    }
    if(root.matches('pre')) {
      const rect=root.getBoundingClientRect()
      if(rect.bottom<visTop || rect.top>visBot) { selectionClipped=true; return }
      const code=root.querySelector('code')||root
      sub.selectNodeContents(code)
      if(code.contains(range.startContainer))sub.setStart(range.startContainer,range.startOffset)
      if(code.contains(range.endContainer))sub.setEnd(range.endContainer,range.endOffset)
      // Highlighted code is a flat sequence of spans interleaved with
      // plain text. Bound the range by the tokens *outside* the viewport
      // to retain whitespace without measuring thousands of offscreen spans.
      const tokens=code.children
      if(tokens.length>256 && rect.height>pr.height) {
        const before=tokens[anchorIndex(t=>t.getBoundingClientRect().bottom<visTop,tokens)-1]
        const after=tokens[anchorIndex(t=>t.getBoundingClientRect().top<=visBot,tokens)]
        if(before && sub.comparePoint(before,0)>=0) {
          selectionClipped=true
          if(!sub.intersectsNode(before)) return
          sub.setStart(before,0)
        }
        if(after && sub.comparePoint(after,0)<=0) {
          selectionClipped=true
          if(!sub.intersectsNode(after)) return
          sub.setEnd(after,0)
        }
      }
      collectLines(code)
      return
    }
    // A code block in a disclosure, list or blockquote needs the same
    // single range as one at the top level, even for a select-all.
    if(root.querySelector('pre')) {
      for(let node=root.firstChild;node;node=node.nextSibling) {
        if(node.nodeType===3) collectTextNode(node)
        else if(node.nodeType===1 && range.intersectsNode(node)) collectContainer(node)
      }
      return
    }
    const walker=document.createTreeWalker(root,NodeFilter.SHOW_TEXT)
    let node
    while((node=walker.nextNode())) collectTextNode(node)
  }

  const ancestor=range.commonAncestorContainer
  if(ancestor===article) {
    const children=article.children
    const start=anchorIndex(c=>c.getBoundingClientRect().bottom<visTop,children)
    const end=anchorIndex(c=>c.getBoundingClientRect().top<=visBot,children)
    selectionClipped=(start>0 && range.intersectsNode(children[start-1])) ||
      (end<children.length && range.intersectsNode(children[end]))
    for(let i=start;i<end;i++) {
      const child=children[i]
      if(range.intersectsNode(child)) collectContainer(child)
    }
  } else if(ancestor.nodeType===3) collectTextNode(ancestor)
  else collectContainer(ancestor.closest('pre')||ancestor)

  boxes.sort((a,b)=>(a.t+a.b)/2-(b.t+b.b)/2)
  const rows=[], lastRow=new Map()
  for(const box of boxes) {
    const target=lastRow.get(box.cell)
    if(target && Math.min(target.b,box.b)-Math.max(target.t,box.t)>0.35*Math.min(target.b-target.t,box.b-box.t)) {
      target.items.push(box)
      target.t=Math.min(target.t,box.t)
      target.b=Math.max(target.b,box.b)
    } else {
      const row={t:box.t,b:box.b,items:[box]}
      lastRow.set(box.cell,row)
      rows.push(row)
    }
  }

  const merged=[]
  for(const row of rows) {
    row.items.sort((a,b)=>a.l-b.l)
    let cur=null
    for(const item of row.items) {
      if(cur && item.l<=cur.r+12) {
        cur.r=Math.max(cur.r,item.r)
        cur.t=Math.min(cur.t,item.t)
        cur.b=Math.max(cur.b,item.b)
      } else {
        cur={l:item.l,t:item.t,r:item.r,b:item.b}
        merged.push(cur)
      }
    }
  }

  merged.sort((a,b)=>a.t-b.t || a.l-b.l)
  for(let i=0;i<merged.length;i++) {
    for(let j=i+1;j<merged.length;j++) {
      const a=merged[i], b=merged[j]
      if(b.t>=a.b) break
      if(b.l<a.r && b.r>a.l) {
        const mid=Math.max(a.t+1,Math.min(b.b-1,(a.b+b.t)/2))
        a.b=mid
        b.t=mid
      }
    }
  }

  // Scrolling a selection entirely out of view leaves the range and scroll
  // tracking alive. Scrolling it back must repaint without a selectionchange.
  if(!merged.length) {
    if(ancestor===article)selectionClipped=true
    hideSelectionLayer()
    return
  }
  let minX=Infinity, minY=Infinity, maxX=-Infinity, maxY=-Infinity
  for(const b of merged) {
    minX=Math.min(minX,b.l+ox); minY=Math.min(minY,b.t+oy)
    maxX=Math.max(maxX,b.r+ox); maxY=Math.max(maxY,b.b+oy)
  }
  minX=Math.floor(minX); minY=Math.floor(minY)
  maxX=Math.ceil(maxX); maxY=Math.ceil(maxY)
  selectionLayer.style.left=minX+'px'
  selectionLayer.style.top=minY+'px'
  selectionLayer.style.width=(maxX-minX)+'px'
  selectionLayer.style.height=(maxY-minY)+'px'
  selectionLayer.style.display='block'
  const frag=document.createDocumentFragment()
  for(const b of merged) {
    const node=document.createElement('i')
    node.style.left=(b.l+ox-minX)+'px'
    node.style.top=(b.t+oy-minY)+'px'
    node.style.width=(b.r-b.l)+'px'
    node.style.height=(b.b-b.t)+'px'
    frag.appendChild(node)
  }
  selectionLayer.replaceChildren(frag)
}
function hideTools() {
  if(selectionVisible)send('previewSelection')
  selectionVisible=false
}
document.addEventListener('selectionchange',()=>{
  hideTools()
  if(draggingPreview) scheduleSelectionPaint()
  else paintSelection()
})
preview.addEventListener('scroll',e=>{
  hideTools()
  if((selectionNested && e.target!==preview) || (selectionClipped && e.target===preview))
    scheduleSelectionPaint()
},{capture:true,passive:true})
article.addEventListener('mousedown',event=>{ if(event.button===0) draggingPreview=true })
window.addEventListener('mouseup',event=>{
  const startedInPreview=draggingPreview
  draggingPreview=false
  if(!startedInPreview && !article.contains(event.target))return
  if(event.button!==0 || event.detail>1)return
  setTimeout(()=>{
    const range=previewRange()
    const selection=range && visibleSelection(range)
    if(!selection)return
    const {x,y,width,height}=selection
    send('previewSelection',{x,y,width,height})
    selectionVisible=true
  },30)
})
function startShot() {
  if(kind!=='md'||main.dataset.mode==='0')return null
  if(dirtyPreview)paint()
  resetSync()
  hideTools()
  focusPreview()
  return mdRect()
}
function prepareShot(y,height) {
  const rect=mdRect()
  if(!rect.width||!rect.height)return null
  // Leave room for a margin above a selected formula or paragraph.
  let i=Math.max(0,anchorIndex(a=>a.node.getBoundingClientRect().top<=y)-1)
  if(anchors[i+1] && anchors[i].node.getBoundingClientRect().bottom<y+Math.min(height/4,12)
    && anchors[i+1].node.getBoundingClientRect().top < y+height)i++
  const anchor=anchors[i]?.line||1
  document.body.classList.add('clio-capture')
  return {...rect,line:anchor,top:preview.scrollTop,revision}
}
function finishShot() {document.body.classList.remove('clio-capture')}
const formulaSource=target=>target.closest('.katex')?.querySelector('annotation[encoding="application/x-tex"]')?.textContent
article.addEventListener('contextmenu',e=>{
  const formula=formulaSource(e.target)
  const table=e.target.closest('table')
  const node=e.target.closest('img,pre,.katex,table')
  const selected=selectionInfo(e)
  if(!node&&!selected)return
  e.preventDefault()
  const r=node?.getBoundingClientRect()
  const rect=selected??{x:r.left,y:r.top,width:r.width,height:r.height}
  const start=Number(table?.dataset.line)
  const end=start+Math.max(1,table?.rows.length||0)
  let raw=start>0?view.state.doc.sliceString(line(start).from,line(end).to):''
  if(raw && table?.closest('blockquote,li')) {
    const lines=raw.split('\n')
    const prefix=lines[0].match(/^(?:\s*(?:> ?|[-*+]\s+|\d+[.)]\s+))+/)?.[0]||''
    if(prefix) {
      const stripRe=new RegExp('^'+prefix.replace(/[.*+?^${}()|[\]\\]/g,'\\$&').replace(/ /g,' ?'))
      raw=lines.map(l=>l.replace(stripRe,'').replace(/^(?:\s*>\s?)+/,'')).join('\n')
    }
  }
  send('context',{...rect,xAt:e.clientX,yAt:e.clientY,formula:formula||'',table:raw||'',text:selected?.text||''})
})
new ResizeObserver(()=>{
  hideTools()
  scheduleSelectionPaint()
  if(kind==='md' && main.dataset.mode!=='0')send('previewBounds',mdRect())
}).observe(preview)

const dropCaret=el('dropCaret')
function dropOffsetAt(x,y) {
  if(!view) return 0
  const pos=view.posAtCoords({x,y},false)
  return pos!=null ? pos : view.state.doc.length
}
function showDropCaret(x,y) {
  if(!view || !dropCaret) return -1
  const pos=dropOffsetAt(x,y)
  const hostRect=el('editor').getBoundingClientRect()
  const coords=view.coordsAtPos(Math.min(pos,view.state.doc.length))
  if(coords && hostRect.width) {
    dropCaret.style.top=Math.round(Math.max(4,Math.min(hostRect.height-4,coords.top-hostRect.top)))+'px'
    dropCaret.style.display='block'
  }
  return pos
}
function finishDropCaret(x,y) {
  const pos=dropOffsetAt(x,y)
  clearDropCaret()
  return pos
}
function clearDropCaret() {
  if(dropCaret) dropCaret.style.display='none'
}
function insertSnippetAt(offset,replaceTo,markdown) {
  if(!view) return
  const hasOffset=offset!=null && offset>=0
  const target=hasOffset ? commitAndMap(offset,replaceTo) : commitWritingDraft() && view.state.selection.main
  if(!target) return
  const {from,to}=target, doc=view.state.doc
  const l=doc.lineAt(from)
  const beforeText=doc.sliceString(l.from,from)
  const afterText=doc.sliceString(to,doc.lineAt(to).to)
  const needLead=beforeText.trim().length>0 ? '\n\n' : (from>0 && doc.sliceString(from-1,from)!=='\n' ? '\n' : '')
  const needTrail=afterText.trim().length>0 ? '\n\n' : (to<doc.length && doc.sliceString(to,to+1)!=='\n' ? '\n' : '')
  const insert=needLead+markdown+needTrail
  const nextPos=from+insert.length
  view.dispatch({changes:{from,to,insert},selection:{anchor:nextPos},scrollIntoView:true,userEvent:'input'})
  view.focus()
}
function replaceRangeText(from,to,text) {
  const target=commitAndMap(from,to)
  if(!target) return
  view.dispatch({changes:{...target,insert:text},selection:{anchor:target.from+text.length},scrollIntoView:true,userEvent:'input'})
  view.focus()
}

window.clio={
  startShot,prepareShot,finishShot,selectionInfo,resumeView,sendView,setPresentation,
  insertTable,jumpToHeading,insertSnippetAt,replaceRangeText,
  showDropCaret,finishDropCaret,clearDropCaret,
  tableAction(tableFrom,action,rowIdx,colIdx,arg) {
    const target=commitAndMap(tableFrom)
    return !!target && performTableAction(view,target.from,action,rowIdx,colIdx,arg)
  },
  revealSource(offset) {
    const target=commitAndMap(offset)
    if(!target) return
    const pos=target.from
    view.dispatch({selection:{anchor:pos},effects:EditorView.scrollIntoView(pos,{y:'center'})})
    view.focus()
  },
  async flushWhenReady(token,images) {
    if(!view || session!==token) return null
    if(inputComposing()) {
      // Let the IME finish the candidate instead of saving the pre-edit text.
      // The final input event may follow compositionend in the same turn.
      await new Promise(resolve=>{
        const finish=()=>{
          document.removeEventListener('compositionend',finish,true)
          clearTimeout(timer)
          setTimeout(resolve,0)
        }
        const timer=setTimeout(finish,15000)
        document.addEventListener('compositionend',finish,true)
      })
    }
    if(!view || session!==token || inputComposing()) return null
    return window.clio.flushInput(token,images)
  },
  flushInput(expectedSession,includeImages=false) {
    if(!view || (expectedSession!=null && session!==expectedSession)) return null
    if(!commitWritingDraft(true)) return null
    if(view.composing) {
      const hadFocus=view.hasFocus
      view.contentDOM.blur()
      if(hadFocus) view.contentDOM.focus({preventScroll:true})
    }
    const text=view.state.doc.toString()
    const images=includeImages && kind==='md' && text.includes('![') ? imagePathRanges(view.state) : []
    return {session,revision:++revision,text,images,composing:!!view.composing}
  },
  shotValid:(top,v)=>v===revision && Math.abs(preview.scrollTop-top)<1,
  matchesRevision,
  resend(){notify(view)},
  replaceFromDisk(text,expected,version) {
    // Check here as well as in Swift. IME and typing events may still be
    // travelling from the WebContent process when the file notification arrives.
    if(!matchesRevision(expected,version)) return false
    const sourceY=view.scrollDOM.scrollTop, previewY=preview.scrollTop
    const {head,anchor}=view.state.selection.main
    const focused=view.hasFocus, pane=active
    const ticket=++diskRestoreTicket
    const preserveWriting=writingMode
    resetSync()
    create(text,kind,Number(main.dataset.mode),session+1,fileExtension,preserveWriting)
    const current=view, clamp=n=>Math.min(n,current.state.doc.length)
    current.dispatch({selection:{head:clamp(head),anchor:clamp(anchor)}})
    active=pane
    if(focused) current.contentDOM.focus({preventScroll:true})
    current.scrollDOM.scrollTop=sourceY
    preview.scrollTop=previewY
    silence('source',240,sourceY)
    silence('preview',240,previewY)
    setTimeout(()=>{
      if(view!==current || diskRestoreTicket!==ticket) return
      resetSync()
      current.scrollDOM.scrollTop=sourceY
      preview.scrollTop=previewY
      silence('source',180,sourceY)
      silence('preview',180,previewY)
    },90)
    return true
  },
  async preparePrint() {
    commitWritingDraft()
    if(dirtyPreview) paint()
    const images=Array.from(article.querySelectorAll('img'))
    const waitImage=image=>{
      image.loading='eager'
      const loaded=image.complete ? Promise.resolve() : new Promise(resolve=>{
        const done=()=>{
          clearTimeout(timer)
          image.removeEventListener('load',done)
          image.removeEventListener('error',done)
          resolve()
        }
        const timer=setTimeout(done,2000)
        image.addEventListener('load',done,{once:true})
        image.addEventListener('error',done,{once:true})
      })
      return loaded.then(()=>image.complete && image.naturalWidth>0 ? image.decode().catch(()=>{}) : undefined)
    }
    await Promise.allSettled([...images.map(waitImage),document.fonts.ready])
    return images.filter(image=>!image.complete||image.naturalWidth===0).length
  },
  locateLine,
  create,jump,mode:toggleMode,nextMatch,command,texMap,texViewport,setZoom,
  setTitle(t){document.title=t||''},
  texIndex(data){texIdx=data||{labels:[],cites:[]}},
  link(flag){linked=flag; clearSuppress(); if(!flag) resetSync()},
  append(text) {
    if(!commitWritingDraft()) return
    const pos=view.state.doc.length
    view.dispatch({changes:{from:pos,insert:text},selection:{anchor:pos+text.length},scrollIntoView:true})
  },
  updateAssets() {
    for(const img of document.querySelectorAll('article img, .cm-md-image-wrap img')) {
      try {
        const url=new URL(img.src)
        url.searchParams.set('v',Date.now())
        img.src=url.href
      } catch {}
    }
  },
  getText(){return view.state.doc.toString()}
}
send('ready')
