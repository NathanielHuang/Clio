import {syntaxTree} from '@codemirror/language'
import {StateEffect, StateField} from '@codemirror/state'
import {Decoration, EditorView, WidgetType} from '@codemirror/view'
import {isHiddenInDisclosure} from './writingFold.js'
import {blockRow} from './writingWidgets.js'
import {canMapBlocks, compositionStateField, writingLayoutChanged} from './writingMath.js'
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
  setColumnAlignment,
  unescapeCellText
} from './writingTableCore.js'
import {renderInlineMarkdown} from './markdown.js'
import {isolateHistory} from '@codemirror/commands'

const SVG_NS = 'http://www.w3.org/2000/svg'

function makeSvgGrip(horizontal) {
  const svg = document.createElementNS(SVG_NS, 'svg')
  svg.setAttribute('aria-hidden', 'true')
  if (horizontal) {
    svg.setAttribute('viewBox', '0 0 14 8')
    svg.setAttribute('width', '12')
    svg.setAttribute('height', '7')
    for (const cy of [2, 6]) {
      for (const cx of [3, 7, 11]) {
        const dot = document.createElementNS(SVG_NS, 'circle')
        dot.setAttribute('cx', String(cx))
        dot.setAttribute('cy', String(cy))
        dot.setAttribute('r', '1')
        dot.setAttribute('fill', 'currentColor')
        svg.appendChild(dot)
      }
    }
  } else {
    svg.setAttribute('viewBox', '0 0 8 14')
    svg.setAttribute('width', '7')
    svg.setAttribute('height', '12')
    for (const cy of [3, 7, 11]) {
      for (const cx of [2, 6]) {
        const dot = document.createElementNS(SVG_NS, 'circle')
        dot.setAttribute('cx', String(cx))
        dot.setAttribute('cy', String(cy))
        dot.setAttribute('r', '1')
        dot.setAttribute('fill', 'currentColor')
        svg.appendChild(dot)
      }
    }
  }
  return svg
}

function makeSvgPlus() {
  const svg = document.createElementNS(SVG_NS, 'svg')
  svg.setAttribute('aria-hidden', 'true')
  svg.setAttribute('viewBox', '0 0 10 10')
  svg.setAttribute('width', '9')
  svg.setAttribute('height', '9')
  const path = document.createElementNS(SVG_NS, 'path')
  path.setAttribute('d', 'M5 1.5v7M1.5 5h7')
  path.setAttribute('stroke', 'currentColor')
  path.setAttribute('stroke-width', '1.4')
  path.setAttribute('stroke-linecap', 'round')
  svg.appendChild(path)
  return svg
}

function renderCellRich(el, raw) {
  el.innerHTML = raw ? renderInlineMarkdown(raw) : ''
  for (const a of el.querySelectorAll('a')) a.removeAttribute('href')
}

export const toggleRawTableEffect = StateEffect.define()
export const refreshTableEffect = StateEffect.define()

let activeTableDraft = null
let pendingFocus = null
let tableContextHandler = null
let onDraft = null

export function setTableContextHandler(fn, draft) {
  tableContextHandler = fn
  onDraft = draft
}

export function tableComposing(view) {
  return !!activeTableDraft && activeTableDraft.view === view && activeTableDraft.composing
}

export function commitActiveTableDraft(view, keepFocus = false, onChange) {
  const draft = activeTableDraft
  if (!draft || draft.view !== view) return true
  if (draft.composing) return false
  const focused = document.activeElement === draft.el
  const offset = focused && keepFocus ? getSelection()?.focusOffset : null
  const changes = draft.commit()
  if (changes) onChange?.(changes)
  if (focused && document.activeElement === draft.el) draft.el.blur()
  if (keepFocus && focused) draft.refocus(offset)
  return true
}

function getLiveTable(view, tableFrom) {
  let found = null
  syntaxTree(view.state).iterate({
    from: Math.max(0, Math.min(view.state.doc.length, tableFrom)),
    to: Math.max(0, Math.min(view.state.doc.length, tableFrom + 2)),
    enter(node) {
      if (node.name === 'Table') {
        const parsed = parsePipeTable(view.state.doc, node.from, node.to)
        if (parsed) { found = parsed; return false }
      }
    }
  })
  return found
}

export function performTableAction(view, tableFrom, action, rowIdx, colIdx, arg) {
  if (!view || !commitActiveTableDraft(view)) return false
  if (action === 'raw') {
    view.dispatch({effects: toggleRawTableEffect.of(tableFrom)})
    view.focus()
    return true
  }
  const table = getLiveTable(view, tableFrom)
  if (!table) return false
  let patch = null
  switch (action) {
  case 'insertRowAbove': patch = insertTableRow(view.state.doc, table, rowIdx - 1); break
  case 'insertRowBelow': patch = insertTableRow(view.state.doc, table, rowIdx); break
  case 'deleteRow': patch = deleteTableRow(view.state.doc, table, rowIdx); break
  case 'moveRowUp': patch = moveTableRow(view.state.doc, table, rowIdx, rowIdx - 1); break
  case 'moveRowDown': patch = moveTableRow(view.state.doc, table, rowIdx, rowIdx + 1); break
  case 'insertColLeft': patch = insertTableColumn(view.state.doc, table, colIdx); break
  case 'insertColRight': patch = insertTableColumn(view.state.doc, table, colIdx + 1); break
  case 'deleteCol': patch = deleteTableColumn(view.state.doc, table, colIdx); break
  case 'moveColLeft': patch = moveTableColumn(view.state.doc, table, colIdx, colIdx - 1); break
  case 'moveColRight': patch = moveTableColumn(view.state.doc, table, colIdx, colIdx + 1); break
  case 'align': patch = setColumnAlignment(view.state.doc, table, colIdx, arg); break
  }
  if (!patch) return false
  view.dispatch({...patch, userEvent: 'input'})
  return true
}

function caretAtEdge(el, atEnd) {
  const sel = getSelection()
  if (!sel || !sel.rangeCount) return true
  if (!sel.isCollapsed) return false
  const range = sel.getRangeAt(0)
  const test = document.createRange()
  test.selectNodeContents(el)
  if (atEnd) {
    test.setStart(range.endContainer, range.endOffset)
    return test.toString().length === 0
  }
  test.setEnd(range.startContainer, range.startOffset)
  return test.toString().length === 0
}

class TableWidget extends WidgetType {
  constructor(table, rawText, from = table.from) {
    super()
    this.table = table
    this.rawText = rawText
    this.from = from
  }
  eq(other) {
    return other.rawText === this.rawText && other.from === this.from
  }
  toDOM(view) {
    // Display uses immutable cell text. Mutations always resolve offsets
    // against the current syntax tree with getLiveTable().
    const table = {...this.table,from:this.from}
    const wrap = document.createElement('div')
    wrap.className = 'cm-md-table-wrap'
    wrap.dataset.tableFrom = String(table.from)

    const dropLine = document.createElement('div')
    dropLine.className = 'cm-md-table-dropline'
    dropLine.hidden = true
    wrap.appendChild(dropLine)

    const tbl = document.createElement('table')
    tbl.className = 'cm-md-table'

    const setActiveCol = colIdx => {
      for (const th of tbl.querySelectorAll('thead th')) {
        th.classList.toggle('is-col-active', colIdx != null && th.dataset.col === String(colIdx))
      }
    }
    tbl.addEventListener('mouseover', e => {
      const cell = e.target.closest?.('th,td')
      if (cell && tbl.contains(cell)) setActiveCol(cell.dataset.col)
    })
    tbl.addEventListener('focusin', e => {
      const cell = e.target.closest?.('th,td')
      if (cell && tbl.contains(cell)) setActiveCol(cell.dataset.col)
    })
    wrap.addEventListener('mouseleave', () => {
      const activeEl = document.activeElement
      const focusedCell = activeEl && tbl.contains(activeEl) ? activeEl.closest?.('th,td') : null
      setActiveCol(focusedCell ? focusedCell.dataset.col : null)
    })

    const focusCell = (r, c, offset = null, pointer = null) => {
      // A commit replaces the table widget. Never focus its detached cells.
      const current = view.contentDOM.querySelector(`.cm-md-table-wrap[data-table-from="${table.from}"]`)
      if (!current) return false
      const sel = current.querySelector(`[data-row="${r}"][data-col="${c}"] .cm-md-cell-text`)
      if (!sel) return false
      sel.focus()
      const range = document.createRange()
      range.selectNodeContents(sel)
      range.collapse(false)
      if (offset != null && sel.firstChild?.nodeType === Node.TEXT_NODE) {
        range.setStart(sel.firstChild, Math.min(offset,sel.firstChild.length))
        range.collapse(true)
      }
      const hit = pointer && document.caretRangeFromPoint?.(pointer.clientX,pointer.clientY)
      const s = getSelection()
      s?.removeAllRanges()
      s?.addRange(hit && sel.contains(hit.startContainer) ? hit : range)
      return true
    }

    const showConfirmBar = (message, buttons) => {
      wrap.querySelector('.cm-md-table-banner')?.remove()
      const bar = document.createElement('div')
      bar.className = 'cm-md-table-banner'
      const msg = document.createElement('span')
      msg.textContent = message
      bar.appendChild(msg)
      for (const [label, primary, run] of buttons) {
        const b = document.createElement('button')
        b.type = 'button'
        b.textContent = label
        if (primary) b.className = 'primary'
        b.onmousedown = e => e.preventDefault()
        b.onclick = e => { e.stopPropagation(); bar.remove(); run() }
        bar.appendChild(b)
      }
      wrap.appendChild(bar)
    }

    const attachDragHandle = (handle, kind, idx) => {
      handle.addEventListener('pointerdown', e => {
        if (e.button !== 0) return
        e.preventDefault()
        e.stopPropagation()
        commitActiveTableDraft(view)
        let targetIdx = idx
        let cancelled = false
        const onKey = ke => {
          if (ke.key === 'Escape') {
            cancelled = true
            cleanup()
          }
        }
        const onMove = me => {
          const wrapRect = wrap.getBoundingClientRect()
          const tblRect = tbl.getBoundingClientRect()
          if (kind === 'row') {
            const trs = Array.from(tbl.querySelectorAll('tbody tr'))
            let best = idx, bestDist = Infinity, lineY = 0
            trs.forEach((tr, ri) => {
              const r = tr.getBoundingClientRect()
              const dTop = Math.abs(me.clientY - r.top)
              if (dTop < bestDist) { bestDist = dTop; best = ri; lineY = r.top - wrapRect.top }
              const dBot = Math.abs(me.clientY - r.bottom)
              if (dBot < bestDist) { bestDist = dBot; best = ri + 1; lineY = r.bottom - wrapRect.top }
            })
            targetIdx = Math.max(0, Math.min(trs.length - 1, best > idx ? best - 1 : best))
            dropLine.className = 'cm-md-table-dropline is-row'
            dropLine.style.top = Math.round(lineY) + 'px'
            dropLine.style.left = Math.round(tblRect.left - wrapRect.left + wrap.scrollLeft) + 'px'
            dropLine.style.width = Math.round(tblRect.width) + 'px'
            dropLine.style.height = ''
            dropLine.hidden = false
          } else {
            const ths = Array.from(tbl.querySelectorAll('thead th'))
            let best = idx, bestDist = Infinity, lineX = 0
            ths.forEach((th, ci) => {
              const r = th.getBoundingClientRect()
              const dL = Math.abs(me.clientX - r.left)
              if (dL < bestDist) { bestDist = dL; best = ci; lineX = r.left - wrapRect.left + wrap.scrollLeft }
              const dR = Math.abs(me.clientX - r.right)
              if (dR < bestDist) { bestDist = dR; best = ci + 1; lineX = r.right - wrapRect.left + wrap.scrollLeft }
            })
            targetIdx = Math.max(0, Math.min(ths.length - 1, best > idx ? best - 1 : best))
            dropLine.className = 'cm-md-table-dropline is-col'
            dropLine.style.left = Math.round(lineX) + 'px'
            dropLine.style.top = Math.round(tblRect.top - wrapRect.top) + 'px'
            dropLine.style.height = Math.round(tblRect.height) + 'px'
            dropLine.style.width = ''
            dropLine.hidden = false
          }
        }
        const cleanup = () => {
          dropLine.hidden = true
          window.removeEventListener('pointermove', onMove)
          window.removeEventListener('pointerup', onUp)
          window.removeEventListener('keydown', onKey, true)
        }
        const onUp = () => {
          cleanup()
          if (cancelled || targetIdx === idx) return
          const live = getLiveTable(view, table.from)
          if (!live) return
          const patch = kind === 'row'
            ? moveTableRow(view.state.doc, live, idx, targetIdx)
            : moveTableColumn(view.state.doc, live, idx, targetIdx)
          if (patch) view.dispatch({...patch, userEvent: 'input'})
        }
        window.addEventListener('pointermove', onMove)
        window.addEventListener('pointerup', onUp)
        window.addEventListener('keydown', onKey, true)
      })
    }

    const makeCell = (tag, rowIdx, colIdx, text, align) => {
      const cell = document.createElement(tag)
      cell.dataset.row = String(rowIdx)
      cell.dataset.col = String(colIdx)
      if (align && align !== 'none') cell.style.textAlign = align

      if (rowIdx === -1) {
        const colHandle = document.createElement('span')
        colHandle.className = 'cm-md-col-handle'
        colHandle.title = '拖动移动此列'
        colHandle.appendChild(makeSvgGrip(true))
        attachDragHandle(colHandle, 'col', colIdx)
        cell.appendChild(colHandle)
      }
      if (rowIdx >= 0 && colIdx === 0) {
        const rowHandle = document.createElement('span')
        rowHandle.className = 'cm-md-row-handle'
        rowHandle.title = '拖动移动此行'
        rowHandle.appendChild(makeSvgGrip(false))
        attachDragHandle(rowHandle, 'row', rowIdx)
        cell.appendChild(rowHandle)
      }

      const editor = document.createElement('div')
      editor.className = 'cm-md-cell-text'
      editor.contentEditable = 'plaintext-only'
      if (editor.contentEditable !== 'plaintext-only') editor.contentEditable = 'true'
      editor.spellcheck = false
      const displayVal = unescapeCellText(text)
      renderCellRich(editor, displayVal)

      let composing = false
      const original = displayVal
      const patchForInput = () => {
        const next = editor.textContent ?? ''
        if (next === original) return null
        const live = getLiveTable(view, table.from)
        return live ? editTableCell(view.state.doc, live, rowIdx, colIdx, next) : null
      }
      const commit = (cancel = false) => {
        if (activeTableDraft?.el !== editor) return
        activeTableDraft = null
        const patch = cancel ? null : patchForInput()
        cell.querySelector('.cm-md-cell-size')?.remove()
        editor.classList.remove('is-editing')
        if (patch) {
          const left = wrap.scrollLeft
          const changes = view.state.changes(patch.changes)
          view.dispatch({changes, userEvent:'input', annotations:isolateHistory.of('full')})
          const next = view.contentDOM.querySelector(`.cm-md-table-wrap[data-table-from="${table.from}"]`)
          if (next) next.scrollLeft = left
          return changes
        } else {
          renderCellRich(editor, original)
          onDraft?.(view, [])
        }
      }
      const mirror = () => {
        if (activeTableDraft?.el !== editor) return
        const patch = patchForInput()
        onDraft?.(view, patch ? [patch.changes] : [], composing)
      }
      editor.addEventListener('focus', () => {
        if (activeTableDraft?.el === editor) return
        // Preserve the rendered cell dimensions until the user commits.
        const ghost = editor.cloneNode(true)
        ghost.className = 'cm-md-cell-size'
        ghost.contentEditable = 'false'
        ghost.setAttribute('aria-hidden','true')
        editor.after(ghost)
        editor.classList.add('is-editing')
        editor.textContent = original
        activeTableDraft = {el:editor, view, commit, composing:false,
          refocus:offset => focusCell(rowIdx,colIdx,offset)}
      })
      editor.addEventListener('input', mirror)
      editor.addEventListener('compositionstart', e => {
        e.stopPropagation()
        composing = true
        if (activeTableDraft?.el === editor) activeTableDraft.composing = true
        mirror()
      })
      editor.addEventListener('compositionend', e => {
        e.stopPropagation()
        composing = false
        if (activeTableDraft?.el === editor) activeTableDraft.composing = false
        mirror()
        if (document.activeElement !== editor) commit()
      })
      editor.addEventListener('blur', e => {
        if (composing) return
        const target = e.relatedTarget?.closest?.('td,th')
        const sameTable = target && tbl.contains(target)
        commit()
        // Committing replaces the widget. WebKit may otherwise complete
        // the focus change on the now-detached element and leave no caret.
        if (sameTable && !target.isConnected) queueMicrotask(() => {
          if (document.activeElement === document.body && !activeTableDraft)
            focusCell(+target.dataset.row,+target.dataset.col)
        })
      })
      editor.addEventListener('paste', e => {
        const plain = e.clipboardData?.getData('text/plain') || ''
        const matrix = parseTSV(plain)
        if (matrix) {
          e.preventDefault()
          const live = getLiveTable(view, table.from)
          if (!live) return
          const plan = planTSVPaste(live, rowIdx, colIdx, matrix)
          const doPaste = () => {
            activeTableDraft = null
            const patch = applyTSVPaste(view.state.doc, live, rowIdx, colIdx, matrix)
            if (patch) view.dispatch({...patch, userEvent: 'input'})
          }
          if (plan.expandRows > 0 || plan.expandCols > 0 || plan.overwrittenCount > 0) {
            const parts = []
            if (plan.overwrittenCount > 0) parts.push(`覆盖 ${plan.overwrittenCount} 个非空格`)
            if (plan.expandRows > 0) parts.push(`扩展 ${plan.expandRows} 行`)
            if (plan.expandCols > 0) parts.push(`扩展 ${plan.expandCols} 列`)
            showConfirmBar(`粘贴表格数据将${parts.join('、')}`, [
              ['取消', false, () => editor.focus()],
              ['粘贴', true, doPaste]
            ])
          } else {
            doPaste()
          }
          return
        }
        if (plain.includes('\n')) {
          e.preventDefault()
          showConfirmBar('管道表格不支持单元格内换行', [
            ['取消', false, () => editor.focus()],
            ['查看表格源码', false, () => performTableAction(view, table.from, 'raw', rowIdx, colIdx)],
            ['粘贴为单行', true, () => {
              document.execCommand('insertText', false, plain.replace(/\r?\n/g, ' '))
            }]
          ])
        }
      })
      editor.addEventListener('keydown', e => {
        if (composing || e.isComposing) return
        if (e.key === 'Escape') {
          e.preventDefault()
          e.stopPropagation()
          commit(true)
          editor.blur()
          view.focus()
          return
        }
        const cols = table.colCount
        const row = rowIdx + 1
        if (e.key === 'Tab' || e.key === 'Enter') {
          e.preventDefault()
          e.stopPropagation()
          const index = row * cols + colIdx + (e.key === 'Tab' ? (e.shiftKey ? -1 : 1) : cols)
          commit()
          if (index < 0) {
            view.focus()
          } else if (index < (table.rows.length + 1) * cols) {
            focusCell(Math.floor(index / cols) - 1, index % cols)
          } else if (e.key === 'Tab') {
            pendingFocus = {tableFrom:table.from, row:table.rows.length, col:0}
            performTableAction(view, table.from, 'insertRowBelow', table.rows.length - 1, colIdx)
          } else {
            const live = getLiveTable(view,table.from)
            if (!live) return
            const atEnd = live.to === view.state.doc.length
            view.dispatch({changes:atEnd ? {from:live.to,insert:'\n\n'} : undefined,
              selection:{anchor:live.to + (atEnd ? 2 : 1)},scrollIntoView:true})
            view.focus()
          }
          return
        }
        if (e.shiftKey || e.metaKey || e.altKey || e.ctrlKey) return
        if (e.key === 'ArrowLeft' && caretAtEdge(editor, false)) {
          if (colIdx > 0) { e.preventDefault(); commit(); focusCell(rowIdx, colIdx - 1) }
        } else if (e.key === 'ArrowRight' && caretAtEdge(editor, true)) {
          if (colIdx + 1 < cols) { e.preventDefault(); commit(); focusCell(rowIdx, colIdx + 1) }
        }
      })
      cell.addEventListener('mousedown', e => {
        const current = activeTableDraft
        if (e.button || !current || current.el === editor || !tbl.contains(current.el) ||
            current.composing || e.target.closest('.cm-md-row-handle,.cm-md-col-handle')) return
        e.preventDefault()
        e.stopPropagation()
        current.commit()
        focusCell(rowIdx,colIdx,null,e)
      })
      cell.addEventListener('click', e => {
        if (e.target === cell) focusCell(rowIdx,colIdx)
      })
      cell.addEventListener('contextmenu', e => {
        if (!tableContextHandler) return
        e.preventDefault()
        e.stopPropagation()
        if (!commitActiveTableDraft(view)) return
        const current = getLiveTable(view, table.from)
        if (!current) return
        tableContextHandler({
          xAt: e.clientX,
          yAt: e.clientY,
          tableFrom: table.from,
          tableTo: current.to,
          rowIdx,
          colIdx,
          rowCount: table.rows.length,
          colCount: table.colCount,
          align: table.separator.cells[colIdx]?.align || 'none',
          rawTable: view.state.sliceDoc(current.from,current.to)
        })
      })
      cell.appendChild(editor)
      return cell
    }

    const thead = document.createElement('thead')
    const headRow = document.createElement('tr')
    for (let c = 0; c < table.colCount; c++) {
      const cellText = table.header.cells[c]?.text ?? ''
      const align = table.separator.cells[c]?.align ?? 'none'
      headRow.appendChild(makeCell('th', -1, c, cellText, align))
    }
    thead.appendChild(headRow)
    tbl.appendChild(thead)

    const tbody = document.createElement('tbody')
    for (let r = 0; r < table.rows.length; r++) {
      const tr = document.createElement('tr')
      for (let c = 0; c < table.colCount; c++) {
        const cellText = table.rows[r].cells[c]?.text ?? ''
        const align = table.separator.cells[c]?.align ?? 'none'
        tr.appendChild(makeCell('td', r, c, cellText, align))
      }
      tbody.appendChild(tr)
    }
    tbl.appendChild(tbody)
    wrap.appendChild(tbl)

    const addCol = document.createElement('button')
    addCol.type = 'button'
    addCol.className = 'cm-md-table-addcol'
    addCol.title = '在右侧添加列'
    addCol.setAttribute('aria-label', '在右侧添加列')
    addCol.appendChild(makeSvgPlus())
    addCol.onmousedown = e => e.preventDefault()
    addCol.onclick = e => {
      e.preventDefault(); e.stopPropagation()
      performTableAction(view, table.from, 'insertColRight', 0, table.colCount - 1)
    }
    wrap.appendChild(addCol)

    const addRow = document.createElement('button')
    addRow.type = 'button'
    addRow.className = 'cm-md-table-addrow'
    addRow.title = '在底部添加行'
    addRow.setAttribute('aria-label', '在底部添加行')
    addRow.appendChild(makeSvgPlus())
    addRow.onmousedown = e => e.preventDefault()
    addRow.onclick = e => {
      e.preventDefault(); e.stopPropagation()
      if (!commitActiveTableDraft(view)) return
      pendingFocus = {tableFrom: table.from, row: table.rows.length, col: 0}
      performTableAction(view, table.from, 'insertRowBelow', table.rows.length - 1, 0)
    }
    wrap.appendChild(addRow)

    if (pendingFocus && pendingFocus.tableFrom === table.from) {
      const pf = pendingFocus
      pendingFocus = null
      requestAnimationFrame(() => focusCell(pf.row, pf.col))
    }
    return blockRow(wrap, 'cm-md-table-row')
  }
  destroy(dom) {
    // A viewport change can evict the focused cell without firing blur.
    // CM is still updating here. Keep the draft available to a synchronous
    // save, then commit it once the update has finished.
    const draft = activeTableDraft
    if (!draft || !dom.contains(draft.el)) return
    queueMicrotask(() => {
      if (activeTableDraft !== draft) return
      if (!draft.view.dom.isConnected) activeTableDraft = null
      else draft.commit()
    })
  }
  ignoreEvent() { return true }
}

function buildTableDecos(state, rawSet) {
  const decos = []
  syntaxTree(state).iterate({
    enter(node) {
      if (node.name !== 'Table') return
      if (isHiddenInDisclosure(state, node.from)) return false
      if (rawSet.has(node.from)) return false
      const parsed = parsePipeTable(state.doc, node.from, node.to)
      if (!parsed) return false
      const rawText = state.doc.sliceString(node.from, node.to)
      decos.push(Decoration.replace({
        widget: new TableWidget(parsed, rawText),
        block: true
      }).range(node.from, node.to))
      return false
    }
  })
  return Decoration.set(decos, true)
}

export const tableBlockField = StateField.define({
  create(state) {
    const rawSet = new Set()
    return {rawSet, decos: buildTableDecos(state, rawSet)}
  },
  update(value, tr) {
    let {rawSet} = value
    let changed = false
    if (tr.docChanged) {
      const mapped = new Set()
      for (const pos of rawSet) mapped.add(tr.changes.mapPos(pos, -1))
      rawSet = mapped
      changed = true
    }
    for (const ef of tr.effects) {
      if (ef.is(toggleRawTableEffect)) {
        const next = new Set(rawSet)
        if (next.has(ef.value)) next.delete(ef.value)
        else next.add(ef.value)
        rawSet = next
        changed = true
      } else if (ef.is(refreshTableEffect)) {
        changed = true
      }
    }
    const composing = tr.state.field(compositionStateField, false)
    if (composing && tr.docChanged) {
      return {rawSet, decos: value.decos.map(tr.changes)}
    }
    if (!changed && !writingLayoutChanged(tr)) return value
    if (canMapBlocks(tr)) {
      const mapped = value.decos.map(tr.changes)
      const add = []
      mapped.between(0,tr.newDoc.length,(from,to,deco)=>{
        const w = deco.spec.widget
        if (w.from !== from) add.push(Decoration.replace({
          widget:new TableWidget(w.table,w.rawText,from),block:true
        }).range(from,to))
      })
      const decos = add.length ? mapped.update({add,filter:(from,to,d)=>d.spec.widget.from===from}) : mapped
      return {rawSet,decos}
    }
    return {rawSet, decos: buildTableDecos(tr.state, rawSet)}
  },
  provide: f => EditorView.decorations.from(f, v => v.decos)
})
