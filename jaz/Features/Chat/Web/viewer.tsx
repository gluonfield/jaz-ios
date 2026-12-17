import { useEffect, useMemo, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { SlideCanvas } from '@/components/session/SlideCanvas'
import { readDeck } from '@/components/session/pptxDeck'
import SpreadsheetGrid, { spreadsheetDigitWidth } from '@/components/session/SpreadsheetGrid'
import WordFileView from '@/components/session/WordFileView'
import { readSpreadsheet, type SpreadsheetSheet } from '@/lib/spreadsheet'

// Native code supplies the file and opening location. The bundled desktop
// renderers work offline within the viewer's content security policy.
const native = window.webkit.messageHandlers.jazViewer
function failed(error: unknown) {
  native.postMessage({ type: 'failed', message: error instanceof Error ? error.message : String(error) })
}
const root = createRoot(document.getElementById('root')!, { onUncaughtError: failed })

function bytes(base64: string): ArrayBuffer {
  const binary = atob(base64)
  const data = new Uint8Array(binary.length)
  for (let index = 0; index < binary.length; index += 1) data[index] = binary.charCodeAt(index)
  return data.buffer
}

// The desktop's worksheet tabs (`SpreadsheetFileView`).
function Workbook({ sheets, initialSheet, initialSelection }: { sheets: SpreadsheetSheet[]; initialSheet?: string; initialSelection?: string }) {
  const [selected, setSelected] = useState(initialSheet ?? '')
  const sheet = sheets.find((item) => item.name === selected) ?? sheets[0]
  return <div className="workbook">
    <SpreadsheetGrid key={sheet.name} sheet={sheet} initialSelection={!initialSheet || sheet.name === initialSheet ? initialSelection : undefined} />
    <div className="worksheets">
      <div role="tablist" aria-label="Worksheets">
        {sheets.map((item) => <button key={item.name} type="button" role="tab" aria-selected={item === sheet} onClick={() => setSelected(item.name)}>{item.name}</button>)}
      </div>
      <span>Read only</span>
    </div>
  </div>
}

function Word({ data }: { data: ArrayBuffer }) {
  const load = useMemo(() => async () => data, [data])
  return <WordFileView load={load} visible />
}

function Presentation({ deck, page }: { deck: Awaited<ReturnType<typeof readDeck>>; page: number }) {
  const { model, notes } = deck
  const count = model.slides.length
  const [index, setIndex] = useState(Math.max(0, Math.min(page - 1, count - 1)))
  useEffect(() => { native.postMessage({ type: 'opened' }) }, [])
  const aspect = model.width / model.height
  return <div className="presentation">
    <div className="stage">
      <div role="group" aria-label="Slide" style={{ aspectRatio: aspect, width: `min(100%, ${100 * aspect}cqh)` }}>
        <SlideCanvas model={model} slide={model.slides[index]} />
      </div>
    </div>
    {notes[index] && <details><summary>Speaker notes</summary><p>{notes[index]}</p></details>}
    <nav aria-label="Slides">
      <button aria-label="Previous slide" disabled={!index} onClick={() => setIndex(index - 1)}>Previous</button>
      <span aria-live="polite">{index + 1} of {count}</span>
      <button aria-label="Next slide" disabled={index === count - 1} onClick={() => setIndex(index + 1)}>Next</button>
    </nav>
  </div>
}

let opening: AbortController | undefined
let opens = 0
// What the Word view last told native code: '', 'opened' or 'failed'.
let word = ''

window.jazViewer = {
  theme(css: string) {
    document.getElementById('theme')!.textContent = css
  },
  async open({ kind, data, sheet, range, page }: { kind: 'spreadsheet' | 'word' | 'presentation'; data: string; sheet?: string; range?: string; page?: string }) {
    const key = ++opens
    opening?.abort()
    opening = new AbortController()
    const { signal } = opening
    word = ''
    try {
      if (kind === 'presentation') {
        const deck = await readDeck(bytes(data), signal)
        if (!signal.aborted) root.render(<Presentation key={key} deck={deck} page={Number(page) || 1} />)
      } else if (kind === 'word') {
        // A page is wider than a phone: lay it out whole and let the person zoom in.
        if (screen.width < 840) document.querySelector('meta[name=viewport]')!.setAttribute('content', 'width=840')
        root.render(<Word key={key} data={bytes(data)} />)
      } else {
        const sheets = readSpreadsheet(bytes(data), spreadsheetDigitWidth)
        if (!sheets.length) throw new Error('Empty workbook.')
        root.render(<Workbook key={key} sheets={sheets} initialSheet={sheet} initialSelection={range} />)
        native.postMessage({ type: 'opened' })
      }
    } catch (error) {
      if (!signal.aborted) failed(error)
    }
  },
}

// The Word view draws its pages after it has read the file, and reports a
// file it cannot read in the page; native code shows its own error for it.
new MutationObserver(() => {
  const state = document.querySelector('[role=alert]') ? 'failed' : document.querySelector('iframe:not(.invisible)') ? 'opened' : ''
  if (state === word) return
  word = state
  if (state === 'failed') native.postMessage({ type: 'failed', message: 'This file is not a readable Word document.' })
  if (state === 'opened') native.postMessage({ type: 'opened' })
}).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['role', 'class'] })

native.postMessage({ type: 'ready' })
