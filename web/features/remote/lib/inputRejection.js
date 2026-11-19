// The host refuses input from a client whose queue overflowed (`input:rejected {reason, epoch}`) and accepts nothing
// more from it until the client answers `input:resume {epoch}` (shared/protocol.md section 11a). Answering means the client
// has dropped whatever it still held to send, so a half-sent command is never continued.
export const INPUT_REJECTED_EVENT = "remote:input-rejected";

/** `notifyDrop` tells the page to drop its pending text; the resume goes out only for an epoch the host could have sent. */
export function answerInputRejected(bus, data, notifyDrop) {
  notifyDrop?.();
  if (!bus || !Number.isSafeInteger(data?.epoch) || data.epoch < 0) return false;
  bus.emit("input:resume", { epoch: data.epoch });
  return true;
}
