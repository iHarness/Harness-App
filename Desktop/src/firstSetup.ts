export type SetupState = "idle" | "waiting" | "done" | "key" | "usb" | "unconfirmed" | "cancelled" | "timeout";

export async function waitForSetup(
  poll: () => Promise<"waiting" | "done" | "cancelled">,
  signal: AbortSignal,
  pause = () => new Promise<void>(resolve => setTimeout(resolve, 2500)),
  deadline = Date.now() + 180000,
): Promise<SetupState> {
  while (!signal.aborted && Date.now() < deadline) {
    try {
      const state = await poll();
      if (signal.aborted) return "cancelled";
      if (state !== "waiting") return state;
    } catch (reason) {
      if (reason === "key" || reason === "unconfirmed") return reason;
      return "usb";
    }
    await pause();
  }
  return signal.aborted ? "cancelled" : "timeout";
}
