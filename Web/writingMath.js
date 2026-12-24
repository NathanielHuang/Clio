import {syntaxTree} from '@codemirror/language'
import {StateEffect, StateField} from '@codemirror/state'
import {Decoration, EditorView} from '@codemirror/view'
import {disclosureStateField, isHiddenInDisclosure} from './writingFold.js'
import {DisplayMathWidget} from './writingWidgets.js'
import {proseChange} from './writingRanges.js'

export const setComposingEffect = StateEffect.define()
export const compositionStateField = StateField.define({
  create() { return false },
  update(value, tr) {
    for (const ef of tr.effects) {
      if (ef.is(setComposingEffect)) return !!ef.value
    }
    return value
  }
})

// Rebuild document-wide decorations only when content or visibility changed.
// Selection, measurement and scroll effects are common on every click.
export function writingLayoutChanged(tr) {
  return tr.docChanged || syntaxTree(tr.state) !== syntaxTree(tr.startState) ||
    tr.startState.field(disclosureStateField,false) !== tr.state.field(disclosureStateField,false) ||
    tr.startState.field(compositionStateField,false) !== tr.state.field(compositionStateField,false)
}

// Only reuse block layout when both syntax trees agree on the edited
// paragraph and cover the same part of the document. Never infer block
// heights from the viewport, including during incremental parsing.
const mappedParagraphs = new WeakMap()
export function canMapBlocks(tr) {
  if (!tr.docChanged || tr.effects.length || tr.startState.field(compositionStateField,false)) return false
  if (mappedParagraphs.has(tr)) return mappedParagraphs.get(tr)
  const edit = proseChange(tr)
  let ok = false
  if (edit) {
    const a=syntaxTree(tr.startState), b=syntaxTree(tr.state)
    const prev=a.topNode.childAfter(edit.from-1), next=b.topNode.childAfter(edit.from-1)
    ok = a.length+edit.delta===b.length && prev?.name==='Paragraph' && next?.name==='Paragraph' &&
      prev.from===next.from && prev.to+edit.delta===next.to && prev.to>=edit.to && next.to>=edit.end
  }
  mappedParagraphs.set(tr,ok)
  return ok
}

// Selection must never expand the formula into a source block. The explicit
// equation editor lives outside the scroller, and only the visible widgets
// typeset their contents.
function buildDisplayMathDecos(state) {
  const doc = state.doc
  const decos = []
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== 'DisplayFormula') return
      if (isHiddenInDisclosure(state, node.from)) return false
      const startLine = doc.lineAt(node.from)
      const endLine = doc.lineAt(node.to)
      if (endLine.number <= startLine.number) return false
      const bodyFrom = Math.min(doc.length, startLine.to + 1)
      const bodyTo = Math.max(bodyFrom, endLine.from - 1)
      const tex = bodyTo >= bodyFrom ? doc.sliceString(bodyFrom, bodyTo) : ''
      decos.push(Decoration.replace({
        widget: new DisplayMathWidget(tex, node.from, bodyFrom),
        block: true
      }).range(node.from, node.to))
      return false
    }
  })
  return Decoration.set(decos, true)
}

export const mathBlockField = StateField.define({
  create: buildDisplayMathDecos,
  update(value, tr) {
    if (tr.state.field(compositionStateField, false))
      return tr.docChanged ? value.map(tr.changes) : value
    if (!writingLayoutChanged(tr)) return value
    if (canMapBlocks(tr)) return value.map(tr.changes)
    return buildDisplayMathDecos(tr.state)
  },
  provide: field => [
    EditorView.decorations.from(field),
    EditorView.atomicRanges.of(view => view.state.field(field))
  ]
})
