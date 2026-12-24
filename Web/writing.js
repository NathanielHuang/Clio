import {syntaxTree} from '@codemirror/language'
import {Prec, StateEffect} from '@codemirror/state'
import {EditorView, ViewPlugin, keymap} from '@codemirror/view'
import {
  buildWritingDecorations,
  collectWritingUnits,
  indentListLines,
  readableTextFromMarkdown
} from './writingRanges.js'
import {
  BulletWidget,
  CodeFenceHeaderWidget,
  HRWidget,
  ImageWidget,
  InlineMathWidget,
  TaskCheckboxWidget
} from './writingWidgets.js'
import {disclosureStateField, revealDisclosureEffect} from './writingFold.js'
import {compositionStateField, mathBlockField, setComposingEffect} from './writingMath.js'
import {commitActiveTableDraft, performTableAction, setTableContextHandler, tableBlockField} from './writingTable.js'

import {WritingInspector, inspector} from './writingInspector.js'
import {writingFlow} from './writingFlow.js'

const refreshWritingEffect = StateEffect.define()

export function editObject(view, name) {
  const panel = inspector(view)
  if (!panel) return false
  const {from,to} = view.state.selection.main
  const units = collectWritingUnits(view.state,[{from,to}])
  const type = name === 'insertLink' ? 'link' : name
  const unit = units.find(u => u.kind === type && u.full.from <= from && u.full.to >= to)
  if (type === 'link') panel.link(unit, true)
  else panel.math(unit, type === 'displayMath')
  return true
}

function makeWidgetFactories(callbacks) {
  return {
    hr: () => new HRWidget(),
    bullet: () => new BulletWidget(),
    task: (checked, from, to) => new TaskCheckboxWidget(checked, from, to),
    codeHeader: (info, from, to) => new CodeFenceHeaderWidget(info, from, to),
    inlineMath: (tex, displayMode, from, delimLen) => new InlineMathWidget(tex, displayMode, from, delimLen),
    image: (alt, rawSrc, from, to) => new ImageWidget(alt, rawSrc, from, to, callbacks.onImageContext, callbacks.onImageRelocate)
  }
}

function findFormulaAt(state, pos, block) {
  let found = null
  const want = block ? 'DisplayFormula' : 'Formula'
  syntaxTree(state).iterate({
    from: pos,
    to: pos,
    enter(node) {
      if (node.name === want && node.from <= pos && node.to >= pos) {
        found = {from: node.from, to: node.to, node: node.node}
        return false
      }
    }
  })
  return found
}

function findLinkAt(state, pos) {
  const units = collectWritingUnits(state, [{from: Math.max(0, pos - 2), to: Math.min(state.doc.length, pos + 2)}])
  return units.find(u => u.kind === 'link' && u.textSpan.from <= pos && u.textSpan.to >= pos) || null
}

function createWritingPlugin(callbacks = {}) {
  const widgetFactories = makeWidgetFactories(callbacks)
  return ViewPlugin.fromClass(class {
    constructor(view) {
      this.view = view
      this.dragging = false
      this.didDrag = false
      this.dragStart = null
      this.freezeAfterDrag = false
      this.wasComposing = !!view.composing
      this.destroyed = false
      this.refreshFrame = 0
      this.panel = new WritingInspector(view, callbacks.onDraft)
      this.onFormula = e => {
        const {target, block} = e.detail
        const units = collectWritingUnits(view.state, [{from:target, to:target}])
        const unit = units.find(u => u.kind === (block ? 'displayMath' : 'inlineMath') &&
          u.full.from <= target && u.full.to >= target)
        if (unit) this.panel.math(unit, block, e.target)
      }
      this.decorations = view.composing
        ? buildWritingDecorations(view.state, view.visibleRanges, {freeze: true, widgets: widgetFactories})
        : buildWritingDecorations(view.state, view.visibleRanges, {widgets: widgetFactories})

      this.onMouseDown = e => {
        if (!e.target.closest('.cm-md-image-wrap')) {
          view.dom.querySelector('.cm-md-image-wrap.is-selected')?.classList.remove('is-selected')
        }
        if (e.button === 0) {
          this.dragging = true
          this.didDrag = false
          this.dragStart = {x: e.clientX, y: e.clientY}
          this.freezeAfterDrag = false
        }
      }
      this.onMouseMove = e => {
        if (this.dragging && this.dragStart) {
          if (Math.hypot(e.clientX - this.dragStart.x, e.clientY - this.dragStart.y) > 4) {
            this.didDrag = true
          }
        }
      }
      this.onMouseUp = () => {
        if (!this.dragging) return
        this.dragging = false
        this.freezeAfterDrag = !this.view.state.selection.main.empty
        this.scheduleRefresh()
      }
      this.onBlur = () => {
        if (this.dragging) {
          this.dragging = false
          this.freezeAfterDrag = !this.view.state.selection.main.empty
        }
      }
      this.onClick = e => {
        if (e.button !== 0 || this.didDrag || this.view.composing) return
        const label = e.target.closest?.('.cm-md-link')
        if (!label) return
        const pos = this.view.posAtCoords({x:e.clientX,y:e.clientY})
        const link = pos == null ? null : findLinkAt(this.view.state, pos)
        if (!link) return
        if (e.metaKey) {
          e.preventDefault()
          e.stopPropagation()
          if (link.url) callbacks.onLinkOpen?.(link.url)
          return
        }
        e.preventDefault()
        this.panel.link(link, false, label)
      }
      this.onCompositionStart = () => {
        this.view.dispatch({effects: setComposingEffect.of(true)})
      }
      this.onCompositionEnd = () => {
        this.scheduleRefresh(true)
      }
      this.onCopy = e => {
        if (e.target.closest?.('.cm-md-cell-text')) return
        const sel = this.view.state.selection.main
        if (sel.empty) return
        const readable = readableTextFromMarkdown(this.view.state.doc, sel.from, sel.to, this.view.state)
        e.clipboardData?.setData('text/plain', readable)
        e.preventDefault()
      }
      this.onPaste = e => {
        if (!callbacks.onPasteImage || this.view.composing || e.target.closest?.('.cm-md-cell-text')) return
        const data = e.clipboardData
        if (!data) return
        const hasText = !!(data.getData('text/plain') || '').trim()
        const hasImage = Array.from(data.items || []).some(item => item.type.startsWith('image/'))
        if (hasImage && !hasText) {
          e.preventDefault()
          const sel = this.view.state.selection.main
          callbacks.onPasteImage(sel.from, sel.to)
        }
      }
      this.onContextMenu = e => {
        if (!callbacks.onContextMenu) return
        e.preventDefault()
        const state = this.view.state
        const sel = state.selection.main
        const pos = this.view.posAtCoords({x: e.clientX, y: e.clientY}) ?? sel.head
        const line = state.doc.lineAt(pos).number
        const formula = findFormulaAt(state, pos, false) || findFormulaAt(state, pos, true)
        const formulaTex = formula ? state.doc.sliceString(formula.from, formula.to) : ''
        callbacks.onContextMenu({
          xAt: e.clientX,
          yAt: e.clientY,
          hasSelection: !sel.empty,
          rawSelection: sel.empty ? '' : state.doc.sliceString(sel.from, sel.to),
          readableSelection: sel.empty ? '' : readableTextFromMarkdown(state.doc, sel.from, sel.to, state),
          line,
          offset: pos,
          inFormula: !!formula,
          formulaTex
        })
      }
      view.contentDOM.addEventListener('clio-formula', this.onFormula)
      view.contentDOM.addEventListener('mousedown', this.onMouseDown)
      view.contentDOM.addEventListener('mousemove', this.onMouseMove)
      view.contentDOM.addEventListener('click', this.onClick)
      view.contentDOM.addEventListener('compositionstart', this.onCompositionStart)
      view.contentDOM.addEventListener('compositionend', this.onCompositionEnd)
      view.contentDOM.addEventListener('copy', this.onCopy)
      view.contentDOM.addEventListener('paste', this.onPaste)
      view.contentDOM.addEventListener('contextmenu', this.onContextMenu)
      window.addEventListener('mouseup', this.onMouseUp)
      window.addEventListener('blur', this.onBlur)
    }

    scheduleRefresh(endCompose = false) {
      this.endCompose ||= endCompose
      if (this.destroyed || this.refreshFrame) return
      this.refreshFrame = requestAnimationFrame(() => {
        this.refreshFrame = 0
        if (this.destroyed || this.view.composing) return
        const effects = [refreshWritingEffect.of(null)]
        if (this.endCompose) effects.push(setComposingEffect.of(false))
        this.endCompose = false
        this.view.dispatch({effects})
      })
    }

    update(update) {
      if (update.view.composing) {
        this.wasComposing = true
        if (update.docChanged) this.decorations = this.decorations.map(update.changes)
        return
      }
      const endedComposition = this.wasComposing
      this.wasComposing = false
      if (update.docChanged || update.state.selection.main.empty) {
        this.freezeAfterDrag = false
      }
      if (this.panel.panel && (update.docChanged || update.selectionSet && !this.panel.pending)) {
        this.panel.close(false)
      }
      if (this.dragging) {
        if (update.docChanged) this.decorations = this.decorations.map(update.changes)
        return
      }
      const treeChanged = syntaxTree(update.startState) !== syntaxTree(update.state)
      const explicitRefresh = update.transactions.some(tr =>
        tr.effects.some(ef => ef.is(refreshWritingEffect))
      )
      if (
        update.docChanged || update.selectionSet || update.viewportChanged ||
        treeChanged || endedComposition || explicitRefresh
      ) {
        const freeze = this.freezeAfterDrag && !update.state.selection.main.empty
        this.decorations = buildWritingDecorations(update.state, update.view.visibleRanges, {
          freeze,
          widgets: widgetFactories
        })
      }
    }

    destroy() {
      this.destroyed = true
      if (this.refreshFrame) {
        cancelAnimationFrame(this.refreshFrame)
        this.refreshFrame = 0
      }
      this.panel.dispose()
      this.view.contentDOM.removeEventListener('clio-formula', this.onFormula)
      this.view.contentDOM.removeEventListener('mousedown', this.onMouseDown)
      this.view.contentDOM.removeEventListener('mousemove', this.onMouseMove)
      this.view.contentDOM.removeEventListener('click', this.onClick)
      this.view.contentDOM.removeEventListener('compositionstart', this.onCompositionStart)
      this.view.contentDOM.removeEventListener('compositionend', this.onCompositionEnd)
      this.view.contentDOM.removeEventListener('copy', this.onCopy)
      this.view.contentDOM.removeEventListener('paste', this.onPaste)
      this.view.contentDOM.removeEventListener('contextmenu', this.onContextMenu)
      window.removeEventListener('mouseup', this.onMouseUp)
      window.removeEventListener('blur', this.onBlur)
    }
  }, {
    decorations: v => v.decorations,
    // Skip only replaced spans. Text inside emphasis and links remains editable.
    provide: plugin => EditorView.atomicRanges.of(view => view.plugin(plugin).decorations.update({
      filter: (from,to,deco) => to > from && deco.point
    }))
  })
}

const markdownSlashGuard = Prec.highest(keymap.of([{key: 'Mod-/', run: () => true}]))

const listTabKeymap = Prec.highest(keymap.of([
  {
    key: 'Tab',
    run(view) {
      const tr = indentListLines(view.state, false)
      if (!tr) return false
      view.dispatch({...tr, userEvent: 'input'})
      return true
    }
  },
  {
    key: 'Shift-Tab',
    run(view) {
      const tr = indentListLines(view.state, true)
      if (!tr) return false
      view.dispatch({...tr, userEvent: 'input'})
      return true
    }
  }
]))

export function revealDisclosuresAt(view, pos) {
  if (view?.state.field(disclosureStateField, false)) {
    view.dispatch({effects: revealDisclosureEffect.of(pos)})
  }
}

export function writingExtensions(callbacks = {}) {
  setTableContextHandler(callbacks.onTableContext || null, callbacks.onDraft)
  return [
    markdownSlashGuard,
    listTabKeymap,
    compositionStateField,
    disclosureStateField,
    writingFlow,
    mathBlockField,
    tableBlockField,
    createWritingPlugin(callbacks)
  ]
}
export {commitActiveTableDraft, performTableAction}
