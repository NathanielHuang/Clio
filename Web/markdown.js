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
    if(t.type!=='inline' || (references && t.content.includes('['))) continue
    const html=prior.get(t.content)
    if(html!==undefined) {
      t.type='reused_inline'
      t.meta=html
    }
  }
})
md.renderer.rules.rendered_inline=(tokens,i)=>tokens[i].content
md.core.ruler.push('sourcepos',state=>{
  const seen=new Map()
  const {next,references}=state.env
  let budget=8*1024*1024
  for(let i=0;i<state.tokens.length;i++) {
    const t=state.tokens[i]
    if(t.type==='inline' || t.type==='reused_inline') {
      const reused=t.type==='reused_inline'
      if(reused || (next && budget>0 && !(references && t.content.includes('[')))) {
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
    if(t.level===0 || t.type==='list_item_open' || t.type==='table_open' || t.type==='tr_open' || t.type==='displaymath')
      t.attrSet('data-line',String(t.map[0]+1))
    if(t.type==='heading_open') {
      const key=(state.tokens[i+1]?.content||'').trim().toLowerCase().replace(/\s+/g,'-')
      const count=seen.get(key)||0
      seen.set(key,count+1)
      t.attrSet('id','clio-'+key+(count?'-'+count:''))
    }
  }
})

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
    for(let i=start;i<newEnd;i++) shiftLines(holder.content.children[i-start],offsets[i])
    const region=new Range()
    region.setStart(article,start)
    region.setEnd(article,oldEnd)
    region.deleteContents()
    if(holder.content.childNodes.length) region.insertNode(holder.content)
  }
  return {blocks,offsets,inline}
}
