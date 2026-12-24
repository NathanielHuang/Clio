import {closeSearchPanel,findNext,findPrevious,getSearchQuery,replaceAll,replaceNext,
        SearchQuery,setSearchQuery} from '@codemirror/search'
import {revealDetails} from './markdown.js'

function controls(title, step, close) {
  const bar = document.querySelector('#finder').content.firstElementChild.cloneNode(true)
  const input = bar.querySelector('input'), count = bar.querySelector('output')
  input.placeholder = title
  input.setAttribute('aria-label',title)
  bar.querySelector('[data-action="close"]').onclick = close
  bar.querySelector('[data-action="previous"]').onclick = () => step(-1)
  bar.querySelector('[data-action="next"]').onclick = () => step(1)
  bar.onkeydown = e => {
    if (e.isComposing) return
    if (e.key === 'Escape') close()
    else if (e.key === 'Enter' || (e.metaKey && e.key.toLowerCase() === 'g')) step(e.shiftKey ? -1:1)
    else return
    e.preventDefault()
    e.stopPropagation()
  }
  return {bar,input,count}
}

// CodeMirror still owns the search state, highlighting, replace history and undo.
export function sourcePanel(view, onMatchSelected) {
  const isWriting=document.querySelector('main')?.dataset.writing==='true'
  const step = d => {
    if(!input.value) return
    ;(d<0 ? findPrevious:findNext)(view)
    onMatchSelected?.(view)
  }
  const close = () => closeSearchPanel(view)
  const {bar,input,count} = controls(isWriting?'查找正文':'查找源码',step,close)
  bar.insertAdjacentHTML('beforeend',
    '<div class="find-options"><button type="button" data-action="expand" aria-expanded="false">替换</button>'+
    '<button type="button" name="caseSensitive" aria-pressed="false">区分大小写</button>'+
    '<button type="button" name="wholeWord" aria-pressed="false">全字</button>'+
    '<button type="button" name="regexp" aria-pressed="false">正则</button></div>'+
    '<div class="find-row" hidden><label><input name="replace" placeholder="替换为" aria-label="替换为" spellcheck="false"></label>'+
    '<button type="button" data-action="replace">替换</button><button type="button" data-action="replaceAll">全部替换</button></div>')
  const replacement=bar.querySelector('[name="replace"]')
  const toggle=bar.querySelector('[data-action="expand"]')
  const buttons=Array.from(bar.querySelectorAll('.find-options [name]'))
  let query, matches=[]
  function update(rescan) {
    const prev=query
    query=getSearchQuery(view.state)
    if(query!==prev) {
      if(input.value!==query.search) input.value=query.search
      if(replacement.value!==query.replace) replacement.value=query.replace
      for(const b of buttons) b.setAttribute('aria-pressed',String(query[b.name]))
    }
    if(!query.valid) { count.value=query.search?'无效':''; return }
    if(rescan||query!==prev) {
      matches=[]
      for(const hit of query.getCursor(view.state)) {
        matches.push(hit.from)
        if(matches.length>1000) break
      }
    }
    const i=matches.indexOf(view.state.selection.main.from)
    const total=matches.length>1000?'1000+':matches.length
    count.value=total ? (i>=0 ? (i+1)+' / ':'')+total:'无结果'
  }
  function commit() {
    const flags=Object.fromEntries(buttons.map(b=>[b.name,b.getAttribute('aria-pressed')==='true']))
    const next=new SearchQuery({search:input.value,replace:replacement.value,literal:!flags.regexp,...flags})
    if(!query.eq(next)) view.dispatch({effects:setSearchQuery.of(next)})
  }
  input.oninput=commit
  replacement.oninput=commit
  for(const b of buttons) b.onclick=()=>{
    b.setAttribute('aria-pressed',String(b.getAttribute('aria-pressed')!=='true'))
    commit()
  }
  toggle.onclick=()=>{
    const row=replacement.closest('.find-row')
    row.hidden=!row.hidden
    toggle.setAttribute('aria-expanded',String(!row.hidden))
    if(!row.hidden) replacement.focus()
  }
  bar.querySelector('[data-action="replace"]').onclick=()=>{ if(query.valid) replaceNext(view) }
  bar.querySelector('[data-action="replaceAll"]').onclick=()=>{ if(query.valid) replaceAll(view) }
  replacement.onkeydown=e=>{
    if(!e.isComposing && e.key==='Enter') {
      e.preventDefault()
      e.stopPropagation()
      if(query.valid) replaceNext(view)
    }
  }
  update(true)
  return {dom:bar,top:true,mount(){input.focus();input.select()},update(t){update(t.docChanged)}}
}

// Search visible rendered text, including matches spanning inline markup.
// Ranges are painted by WebKit without rewriting the document's text nodes.
export function previewFinder(container,article) {
  const {bar,input,count}=controls('查找预览',step,()=>close(true))
  container.parentNode.insertBefore(bar,container)
  bar.hidden=true
  input.id='preview-query'
  let hits=[], active=0
  const native=typeof Highlight!=='undefined' && !!CSS.highlights
  function clear() {
    if(native) {
      CSS.highlights.delete('clio-hits')
      CSS.highlights.delete('clio-current')
    } else if(hits.length) getSelection()?.removeAllRanges()
  }
  function close(focus=false) {
    if (bar.hidden) return
    bar.hidden=true
    clear()
    hits=[]
    if(focus) container.focus({preventScroll:true})
  }
  function show(scroll=true) {
    count.value = !input.value ? '' : hits.length ?
      (active+1)+' / '+(hits.length>=5000?'5000+':hits.length) : '无结果'
    const range=hits[active]
    if(!range) return
    if(scroll) revealDetails(range.startContainer.parentElement)
    if(native) CSS.highlights.set('clio-current',new Highlight(range))
    else {
      const selection=getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
    }
    if(!scroll) return
    const box=range.getBoundingClientRect(), bounds=container.getBoundingClientRect()
    if(box.top<bounds.top+15 || box.bottom>bounds.bottom-15)
      container.scrollTop+=box.top-bounds.top-container.clientHeight*0.36
    for(let p=range.startContainer.parentElement;p && p!==container;p=p.parentElement) {
      if(p.scrollWidth<=p.clientWidth || getComputedStyle(p).overflowX!=='auto') continue
      const frame=p.getBoundingClientRect()
      if(box.left<frame.left || box.right>frame.right) p.scrollLeft+=box.left-frame.left-12
    }
  }
  function rescan(scroll=true) {
    clear()
    hits=[]
    if(scroll) active=0
    if(!input.value || bar.hidden) { count.value=''; return }
    const pattern=new RegExp(input.value.replace(/[.*+?^\x24{}()|[\]\\]/g,'\\$&'),'igu')
    const walker=document.createTreeWalker(article,NodeFilter.SHOW_TEXT)
    let node,block=null,parts=[],content=''
    function collect() {
      if(!content) return
      let offset=0
      for(const match of content.matchAll(pattern)) {
        const start=match.index,end=start+match[0].length
        while(parts[offset].end<=start) offset++
        const first=parts[offset]
        while(parts[offset].end<end) offset++
        const last=parts[offset],range=new Range()
        range.setStart(first.node,start-first.from)
        range.setEnd(last.node,end-last.from)
        hits.push(range)
        if(hits.length>=5000) break
      }
      parts=[]
      content=''
    }
    while((node=walker.nextNode()) && hits.length<5000) {
      if(!node.length || node.parentElement.closest('.katex-mathml,script,style')) continue
      const parent=node.parentElement.closest('p,h1,h2,h3,h4,h5,h6,li,td,th,pre,blockquote,summary,[data-line]')
      if(parent!==block) { collect();block=parent }
      parts.push({node,from:content.length,end:content.length+node.length})
      content+=node.data
    }
    if(hits.length<5000) collect()
    active=Math.min(active,Math.max(0,hits.length-1))
    if(native) CSS.highlights.set('clio-hits',new Highlight(...hits))
    show(scroll)
  }
  function open() {
    const selection=getSelection()
    if(article.contains(selection?.anchorNode) && selection.toString().length<=160 && !selection.isCollapsed)
      input.value=selection.toString().trim()
    bar.hidden=false
    input.focus()
    input.select()
    rescan()
  }
  function step(delta) {
    if(bar.hidden) { open();return }
    if(!hits.length) return
    active=(active+delta+hits.length)%hits.length
    show()
  }
  input.oninput=e=>{ if(!e.isComposing) rescan() }
  input.oncompositionend=()=>rescan()
  return {open,close,step,update(){if(!bar.hidden)rescan(false)},bar}
}
