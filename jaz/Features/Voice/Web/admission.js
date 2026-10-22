export class VoiceAdmission {
  recorder;
  question;
  submit;
  turns = new Map;
  consumed = new Set;
  activeId;
  constructor(recorder, question, submit) {
    this.recorder = recorder;
    this.question = question;
    this.submit = submit;
  }
  begin(id) {
    this.activeId = id;
    return this.capture(id);
  }
  capture(id) {
    let turn = this.turns.get(id);
    if (!turn) {
      const question = this.question();
      turn = { task: { id, callId: this.recorder.callId }, question: question && !this.consumed.has(question.id) ? question : undefined };
      this.turns.set(id, turn);
    }
    return turn;
  }
  transcript(event, messageId) {
    if (event.role !== "user") {
      return;
    }
    const id = event.userTurnId ?? this.activeId ?? messageId;
    const turn = this.capture(id);
    if (event.type === "transcript_done") {
      turn.final = event.text;
      this.admit(turn);
      if (this.activeId === id) {
        this.activeId = undefined;
      }
    }
  }
  delegate(event, providerDelegation = true) {
    const turn = this.capture(event.userTurnId ?? event.id);
    if (providerDelegation) {
      turn.task.delegationId ??= event.id;
    }
    turn.delegation = event;
    this.admit(turn);
  }
  accepted(id) {
    const question = this.turns.get(id)?.question;
    if (question) {
      this.consumed.add(question.id);
    }
  }
  admit(turn) {
    if (turn.submitted || !turn.question && !turn.delegation || turn.question && turn.final === undefined && (!turn.delegation || turn.delegation.turnBased)) {
      return;
    }
    const request = this.recorder.request({ ...turn.delegation, type: "delegation", id: turn.task.id, ...turn.question && turn.final !== undefined ? { text: turn.final } : {} });
    if (!request) {
      return;
    }
    turn.submitted = true;
    this.submit(turn.task, request.text, [turn.question?.text, request.context || `User: ${request.text}`].filter(Boolean).join(`
`));
  }
}
