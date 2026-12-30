const $ = id => document.getElementById(id)
const background = chrome.runtime.connect()
const ask = (want, rest) => background.postMessage({ want, ...rest })

const outcomes = { added: 'Added to Orizuru', known: 'Already in Orizuru' }

function state({ step, outcome, paper }) {
  switch (step) {
    case 'reading': return ['busy', 'Reading the page']
    case 'adding': return ['busy', 'Finding out which paper this is']
    case 'unsure': return ['none', 'No paper found on this page']
    case 'unknown': return ['bad', "Orizuru isn't connected to this browser yet"]
    case 'problem': return paper ? ['good', outcomes[outcome]] : ['bad', "This couldn't be saved"]
    default: return ['good', outcomes[outcome] ?? 'Saved']
  }
}

function pdf({ step, paper, closed }) {
  if (!paper || paper.isPage) return null
  if (paper.hasPDF) return ['good', 'PDF saved']
  if (step === 'pdf') return ['busy', 'Getting the PDF']
  if (step === 'looking') return ['busy', 'Looking for a free PDF elsewhere']
  if (step !== 'done') return null
  return ['none', closed ? `No PDF yet. Open the PDF at ${closed} and press this button there.` : 'No PDF found. If you open one, press this button there.']
}

const helps = {
  unsure: () => 'On a list or a search page, open one of the papers first.',
  unknown: () => 'In Orizuru, open Settings, choose Browser and set this one up.',
  problem: view => view.problem,
}

function put(id, text) {
  $(id).hidden = !text
  $(id).textContent = text ?? ''
}

function line(mark, word, [kind, text]) {
  mark.className = `mark ${kind}`
  word.textContent = text
}

background.onMessage.addListener(view => {
  const { step, paper, collections = [] } = view
  line($('mark'), $('word'), state(view))
  put('title', paper?.title)
  put('byline', paper?.byline)
  put('help', helps[step]?.(view))
  const file = pdf(view)
  $('pdf').hidden = !file
  if (file) line(...$('pdf').children, file)
  $('collections').hidden = !paper || !collections.length
  shelve(collections)
  $('keep').hidden = step !== 'unsure'
  $('show').hidden = !paper
  document.querySelector('footer').hidden = !paper && step !== 'unsure'
})

/// Only redrawn when something changed, so the keyboard keeps its place.
let drawn = ''
function shelve(collections) {
  const now = JSON.stringify(collections)
  if (now === drawn) return
  drawn = now
  const place = document.activeElement?.dataset?.id
  $('shelves').replaceChildren(...collections.map(({ id, name, depth, on }) => {
    const label = document.createElement('label'), box = document.createElement('input'), text = document.createElement('span')
    Object.assign(box, { type: 'checkbox', checked: on })
    box.dataset.id = id
    box.addEventListener('change', () => ask('collect', { collection: id, on: box.checked }))
    text.textContent = name
    label.style.paddingLeft = `${8 + depth * 16}px`
    label.append(box, text)
    return label
  }))
  if (place) document.querySelector(`[data-id="${CSS.escape(place)}"]`)?.focus()
}

$('keep').addEventListener('click', () => ask('keep'))
$('show').addEventListener('click', () => { ask('show'); setTimeout(close, 150) })
