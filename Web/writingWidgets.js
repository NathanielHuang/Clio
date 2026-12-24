import {WidgetType} from '@codemirror/view'
import katex from 'katex'
import {renderInlineMarkdown} from './markdown.js'

const katexCache = new Map()
const MAX_CACHE = 300

// Only the child owns the widget's background and hit target. Its parent
// also measures the preceding gap as part of CodeMirror's block height.
export function blockRow(content, name) {
  const row = document.createElement('div')
  row.className = 'cm-md-block ' + name
  row.appendChild(content)
  return row
}

export function renderKatex(tex, displayMode) {
  const key = (displayMode ? 'D:' : 'I:') + tex
  if (katexCache.has(key)) return katexCache.get(key)
  let result
  try {
    const html = katex.renderToString(tex, {
      throwOnError: true,
      trust: false,
      displayMode,
      strict: 'ignore',
      maxExpand: 500,
      maxSize: 30
    })
    result = {ok: true, html, error: ''}
  } catch (err) {
    result = {ok: false, html: '', error: String(err?.message || err || '公式语法错误').replace(/^KaTeX parse error:\s*/, '')}
  }
  if (katexCache.size >= MAX_CACHE) katexCache.delete(katexCache.keys().next().value)
  if (!result.ok || result.html.length < 100000) katexCache.set(key, result)
  return result
}

export class HRWidget extends WidgetType {
  eq() { return true }
  toDOM() {
    const el = document.createElement('span')
    el.className = 'cm-md-hr-rule'
    el.setAttribute('aria-hidden', 'true')
    return el
  }
  ignoreEvent() { return false }
}

export class BulletWidget extends WidgetType {
  eq() { return true }
  toDOM() {
    const el = document.createElement('span')
    el.className = 'cm-md-bullet'
    el.textContent = '•'
    el.setAttribute('aria-hidden', 'true')
    return el
  }
  ignoreEvent() { return false }
}

export class TaskCheckboxWidget extends WidgetType {
  constructor(checked, markFrom, markTo) {
    super()
    this.checked = checked
    this.markFrom = markFrom
    this.markTo = markTo
  }
  eq(other) {
    return other.checked === this.checked && other.markFrom === this.markFrom && other.markTo === this.markTo
  }
  toDOM(view) {
    const input = document.createElement('input')
    input.type = 'checkbox'
    input.className = 'cm-md-taskbox'
    input.checked = this.checked
    input.setAttribute('aria-label', this.checked ? '已完成任务' : '未完成任务')
    input.addEventListener('mousedown', e => {
      e.preventDefault()
      e.stopPropagation()
      const pos = this.markFrom + 1
      if (pos >= 0 && pos + 1 <= view.state.doc.length) {
        view.dispatch({
          changes: {from: pos, to: pos + 1, insert: this.checked ? ' ' : 'x'},
          userEvent: 'input'
        })
      }
    })
    return input
  }
  ignoreEvent() { return true }
}

export class CodeFenceHeaderWidget extends WidgetType {
  constructor(info, blockFrom, blockTo) {
    super()
    this.info = info || ''
    this.blockFrom = blockFrom
    this.blockTo = blockTo
  }
  eq(other) {
    return other.info === this.info && other.blockFrom === this.blockFrom && other.blockTo === this.blockTo
  }
  toDOM(view) {
    const wrap = document.createElement('span')
    wrap.className = 'cm-md-code-meta'
    const liveStartLine = () => {
      const doc = view.state.doc
      let pos = this.blockFrom
      try {
        const p = view.posAtDOM(wrap)
        if (typeof p === 'number') pos = p
      } catch {}
      return doc.lineAt(Math.min(doc.length, Math.max(0, pos)))
    }
    if (this.info) {
      const lang = document.createElement('span')
      lang.className = 'cm-md-code-lang'
      lang.textContent = this.info.split(/\s/)[0]
      lang.title = '点击编辑代码块语言'
      lang.addEventListener('mousedown', e => {
        e.preventDefault()
        e.stopPropagation()
        const startLine = liveStartLine()
        view.focus()
        view.dispatch({selection: {anchor: startLine.to}})
      })
      wrap.appendChild(lang)
    }
    const btn = document.createElement('button')
    btn.type = 'button'
    btn.className = 'cm-md-copy-code'
    btn.textContent = '复制'
    btn.addEventListener('mousedown', e => {
      e.preventDefault()
      e.stopPropagation()
      const doc = view.state.doc
      const startLine = liveStartLine()
      let endLine = doc.lineAt(Math.min(this.blockTo, doc.length))
      if (endLine.number <= startLine.number) {
        const fence = startLine.text.trimStart().match(/^(`{3,}|~{3,})/)?.[1]
        if (fence) {
          const closeRe = new RegExp('^ {0,3}' + fence[0] + '{' + fence.length + ',}\\s*$')
          for (let n = startLine.number + 1; n <= doc.lines; n++) {
            const candidate = doc.line(n)
            if (closeRe.test(candidate.text)) { endLine = candidate; break }
          }
        }
      }
      const bodyFrom = startLine.number < endLine.number ? startLine.to + 1 : startLine.to
      const bodyTo = endLine.number > startLine.number ? endLine.from - 1 : endLine.to
      const code = bodyTo >= bodyFrom ? doc.sliceString(bodyFrom, bodyTo) : ''
      navigator.clipboard?.writeText(code).catch(() => {})
      btn.textContent = '已复制'
      setTimeout(() => { btn.textContent = '复制' }, 1200)
    })
    wrap.appendChild(btn)
    return wrap
  }
  ignoreEvent() { return true }
}

export class InlineMathWidget extends WidgetType {
  constructor(tex, displayMode, from, delimLen) {
    super()
    this.tex = tex
    this.displayMode = displayMode
    this.from = from
    this.delimLen = delimLen
  }
  eq(other) {
    return other.tex === this.tex && other.displayMode === this.displayMode
  }
  toDOM(view) {
    const span = document.createElement('span')
    span.className = 'cm-md-inline-math'
    span.dataset.tex = this.tex
    const rendered = renderKatex(this.tex, this.displayMode)
    if (rendered.ok) {
      span.innerHTML = rendered.html
    } else {
      span.classList.add('cm-md-math-error')
      span.textContent = this.tex
      span.title = rendered.error
    }
    span.addEventListener('mousedown', e => {
      if (e.button !== 0 || e.metaKey) return
      e.preventDefault()
      e.stopPropagation()
      let pos = this.from
      try {
        const p = view.posAtDOM(span)
        if (typeof p === 'number') pos = p
      } catch {}
      const target = Math.min(view.state.doc.length, pos + this.delimLen)
      span.dispatchEvent(new CustomEvent('clio-formula', {bubbles:true, detail:{target, block:false}}))
    })
    return span
  }
  ignoreEvent() { return true }
}

export class DisplayMathWidget extends WidgetType {
  constructor(tex, from, bodyFrom) {
    super()
    this.tex = tex
    this.from = from
    this.bodyFrom = bodyFrom
  }
  eq(other) {
    return other.tex === this.tex
  }
  toDOM(view) {
    const div = document.createElement('div')
    div.className = 'cm-md-display-math'
    div.dataset.tex = this.tex
    const rendered = renderKatex(this.tex, true)
    if (rendered.ok) {
      div.innerHTML = rendered.html
    } else {
      div.classList.add('cm-md-math-error')
      const pre = document.createElement('code')
      pre.textContent = this.tex
      const msg = document.createElement('div')
      msg.className = 'cm-md-math-errmsg'
      msg.textContent = rendered.error
      div.append(pre, msg)
    }
    div.addEventListener('mousedown', e => {
      if (e.button !== 0) return
      e.preventDefault()
      e.stopPropagation()
      const doc = view.state.doc
      let liveFrom = this.from
      try {
        const p = view.posAtDOM(div)
        if (typeof p === 'number') liveFrom = p
      } catch {}
      const startLine = doc.lineAt(Math.min(doc.length, Math.max(0, liveFrom)))
      div.dispatchEvent(new CustomEvent('clio-formula', {
        bubbles:true, detail:{target:startLine.from, block:true}
      }))
    })
    return blockRow(div, 'cm-md-math-row')
  }
  ignoreEvent() { return true }
}

export class SummaryWidget extends WidgetType {
  constructor(summary, open, openFrom, summaryLineFrom, summaryLineTo, onToggle, onEditRaw) {
    super()
    this.summary = summary
    this.open = open
    this.openFrom = openFrom
    this.summaryLineFrom = summaryLineFrom
    this.summaryLineTo = summaryLineTo
    this.onToggle = onToggle
    this.onEditRaw = onEditRaw
  }
  eq(other) {
    return other.summary === this.summary && other.open === this.open &&
      other.summaryLineTo-other.openFrom === this.summaryLineTo-this.openFrom
  }
  toDOM(view) {
    const bar = document.createElement('div')
    bar.className = 'cm-md-summary-bar' + (this.open ? ' is-open' : '')
    const position = () => view.posAtDOM(bar)
    bar.setAttribute('role', 'button')
    bar.setAttribute('aria-expanded', String(this.open))
    const label = document.createElement('span')
    label.className = 'cm-md-summary-label'
    label.innerHTML = renderInlineMarkdown(this.summary)
    // A disclosure header is a toggle, not a navigation surface.
    for (const link of label.querySelectorAll('a')) link.removeAttribute('href')
    bar.tabIndex = 0
    bar.addEventListener('keydown', e => {
      if (e.target !== bar || !['Enter',' '].includes(e.key)) return
      e.preventDefault()
      e.stopPropagation()
      this.onToggle(view, position())
    })
    bar.appendChild(label)
    if (this.open) {
      const edit = document.createElement('button')
      edit.type = 'button'
      edit.className = 'cm-md-summary-edit'
      edit.textContent = '编辑'
      edit.addEventListener('click', e => {
        e.preventDefault()
        e.stopPropagation()
        const start = position()
        this.onEditRaw(view,start,start,start + this.summaryLineTo - this.openFrom)
      })
      bar.appendChild(edit)
    }
    bar.addEventListener('mousedown', e => {
      if (e.button !== 0 || e.target.closest('.cm-md-summary-edit')) return
      e.preventDefault()
      e.stopPropagation()
      this.onToggle(view, position())
    })
    return blockRow(bar, 'cm-md-summary-row' + (this.open ? ' is-open' : ''))
  }
  ignoreEvent() { return true }
}

export class ImageWidget extends WidgetType {
  constructor(alt, rawSrc, from, to, onContext, onRelocate) {
    super()
    this.alt = alt || ''
    this.rawSrc = rawSrc || ''
    this.from = from
    this.to = to
    this.onContext = onContext
    this.onRelocate = onRelocate
  }
  eq(other) {
    return other.alt === this.alt && other.rawSrc === this.rawSrc
      && other.to - other.from === this.to - this.from
  }
  toDOM(view) {
    const wrap = document.createElement('span')
    wrap.className = 'cm-md-image-wrap'
    // Reuse decoded images when earlier paragraphs change. Only resolve
    // the source range when an action is invoked, after mapping all edits.
    const currentRange = () => {
      if (!view.contentDOM.contains(wrap)) return null
      const from = view.posAtDOM(wrap)
      const to = from + this.to - this.from
      if (to > view.state.doc.length) return null
      const rawMd = view.state.sliceDoc(from,to)
      const prefix = '![' + this.alt + ']('
      if (!rawMd.startsWith(prefix)) return null
      const offset = rawMd.indexOf(this.rawSrc, prefix.length)
      if (offset < 0) return null
      return {from,to,rawMd,altFrom:from+2,altTo:from+2+this.alt.length,
        urlFrom:from+offset,urlTo:from+offset+this.rawSrc.length}
    }
    const img = document.createElement('img')
    img.src = 'clio-asset://local/' + this.rawSrc
    img.alt = this.alt.replace(/\\([\\[\]])/g, '$1')
    img.decoding = 'async'
    img.loading = 'lazy'
    // Keep the image addressable by updateAssets() when a missing file is
    // restored on disk. Repeated refreshes must not duplicate the controls.
    img.onload = () => {
      if (!wrap.classList.contains('is-missing')) return
      wrap.classList.remove('is-missing')
      wrap.querySelectorAll('.cm-md-image-missing-name,.cm-md-image-relink').forEach(node=>node.remove())
    }
    img.onerror = () => {
      if (wrap.classList.contains('is-missing')) return
      img.loading = 'eager'
      wrap.classList.add('is-missing')
      const icon = document.createElement('span')
      icon.className = 'cm-md-image-missing-name'
      const decoded = (() => { try { return decodeURIComponent(this.rawSrc) } catch { return this.rawSrc } })()
      icon.textContent = `找不到图片：${decoded}`
      const relink = document.createElement('button')
      relink.type = 'button'
      relink.className = 'cm-md-image-relink'
      relink.textContent = '重新定位…'
      relink.addEventListener('mousedown', e => {
        e.preventDefault()
        e.stopPropagation()
        const range = currentRange()
        if (range) this.onRelocate?.({...range, alt: this.alt, rawSrc: this.rawSrc})
      })
      wrap.append(icon, relink)
    }
    wrap.addEventListener('mousedown', e => {
      if (e.button !== 0 || e.target.closest('.cm-md-image-relink')) return
      e.preventDefault()
      e.stopPropagation()
      for (const el of view.dom.querySelectorAll('.cm-md-image-wrap.is-selected')) {
        el.classList.remove('is-selected')
      }
      wrap.classList.add('is-selected')
    })
    wrap.addEventListener('dblclick', e => {
      if (wrap.classList.contains('is-missing')) return
      e.preventDefault()
      e.stopPropagation()
      const overlay = document.createElement('div')
      overlay.className = 'cm-md-lightbox'
      const big = document.createElement('img')
      big.src = img.src
      big.alt = this.alt
      overlay.appendChild(big)
      const dismiss = () => {
        overlay.remove()
        window.removeEventListener('keydown', onKey, true)
      }
      const onKey = ke => { if (ke.key === 'Escape') { ke.preventDefault(); dismiss() } }
      overlay.addEventListener('click', dismiss)
      window.addEventListener('keydown', onKey, true)
      document.body.appendChild(overlay)
    })
    wrap.addEventListener('contextmenu', e => {
      if (!this.onContext) return
      e.preventDefault()
      e.stopPropagation()
      const range = currentRange()
      if (!range) return
      this.onContext({
        xAt: e.clientX,
        yAt: e.clientY,
        alt: img.alt,
        rawSrc: this.rawSrc,
        ...range
      })
    })
    wrap.appendChild(img)
    return wrap
  }
  ignoreEvent() { return true }
}
