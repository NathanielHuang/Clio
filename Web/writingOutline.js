import {extractOutline} from './writingRanges.js'

export function createOutlineTracker(send) {
  let timer = 0
  let lastKey = ''
  let lastActive = -1
  let currentItems = []

  function signature(items) {
    return items.map(i => `${i.level}:${i.line}:${i.from}:${i.text}`).join('\n')
  }

  function flush(view, session, force = false) {
    if (timer) { clearTimeout(timer); timer = 0 }
    if (!view) return
    currentItems = extractOutline(view.state)
    const key = signature(currentItems)
    if (!force && key === lastKey) return
    lastKey = key
    send('outline', {session, items: currentItems})
  }

  function schedule(view, session) {
    if (timer) clearTimeout(timer)
    timer = setTimeout(() => {
      timer = 0
      flush(view, session, false)
    }, 180)
  }

  function updateActive(session, topLine) {
    if (!currentItems.length) return
    let active = currentItems[0]
    for (const item of currentItems) {
      if (item.line <= topLine + 1) active = item
      else break
    }
    if (active.from === lastActive) return
    lastActive = active.from
    send('activeHeading', {session, from: active.from, line: active.line})
  }

  function reset() {
    if (timer) { clearTimeout(timer); timer = 0 }
    lastKey = ''
    lastActive = -1
    currentItems = []
  }

  return {flush, schedule, updateActive, reset, items: () => currentItems}
}
