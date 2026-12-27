// A figure can be printed several pages after its source. Keep the longest
// ordered sequence of positions so a deferred float cannot displace all the
// body text that follows it. Explicit jumps still use its actual location.
function inReadingOrder(points) {
  const tails=[], previous=[]
  for(let i=0;i<points.length;i++) {
    const y=points[i][1]
    let lo=0,hi=tails.length
    while(lo<hi) {
      const mid=(lo+hi)>>1
      if(points[tails[mid]][1]<y) lo=mid+1
      else hi=mid
    }
    previous[i]=lo?tails[lo-1]:-1
    tails[lo]=i
  }
  const result=[]
  for(let i=tails.at(-1);i>=0;i=previous[i]) result.push(points[i])
  return result.reverse()
}

export function texScrollMap(tex,srcMax,height,blockAt) {
  const span=1-tex.ratio
  const start=Math.min(1,tex.range[0]/span)
  const end=Math.max(0,(tex.range[1]-tex.ratio)/span)
  if(end<=start) {
    // A short included file can fit entirely within a single viewport.
    const center=Math.min(1,Math.max(0,(tex.range[0]+tex.range[1]-tex.ratio)/(2*span)))
    return {start:center,end:center,map:scrollMap([])}
  }
  const points=[]
  let last,block
  for(const [line,position,fraction=0.5] of tex.points) {
    if(last!==line) {
      block=blockAt(line)
      if(!block) break
      last=line
    }
    const x=(block.top+block.height*fraction-height/2)/srcMax
    const y=((position-tex.ratio/2)/span-start)/(end-start)
    if(x>0 && x<1 && y>0 && y<1) points.push([x,y])
  }
  // A gap occupying much of a short document needs a gentler transition.
  // On a long paper, keep it local to the lines adjoining the page break.
  const screens=Math.min(srcMax/height,(end-start)*span/tex.ratio)
  const speed=Math.max(2,Math.min(4,screens*0.75))
  return {start,end,map:scrollMap(inReadingOrder(points),speed)}
}

// A single curve in normalized scroll coordinates. Its inverse is used when
// the user changes sides. Both axes have endpoints, even with sparse anchors.
export function scrollMap(points,orderedSpeed=0) {
  const x=[0],y=[0]
  for (const [a,b] of points) {
    if (!(a>0 && b>0 && a<1 && b<1)) continue
    const u=a-x.at(-1),v=b-y.at(-1)
    // Fold coincident baselines, running headers and abrupt layout outliers
    // into the interval between the two surrounding reliable anchors.
    if (u<1e-7 || v<1e-7) continue
    if (!orderedSpeed && (v>u*6 || u>v*6 || (1-b)>6*(1-a) || (1-a)>6*(1-b))) continue
    x.push(a); y.push(b)
  }
  x.push(1); y.push(1)
  const n=x.length-1
  // A page break can occupy a third of a screen for a single source line.
  // Spread the change over neighbouring lines on both sides. In the rotated
  // coordinates s=x+y, d=y-x, |Δd|≤kΔs bounds both speeds to (1+k)/(1-k).
  const speed=orderedSpeed||2
  const k=(speed-1)/(speed+1)
  const s=x.map((v,i)=>v+y[i])
  const upper=x.map((v,i)=>y[i]-v),lower=upper.slice()
  function constrain(i,j) {
    const limit=Math.abs(s[i]-s[j])*k
    upper[i]=Math.min(upper[i],upper[j]+limit)
    lower[i]=Math.max(lower[i],lower[j]-limit)
  }
  for(let i=1;i<=n;i++) constrain(i,i-1)
  for(let i=n-1;i>=0;i--) constrain(i,i+1)
  for(let i=1;i<n;i++) {
    const limit=Math.min(s[i],2-s[i])*k
    const d=Math.min(limit,Math.max(-limit,(upper[i]+lower[i])/2))
    x[i]=(s[i]-d)/2
    y[i]=(s[i]+d)/2
  }
  const slopes=x.slice(1).map((a,i)=>(y[i+1]-y[i])/(a-x[i]))
  const m=[slopes[0]]
  for(let i=1;i<n;i++) m.push(2/(1/slopes[i-1]+1/slopes[i]))
  m.push(slopes.at(-1))
  return (p,reverse=false)=>{
    if(!(p>0)) return 0
    if(p>=1) return 1
    const coords=reverse?y:x
    let i=0,j=n
    while(j-i>1) {
      const mid=(i+j)>>1
      if(coords[mid]<=p) i=mid
      else j=mid
    }
    const w=x[j]-x[i]
    // Monotone cubic Hermite interpolation gives both sides of a block
    // boundary the same velocity, without overshooting the next block.
    const value=t=>y[i]+(y[j]-y[i])*t*t*(3-2*t)
        +w*t*(1-t)*((1-t)*m[i]-t*m[j])
    if(!reverse) return value((p-x[i])/w)
    let lo=0,hi=1
    for(let k=0;k<24;k++) {
      const mid=(hi+lo)/2
      if(value(mid)<p) lo=mid
      else hi=mid
    }
    return x[i]+w*(lo+hi)/2
  }
}
