import { readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

// The viewer bundles the Office views the desktop app
// ships, with their packages resolved from its installed frontend, so both
// draw a file the same way and iOS adds no package of its own.
const frontend = process.env.JAZ_FRONTEND_DIR
  ?? fileURLToPath(new URL('../../../../../../jaz/frontend', import.meta.url))
const renderer = `${frontend}/src/renderer/src`
const version = async (name) => JSON.parse(await readFile(`${frontend}/node_modules/${name}/package.json`, 'utf8')).version

const result = await Bun.build({
  entrypoints: [fileURLToPath(new URL('./viewer.tsx', import.meta.url))],
  target: 'browser',
  format: 'esm',
  minify: true,
  define: { 'process.env.NODE_ENV': '"production"' },
  plugins: [{
    name: 'desktop-frontend',
    setup(build) {
      build.onResolve({ filter: /^@\// }, ({ path }) => ({ path: Bun.resolveSync(`./${path.slice(2)}`, renderer) }))
      build.onResolve({ filter: /^@shared\// }, ({ path }) => ({ path: Bun.resolveSync(`./${path.slice(8)}`, `${frontend}/src/shared`) }))
      build.onResolve({ filter: /^(react|react-dom)(\/|$)/ }, ({ path }) => ({ path: Bun.resolveSync(path, frontend) }))
    },
  }],
})
if (!result.success) {
  throw new AggregateError(result.logs, 'Could not bundle the document viewer')
}
const output = async (kind) => (await Promise.all(result.outputs.filter((file) => file.path.endsWith(kind)).map((file) => file.text()))).join('\n')
const script = (await output('.js')).replace(/[ \t]+$/gm, '')
const desktopCSS = await output('.css')

// The desktop views are written over Tailwind's reset: cells are sized with
// their borders inside, and the formula bar is a bare text area.
const reset = `
*, ::before, ::after { box-sizing: border-box; margin: 0; padding: 0; border: 0 solid; }
button, textarea { border-radius: 0; background-color: transparent; color: inherit; font: inherit; }
`
// The views style themselves, apart from the few utility classes the Word
// view carries and the worksheet tabs, which follow `SpreadsheetFileView`.
const css = `
html, body, #root { height: 100%; }
body { background: var(--color-bg); color: var(--color-ink); font-family: var(--font-sans); -webkit-text-size-adjust: 100%; }
.presentation { display: flex; height: 100%; flex-direction: column; }
.stage { flex: 1; container-type: size; display: flex; justify-content: center; align-items: center; overflow: hidden; }
.stage [aria-label=Slide] { position: relative; overflow: hidden; color-scheme: light; color: black; background: white; }
.stage .size-full { position: absolute; inset: 0; }
.presentation nav { display: flex; align-items: center; justify-content: space-between; border-top: 1px solid var(--color-border); }
.presentation button { min-width: 100px; min-height: 48px; color: var(--color-primary-strong); }
.presentation button:disabled { color: var(--color-ink-3); }
.presentation details { max-height: 30%; padding: 12px 16px; overflow: auto; }
.presentation details p { margin-top: 8px; white-space: pre-wrap; }
.workbook { display: flex; height: 100%; min-height: 0; flex-direction: column; }
/* A finger pans the grid; desktop's drag to select a range needs a pointer. */
.spreadsheet-scroll { touch-action: pan-x pan-y; }
.worksheets { display: flex; height: 36px; flex-shrink: 0; align-items: stretch; border-top: 1px solid var(--color-border); background: var(--color-surface); font-size: 12px; }
.worksheets [role=tablist] { display: flex; min-width: 0; flex: 1; overflow-x: auto; scrollbar-width: none; }
.worksheets button { flex-shrink: 0; padding: 0 16px; border: 0; border-right: 1px solid var(--color-border); background: transparent; color: var(--color-ink-2); font: inherit; }
.worksheets button[aria-selected=true] { background: var(--color-bg); color: var(--color-primary-strong); font-weight: 500; box-shadow: inset 0 -2px var(--color-primary); }
.worksheets span { display: flex; flex-shrink: 0; align-items: center; padding: 0 12px; color: var(--color-ink-3); font-size: 11px; }
.relative { position: relative; }
.h-full { height: 100%; }
.absolute { position: absolute; }
.inset-0 { inset: 0; }
.size-full { width: 100%; height: 100%; }
.border-0 { border: 0; }
.invisible { visibility: hidden; }
[role=status], [role=alert] { display: none; }
`
const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; base-uri 'none'; form-action 'none'">
<meta name="generator" content="xlsx ${await version('xlsx')}, docx-preview ${await version('docx-preview')}, pptx-renderer ${await version('@gluonfield/pptx-renderer')}">
<title>Jaz document viewer</title>
<style id="theme"></style>
<style>${reset}${desktopCSS}${css}</style>
</head>
<body><div id="root"></div><script type="module">${script.replaceAll('</script', '<\\/script')}</script></body>
</html>
`
const file = fileURLToPath(new URL('../document-viewer.html', import.meta.url))
if (process.argv.includes('--check')) {
  if (await readFile(file, 'utf8') !== html) {
    throw new Error('document-viewer.html is stale. Run bun jaz/Features/Chat/Web/build.mjs')
  }
} else {
  await writeFile(file, html)
}
