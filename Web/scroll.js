// A single curve in normalized scroll coordinates. Its inverse is used when
// the user changes sides. Both axes have endpoints, even with sparse anchors.
export function scrollMap(points) {
  const x=[0],y=[0]
  for (const [a,b] of points) {
    if (!(a>0 && b>0 && a<1 && b<1)) continue
    const u=a-x.at(-1),v=b-y.at(-1)
    // Fold coincident baselines, running headers and abrupt layout outliers
    // into the interval between the two surrounding reliable anchors.
    if (u<1e-7 || v<1e-7 || v>u*6 || u>v*6 || (1-b)>6*(1-a) || (1-a)>6*(1-b)) continue
    x.push(a); y.push(b)
  }
  x.push(1); y.push(1)
  const n=x.length-1
  // A page break can occupy a third of a screen for a single source line.
  // Spread the change over neighbouring lines on both sides. In the rotated
  // coordinates s=x+y, d=y-x, |Δd|≤Δs/3 bounds both secant speeds to 2x.
  const s=x.map((v,i)=>v+y[i])
  const upper=x.map((v,i)=>y[i]-v),lower=upper.slice()
  function constrain(i,j) {
    const limit=Math.abs(s[i]-s[j])/3
    upper[i]=Math.min(upper[i],upper[j]+limit)
    lower[i]=Math.max(lower[i],lower[j]-limit)
  }
  for(let i=1;i<=n;i++) constrain(i,i-1)
  for(let i=n-1;i>=0;i--) constrain(i,i+1)
  for(let i=1;i<n;i++) {
    const limit=Math.min(s[i],2-s[i])/3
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
