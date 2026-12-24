import MarkdownIt from 'markdown-it'
import katex from 'katex'
import {codeColors,interruptsDisplay} from './syntax.js'

const md = new MarkdownIt({html:false,breaks:false,linkify:true,typographer:false})
md.options.highlight=(text,lang)=>codeColors(text,lang,md.utils.escapeHtml)
const validate = md.validateLink
md.validateLink = url => {
  if (/^file:\/\/\/[^?#]*\.pdf#page=\d+(?:&rect=-?[\d.]+,-?[\d.]+,[\d.]+,[\d.]+)?$/i.test(url)) return true
  if (/^[^?#]*\.pdf#page=\d+(?:&rect=-?[\d.]+,-?[\d.]+,[\d.]+,[\d.]+)?$/i.test(url)) {
    const slash = url.indexOf('/')
    const colon = url.indexOf(':')
    if (colon === -1 || (slash !== -1 && colon > slash)) return true
  }
  return validate(url)
}

const originalImage = md.renderer.rules.image
md.renderer.rules.image = (tokens,i,...args) => {
  const path=tokens[i].attrGet('src')||''
  if(/^(?:[a-z]+:|\/)/i.test(path)) return md.utils.escapeHtml(tokens[i].content)
  tokens[i].attrSet('src','clio-asset://local/'+path)
  tokens[i].attrSet('decoding','async')
  tokens[i].attrSet('loading','lazy')
  return originalImage(tokens,i,...args)
}

// Only recognize standalone disclosure markers. Keep raw HTML disabled, even
// inside a summary. The normal block parser owns fences, lists and tables.
const disclosureStart=/^<details(?:\s+(open)(?:\s*=\s*(?:"(?:open)?"|'(?:open)?'|open))?)?\s*>\s*(?:<summary\s*>(.*?)<\/summary\s*>)?$/i
const summaryLine=/^<summary\s*>(.*?)<\/summary\s*>$/i
md.block.ruler.before('fence','disclosure',(state,start,end,silent)=>{
  if(state.src[state.bMarks[start]+state.tShift[start]]!=='<' || state.sCount[start]-state.blkIndent>=4) return false
  const line=i=>state.src.slice(state.bMarks[i]+state.tShift[i],state.eMarks[i]).trimEnd()
  const raw=line(start), open=disclosureStart.exec(raw)
  if(!open && !/^<\/details\s*>$/i.test(raw)) return false
  if(silent) return true
  let next=start+1, title=open?.[2]
  if(open && title===undefined) {
    const i=state.skipEmptyLines(next)
    if(i<end && state.sCount[i]>=state.blkIndent && state.sCount[i]-state.blkIndent<4) {
      title=summaryLine.exec(line(i))?.[1]
      if(title!==undefined) next=i+1
    }
  }
  const t=state.push('disclosure','',0)
  t.map=[start,next]
  t.content=state.getLines(start,next,state.blkIndent,false)
  if(open) t.meta={expanded:!!open[1],title:title?.trim()||'详情'}
  state.line=next
  return true
},{alt:['paragraph','reference','blockquote','list']})

// Pair within the same Markdown container, after code blocks have been
// consumed. An unfinished edit must never hide the rest of the document.
md.core.ruler.after('block','disclosures',state=>{
  if(!/<\/details\s*>/i.test(state.src)) return
  const stack=[]
  for(const t of state.tokens) {
    while(stack.length && stack.at(-1).level>t.level) stack.pop()
    if(t.type!=='disclosure') continue
    if(t.meta) stack.push(t)
    else if(stack.at(-1)?.level===t.level) {
      const start=stack.pop()
      if(stack.length+t.level>=state.md.options.maxNesting) continue
      start.type='details_open'
      start.tag=t.tag='details'
      start.nesting=1
      t.type='details_close'
      t.nesting=-1
    }
  }
  let depth=0
  const result=[]
  for(const t of state.tokens) {
    if(t.type==='details_close') depth--
    t.level+=depth
    result.push(t)
    if(t.type!=='details_open') continue
    depth++
    if(t.meta.expanded) {
      t.attrSet('open','')
      t.attrSet('data-default-open','')
    }
    const label=new state.Token('summary_open','summary',1)
    const inline=new state.Token('inline','',0)
    const close=new state.Token('summary_close','summary',-1)
    label.block=inline.block=close.block=true
    label.level=close.level=t.level+1
    inline.level=t.level+2
    label.map=inline.map=[t.map[1]-1,t.map[1]]
    inline.content=t.meta.title
    inline.children=[]
    result.push(label,inline,close)
  }
  state.tokens=result
})
md.renderer.rules.disclosure=(tokens,i,options,env,renderer)=>
  '<p'+renderer.renderAttrs(tokens[i])+'>'+md.utils.escapeHtml(tokens[i].content)+'</p>\n'

// Parse the source before punctuation handling so \(...\), \[...\], subscripts
// and TeX escapes survive Markdown. Code spans and fences have their own rules.
const mathCache=new Map()
md.inline.ruler.before('escape','math',(state,silent)=>{
  const {src,pos,posMax}=state
  const pair=src.slice(pos,pos+2)
  const start=['$$','\\(','\\['].includes(pair) ? pair : src[pos]==='$' ? '$':null
  if(!start) return false
  const end=start==='\\(' ? '\\)' : start==='\\[' ? '\\]' : start
  const from=pos+start.length
  if(start==='$' && /\s/.test(src[from])) return false
  let finish=-1
  for(let i=from;i<posMax;) {
    if(src[i]==='`') {
      let ticks=0
      while(i+ticks<posMax && src[i+ticks]==='`') ticks++
      let j=i+ticks
      let closed=false
      while(j<posMax) {
        if(src[j]==='`') {
          let run=0
          while(j+run<posMax && src[j+run]==='`') run++
          if(run===ticks) { i=j+run; closed=true; break }
          j+=run
        } else j++
      }
      if(!closed) return false
      continue
    }
    if(src.startsWith(end,i)) {
      let escapes=0
      while(src[i-1-escapes]==='\\') escapes++
      if(!(escapes%2)) { finish=i; break }
      i++
      continue
    }
    i++
  }
  if(finish<=from || finish+end.length>posMax) return false
  if(start==='$' && (/\s/.test(src[finish-1]) || /\d/.test(src[finish+1]))) return false
  if(!silent) {
    const token=state.push('math','',0)
    token.content=src.slice(from,finish)
    token.markup=start
  }
  state.pos=finish+end.length
  return true
})
md.renderer.rules.math=(tokens,i)=>{
  const t=tokens[i], key=t.markup+t.content
  if(!mathCache.has(key)) {
    const rendered=katex.renderToString(t.content,{
      throwOnError:false,trust:false,displayMode:t.markup==='$$'||t.markup==='\\[',
      strict:'ignore',maxExpand:500,maxSize:30,errorColor:'#b74c36'
    })
    if(mathCache.size>=200) mathCache.delete(mathCache.keys().next().value)
    if(rendered.length<100000) mathCache.set(key,rendered)
    return rendered
  }
  return mathCache.get(key)
}

// Explicit display blocks may contain blank lines or a TeX alignment table.
md.block.ruler.before('fence','displaymath',(state,start,end,silent)=>{
  const line=i=>state.src.slice(state.bMarks[i]+state.tShift[i],state.eMarks[i]).trim()
  const open=line(start)
  if(open!=='$$' && open!=='\\[') return false
  const close=open==='$$'?'$$':'\\]'
  let last=start+1
  while(last<end && line(last)!==close) {
    if(interruptsDisplay(line(last)))return false
    last++
  }
  if(last>=end)return false
  if(silent)return true
  const token=state.push('displaymath','div',0)
  token.map=[start,last+1]
  token.content=state.getLines(start+1,last,state.blkIndent,false)
  token.markup=open
  state.line=last+1
  return true
},{alt:['paragraph','reference','blockquote','list']})
md.renderer.rules.displaymath=(tokens,i)=>'<div data-line="'+tokens[i].attrGet('data-line')+'">'+md.renderer.rules.math(tokens,i)+'</div>'
// Always re-parse document structure (lists, fences, changed references and
// heading IDs). Only inline fragments rendered by this instance can be reused.
// Reference-style links share a document-wide budget in markdown-it, so let
// the parser handle every potential reference in those documents.
md.core.ruler.before('inline','reuse_inline',state=>{
  const {prior,references}=state.env
  if(!prior?.size) return
  for(const t of state.tokens) {
    if(t.type!=='inline' || (references && t.content.includes('[')) || /^\[([ xX])\]\s/.test(t.content)) continue
    const html=prior.get(t.content)
    if(html!==undefined) {
      t.type='reused_inline'
      t.meta=html
    }
  }
})
// Render GFM task list markers ([ ] / [x] / [X]) as disabled checkboxes in
// preview and print while keeping raw HTML strictly disabled.
md.core.ruler.after('inline','tasklist',state=>{
  const tokens=state.tokens
  for(let i=0;i<tokens.length-2;i++) {
    if(tokens[i].type!=='list_item_open') continue
    let p=i+1
    if(tokens[p]?.type!=='paragraph_open') continue
    const inline=tokens[p+1]
    if(inline?.type!=='inline' || !inline.children?.length) continue
    const first=inline.children[0]
    if(first.type!=='text') continue
    const match=/^\[([ xX])\]\s/.exec(first.content)
    if(!match) continue
    const checked=match[1].toLowerCase()==='x'
    first.content=first.content.slice(match[0].length)
    const box=new state.Token('task_box','input',0)
    box.meta={checked}
    inline.children.unshift(box)
    tokens[i].attrJoin('class','task-item')
    if(checked) tokens[i].attrJoin('class','task-done')
  }
})
md.renderer.rules.task_box=(tokens,i)=>
  '<input class="task-box" type="checkbox" disabled'+(tokens[i].meta.checked?' checked':'')+'>'

md.renderer.rules.rendered_inline=(tokens,i)=>tokens[i].content
md.core.ruler.push('sourcepos',state=>{
  const seen=new Map()
  const {next,references}=state.env
  let budget=8*1024*1024, depth=0
  for(let i=0;i<state.tokens.length;i++) {
    const t=state.tokens[i]
    if(t.type==='details_close') depth--
    if(t.type==='inline' || t.type==='reused_inline') {
      const reused=t.type==='reused_inline'
      if(reused || (next && budget>0 && !(references && t.content.includes('[')) && !/^\[([ xX])\]\s/.test(t.content))) {
        const html=reused ? t.meta : md.renderer.renderInline(t.children,md.options,state.env)
        // Restore the block parser's inline boundary before rendering. This
        // keeps whitespace identical to a fresh parse, including tight lists.
        t.type='inline'
        t.children=[{type:'rendered_inline',content:html}]
        budget-=html.length+t.content.length
        if(budget>=0) next.set(t.content,html)
      }
      continue
    }
    if(!t.map || t.nesting===-1 || t.hidden) continue
    if(t.level===depth || t.type==='summary_open' || t.type==='details_open' ||
        t.type==='list_item_open' || t.type==='table_open' || t.type==='tr_open' || t.type==='displaymath')
      t.attrSet('data-line',String(t.map[0]+1))
    if(t.type==='details_open') depth++
    if(t.type==='heading_open') {
      const key=(state.tokens[i+1]?.content||'').trim().toLowerCase().replace(/\s+/g,'-')
      const count=seen.get(key)||0
      seen.set(key,count+1)
      t.attrSet('id','clio-'+key+(count?'-'+count:''))
    }
  }
})

export function renderInlineMarkdown(text) {
  // Reuse the preview rules for math, emphasis, links, escapes and code.
  // markdown-it has raw HTML disabled and images restricted to local assets.
  return md.renderInline(text)
}

// For the live DOM, compare offsets within each block. A line inserted at
// the top should not reload every subsequent image and KaTeX subtree.
export function renderBlocks(text,env={}) {
  const tokens=md.parse(text,env), blocks=[]
  let start=0
  for(let i=0;i<tokens.length;i++) {
    const token=tokens[i]
    if(token.level!==0 || token.nesting===1) continue
    const part=tokens.slice(start,i+1)
    const offset=part[0].map?.[0]||0
    if(env.offsets && offset) {
      for(const item of part) {
        if(item.attrGet('data-line')!=null) item.attrSet('data-line',String(item.map[0]+1-offset))
      }
    }
    const html=md.renderer.render(part,md.options,env).trim()
    if(html) {
      blocks.push(html)
      env.offsets?.push(offset)
    }
    start=i+1
  }
  return blocks
}

function shiftLines(node,delta) {
  if(!delta) return
  if(node.hasAttribute('data-line')) node.dataset.line=+node.dataset.line+delta
  for(const child of node.querySelectorAll('[data-line]')) child.dataset.line=+child.dataset.line+delta
}

// Edits inside a disclosure replace its containing block. Carry over the
// reader's choice unless the source explicitly changed the open attribute.
function retainDisclosures(article,start,end,fragment) {
  const incoming=fragment.querySelectorAll('details')
  if(!incoming.length || start===end) return
  const choices=new Map(), previous=[]
  const title=el=>el.firstElementChild.textContent
  function remember(el) {
    const key=title(el)
    previous.push(el)
    if(!choices.has(key)) choices.set(key,[])
    choices.get(key).push(el)
  }
  for(let i=start;i<end;i++) {
    const block=article.children[i]
    if(block.matches('details')) remember(block)
    for(const el of block.querySelectorAll('details')) remember(el)
  }
  for(const [index,el] of incoming.entries()) {
    const old=choices.get(title(el))?.shift() ?? (incoming.length===previous.length && previous[index])
    if(old && old.dataset.defaultOpen===el.dataset.defaultOpen) el.open=old.open
  }
}

export function revealDetails(node) {
  // A hit on a summary is already visible in its own closed disclosure.
  const start=node.closest('summary')?.parentElement||node
  for(let p=start.parentElement?.closest('details');p;p=p.parentElement?.closest('details'))
    if(!p.open) p.open=true
}

export function renderArticle(article,source,previous) {
  const {blocks:old=[],offsets:priorLines=[],inline:prior}=previous||{}
  const offsets=[], inline=new Map()
  const blocks=renderBlocks(source,{prior,next:inline,offsets})
  let start=0, oldEnd=old.length, newEnd=blocks.length
  while(start<oldEnd && start<newEnd && blocks[start]===old[start]) {
    if(offsets[start]!==priorLines[start]) shiftLines(article.children[start],offsets[start]-priorLines[start])
    start++
  }
  while(oldEnd>start && newEnd>start && old[oldEnd-1]===blocks[newEnd-1]) {
    oldEnd--;newEnd--
    if(offsets[newEnd]!==priorLines[oldEnd]) shiftLines(article.children[oldEnd],offsets[newEnd]-priorLines[oldEnd])
  }
  if(start<oldEnd || start<newEnd) {
    const holder=document.createElement('template')
    holder.innerHTML=blocks.slice(start,newEnd).join('')
    retainDisclosures(article,start,oldEnd,holder.content)
    for(let i=start;i<newEnd;i++) shiftLines(holder.content.children[i-start],offsets[i])
    const region=new Range()
    region.setStart(article,start)
    region.setEnd(article,oldEnd)
    region.deleteContents()
    if(holder.content.childNodes.length) region.insertNode(holder.content)
  }
  return {blocks,offsets,inline}
}
