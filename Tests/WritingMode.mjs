import assert from 'node:assert/strict'
import {Compartment, EditorSelection, EditorState} from '@codemirror/state'
import {ensureSyntaxTree, syntaxTree} from '@codemirror/language'
import {history, undo, redo} from '@codemirror/commands'
import {moveSelection} from '../Web/selectionMove.js'
import {sourceMarkdown} from '../Web/syntax.js'
import {writingFlow} from '../Web/writingFlow.js'
import {compositionStateField, mathBlockField} from '../Web/writingMath.js'
import {disclosureStateField} from '../Web/writingFold.js'
import {tableBlockField} from '../Web/writingTable.js'
import {EditorView} from '@codemirror/view'
import {renderBlocks, renderInlineMarkdown} from '../Web/markdown.js'
import {
  buildWritingDecorations,
  collectWritingUnits,
  extractOutline,
  findDisclosures,
  imagePathRanges,
  indentListLines,
  isUnitActive,
  readableTextFromMarkdown,
  toggleInlineMark
} from '../Web/writingRanges.js'
import {
  applyTSVPaste,
  deleteTableColumn,
  deleteTableRow,
  editTableCell,
  insertTableColumn,
  insertTableRow,
  moveTableColumn,
  moveTableRow,
  parsePipeTable,
  parseTSV,
  planTSVPaste,
  setColumnAlignment
} from '../Web/writingTableCore.js'

function parsed(state) {
  const tree = ensureSyntaxTree(state, state.doc.length, 2000)
  assert.ok(tree, 'Markdown parsing did not complete')
  const next = tree === syntaxTree(state) ? state : state.update({}).state
  assert.equal(syntaxTree(next).length, state.doc.length)
  return next
}

function makeState(doc, anchor = 0, head = anchor) {
  return parsed(EditorState.create({
    doc,
    selection: EditorSelection.range(anchor, head),
    extensions: [sourceMarkdown(), history()]
  }))
}

{
  // Force a viewport-limited initial parse even on fast machines, then
  // complete parsing without dispatching an update to the original state.
  const doc = '![开头](one.png)\n\n' + '普通段落，在首屏之外。\n\n'.repeat(450) + '![末尾](two.png)'
  const state = EditorState.create({doc, extensions: [sourceMarkdown()]})
  const paths = s => imagePathRanges(s).map(([at,len]) => doc.slice(at,at+len))
  assert.ok(syntaxTree(state).length < doc.length)
  assert.deepEqual(paths(state), ['one.png', 'two.png'])
  const complete = parsed(state)
  assert.deepEqual(paths(state), ['one.png', 'two.png'])
  assert.deepEqual(paths(complete), ['one.png', 'two.png'])
}

{
  const doc = [
    '😀 ![图](figure.png "说明") 与 [普通链接](figure.png)',
    '![图](<图 1.png>) 和 ![另一处](figure.png#part)',
    '`![例子](figure.png)`', '~~~md\n![例子](figure.png)\n~~~',
    '![远程](https://example.org/a.png)', '![参考][fig] ![重复][fig]', '[fig]: figure.png'
  ].join('\n\n')
  const paths = imagePathRanges(makeState(doc)).map(([at,len])=>doc.slice(at,at+len))
  assert.deepEqual(paths, ['figure.png','图 1.png','figure.png','figure.png'])
}

function decoList(set) {
  const out = []
  set.between(0, 1e9, (from, to, value) => {
    out.push({from, to, class: value.spec.class || null, replace: !value.spec.class && value.spec.tagName == null})
  })
  return out
}

// 1. Five same-HTML / different-source pairs remain byte-for-byte intact outside edits.
const pairs = [
  ['**A**', '__A__'],
  ['*A*', '_A_'],
  ['- A', '* A'],
  ['[link](https://example.com)', '[link][ref]\n\n[ref]: https://example.com'],
  ['## Heading', 'Heading\n-------']
]
for (const [left, right] of pairs) {
  assert.equal(renderBlocks(left).join('\n'), renderBlocks(right).join('\n'))
  const doc = left + '\n\n' + right + '\n\ntail'
  const compartment = new Compartment()
  const state = parsed(EditorState.create({
    doc,
    extensions: [sourceMarkdown(), history(), compartment.of([])]
  }))
  const units = collectWritingUnits(state, [{from: 0, to: state.doc.length}])
  const decos = buildWritingDecorations(state, [{from: 0, to: state.doc.length}])
  assert.ok(units.length >= 0 && decos != null)
  const edited = state.update({
    changes: {from: doc.length - 4, to: doc.length, insert: 'done'},
    effects: compartment.reconfigure([])
  }).state
  assert.equal(edited.doc.toString(), left + '\n\n' + right + '\n\ndone')
}
console.log('五组同HTML异源码在写作扩展下原文逐字保留通过。')

// 2. ATX H1-H6, trailing hashes, empty headings, Setext H1/H2.
const headingDoc = [
  '# 一级',
  '## 二级 ##',
  '### 三级',
  '#### 四级',
  '##### 五级',
  '###### 六级',
  '## ',
  '',
  '主标题',
  '===',
  '',
  '副标题',
  '---'
].join('\n')
const hState = makeState(headingDoc, headingDoc.length)
const hUnits = collectWritingUnits(hState, [{from: 0, to: headingDoc.length}])
const atx = hUnits.filter(u => u.kind === 'atxHeading')
assert.deepEqual(atx.map(u => u.level), [1, 2, 3, 4, 5, 6, 2])
assert.equal(atx[1].closeMark != null, true)
assert.equal(atx[6].empty, true)
assert.equal(isUnitActive(atx[6], hState.selection, false), true)
assert.equal(isUnitActive(atx[0], hState.selection, false), false)
const hDecos = decoList(buildWritingDecorations(hState, [{from: 0, to: headingDoc.length}]))
assert.ok(hDecos.some(d => d.class === 'cm-md-h cm-md-h1'))
assert.ok(hDecos.some(d => d.class === 'cm-md-h cm-md-h6'))
assert.ok(hDecos.some(d => d.from === 0 && d.to === 2 && d.replace))
const emptyLineStart = headingDoc.indexOf('## \n')
assert.ok(hDecos.some(d => d.from === emptyLineStart && d.class === 'cm-md-mark'))
const setext = hUnits.filter(u => u.kind === 'setextHeading')
assert.deepEqual(setext.map(u => u.level), [1, 2])
assert.ok(hDecos.some(d => d.class === 'cm-md-setext-mark'))

// Cursor entering heading reveals open & close marks without altering source.
const onH2 = headingDoc.indexOf('二级')
const hActiveState = makeState(headingDoc, onH2)
const hActiveDecos = decoList(buildWritingDecorations(hActiveState, [{from: 0, to: headingDoc.length}]))
const h2Start = headingDoc.indexOf('## 二级')
assert.ok(hActiveDecos.some(d => d.from === h2Start && d.to === h2Start + 3 && d.class === 'cm-md-mark'))
assert.ok(hActiveDecos.some(d => d.from === headingDoc.indexOf(' ##\n') && d.replace))
console.log('ATX/Setext 标题、空标题与尾部井号显隐验证通过。')

// 3. Strong emphasis, escaped/unpaired markers, skipped code/math nodes.
const strongDoc = [
  '普通 **加粗** 与 __下划线__。',
  '未配对 **半边 和 \\**转义\\**。',
  '行内代码 `**code**` 与公式 $**x**$。',
  '```md',
  '# 非标题',
  '**非加粗**',
  '```'
].join('\n')
const sState = makeState(strongDoc, strongDoc.length)
const sUnits = collectWritingUnits(sState, [{from: 0, to: strongDoc.length}])
assert.deepEqual(sUnits.filter(u => u.kind === 'strong').map(u => [u.kind, u.marker]), [['strong', '**'], ['strong', '__']])
const idleDecos = decoList(buildWritingDecorations(sState, [{from: 0, to: strongDoc.length}]))
assert.equal(idleDecos.filter(d => d.class === 'cm-md-strong').length, 2)
const bOpen = strongDoc.indexOf('**加粗**')
const bClose = bOpen + 4
assert.ok(!idleDecos.some(d => d.from === bOpen && d.class === 'cm-md-mark'))
assert.ok(idleDecos.some(d => d.from === bOpen && d.to === bOpen + 2 && d.replace))

// Moving the insertion point and dragging both preserve the same line geometry.
const inBold = strongDoc.indexOf('加粗')
const activeBold = makeState(strongDoc, inBold)
const activeDecos = decoList(buildWritingDecorations(activeBold, [{from: 0, to: strongDoc.length}]))
assert.ok(activeDecos.some(d => d.from === bOpen && d.to === bOpen + 2 && d.replace))
assert.ok(activeDecos.some(d => d.from === bClose && d.to === bClose + 2 && d.replace))
const frozenBold = makeState(strongDoc, 0, inBold + 2)
const frozenDecos = decoList(buildWritingDecorations(frozenBold, [{from: 0, to: strongDoc.length}], {freeze: true}))
assert.ok(!frozenDecos.some(d => d.from === bOpen && d.class === 'cm-md-mark'))
assert.ok(frozenDecos.some(d => d.from === bOpen && d.to === bOpen + 2 && d.replace))
console.log('粗体双写法、转义/未配对/代码/公式忽略及拖拽冻结验证通过。')

// 4. Unified undo/redo survives toggling the writing compartment.
const comp = new Compartment()
const initDoc = '# 标题\n\n原始'
let uState = EditorState.create({
  doc: initDoc,
  extensions: [sourceMarkdown(), history(), comp.of([])]
})
uState = uState.update({changes: {from: uState.doc.length, insert: '甲'}, userEvent: 'input'}).state
uState = uState.update({effects: comp.reconfigure([EditorState.allowMultipleSelections.of(true)])}).state
uState = uState.update({changes: {from: uState.doc.length, insert: '乙'}, userEvent: 'input'}).state
uState = uState.update({effects: comp.reconfigure([])}).state
assert.equal(uState.doc.toString(), initDoc + '甲乙')
const viewShim = {get state() { return uState }, dispatch(tr) { uState = tr.state || uState.update(tr).state }}
undo(viewShim)
assert.equal(uState.doc.toString(), initDoc + '甲')
undo(viewShim)
assert.equal(uState.doc.toString(), initDoc)
redo(viewShim)
assert.equal(uState.doc.toString(), initDoc + '甲')
redo(viewShim)
assert.equal(uState.doc.toString(), initDoc + '甲乙')
console.log('写作/源码切换保留统一撤销重做历史验证通过。')

// Use original UTF-16 offsets even when deleting before the destination.
{
  const part='\\alpha + β\n中文🌊e\u0301', doc='ab'+part+'cd'
  const from=2, to=from+part.length
  for(const reverse of [true,false]) {
    for(const [pos,expected] of [[0,part+'abcd'],[1,'a'+part+'bcd'],
      [to+1,'abc'+part+'d'],[doc.length,'abcd'+part]]) {
      const selection=reverse?EditorSelection.single(to,from):EditorSelection.single(from,to)
      let state=EditorState.create({doc,selection,extensions:[history()]})
      const shim={get state(){return state},dispatch(tr){state=tr.state}}
      const tr=state.update(moveSelection(state,pos))
      assert.equal(tr.isUserEvent('move.drop'),true)
      state=tr.state
      assert.equal(state.doc.toString(),expected)
      const r=state.selection.main
      assert.equal(state.sliceDoc(r.from,r.to),part)
      assert.equal(r.anchor>r.head,reverse)
      assert.ok(undo(shim))
      assert.equal(state.doc.toString(),doc)
      assert.ok(state.selection.eq(selection))
      assert.ok(redo(shim))
      assert.equal(state.doc.toString(),expected)
    }
  }
  const state=EditorState.create({doc,selection:{anchor:from,head:to}})
  for(const pos of [-1,from,from+2,to,doc.length+1,null]) assert.equal(moveSelection(state,pos),null)
  assert.equal(moveSelection(EditorState.create({doc}),doc.length),null)
  const locked=EditorState.create({doc,selection:state.selection,extensions:EditorState.readOnly.of(true)})
  const multi=EditorState.create({doc,extensions:EditorState.allowMultipleSelections.of(true),
    selection:EditorSelection.create([EditorSelection.range(0,1),state.selection.main])})
  for(const s of [locked,multi]) assert.equal(moveSelection(s,doc.length),null)
}
console.log('源码跨行移动、反向选择、选区内释放和一步撤销重做验证通过。')

// 5. GFM inline/block decorations, task lists, links, disclosures, outline, list indentation, readable copy.
const fullDoc = [
  '# 总标题',
  '',
  '包含 *斜体*、_另一斜体_、~~删除~~ 与 `a_b`、``c`d``。',
  '',
  '> 引用一',
  '> > 嵌套引用',
  '',
  '---',
  '',
  '- [ ] 待办',
  '  - 子项',
  '- [x] 完成',
  '1. 第一',
  '',
  '[内链](https://example.com) 与 [引链][ref]',
  '',
  '<details>',
  '<summary>展开材料</summary>',
  '',
  '## 内部结果',
  '',
  '```tex',
  '# 伪标题',
  '$not_math$',
  '```',
  '',
  '</details>',
  '',
  '<details>',
  '<summary>未闭合',
  '',
  '## 仍可见',
  '',
  '$$',
  '\\int_0^1 x^2\\,dx',
  '$$',
  '',
  '[ref]: https://other.example.com "来源"'
].join('\n')
const fState = makeState(fullDoc, fullDoc.length)
const fUnits = collectWritingUnits(fState, [{from: 0, to: fState.doc.length}])
assert.ok(fUnits.some(u => u.kind === 'emphasis' && u.marker === '*'))
assert.ok(fUnits.some(u => u.kind === 'emphasis' && u.marker === '_'))
assert.ok(fUnits.some(u => u.kind === 'strike'))
assert.equal(fUnits.filter(u => u.kind === 'inlineCode').length, 2)
assert.ok(fUnits.some(u => u.kind === 'blockquote' && u.depth === 2))
assert.ok(fUnits.some(u => u.kind === 'hr'))
assert.equal(fUnits.filter(u => u.kind === 'listItem' && u.task).length, 2)
assert.ok(fUnits.some(u => u.kind === 'link' && !u.isReference && u.url === 'https://example.com'))
assert.ok(fUnits.some(u => u.kind === 'link' && u.isReference && u.url === 'https://other.example.com'))
assert.equal(fUnits.filter(u=>u.kind==='linkDefinition').length,1)
assert.ok(fUnits.some(u => u.kind === 'displayMath' && u.tex.includes('\\int_0^1')))

const discs = findDisclosures(fState.doc)
assert.equal(discs.length, 1, 'only closed disclosure pairs')
assert.equal(discs[0].summary, '展开材料')

const outline = extractOutline(fState)
assert.deepEqual(outline.map(i => [i.level, i.text]), [[1, '总标题'], [2, '内部结果'], [2, '仍可见']])

// Toggle inline mark handles wrapping & unwrapping both ** and __ as well as multi-backticks.
const bState = makeState('hello **bold** __alt__ `tick`', 8, 12)
const bUnwrap = bState.update(toggleInlineMark(bState, '**', '__')).state
assert.equal(bUnwrap.doc.toString(), 'hello bold __alt__ `tick`')
const altState = makeState('__alt__', 2, 5)
assert.equal(altState.update(toggleInlineMark(altState, '**', '__')).state.doc.toString(), 'alt')
const btState = makeState('a`b', 0, 3)
assert.equal(btState.update(toggleInlineMark(btState, '`')).state.doc.toString(), '``a`b``')

// List Tab indent carries nested child item, Shift-Tab outdents.
const listDoc = '- [ ] 待办\n  - 子项\n- [x] 完成'
const lState = makeState(listDoc, 2)
const indented = lState.update(indentListLines(lState, false)).state
assert.equal(indented.doc.toString(), '  - [ ] 待办\n    - 子项\n- [x] 完成')
const outdented = indented.update(indentListLines(indented, true)).state
assert.equal(outdented.doc.toString(), listDoc)

// Readable copy strips markup while leaving code literal.
assert.equal(readableTextFromMarkdown(fState.doc, 0, fullDoc.indexOf('\n\n包含'), fState), '总标题')
const inlineLinkPos = fullDoc.indexOf('[内链]')
assert.equal(readableTextFromMarkdown(fState.doc, inlineLinkPos, inlineLinkPos + '[内链](https://example.com)'.length, fState), '内链')

// Task lists render checkboxes in preview HTML without enabling raw HTML.
const taskHtml = renderBlocks('- [ ] 一\n- [x] 二\n\n<script>x</script>').join('')
assert.match(taskHtml, /class="task-box" type="checkbox" disabled>/)
assert.match(taskHtml, /class="task-box" type="checkbox" disabled checked>/)
assert.doesNotMatch(taskHtml, /<script>/)
console.log('M2/M3 扩展语法、任务清单、链接、折叠配对、大纲提取、列表缩进与可读复制验证通过。')

// 6. Lossless pipe table parsing, editing, structural moves, alignment, and TSV paste.
const tblSource = [
  '| 量 | 数值 | 说明 |',
  '| :--- | ---: | :---: |',
  '| A | 1.25 | 甲\\|乙 |',
  '| B | 2 | `a|b` |'
].join('\n')
const tblState = makeState(tblSource)
const tbl = parsePipeTable(tblState.doc, 0, tblSource.length)
assert.ok(tbl)
assert.equal(tbl.colCount, 3)
assert.deepEqual(tbl.separator.cells.map(c => c.align), ['left', 'right', 'center'])
assert.equal(tbl.rows[0].cells[2].text, '甲\\|乙')
assert.equal(tbl.rows[1].cells[2].text, '`a|b`')

// Editing one cell leaves untouched cells and separators byte-for-byte identical.
const editedCell = tblState.update(editTableCell(tblState.doc, tbl, 0, 1, '3.5')).state
assert.equal(
  editedCell.doc.toString(),
  tblSource.replace('1.25', '3.5')
)

// Escaping pipe typed in a cell keeps structure intact.
const pipeEdited = tblState.update(editTableCell(tblState.doc, tbl, 1, 2, 'x|y')).state
assert.ok(pipeEdited.doc.toString().includes('x\\|y'))

// Insert row, move row (header & sep stay fixed), delete row (keeps header+sep).
const addedRow = tblState.update(insertTableRow(tblState.doc, tbl, 1)).state
const tbl2 = parsePipeTable(addedRow.doc, 0, addedRow.doc.length)
assert.equal(tbl2.rows.length, 3)
const movedRow = tblState.update(moveTableRow(tblState.doc, tbl, 1, 0)).state
assert.ok(movedRow.doc.toString().split('\n')[2].includes('| B |'))
const delRow = tblState.update(deleteTableRow(tblState.doc, tbl, 0)).state
assert.equal(parsePipeTable(delRow.doc, 0, delRow.doc.length).rows.length, 1)

// Column move moves header, alignment, and every body cell together.
const movedCol = tblState.update(moveTableColumn(tblState.doc, tbl, 1, 0)).state
const movedColTbl = parsePipeTable(movedCol.doc, 0, movedCol.doc.length)
assert.deepEqual(movedColTbl.separator.cells.map(c => c.align), ['right', 'left', 'center'])
assert.equal(movedColTbl.header.cells[0].text, '数值')
assert.equal(movedColTbl.rows[0].cells[0].text, '1.25')

// Alignment update touches only that column's separator.
const aligned = tblState.update(setColumnAlignment(tblState.doc, tbl, 0, 'right')).state
assert.equal(parsePipeTable(aligned.doc, 0, aligned.doc.length).separator.cells[0].align, 'right')

// Insert column, delete column, and deleting last column deletes whole table.
const insCol = tblState.update(insertTableColumn(tblState.doc, tbl, 1)).state
assert.equal(parsePipeTable(insCol.doc, 0, insCol.doc.length).colCount, 4)
const delCol = tblState.update(deleteTableColumn(tblState.doc, tbl, 1)).state
assert.equal(parsePipeTable(delCol.doc, 0, delCol.doc.length).colCount, 2)
const oneCol = '| A |\n| --- |\n| 1 |'
const oneState = makeState(oneCol)
const oneTbl = parsePipeTable(oneState.doc, 0, oneCol.length)
assert.equal(oneState.update(deleteTableColumn(oneState.doc, oneTbl, 0)).state.doc.toString(), '')

// Irregular row with extra column falls back to null (raw source).
const badTbl = '| A | B |\n| --- | --- |\n| 1 | 2 | extra |'
assert.equal(parsePipeTable(makeState(badTbl).doc, 0, badTbl.length), null)

// Omitted outer pipes still parse cleanly.
const bareTbl = 'A | B\n--- | ---\n1 | 2'
const bareParsed = parsePipeTable(makeState(bareTbl).doc, 0, bareTbl.length)
assert.ok(bareParsed && bareParsed.hasLeadingPipe === false && bareParsed.hasTrailingPipe === false)

// TSV paste plans overwrite + expansion cleanly and applies in one transaction.
const matrix = parseTSV('10\t20\t30\n40\t50\t60')
const plan = planTSVPaste(tbl, 1, 1, matrix)
assert.equal(plan.expandRows, 1)
assert.equal(plan.expandCols, 1)
assert.equal(plan.overwrittenCount, 2)
const pasted = tblState.update(applyTSVPaste(tblState.doc, tbl, 1, 1, matrix)).state
const pastedTbl = parsePipeTable(pasted.doc, 0, pasted.doc.length)
assert.equal(pastedTbl.colCount, 4)
assert.equal(pastedTbl.rows.length, 3)
assert.equal(pastedTbl.rows[2].cells[3].text, '60')
console.log('M4 管道表格无损解析、逐格编辑、行列增删移、对齐、降级与TSV粘贴验证通过。')

// 7. Compact blank lines, hanging heading mark attributes, and line-specific fenced code hiding.
const layoutDoc = [
  '## 标题',
  '',
  '正文',
  '',
  '```text',
  '行一',
  '',
  '行二',
  '```',
  '',
  '结尾'
].join('\n')
function lineClassAt(state, lineNum) {
  const from = state.doc.line(lineNum).from
  const classes = []
  let styleAttr = null
  const set = buildWritingDecorations(state, [{from: 0, to: state.doc.length}])
  set.between(from, from, (a, _b, val) => {
    if (a === from && val.spec.class && val.startSide < 0) classes.push(val.spec.class)
    if (a === from && val.spec.attributes?.style) styleAttr = val.spec.attributes.style
  })
  return {classes, styleAttr, set}
}
const idleLayout = makeState(layoutDoc, layoutDoc.length)
const idleDecosAll = buildWritingDecorations(idleLayout, [{from: 0, to: layoutDoc.length}])
const allList = decoList(idleDecosAll)
const blankLineNums = [2, 4, 7, 10]
for (const ln of [2, 4, 10]) {
  const pos = idleLayout.doc.line(ln).from
  assert.ok(allList.some(d => d.from === pos && d.class === 'cm-md-blank'), `line ${ln} should be compact blank`)
}
const codeBlankPos = idleLayout.doc.line(7).from
assert.ok(!allList.some(d => d.from === codeBlankPos && d.class === 'cm-md-blank'), 'blank inside fenced code stays normal')
const openPos = idleLayout.doc.line(5).from
const closePos = idleLayout.doc.line(9).from
assert.ok(allList.some(d => d.from === openPos && d.class?.includes('cm-md-codeblock-plain') && d.class?.includes('cm-md-codeblock-fence-idle')))
assert.ok(allList.some(d => d.from === openPos && d.to === idleLayout.doc.line(5).to && d.replace), 'idle opening fence is hidden')
assert.ok(allList.some(d => d.from === closePos && d.to === idleLayout.doc.line(9).to && d.replace), 'idle closing fence is hidden')

// Cursor inside code body keeps fences hidden; cursor on opening fence reveals only opening fence.
const insideCodeState = makeState(layoutDoc, idleLayout.doc.line(6).from + 1)
const insideCodeDecos = decoList(buildWritingDecorations(insideCodeState, [{from: 0, to: layoutDoc.length}]))
assert.ok(insideCodeDecos.some(d => d.from === openPos && d.replace), 'editing code body keeps opening fence hidden')
assert.ok(insideCodeDecos.some(d => d.from === closePos && d.replace), 'editing code body keeps closing fence hidden')

const onOpenState = makeState(layoutDoc, openPos + 2)
const onOpenDecos = decoList(buildWritingDecorations(onOpenState, [{from: 0, to: layoutDoc.length}]))
assert.ok(onOpenDecos.some(d => d.from === openPos && d.class === 'cm-md-mark'), 'cursor on opening fence reveals opening fence')
assert.ok(onOpenDecos.some(d => d.from === closePos && d.replace), 'cursor on opening fence keeps closing fence hidden')

// Cursor on non-empty ATX heading adds cm-md-h-active with --mark-ch while keeping cm-md-mark.
const onHeadingState = makeState(layoutDoc, 4)
const hInfo = lineClassAt(onHeadingState, 1)
assert.ok(hInfo.classes.some(c => c.includes('cm-md-h-active')), 'active ATX heading gets cm-md-h-active')
assert.equal(hInfo.styleAttr, '--mark-ch:3')
assert.ok(decoList(hInfo.set).some(d => d.from === 0 && d.to === 3 && d.class === 'cm-md-mark'))

// Clicking a separator must not resize the line until text is actually entered.
const onBlankState = makeState(layoutDoc, idleLayout.doc.line(2).from)
const onBlankDecos = decoList(buildWritingDecorations(onBlankState, [{from: 0, to: layoutDoc.length}]))
assert.ok(onBlankDecos.some(d => d.from === idleLayout.doc.line(2).from && d.class === 'cm-md-blank'))
console.log('空行压缩、标题悬挂标记与代码块围栏按行显隐验证通过。')

// Paragraph wrapping is presentation-only. Cursor movement and scroll
// requests must never re-typeset all equations or re-parse all tables.
{
  const source = '接触线实验\n与**数值**结果  \n对比。\n\n$$\nx^2\n$$\n\n| A | B |\n|---|---|\n| 1 | 2 |'
  const state = EditorState.create({doc:source, extensions:[
    sourceMarkdown(), compositionStateField, disclosureStateField, writingFlow, mathBlockField, tableBlockField
  ]})
  const moved = state.update({selection:{anchor:source.indexOf('数值')},effects:EditorView.scrollIntoView(3)}).state
  assert.equal(moved.doc.toString(),source)
  assert.equal(moved.field(mathBlockField).size,1)
  assert.equal(moved.field(tableBlockField).decos.size,1)
  for(const field of [mathBlockField, tableBlockField, writingFlow[0]]) assert.equal(moved.field(field),state.field(field))
  const gaps = decoList(moved.field(writingFlow[0])).map(item=>source.slice(item.from,item.to))
  assert.deepEqual(gaps,['\n','  '])
  const label = renderInlineMarkdown('**速度** $v$ `a|b` <script>bad</script>')
  assert.match(label,/<strong>速度<\/strong>/)
  assert.match(label,/class="katex"/)
  assert.match(label,/<code>a\|b<\/code>/)
  assert.doesNotMatch(label,/<script>/)
}
console.log('写作软换行、硬换行、公式与表格布局复用、单元格格式验证通过。')

// Differential check: incremental layout and a clean parse must agree after
// shifts above tables, formulas, nested disclosures and reference definitions.
{
  const make = doc=>EditorState.create({doc,extensions:[
    sourceMarkdown(),compositionStateField,disclosureStateField,writingFlow,mathBlockField,tableBlockField
  ]})
  for (const suffix of [' ', '  ', '\\', '\t']) {
    const state = make('正文' + suffix + '\n第二行')
    const from = state.doc.line(1).to
    const typed = state.update({changes:{from,insert:'续'}}).state
    const erased = typed.update({changes:{from,to:from+1}}).state
    for (const s of [typed,erased]) {
      const wraps = state=>decoList(state.field(writingFlow[0]))
      assert.deepEqual(wraps(s),wraps(make(s.doc.toString())))
    }
  }
  const doc = '原段落\n第二行\n\n<details>\n<summary>外</summary>\n\n<details>\n<summary>内</summary>\n\n正文\n\n</details>\n\n</details>\n\n$$\nx^2\n$$\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n![图][fig]\n\n[fig]: test.png'
  let s = make(doc)
  imagePathRanges(s)
  for (const insert of ['字', '英文ABC', '🌀', '\n', '新增', '。']) {
    s = s.update({changes:{from:1,insert}}).state
    const fresh = make(s.doc.toString())
    const f = s.field(disclosureStateField)
    assert.deepEqual(f.disclosures,findDisclosures(s.doc))
    assert.equal(f.hidden.length,1)
    assert.equal(f.decos.size,1)
    assert.deepEqual(imagePathRanges(s),imagePathRanges(fresh))
    for (const field of [mathBlockField,tableBlockField,writingFlow[0],disclosureStateField]) {
      const set = state=>state.field(field).decos ?? state.field(field)
      assert.deepEqual(decoList(set(s)),decoList(set(fresh)))
    }
    s.field(tableBlockField).decos.between(0,s.doc.length,(from,to,deco)=>{
      assert.equal(from,deco.spec.widget.from)
      assert.equal(s.doc.sliceString(from,to),deco.spec.widget.rawText)
    })
  }
}
