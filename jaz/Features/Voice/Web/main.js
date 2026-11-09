import { VoiceSession } from './session.js'
import { post, receive } from './bridge.js'

let session
let meter
const levels = new Uint8Array(256)

function levelOf(analyser) {
  analyser.getByteTimeDomainData(levels)
  let sum = 0
  for (const sample of levels) {
    sum += ((sample - 128) / 128) ** 2
  }
  return Math.min(1, Math.sqrt(sum / levels.length) * 5)
}

function update(state) {
  const { analyser, microphoneAnalyser, ...status } = state
  post({ type: 'state', value: status })
  clearInterval(meter)
  if (analyser) {
    meter = setInterval(() => {
      post({ type: 'level', value: levelOf(analyser), microphone: levelOf(microphoneAnalyser) })
    }, 60)
  }
}

window.jazVoice = {
  receive,
  command(command, value) {
    if (command === 'start') {
      session?.dispose()
      session = new VoiceSession(value, update)
      session.start()
    } else if (command === 'end') {
      session?.end()
    } else if (command === 'dispose') {
      session?.dispose()
      clearInterval(meter)
    } else if (command === 'mute') {
      session?.mute()
    } else if (command === 'speaker') {
      session?.muteSpeaker()
    } else if (command === 'text') {
      return session?.sendText(value) ?? false
    }
  },
}

window.addEventListener('pagehide', () => {
  session?.dispose()
  clearInterval(meter)
})

post({ type: 'loaded', secure: isSecureContext, capture: Boolean(navigator.mediaDevices?.getUserMedia) })
