import { post } from './bridge.js'
import { getSessionMessagesPage } from "./bridge.js";
import { saveVoiceTranscript, sendVoiceTask } from "./bridge.js";
import { VoiceConnection } from "./connection.js";
import { openSessionEvents } from "./bridge.js";
import { VoiceTaskStream } from "./taskStream.js";
import { VoiceRecorder } from "./recorder.js";
import { VoiceTranscriptWriter } from "./writer.js";
export const initialVoiceState = { phase: "off", muted: false, speakerMuted: false, working: false, error: "", analyser: null };

export class VoiceSession {
  sessionId;
  onState;
  refresh;
  state = initialVoiceState;
  connection;
  stop = () => {};
  transcript;
  sendText = () => false;
  get phase() {
    return this.state.phase;
  }
  constructor(sessionId, onState, refresh) {
    this.sessionId = sessionId;
    this.onState = onState;
    this.refresh = refresh;
    this.transcript = new VoiceTranscriptWriter((messages) => saveVoiceTranscript(sessionId, messages), () => {
      this.update({});
      this.refresh();
    });
  }
  update(change) {
    this.state = { ...this.state, ...change };
    this.onState({ ...this.state, error: [this.state.error, this.transcript.error].filter(Boolean).join(" ") });
  }
  start = () => {
    this.stop();
    this.connection?.dispose();
    this.connection = undefined;
    const abort = new AbortController;
    const recorder = new VoiceRecorder;
    const seen = new Set;
    const pending = new Map;
    const clientRequests = new Set;
    const append = (text, speak, id) => connection.append(text, speak, clientRequests.has(id) ? undefined : id);
    let submit = Promise.resolve();
    let undeliveredContext = "";
    let followError = "";
    const stream = new VoiceTaskStream({
      read: () => getSessionMessagesPage(this.sessionId, { turns: 32 }, abort.signal),
      subscribe: (after, onEvent, onConnection) => openSessionEvents(this.sessionId, after, onEvent, onConnection)
    }, recorder.callId, append, (working, error) => {
      this.update({ working, ...error || this.state.error === followError ? { error } : {} });
      followError = error;
    });
    this.stop = () => {
      this.transcript.flush();
      abort.abort();
      stream.stop();
    };
    this.update({ ...initialVoiceState, phase: "connecting" });
    const delegate = (event) => {
      if (seen.has(event.id)) {
        return;
      }
      const request = recorder.request(event);
      if (!request) {
        pending.set(event.id, event);
        return;
      }
      pending.delete(event.id);
      seen.add(event.id);
      submit = submit.then(async () => {
        if (abort.signal.aborted) {
          return;
        }
        undeliveredContext = [undeliveredContext, request.context || `User: ${request.text}`].filter(Boolean).join(`
`);
        const contexts = [{ type: "voice", id: recorder.callId, request_id: event.id, text: undeliveredContext }];
        const task = { id: event.id, callId: recorder.callId };
        await sendVoiceTask(this.sessionId, request.text, contexts, abort.signal);
        undeliveredContext = "";
        if (abort.signal.aborted) {
          return;
        }
        this.update({ error: "", working: true });
        append(`Agent request accepted: ${JSON.stringify({ request: request.text, status: "running" })}`, false, event.id);
        stream.follow(task);
        this.refresh();
      }).catch((error) => {
        if (abort.signal.aborted) {
          return;
        }
        append(`The agent request failed: ${error.message}`, true, event.id);
        this.update({ error: error.message });
      });
    };
    this.sendText = (text) => {
      if (abort.signal.aborted || this.state.phase !== 'listening' || !text.trim()) {
        return false;
      }
      const message = recorder.accept({ type: 'transcript_done', role: 'user', text: text.trim() });
      if (message) {
        post({ type: 'transcript', value: message });
        this.transcript.append(message, true);
      }
      const id = crypto.randomUUID();
      clientRequests.add(id);
      delegate({ type: 'delegation', id, text: text.trim() });
      return true;
    };
    let connection;
    try {
      connection = new VoiceConnection((event) => {
        if (this.connection !== connection) {
          return;
        }
        if (event.type === "closed" || event.type === "error") {
          const error = event.type === "error" && !abort.signal.aborted ? event.message : "";
          this.stop();
          connection.dispose();
          this.connection = undefined;
          this.update({ ...initialVoiceState, phase: error ? "error" : "off", error });
          return;
        }
        if (event.type === "transcript" || event.type === "transcript_done") {
          const message = recorder.accept(event);
          if (message) {
            post({ type: "transcript", value: message });
            this.transcript.append(message, event.type === "transcript_done");
          }
        }
        if (abort.signal.aborted) {
          return;
        }
        switch (event.type) {
          case "ready": {
            this.update({ phase: "listening", analyser: connection.analyser });
            stream.start();
            break;
          }
          case "transcript":
          case "transcript_done":
            for (const delegation of pending.values()) {
              delegate(delegation);
            }
            break;
          case "delegation":
            delegate(event);
            break;
        }
      });
      this.connection = connection;
      connection.start(() => stream.context()).catch((error) => {
        if (abort.signal.aborted) {
          return;
        }
        connection.dispose();
        this.connection = undefined;
        this.stop();
        this.update({ phase: "error", analyser: null, error: error.message });
      });
    } catch (error) {
      this.stop();
      this.update({ ...initialVoiceState, phase: "error", error: `Voice couldn't start: ${error.message}` });
    }
  };
  end = () => {
    if (!this.connection) {
      this.dismiss();
      return;
    }
    this.stop();
    this.update({ phase: "ending", muted: true });
    this.connection?.end();
  };
  dismiss = () => {
    this.stop();
    this.connection?.dispose();
    this.connection = undefined;
    this.update(initialVoiceState);
  };
  mute = () => {
    const muted = !this.state.muted;
    this.connection?.mute(muted);
    this.update({ muted });
  };
  muteSpeaker = () => {
    const speakerMuted = !this.state.speakerMuted;
    this.connection?.muteSpeaker(speakerMuted);
    this.update({ speakerMuted });
  };
  dispose() {
    this.onState = () => {};
    this.stop();
    this.connection?.dispose();
    this.connection = undefined;
  }
}
