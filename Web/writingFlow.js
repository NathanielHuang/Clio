import {syntaxTree} from '@codemirror/language'
import {Prec, StateField} from '@codemirror/state'
import {Decoration, EditorView, WidgetType, keymap} from '@codemirror/view'
import {isHiddenInDisclosure} from './writingFold.js'
import {canMapBlocks, compositionStateField, writingLayoutChanged} from './writingMath.js'

// CommonMark joins soft source wraps within a paragraph. Replacing a line
// break changes block height, so it must be a direct, state-backed decoration.
class SoftBreak extends WidgetType {
  eq() { return true }
  toDOM() {
    const space = document.createElement('span')
    space.textContent = ' '
    return space
  }
  ignoreEvent() { return false }
}
const space = Decoration.replace({widget:new SoftBreak()})
const hidden = Decoration.replace({})
function layout(state) {
  const {doc} = state
  const ranges = []
  syntaxTree(state).iterate({
    enter(node) {
      if (['Table','FencedCode','CodeBlock','DisplayFormula','HTMLBlock','InlineCode'].includes(node.name)) return false
      if (node.name !== 'Paragraph' && node.name !== 'Task') return
      const first = doc.lineAt(node.from), last = doc.lineAt(node.to)
      if (first.number === last.number || isHiddenInDisclosure(state,node.from)) return false
      const quote = node.node.parent?.name === 'Blockquote'
      for (let i = first.number; i < last.number; i++) {
        const left = doc.line(i), right = doc.line(i+1)
        const end = left.text.match(/(?: {2,}|(?<!\\)\\)$/)
        if (end) {
          ranges.push(hidden.range(left.to - end[0].length, left.to))
          continue
        }
        const indent = right.text.match(quote ? /^(?:[ \t]*>[ \t]?)*[ \t]*/ : /^[ \t]*/)[0].length
        const start = left.to - (left.text.match(/[ \t]+$/)?.[0].length || 0)
        ranges.push(space.range(start,right.from + indent))
      }
      return false
    }
  })
  return Decoration.set(ranges,true)
}
const flow = StateField.define({
  create:layout,
  update(value, tr) {
    if (tr.state.field(compositionStateField))
      return tr.docChanged ? value.map(tr.changes) : value
    if (!writingLayoutChanged(tr)) return value
    if (canMapBlocks(tr)) return value.map(tr.changes)
    return layout(tr.state)
  },
  provide: field => [
    EditorView.decorations.from(field),
    EditorView.atomicRanges.of(view => view.state.field(field))
  ]
})

// In prose Return starts a paragraph, Shift-Return makes a hard break.
// Leave code, quotes, list continuation and marked text to their own handlers.
function newLine(view, hard) {
  const {state} = view, {from,to} = state.selection.main
  if (view.composing || state.selection.ranges.length !== 1 || from !== to) return false
  const line = state.doc.lineAt(from)
  if (!line.text.trim()) return false
  const block = syntaxTree(state).topNode.childAfter(line.from)
  if (!block || block.name !== 'Paragraph' || block.from > from || block.to < from) return false
  const gap = hard ? '  \n' : '\n\n'
  view.dispatch({changes:{from,to,insert:gap}, selection:{anchor:from+gap.length},
    userEvent:'input.type', scrollIntoView:true})
  return true
}
export const writingFlow = [
  flow,
  Prec.highest(keymap.of([
    {key:'Enter',run:view=>newLine(view,false)},
    {key:'Shift-Enter',run:view=>newLine(view,true)}
  ]))
]
