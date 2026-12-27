import assert from 'node:assert/strict'
import {readFileSync} from 'node:fs'
import {renderBlocks} from '../Web/markdown.js'
import {scrollMap,texScrollMap} from '../Web/scroll.js'
import {texCompletionSource,definition} from '../Web/texComplete.js'

for(const points of [
  [], [[0.18,0.27],[0.21,0.27],[0.23,0.15],[0.49,0.61],[0.98,0.98]],
  [[NaN,0.5],[0.1,Infinity],[0.4,0.1],[0.41,0.6],[0.8,0.9]],
  Array.from({length:1024},(_,i)=>[i/1024,(i/1024)**1.4])
]) {
  const map=scrollMap(points)
  assert.equal(map(-1),0)
  assert.equal(map(2,true),1)
  let last=-1
  for(let i=0;i<=10000;i++) {
    const p=i/10000,y=map(p)
    assert.ok(y>last && y<=1)
    assert.ok(Math.abs(map(y,true)-p)<1e-6)
    last=y
  }
}
assert.equal(scrollMap([[0.35,0.5]])(0.35),0.5)
console.log('双向滚动曲线单调性、往返位置和异常锚点验证通过。')

// The source and PDF viewports show different fractions of the document.
// A deferred figure on line 2 must not push lines 3 and 4 down with it.
{
  const lines=[null,{top:390,height:20},{top:490,height:20},{top:590,height:20},
    {top:790,height:20},{top:900,height:200}]
  const points=[[1,.26],[2,.89],[3,.42],[4,.58],[5,.7,.25],[5,.78,.75]]
  const {map}=texScrollMap({points,range:[0,1],ratio:.2},1000,400,n=>lines[n])
  for(const [x,y] of [[0,0],[.2,.2],[.4,.4],[.6,.6],[.75,.75],[.85,.85],[1,1]]) {
    assert(Math.abs(map(x)-y)<1e-6)
    assert(Math.abs(map(y,true)-x)<1e-6)
  }
  const short=texScrollMap({points:[],range:[.5,.6],ratio:.2},1000,400)
  assert.equal(short.start,short.end)
  assert(Math.abs(short.start-.5625)<1e-6)
  const gap=texScrollMap({points:[[1,.2],[2,.25],[3,.68],[4,.78]],range:[0,1],ratio:.2},
    1000,400,n=>lines[n]).map
  for(let i=0;i<1000;i++) {
    const y=gap(i/1000)
    assert(gap((i+1)/1000)>y && gap((i+1)/1000)-y<.006)
    assert(Math.abs(gap(y,true)-i/1000)<1e-6)
  }
}
console.log('TeX双向中心对齐、延后排版的浮动图、长行折行和短子文件定位验证通过。')

const html=s=>renderBlocks(s).join('\n')
const countMath=markup=>markup.match(/class="katex"/g)?.length ?? 0

const demo=html(readFileSync(new URL('../Examples/阅读笔记.md',import.meta.url),'utf8'))
assert.equal(countMath(demo),2)
assert.match(demo,/<table data-line="15">/)
assert.match(demo,/<li data-line="24">/)
assert.match(demo,/<blockquote data-line="5">/)
assert.equal(countMath(html(String.raw`圆柱直径记作$D$，公式\(F_y = C_p \rho U_\infty^2\)在同一行。

\[
\frac{1}{2}\rho U^2
\]

$$
C_p = \frac{p-p_\infty}{\frac{1}{2}\rho U^2}
$$`)),4)
assert.equal(countMath(html('文字\u0060$D$\u0060和\\$5\n\n~~~tex\n$D$\n~~~')),0)
assert.equal(countMath(html('这里有一个未闭合的公式$\\alpha')),0)
assert.equal(countMath(html('价格 $a 与 `b$` 结束')),0)
assert.equal(countMath(html('$$a \\$ b$$ 后文')),1)
assert.doesNotMatch(html('[bad](vbscript:alert.pdf#page=1)'),/href="vbscript:/)
assert.doesNotMatch(html('[bad](javascript:alert.pdf#page=1)'),/href="javascript:/)
assert.doesNotMatch(html('[bad](data:text/html.pdf#page=1)'),/href="data:/)
assert.match(html('[ok](./dir/a:b.pdf#page=2)'),/href="\.\/dir\/a:b\.pdf#page=2"/)
assert.match(html('[图1](file:///example/a%20b.pdf#page=22)'),/href="file:\/\/\/example\/a%20b\.pdf#page=22"/)
assert.match(html('[圆柱绕流 p.2](圆柱绕流.pdf#page=2)'),/href=".*#page=2"/)
assert.match(html('![Fig. 2](figs/example.png)'),/src="clio-asset:\/\/local\/figs\/example\.png"/)
assert.doesNotMatch(html('![external](https://example.org/p.png)\n\n<script>1</script>'),/<img|<script>/)
assert.match(html('# 方法\n\n# 方法'),/id="clio-方法-1"/)

const disclosure=[
  '<details>','<summary>**出处**与 $x$</summary>','',
  '| 编号 | 注释 |','| :--- | :--- |','| `ID-07` | *说明* |','',
  '- [另见](./相邻章节.md)','','</details>'
].join('\n')
const sections=renderBlocks('## 正文\n\n'+disclosure+'\n## 下一节')
assert.equal(sections.length,3)
assert.match(sections[1],/^<details data-line="3">\s*<summary data-line="4"><strong>出处<\/strong>/)
assert.equal(countMath(sections[1]),1)
assert.match(sections[1],/<table data-line="6">[\s\S]*<tr data-line="8">[\s\S]*<em>说明<\/em>/)
assert.match(sections[1],/<li data-line="10"><a href="\.\/%[0-9A-F%]+\.md">另见<\/a>/)
assert.match(sections[1],/<\/details>$/)
assert.match(sections[2],/data-line="13"/)
const nested=html('<details open><summary>一</summary>\n'+disclosure+'\n</details>')
assert.equal(nested.split('<details ').length,3)
assert.match(nested,/^<details open=""/)
assert.match(nested,/<\/details>\s*<\/details>$/)
assert.doesNotMatch(html('~~~html\n'+disclosure+'\n~~~'),/<details|<summary/)
assert.doesNotMatch(html('    <details>\n    </details>\n\n`<details>`'),/<details/)
assert.doesNotMatch(html('<details>\n<summary>半行</summary>\n\n## 仍可见'),/<details/)
assert.doesNotMatch(html('> <details>\n> 文字\n\n</details>'),/<details/)
assert.doesNotMatch(html('<details onclick="go()">\n<summary>x</summary>\n</details>'),/<details/)
assert.doesNotMatch(html('<details>\n<summary><img onerror=x> [x](javascript:x)</summary>\n<script>x</script>\n</details>'),
  /<img|<script|href="javascript:/)
assert.match(html('<details>\n~~~\n</details>\n~~~\n\n末尾\n</details>'),/&lt;\/details&gt;[\s\S]*末尾<\/p>\s*<\/details>$/)

assert.match(html('[回跳](file:///a.pdf#page=2&rect=1.00,2.00,4.50,5.00)'),/page=2&amp;rect=1.00,2.00/)
assert.equal(countMath(html('$$\nx=1\n\n+y\n$$')),1)
const chapters=Array.from({length:1000},(_,i)=>'## 结果'+(i+1)+'\n\n章节文字。').join('\n\n')
const blocks=renderBlocks(chapters)
assert.equal(blocks.length,2000)
assert.match(blocks.at(-1),/data-line="3999"/)
console.log('Markdown正文、公式、代码、摘录、图片路径和千节文档行号验证通过。')

// A warm editor must produce exactly the same markup as a fresh document,
// particularly when an edit changes a definition away from the affected line.
let prior=new Map()
const content='## 方法\n\n- $x+1$\n- [引用][id]\n\n**重点**  https://example.org\n\n![例图](fig.png)\n\n## 方法'
for(const s of [
  disclosure, '\n\n'+disclosure, disclosure.replace('ID-07','ID-08'),disclosure.slice(0,-1),disclosure,
  content,content+'\n\n[id]: ./left.pdf',content+'\n\n[id]: ./right.pdf',
  content,content.replace('重点','结论'),'> 说明\n>\n> $$\n> a = b\n> $$\n\n'+content,
  '~~~js\n'+content, '~~~js\n'+content+'\n~~~',content,
  '| A | B |\n|---|---|\n| $x+1$ | \u0060a\u0060 |',content,
  '<img src=x onerror=f()> [x](javascript:alert(1))','<img src=x onerror=f()> [x](javascript:alert(1))'
]) {
  const next=new Map()
  const incremental=renderBlocks(s,{prior,next})
  assert.deepEqual(incremental,renderBlocks(s))
  assert.doesNotMatch(incremental.join(''),/<img src=x|href="javascript:/)
  prior=next
}
console.log('增量预览与完整解析的跨段链接、嵌套公式、列表、表格和代码围栏一致。')

const index={
  labels:[
    {key:'fig:flow',file:'main.tex',line:57,context:'均匀来流下的流线示意图'},
    {key:'sec:pressure',file:'main.tex',line:64,context:'表面压力分布'}
  ],
  cites:[
    {key:'euler1755',author:'Euler',year:'1755',title:'Principes generaux',file:'refs.bib'},
    {key:'stokes1845',author:'Stokes',year:'1845',title:'Internal Friction',file:'refs.bib'}
  ]
}
index.files=['part.tex','refs.bib']
assert.equal(definition('\\eqref{sec:pressure}',9,index)?.line,64)
assert.equal(definition('\\hyperref[sec:pressure]{Section 1}',14,index)?.line,64)
assert.equal(definition('\\input{part}',9,index)?.file,'part.tex')
assert.equal(definition('\\cite{euler1755,stokes1845}',19,index)?.key,'stokes1845')
const complete=texCompletionSource(()=>index)
const ctx=text=>({pos:text.length,state:{doc:{lineAt:()=>({from:0,text})}}})
assert.equal(complete(ctx('\\input{pa')).options[0].label,'part.tex')
const bibList=complete(ctx('\\bibliography{refs,re'))
assert.equal(bibList.from,19)
assert.equal(bibList.options[0].label,'refs')
const addBibAfter=complete(ctx('\\bibliography{refs} \\addbibresource{re'))
assert.equal(addBibAfter.options[0].label,'refs.bib')
const citeHit=complete(ctx('\\cite{eu'))
assert.equal(citeHit.from,6)
assert.ok(citeHit.options.some(o=>o.label==='euler1755'))
const multiCite=complete(ctx('\\cite{euler1755, st'))
assert.equal(multiCite.from,17)
assert.ok(multiCite.options.some(o=>o.label==='stokes1845'))
const refHit=complete(ctx('\\ref{fig:'))
assert.equal(refHit.from,5)
assert.ok(refHit.options.some(o=>o.label==='fig:flow'))
const eqrefHit=complete(ctx('\\eqref{sec:'))
assert.equal(eqrefHit.from,7)
assert.ok(eqrefHit.options.some(o=>o.label==='sec:pressure'))
const hyperHit=complete(ctx('\\hyperref[sec:'))
assert.equal(hyperHit.from,10)
assert.ok(hyperHit.options.some(o=>o.label==='sec:pressure'))
assert.equal(complete(ctx('Here is plain prose without commands')),null)
console.log('TeX \\cite、\\ref 和 \\hyperref 自动补全匹配验证通过。')
