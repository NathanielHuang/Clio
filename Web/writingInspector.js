import {isolateHistory} from '@codemirror/commands'
import {collectWritingUnits} from './writingRanges.js'
import {renderKatex} from './writingWidgets.js'

// A transient editor belongs to one view and one immutable source revision.
// Nothing in this element participates in CodeMirror's line/height map.
const panels = new WeakMap()
export function inspector(view) { return panels.get(view) }

function button(text, onClick) {
  const el = document.createElement('button')
  el.type = 'button'
  el.textContent = text
  el.onclick = onClick
  return el
}

function inputField(label, initial, multiline = false) {
  const input = document.createElement(multiline ? 'textarea' : 'input')
  input.setAttribute('aria-label', label)
  input.placeholder = label
  input.spellcheck = false
  input.autocapitalize = 'off'
  input.autocomplete = 'off'
  input.value = initial
  return input
}

export class WritingInspector {
  constructor(view, onDraft) {
    this.view = view
    this.onDraft = onDraft
    panels.set(view, this)
    this.outside = e => {
      if (this.panel && !this.panel.contains(e.target)) this.commit(false)
    }
    this.reposition = () => this.place()
    view.dom.addEventListener('mousedown', this.outside, true)
    view.scrollDOM.addEventListener('scroll', this.reposition, {passive:true})
    this.observer = new ResizeObserver(this.reposition)
    this.observer.observe(view.dom)
  }

  dispose() {
    this.view.dom.removeEventListener('mousedown', this.outside, true)
    this.view.scrollDOM.removeEventListener('scroll', this.reposition)
    this.observer.disconnect()
    this.panel?.remove()
    panels.delete(this.view)
  }

  close(focus = false) {
    if (!this.panel) return
    this.observer.unobserve(this.panel)
    this.panel.remove()
    this.panel = this.base = this.anchor = this.changes = null
    if (this.pending || this.composing) this.onDraft?.(this.view, [])
    this.pending = this.composing = false
    if (focus) this.view.focus()
  }

  commit(focus = false) {
    if (!this.panel) return
    const view = this.view
    const changes = this.changes()
    // A different document must never receive offsets from this inspector.
    if (!changes.length || view.state.doc !== this.base) return this.close(focus)
    const set = view.state.changes(changes)
    const end = set.mapPos(this.end, 1)
    this.pending = false
    this.close(false)
    view.dispatch({changes:set, selection:{anchor:end}, userEvent:'input',
      annotations:isolateHistory.of('full')})
    if (focus) view.focus()
    return set
  }

  place() {
    const el = this.panel
    if (!el) return
    this.view.requestMeasure({
      key:el,
      read: view => {
        if (!el.isConnected) return null
        const a = this.anchor?.isConnected ? this.anchor.getBoundingClientRect() : view.coordsAtPos(this.pos)
        if (!a) return null
        const host = view.dom.getBoundingClientRect()
        const x = a.left - host.left, y = a.top - host.top
        const width = el.offsetWidth, height = el.offsetHeight
        const below = y + a.height + 7
        const above = y - height - 7
        const top = below + height <= host.height - 7 || above < 7 && y < host.height / 2 ? below : above
        const left = this.center ? x + (a.width - width) / 2 : x
        return [Math.max(7, Math.min(host.width-width-7, left)),
          Math.max(7, Math.min(host.height-height-7, top))]
      },
      write: box => {
        if (this.panel !== el) return
        if (!box) { el.style.visibility = 'hidden'; return }
        el.style.left = Math.round(box[0]) + 'px'
        el.style.top = Math.round(box[1]) + 'px'
        el.style.visibility = ''
      }
    })
  }

  open({className, label, pos, end, anchor, elements, field, changes, block = false, update}) {
    this.close(false)
    const el = document.createElement('div')
    el.className = 'cm-md-link-popover ' + className
    el.setAttribute('role', 'dialog')
    el.setAttribute('aria-label', label)
    el.style.visibility = 'hidden'
    const actions = document.createElement('div')
    actions.className = 'cm-md-link-actions'
    const done = button('完成', () => this.commit(true))
    done.className = 'primary'
    actions.append(button('取消', () => this.close(true)), done)
    el.append(...elements, actions)
    Object.assign(this, {panel:el, base:this.view.state.doc, pos, end, anchor, center:block, changes, pending:false})
    el.onkeydown = e => {
      if (e.isComposing || e.keyCode === 229) return
      if (e.key === 'Escape' || (e.key === 'Enter' && (!block || e.metaKey))) {
        e.preventDefault()
        e.stopPropagation()
        if (e.key === 'Escape') this.close(true)
        else this.commit(true)
      }
    }
    el.oninput = e => {
      const patch = changes()
      this.pending = !!patch.length
      this.onDraft?.(this.view, patch, this.composing || e.isComposing)
      update?.()
    }
    // WebKit dispatches the events even when the oncomposition* IDL
    // properties aren't exposed on the containing element.
    el.addEventListener('compositionstart', () => {
      this.composing = true
      this.onDraft?.(this.view, changes(), true)
    })
    el.addEventListener('compositionend', () => {
      this.composing = false
      if (this.panel === el) this.onDraft?.(this.view, changes(), false)
    })
    this.view.dom.appendChild(el)
    this.observer.observe(el)
    update?.()
    this.place()
    // Safari won't focus a visibility:hidden field. Place it first.
    requestAnimationFrame(() => {
      if (this.panel !== el) return
      el.style.visibility = ''
      field.focus({preventScroll:true})
      field.select()
    })
  }

  math(unit, block, anchor) {
    const {state} = this.view
    const {from,to} = unit?.full || state.selection.main
    const original = unit ? unit.tex : state.sliceDoc(from,to)
    const source = inputField('LaTeX公式', original, block)
    source.className = 'cm-md-tex-input'
    const result = document.createElement('div')
    result.className = 'cm-md-math-live'
    result.setAttribute('aria-live','polite')
    const update = () => {
      if (block) source.rows = Math.max(2, Math.min(6, source.value.split('\n').length))
      const rendered = renderKatex(source.value, block || !!unit?.displayMode)
      result.classList.toggle('cm-md-math-errmsg', !rendered.ok)
      if (rendered.ok) result.innerHTML = rendered.html
      else result.textContent = rendered.error
    }
    const changes = () => {
      const tex = source.value
      if (unit && original === tex || !unit && !tex.trim()) return []
      if (unit && block) {
        const a = state.doc.lineAt(from).to + 1, b = state.doc.lineAt(to).from
        return [{from:a, to:b, insert:tex+'\n'}]
      }
      if (unit) return [{from:unit.open.to, to:unit.close.from, insert:tex}]
      const lead = from > state.doc.lineAt(from).from ? '\n\n' : ''
      const trail = to < state.doc.lineAt(to).to ? '\n\n' : ''
      const insert = block ? lead+'$$\n'+tex+'\n$$'+trail : '$'+tex+'$'
      return [{from,to,insert}]
    }
    this.open({className:'cm-md-inline-math-preview',label:'编辑公式',pos:from,end:to,anchor,
      elements:[source,result],field:source,changes,block,update})
  }

  link(unit, focusURL = false, anchor = null) {
    const {state} = this.view
    const {from,to} = unit?.full || state.selection.main
    const text = unit?.text ?? state.sliceDoc(from,to)
    const name = inputField('链接文字', text)
    const address = inputField('地址或相对路径', unit?.url || '')
    const elements = [name, address]
    if (unit?.isReference) {
      const uses = collectWritingUnits(state,[{from:0,to:state.doc.length}])
        .filter(u => u.kind === 'link' && u.def === unit.def).length
      if (uses > 1) {
        const warn = document.createElement('div')
        warn.className = 'cm-md-link-warn'
        warn.textContent = '修改地址会同步更新' + uses + '处引用'
        elements.push(warn)
      }
    }
    const changes = () => {
      const label = name.value, url = address.value.trim()
      const escaped = /\s/.test(url) ? '<'+url+'>' : url
      if (!unit) return !url && label === text ? [] :
        [{from,to,insert:'['+(label || url)+']('+escaped+')'}]
      const patch = []
      if (label !== text) {
        const suffix = state.sliceDoc(unit.closeBracket.to, to)
        const implicit = unit.isReference && (!suffix || suffix === '[]')
        if (implicit) patch.push({from:unit.textSpan.from,to,insert:label+']['+unit.def.rawLabel+']'})
        else patch.push({...unit.textSpan, insert:label})
      }
      if (url !== unit.url) {
        const span = unit.isReference ? {from:unit.def.urlFrom,to:unit.def.urlTo} :
          unit.urlSpan || {from:unit.closeBracket.to+1,to:to-1}
        const original = state.sliceDoc(span.from,span.to)
        const insert = unit.isReference && state.sliceDoc(Math.max(0,span.from-1),span.from)==='<' ? url :
          original.startsWith('<') ? '<'+url+'>' : escaped
        patch.push({...span,insert})
      }
      return patch.sort((a,b)=>a.from-b.from)
    }
    this.open({className:'',label:'编辑链接',pos:unit?.textSpan.from ?? from,end:to,
      anchor,elements,field:focusURL || !unit && text ? address : name,changes})
  }
}
