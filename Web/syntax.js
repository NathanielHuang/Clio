import {HighlightStyle,StreamLanguage,StringStream} from '@codemirror/language'
import {Tag,tags as t,highlightTree} from '@lezer/highlight'
import {commonmarkLanguage,markdown} from '@codemirror/lang-markdown'
import {Table,Strikethrough,TaskList} from '@lezer/markdown'
import {javascriptLanguage,typescriptLanguage} from '@codemirror/lang-javascript'
import {python} from '@codemirror/legacy-modes/mode/python'
import {c,cpp,java} from '@codemirror/legacy-modes/mode/clike'
import {shell} from '@codemirror/legacy-modes/mode/shell'
import {julia} from '@codemirror/legacy-modes/mode/julia'
import {octave} from '@codemirror/legacy-modes/mode/octave'
import {r} from '@codemirror/legacy-modes/mode/r'
import {rust} from '@codemirror/legacy-modes/mode/rust'
import {sql} from '@codemirror/legacy-modes/mode/sql'
import {yaml} from '@codemirror/legacy-modes/mode/yaml'
import {swift} from '@codemirror/legacy-modes/mode/swift'

// Source roles are independent of the preview theme. Never infer a role
// from the text of a prose paragraph or a fenced code block.
const roles=Object.fromEntries(['command','math','value','cite','section','operator','delimiter',
  'comment','strong','emphasis','code','text'].map(k=>[k,Tag.define()]))
const style=(name,...tag)=>({tag,class:'ink-'+name})
export const ink=HighlightStyle.define([
  style('text',roles.text),
  style('command',roles.command,t.keyword,t.tagName,t.processingInstruction,t.typeName,t.controlKeyword),
  style('math',roles.math,t.monospace,t.string,t.regexp,roles.code,t.function(t.variableName)),
  style('value',roles.value,t.number,t.atom,t.bool,t.variableName,t.propertyName,t.url,t.link),
  style('cite',roles.cite,t.labelName),
  style('comment',roles.comment,t.comment),
  style('operator',roles.operator,t.operator),
  style('delimiter',roles.delimiter,t.punctuation,t.bracket,t.contentSeparator),
  style('section',roles.section,t.heading),
  style('strong',roles.strong,t.strong),
  style('emphasis',roles.emphasis,t.emphasis),
  {tag:t.url,textDecoration:'underline',class:'ink-value'},
  {tag:t.invalid,textDecoration:'underline wavy var(--warn)'}
])

const structure=/^(?:part|chapter|(?:sub){0,2}section|(?:sub)?paragraph|title)$/
const reference=/^(?:[a-z]*cite[a-z]*|(?:auto|eq|page|name|c|v|C|V|sub|hyper)?ref|label|bibitem|bibliography|addbibresource)$/i
const mathEnv=/^(?:math|displaymath|equation|align(?:ed|at|edat)?|gather(?:ed)?|multline|eqnarray|flalign|split|cases|[pbBvV]?matrix)\*?$/
const rawEnv=/^(?:verbatim\*?|Verbatim|lstlisting|minted|comment)$/
const argsFor=name=>structure.test(name)?'section':reference.test(name)?'cite':
  /^(?:input|include|includegraphics|documentclass|usepackage|url|href|subfile)$/.test(name)?'value':
  name==='textbf'?'strong':/^(emph|textit)$/.test(name)?'emphasis':
  name==='texttt'?'code':/^(?:text|mbox|textrm)$/.test(name)?'text':null
function texState(math=false) {
  return {math:math?'embedded':'',env:0,groups:[],pending:null,raw:null}
}
function token(s,state) {
  if(state.raw) {
    const stop='\\end{'+state.raw+'}', at=s.string.indexOf(stop,s.pos)
    if(at!==s.pos) {
      s.pos=at<0?s.string.length:at
      return state.raw==='comment'?'comment':'code'
    }
    state.raw=null
  }
  if(s.eatSpace()) return null
  if(s.eat('%')) {s.skipToEnd();return 'comment'}
  const scope=state.groups.at(-1)
  const math=(state.math || state.env) && scope?.role!=='text'
  if(s.match(/^\\verb\*?(?![a-zA-Z])([^\s])/)) {
    const end=s.string.indexOf(s.current().at(-1),s.pos)
    s.pos=end<0?s.string.length:end+1
    return 'code'
  }
  if(s.match(/^(?:\$\$?|\\[()[\]])/)) {
    const mark=s.current()
    if(mark==='\\)'||mark==='\\]'||mark===state.math) state.math=''
    else if(!state.math) state.math=mark
    state.pending=null
    return 'math'
  }
  if(s.match(/^\\(?:[a-zA-Z@]+\*?|.)/)) {
    const name=s.current().slice(1).replace(/\*$/,'')
    state.pending=name
    if(reference.test(name))return 'cite'
    if(structure.test(name))return 'section'
    if(name==='begin'||name==='end')return 'command'
    return math?'math':'command'
  }
  if(s.eat(/[{[]/)) {
    const open=s.current(), cmd=state.pending, parent=scope?.role
    const env=open==='{' && (cmd==='begin'||cmd==='end')
    const role=open==='[' && cmd?'value':env?'command':cmd?argsFor(cmd):parent
    state.groups.push({cmd,open,role,env})
    state.pending=null
    return 'delimiter'
  }
  if(s.eat(/[}\]]/)) {
    const optional=s.current()===']'
    let matched=null
    if(optional) {
      if(scope?.open==='[') matched=state.groups.pop()
    } else {
      let idx=state.groups.length-1
      while(idx>=0 && state.groups[idx].open!=='{') idx--
      if(idx>=0) {
        matched=state.groups[idx]
        state.groups.length=idx
      }
    }
    state.pending=optional?matched?.cmd??null:null
    if(matched?.open==='{' && matched.env && matched.name) {
      if(mathEnv.test(matched.name)) state.env=Math.max(0,state.env+(matched.cmd==='begin'?1:-1))
      if(matched.cmd==='begin' && rawEnv.test(matched.name)) state.raw=matched.name
    }
    return 'delimiter'
  }
  state.pending=null
  if(scope?.env && s.match(/^[a-zA-Z@*]+/)) {scope.name=s.current();return 'command'}
  if(scope?.role && (!math || ['cite','text','value'].includes(scope.role))) {
    if(!s.match(/^[^\\{}[\]%$\s]+/)) s.next()
    return scope.role
  }
  if(math) {
    if(s.match(/^(?:\d+(?:\.\d+)?|[a-zA-Z]+|[\u0370-\u03ff]+)/))return 'value'
    if(s.match(/^[=+\-*/<>^_&|!~:]+/))return 'operator'
    if(s.eat(/[(),.;]/))return 'delimiter'
    s.next()
    return null
  }
  if(!s.match(/^[^\\{}[\]%$]+/))s.next()
  return null
}
export const texLanguage=StreamLanguage.define({
  name:'clio-tex',startState:()=>texState(),copyState:s=>({...s,groups:s.groups.map(g=>({...g}))}),
  tokenTable:roles,token,languageData:{commentTokens:{line:'%'}}
})

// Reuse the TeX lexer inside Markdown. Parsing before Escape keeps \(...\)
// intact. Lezer handles code spans and fences independently of this rule.
function formula(cx,body,from,state=texState(true)) {
  const children=[]
  for(const row of body.split('\n')) {
    const s=new StringStream(row,4,4)
    while(!s.eol()) {
      s.start=s.pos
      const name=token(s,state)
      if(name)children.push(cx.elt('Clio'+name,from+s.start,from+s.pos))
    }
    from+=row.length+1
  }
  return children
}
const blockStart=line=>['$$','\\['].includes(line.text.slice(line.pos).trimEnd())
// A block parser cannot rewind nextLine(). Peek through the parser's input
// before committing, so an unfinished equation doesn't consume the document.
const blockInputs=new WeakMap()
const base={parser:commonmarkLanguage.parser.configure({
  wrap(parse,input,fragments,ranges) {
    blockInputs.set(parse,{input,to:ranges.at(-1).to})
    return parse
  }
})}
export const interruptsDisplay=row=>/^(?:~{3,}|`{3,}|#{1,6}(?:\s|$))/.test(row)
function displayEnd(cx,line,stop) {
  const {input,to}=blockInputs.get(cx)
  const quotes=(line.text.slice(0,line.pos).match(/>/g)||[]).length
  for(let pos=cx.parsedPos+line.text.length+1;pos<to;) {
    const chunk=input.chunk(pos)
    const newline=chunk.indexOf('\n')
    const length=Math.min(to-pos,newline<0?chunk.length:newline)
    let text=chunk.slice(0,length).trim()
    for(let i=0;i<quotes;i++) {
      if(!text.startsWith('>'))return -1
      text=text.slice(1).trimStart()
    }
    if(text===stop)return pos
    if(interruptsDisplay(text))break
    pos+=length+1
  }
  return -1
}
const academic={
  defineNodes:[{name:'Formula'},{name:'DisplayFormula',block:true},
    ...Object.entries(roles).map(([name,style])=>({name:'Clio'+name,style}))],
  parseInline:[{name:'Formula',before:'Escape',parse(cx,ch,pos){
    if(ch===91) {
      const label=cx.slice(pos,Math.min(cx.end,pos+128)).match(/^\[(?:\^|@)[^\]\n]+\]/)
      return label?cx.addElement(cx.elt('Cliocite',pos,pos+label[0].length)):-1
    }
    if(ch!==36 && ch!==92)return -1
    const pair=cx.slice(pos,pos+2)
    const open=['$$','\\(','\\['].includes(pair)?pair:ch===36?'$':null
    if(!open)return -1
    const close=open==='\\['?'\\]':open==='\\('?'\\)':open
    const start=pos+open.length
    if(open==='$' && /\s/.test(cx.slice(start,start+1)))return -1
    let end=start
    let found=-1
    for(let i=start;i<cx.end;) {
      if(cx.char(i)===96) {
        let ticks=0
        while(i+ticks<cx.end && cx.char(i+ticks)===96) ticks++
        let j=i+ticks
        let closed=false
        while(j<cx.end) {
          if(cx.char(j)===96) {
            let run=0
            while(j+run<cx.end && cx.char(j+run)===96) run++
            if(run===ticks) { i=j+run; closed=true; break }
            j+=run
          } else j++
        }
        if(!closed) return -1
        continue
      }
      if(cx.slice(i,i+close.length)===close) {
        let slash=0
        while(cx.char(i-slash-1)===92) slash++
        if(!(slash%2)) { found=i; break }
        i++
        continue
      }
      i++
    }
    if(found<0) return -1
    end=found
    if(end<=start||open==='$'&&(/\s/.test(cx.slice(end-1,end))||/\d/.test(cx.slice(end+1,end+2))))return -1
    const to=end+close.length
    return cx.addElement(cx.elt('Formula',pos,to,[cx.elt('Cliomath',pos,start),
      ...formula(cx,cx.slice(start,end),start),cx.elt('Cliomath',end,to)]))
  }}],
  parseBlock:[{name:'DisplayFormula',before:'FencedCode',endLeaf:(_,line)=>blockStart(line),parse(cx,line){
    if(!blockStart(line))return false
    const start=cx.lineStart+line.pos, stop=line.text[line.pos]==='$'?'$$':'\\]'
    const last=displayEnd(cx,line,stop)
    if(last<0)return false
    const state=texState(true),children=[cx.elt('Cliomath',start,start+2)]
    let end=start+2
    while(cx.nextLine()) {
      const from=cx.lineStart+line.pos, text=line.text.slice(line.pos)
      end=cx.lineStart+line.text.length
      if(cx.parsedPos===last) {
        children.push(cx.elt('Cliomath',from,from+2))
        cx.nextLine()
        break
      }
      children.push(...formula(cx,text,from,state))
    }
    cx.addElement(cx.elt('DisplayFormula',start,end,children))
    return true
  }}]
}
const modes=new Map()
for(const [spec,names] of [[python,'py python python3'],[c,'c h'],[cpp,'cpp c++ cxx'],
  [java,'java'],[swift,'swift'],[rust,'rust rs'],[r,'r'],[julia,'julia jl'],[octave,'matlab octave'],
  [shell,'sh shell bash zsh'],[sql,'sql'],[yaml,'yaml yml']]) {
  const lang=StreamLanguage.define(spec)
  for(const name of names.split(' '))modes.set(name,lang)
}
for(const name of ['js','javascript','json','jsx'])modes.set(name,javascriptLanguage)
for(const name of ['ts','typescript'])modes.set(name,typescriptLanguage)
for(const name of ['tex','latex','sty','cls','ltx'])modes.set(name,texLanguage)
export function fileLanguage(extension) {return modes.get(extension.toLowerCase())}
export function codeColors(text,info,escape) {
  const lang=fileLanguage(info)
  if(!lang||text.length>100000)return ''
  let output='',pos=0
  highlightTree(lang.parser.parse(text),ink,(from,to,css)=>{
    output+=escape(text.slice(pos,from))+'<span class="'+css+'">'+escape(text.slice(from,to))+'</span>'
    pos=to
  })
  return output+escape(text.slice(pos))
}
export function sourceMarkdown() {
  const support=markdown({base,extensions:[Table,Strikethrough,TaskList,academic],
    codeLanguages:info=>modes.get(info.split(/\s/)[0].toLowerCase())??null})
  const parser=support.language.parser
  // A newly typed closer can turn previously independent paragraphs into
  // one display. Don't reuse those fragments across a delimiter edit.
  support.language.parser=parser.configure({wrap(parse,input,fragments,ranges) {
    for(let i=0;i<fragments.length;i++) {
      const f=fragments[i]
      if(!f.openEnd)continue
      const end=fragments[i+1]?.from??input.length
      const changed=input.read(Math.max(0,f.to-2),Math.min(input.length,end+2))
      if(/\$\$|\\\]/.test(changed))return parser.createParse(input,[],ranges)
    }
    return parse
  }})
  return support
}
