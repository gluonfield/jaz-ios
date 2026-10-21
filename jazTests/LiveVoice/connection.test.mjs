import { afterEach, expect, test } from 'bun:test'
import { setTimeout as delay } from 'node:timers/promises'
import { VoiceSession } from '../../jaz/Features/Voice/Web/session.js'
import duplicateTurns from './duplicate-turn.json'
import { receive } from '../../jaz/Features/Voice/Web/bridge.js'

const originals = new Map()
let currentSession

function replace(name, value) {
  originals.set(name, Object.getOwnPropertyDescriptor(globalThis, name))
  Object.defineProperty(globalThis, name, { configurable: true, writable: true, value })
}

afterEach(() => {
  currentSession?.dispose()
  for (const [name, descriptor] of originals) {
    if (descriptor) {
      Object.defineProperty(globalThis, name, descriptor)
    } else {
      delete globalThis[name]
    }
  }
  originals.clear()
})

function fixture(provider = 'openai', staleAnswer = false) {
  const native = []
  const wire = []
  const states = []
  const track = { enabled: true, stopped: false, stop() { this.stopped = true } }
  const media = { getTracks: () => [track], getAudioTracks: () => [track] }
  const snapshot = {
    session: { id: 'thread', title: 'Voice', status: 'running', runtime_ref: { agent: 'codex', cwd: '/work' } },
    messages: [],
    events: [],
    latest_event_seq: 0,
    acp_state: 'running',
  }
  const channel = {
    readyState: 'open',
    send(data) {
      const event = JSON.parse(data)
      wire.push(event)
      if (event.type.endsWith('context.append')) {
        queueMicrotask(() => this.onmessage({ data: JSON.stringify({ type: event.type + 'ed', delegation_item_id: event.delegation_item_id }) }))
      }
      if (event.type === 'session.close') {
        queueMicrotask(() => this.onmessage({ data: JSON.stringify({ type: 'session.closed' }) }))
      }
    },
    close() {
      this.readyState = 'closed'
    },
  }
  let audio
  replace('window', { webkit: { messageHandlers: { liveVoice: { postMessage(message) {
    native.push(message)
    if (message.type !== 'request') {
      return
    }
    let value = null
    if (message.operation === 'snapshot') {
      value = structuredClone(snapshot)
    } else if (message.operation === 'connect') {
      value = { provider, model: 'provider-owned', sdp: 'answer' }
    } else if (message.operation === 'input') {
      const context = message.body.contexts[0]
      snapshot.messages.push({
        id: 'user', seq: snapshot.messages.length + 1, role: 'user', content: message.body.message, created_at: new Date().toISOString(),
        blocks: [{ type: 'voice_context', id: context.id, request_id: context.request_id }],
      })
    } else if (message.operation === 'answer') {
      const permission = snapshot.acp_permissions.find((permission) => permission.id === message.body.request_id)
      if (staleAnswer) {
        permission.status = 'cancelled'
        snapshot.acp_state = 'idle'
        snapshot.session.status = 'idle'
        queueMicrotask(() => receive({ type: 'response', id: message.id, error: 'pending permission request not found', status: 400 }))
        return
      }
      permission.status = 'selected'
    }
    queueMicrotask(() => receive({ type: 'response', id: message.id, value }))
  } } } } })
  replace('navigator', { mediaDevices: { getUserMedia: async () => media } })
  replace('Audio', class extends EventTarget {
    constructor() {
      super()
      audio = this
    }
    play() {
      return Promise.resolve()
    }
    pause() {}
  })
  replace('AudioContext', class {
    createAnalyser() {
      return {}
    }
    createMediaStreamSource() {
      return { connect() {} }
    }
    resume() {
      return Promise.resolve()
    }
    close() {
      return Promise.resolve()
    }
  })
  replace('RTCPeerConnection', class {
    iceGatheringState = 'complete'
    createDataChannel(name) {
      expect(name).toBe('oai-events')
      return channel
    }
    addTrack() {}
    createOffer() {
      return Promise.resolve({ type: 'offer', sdp: 'offer' })
    }
    async setLocalDescription(offer) {
      this.localDescription = offer
    }
    async setRemoteDescription(answer) {
      expect(answer).toEqual({ type: 'answer', sdp: 'answer' })
      queueMicrotask(() => channel.onmessage({ data: JSON.stringify({ type: 'session.started' }) }))
    }
    close() {}
  })
  currentSession = new VoiceSession('thread', (state) => states.push(state))
  const emit = (event) => channel.onmessage({ data: JSON.stringify(event) })
  return { session: currentSession, native, wire, states, track, snapshot, audio: () => audio, emit }
}

test('a spoken clarification answers once and a bot reply reaches voice before idle', async () => {
  const f = fixture()
  f.snapshot.session.source_type = 'bot'
  f.session.start()
  await delay(5)
  f.emit({ type: 'input_transcript.added', item: { text: 'Who manufactures like Adrian?' } })
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: 'Who manufactures like Adrian?' } })
  f.emit({ type: 'delegation.created', item: { id: 'research', target: 'client', content: [{ type: 'input_text', text: 'Who manufactures like Adrian?' }] } })
  await delay(5)
  const permission = { id: 'question', status: 'pending', questions: [{ id: 'manufacturer', question: 'Do you mean Hadrian?' }] }
  f.snapshot.acp_permissions = [permission]
  const subscription = f.native.find((event) => event.type === 'subscribe')
  receive({ type: 'event', id: subscription.id, value: { type: 'permission_request', session_id: 'thread', permission } })
  await delay(5)
  f.emit({ type: 'input_transcript.added', item: { text: 'Yeah' } })
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: 'Yeah' } })
  const choice = JSON.stringify({ type: 'answer_question', request_id: 'question', question_id: 'manufacturer', answer: 'Yeah' })
  f.emit({ type: 'delegation.created', item: { id: 'answer', target: 'client', content: [{ type: 'input_text', text: choice }] } })
  await delay(5)
  const answers = f.native.filter((event) => event.operation === 'answer')
  expect(answers).toHaveLength(1)
  expect(answers[0].body).toEqual({ request_id: 'question', answers: { manufacturer: { answers: ['Yeah'] } } })
  expect(permission.status).toBe('selected')
  f.emit({ type: 'delegation.created', item: { id: 'duplicate', target: 'client', content: [{ type: 'input_text', text: choice }] } })
  await delay(5)
  expect(f.native.filter((event) => event.operation === 'input')).toHaveLength(1)
  receive({ type: 'event', id: subscription.id, value: {
    type: 'room_message', session_id: 'thread', seq: 10, at: new Date().toISOString(),
    room_message: { speaker: 'bot', bot_id: 'thread', text: 'I only searched memory and asked a clarification.' },
  } })
  const spoken = f.wire.filter((event) => event.channel === 'speakable').map((event) => event.content[0].text).join('')
  expect(spoken).toContain('I only searched memory')
  expect(f.snapshot.acp_state).toBe('running')
})

test('continuous call signals natively, deduplicates delegation, journals final speech and closes media', async () => {
  const f = fixture()
  f.session.start()
  await delay(5)
  expect(f.states.at(-1).phase).toBe('listening')
  expect(f.native.find((event) => event.operation === 'connect').body).toMatchObject({ sdp: 'offer' })
  expect(f.native.find((event) => event.operation === 'connect').body.model).toBeUndefined()
  f.emit({ type: 'input_transcript.added', item: { text: 'Check the files' } })
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: 'Check the changed files.' } })
  const delegation = { type: 'delegation.created', item: { id: 'delegation-1', target: 'client', content: [{ type: 'input_text', text: 'Check the changed files.' }] } }
  f.emit(delegation)
  f.emit(delegation)
  await delay(5)
  const tasks = f.native.filter((event) => event.operation === 'input')
  expect(tasks).toHaveLength(1)
  expect(tasks[0].body.message).toBe('Check the changed files.')
  expect(tasks[0].body.contexts[0]).toMatchObject({ type: 'voice', request_id: 'delegation-1' })
  const speech = f.native.filter((event) => event.type === 'transcript')
  expect(speech.at(-1).value.text).toBe('Check the changed files.')
  expect(speech.map((event) => event.final)).toEqual([false, true])
  expect(f.native.some((event) => event.operation === 'transcript')).toBe(false)
  f.session.mute()
  f.session.muteSpeaker()
  expect(f.track.enabled).toBe(false)
  expect(f.audio().muted).toBe(true)
  f.session.end()
  await delay(5)
  expect(f.wire.at(-1)).toEqual({ type: 'session.close' })
  expect(f.track.stopped).toBe(true)
  expect(f.states.at(-1).phase).toBe('off')
  expect(f.native.some((event) => event.type === 'unsubscribe')).toBe(true)
})

test.each(['openai', 'openai-api-key'])('typed requests on %s preserve backend identity and deliver through session context', async (provider) => {
  const f = fixture(provider)
  f.session.start()
  await delay(5)
  expect(f.session.sendText('  Please summarize the changes  ')).toBe(true)
  await delay(5)
  const typed = f.native.find((event) => event.type === 'transcript')
  const request = f.native.find((event) => event.operation === 'input')
  expect(typed.value.text).toBe('Please summarize the changes')
  expect(typed.final).toBe(true)
  expect(request.body.contexts[0].id).toBe(typed.value.call_id)
  expect(request.body.contexts[0].request_id).toBeTruthy()
  expect(request.body.message).toBe(typed.value.text)
  const subscription = f.native.find((event) => event.type === 'subscribe')
  receive({
    type: 'event', id: subscription.id,
    value: { type: 'acp_message', session_id: 'thread', seq: 1, at: new Date().toISOString(), content: 'Finished.\n', projection_key: 'answer', acp: { id: 'thread', state: 'running' } },
  })
  expect(f.wire.some((event) => event.delegation_item_id || event.delegation_id)).toBe(false)
  expect(f.wire.some((event) => event.type === 'delegation.context.append')).toBe(false)
  expect(f.wire.some((event) => provider === 'openai'
    ? event.type === 'session.context.append' && event.channel === 'speakable'
    : event.type === 'session.commentary.append')).toBe(true)
  const texts = f.wire.map((event) => provider === 'openai' ? event.content?.[0]?.text : event.content)
  expect(texts.some((text) => text?.includes('Agent request accepted:'))).toBe(true)
  expect(texts.some((text) => text?.includes('The user typed:'))).toBe(false)
})

test('text is rejected before start and after close so the native draft can be preserved', async () => {
  const f = fixture()
  expect(f.session.sendText('Keep this draft')).toBe(false)
  f.session.start()
  await delay(5)
  f.emit({ type: 'session.closed' })
  expect(f.session.sendText('Keep this draft')).toBe(false)
  expect(f.native.some((event) => event.type === 'transcript')).toBe(false)
  expect(f.native.some((event) => event.operation === 'input')).toBe(false)
})

test('typing during a spoken turn preserves both transcript identities and the final speech', async () => {
  const f = fixture()
  f.session.start()
  await delay(5)
  f.emit({ type: 'input_transcript.added', item: { text: 'Check the repository' } })
  const spoken = f.native.find((event) => event.type === 'transcript').value
  expect(f.session.sendText('Include the tests.')).toBe(true)
  const typed = f.native.filter((event) => event.type === 'transcript').at(-1).value
  expect(typed.id).not.toBe(spoken.id)
  await delay(5)
  const request = f.native.find((event) => event.operation === 'input')
  expect(request.body.contexts[0].text).toBe('User: Check the repository\nUser: Include the tests.')
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: 'Check the repository carefully.' } })
  const final = f.native.filter((event) => event.type === 'transcript').at(-1).value
  expect(final).toEqual({ ...spoken, text: 'Check the repository carefully.' })
})

const answerChoice = JSON.stringify({ type: 'answer_question', request_id: 'question', question_id: 'manufacturer', answer: 'Yeah' })

test.each(['Before that, did you spawn an agent?', 'Stop working on this'])('pending clarification keeps ordinary routing for %s', async (text) => {
  const f = fixture()
  f.snapshot.acp_permissions = [{ id: 'question', status: 'pending', questions: [{ id: 'manufacturer', question: 'Do you mean Hadrian?' }] }]
  f.session.start()
  await delay(5)
  f.emit({ type: 'input_transcript.added', item: { text } })
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: text } })
  f.emit({ type: 'delegation.created', item: { id: 'ordinary', target: 'client', content: [{ type: 'input_text', text }] } })
  await delay(5)
  expect(f.native.filter((event) => event.operation === 'answer')).toHaveLength(0)
  expect(f.native.filter((event) => event.operation === 'input').map((event) => event.body.message)).toEqual([text])
})

test('cancelled clarification falls back once through native admission with its original context', async () => {
  const f = fixture('openai', true)
  f.snapshot.acp_permissions = [{ id: 'question', status: 'pending', questions: [{ id: 'manufacturer', question: 'Do you mean Hadrian?' }] }]
  f.session.start()
  await delay(5)
  f.emit({ type: 'input_transcript.added', item: { text: 'Yeah' } })
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: 'Yeah' } })
  const event = { type: 'delegation.created', item: { id: 'answer', target: 'client', content: [{ type: 'input_text', text: answerChoice }] } }
  f.emit(event)
  f.emit(event)
  await delay(10)
  const inputs = f.native.filter((event) => event.operation === 'input')
  expect(f.native.filter((event) => event.operation === 'answer')).toHaveLength(1)
  expect(inputs).toHaveLength(1)
  expect(inputs[0].body.message).toBe('Yeah')
  expect(inputs[0].body.contexts[0].text).toBe('User: Yeah')
})


test('captured same-turn retry after idle is admitted once and a late bot reply is forwarded', async () => {
  const f = fixture()
  f.snapshot.session.source_type = 'bot'
  f.session.start()
  await delay(5)
  const text = duplicateTurns[0].item.content[0].text
  f.emit({ type: 'input_transcript.added', item: { text } })
  f.emit({ type: 'turn.done', turn: { role: 'user', transcript: text } })
  f.emit(duplicateTurns[0])
  await delay(5)
  const subscription = f.native.find((event) => event.type === 'subscribe')
  const agent = (value) => {
    f.snapshot.events.push(value)
    f.snapshot.latest_event_seq = value.seq
    receive({ type: 'event', id: subscription.id, value })
  }
  const answer = 'I only searched memory and asked a clarification. I had not started a research thread.'
  agent({ type: 'room_message', session_id: 'thread', seq: 1, at: new Date().toISOString(), room_message: { speaker: 'bot', bot_id: 'thread', text: answer } })
  await delay(5)
  f.snapshot.session.status = 'idle'
  f.snapshot.acp_state = 'idle'
  agent({ type: 'acp', session_id: 'thread', seq: 2, at: new Date().toISOString(), acp: { id: 'thread', state: 'idle' } })
  await delay(5)
  f.emit(duplicateTurns[1])
  await delay(5)
  expect(f.native.filter((event) => event.operation === 'input')).toHaveLength(1)
  expect(f.wire.map((event) => event.content?.[0]?.text ?? '').join('')).not.toContain('finished without a written answer')
  agent({ type: 'room_message', session_id: 'thread', seq: 7, at: new Date().toISOString(), room_message: { speaker: 'bot', bot_id: 'thread', text: answer } })
  await delay(5)
  const replies = f.wire.filter((event) => event.channel === 'speakable').map((event) => event.content[0].text)
  expect(replies.filter((text) => text === answer)).toHaveLength(2)
})
