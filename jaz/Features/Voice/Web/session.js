import { post } from './bridge.js'
import { getSessionMessagesPage } from "./bridge.js";
import { answerVoiceQuestion, saveVoiceDiagnostics, sendVoiceTask } from "./bridge.js";
import { VoiceConnection } from "./connection.js";
import { openSessionEvents } from "./bridge.js";
import { VoiceTaskStream } from "./taskStream.js";
import { VoiceRecorder } from "./recorder.js";
import { voiceQuestionAnswer } from "./protocol.js";
import { VoiceTranscriptWriter } from "./writer.js";
export const initialVoiceState = { phase: "off", muted: false, speakerMuted: false, working: false, error: "", analyser: null };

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
    const seen = new Set;
    const pending = new Map;
    const clientRequests = new Set;
    const append = (text, speak, id, sourceSeq) => connection.append(text, speak, clientRequests.has(id) ? undefined : id, sourceSeq);
    let submit = Promise.resolve();
    let undeliveredContext = "";
    let followError = "";
    let latestUser;
    const answered = new Set;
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
    const delegate = (event) => {
      const turnId = event.userTurnId ?? event.id;
      if (seen.has(turnId)) {
        return;
      }
      const user = latestUser;
      const answer = voiceQuestionAnswer(event.text);
      const answerKey = answer && user && `${answer.request_id}:${answer.question_id}:${user.id}`;
      if (answerKey && answered.has(answerKey)) {
        seen.add(turnId);
        return;
      }
      const request = recorder.request(answer ? { ...event, text: answer.answer } : event);
      if (!request) {
        pending.set(turnId, event);
        return;
      }
      pending.delete(turnId);
      seen.add(turnId);
      if (answerKey) {
        answered.add(answerKey);
      }
      submit = submit.then(async () => {
        if (abort.signal.aborted) {
          return;
        }
        undeliveredContext = [undeliveredContext, request.context || `User: ${request.text}`].filter(Boolean).join(`
`);
        trace('admission_start', { request_id: event.id, user_turn_id: event.userTurnId, detail: answer ? 'question answer' : 'agent input' });
        if (answer && stream.hasQuestion(answer.request_id, answer.question_id)) {
          try {
            await answerVoiceQuestion({ request_id: answer.request_id, answers: { [answer.question_id]: { answers: [answer.answer] } } });
            undeliveredContext = "";
            trace('question_answered', { request_id: event.id, detail: answer.request_id });
            append(`User answered the agent's question: ${JSON.stringify(answer.answer)}. The agent can now continue.`, false);
            await stream.refresh();
            return;
          } catch (error) {
            if (error.status !== 400) {
              throw error;
            }
            await stream.refresh();
            if (stream.hasQuestion(answer.request_id, answer.question_id)) {
              throw error;
            }
            trace('question_stale', { request_id: event.id, detail: answer.request_id });
          }
        }
        const contexts = [{ type: "voice", id: recorder.callId, request_id: event.id, text: undeliveredContext }];
        const task = { id: event.id, callId: recorder.callId };
        await sendVoiceTask(this.sessionId, request.text, contexts, abort.signal);
        trace('admitted', { request_id: event.id, user_turn_id: event.userTurnId });
        undeliveredContext = "";
        if (abort.signal.aborted) {
          return;
        }
        this.update({ error: "", working: true });
        append(`Agent request accepted: ${JSON.stringify({ request: request.text, status: "running" })}`, false, event.id);
        stream.follow(task);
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
      const message = recorder.acceptText(text.trim());
      latestUser = message;
      if (message) {
        post({ type: 'transcript', value: message, final: true });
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
            if (!transcripts.has(message.id)) {
              trace('transcript_started', { event_id: message.id, detail: message.role });
              transcripts.add(message.id);
            }
            if (event.type === "transcript_done") {
              trace('transcript_final', { event_id: message.id, detail: message.role });
            }
            post({ type: "transcript", value: message, final: event.type === "transcript_done" });
            if (message.role === "user") {
              latestUser = message;
            }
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
      }, trace);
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
