// Pure, DOM-free Markdown pipe table parser and source-preserving patch helpers.

function splitPipeRow(line, lineFrom) {
  let start = 0
  while (start < line.length && (line[start] === ' ' || line[start] === '\t')) start++
  const indent = line.slice(0, start)
  let end = line.length
  while (end > start && (line[end - 1] === ' ' || line[end - 1] === '\t')) end--
  const trailingSpace = line.slice(end)
  const content = line.slice(start, end)
  if (!content || /^>/.test(content)) return null

  const pipes = []
  let i = 0
  while (i < content.length) {
    const ch = content[i]
    if (ch === '\\' && i + 1 < content.length) {
      i += 2
      continue
    }
    if (ch === '`') {
      let ticks = 0
      while (i + ticks < content.length && content[i + ticks] === '`') ticks++
      let j = i + ticks
      let closed = false
      while (j < content.length) {
        if (content[j] === '`') {
          let run = 0
          while (j + run < content.length && content[j + run] === '`') run++
          if (run === ticks) { i = j + run; closed = true; break }
          j += run
        } else j++
      }
      if (!closed) i += ticks
      continue
    }
    if (ch === '|') pipes.push(i)
    i++
  }
  if (!pipes.length) return null

  const hasLeadingPipe = pipes[0] === 0
  const hasTrailingPipe = pipes.at(-1) === content.length - 1
  const bounds = []
  if (hasLeadingPipe) {
    for (let k = 0; k < pipes.length - 1; k++) bounds.push([pipes[k] + 1, pipes[k + 1]])
    if (!hasTrailingPipe) bounds.push([pipes.at(-1) + 1, content.length])
  } else {
    bounds.push([0, pipes[0]])
    for (let k = 0; k < pipes.length - 1; k++) bounds.push([pipes[k] + 1, pipes[k + 1]])
    if (!hasTrailingPipe) bounds.push([pipes.at(-1) + 1, content.length])
  }
  if (!bounds.length) return null

  const cells = bounds.map(([a, b]) => {
    const raw = content.slice(a, b)
    let left = 0, right = raw.length
    while (left < right && (raw[left] === ' ' || raw[left] === '\t')) left++
    while (right > left && (raw[right - 1] === ' ' || raw[right - 1] === '\t')) right--
    const rawFrom = lineFrom + start + a
    const rawTo = lineFrom + start + b
    const innerFrom = rawFrom + left
    const innerTo = rawFrom + right
    return {rawFrom, rawTo, innerFrom, innerTo, rawText: raw, text: raw.slice(left, right)}
  })
  return {lineFrom, lineTo: lineFrom + line.length, indent, trailingSpace, hasLeadingPipe, hasTrailingPipe, cells}
}

export function alignmentToken(align) {
  switch (align) {
  case 'left': return ':---'
  case 'center': return ':---:'
  case 'right': return '---:'
  default: return '---'
  }
}

function parseAlign(text) {
  const t = text.trim()
  if (!/^:?-{1,}:?$/.test(t)) return null
  if (t.startsWith(':') && t.endsWith(':')) return 'center'
  if (t.startsWith(':')) return 'left'
  if (t.endsWith(':')) return 'right'
  return 'none'
}

export function parsePipeTable(doc, from, to) {
  const text = doc.sliceString(from, to)
  const rawLines = text.split('\n')
  if (rawLines.length < 2) return null
  const parsed = []
  let offset = from
  for (const line of rawLines) {
    const row = splitPipeRow(line, offset)
    if (!row) return null
    parsed.push(row)
    offset += line.length + 1
  }
  const header = parsed[0]
  const sep = parsed[1]
  const colCount = header.cells.length
  if (colCount < 1 || sep.cells.length !== colCount) return null
  const sepCells = []
  for (const c of sep.cells) {
    const align = parseAlign(c.text)
    if (!align) return null
    sepCells.push({...c, align})
  }
  const rows = parsed.slice(2)
  for (const r of rows) {
    if (r.cells.length > colCount) return null
  }
  return {
    from,
    to,
    indent: header.indent,
    hasLeadingPipe: header.hasLeadingPipe,
    hasTrailingPipe: header.hasTrailingPipe,
    colCount,
    header,
    separator: {...sep, cells: sepCells},
    rows
  }
}

export function escapeCellText(value) {
  const single = String(value ?? '').replace(/\r?\n/g, ' ')
  let out = ''
  let i = 0
  while (i < single.length) {
    const ch = single[i]
    if (ch === '\\' && i + 1 < single.length) {
      out += ch + single[i + 1]
      i += 2
      continue
    }
    // markdown-it splits rows before parsing inline code, so a pipe in
    // a code span must still be escaped when the edited cell is saved.
    out += ch === '|' ? '\\|' : ch
    i++
  }
  return out
}

export function unescapeCellText(raw) {
  return String(raw ?? '').replace(/\\\|/g, '|')
}

function formatRowLike(table, row, cellTexts) {
  const lead = row.hasLeadingPipe ? '| ' : ''
  const trail = row.hasTrailingPipe ? ' |' : ''
  return row.indent + lead + cellTexts.join(' | ') + trail + (row.trailingSpace || '')
}

function rowTemplate(table) {
  return {
    indent: table.indent,
    hasLeadingPipe: table.hasLeadingPipe,
    hasTrailingPipe: table.hasTrailingPipe,
    trailingSpace: ''
  }
}

function padRawTexts(row, colCount) {
  const out = row.cells.map(c => c.rawText)
  while (out.length < colCount) out.push('   ')
  return out
}

function joinRawRow(row, rawCells) {
  const lead = row.hasLeadingPipe ? '|' : ''
  const trail = row.hasTrailingPipe ? '|' : ''
  return row.indent + lead + rawCells.join('|') + trail + (row.trailingSpace || '')
}

export function editTableCell(doc, table, rowIdx, colIdx, newValue) {
  if (colIdx < 0 || colIdx >= table.colCount) return null
  const row = rowIdx === -1 ? table.header : table.rows[rowIdx]
  if (!row) return null
  const safe = escapeCellText(newValue)
  if (colIdx < row.cells.length) {
    const cell = row.cells[colIdx]
    const empty = cell.innerFrom === cell.innerTo
    if (empty && cell.rawText.length >= 2) {
      return {changes: {from: cell.rawFrom, to: cell.rawTo, insert: ` ${safe} `}}
    }
    return {changes: {from: cell.innerFrom, to: cell.innerTo, insert: safe}}
  }
  const texts = row.cells.map(c => c.text)
  while (texts.length < table.colCount) texts.push('')
  texts[colIdx] = safe
  return {changes: {from: row.lineFrom, to: row.lineTo, insert: formatRowLike(table, row, texts)}}
}

export function insertTableRow(doc, table, afterBodyIdx) {
  const blank = Array.from({length: table.colCount}, () => ' ')
  const newLine = formatRowLike(table, rowTemplate(table), blank)
  if (afterBodyIdx < 0) {
    return {changes: {from: table.separator.lineTo, to: table.separator.lineTo, insert: '\n' + newLine}}
  }
  const idx = Math.min(afterBodyIdx, table.rows.length - 1)
  const target = table.rows[idx]
  if (!target) {
    return {changes: {from: table.separator.lineTo, to: table.separator.lineTo, insert: '\n' + newLine}}
  }
  return {changes: {from: target.lineTo, to: target.lineTo, insert: '\n' + newLine}}
}

export function deleteTableRow(doc, table, bodyIdx) {
  if (bodyIdx < 0 || bodyIdx >= table.rows.length) return null
  const row = table.rows[bodyIdx]
  return {changes: {from: row.lineFrom - 1, to: row.lineTo, insert: ''}}
}

export function moveTableRow(doc, table, fromIdx, toIdx) {
  if (fromIdx < 0 || fromIdx >= table.rows.length || toIdx < 0 || toIdx >= table.rows.length || fromIdx === toIdx) {
    return null
  }
  const rawLines = table.rows.map(r => doc.sliceString(r.lineFrom, r.lineTo))
  const [moved] = rawLines.splice(fromIdx, 1)
  rawLines.splice(toIdx, 0, moved)
  const bodyFrom = table.rows[0].lineFrom
  const bodyTo = table.rows.at(-1).lineTo
  return {changes: {from: bodyFrom, to: bodyTo, insert: rawLines.join('\n')}}
}

export function insertTableColumn(doc, table, atCol) {
  const pos = Math.max(0, Math.min(table.colCount, atCol))
  const changes = []
  const patchRow = (row, filler) => {
    const raw = padRawTexts(row, table.colCount)
    raw.splice(pos, 0, filler)
    changes.push({from: row.lineFrom, to: row.lineTo, insert: joinRawRow(row, raw)})
  }
  patchRow(table.header, '   ')
  patchRow(table.separator, ' --- ')
  for (const r of table.rows) patchRow(r, '   ')
  return {changes}
}

export function deleteTableColumn(doc, table, colIdx) {
  if (colIdx < 0 || colIdx >= table.colCount) return null
  if (table.colCount <= 1) {
    return {changes: {from: table.from, to: table.to, insert: ''}}
  }
  const changes = []
  const patchRow = row => {
    const raw = padRawTexts(row, table.colCount)
    raw.splice(colIdx, 1)
    changes.push({from: row.lineFrom, to: row.lineTo, insert: joinRawRow(row, raw)})
  }
  patchRow(table.header)
  patchRow(table.separator)
  for (const r of table.rows) patchRow(r)
  return {changes}
}

export function moveTableColumn(doc, table, fromCol, toCol) {
  if (fromCol < 0 || fromCol >= table.colCount || toCol < 0 || toCol >= table.colCount || fromCol === toCol) {
    return null
  }
  const changes = []
  const patchRow = row => {
    const raw = padRawTexts(row, table.colCount)
    const [item] = raw.splice(fromCol, 1)
    raw.splice(toCol, 0, item)
    changes.push({from: row.lineFrom, to: row.lineTo, insert: joinRawRow(row, raw)})
  }
  patchRow(table.header)
  patchRow(table.separator)
  for (const r of table.rows) patchRow(r)
  return {changes}
}

export function setColumnAlignment(doc, table, colIdx, align) {
  if (colIdx < 0 || colIdx >= table.colCount) return null
  const cell = table.separator.cells[colIdx]
  return {changes: {from: cell.innerFrom, to: cell.innerTo, insert: alignmentToken(align)}}
}

export function parseTSV(text) {
  if (!text || !text.includes('\t')) return null
  const rows = text.replace(/\r\n/g, '\n').replace(/\r/g, '\n').split('\n')
  if (rows.length > 1 && rows.at(-1) === '') rows.pop()
  return rows.map(r => r.split('\t'))
}

export function planTSVPaste(table, startRow, startCol, matrix) {
  const rowCount = matrix.length
  const colCount = Math.max(0, ...matrix.map(r => r.length))
  const totalBodyRowsNeeded = startRow < 0 ? Math.max(0, rowCount - 1) : startRow + rowCount
  const expandRows = Math.max(0, totalBodyRowsNeeded - table.rows.length)
  const expandCols = Math.max(0, startCol + colCount - table.colCount)
  let overwrittenCount = 0
  for (let r = 0; r < rowCount; r++) {
    const absRow = startRow + r
    if (absRow >= table.rows.length) continue
    const row = absRow === -1 ? table.header : table.rows[absRow]
    for (let c = 0; c < matrix[r].length; c++) {
      const absCol = startCol + c
      if (absCol >= row.cells.length) continue
      if (row.cells[absCol].text.trim().length > 0) overwrittenCount++
    }
  }
  return {expandRows, expandCols, overwrittenCount}
}

export function applyTSVPaste(doc, table, startRow, startCol, matrix) {
  const {expandRows, expandCols} = planTSVPaste(table, startRow, startCol, matrix)
  const totalCols = table.colCount + expandCols
  const headerTexts = table.header.cells.map(c => c.text)
  while (headerTexts.length < totalCols) headerTexts.push('')
  const sepTokens = table.separator.cells.map(c => c.text)
  while (sepTokens.length < totalCols) sepTokens.push('---')
  const bodyTexts = table.rows.map(r => {
    const t = r.cells.map(c => c.text)
    while (t.length < totalCols) t.push('')
    return t
  })
  for (let i = 0; i < expandRows; i++) {
    bodyTexts.push(Array.from({length: totalCols}, () => ''))
  }
  for (let r = 0; r < matrix.length; r++) {
    const absRow = startRow + r
    const target = absRow === -1 ? headerTexts : bodyTexts[absRow]
    if (!target) continue
    for (let c = 0; c < matrix[r].length; c++) {
      target[startCol + c] = escapeCellText(matrix[r][c])
    }
  }
  const tpl = rowTemplate(table)
  const lines = [
    formatRowLike(table, table.header, headerTexts),
    formatRowLike(table, table.separator, sepTokens),
    ...bodyTexts.map((cells, i) => formatRowLike(table, table.rows[i] || tpl, cells))
  ]
  return {changes: {from: table.from, to: table.to, insert: lines.join('\n')}}
}
