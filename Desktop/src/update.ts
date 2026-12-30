import { check } from "@tauri-apps/plugin-updater";
import { ask } from "@tauri-apps/plugin-dialog";
import { relaunch } from "@tauri-apps/plugin-process";
import { toast } from "sonner";
import i18n from "./i18next";

let running = false;
export async function checkForUpdates(manual: boolean, busy: () => boolean, lock: (value:boolean) => void, announce: (version:string) => void) {
  if (running || (manual && busy())) return;
  running = true;
  let locked = false;
  const id = "harness-update";
  if (manual) toast.loading(i18n.t("harness.checking"), {id});
  try {
    const update = await check({timeout: 20000});
    if (manual) toast.dismiss(id);
    announce(update?.version ?? "");
    if (!update) {
      if (manual) toast.success(i18n.t("harness.latest"));
      return;
    }
    try {
      if (!manual || busy() || !(await ask(i18n.t("update.new_version_available",{version:update.version}),{title:"Harness"})) || busy()) return;
      lock(true);
      locked = true;
      let size = 0, bytes = 0;
      toast.loading(i18n.t("harness.fetch"),{id});
      await update.downloadAndInstall((event) => {
        if (event.event === "Started") size = event.data.contentLength ?? 0;
        if (event.event === "Progress") {
          bytes += event.data.chunkLength;
          if (size) toast.loading(i18n.t("harness.progress") + Math.round(bytes*100/size) + "%",{id});
        }
        if (event.event === "Finished") toast.loading(i18n.t("harness.verify"),{id});
      },{timeout:600000});
      await relaunch();
    } finally { await update.close().catch(()=>{}); }
  } catch {
    if (manual || locked) toast.error(locked ? i18n.t("harness.updateError") : i18n.t("harness.network"),{id});
  } finally {
    if (locked) lock(false);
    running = false;
  }
}
