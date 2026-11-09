export class VoiceMeter {
  samples = new Uint8Array(256)
  lastInput = -Infinity
  lastOutput = -Infinity

  read(analyser) {
    if (!analyser) return 0
    analyser.getByteTimeDomainData(this.samples)
    let sum = 0
    for (const sample of this.samples) sum += ((sample - 128) / 128) ** 2
    return Math.min(1, Math.sqrt(sum / this.samples.length) * 5)
  }

  sample(state, now) {
    const input = state.muted ? 0 : this.read(state.inputAnalyser)
    const output = state.speakerMuted ? 0 : this.read(state.analyser)
    if (input > 0.12) this.lastInput = now
    if (output > 0.06) this.lastOutput = now
    return {
      input, output,
      inputActive: !state.muted && now - this.lastInput < 450,
      outputActive: !state.speakerMuted && now - this.lastOutput < 300,
    }
  }
}
