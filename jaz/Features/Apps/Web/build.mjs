import { readFile, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

// The host bundles the AppBridge the desktop app ships, resolved from its
// installed frontend, so both hosts speak the same MCP Apps version and iOS
// adds no package of its own.
const frontend = process.env.JAZ_FRONTEND_DIR
  ?? fileURLToPath(new URL('../../../../../../jaz/frontend', import.meta.url))
const bridgePackage = JSON.parse(await readFile(`${frontend}/node_modules/@modelcontextprotocol/ext-apps/package.json`, 'utf8'))

const entrypoint = fileURLToPath(new URL('./main.js', import.meta.url))
const result = await Bun.build({
  entrypoints: [entrypoint],
  target: 'browser',
  format: 'iife',
  minify: true,
  plugins: [{
    name: 'desktop-frontend-packages',
    setup(build) {
      build.onResolve({ filter: /^(?:@modelcontextprotocol\/(?:ext-apps\/|core$)|zod$)/ }, ({ path }) => ({
        path: Bun.resolveSync(path, frontend),
      }))
    },
  }],
})
if (!result.success) {
  throw new AggregateError(result.logs, 'Could not bundle the MCP app host')
}
const script = await result.outputs[0].text()
const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
<meta name="generator" content="@modelcontextprotocol/ext-apps ${bridgePackage.version}">
<title>Jaz MCP app host</title>
<style>
html, body { margin: 0; height: 100%; overflow: hidden; background: transparent; }
iframe { position: fixed; inset: 0; width: 100%; height: 100%; border: 0; display: block; opacity: 0; transition: opacity 150ms; }
iframe.ready { opacity: 1; }
</style>
</head>
<body><script>${script.replaceAll('</script', '<\\/script')}</script></body>
</html>
`
const output = fileURLToPath(new URL('../mcp-app-host.html', import.meta.url))
if (process.argv.includes('--check')) {
  if (await readFile(output, 'utf8') !== html) {
    throw new Error('mcp-app-host.html is stale. Run bun jaz/Features/Apps/Web/build.mjs')
  }
} else {
  await writeFile(output, html)
}
