// Presses the button in a real browser, and checks that the paper and its PDF end up in Orizuru.
// First `mac/build.sh test`, then `node browser/test.mjs chrome` or `firefox`. Nothing of yours is used or changed.
import { spawn, spawnSync } from 'node:child_process'
import { createServer } from 'node:http'
import { connect } from 'node:net'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'

const app = join(import.meta.dirname, '../mac/build/OrizuruTest.app')
const button = join(app, 'Contents/Resources/Browser')
const host = 'app.orizuru.mac', extension = 'button@app.orizuru.mac'
const { key } = JSON.parse(readFileSync(join(import.meta.dirname, 'manifest.json')))
const chromeId = [...new Uint8Array(await crypto.subtle.digest('SHA-256', Buffer.from(key, 'base64')))].slice(0, 16).flatMap(b => [b >> 4, b & 15]).map(n => String.fromCharCode(97 + n)).join('')

const folder = mkdtempSync('/tmp/orizuru-button-')
const data = join(folder, 'data')
const sleep = ms => new Promise(done => setTimeout(done, ms))

// MARK: A publisher that only gives PDFs to its own readers

/// A PDF that says one thing.
function pdf(words) {
  const drawing = `BT /F 16 Tf 60 720 Td (${words}) Tj ET`
  const parts = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>', '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F 5 0 R >> >> >>', `<< /Length ${drawing.length} >>\nstream\n${drawing}\nendstream`, '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>']
  let text = '%PDF-1.4\n'
  const places = parts.map((part, i) => { const at = text.length; text += `${i + 1} 0 obj\n${part}\nendobj\n`; return at })
  const start = text.length
  return text + `xref\n0 ${parts.length + 1}\n0000000000 65535 f \n${places.map(at => `${String(at).padStart(10, '0')} 00000 n \n`).join('')}trailer\n<< /Size ${parts.length + 1} /Root 1 0 R >>\nstartxref\n${start}\n%%EOF\n`
}

const papers = { reader: 'Balancing Stones in Changing Winds', visitor: 'How Rivers Round the Stones They Carry' }
const site = createServer((ask, answer) => {
  const [, who, what] = ask.url.split('/')
  const give = (status, type, body, more = {}) => answer.writeHead(status, { 'Content-Type': type, 'Cache-Control': 'no-store', ...more }).end(body)
  if (what === 'paper') return give(200, 'text/html', `<title>A page</title><meta name="citation_title" content="${papers[who]}"><meta name="citation_author" content="Rockwell, Ada"><meta name="citation_publication_date" content="2024"><a href="/elsewhere.pdf">Another paper</a> <a href="/${who}/file.pdf">Download PDF</a>`, { 'Set-Cookie': 'member=yes; Path=/; SameSite=Lax' })
  // One wants to know you, the other wants you to come from its own page.
  const welcome = who === 'reader' ? ask.headers.cookie?.includes('member=yes') : ask.headers.referer?.endsWith('/visitor/paper')
  if (what === 'file.pdf' && welcome) return give(200, 'application/pdf', pdf(papers[who]))
  if (ask.url === '/elsewhere.pdf') return give(200, 'application/pdf', pdf('Something else altogether'))
  if (ask.url === '/blog') return give(200, 'text/html', '<title>My garden</title><p>No paper here.</p>')
  give(403, 'text/html', 'Please log in')
}).listen(0, '127.0.0.1')
await new Promise(done => site.once('listening', done))
const address = `http://127.0.0.1:${site.address().port}`

const note = more => JSON.stringify({ name: host, description: 'Saves papers to Orizuru', path: join(app, 'Contents/MacOS/orizuru-bridge'), type: 'stdio', ...more })
const env = { ...process.env, ORIZURU_DATA: data }

// MARK: Browsers

/// Over its debugging pipe, the only way in which Chrome loads an unpacked extension by itself.
async function chrome() {
  const profile = join(folder, 'profile')
  mkdirSync(join(profile, 'NativeMessagingHosts'), { recursive: true })
  writeFileSync(join(profile, `NativeMessagingHosts/${host}.json`), note({ allowed_origins: [`chrome-extension://${chromeId}/`] }))
  const browser = spawn(process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', ['--headless=new', '--remote-debugging-pipe', '--enable-unsafe-extension-debugging', '--no-first-run', `--user-data-dir=${profile}`, 'about:blank'], { stdio: ['ignore', 'ignore', 'ignore', 'pipe', 'pipe'], env })
  const waiting = new Map()
  let count = 0, heard = ''
  browser.stdio[4].on('data', part => {
    heard += part
    for (let end; (end = heard.indexOf('\0')) >= 0; heard = heard.slice(end + 1)) {
      const { id, error, result } = JSON.parse(heard.slice(0, end))
      if (id) error ? waiting.get(id).reject(new Error(error.message)) : waiting.get(id).resolve(result)
    }
  })
  const send = (method, params = {}, sessionId) => new Promise((resolve, reject) => { waiting.set(++count, { resolve, reject }); browser.stdio[3].write(JSON.stringify({ id: count, method, params, sessionId }) + '\0') })
  const targets = async filter => (await send('Target.getTargets', { filter: [filter] })).targetInfos
  const { id } = await send('Extensions.loadUnpacked', { path: join(button, 'Orizuru Button') })
  if (id !== chromeId) throw new Error(`Chrome calls the button ${id}, and Orizuru expects ${chromeId}`)
  let page
  return {
    async open(url) {
      if (page) await send('Target.closeTarget', { targetId: page })
      page = (await send('Target.createTarget', { url })).targetId
      await sleep(1500)
    },
    async press() { await send('Extensions.triggerAction', { id, targetId: (await targets({ type: 'tab' })).find(tab => tab.url.startsWith(address)).targetId }) },
    async panel(script = "document.body.innerText") {
      const panel = (await targets({})).find(target => target.url.includes('popup.html'))
      if (!panel) return ''
      const { sessionId } = await send('Target.attachToTarget', { targetId: panel.targetId, flatten: true })
      const { result } = await send('Runtime.evaluate', { expression: script, returnByValue: true }, sessionId)
      await send('Target.detachFromTarget', { sessionId }).catch(() => {})
      return result.value ?? ''
    },
    quit() { browser.kill() },
  }
}

/// Over Marionette, which may press buttons outside of the page too.
async function firefox() {
  const hosts = join(homedir(), 'Library/Application Support/Mozilla/NativeMessagingHosts'), file = join(hosts, `${host}.json`)
  if (existsSync(file)) throw new Error('Firefox is already connected to your own Orizuru, so this test leaves it alone.')
  mkdirSync(hosts, { recursive: true })
  writeFileSync(file, note({ allowed_extensions: [extension] }))
  const profile = join(folder, 'profile'), port = 20000 + Math.floor(Math.random() * 20000)
  mkdirSync(profile)
  writeFileSync(join(profile, 'user.js'), Object.entries({ 'marionette.port': port, 'browser.shell.checkDefaultBrowser': false, 'datareporting.policy.dataSubmissionEnabled': false, 'app.update.enabled': false }).map(([name, value]) => `user_pref(${JSON.stringify(name)}, ${JSON.stringify(value)});\n`).join(''))
  const browser = spawn(process.env.FIREFOX ?? '/Applications/Firefox.app/Contents/MacOS/firefox', ['-headless', '-marionette', '-remote-allow-system-access', '-no-remote', '-profile', profile], { stdio: 'ignore', env: { ...env, MOZ_REMOTE_ALLOW_SYSTEM_ACCESS: '1' } })
  let line
  for (let i = 0; i < 200 && !line; i++) {
    line = await new Promise(done => { const socket = connect(port, '127.0.0.1', () => done(socket)); socket.once('error', () => done(null)) })
    if (!line) await sleep(200)
  }
  if (!line) throw new Error("Firefox didn't start")
  const waiting = new Map()
  let count = 0, heard = Buffer.alloc(0)
  line.on('data', part => {
    heard = Buffer.concat([heard, part])
    for (let colon; (colon = heard.indexOf(':')) > 0;) {
      const length = Number(heard.subarray(0, colon)), end = colon + 1 + length
      if (heard.length < end) return
      const message = JSON.parse(heard.subarray(colon + 1, end))
      heard = heard.subarray(end)
      if (Array.isArray(message)) message[2] ? waiting.get(message[1]).reject(new Error(message[2].message)) : waiting.get(message[1]).resolve(message[3])
    }
  })
  const send = (name, params = {}) => new Promise((resolve, reject) => { waiting.set(++count, { resolve, reject }); const text = JSON.stringify([0, count, name, params]); line.write(`${Buffer.byteLength(text)}:${text}`) })
  const inside = async (script, ...args) => {
    await send('Marionette:SetContext', { value: 'chrome' })
    return (await send('WebDriver:ExecuteAsyncScript', { script: `const done = arguments[arguments.length - 1]; const window = Services.wm.getMostRecentWindow('navigator:browser'); (async () => { ${script} })().then(done, error => done('Error: ' + error))`, args, newSandbox: true })).value
  }
  await sleep(500)
  await send('WebDriver:NewSession', { capabilities: { alwaysMatch: {} } })
  await send('Marionette:SetContext', { value: 'chrome' })
  await send('Addon:Install', { path: join(button, 'Orizuru.xpi'), temporary: true })
  return {
    async open(url) {
      await inside("for (const panel of window.document.querySelectorAll('panel')) panel.hidePopup?.()")
      await send('Marionette:SetContext', { value: 'content' })
      await send('WebDriver:Navigate', { url })
      await sleep(700)
    },
    press: () => inside('const { extension } = WebExtensionPolicy.getByID(arguments[0]); await extension.apiManager.global.browserActionFor(extension).triggerAction(window)', extension),
    panel: (script = 'document.body.innerText') => inside(`
      const panel = [...window.document.querySelectorAll('browser')].find(b => b.currentURI?.spec.includes('popup.html') && b.getBoundingClientRect().width > 0)
      if (!panel) return ''
      return await new Promise(done => {
        const hear = message => { panel.messageManager.removeMessageListener('said', hear); done(message.data ?? '') }
        panel.messageManager.addMessageListener('said', hear)
        panel.messageManager.loadFrameScript('data:,' + encodeURIComponent('{ const document = content.document; sendAsyncMessage("said", ' + arguments[0] + ') }'), false)
      })`, script),
    quit() { browser.kill(); rmSync(file, { force: true }) },
  }
}

// MARK: The test

const which = process.argv[2] ?? 'chrome'
let browser, failed = false
async function check(what, page, wanted, work) {
  await browser.open(address + page)
  await browser.press()
  if (work) { await waitFor(work.after); await browser.panel(work.script) }
  const said = await waitFor(wanted)
  const good = wanted.every(words => said.includes(words))
  console.log(`${good ? '✔' : '✘'} ${what}${good ? '' : `\n  wanted: ${wanted.join(', ')}\n  the panel said: ${said || 'nothing'}`}`)
  failed ||= !good
}
async function waitFor(wanted) {
  let said = ''
  for (let i = 0; i < 80; i++) {
    said = String(await browser.panel().catch(error => error.message)).replace(/\s*\n\s*/g, ' | ')
    if (wanted.every(words => said.includes(words))) break
    await sleep(250)
  }
  return said
}

try {
  if (!existsSync(app)) throw new Error('First run mac/build.sh test')
  browser = await { chrome, firefox }[which]()
  // Orizuru isn't running yet, so this also tests that the button opens it.
  await check('a paper, with a PDF for members', '/reader/paper', ['Added to Orizuru', papers.reader, 'Rockwell, 2024', 'PDF saved'])
  await check('a PDF that wants you to come from its page', '/visitor/paper', ['Added to Orizuru', papers.visitor, 'PDF saved'])
  await check('a paper that was saved before', '/reader/paper', ['Already in Orizuru', papers.reader, 'PDF saved'])
  await check('a PDF that is open itself', '/reader/file.pdf', ['Already in Orizuru', papers.reader, 'PDF saved'])
  await check('a page that is no paper, after asking', '/blog', ['Added to Orizuru', 'My garden'], { after: ['No paper found on this page'], script: "document.getElementById('keep').click()" })
  const kept = readdirSync(join(data, 'files')).filter(name => name.endsWith('.pdf')).length
  if (kept !== 2) { failed = true; console.log(`✘ Orizuru has ${kept} PDFs instead of 2`) } else console.log('✔ both PDFs are in Orizuru')
} catch (error) {
  failed = true
  console.log(`✘ ${error.message}`)
} finally {
  browser?.quit()
  spawnSync('pkill', ['-f', `${app}/Contents/MacOS/Orizuru`])
  site.close()
  await sleep(500)
  rmSync(folder, { recursive: true, force: true, maxRetries: 5 })
}
console.log(failed ? `${which}: something is wrong` : `${which}: all good`)
process.exit(failed ? 1 : 0)
