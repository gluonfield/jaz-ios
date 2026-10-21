const requests = new Map()
const subscriptions = new Map()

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
    requests.set(id, {
      resolve,
      reject,
      cleanup: () => signal?.removeEventListener('abort', abort),
    })
    signal?.addEventListener('abort', abort, { once: true })
    post({ type: 'request', id, operation, body })
  })
}

export function receive(message) {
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
  if (!subscription) {
    return
  }
  if (message.type === 'event') {
    subscription.onEvent(message.value)
  } else if (message.type === 'connection') {
    subscription.onConnection(message.connected)
  }
}

export function connectVoice(sdp, context, signal) {
  return request('connect', { sdp, context }, signal)
}

export async function getSessionMessagesPage(_sessionID, _options, signal) {
  const snapshot = await request('snapshot', null, signal)
  return {
    ...snapshot,
    messages: snapshot.messages ?? [],
    events: snapshot.events ?? [],
    latest_event_seq: snapshot.latest_event_seq ?? 0,
  }
}

export function sendVoiceTask(_sessionID, message, contexts, signal) {
  return request('input', { message, contexts }, signal)
}

export function answerVoiceQuestion(body) {
  return request('answer', body)
}

export function saveVoiceDiagnostics(records) {
  return request('diagnostics', records)
}

export function openSessionEvents(_sessionID, after, onEvent, onConnection) {
  const id = crypto.randomUUID()
  subscriptions.set(id, { onEvent, onConnection })
  post({ type: 'subscribe', id, after })
  return () => {
    subscriptions.delete(id)
    post({ type: 'unsubscribe', id })
  }
}
