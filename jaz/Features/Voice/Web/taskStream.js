import { coalesceSessionEvents, mergeSessionEvent } from "./sessionEvents.js";
import { taskFinished, voiceAgentRunning, voiceReplyChunks, voiceTaskUpdate } from "./delegation.js";
import { voiceQuestion } from "./question.js";
import { voiceChatContext, voiceToolContext } from "./transcript.js";

export class VoiceTaskStream {
  source;
  callId;
  append;
  onState;
  snapshot;
  tasks = [];
  completedTask;
  stopEvents = () => {};
  reading;
  dirty = false;
  stopped = false;
  lastContext = "";
  lastTools = "";
  retry;
  constructor(source, callId, append, onState) {
    this.source = source;
    this.callId = callId;
    this.append = append;
    this.onState = onState;
  }
  async context() {
    this.snapshot = await this.source.read();
    this.snapshot.events = coalesceSessionEvents(this.snapshot.events);
    this.lastContext = voiceChatContext(this.snapshot);
    this.lastTools = voiceToolContext(this.snapshot);
    return this.lastContext;
  }
  start() {
    if (this.stopped || !this.snapshot) {
      return;
    }
    this.stopEvents = this.source.subscribe(this.snapshot.latest_event_seq, (event) => {
      if (this.stopped || !this.snapshot || event.session_id !== this.snapshot.session.id || event.acp?.id && event.acp.id !== event.session_id) {
        return;
      }
      if (event.type === "session" || event.type === "assistant") {
        this.refresh();
        return;
      }
      if (!event.type.startsWith("acp") && !event.room_message && !event.permission) {
        return;
      }
      this.apply(this.snapshot, event);
      this.deliver(this.tasks.filter((task) => task.user));
    }, (connected) => {
      if (connected) {
        this.refresh();
      } else if (!this.stopped) {
        this.onState(this.tasks.length > 0, "Reconnecting to agent updates…");
      }
    });
  }
  follow(task) {
    this.completedTask = undefined;
    this.tasks.push(task);
    this.refresh();
  }
  question() {
    return this.snapshot && voiceQuestion(this.snapshot);
  }
  refresh() {
    this.dirty = true;
    if (this.reading) {
      return this.reading;
    }
    this.reading = this.read().finally(() => {
      this.reading = undefined;
    });
    return this.reading;
  }
  async read() {
    while (this.dirty && !this.stopped) {
      this.dirty = false;
      clearTimeout(this.retry);
      const following = [...this.tasks];
      try {
        const snapshot = await this.source.read();
        if (this.stopped) {
          return;
        }
        if (this.snapshot?.session.source_type === "bot" && snapshot.session.title !== this.snapshot.session.title) {
          this.append(`Current chat identity: the user renamed you to ${JSON.stringify(snapshot.session.title)}. This is now your own name.`, false);
        }
        snapshot.events = coalesceSessionEvents(snapshot.events);
        for (const event of [...this.snapshot?.events ?? []].sort((a, b) => (a.seq ?? 0) - (b.seq ?? 0))) {
          if ((event.seq ?? 0) > snapshot.latest_event_seq) {
            this.apply(snapshot, { ...event, projection_op: "replace" });
          }
        }
        this.snapshot = snapshot;
        this.deliver(following.filter((task) => this.tasks.includes(task)));
        this.onState(this.tasks.length > 0, "");
      } catch (error) {
        if (!this.stopped) {
          this.onState(this.tasks.length > 0, `Couldn't follow agent work: ${error.message}`);
          this.retry = setTimeout(() => void this.refresh(), 1000);
        }
      }
    }
  }
  apply(snapshot, event) {
    if (event.seq && event.seq <= snapshot.latest_event_seq) {
      return;
    }
    snapshot.events = mergeSessionEvent(snapshot.events, event);
    snapshot.latest_event_seq = Math.max(snapshot.latest_event_seq, event.seq ?? 0);
    snapshot.acp_state = event.acp?.state ?? snapshot.acp_state;
    snapshot.acp_permissions = event.acp?.permissions ?? snapshot.acp_permissions;
    const permission = event.permission;
    if (permission) {
      snapshot.acp_permissions = (snapshot.acp_permissions ?? []).filter((existing) => existing.id !== permission.id);
      if (permission.status === 'pending') {
        snapshot.acp_permissions.push(permission);
      }
    }
  }
  deliver(tasks) {
    const snapshot = this.snapshot;
    const tools = voiceToolContext(snapshot);
    if (tools !== this.lastTools) {
      this.append(tools, false);
      this.lastTools = tools;
    }
    for (const task of [...tasks]) {
      const update = voiceTaskUpdate(task, snapshot);
      const finished = taskFinished(update);
      const chunks = update.state === "failed" || update.state === "cancelled" ? [] : voiceReplyChunks(task, snapshot, update.state === "completed");
      for (const chunk of chunks) {
        this.append(chunk.text, true, task.delegationId, chunk.seq);
      }
      const progress = `${update.state}:${update.text}`;
      if (progress !== task.progress) {
        task.progress = progress;
        const hasOutput = Boolean(task.output?.size);
        const speak = update.state === "approval" || update.state === "failed" || update.state === "cancelled" || update.state === "waiting" && !hasOutput || update.state === "completed" && !hasOutput;
        const text = update.state === "completed" && hasOutput ? "Agent work completed." : `Agent task ${update.state}: ${update.text.slice(0, 12000)}`;
        this.append(text, speak, task.delegationId);
      }
      if (finished) {
        if (update.state === "completed") {
          this.completedTask = task;
        }
        this.tasks.splice(this.tasks.indexOf(task), 1);
        this.onState(this.tasks.length > 0, "");
      }
    }
    if (!this.tasks.length && snapshot.session.source_type === "bot" && this.completedTask) {
      for (const chunk of voiceReplyChunks(this.completedTask, snapshot)) {
        this.append(chunk.text, true, this.completedTask.delegationId, chunk.seq);
      }
    }
    if (!this.tasks.length && !voiceAgentRunning(snapshot)) {
      const context = voiceChatContext(snapshot, this.callId);
      if (context !== this.lastContext) {
        this.append(context, false);
        this.lastContext = context;
      }
    }
  }
  stop() {
    this.stopped = true;
    this.stopEvents();
    clearTimeout(this.retry);
  }
}
