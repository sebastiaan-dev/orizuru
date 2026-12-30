// Hands the page over to Orizuru, and gets the PDF where only a browser gets in. Which paper it is, and where its PDF
// could be, is worked out by Orizuru: this only looks at a page when the button is pressed.
const app = 'app.orizuru.mac'
const partSize = 3 << 20
const patience = 60_000

/// The line to Orizuru. The browser starts it, and Orizuru too if it isn't open.
class Orizuru {
  constructor() {
    this.waiting = new Map()
    this.count = 0
    this.port = chrome.runtime.connectNative(app)
    this.port.onMessage.addListener(answer => {
      // Without a number it's about the connection itself.
      if (answer.id === undefined) return this.fail(new Error(answer.problem))
      this.waiting.get(answer.id)?.resolve(answer)
      this.waiting.delete(answer.id)
    })
    this.port.onDisconnect.addListener(port => {
      const reason = (port.error ?? chrome.runtime.lastError)?.message ?? ''
      this.fail(Object.assign(new Error('Orizuru stopped answering. Try again.'), { unknown: /not found|no such native|forbidden/i.test(reason) }))
    })
  }

  fail(error) {
    this.closed = true
    for (const { reject } of this.waiting.values()) reject(error)
    this.waiting.clear()
  }

  tell(want, rest = {}) { this.port.postMessage({ id: ++this.count, want, ...rest }) }

  async ask(want, rest) {
    const answer = await new Promise((resolve, reject) => {
      this.tell(want, rest)
      this.waiting.set(this.count, { resolve, reject })
    })
    if (answer.problem) throw new Error(answer.problem)
    return answer
  }

  sendPDF(bytes, rest) {
    for (let i = 0; i < bytes.length; i += partSize) this.tell('part', { data: bytes.subarray(i, i + partSize).toBase64() })
    return this.ask('pdf', rest)
  }

  close() { this.closed = true; this.port.disconnect() }
}

/// Saving what one tab shows. It goes on when the panel closes, and opening that again shows how far it is.
class Save {
  constructor(tab) {
    this.tab = tab
    this.panels = new Set()
    this.view = { step: 'reading' }
  }

  get orizuru() { return this.line && !this.line.closed ? this.line : (this.line = new Orizuru()) }

  show(change) {
    Object.assign(this.view, change)
    for (const panel of this.panels) panel.postMessage(this.view)
  }

  /// Runs one step at a time, and hangs up when nobody needs Orizuru anymore.
  async run(work) {
    this.busy = true
    try { await work() } catch (error) { this.show(error.unknown ? { step: 'unknown' } : { step: 'problem', problem: error.message }) }
    this.busy = false
    this.rest()
  }

  rest() { if (!this.busy && !this.panels.size) this.line?.close() }

  took({ outcome, paper, collections, closed }) { this.show({ outcome: outcome === 'done' ? this.view.outcome : outcome, paper, collections, closed }) }

  start = () => this.run(async () => {
    if (!/^https?:/.test(this.tab.url)) throw new Error('Only web pages can be saved. Drop a PDF from this Mac into Orizuru itself.')
    const html = await read(this.tab.id)
    if (html) return this.keep(html)
    // Browsers show PDFs in a page of their own, which can't be read.
    const pdf = await fetchPDF(this.tab.url)
    if (!pdf) throw new Error("This page can't be read.")
    this.show({ step: 'adding' })
    this.took(await this.orizuru.sendPDF(pdf, { url: this.tab.url }))
    this.show({ step: 'done' })
  })

  keepPage = () => this.run(async () => {
    const html = await read(this.tab.id)
    if (!html) throw new Error("This page can't be read.")
    await this.keep(html, true)
  })

  async keep(html, sure = false) {
    this.show({ step: 'adding' })
    const answer = await this.orizuru.ask('page', { url: this.tab.url, html, sure })
    if (answer.outcome === 'unsure') return this.show({ step: 'unsure' })
    this.took(answer)
    if (!answer.paper.hasPDF && !answer.paper.isPage) await this.findPDF(answer)
    this.show({ step: 'done' })
  }

  async findPDF({ paper, copies }) {
    this.show({ step: 'pdf' })
    for (const { url, sure } of copies) {
      const pdf = await fetchPDF(url, this.tab)
      if (!pdf) continue
      const answer = await this.orizuru.sendPDF(pdf, { url, sure, paper: paper.id })
      if (answer.outcome !== 'other') return this.took({ ...answer, outcome: 'done' })
    }
    // Not from here. There may be a free copy somewhere else.
    this.show({ step: 'looking' })
    this.took(await this.orizuru.ask('look', { paper: paper.id }))
  }

  /// From the panel.
  async hear({ want, ...rest }) {
    if (want === 'keep') return this.keepPage()
    try { this.took(await this.orizuru.ask(want, { paper: this.view.paper.id, ...rest })) } catch (error) { this.show({ step: 'problem', problem: error.message }) }
  }
}

/// The page as you see it, or nothing if it's a PDF or the browser keeps it to itself.
async function read(tabId) {
  try {
    const [{ result }] = await chrome.scripting.executeScript({ target: { tabId }, func: () => /html/.test(document.contentType) ? document.documentElement.outerHTML : null })
    return result
  } catch { return null }
}

const isPDF = bytes => new TextDecoder('latin1').decode(bytes.subarray(0, 1024)).includes('%PDF')

async function fetchPDF(url, tab) {
  for (const way of [fetchHere, fetchThere]) {
    const bytes = await way(url, tab).catch(() => null)
    if (bytes && isPDF(bytes)) return bytes
  }
  return null
}

/// With your cookies, so what you may read can be saved. What the browser still has isn't asked for again.
async function fetchHere(url) {
  const response = await fetch(url, { credentials: 'include', cache: 'force-cache', signal: AbortSignal.timeout(patience) })
  return response.ok ? new Uint8Array(await response.arrayBuffer()) : null
}

/// As the page itself, for sites that check where you come from and for tabs with their own cookies.
async function fetchThere(url, tab) {
  if (!tab || new URL(url).origin !== new URL(tab.url).origin) return null
  const [{ result }] = await chrome.scripting.executeScript({
    target: { tabId: tab.id }, args: [url, patience],
    func: async (url, patience) => {
      const response = await fetch(url, { signal: AbortSignal.timeout(patience) })
      if (!response.ok) return null
      const reader = new FileReader()
      const read = new Promise((resolve, reject) => { reader.onload = resolve; reader.onerror = reject })
      reader.readAsDataURL(await response.blob())
      await read
      return reader.result.slice(reader.result.indexOf(',') + 1)
    },
  })
  return result ? Uint8Array.fromBase64(result) : null
}

const saves = new Map()
chrome.tabs.onRemoved.addListener(id => saves.delete(id))

chrome.runtime.onConnect.addListener(async panel => {
  const heard = []
  let save
  panel.onMessage.addListener(message => save ? save.hear(message) : heard.push(message))
  panel.onDisconnect.addListener(() => { panel.gone = true; save?.panels.delete(panel); save?.rest() })
  const [tab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true })
  if (!tab || panel.gone) return
  save = saves.get(tab.id)
  const again = save?.busy && save.tab.url === tab.url
  if (!again) saves.set(tab.id, save = new Save(tab))
  save.panels.add(panel)
  save.show({})
  if (!again) save.start()
})
