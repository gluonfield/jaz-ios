import { VoiceSession } from 'jaz-voice-engine'
import { nativeVoiceHost, post, receive } from './bridge.js'

let session
let meter
let analysers = []
const levels = new Uint8Array(256)

function update(state) {
  const { analyser, outputAnalyser, transcript: _transcript, ...status } = state
  analysers = [analyser, outputAnalyser].filter(Boolean)
  post({ type: 'state', value: { ...status, working: state.activity !== null } })
  clearInterval(meter)
  if (analysers.length) {
    meter = setInterval(() => {
      let level = 0
      for (const analyser of analysers) {
        analyser.getByteTimeDomainData(levels)
        let sum = 0
        for (const sample of levels) {
          sum += ((sample - 128) / 128) ** 2
        }
        level = Math.max(level, Math.sqrt(sum / levels.length) * 5)
      }
      post({ type: 'level', value: Math.min(1, level) })
    }, 60)
  }
}

window.jazVoice = {
  receive,
  command(command, value) {
    if (command === 'start') {
      session?.dispose()
      session = new VoiceSession(value, update, () => {}, nativeVoiceHost())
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
