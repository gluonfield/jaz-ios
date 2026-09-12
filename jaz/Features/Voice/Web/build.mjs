import { readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

const entrypoint = fileURLToPath(new URL('./main.js', import.meta.url))
const result = await Bun.build({
  entrypoints: [entrypoint],
  target: 'browser',
  format: 'iife',
  minify: false,
})
if (!result.success) {
  throw new AggregateError(result.logs, 'Could not bundle live voice')
}
const script = await result.outputs[0].text()
const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; media-src blob:; connect-src 'none'">
<title>Jaz live voice transport</title>
</head>
<body><script>${script.replaceAll('</script', '<\\/script')}</script></body>
</html>
`
const output = fileURLToPath(new URL('../live-voice.html', import.meta.url))
if (process.argv.includes('--check')) {
  if (await readFile(output, 'utf8') !== html) {
    throw new Error('live-voice.html is stale. Run bun jaz/Features/Voice/Web/build.mjs')
  }
} else {
  await writeFile(output, html)
}
