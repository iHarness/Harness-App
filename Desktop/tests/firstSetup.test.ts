import {test, expect} from "bun:test";
import {waitForSetup} from "../src/firstSetup";

test("completion requires phone acknowledgement", async () => {
  let calls = 0;
  expect(await waitForSetup(async () => ++calls < 3 ? "waiting" : "done",new AbortController().signal,async()=>{})).toBe("done");
  expect(calls).toBe(3);
});
test("stopping never sends another request", async () => {
  const stop = new AbortController();
  let calls = 0;
  expect(await waitForSetup(async () => {calls++;return "waiting"},stop.signal,async()=>stop.abort())).toBe("cancelled");
  expect(calls).toBe(1);
});
test("timeouts, lost cable, missing key and no receipt never report success",async()=>{
  const signal = new AbortController().signal;
  expect(await waitForSetup(async()=>"done",signal,undefined,0)).toBe("timeout");
  for(const error of ["key","usb","unconfirmed"]) {
    expect(await waitForSetup(async()=>{throw error},signal)).toBe(error);
  }
});
