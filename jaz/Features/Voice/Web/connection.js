import { OpenAIVoiceSignaling } from "./openaiSignaling.js";
import { ClaudeVoiceSignaling } from "./claudeSignaling.js";
import { requestMicrophone } from "./microphone.js";

export class VoiceConnection {
  onEvent;
  trace;
  settings;
  peer = new RTCPeerConnection;
  signaling;
  abort = new AbortController;
  microphone;
  audio = new Audio;
  context = new AudioContext;
  ending = false;
  closed = false;
  timer;
  analyser = this.context.createAnalyser();
  constructor(onEvent, trace, settings) {
    this.onEvent = onEvent;
    this.trace = trace;
    this.settings = settings;
    this.audio.autoplay = true;
    for (const type of ["playing", "waiting", "pause", "ended"]) {
      this.audio.addEventListener(type, () => this.trace(`playback_${type}`, { detail: this.audio.muted ? "muted media element" : "media element" }));
    }
    this.analyser.fftSize = 256;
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
    const settings = this.settings;
    if (this.closed || this.ending) {
      return;
    }
    const event = (event) => {
      if (this.closed) {
        return;
      }
      if (event.type === "ready") {
        clearTimeout(this.timer);
      }
      if (event.type === "closed" || event.type === "error") {
        this.dispose();
      }
      this.onEvent(event);
    };
    this.signaling = settings.provider === "claude" ? new ClaudeVoiceSignaling(this.peer, event, this.trace) : new OpenAIVoiceSignaling(this.peer, event, this.trace);
    if (this.closed || this.ending) {
      return;
    }
    await this.peer.setLocalDescription(await this.peer.createOffer());
    await this.gatherICE();
    if (this.closed || this.ending) {
      return;
    }
    const sdp = this.peer.localDescription?.sdp;
    if (!sdp) {
      throw new Error("Could not prepare the microphone connection.");
    }
    await this.signaling.start(sdp, chatContext);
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
  }
  append(text, speak = false, delegationId, sourceSeq) {
    this.signaling?.append(text, speak, delegationId, sourceSeq);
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
    if (this.signaling) {
      this.signaling.end();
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
    this.abort.abort();
    this.microphone?.getTracks().forEach((track) => track.stop());
    this.audio.pause();
    this.audio.srcObject = null;
    this.signaling?.dispose();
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
