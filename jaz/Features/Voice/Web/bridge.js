const requests = new Map()
const subscriptions = new Map()
const claudeEvents = new Set()

export function post(message) {
  window.webkit.messageHandlers.liveVoice.postMessage(message)
}

function request(operation, body, signal) {
  if (signal?.aborted) {
    return Promise.reject(new DOMException('Voice ended', 'AbortError'))
  }
  const id = crypto.randomUUID()
  return new Promise((resolve, reject) => {
    const abort = () => {
      requests.delete(id)
      post({ type: 'cancel', id })
      reject(new DOMException('Voice ended', 'AbortError'))
    }
    requests.set(id, { resolve, reject, cleanup: () => signal?.removeEventListener('abort', abort) })
    signal?.addEventListener('abort', abort, { once: true })
    post({ type: 'request', id, operation, body })
  })
}

export function receive(message) {
  if (message.type === 'claude_event') {
    for (const listener of claudeEvents) {
      listener(message.id, message.data)
    }
    return
  }
  if (message.type === 'response') {
    const pending = requests.get(message.id)
    if (!pending) {
      return
    }
    requests.delete(message.id)
    pending.cleanup()
    if (message.error) {
      const error = new Error(message.error)
      error.status = message.status
      pending.reject(error)
    } else {
      pending.resolve(message.value)
    }
    return
  }
  const subscription = subscriptions.get(message.id)
  if (message.type === 'event') {
    subscription?.onEvent(message.value)
  } else if (message.type === 'connection') {
    subscription?.onConnection(message.connected)
  }
}

export function nativeVoiceHost() {
  return {
    getSettings: (signal) => request('settings', null, signal),
    connect: (_sessionID, sdp, context, signal) => request('connect', { sdp, context }, signal),
    async readSession(_sessionID, signal) {
      const snapshot = await request('snapshot', null, signal)
      return { ...snapshot, messages: snapshot.messages ?? [], events: snapshot.events ?? [], latest_event_seq: snapshot.latest_event_seq ?? 0 }
    },
    sendTask: (_sessionID, message, contexts, signal) => request('input', { message, contexts }, signal),
    saveDiagnostics: (_sessionID, records) => request('diagnostics', records),
    transcript: (message, final) => post({ type: 'transcript', value: message, final }),
    subscribeSession(_sessionID, after, onEvent, onConnection) {
      const id = crypto.randomUUID()
      subscriptions.set(id, { onEvent, onConnection })
      post({ type: 'subscribe', id, after })
      return () => {
        subscriptions.delete(id)
        post({ type: 'unsubscribe', id })
      }
    },
    async requestMicrophone() {
      try {
        return await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true, autoGainControl: true } })
      } catch (error) {
        if (error.name === 'NotAllowedError') {
          throw new Error('Allow Jaz to use the microphone in iPhone Settings, then try again.')
        }
        throw error
      }
    },
    claude: {
      start: (id, options, setup) => request('claude', { type: 'start', id, options: { sdp: options.sdp, context: setup.context } }, setup.signal),
      send: (id, data) => request('claude', { type: 'send', id, data }),
      result: (id, toolUseId, text, isError) => request('claude', { type: 'result', id, toolUseId, text, isError }),
      close: (id) => request('claude', { type: 'close', id }),
      onEvent(listener) {
        claudeEvents.add(listener)
        return () => claudeEvents.delete(listener)
      },
    },
  }
}
