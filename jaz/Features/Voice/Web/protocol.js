export function voiceQuestionAnswer(text) {
  try {
    const value = JSON.parse(text ?? "");
    if (value?.type === "answer_question" && typeof value.request_id === "string" && typeof value.question_id === "string" && typeof value.answer === "string" && value.request_id && value.question_id && value.answer.trim()) {
      return { request_id: value.request_id, question_id: value.question_id, answer: value.answer.trim() };
    }
  } catch {
    return;
  }
}
export function decodeVoiceEvent(data) {
  const event = JSON.parse(data);
  switch (event.type) {
    case "session.started":
      return { type: "ready" };
    case "session.closed":
      return { type: "closed" };
    case "input_transcript.added":
    case "output_transcript.added":
      return { type: "transcript", role: event.type === "input_transcript.added" ? "user" : "assistant", text: event.item?.text ?? "", turnBased: true };
    case "turn.done":
      if (event.turn?.role === "user" || event.turn?.role === "assistant")
        return { type: "transcript_done", role: event.turn.role, text: event.turn.transcript ?? "" };
      return;
    case "session.input_transcript.delta":
    case "session.output_transcript.delta":
      return { type: "transcript", role: event.type === "session.input_transcript.delta" ? "user" : "assistant", text: event.delta ?? "", at: event.start_ms };
    case "delegation.created":
      if (event.item?.target !== "client" || !event.item.id)
        return;
      return {
        type: "delegation",
        id: event.item.id,
        ...event.item.user_bidi_turn_id ? { userTurnId: event.item.user_bidi_turn_id } : {},
        text: event.item.content?.filter((part) => part.type === "input_text").map((part) => part.text ?? "").join(`
`)
      };
    case "session.delegation.created":
      if (event.delegation?.target !== "client" || !event.delegation.id)
        return;
      return { type: "delegation", id: event.delegation.id, at: event.offset_ms };
    case "error":
    case "session.error":
      return { type: "error", message: event.error?.message ?? event.message ?? "The voice connection reported an error." };
  }
}
export function voiceContextEvents(provider, text, speak, delegationId) {
  return utf8Chunks(text, 480).map((chunk) => provider === "openai" ? {
    type: delegationId ? "delegation.context.append" : "session.context.append",
    ...delegationId ? { delegation_item_id: delegationId } : {},
    event_id: crypto.randomUUID(),
    channel: speak ? "speakable" : "commentary",
    content: [{ type: "input_text", text: chunk }]
  } : {
    type: speak ? "session.commentary.append" : "session.thinking.append",
    event_id: crypto.randomUUID(),
    delegation_id: delegationId ?? null,
    content: chunk
  });
}
export function utf8Chunks(text, limit) {
  const encoder = new TextEncoder;
  const chunks = [];
  let chunk = "";
  let size = 0;
  for (const character of text) {
    const bytes = encoder.encode(character).length;
    if (size + bytes > limit) {
      chunks.push(chunk);
      chunk = "";
      size = 0;
    }
    chunk += character;
    size += bytes;
  }
  if (chunk)
    chunks.push(chunk);
  return chunks;
}
