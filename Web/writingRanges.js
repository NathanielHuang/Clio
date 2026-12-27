import {ensureSyntaxTree, language, syntaxTree} from '@codemirror/language'
import {EditorSelection} from '@codemirror/state'
import {Decoration} from '@codemirror/view'
import {fileLanguage} from './syntax.js'

const SKIP_INLINE_INSIDE = new Set([
  'FencedCode', 'CodeBlock', 'InlineCode', 'Formula', 'DisplayFormula', 'HTMLBlock', 'HTMLTag'
])

function isSameLine(doc, from, to) {
  return doc.lineAt(from).number === doc.lineAt(to).number
}

// Positions and link definitions are immutable for the lifetime of a CM Text.
// A click/scroll must not scan the entire manuscript or accumulate ref counts.
const definitionCache = new WeakMap()
// A single text edit on a prose line cannot change fences, reference
// definitions, disclosure boundaries or line numbers. Complex edits take
// the normal parsing path. Share the result between the block fields.
const proseChanges = new WeakMap()
export function proseChange(tr) {
  if (!tr.docChanged) return null
  if (proseChanges.has(tr)) return proseChanges.get(tr)
  let change = null, count = 0
  tr.changes.iterChangedRanges((from, to, start, end) => {
    if (++count !== 1) return
    const before = tr.startState.doc.lineAt(from), after = tr.newDoc.lineAt(start)
    if (to > before.to || end > after.to || from === before.from) return
    if (!/^\p{L}/u.test(before.text) || !/^\p{L}/u.test(after.text)) return
    // A word added after trailing spaces or a backslash can turn a hard
    // break into a soft wrap, or change the span replaced by that wrap.
    if (/[ \t\\]$/.test(before.text) || /[ \t\\]$/.test(after.text)) return
    const letters = /^[\p{L}\p{M}\p{N}]*$/u
    if (!letters.test(tr.startState.doc.sliceString(from,to)) ||
        !letters.test(tr.newDoc.sliceString(start,end))) return
    change = {from,to,end,delta:end-to}
  })
  if (count !== 1) change = null
  proseChanges.set(tr,change)
  if (change && definitionCache.has(tr.startState.doc)) {
    const defs = definitionCache.get(tr.startState.doc)
    const {to,delta} = change
    if (!defs.size || !delta) definitionCache.set(tr.newDoc,defs)
    else {
      const mapped = new Map()
      for (const [key,d] of defs) mapped.set(key,d.defLineFrom < to ? d : {
        ...d, defLineFrom:d.defLineFrom+delta,defLineTo:d.defLineTo+delta,
        urlFrom:d.urlFrom+delta,urlTo:d.urlTo+delta
      })
      definitionCache.set(tr.newDoc,mapped)
    }
  }
  return change
}

export function collectLinkDefs(doc) {
  if (definitionCache.has(doc)) return definitionCache.get(doc)
  const defs = new Map()
  const text = doc.toString()
  // Scan link reference definitions without entering fenced code blocks.
  const lines = text.split('\n')
  let offset = 0, fence = null
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i]
    const trimmed = raw.trimStart()
    if (fence) {
      if (new RegExp('^' + fence[0] + '{' + fence.length + ',}\\s*$').test(trimmed)) fence = null
      offset += raw.length + 1
      continue
    }
    const fm = /^(`{3,}|~{3,})/.exec(trimmed)
    if (fm) {
      fence = fm[1]
      offset += raw.length + 1
      continue
    }
    const m = /^ {0,3}\[([^\]]+)\]:[ \t]*(?:<([^>\n]+)>|(\S+))(?:[ \t]+(?:"([^"]*)"|'([^']*)'|\(([^)]*)\)))?[ \t]*$/.exec(raw)
    if (m) {
      const id = m[1].trim().toLowerCase().replace(/\s+/g, ' ')
      if (!defs.has(id)) {
        const url = m[2] ?? m[3] ?? ''
        const title = m[4] ?? m[5] ?? m[6] ?? ''
        const urlRaw = m[2] ? '<' + m[2] + '>' : m[3]
        const urlIdx = raw.indexOf(urlRaw, raw.indexOf(']:') + 2)
        defs.set(id, {
          id,
          rawLabel: m[1],
          url,
          title,
          defLineFrom: offset,
          defLineTo: offset + raw.length,
          urlFrom: offset + urlIdx + (m[2] ? 1 : 0),
          urlTo: offset + urlIdx + (m[2] ? 1 + m[2].length : urlRaw.length)
        })
      }
    }
    offset += raw.length + 1
  }
  definitionCache.set(doc, defs)
  return defs
}

// Save As needs exact UTF-16 spans, including images outside the viewport.
// Reuse the markdown parser to exclude examples in code and ordinary links.
export function imagePathRanges(state) {
  const doc=state.doc, spans=new Map()
  // The parse context can finish before the view publishes a new state.
  // Use its actual tree. A partial parse must never omit images on Save As.
  const tree=ensureSyntaxTree(state,doc.length,0) ?? state.facet(language).parser.parse(doc.toString())
  function add(from,to) {
    let raw=doc.sliceString(from,to)
    if(raw.startsWith('<') && raw.endsWith('>')) {
      from++
      raw=raw.slice(1,-1)
    }
    const path=raw.split(/[?#]/,1)[0]
    if(path && !/^(?:[a-z]+:|\/)/i.test(path)) spans.set(from,path.length)
  }
  tree.iterate({enter(n) {
    if(SKIP_INLINE_INSIDE.has(n.name)) return false
    if(n.name!=='Image') return
    const dest=n.node.getChild('URL')
    if(dest) add(dest.from,dest.to)
    else {
      const ref=n.node.getChild('LinkLabel'), marks=n.node.getChildren('LinkMark')
      if(marks.length!==2) return false
      const label=(ref && doc.sliceString(ref.from+1,ref.to-1)) || doc.sliceString(marks[0].to,marks[1].from)
      const def=collectLinkDefs(doc).get(label.trim().toLowerCase().replace(/\s+/g,' '))
      if(def) add(def.urlFrom,def.urlTo)
    }
    return false
  }})
  return Array.from(spans).sort((a,b)=>a[0]-b[0])
}

function collectNodeUnits(doc, node, out, seen, defs) {
  const name = node.name
  if (name === 'HTMLBlock' || name === 'HTMLTag' || name === 'CodeBlock') return false

  if (name === 'Escape' && node.to === node.from + 2) {
    out.push({kind:'escape',full:{from:node.from,to:node.to}})
    return false
  }
  if (name === 'FencedCode') {
    const startLine = doc.lineAt(node.from)
    const endLine = doc.lineAt(node.to)
    let info = '', openMark = null, closeMark = null
    for (let c = node.node.firstChild; c; c = c.nextSibling) {
      if (c.name === 'CodeInfo') info = doc.sliceString(c.from, c.to).trim()
      else if (c.name === 'CodeMark') {
        if (!openMark) openMark = {from: c.from, to: c.to}
        else closeMark = {from: c.from, to: c.to}
      }
    }
    const key = `fence:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'fencedCode',
        full: {from: node.from, to: node.to},
        startLine: startLine.number,
        endLine: endLine.number,
        info,
        openMark,
        closeMark
      })
    }
    return false
  }

  if (name === 'DisplayFormula') {
    const startLine = doc.lineAt(node.from)
    const endLine = doc.lineAt(node.to)
    const openText = startLine.text.trim()
    const openDelim = openText === '\\[' ? '\\[' : '$$'
    const closeDelim = openDelim === '\\[' ? '\\]' : '$$'
    let bodyFrom = startLine.to + (startLine.number < endLine.number ? 1 : 0)
    let bodyTo = endLine.from
    if (bodyTo > bodyFrom && doc.sliceString(bodyTo - 1, bodyTo) === '\n') bodyTo--
    const tex = bodyTo >= bodyFrom ? doc.sliceString(bodyFrom, bodyTo) : ''
    const key = `dmath:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'displayMath',
        full: {from: node.from, to: node.to},
        openDelim,
        closeDelim,
        bodyFrom,
        bodyTo,
        tex,
        startLine: startLine.number,
        endLine: endLine.number
      })
    }
    return false
  }

  if (name === 'Formula') {
    if (!isSameLine(doc, node.from, node.to)) return false
    const raw = doc.sliceString(node.from, node.to)
    let openDelim = '$', closeDelim = '$'
    if (raw.startsWith('$$') && raw.endsWith('$$') && raw.length >= 4) {
      openDelim = '$$'; closeDelim = '$$'
    } else if (raw.startsWith('\\(') && raw.endsWith('\\)')) {
      openDelim = '\\('; closeDelim = '\\)'
    } else if (raw.startsWith('\\[') && raw.endsWith('\\]')) {
      openDelim = '\\['; closeDelim = '\\]'
    } else if (!(raw.startsWith('$') && raw.endsWith('$') && raw.length >= 2)) {
      return false
    }
    const tex = raw.slice(openDelim.length, raw.length - closeDelim.length)
    const key = `imath:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'inlineMath',
        full: {from: node.from, to: node.to},
        openDelim,
        closeDelim,
        open: {from: node.from, to: node.from + openDelim.length},
        close: {from: node.to - closeDelim.length, to: node.to},
        tex,
        displayMode: openDelim === '$$' || openDelim === '\\['
      })
    }
    return false
  }

  if (name === 'InlineCode') {
    let open = null, close = null
    for (let c = node.node.firstChild; c; c = c.nextSibling) {
      if (c.name === 'CodeMark') {
        if (!open) open = {from: c.from, to: c.to}
        close = {from: c.from, to: c.to}
      }
    }
    if (!open || !close || open.from === close.from || close.from < open.to) return false
    if (!isSameLine(doc, open.from, open.to) || !isSameLine(doc, close.from, close.to)) return false
    const key = `icode:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'inlineCode',
        full: {from: node.from, to: node.to},
        open,
        close,
        content: {from: open.to, to: close.from}
      })
    }
    return false
  }

  if (/^ATXHeading[1-6]$/.test(name)) {
    const level = Number(name.slice(10))
    const line = doc.lineAt(node.from)
    const marks = []
    for (let child = node.node.firstChild; child; child = child.nextSibling) {
      if (child.name === 'HeaderMark') marks.push({from: child.from, to: child.to})
    }
    if (!marks.length) return
    const first = marks[0]
    let openTo = first.to
    while (openTo < line.to) {
      const ch = doc.sliceString(openTo, openTo + 1)
      if (ch === ' ' || ch === '\t') openTo++
      else break
    }
    let closeMark = null
    if (marks.length > 1) {
      const last = marks.at(-1)
      let closeFrom = last.from
      while (closeFrom > openTo) {
        const ch = doc.sliceString(closeFrom - 1, closeFrom)
        if (ch === ' ' || ch === '\t') closeFrom--
        else break
      }
      if (isSameLine(doc, closeFrom, last.to)) closeMark = {from: closeFrom, to: last.to}
    }
    const contentTo = closeMark ? closeMark.from : line.to
    const empty = !doc.sliceString(openTo, contentTo).trim()
    const key = `atx:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'atxHeading',
        level,
        full: {from: node.from, to: node.to},
        lineFrom: line.from,
        lineTo: line.to,
        openMark: {from: first.from, to: openTo},
        closeMark,
        empty
      })
    }
    return
  }

  if (name === 'SetextHeading1' || name === 'SetextHeading2') {
    const level = Number(name.slice(13))
    let underlineMark = null
    for (let child = node.node.firstChild; child; child = child.nextSibling) {
      if (child.name === 'HeaderMark') underlineMark = child
    }
    if (!underlineMark) return
    const underlineLine = doc.lineAt(underlineMark.from)
    const startLineNum = doc.lineAt(node.from).number
    const contentLines = []
    for (let n = startLineNum; n < underlineLine.number; n++) {
      const l = doc.line(n)
      contentLines.push({from: l.from, to: l.to})
    }
    if (!contentLines.length) return
    const key = `setext:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'setextHeading',
        level,
        full: {from: node.from, to: node.to},
        contentLines,
        underline: {from: underlineLine.from, to: underlineLine.to}
      })
    }
    return
  }

  if (name === 'HorizontalRule') {
    const line = doc.lineAt(node.from)
    const key = `hr:${line.from}:${line.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({kind: 'hr', full: {from: line.from, to: line.to}, lineFrom: line.from, lineTo: line.to})
    }
    return false
  }

  if (name === 'Blockquote') {
    const startLine = doc.lineAt(node.from).number
    const endLine = doc.lineAt(node.to).number
    for (let n = startLine; n <= endLine; n++) {
      const l = doc.line(n)
      const qm = /^([ \t]*(?:>[ \t]?)+)/.exec(l.text)
      const markSpan = qm ? {from: l.from, to: l.from + qm[1].length} : null
      const depth = qm ? Math.min(3, (qm[1].match(/>/g) || []).length) : 1
      const key = `quote:${l.from}`
      if (!seen.has(key)) {
        seen.add(key)
        out.push({
          kind: 'blockquote',
          depth,
          full: {from: l.from, to: l.to},
          lineFrom: l.from,
          lineTo: l.to,
          mark: markSpan
        })
      }
    }
    return
  }

  if (name === 'ListItem') {
    let listMark = null, taskMarker = null
    for (let c = node.node.firstChild; c; c = c.nextSibling) {
      if (c.name === 'ListMark') listMark = {from: c.from, to: c.to}
      if (c.name === 'Task') {
        for (let tc = c.firstChild; tc; tc = tc.nextSibling) {
          if (tc.name === 'TaskMarker') taskMarker = {from: tc.from, to: tc.to}
        }
      }
    }
    if (listMark) {
      const markerText = doc.sliceString(listMark.from, listMark.to)
      const ordered = /\d+[.)]/.test(markerText)
      let task = null
      if (taskMarker && taskMarker.to - taskMarker.from === 3) {
        const rawTask = doc.sliceString(taskMarker.from, taskMarker.to)
        if (/^\[[ xX]\]$/.test(rawTask)) {
          task = {
            markFrom: taskMarker.from,
            markTo: taskMarker.to,
            checked: rawTask[1].toLowerCase() === 'x'
          }
        }
      }
      const key = `li:${listMark.from}`
      if (!seen.has(key)) {
        seen.add(key)
        out.push({
          kind: 'listItem',
          full: {from: node.from, to: node.to},
          lineFrom: doc.lineAt(listMark.from).from,
          lineTo: doc.lineAt(listMark.from).to,
          mark: listMark,
          markerText,
          ordered,
          task
        })
      }
    }
    return
  }

  if (name === 'StrongEmphasis') {
    let open = null, close = null
    for (let child = node.node.firstChild; child; child = child.nextSibling) {
      if (child.name === 'EmphasisMark') {
        if (!open) open = {from: child.from, to: child.to}
        close = {from: child.from, to: child.to}
      }
    }
    if (!open || !close || open.from === close.from) return
    if (open.to - open.from !== 2 || close.to - close.from !== 2) return
    if (close.from <= open.to) return
    if (!isSameLine(doc, open.from, open.to) || !isSameLine(doc, close.from, close.to)) return
    const marker = doc.sliceString(open.from, open.to)
    if ((marker !== '**' && marker !== '__') || doc.sliceString(close.from, close.to) !== marker) return
    const key = `strong:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'strong',
        marker,
        full: {from: node.from, to: node.to},
        open,
        close,
        content: {from: open.to, to: close.from}
      })
    }
    return
  }

  if (name === 'Emphasis') {
    let open = null, close = null
    for (let child = node.node.firstChild; child; child = child.nextSibling) {
      if (child.name === 'EmphasisMark') {
        if (!open) open = {from: child.from, to: child.to}
        close = {from: child.from, to: child.to}
      }
    }
    if (!open || !close || open.from === close.from) return
    if (open.to - open.from !== 1 || close.to - close.from !== 1) return
    if (close.from <= open.to) return
    if (!isSameLine(doc, open.from, open.to) || !isSameLine(doc, close.from, close.to)) return
    const marker = doc.sliceString(open.from, open.to)
    if ((marker !== '*' && marker !== '_') || doc.sliceString(close.from, close.to) !== marker) return
    const key = `em:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'emphasis',
        marker,
        full: {from: node.from, to: node.to},
        open,
        close,
        content: {from: open.to, to: close.from}
      })
    }
    return
  }

  if (name === 'Strikethrough') {
    let open = null, close = null
    for (let child = node.node.firstChild; child; child = child.nextSibling) {
      if (child.name === 'StrikethroughMark') {
        if (!open) open = {from: child.from, to: child.to}
        close = {from: child.from, to: child.to}
      }
    }
    if (!open || !close || open.from === close.from) return
    if (open.to - open.from !== 2 || close.to - close.from !== 2) return
    if (close.from <= open.to) return
    if (!isSameLine(doc, open.from, open.to) || !isSameLine(doc, close.from, close.to)) return
    const key = `strike:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'strike',
        marker: '~~',
        full: {from: node.from, to: node.to},
        open,
        close,
        content: {from: open.to, to: close.from}
      })
    }
    return
  }

  if (name === 'Image') {
    if (!isSameLine(doc, node.from, node.to)) return false
    const marks = []
    let urlNode = null, titleNode = null
    for (let c = node.node.firstChild; c; c = c.nextSibling) {
      if (c.name === 'LinkMark') marks.push({from: c.from, to: c.to})
      else if (c.name === 'URL') urlNode = {from: c.from, to: c.to}
      else if (c.name === 'LinkTitle') titleNode = {from: c.from, to: c.to}
    }
    if (marks.length < 4 || !urlNode) return false
    const rawSrc = doc.sliceString(urlNode.from, urlNode.to).replace(/^<|>$/g, '')
    if (/^(?:[a-z]+:|\/)/i.test(rawSrc)) return false
    const alt = doc.sliceString(marks[0].to, marks[1].from)
    const title = titleNode ? doc.sliceString(titleNode.from + 1, titleNode.to - 1) : ''
    const key = `img:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'image',
        full: {from: node.from, to: node.to},
        alt,
        rawSrc,
        title
      })
    }
    return false
  }

  if (name === 'LinkReference') {
    // Only collapse definitions understood by the shared-link editor.
    // Preserve malformed, multiline or unsupported definitions as source.
    const line = doc.lineAt(node.from)
    const label = node.node.getChild('LinkLabel')
    if (!label || node.to > line.to || node.node.parent?.name !== 'Document') return false
    const id = doc.sliceString(label.from+1,label.to-1).trim().toLowerCase().replace(/\s+/g,' ')
    const def = defs.get(id)
    if (def && def.defLineFrom === line.from && !seen.has(def)) {
      seen.add(def)
      out.push({kind:'linkDefinition',full:{from:line.from,to:line.to},def})
    }
    return false
  }

  if (name === 'Link') {
    const marks = []
    let urlNode = null, titleNode = null, labelNode = null
    for (let c = node.node.firstChild; c; c = c.nextSibling) {
      if (c.name === 'LinkMark') marks.push({from: c.from, to: c.to})
      else if (c.name === 'URL') urlNode = {from: c.from, to: c.to}
      else if (c.name === 'LinkTitle') titleNode = {from: c.from, to: c.to}
      else if (c.name === 'LinkLabel') labelNode = {from: c.from, to: c.to}
    }
    if (marks.length < 2) return
    const openBracket = marks[0]
    const closeBracket = marks[1]
    if (!isSameLine(doc, openBracket.from, closeBracket.to)) return
    const textSpan = {from: openBracket.to, to: closeBracket.from}
    const text = doc.sliceString(textSpan.from, textSpan.to)
    let isReference = false, refLabel = '', url = '', title = '', urlSpan = null, tailSpan = null
    if (marks.length >= 4 && urlNode) {
      const openParen = marks[2], closeParen = marks[3]
      if (!isSameLine(doc, closeBracket.from, closeParen.to)) return
      urlSpan = urlNode
      url = doc.sliceString(urlNode.from, urlNode.to)
      if (url.startsWith('<') && url.endsWith('>')) url = url.slice(1, -1)
      title = titleNode ? doc.sliceString(titleNode.from + 1, titleNode.to - 1) : ''
      tailSpan = {from: closeBracket.from, to: closeParen.to}
    } else if (marks.length >= 4 && !urlNode) {
      // Empty inline link [text]()
      const closeParen = marks.at(-1)
      if (!isSameLine(doc, closeBracket.from, closeParen.to)) return
      tailSpan = {from: closeBracket.from, to: closeParen.to}
      url = ''
    } else if (labelNode) {
      isReference = true
      const rawRef = doc.sliceString(labelNode.from + 1, labelNode.to - 1).trim()
      refLabel = (rawRef || text).toLowerCase().replace(/\s+/g, ' ')
      if (!isSameLine(doc, closeBracket.from, labelNode.to)) return
      tailSpan = {from: closeBracket.from, to: labelNode.to}
      const def = defs?.get(refLabel)
      if (!def) return
      url = def.url
      title = def.title
    } else {
      // Shortcut reference link [text]
      const keyRef = text.trim().toLowerCase().replace(/\s+/g, ' ')
      const def = defs?.get(keyRef)
      if (!def) return
      isReference = true
      refLabel = keyRef
      url = def.url
      title = def.title
      tailSpan = closeBracket
    }
    const key = `link:${node.from}:${node.to}`
    if (!seen.has(key)) {
      seen.add(key)
      out.push({
        kind: 'link',
        full: {from: node.from, to: node.to},
        openBracket,
        closeBracket,
        textSpan,
        tailSpan,
        urlSpan,
        text,
        url,
        title,
        isReference,
        refLabel,
        def: isReference ? defs?.get(refLabel) ?? null : null
      })
    }
  }
}

export function collectWritingUnits(state, ranges, defs = null) {
  const tree = syntaxTree(state)
  const doc = state.doc
  const out = []
  const seen = new Set()
  const resolvedDefs = defs ?? collectLinkDefs(doc)
  for (const {from, to} of ranges) {
    tree.iterate({
      from,
      to,
      enter(node) {
        return collectNodeUnits(doc, node, out, seen, resolvedDefs)
      }
    })
  }
  return out
}

export function selectionIntersects(selection, from, to) {
  for (const range of selection.ranges) {
    if (range.from <= to && range.to >= from) return true
  }
  return false
}

export function isUnitActive(unit, selection, freezeExpansion = false) {
  if (unit.kind === 'atxHeading') {
    if (unit.empty) return true
    if (freezeExpansion) return false
    return selectionIntersects(selection, unit.lineFrom, unit.lineTo)
  }
  if (unit.kind === 'blockquote') {
    if (freezeExpansion) return false
    return selectionIntersects(selection, unit.lineFrom, unit.lineTo)
  }
  if (unit.kind === 'listItem') {
    if (freezeExpansion) return false
    if (unit.task) return selectionIntersects(selection, unit.mark.from, unit.task.markTo)
    return selectionIntersects(selection, unit.mark.from, Math.min(unit.lineTo, unit.mark.to + 1))
  }
  if (freezeExpansion) return false
  return selectionIntersects(selection, unit.full.from, unit.full.to)
}

export function findDisclosures(doc) {
  const disclosureStart = /^<details(?:\s+(open)(?:\s*=\s*(?:"(?:open)?"|'(?:open)?'|open))?)?\s*>\s*(?:<summary\s*>(.*?)<\/summary\s*>)?$/i
  const summaryLineRe = /^<summary\s*>(.*?)<\/summary\s*>$/i
  const closeRe = /^<\/details\s*>$/i
  const lines = doc.toString().split('\n')
  const offsets = []
  let pos = 0
  for (const l of lines) {
    offsets.push(pos)
    pos += l.length + 1
  }
  const stack = []
  const paired = []
  let fence = null
  for (let i = 0; i < lines.length; i++) {
    const raw = lines[i]
    const leadSpaces = raw.match(/^ */)[0].length
    if (leadSpaces >= 4 && !fence) continue
    const trimmed = raw.trim()
    if (fence) {
      if (new RegExp('^' + fence[0] + '{' + fence.length + ',}\\s*$').test(trimmed)) fence = null
      continue
    }
    const fm = /^(`{3,}|~{3,})/.exec(trimmed)
    if (fm) { fence = fm[1]; continue }
    const open = disclosureStart.exec(trimmed)
    if (open) {
      let summary = open[2]
      let summaryLine = i
      if (summary === undefined) {
        let j = i + 1
        while (j < lines.length && !lines[j].trim()) j++
        if (j < lines.length) {
          const sm = summaryLineRe.exec(lines[j].trim())
          if (sm) {
            summary = sm[1]
            summaryLine = j
          }
        }
      }
      stack.push({
        openLine: i,
        openFrom: offsets[i],
        openTo: offsets[i] + raw.length,
        summaryLine,
        summaryLineFrom: offsets[i],
        summaryLineTo: offsets[summaryLine] + lines[summaryLine].length,
        summary: (summary ?? '').trim() || '详情',
        defaultOpen: !!open[1],
        depth: stack.length
      })
      continue
    }
    if (closeRe.test(trimmed) && stack.length) {
      const start = stack.pop()
      paired.push({
        ...start,
        closeLine: i,
        closeFrom: offsets[i],
        closeTo: offsets[i] + raw.length
      })
    }
  }
  paired.sort((a, b) => a.openFrom - b.openFrom)
  return paired
}

export function extractOutline(state) {
  const tree = syntaxTree(state)
  const doc = state.doc
  const items = []
  tree.iterate({
    enter(node) {
      const name = node.name
      if (SKIP_INLINE_INSIDE.has(name)) return false
      if (/^ATXHeading[1-6]$/.test(name)) {
        const level = Number(name.slice(10))
        const line = doc.lineAt(node.from)
        let text = line.text.replace(/^ {0,3}#{1,6}[ \t]*/, '').replace(/[ \t]+#+[ \t]*$/, '').trim()
        text = stripInlineMarkup(text) || '无标题'
        items.push({id: items.length, level, text, line: line.number, from: line.from, to: line.to})
        return false
      }
      if (name === 'SetextHeading1' || name === 'SetextHeading2') {
        const level = Number(name.slice(13))
        let underlineMark = null
        for (let c = node.node.firstChild; c; c = c.nextSibling) {
          if (c.name === 'HeaderMark') underlineMark = c
        }
        if (!underlineMark) return false
        const firstLine = doc.lineAt(node.from)
        const endNum = doc.lineAt(underlineMark.from).number - 1
        const parts = []
        for (let n = firstLine.number; n <= endNum; n++) parts.push(doc.line(n).text.trim())
        const text = stripInlineMarkup(parts.join(' ')) || '无标题'
        items.push({id: items.length, level, text, line: firstLine.number, from: firstLine.from, to: node.to})
        return false
      }
    }
  })
  return items
}

export function stripInlineMarkup(text) {
  return text
    .replace(/!\[([^\]]*)\]\([^)]*\)/g, '$1')
    .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
    .replace(/\[([^\]]+)\]\[[^\]]*\]/g, '$1')
    .replace(/(\*\*|__)(.*?)\1/g, '$2')
    .replace(/~~(.*?)~~/g, '$1')
    .replace(/(\*|_)(.*?)\1/g, '$2')
    .replace(/`+([^`]+)`+/g, '$1')
    .trim()
}

export function readableTextFromMarkdown(doc, from, to, state = null) {
  const raw = doc.sliceString(from, to)
  if (!raw) return ''
  if (state) {
    let inCode = false
    syntaxTree(state).iterate({
      from,
      to,
      enter(node) {
        if ((node.name === 'FencedCode' || node.name === 'CodeBlock' || node.name === 'InlineCode')
          && node.from <= from && node.to >= to) {
          inCode = true
          return false
        }
      }
    })
    if (inCode) return raw
  }
  return raw
    .split('\n')
    .map(l => {
      if (/^ {0,3}#{1,6}[ \t]+/.test(l)) l = l.replace(/^ {0,3}#{1,6}[ \t]+/, '').replace(/[ \t]+#+[ \t]*$/, '')
      if (/^ {0,3}(?:>[ \t]?)+/.test(l)) l = l.replace(/^ {0,3}(?:>[ \t]?)+/, '')
      if (/^ {0,3}[-*+][ \t]+\[[ xX]\][ \t]+/.test(l)) l = l.replace(/^ {0,3}[-*+][ \t]+\[[ xX]\][ \t]+/, '')
      return stripInlineMarkup(l)
    })
    .join('\n')
}

export function toggleInlineMark(state, marker, altMarker = null) {
  const doc = state.doc
  const changes = []
  const ranges = []
  const candidates = altMarker ? [altMarker, marker] : [marker]
  for (const sel of state.selection.ranges) {
    const {from, to} = sel
    const inside = doc.sliceString(from, to)
    let actualMarker = marker
    if (marker === '`') {
      const maxRun = Math.max(0, ...(inside.match(/`+/g) || []).map(s => s.length))
      actualMarker = '`'.repeat(Math.max(1, maxRun + 1))
    }
    let matched = null
    for (const m of candidates) {
      if (from >= m.length && doc.sliceString(from - m.length, from) === m
        && doc.sliceString(to, to + m.length) === m) {
        if (m === '*' && from >= 2 && doc.sliceString(from - 2, from) === '**'
          && doc.sliceString(to, to + 2) === '**') {
          if (!(from >= 3 && doc.sliceString(from - 3, from) === '***'
            && doc.sliceString(to, to + 3) === '***')) continue
        }
        matched = m
        break
      }
    }
    if (matched) {
      changes.push({from: from - matched.length, to: to + matched.length, insert: inside})
      ranges.push({delta: -matched.length, from, to, len: inside.length})
    } else {
      changes.push({from, to, insert: actualMarker + inside + actualMarker})
      ranges.push({delta: actualMarker.length, from, to, len: inside.length})
    }
  }
  const changeSet = state.changes(changes)
  let shift = 0
  const nextSel = []
  for (let i = 0; i < state.selection.ranges.length; i++) {
    const sel = state.selection.ranges[i]
    const r = ranges[i]
    const start = sel.from + shift + r.delta
    nextSel.push(EditorSelection.range(start, start + r.len))
    shift += 2 * r.delta
  }
  return {changes: changeSet, selection: EditorSelection.create(nextSel)}
}

export function indentListLines(state, outdent = false) {
  const doc = state.doc
  const listLineRe = /^([ \t]*)([-*+]|\d+[.)])[ \t]+/
  const lineNums = new Set()
  for (const r of state.selection.ranges) {
    const a = doc.lineAt(r.from).number
    const b = doc.lineAt(r.to > r.from ? r.to - 1 : r.to).number
    for (let n = a; n <= b; n++) lineNums.add(n)
  }
  let hasList = false
  for (const n of lineNums) {
    if (listLineRe.test(doc.line(n).text)) { hasList = true; break }
  }
  if (!hasList) return null
  // When a single list item is selected, carry indented sub-items along with it.
  if (lineNums.size === 1) {
    const first = [...lineNums][0]
    const baseLine = doc.line(first)
    const baseIndent = baseLine.text.match(/^ */)[0].length
    for (let n = first + 1; n <= doc.lines; n++) {
      const next = doc.line(n)
      if (!next.text.trim()) continue
      const indent = next.text.match(/^ */)[0].length
      if (indent > baseIndent) lineNums.add(n)
      else break
    }
  }
  const sorted = [...lineNums].sort((a, b) => a - b)
  const changes = []
  for (const n of sorted) {
    const l = doc.line(n)
    if (!l.text.trim()) continue
    if (outdent) {
      const lead = l.text.match(/^ {1,2}|\t/)
      if (lead) changes.push({from: l.from, to: l.from + lead[0].length, insert: ''})
    } else {
      changes.push({from: l.from, to: l.from, insert: '  '})
    }
  }
  return changes.length ? {changes} : {changes: []}
}

export function buildTableMarkdown(cols = 3, rows = 2) {
  const c = Math.max(1, Math.min(20, Math.round(cols)))
  const r = Math.max(1, Math.min(50, Math.round(rows)))
  const header = '| ' + Array.from({length: c}, (_, i) => `列${i + 1}`).join(' | ') + ' |'
  const sep = '| ' + Array.from({length: c}, () => '---').join(' | ') + ' |'
  const body = Array.from({length: r}, () => '| ' + Array.from({length: c}, () => ' ').join(' | ') + ' |')
  return [header, sep, ...body].join('\n')
}

const headingLineDecos = [
  null,
  Decoration.line({class: 'cm-md-h cm-md-h1'}),
  Decoration.line({class: 'cm-md-h cm-md-h2'}),
  Decoration.line({class: 'cm-md-h cm-md-h3'}),
  Decoration.line({class: 'cm-md-h cm-md-h4'}),
  Decoration.line({class: 'cm-md-h cm-md-h5'}),
  Decoration.line({class: 'cm-md-h cm-md-h6'})
]
const setextIdleLine = Decoration.line({class: 'cm-md-setext-mark'})
const setextActiveLine = Decoration.line({class: 'cm-md-setext-mark cm-md-setext-active'})
const strongMark = Decoration.mark({class: 'cm-md-strong'})
const emMark = Decoration.mark({class: 'cm-md-em'})
const strikeMark = Decoration.mark({class: 'cm-md-strike'})
const codeMark = Decoration.mark({class: 'cm-md-code'})
const linkTextMark = Decoration.mark({class: 'cm-md-link'})
const listNumMark = Decoration.mark({class: 'cm-md-list-num'})
const taskDoneLine = Decoration.line({class: 'cm-md-task-done'})
const quoteLines = [
  null,
  Decoration.line({class: 'cm-md-quote cm-md-quote-1'}),
  Decoration.line({class: 'cm-md-quote cm-md-quote-2'}),
  Decoration.line({class: 'cm-md-quote cm-md-quote-3'})
]
const codeBodyLine = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-body'})
const codeOpenPlainIdle = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-open cm-md-codeblock-fence-idle cm-md-codeblock-plain'})
const codeOpenPlainActive = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-open cm-md-codeblock-fence-active cm-md-codeblock-plain'})
const codeOpenCodeIdle = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-open cm-md-codeblock-fence-idle'})
const codeOpenCodeActive = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-open cm-md-codeblock-fence-active'})
const codeBodyPlainLine = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-body cm-md-codeblock-plain'})
const codeCloseIdle = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-close cm-md-codeblock-fence-idle'})
const codeCloseActive = Decoration.line({class: 'cm-md-codeblock cm-md-codeblock-close cm-md-codeblock-fence-active'})
const formulaActiveMark = Decoration.mark({class: 'cm-md-formula-active'})
const blankLineDeco = Decoration.line({class: 'cm-md-blank'})
const listIndentDecos = [0, 1, 2, 3, 4].map(n => Decoration.line({class: `cm-md-li cm-md-li-${n}`}))
const hrLine = Decoration.line({class: 'cm-md-hr'})
const imageLine = Decoration.line({class:'cm-md-image-line'})
const definitionLine = Decoration.line({class:'cm-md-definition'})
const definitionText = Decoration.mark({class:'cm-md-definition-text'})
const syntaxMark = Decoration.mark({class: 'cm-md-mark'})
const hiddenMark = Decoration.replace({})

export function buildWritingDecorations(state, visibleRanges, {freeze = false, widgets = null} = {}) {
  const doc = state.doc
  const defs = collectLinkDefs(doc)
  const units = collectWritingUnits(state, visibleRanges, defs)
  const decos = []
  const replaced = []
  const protectedBlankRanges = []
  const selection = state.selection

  const canReplace = (from, to) => {
    if (to <= from) return false
    for (const [a, b] of replaced) {
      if (from < b && to > a) return false
    }
    replaced.push([from, to])
    return true
  }
  const addReplace = (from, to, deco) => {
    if (canReplace(from, to)) decos.push(deco.range(from, to))
  }

  for (const unit of units) {
    const active = isUnitActive(unit, selection, freeze)
    if (unit.kind === 'escape') {
      addReplace(unit.full.from, unit.full.from+1, hiddenMark)
    } else if (unit.kind === 'displayMath') {
      protectedBlankRanges.push([unit.startLine, unit.endLine])
    } else if (unit.kind === 'atxHeading') {
      if (active && !unit.empty) {
        const markCols = Math.max(1, unit.openMark.to - unit.openMark.from)
        decos.push(Decoration.line({
          class: `cm-md-h cm-md-h${unit.level} cm-md-h-active`,
          attributes: {style: `--mark-ch:${markCols}`}
        }).range(unit.lineFrom))
      } else {
        decos.push(headingLineDecos[unit.level].range(unit.lineFrom))
      }
      if (unit.openMark.to > unit.openMark.from) {
        if (active) decos.push(syntaxMark.range(unit.openMark.from, unit.openMark.to))
        else addReplace(unit.openMark.from, unit.openMark.to, hiddenMark)
      }
      if (unit.closeMark && unit.closeMark.to > unit.closeMark.from) {
        addReplace(unit.closeMark.from, unit.closeMark.to, hiddenMark)
      }
    } else if (unit.kind === 'setextHeading') {
      for (const l of unit.contentLines) decos.push(headingLineDecos[unit.level].range(l.from))
      decos.push((active ? setextActiveLine : setextIdleLine).range(unit.underline.from))
    } else if (unit.kind === 'strong' || unit.kind === 'emphasis' ||
               unit.kind === 'strike' || unit.kind === 'inlineCode') {
      // Editing a word never inserts extra characters into the line box.
      // Delimiters are still present in the document and in Source mode.
      const mark = unit.kind === 'strong' ? strongMark : unit.kind === 'emphasis' ? emMark :
        unit.kind === 'strike' ? strikeMark : codeMark
      decos.push(mark.range(unit.content.from, unit.content.to))
      addReplace(unit.open.from, unit.open.to, hiddenMark)
      addReplace(unit.close.from, unit.close.to, hiddenMark)
    } else if (unit.kind === 'blockquote') {
      decos.push(quoteLines[unit.depth].range(unit.lineFrom))
      if (unit.mark) addReplace(unit.mark.from, unit.mark.to, hiddenMark)
    } else if (unit.kind === 'hr') {
      decos.push(hrLine.range(unit.lineFrom))
      if (widgets?.hr) {
        addReplace(unit.lineFrom, unit.lineTo, Decoration.replace({widget: widgets.hr()}))
      } else if (active) {
        decos.push(syntaxMark.range(unit.lineFrom, unit.lineTo))
      }
    } else if (unit.kind === 'fencedCode') {
      protectedBlankRanges.push([unit.startLine, unit.endLine])
      const hasClose = !!unit.closeMark && unit.endLine > unit.startLine
      const lang = (unit.info || '').split(/\s/)[0]
      const hasHighlight = !!(lang && fileLanguage(lang))
      const startLine = doc.line(unit.startLine)
      const openActive = !freeze && selection.ranges.some(r => r.empty && r.head >= startLine.from && r.head <= startLine.to)
      const endLine = hasClose ? doc.line(unit.endLine) : null
      const closeActive = !freeze && hasClose && selection.ranges.some(r => r.empty && r.head >= endLine.from && r.head <= endLine.to)
      for (let n = unit.startLine; n <= unit.endLine; n++) {
        const l = doc.line(n)
        if (n === unit.startLine) {
          const openDeco = hasHighlight
            ? (openActive ? codeOpenCodeActive : codeOpenCodeIdle)
            : (openActive ? codeOpenPlainActive : codeOpenPlainIdle)
          decos.push(openDeco.range(l.from))
        } else if (hasClose && n === unit.endLine) {
          decos.push((closeActive ? codeCloseActive : codeCloseIdle).range(l.from))
        } else {
          decos.push((hasHighlight ? codeBodyLine : codeBodyPlainLine).range(l.from))
        }
      }
      if (openActive) {
        decos.push(syntaxMark.range(startLine.from, startLine.to))
      } else if (unit.openMark) {
        addReplace(startLine.from, startLine.to, hiddenMark)
      }
      if (hasClose) {
        if (closeActive) decos.push(syntaxMark.range(endLine.from, endLine.to))
        else addReplace(endLine.from, endLine.to, hiddenMark)
      }
      if (widgets?.codeHeader) {
        decos.push(Decoration.widget({
          widget: widgets.codeHeader(unit.info, unit.full.from, unit.full.to),
          side: 1
        }).range(startLine.to))
      }
    } else if (unit.kind === 'listItem') {
      const line = doc.lineAt(unit.lineFrom)
      const lead = line.text.match(/^ */)[0].length
      if (lead && line.from + lead <= unit.mark.from) addReplace(line.from, line.from + lead, hiddenMark)
      const level = Math.min(4, Math.floor(lead / 2))
      decos.push(listIndentDecos[level].range(unit.lineFrom))
      const endOfMark = unit.mark.to + (line.text.slice(unit.mark.to-line.from).match(/^[ \t]*/)[0].length)
      if (unit.task) {
        decos.push(Decoration.line({class: 'cm-md-task'}).range(unit.lineFrom))
        if (unit.task.checked) decos.push(taskDoneLine.range(unit.lineFrom))
        if (widgets?.task) {
          addReplace(
            unit.mark.from,
            unit.task.markTo + (/\s/.test(doc.sliceString(unit.task.markTo, unit.task.markTo + 1)) ? 1 : 0),
            Decoration.replace({widget: widgets.task(unit.task.checked, unit.task.markFrom, unit.task.markTo)})
          )
        } else {
          decos.push(syntaxMark.range(unit.mark.from, unit.task.markTo))
        }
      } else if (!unit.ordered) {
        if (widgets?.bullet) {
          addReplace(unit.mark.from, endOfMark, Decoration.replace({widget: widgets.bullet()}))
        }
      } else {
        decos.push(listNumMark.range(unit.mark.from, unit.mark.to))
        addReplace(unit.mark.to,endOfMark,hiddenMark)
      }
    } else if (unit.kind === 'image') {
      if (widgets?.image) {
        const line = doc.lineAt(unit.full.from)
        if (line.from === unit.full.from && line.to === unit.full.to) decos.push(imageLine.range(line.from))
        addReplace(
          unit.full.from,
          unit.full.to,
          Decoration.replace({widget: widgets.image(unit.alt, unit.rawSrc, unit.full.from, unit.full.to)})
        )
      }
    } else if (unit.kind === 'linkDefinition') {
      decos.push(definitionLine.range(unit.full.from))
      decos.push(definitionText.range(unit.full.from,unit.full.to))
    } else if (unit.kind === 'link') {
      if (unit.textSpan.to > unit.textSpan.from) {
        decos.push(linkTextMark.range(unit.textSpan.from, unit.textSpan.to))
        addReplace(unit.openBracket.from, unit.openBracket.to, hiddenMark)
        if (unit.tailSpan) addReplace(unit.tailSpan.from, unit.tailSpan.to, hiddenMark)
      }
    } else if (unit.kind === 'inlineMath') {
      if (widgets?.inlineMath) {
        addReplace(
          unit.full.from,
          unit.full.to,
          Decoration.replace({widget: widgets.inlineMath(unit.tex, unit.displayMode, unit.full.from, unit.openDelim.length)})
        )
      } else {
        decos.push(formulaActiveMark.range(unit.full.from, unit.full.to))
        decos.push(syntaxMark.range(unit.open.from, unit.open.to))
        decos.push(syntaxMark.range(unit.close.from, unit.close.to))
      }
    }
  }

  const seenBlank = new Set()
  const inProtectedBlock = lineNum => protectedBlankRanges.some(([a, b]) => lineNum >= a && lineNum <= b)
  for (const {from, to} of visibleRanges) {
    const startNum = doc.lineAt(Math.max(0, Math.min(doc.length, from))).number
    const endNum = doc.lineAt(Math.max(0, Math.min(doc.length, to))).number
    for (let n = startNum; n <= endNum; n++) {
      if (seenBlank.has(n)) continue
      const l = doc.line(n)
      if (doc.length && l.length === 0 && !inProtectedBlock(n)) {
        seenBlank.add(n)
        decos.push(blankLineDeco.range(l.from))
      }
    }
  }

  return Decoration.set(decos, true)
}
