import {StateEffect, StateField} from '@codemirror/state'
import {Decoration, EditorView} from '@codemirror/view'
import {findDisclosures, proseChange} from './writingRanges.js'
import {SummaryWidget} from './writingWidgets.js'

export const restoreDisclosureEffect = StateEffect.define()
export const toggleDisclosureEffect = StateEffect.define()
export const revealDisclosureEffect = StateEffect.define()
export const editDisclosureRawEffect = StateEffect.define()

function layout(disclosures, openSet, rawEditPos, mapped = null) {
  const decos = []
  const hidden = []
  const closeLineDeco = Decoration.line({class: 'cm-md-details-close'})

  // Paired disclosures are sorted by start. A closed parent covers all
  // descendants until its end. The remaining intervals never overlap.
  for (const d of disclosures) {
    if (hidden.length && hidden[hidden.length-1].closeTo >= d.openFrom) continue
    const isOpen = openSet.has(d.openFrom)
    if (!isOpen) hidden.push(d)
    if (mapped) continue
    const editingRaw = rawEditPos != null && rawEditPos >= d.openFrom && rawEditPos <= d.summaryLineTo
    const onToggle = (view, pos) => view.dispatch({effects: toggleDisclosureEffect.of(pos)})
    const onEditRaw = (view, openFrom, _sFrom, sTo) => {
      view.focus()
      view.dispatch({
        effects: editDisclosureRawEffect.of(openFrom),
        selection: {anchor: Math.min(view.state.doc.length, sTo)}
      })
    }
    if (!isOpen && !editingRaw) {
      decos.push(Decoration.replace({
        widget: new SummaryWidget(d.summary, false, d.openFrom, d.summaryLineFrom, d.summaryLineTo, onToggle, onEditRaw),
        block: true
      }).range(d.openFrom, d.closeTo))
    } else if (isOpen && !editingRaw) {
      decos.push(Decoration.replace({
        widget: new SummaryWidget(d.summary, true, d.openFrom, d.summaryLineFrom, d.summaryLineTo, onToggle, onEditRaw),
        block: true
      }).range(d.openFrom, d.summaryLineTo))
      decos.push(closeLineDeco.range(d.closeFrom))
    } else if (isOpen && editingRaw) {
      decos.push(closeLineDeco.range(d.closeFrom))
    }
  }
  return {disclosures,openSet,rawEditPos,hidden,decos:mapped ?? Decoration.set(decos,true)}
}

export const disclosureStateField = StateField.define({
  create(state) {
    const disclosures = findDisclosures(state.doc)
    const openSet = new Set(disclosures.filter(d => d.defaultOpen).map(d => d.openFrom))
    return layout(disclosures,openSet,null)
  },
  update(value, tr) {
    let {disclosures, openSet, rawEditPos} = value
    let changed = false
    if (tr.docChanged) {
      const edit = proseChange(tr)
      if (edit && rawEditPos == null && !tr.effects.length) {
        const {to,delta} = edit
        if (!delta || !disclosures.length) return value
        const shift = pos => pos < to ? pos : pos + delta
        const moved = disclosures.map(d => d.closeTo < to ? d : {
          ...d, openFrom:shift(d.openFrom),openTo:shift(d.openTo),
          summaryLineFrom:shift(d.summaryLineFrom),summaryLineTo:shift(d.summaryLineTo),
          closeFrom:shift(d.closeFrom),closeTo:shift(d.closeTo)
        })
        return layout(moved,new Set(Array.from(openSet,shift)),null,value.decos.map(tr.changes))
      }
      const mapped = new Set()
      for (const pos of openSet) mapped.add(tr.changes.mapPos(pos, 1))
      openSet = mapped
      rawEditPos = rawEditPos != null ? tr.changes.mapPos(rawEditPos, 1) : null
      disclosures = findDisclosures(tr.state.doc)
      changed = true
    }
    for (const ef of tr.effects) {
      if (ef.is(restoreDisclosureEffect)) {
        const next = new Set(openSet)
        for (const d of disclosures) {
          const line = tr.state.doc.lineAt(d.openFrom).number
          if (ef.value.has(line)) {
            if (ef.value.get(line)) next.add(d.openFrom)
            else next.delete(d.openFrom)
          }
        }
        openSet = next
        changed = true
      } else if (ef.is(toggleDisclosureEffect)) {
        const next = new Set(openSet)
        if (next.has(ef.value)) next.delete(ef.value)
        else next.add(ef.value)
        openSet = next
        changed = true
      } else if (ef.is(revealDisclosureEffect)) {
        const target = ef.value
        const next = new Set(openSet)
        for (const d of disclosures) {
          if (d.openFrom <= target && d.closeTo >= target && !next.has(d.openFrom)) {
            next.add(d.openFrom)
            changed = true
          }
        }
        if (changed) openSet = next
      } else if (ef.is(editDisclosureRawEffect)) {
        rawEditPos = ef.value
        const next = new Set(openSet)
        next.add(ef.value)
        openSet = next
        changed = true
      }
    }
    if (rawEditPos != null && tr.selection) {
      const d = disclosures.find(item => item.openFrom === rawEditPos)
      const head = tr.state.selection.main.head
      if (!d || head < d.openFrom || head > d.summaryLineTo) {
        rawEditPos = null
        changed = true
      }
    }
    if (!changed) return value
    return layout(disclosures,openSet,rawEditPos)
  },
  provide: f => EditorView.decorations.from(f, v => v.decos)
})

export function isHiddenInDisclosure(state, pos) {
  const field = state.field(disclosureStateField, false)
  if (!field) return false
  const hidden = field.hidden
  let lo=0, hi=hidden.length
  while (lo<hi) {
    const mid=(lo+hi)>>>1
    if (hidden[mid].closeTo < pos) lo=mid+1
    else hi=mid
  }
  return lo<hidden.length && hidden[lo].openFrom<=pos
}
