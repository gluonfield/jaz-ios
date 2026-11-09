import { afterEach, expect, test } from 'bun:test'
import { nativeVoiceHost, receive } from '../../jaz/Features/Voice/Web/bridge.js'

const originalWindow = Object.getOwnPropertyDescriptor(globalThis, 'window')
afterEach(() => {
  if (originalWindow) {
    Object.defineProperty(globalThis, 'window', originalWindow)
  } else {
    delete globalThis.window
  }
})

function native() {
  const messages = []
  globalThis.window = { webkit: { messageHandlers: { liveVoice: { postMessage: (message) => messages.push(message) } } } }
  return { messages, host: nativeVoiceHost() }
}

test('cancellation discards late replies and HTTP status survives the native boundary', async () => {
  const { host, messages } = native()
  const abort = new AbortController()
  const cancelled = host.sendTask('thread', 'Keep the request', [], abort.signal)
  const sent = messages.at(-1)
  abort.abort()
  await expect(cancelled).rejects.toMatchObject({ name: 'AbortError' })
  expect(messages.at(-1)).toEqual({ type: 'cancel', id: sent.id })
  receive({ type: 'response', id: sent.id, value: 'late reply' })
  const rejected = host.sendTask('thread', 'Retry the request', [], new AbortController().signal)
  receive({ type: 'response', id: messages.at(-1).id, error: 'Temporarily unavailable', status: 503 })
  await expect(rejected).rejects.toMatchObject({ message: 'Temporarily unavailable', status: 503 })
  expect(messages.filter((message) => message.type === 'cancel')).toHaveLength(1)
})

test('Claude forwards raw setup context and keeps event subscriptions disposable', async () => {
  const { host, messages } = native()
  const events = []
  const stop = host.claude.onEvent((id, data) => events.push({ id, data }))
  const started = host.claude.start('call', { sdp: 'v=0\r\noffer', voice: 'buttery', context: 'Canonical server instructions' }, {
    sessionId: 'thread', context: 'Raw chat context', signal: new AbortController().signal,
  })
  const sent = messages.at(-1)
  expect(sent.body.options).toEqual({ sdp: 'v=0\r\noffer', context: 'Raw chat context' })
  receive({ type: 'response', id: sent.id, value: 'v=0\r\nanswer' })
  expect(await started).toBe('v=0\r\nanswer')
  receive({ type: 'claude_event', id: 'call', data: '{"type":"transcript_interim"}' })
  stop()
  receive({ type: 'claude_event', id: 'call', data: '{"type":"jaz_disconnected"}' })
  expect(events).toEqual([{ id: 'call', data: '{"type":"transcript_interim"}' }])
})

test('empty backend history satisfies the shared engine snapshot contract', async () => {
  const { host, messages } = native()
  const read = host.readSession('thread', new AbortController().signal)
  receive({ type: 'response', id: messages.at(-1).id, value: {
    session: { id: 'thread' }, messages: null, events: null, latest_event_seq: 0,
  } })
  expect(await read).toEqual({ session: { id: 'thread' }, messages: [], events: [], latest_event_seq: 0 })
})
