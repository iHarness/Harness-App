import { beforeEach, expect, mock, test } from "bun:test";

const ask = mock(async()=>true);
const check = mock(async():Promise<any>=>null);
const relaunch = mock(async()=>{});
const toast = { error:mock(()=>{}), success:mock(()=>{}), loading:mock(()=>{}), dismiss:mock(()=>{}) };
mock.module("@tauri-apps/plugin-updater",()=>({check}));
mock.module("@tauri-apps/plugin-dialog",()=>({ask}));
mock.module("@tauri-apps/plugin-process",()=>({relaunch}));
mock.module("sonner",()=>({toast}));
mock.module("../src/i18next",()=>({default:{t:()=>"Update?"}}));
const { checkForUpdates } = await import("../src/update");
const downloadAndInstall = mock(async()=>{});
const close = mock(async()=>{});
const lock = mock((_state:boolean)=>{});
const idle=()=>false;
beforeEach(()=>{
  for(const m of [check,ask,close,relaunch,downloadAndInstall,lock,...Object.values(toast)]) m.mockClear();
  check.mockResolvedValue({version:"4.2.0",downloadAndInstall,close});
  ask.mockResolvedValue(true);
});
test("do not interrupt iPhone installations",async()=>{
  await checkForUpdates(false,()=>true,lock);
  expect(check).not.toHaveBeenCalled();
});
test("declining closes resource without downloading",async()=>{
  ask.mockResolvedValueOnce(false);
  await checkForUpdates(false,idle,lock);
  expect(downloadAndInstall).not.toHaveBeenCalled();
  expect(close).toHaveBeenCalledTimes(1);
});
test("recheck busy state after prompt",async()=>{
  let busy=false;
  ask.mockImplementationOnce(async()=>{busy=true;return true});
  await checkForUpdates(false,()=>busy,lock);
  expect(downloadAndInstall).not.toHaveBeenCalled();
});
test("failed verification never relaunches",async()=>{
  downloadAndInstall.mockRejectedValueOnce(new Error("invalid signature"));
  await checkForUpdates(false,idle,lock);
  expect(relaunch).not.toHaveBeenCalled();
  expect(lock.mock.calls).toEqual([[true],[false]]);
  expect(toast.error).toHaveBeenCalledTimes(1);
});
test("accepted update triggers installer and restart",async()=>{
  await checkForUpdates(false,idle,lock);
  expect(downloadAndInstall).toHaveBeenCalledTimes(1);
  expect(relaunch).toHaveBeenCalledTimes(1);
});
test("manual check confirms latest release",async()=>{
  check.mockResolvedValueOnce(null);
  await checkForUpdates(true,idle,lock);
  expect(toast.success).toHaveBeenCalledTimes(1);
});
