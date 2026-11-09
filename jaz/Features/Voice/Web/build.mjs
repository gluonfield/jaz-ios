import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises'
import { dirname, join, posix, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const web = dirname(fileURLToPath(import.meta.url))
const root = resolve(web, '../../../..')
const lockPath = join(web, 'source.lock.json')
const output = resolve(web, '../live-voice.html')
const args = process.argv.slice(2)
const check = args.includes('--check')
const argument = (name) => args.includes(name) ? args[args.indexOf(name) + 1] : undefined
const pin = argument('--pin')
if (check && pin) {
  throw new Error('--check cannot change the pinned source')
}
const previous = await readFile(lockPath, 'utf8').then(JSON.parse).catch((error) => {
  if (!pin || error.code !== 'ENOENT') {
    throw error
  }
  return {}
})
const commit = pin ?? previous.commit
if (!/^[a-f0-9]{40}$/.test(commit ?? '')) {
  throw new Error('Pin a full canonical Git commit with --pin <commit>')
}
const bunVersion = pin ? Bun.version : previous.bunVersion
if (Bun.version !== bunVersion) {
  throw new Error(`Use pinned Bun ${bunVersion}; running ${Bun.version}`)
}
const source = resolve(argument('--source') ?? process.env.JAZ_VOICE_SOURCE ?? resolve(root, '../../jaz'))
const git = (...parameters) => execFileSync('git', ['--no-replace-objects', '-C', source, ...parameters], { maxBuffer: 64 * 1024 * 1024 })
if (git('rev-parse', `${commit}^{commit}`).toString().trim() !== commit) {
  throw new Error('Canonical source does not contain the pinned commit')
}
const scratch = join(root, 'runs/live-voice-source')
await mkdir(scratch, { recursive: true })
const tree = await realpath(await mkdtemp(join(scratch, 'build-')))
const sha256 = (value) => createHash('sha256').update(value).digest('hex')
const wrappers = ['main.js', 'bridge.js', 'build.mjs']
const shellSha256 = sha256((await Promise.all(wrappers.map(async (name) => `${name}\0${await readFile(join(web, name), 'utf8')}`))).join('\0'))
try {
  const archive = git('archive', '--format=tar', commit, 'frontend/src/renderer/src/lib', 'frontend/src/shared')
  execFileSync('tar', ['-xf', '-', '-C', tree], { input: archive })
  const lib = 'frontend/src/renderer/src/lib/'
  const entry = `${lib}voice/session.ts`
  const pureHelpers = new Set([`${lib}sessionEvents.ts`, `${lib}taskSurface.ts`, `${lib}sessionPermissions.ts`])
  const result = await Bun.build({
    entrypoints: [join(web, 'main.js')],
    target: 'browser',
    format: 'iife',
    minify: false,
    plugins: [{
      name: 'pinned-jaz-voice',
      setup(build) {
        build.onResolve({ filter: /.*/ }, (item) => {
          if (item.path === 'jaz-voice-engine') {
            return { path: entry, namespace: 'canonical' }
          }
          const importer = item.importer.replace(/^canonical:/, '')
          if (!item.path.startsWith('@/') && !importer.startsWith('frontend/')) {
            return
          }
          let path
          if (item.path.startsWith('@/')) {
            path = `frontend/src/renderer/src/${item.path.slice(2)}`
          } else if (item.path.startsWith('.')) {
            path = posix.normalize(posix.join(posix.dirname(importer), item.path))
          } else {
            throw new Error(`Unexpected runtime dependency in shared voice: ${item.path}`)
          }
          path = posix.normalize(path)
          if (!path.endsWith('.ts')) {
            path += '.ts'
          }
          if (!path.startsWith(`${lib}voice/`) && !pureHelpers.has(path)) {
            throw new Error(`Shared voice runtime import escaped its boundary: ${path}`)
          }
          return { path, namespace: 'canonical' }
        })
        build.onLoad({ filter: /.*/, namespace: 'canonical' }, async (item) => {
          const file = await realpath(join(tree, item.path))
          if (!file.startsWith(`${tree}/`)) {
            throw new Error('Shared voice source link escaped the pinned archive')
          }
          return { contents: await readFile(file, 'utf8'), loader: 'ts' }
        })
      },
    }],
  })
  if (!result.success) {
    throw new AggregateError(result.logs, 'Could not bundle pinned shared voice')
  }
  const script = await result.outputs[0].text()
  if ([root, source, tree].some((path) => script.includes(path))) {
    throw new Error('Shared voice output contains a local checkout path')
  }
  const html = `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="jaz-voice-source" content="${commit}">
<meta name="jaz-voice-bun" content="${bunVersion}">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; media-src blob:; connect-src 'none'">
<title>Jaz live voice transport</title>
</head>
<body><script>${script.replaceAll('</script', '<\\/script')}</script></body>
</html>
`
  const lock = { commit, bunVersion, shellSha256, bundleSha256: sha256(html) }
  if (check) {
    if (await readFile(output, 'utf8') !== html || JSON.stringify(previous) !== JSON.stringify(lock)) {
      throw new Error('Shared voice bundle or lock is stale. Rebuild from the pinned source.')
    }
  } else {
    await writeFile(output, html)
    await writeFile(lockPath, JSON.stringify(lock, null, 2) + '\n')
  }
} finally {
  await rm(tree, { recursive: true, force: true })
}
