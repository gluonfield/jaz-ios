import { connectVoice } from "./bridge.js";
import { decodeVoiceEvent, voiceContextEvents } from "./protocol.js";
import { requestMicrophone } from "./microphone.js";

export class VoiceConnection {
  onEvent;
  trace;
  peer = new RTCPeerConnection;
  channel = this.peer.createDataChannel("oai-events");
  abort = new AbortController;
  microphone;
  audio = new Audio;
  context = new AudioContext;
  provider;
  appends = new Map;
  ready = false;
  ending = false;
  closed = false;
  timer;
  analyser = this.context.createAnalyser();
  constructor(onEvent, trace) {
    this.onEvent = onEvent;
    this.trace = trace;
    this.audio.autoplay = true;
    for (const type of ["playing", "waiting", "pause", "ended"]) {
      this.audio.addEventListener(type, () => this.trace(`playback_${type}`, { detail: this.audio.muted ? "muted media element" : "media element" }));
    }
    this.analyser.fftSize = 256;
    this.channel.onmessage = ({ data }) => {
      if (this.closed)
        return;
      try {
        const raw = JSON.parse(data);
        if (["delegation.context.appended", "session.context.appended", "session.thinking.appended", "session.commentary.appended"].includes(raw.type)) {
          const key = this.provider === "openai" ? raw.delegation_item_id ?? "" : raw.client_event_id;
          const queue = this.appends.get(key);
          const sent = queue?.shift();
          clearTimeout(sent?.timer);
          this.trace("append_ack", { event_id: sent?.event.event_id, source_seq: sent?.sourceSeq, request_id: raw.delegation_item_id ?? raw.delegation_id, provider_start_ms: raw.start_ms, provider_end_ms: raw.end_ms, detail: sent ? raw.type : `Unmatched ${raw.type}` });
          if (queue?.length) {
            this.sendContext(key);
          } else {
            this.appends.delete(key);
          }
        }
        if (raw.type === "turn.created" || raw.type === "turn.done") {
          this.trace(raw.type, { user_turn_id: raw.turn?.id, provider_start_ms: raw.turn?.start_ms, provider_end_ms: raw.turn?.end_ms, detail: raw.turn?.role });
        }
        const event = decodeVoiceEvent(data);
        if (!event || this.closed)
          return;
        if (event.type === "error") {
          this.trace("provider_error", { detail: event.message.slice(0, 512) });
        }
        if (event.type === "ready") {
          this.ready = true;
          clearTimeout(this.timer);
        }
        if (event.type === "closed")
          this.dispose();
        this.onEvent(event);
      } catch {
        this.fail("The voice provider sent an invalid event.");
      }
    };
    this.channel.onclose = () => {
      if (this.closed)
        return;
      if (this.ending) {
        this.dispose();
        this.onEvent({ type: "closed" });
      } else
        this.fail("Voice disconnected. Start voice again to reconnect.");
    };
    this.peer.onconnectionstatechange = () => {
      if (this.peer.connectionState === "failed")
        this.fail("Voice disconnected. Start voice again to reconnect.");
    };
    this.peer.ontrack = ({ track }) => {
      if (track.kind !== "audio" || this.closed)
        return;
      const stream = new MediaStream([track]);
      this.audio.srcObject = stream;
      this.context.createMediaStreamSource(stream).connect(this.analyser);
      this.audio.play().catch(() => this.fail("Audio playback was blocked. Start voice again to allow playback."));
    };
  }
  async start(loadContext) {
    this.timer = setTimeout(() => this.fail("Connecting voice timed out. Please try again."), 45000);
    const [chatContext] = await Promise.all([loadContext(), this.prepareMicrophone()]);
    if (this.closed || this.ending)
      return;
    const sdp = this.peer.localDescription?.sdp;
    if (!sdp)
      throw new Error("Could not prepare the microphone connection.");
    const result = await connectVoice(sdp, chatContext, this.abort.signal);
    if (this.closed || this.ending)
      return;
    if (result?.provider === "claude")
      throw new Error("Claude voice requires Jaz Desktop. Choose an OpenAI connection in Voice settings.");
    if (result?.provider !== "openai" && result?.provider !== "openai-api-key")
      throw new Error("This voice connection is unavailable on iPhone. Choose an OpenAI connection in Voice settings.");
    if (typeof result.sdp !== "string" || !/^v=0\r?\n/.test(result.sdp))
      throw new Error("The voice provider returned an invalid connection answer. Please try again.");
    this.provider = result.provider;
    await this.peer.setRemoteDescription({ type: "answer", sdp: result.sdp });
  }
  async prepareMicrophone() {
    await this.context.resume();
    if (this.closed || this.ending)
      return;
    const microphone = await requestMicrophone();
    if (this.closed || this.ending) {
      microphone.getTracks().forEach((track) => track.stop());
      return;
    }
    this.microphone = microphone;
    for (const track of microphone.getAudioTracks()) {
      this.peer.addTrack(track, microphone);
      track.onended = () => this.fail("Microphone disconnected. Start voice again to reconnect.");
    }
    this.context.createMediaStreamSource(microphone).connect(this.analyser);
    await this.peer.setLocalDescription(await this.peer.createOffer());
    await this.gatherICE();
    if (this.closed || this.ending)
      return;
  }
  append(text, speak = false, delegationId, sourceSeq) {
    if (this.ending || this.closed)
      return;
    if (!this.ready || !this.provider || this.channel.readyState !== "open") {
      this.trace("context_failed", { request_id: delegationId, source_seq: sourceSeq });
      this.fail("Voice could not receive the agent result. It remains available in the chat.");
      return;
    }
    if (sourceSeq !== undefined) {
      this.trace("result_available", { request_id: delegationId, source_seq: sourceSeq });
    }
    for (const event of voiceContextEvents(this.provider, text, speak, delegationId)) {
      if (this.closed)
        return;
      const key = this.provider === "openai" ? delegationId ?? "" : event.event_id;
      const queue = this.appends.get(key) ?? [];
      queue.push({ event, sourceSeq });
      this.appends.set(key, queue);
      if (queue.length === 1) {
        this.sendContext(key);
      }
    }
  }
  sendContext(key) {
    const next = this.appends.get(key)?.[0];
    if (!next)
      return;
    const { event, sourceSeq } = next;
    try {
      this.channel.send(JSON.stringify(event));
      this.trace("context_sent", { event_id: event.event_id, request_id: "delegation_item_id" in event ? event.delegation_item_id : event.delegation_id ?? undefined, source_seq: sourceSeq, detail: event.type });
      next.timer = setTimeout(() => this.fail("Voice did not acknowledge the agent update. It remains available in the chat."), 15000);
    } catch {
      this.fail("Voice could not receive the agent result. It remains available in the chat.");
    }
  }
  mute(muted) {
    this.microphone?.getAudioTracks().forEach((track) => {
      track.enabled = !muted;
    });
  }
  muteSpeaker(muted) {
    this.audio.muted = muted;
  }
  end() {
    if (this.closed || this.ending)
      return;
    this.ending = true;
    this.mute(true);
    this.audio.muted = true;
    clearTimeout(this.timer);
    if (this.ready && this.channel.readyState === "open") {
      this.channel.send(JSON.stringify({ type: "session.close" }));
      this.timer = setTimeout(() => {
        this.dispose();
        this.onEvent({ type: "closed" });
      }, 3000);
    } else {
      this.dispose();
      this.onEvent({ type: "closed" });
    }
  }
  dispose() {
    if (this.closed)
      return;
    this.closed = true;
    clearTimeout(this.timer);
    for (const queue of this.appends.values()) {
      clearTimeout(queue[0]?.timer);
    }
    this.appends.clear();
    this.abort.abort();
    this.microphone?.getTracks().forEach((track) => track.stop());
    this.audio.pause();
    this.audio.srcObject = null;
    this.channel.close();
    this.peer.close();
    this.context.close();
  }
  fail(message) {
    if (this.closed)
      return;
    this.trace("connection_failed", { detail: message });
    this.dispose();
    this.onEvent({ type: "error", message });
  }
  gatherICE() {
    if (this.peer.iceGatheringState === "complete")
      return Promise.resolve();
    return new Promise((resolve, reject) => {
      const cleanup = () => {
        this.peer.removeEventListener("icegatheringstatechange", changed);
        this.abort.signal.removeEventListener("abort", aborted);
        clearTimeout(timeout);
      };
      const changed = () => {
        if (this.peer.iceGatheringState !== "complete")
          return;
        cleanup();
        resolve();
      };
      const aborted = () => {
        cleanup();
        reject(new DOMException("Voice ended", "AbortError"));
      };
      const timeout = setTimeout(() => {
        cleanup();
        reject(new Error("Microphone connection timed out."));
      }, 1e4);
      this.peer.addEventListener("icegatheringstatechange", changed);
      this.abort.signal.addEventListener("abort", aborted, { once: true });
      changed();
      if (this.abort.signal.aborted)
        aborted();
    });
  }
}
