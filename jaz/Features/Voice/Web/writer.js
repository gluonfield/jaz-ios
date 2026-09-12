export class VoiceTranscriptWriter {
  save;
  changed;
  pending = new Map;
  saving;
  timer;
  retryDelay = 1000;
  error = "";
  constructor(save, changed) {
    this.save = save;
    this.changed = changed;
  }
  append(message, final = false) {
    this.pending.set(`${message.call_id}:${message.id}`, message);
    clearTimeout(this.timer);
    if (final) {
      this.flush();
    } else {
      this.timer = setTimeout(() => void this.flush(), 250);
    }
  }
  flush() {
    clearTimeout(this.timer);
    if (!this.pending.size) {
      return this.saving ?? Promise.resolve();
    }
    this.saving ??= this.drain().finally(() => {
      this.saving = undefined;
      if (this.pending.size && !this.error) {
        this.flush();
      }
    });
    return this.saving;
  }
  async drain() {
    try {
      while (this.pending.size) {
        const batch = [];
        let bytes = 2;
        for (const entry of this.pending.entries()) {
          const size = new TextEncoder().encode(JSON.stringify(entry[1])).length + 1;
          if (batch.length && (batch.length === 32 || bytes + size > 256 * 1024)) {
            break;
          }
          batch.push(entry);
          bytes += size;
        }
        await this.save(batch.map(([, message]) => message));
        for (const [key, message] of batch) {
          if (this.pending.get(key) === message) {
            this.pending.delete(key);
          }
        }
        this.retryDelay = 1000;
        this.error = "";
        this.changed();
      }
    } catch (error) {
      this.error = `Couldn't save voice conversation: ${error.message}. Retrying…`;
      this.timer = setTimeout(() => void this.flush(), this.retryDelay);
      this.retryDelay = Math.min(this.retryDelay * 2, 30000);
      this.changed();
    }
  }
}
