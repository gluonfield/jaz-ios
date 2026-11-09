import { expect, test } from 'bun:test'
import { VoiceMeter } from '../../jaz/Features/Voice/Web/meter.js'

const signal = (amplitude) => ({ getByteTimeDomainData: (samples) => samples.fill(128 + amplitude) })

test('assistant playback never activates the microphone indicator', () => {
  const meter = new VoiceMeter()
  const result = meter.sample({ inputAnalyser: signal(0), analyser: signal(32) }, 100)
  expect(result.input).toBe(0)
  expect(result.inputActive).toBe(false)
  expect(result.output).toBe(1)
  expect(result.outputActive).toBe(true)
})

test('microphone activity survives brief pauses and expires after silence', () => {
  const meter = new VoiceMeter()
  expect(meter.sample({ inputAnalyser: signal(16) }, 0).inputActive).toBe(true)
  expect(meter.sample({ inputAnalyser: signal(0) }, 400).inputActive).toBe(true)
  expect(meter.sample({ inputAnalyser: signal(0) }, 451).inputActive).toBe(false)
})

test('muted channels report no level or activity', () => {
  const meter = new VoiceMeter()
  const state = { inputAnalyser: signal(32), analyser: signal(32) }
  meter.sample(state, 0)
  const result = meter.sample({ ...state, muted: true, speakerMuted: true }, 20)
  expect(result).toEqual({ input: 0, output: 0, inputActive: false, outputActive: false })
  expect(new VoiceMeter().sample({}, 0).inputActive).toBe(false)
})
