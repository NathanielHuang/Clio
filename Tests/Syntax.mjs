import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {highlightTree} from '@lezer/highlight'
import {EditorState} from '@codemirror/state'
import {ensureSyntaxTree} from '@codemirror/language'
import {ink,sourceMarkdown,texLanguage} from '../Web/syntax.js'
import {renderBlocks} from '../Web/markdown.js'

function tokens(lang,text) {
  const out=[]
  highlightTree(lang.parser.parse(text),ink,(a,b,cls)=>out.push([text.slice(a,b),cls]))
  return out
}
const check=(roles,items)=>{
  for(const [name,cls] of Object.entries(items)) {
    assert(roles.some(([token,kind])=>token.includes(name) && kind.includes('ink-'+cls)),name+' should be '+cls)
  }
}
const tex=tokens(texLanguage,String.raw`\section{流动}\label{sec:test}
\begin{equation}
\phi=\frac{p}{3.14} + \text{水}
\end{equation}
\citep[pp. 2]{Lamb} \eqref{v:1}
\% % 注释
\begin{verbatim}
\cite{literal}% literal
\end{verbatim}
\emph{重点}
`)
check(tex,{'流动':'section','sec:test':'cite','\\phi':'math','p':'value','+':'operator','3.14':'value',
  '水':'text','Lamb':'cite','v:1':'cite','% 注释':'comment','literal':'math','重点':'emphasis'})
const lang=sourceMarkdown().language
const md=tokens(lang,'## 结果\n\n[@Lamb] [^1] `$No$` $\\frac{v}{u}=3$ **强调** [来源](test.pdf)\n\n$$\n\\theta_1\n$$\n\n```python\n# x\ndef p(x): return x+2\n```')
check(md,{'结果':'section','Lamb':'cite','^1':'cite','No':'math','\\frac':'math','v':'value','3':'value',
  '强调':'strong','test.pdf':'value','theta':'math','1':'value','def':'command','# x':'comment'})
assert(!md.some(([token,cls])=>token.includes('No')&&cls.includes('value')))
assert(!tokens(lang,'普通话 \\$100 or $3.00 plus $1.00').some(([,cls])=>cls.includes('ink-math')))
// Half-open math interval [0,1) must not trap later TeX environments or groups
const interval=tokens(texLanguage,String.raw`\begin{equation}[0,1) \frac{a}{b}\end{equation}
\textbf{粗体}`)
check(interval,{'\\frac':'math','粗体':'strong'})
// Inline math must not cross backtick code spans; escaped \$ inside $$ must not swallow closing $$
const codeSpanMath=tokens(lang,'价格 $a 与 `b$` 结束')
assert(!codeSpanMath.some(([tok,cls])=>tok.includes('a')&&cls.includes('ink-math')))
assert(!codeSpanMath.some(([tok,cls])=>tok.includes('b$')&&cls.includes('ink-value')))
const escDisplay=tokens(lang,'$$a \\$ b$$ 后文')
check(escDisplay,{'a':'value','\\$':'math'})
assert(!escDisplay.some(([tok,cls])=>tok.includes('后文')&&cls.includes('ink-math')))
for(const [open,close] of [['$$','$$'],['\\[','\\]']]) {
  const rest='## 结果\n\n[数据](data.pdf)\n\n```python\ndef rate(): return 1\n```'
  const partial=open+'\nx=1\n\n'+rest
  const whole=open+'\nx=1\n\n+y\n'+close+'\n\n'+rest
  for(const s of [partial,whole]) {
    check(tokens(lang,s),{'结果':'section','data.pdf':'value','def':'command'})
    const html=renderBlocks(s).join('')
    assert.match(html,/<h2 /)
    assert.equal(html.includes('katex-display'),s===whole)
  }
  assert.equal(lang.parser.parse(partial).topNode.getChild('DisplayFormula'),null)
  assert(lang.parser.parse(whole).topNode.getChild('DisplayFormula'))
  // A later, complete display or a sample in a code fence does not close
  // the unfinished equation above the next section.
  for(const boundary of [rest, '```tex\n'+close+'\n```']) {
    const prefix=open+'\nx=1\n\n'+boundary+'\n\n'
    const doc=prefix+open+'\ny=2\n'+close
    const displays=lang.parser.parse(doc).topNode.getChildren('DisplayFormula')
    assert.deepEqual(displays.map(n=>n.from),[prefix.length])
    assert.equal(renderBlocks(doc).join('').match(/katex-display/g)?.length,1)
  }
  check(tokens(lang,'> '+open+'\n> \\alpha = 1\n> '+close+'\n\n'+rest),{'\\alpha':'math','结果':'section'})
  const start=open+'\n'+'a=b\n\n'.repeat(100)
  let state=EditorState.create({doc:start+'\n\n'+rest,extensions:[sourceMarkdown()]})
  const hasDisplay=()=>!!ensureSyntaxTree(state,state.doc.length,2000).topNode.getChild('DisplayFormula')
  assert(!hasDisplay())
  state=state.update({changes:{from:start.length,insert:close}}).state
  assert(hasDisplay())
  state=state.update({changes:{from:start.length,to:start.length+close.length}}).state
  assert(!hasDisplay())
}
for(const lang of ['python','julia','R','cpp','js','rust','swift','matlab','shell','tex']) {
  const html=renderBlocks('```'+lang+'\n'+(lang==='tex'?'$x=2$':'x = 2; echo "text"')+'\n```').join('')
  assert.match(html,/ink-/,lang)
}
const escaped=renderBlocks('```js\nconst x="<img src=x onerror=test()>"\n```').join('')
assert(!escaped.includes('<img'))
assert(escaped.includes('&lt;img'))
console.log('TeX, Markdown, math, fenced code and HTML escaping passed')

const css=readFileSync(new URL('../Web/styles.css',import.meta.url),'utf8')
const colors=Object.fromEntries([...css.matchAll(/--([\w-]+):\s*light-dark\(#([0-9a-f]+),#([0-9a-f]+)\)/g)].map(([,name,a,b])=>[name,[a,b]]))
function lum(rgb) {
  const c=rgb.map(x=>x<=.04045 ? x/12.92:Math.pow((x+.055)/1.055,2.4))
  return c[0]*.2126+c[1]*.7152+c[2]*.0722
}
const rgba=s=>s.match(/../g).map(x=>parseInt(x,16)/255)
const over=(bg,[r,g,b,a=1])=>[r,g,b].map((v,i)=>v*a+(1-a)*bg[i])
const contrast=(a,b)=>(Math.max(lum(a),lum(b))+.05)/(Math.min(lum(a),lum(b))+.05)
for(const mode of [0,1]){
  const get=k=>rgba(colors[k][mode])
  const bg=get('source')
  const line=over(bg,rgba(['4c555207','d9e1dd0c'][mode]))
  for(const surface of ['source','line','selected','hit','current']){
    const paper=surface==='line'?line:over(line,get(surface))
    const roles=['body','command','math','number','reference','muted','sign']
    const ratios=roles.map(name=>contrast(paper,get(name)))
    console.log(['light','dark'][mode],surface,Math.min(...ratios).toFixed(2),'green',ratios[1].toFixed(2),'iris',ratios[2].toFixed(2))
    assert(Math.min(...ratios)>=4.5,`${surface} ${roles[ratios.indexOf(Math.min(...ratios))]}`)
  }
}
