import { useMemo, useState } from 'react'
import { createRoot } from 'react-dom/client'
import SpreadsheetGrid from '@/components/session/SpreadsheetGrid'
import WordFileView from '@/components/session/WordFileView'
import { readSpreadsheet, type SpreadsheetSheet } from '@/lib/spreadsheet'

// Shows one spreadsheet or Word document for the iOS reader with the
// desktop's own grid and document views. Native code supplies the file's
// bytes and where in it to open; this page reaches no network.
type Opened =
  | { kind: 'spreadsheet'; sheets: SpreadsheetSheet[]; sheet?: string; range?: string }
  | { kind: 'word'; data: ArrayBuffer }

const native = window.webkit.messageHandlers.jazViewer
const root = createRoot(document.getElementById('root')!)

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

// Each file opens in a view of its own, so nothing of the last one is left.
let opens = 0
function show(opened: Opened) {
  opens += 1
  root.render(opened.kind === 'word'
    ? <Word key={opens} data={opened.data} />
    : <Workbook key={opens} sheets={opened.sheets} initialSheet={opened.sheet} initialSelection={opened.range} />)
}

// What the Word view last told native code: '', 'opened' or 'failed'.
let word = ''

window.jazViewer = {
  theme(css: string) {
    document.getElementById('theme')!.textContent = css
  },
  open({ kind, data, sheet, range }: { kind: 'spreadsheet' | 'word'; data: string; sheet?: string; range?: string }) {
    word = ''
    try {
      if (kind === 'word') {
        // A page is wider than a phone: lay it out whole and let the person zoom in.
        if (screen.width < 840) document.querySelector('meta[name=viewport]')!.setAttribute('content', 'width=840')
        show({ kind, data: bytes(data) })
      } else {
        const sheets = readSpreadsheet(bytes(data))
        if (!sheets.length) throw new Error('Empty workbook.')
        show({ kind, sheets, sheet, range })
        native.postMessage({ type: 'opened' })
      }
    } catch (error) {
      native.postMessage({ type: 'failed', message: error instanceof Error ? error.message : String(error) })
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
