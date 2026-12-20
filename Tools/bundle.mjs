import * as esbuild from 'esbuild'
import fs from 'node:fs'
import path from 'node:path'

const dir='.build/web'
fs.mkdirSync(dir,{recursive:true})

// WKWebView uses WOFF2 for every KaTeX face. Remove a family of fallback
// URLs only when its preferred source exists in the same declaration.
const katexFonts={
  name:'katex-woff2',
  setup(build) {
    build.onLoad({filter:/\/katex\/dist\/katex\.min\.css$/},({path:file})=>{
      const css=fs.readFileSync(file,'utf8')
      const contents=css.replace(/src:(url\([^)]+\.woff2\)\s*format\("woff2"\)),[^;}]+/g,'src:$1')
      return {contents,loader:'css',resolveDir:path.dirname(file)}
    })
  }
}
const result=await esbuild.build({
  entryPoints:['Web/editor.js'],bundle:true,format:'iife',outfile:dir+'/editor.js',
  minify:true,metafile:true,target:'safari17',plugins:[katexFonts],
  loader:{'.woff2':'file','.woff':'file','.ttf':'file'},assetNames:'fonts/[name]'
})
const outputs=new Set(Object.keys(result.metafile.outputs))
for(const name of fs.readdirSync(dir+'/fonts')) {
  const file=dir+'/fonts/'+name
  if(/^KaTeX_[\w-]+\.(woff2?|ttf)$/.test(name) && !outputs.has(file))fs.unlinkSync(file)
}
for(const name of ['editor.html','styles.css']) fs.copyFileSync('Web/'+name,dir+'/'+name)
const licenses=new Set()
for(const f of Object.keys(result.metafile.inputs)) {
  let p=path.dirname(f)
  while(p.startsWith('node_modules/')){
    const l=fs.readdirSync(p).find(n=>/^license(\..*)?$/i.test(n))
    if(l) {licenses.add(path.join(p,l));break}
    p=path.dirname(p)
  }
}
fs.writeFileSync(dir+'/LICENSES.txt',Array.from(licenses).map(l=>l+'\n\n'+fs.readFileSync(l,'utf8')).join('\n\n'))
