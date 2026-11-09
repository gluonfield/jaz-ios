import { VoiceMeter } from './meter.js'
import { VoiceSession } from './session.js'
import { post, receive } from './bridge.js'

let session
let meter
let levels = new VoiceMeter()

function update(state) {
  const { analyser, inputAnalyser, ...status } = state
  post({ type: 'state', value: status })
  clearInterval(meter)
  if (analyser || inputAnalyser) {
    meter = setInterval(() => post({ type: 'level', ...levels.sample(state, performance.now()) }), 60)
  } else {
    levels = new VoiceMeter()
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
