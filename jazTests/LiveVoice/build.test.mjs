import { expect, test } from 'bun:test'
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { copyFile, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../..')
const web = 'jaz/Features/Voice/Web'
const source = process.env.JAZ_VOICE_SOURCE ?? resolve(root, '../../jaz')
const run = (project, args, env = {}) => Bun.spawnSync(args, { cwd: project, env: { ...process.env, ...env }, stdout: 'pipe', stderr: 'pipe' })

async function fixture(work) {
  const scratch = join(root, 'runs/voice-build-tests')
  await mkdir(scratch, { recursive: true })
  const temporary = await mkdtemp(join(scratch, 'case-'))
  const project = join(temporary, 'project')
  await mkdir(join(project, web), { recursive: true })
  await mkdir(join(project, 'scripts'), { recursive: true })
  for (const file of [`${web}/main.js`, `${web}/bridge.js`, `${web}/build.mjs`, `${web}/source.lock.json`, 'jaz/Features/Voice/live-voice.html', 'scripts/check-live-voice.py']) {
    await copyFile(join(root, file), join(project, file))
  }
  try {
    await work(project, temporary)
  } finally {
    await rm(temporary, { recursive: true, force: true })
  }
}

test('full check ignores checkout state and local Git replacement refs', async () => {
  await fixture(async (project, temporary) => {
    const clone = join(temporary, 'canonical')
    execFileSync('git', ['clone', '--quiet', '--shared', '--no-checkout', source, clone])
    const lock = JSON.parse(await readFile(join(project, web, 'source.lock.json'), 'utf8'))
    execFileSync('git', ['-C', clone, 'checkout', '--quiet', '--detach', `${lock.commit}^`])
    await writeFile(join(clone, 'frontend/src/renderer/src/lib/voice/session.ts'), 'throw new Error("Unpinned dirty source must never execute")\n')
    execFileSync('git', ['-C', clone, 'replace', lock.commit, `${lock.commit}^`])
    const result = run(project, [process.execPath, `${web}/build.mjs`, '--check', '--source', clone])
    expect(result.exitCode).toBe(0)
  })
}, 15000)

test('app guard rejects source-pin mismatch', async () => {
  await fixture(async (project) => {
    const path = join(project, web, 'source.lock.json')
    const lock = JSON.parse(await readFile(path, 'utf8'))
    lock.commit = '0'.repeat(40)
    await writeFile(path, JSON.stringify(lock))
    expect(run(project, ['/usr/bin/python3', 'scripts/check-live-voice.py']).exitCode).not.toBe(0)
    expect(run(project, [process.execPath, `${web}/build.mjs`, '--check', '--source', source]).exitCode).not.toBe(0)
  })
})

test('source rebuild rejects a changed runtime bundle even with a matching artifact hash', async () => {
  await fixture(async (project) => {
    const bundle = join(project, 'jaz/Features/Voice/live-voice.html')
    const changed = (await readFile(bundle, 'utf8')).replace('</body>', '<script>window.jazVoice = null</script></body>')
    await writeFile(bundle, changed)
    const path = join(project, web, 'source.lock.json')
    const lock = JSON.parse(await readFile(path, 'utf8'))
    lock.bundleSha256 = createHash('sha256').update(changed).digest('hex')
    await writeFile(path, JSON.stringify(lock))
    expect(run(project, ['/usr/bin/python3', 'scripts/check-live-voice.py']).exitCode).toBe(0)
    expect(run(project, [process.execPath, `${web}/build.mjs`, '--check', '--source', source]).exitCode).not.toBe(0)
  })
})
