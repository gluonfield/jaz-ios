import { post } from './bridge.js'
import { getSessionMessagesPage } from "./bridge.js";
import { saveVoiceDiagnostics, sendVoiceTask } from "./bridge.js";
import { VoiceConnection } from "./connection.js";
import { openSessionEvents } from "./bridge.js";
import { VoiceTaskStream } from "./taskStream.js";
import { VoiceRecorder } from "./recorder.js";
import { VoiceAdmission } from "./admission.js";
import { VoiceTranscriptWriter } from "./writer.js";
export const initialVoiceState = { phase: "off", muted: false, speakerMuted: false, working: false, error: "", analyser: null, microphoneAnalyser: null };

export class VoiceSession {
  sessionId;
  onState;
  state = initialVoiceState;
  connection;
  diagnostics = new VoiceTranscriptWriter(saveVoiceDiagnostics, () => {});
  stop = () => {};
  sendText = () => false;
  get phase() {
    return this.state.phase;
  }
  constructor(sessionId, onState) {
    this.sessionId = sessionId;
    this.onState = onState;
  }
  update(change) {
    this.state = { ...this.state, ...change };
    this.onState(this.state);
  }
  start = () => {
    this.stop();
    this.connection?.dispose();
    this.connection = undefined;
    const abort = new AbortController;
    const recorder = new VoiceRecorder;
    const started = performance.now();
    const trace = (stage, detail) => this.diagnostics.append({ id: crypto.randomUUID(), call_id: recorder.callId, stage, at: new Date().toISOString(), elapsed_ms: performance.now() - started, ...detail });
    const transcripts = new Set;
    const append = (text, speak, id, sourceSeq) => connection.append(text, speak, id, sourceSeq);
    let submit = Promise.resolve();
    let followError = "";
    const stream = new VoiceTaskStream({
      read: () => getSessionMessagesPage(this.sessionId, { turns: 32 }, abort.signal),
      subscribe: (after, onEvent, onConnection) => openSessionEvents(this.sessionId, after, onEvent, onConnection)
    }, recorder.callId, append, (working, error) => {
      this.update({ working, ...error || this.state.error === followError ? { error } : {} });
      followError = error;
    });
    this.stop = () => {
      this.diagnostics.flush();
      abort.abort();
      stream.stop();
    };
    this.update({ ...initialVoiceState, phase: "connecting" });
    const admission = new VoiceAdmission(recorder, () => stream.question(), (task, text, context) => {
      submit = submit.then(async () => {
        if (abort.signal.aborted) {
          return
        }
        trace('admission_start', { request_id: task.id, user_turn_id: task.id, detail: 'agent input' })
        const contexts = [{ type: 'voice', id: task.callId, request_id: task.id, text: context }]
        for (let attempt = 0; ; attempt++) {
          try {
            await sendVoiceTask(this.sessionId, text, contexts, abort.signal)
            break
          } catch (error) {
            if (attempt || abort.signal.aborted || (error instanceof Error && 'status' in error && Number(error.status) < 500)) {
              throw error
            }
          }
        }
        admission.accepted(task.id)
        trace('admitted', { request_id: task.id, user_turn_id: task.id })
        if (abort.signal.aborted) {
          return
        }
        this.update({ error: '', working: true })
        append(`Agent request accepted: ${JSON.stringify({ request: text, status: 'admitted' })}`, false, task.delegationId)
        stream.follow(task)
      }).catch((error) => {
        if (abort.signal.aborted) {
          return
        }
        append(`Could not confirm agent input: ${error.message}`, true, task.delegationId)
        this.update({ error: error.message })
      })
    })

    this.sendText = (text) => {
      if (abort.signal.aborted || this.state.phase !== 'listening' || !text.trim()) {
        return false;
      }
      const message = recorder.acceptText(text.trim());
      if (message) {
        post({ type: 'transcript', value: message, final: true });
      }
      const id = crypto.randomUUID();
      admission.begin(id);
      admission.transcript({ type: 'transcript_done', role: 'user', text: text.trim(), userTurnId: id }, message.id);
      admission.delegate({ type: 'delegation', id, userTurnId: id, text: text.trim() }, false);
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
            if (!transcripts.has(message.id)) {
              trace('transcript_started', { event_id: message.id, detail: message.role });
              transcripts.add(message.id);
            }
            if (event.type === "transcript_done") {
              trace('transcript_final', { event_id: message.id, detail: message.role });
            }
            admission.transcript(event, message.id);
            post({ type: "transcript", value: message, final: event.type === "transcript_done" });
          }
        }
        if (abort.signal.aborted) {
          return;
        }
        switch (event.type) {
          case "ready": {
            this.update({ phase: "listening", analyser: connection.analyser, microphoneAnalyser: connection.microphoneAnalyser });
            stream.start();
            break;
          }
          case 'turn_started':
            if (event.role === 'user') admission.begin(event.userTurnId);
            break;
          case 'delegation':
            admission.delegate(event);
            break;
        }
      }, trace);
      this.connection = connection;
      connection.start(() => stream.context()).catch((error) => {
        if (abort.signal.aborted) {
          return;
        }
        connection.dispose();
        this.connection = undefined;
        this.stop();
        this.update({ phase: "error", analyser: null, microphoneAnalyser: null, error: error.message });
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
