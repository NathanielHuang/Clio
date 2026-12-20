export function texCompletionSource(getIndex) {
  return context => {
    const line = context.state.doc.lineAt(context.pos)
    const before = line.text.slice(0, context.pos - line.from)
    const fileMatch=before.match(/\\(?:input|include|subfile|bibliography|addbibresource)\{([^}]*)$/)
    if(fileMatch) {
      const isBibList=fileMatch[0].startsWith('\\bibliography{')
      const bib=/\\(?:bibliography|addbibresource)\{/.test(fileMatch[0])
      const files=(getIndex()?.files||[]).filter(f=>bib?/\.bib$/i.test(f):/\.(tex|latex)$/i.test(f))
      const inside=fileMatch[1]
      const tail=isBibList?inside.slice(inside.lastIndexOf(',')+1).replace(/^\s+/,''):inside
      return {from:context.pos-tail.length,
        options:files.map(label=>({label:isBibList?label.replace(/\.bib$/i,''):label,type:'text'})),
        validFor:isBibList?/^[^{},]*$/:/^[^{}]*$/}
    }
    const citeMatch = before.match(
      /\\(?:[a-zA-Z]*cite[a-zA-Z]*|footcite|parencite|textcite|autocite|supercite|nocite)\*?(?:\[[^\]]*\])*\{([^}]*)$/
    )
    if (citeMatch) {
      const inside = citeMatch[1]
      const afterComma = inside.slice(inside.lastIndexOf(',') + 1)
      const trimmed = afterComma.replace(/^\s+/, '')
      const from = context.pos - trimmed.length
      const {cites = []} = getIndex() || {}
      if (!cites.length) return null
      return {
        from,
        options: cites.map(c => ({
          label: c.key,
          detail: [c.year, c.author].filter(Boolean).join(' · '),
          info: c.title || c.file || '',
          type: 'constant'
        })),
        validFor: /^[^{},\[\]\s]*$/
      }
    }
    const refMatch = before.match(
      /(?:\\(?:eq|page|auto|name|label|c|C|v|V)?ref\*?\{([^}]*)|\\hyperref\[([^\]]*))$/
    )
    if (refMatch) {
      const typed = (refMatch[1] ?? refMatch[2] ?? '').split(',').at(-1).replace(/^\s+/, '')
      const from = context.pos - typed.length
      const {labels = []} = getIndex() || {}
      if (!labels.length) return null
      return {
        from,
        options: labels.map(l => ({
          label: l.key,
          detail: l.file + ':' + l.line,
          info: l.context || '',
          type: 'variable'
        })),
        validFor: /^[^{},\[\]\s]*$/
      }
    }
    const command=before.match(/\\([a-zA-Z]{2,})$/)
    if(command) {
      const names=['begin','end','section','subsection','paragraph','label','ref','eqref','cite','input','include',
        'includegraphics','caption','centering','textbf','textit','emph','frac','sqrt','mathbf','mathrm','mathcal',
        'bibliography','bibliographystyle','usepackage','newcommand','documentclass']
      return {from:context.pos-command[1].length, options:names.map(label=>({label,type:'keyword'})), validFor:/^[a-zA-Z]*$/}
    }
    return null
  }
}

export function definition(line,column,index) {
  for(const match of line.matchAll(/\\hyperref\*?\[([^\]]*)\](?:\{[^{}]*\})?|\\([A-Za-z]+)\*?(?:\[[^\]]*\])*(?:\{([^{}]*)\}|\[([^\]]*)\])/g)) {
    if(column<match.index || column>match.index+match[0].length) continue
    const command=match[1]!=null?'hyperref':match[2]
    const content=match[1]??match[3]??match[4]??''
    const offset=column-match.index-match[0].indexOf(content)
    const keys=content.split(',')
    const key=keys[content.slice(0,Math.max(0,offset)).split(',').length-1]?.trim()
    if(!key) continue
    if(/cite/i.test(command)) return index.cites?.find(x=>x.key===key)
    if(/ref$/i.test(command)) return index.labels?.find(x=>x.key===key)
    if(['input','include','subfile','bibliography','addbibresource'].includes(command)) {
      const ext=/bib/i.test(command)?'.bib':'.tex'
      const path=key.replace(/^\.\//,'')
      const file=index.files?.find(f=>f===path||f===path+ext)
      if(file) return {file,line:1}
    }
  }
  return null
}
