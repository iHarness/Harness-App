import {waitForSetup, type SetupState} from "./firstSetup";
import { ReportButton } from "./components/ReportButton";
import { useCallback, useEffect, useRef, useState } from "react";
import "./App.css";
import { checkForUpdates } from "./update";
import { AppleID } from "./AppleID";
import { Device, DeviceInfo } from "./Device";
import { invoke } from "@tauri-apps/api/core";
import { ask, open as openFileDialog } from "@tauri-apps/plugin-dialog";
import { openUrl } from "@tauri-apps/plugin-opener";
import {
  sideloadOperation,


  Operation,
  OperationState,
  OperationUpdate,
} from "./components/operations";
import { listen } from "@tauri-apps/api/event";
import OperationView from "./components/OperationView";
import { toast } from "sonner";
import { Modal } from "./components/Modal";
import { Certificates } from "./pages/Certificates";
import { AppIds } from "./pages/AppIds";
import { Settings } from "./pages/Settings";
import { Pairing } from "./pages/Pairing";
import { getVersion } from "@tauri-apps/api/app";

import logo from "./orbit.png";
import { GlassCard } from "./components/GlassCard";
import { useTranslation } from "react-i18next";
import { usePlatform } from "./PlatformContext";

function App() {
  const { t, i18n } = useTranslation();

  const [operationState, setOperationState] = useState<OperationState | null>(
    null,
  );
  const [loggedInAs, setLoggedInAs] = useState<string | null>(null);
  const [selectedDevice, setSelectedDevice] = useState<DeviceInfo | null>(null);
  const [openModal, setOpenModal] = useState<
    null | "certificates" | "appids" | "pairing"
  >(null);
  const [version, setVersion] = useState<string>("");

  const refreshDevicesRef = useRef<(() => void) | null>(null);

  const [noKeyringAvailable, setNoKeyringAvailable] = useState<boolean>(false);
  const { platform } = usePlatform();

  const checkKeyring = useCallback(async () => {
    try {
      let available = await invoke<boolean>("keyring_available");
      setNoKeyringAvailable(!available);
    } catch (e) {
      console.error("Unable to check keyring availability:", e);
      setNoKeyringAvailable(true);
    }
  }, []);

  useEffect(() => {
    checkKeyring();
  }, [checkKeyring]);

  useEffect(() => {
    const fetchVersion = async () => {
      const version = await getVersion();
      setVersion(version);
    };
    fetchVersion();
  }, []);



  const shortcutLabel = useCallback(
    (mac: string, windows: string, linux?: string) => {
      if (platform === "mac") return mac;
      if (platform === "linux") return linux ?? windows;
      return windows;
    },
    [platform],
  );

  const startOperation = useCallback(
    async (
      operation: Operation,
      params: { [key: string]: any },
    ): Promise<void> => {
      setOperationState({
        current: operation,
        started: [],
        failed: [],
        completed: [],
      });
      return new Promise<void>(async (resolve, reject) => {
        const unlistenFn = await listen<OperationUpdate>(
          "operation_" + operation.id,
          (event) => {
            setOperationState((old) => {
              if (old == null) return null;
              if (event.payload.updateType === "started") {
                return {
                  ...old,
                  started: [...old.started, event.payload.stepId],
                };
              } else if (event.payload.updateType === "finished") {
                return {
                  ...old,
                  completed: [...old.completed, event.payload.stepId],
                };
              } else if (event.payload.updateType === "failed") {
                return {
                  ...old,
                  failed: [
                    ...old.failed,
                    {
                      stepId: event.payload.stepId,
                      extraDetails: event.payload.extraDetails,
                    },
                  ],
                };
              }
              return old;
            });
          },
        );
        try {
          await invoke(operation.id + "_operation", params);
          unlistenFn();
          resolve();
        } catch (e) {
          unlistenFn();
          reject(e);
        }
      });
    },
    [setOperationState],
  );

  const [signingTransfer, setSigningTransfer] = useState(false);
  const [pairCode, setPairCode] = useState("");
  const [phoneFiles, setPhoneFiles] = useState<string[]>([]);
  const [syncing, setSyncing] = useState(false);
  useEffect(() => { setPhoneFiles([]); }, [selectedDevice?.udid]);
  const refreshLibrary = useCallback(async (notify = true) => {
    if (!selectedDevice) return;
    setSyncing(true);
    try {
      const files = await invoke<string[]>("sync_library");
      setPhoneFiles(files ?? []);
      if (notify && !files?.length) toast.success(t("harness.library"));
    } catch (error) {
      if (notify) toast.error((error as {message?: string}).message || t("harness.connection"));
    } finally {
      setSyncing(false);
    }
  }, [selectedDevice]);

  const installFromPhone = async (name: string, automatic = false) => {
    if (!loggedInAs || !selectedDevice || operationState) return;
    try {
      await startOperation(sideloadOperation, { appPath: "", fromPhone: name, phoneOnly: true, expectedDevice: automatic ? selectedDevice.udid : undefined });
      if (automatic) {
        setOperationState(null);
        toast.success(t("harness.installed"));
      }
      await refreshLibrary(false);
    } catch {
      toast.error(t("harness.failed"));
    }
  };

  const [autoRenew, setAutoRenew] = useState(localStorage.getItem("orbitAuto") === "yes");
  const inProgress = useRef(false);
  const [updating,setUpdating] = useState(false);
  const [setup, setSetup] = useState<SetupState>("idle");
  const usbReady = !!loggedInAs && selectedDevice?.connectionType === "USB";
  useEffect(() => { setSetup("idle"); }, [loggedInAs, selectedDevice?.udid, selectedDevice?.id]);
  useEffect(() => {
    if (setup !== "waiting" || !selectedDevice || !loggedInAs) return;
    const controller = new AbortController();
    const args = {expectedDevice:selectedDevice.udid, expectedAccount:loggedInAs, language:i18n.language.slice(0,2)};
    void waitForSetup(()=>invoke("first_setup",args),controller.signal).then(state=>{
      if (!controller.signal.aborted) setSetup(state);
    });
    return () => controller.abort();
  }, [setup, selectedDevice?.udid, selectedDevice?.id, loggedInAs]);
  const occupied = useRef(false);
  occupied.current = Boolean(setup === "waiting" || operationState || syncing || openModal || updating);
  const checkVersion = useCallback((manual:boolean) => {
    void checkForUpdates(manual,()=>occupied.current || inProgress.current,(value)=>{
      inProgress.current = value;
      setUpdating(value);
    });
  },[]);
  useEffect(()=>{
    const first = window.setTimeout(()=>checkVersion(false),5000);
    const timer = window.setInterval(()=>checkVersion(false),12*60*60*1000);
    return ()=>{window.clearTimeout(first);window.clearInterval(timer)};
  },[checkVersion]);
  const [fetchingMobile,setFetchingMobile] = useState(false);
  const installOrbit = useCallback(async (renew = false) => {
    if (!loggedInAs || !selectedDevice || inProgress.current) return;
    inProgress.current = true;
    try {
      const [major,minor] = selectedDevice.version.split(".").map(Number);
      if (major < 17 || (major === 17 && minor < 4)) {
        toast.error(t("harness.minimum"));
        return;
      }
      setFetchingMobile(true);
      let appPath:string;
      try {
        const [path,offline] = await invoke<[string,boolean]>("latest_mobile");
        if (offline) toast.info(t("harness.cached"));
        appPath=path;
      } catch {
        toast.error(t("harness.downloadError"));
        return;
      } finally { setFetchingMobile(false); }
      await startOperation(sideloadOperation, { appPath });
      localStorage.setItem("orbitLast", JSON.stringify({
        device: selectedDevice.udid, account: loggedInAs, time: Date.now(), version,
      }));
      setOperationState(null);
      if (!renew && selectedDevice.connectionType === "USB") setSetup("waiting");
      else toast.success(t("harness.ready"));
    } catch {
      toast.error(t("harness.failure"));
    } finally {
      inProgress.current = false;
    }
  }, [loggedInAs, selectedDevice, version, startOperation]);

  useEffect(() => {
    if (!autoRenew || !loggedInAs || !selectedDevice || !version || operationState) return;
    const tick = () => {
      const last = JSON.parse(localStorage.getItem("orbitLast") || "null");
      if (!last || last.device !== selectedDevice.udid || last.account !== loggedInAs || last.version !== version) return;
      if (selectedDevice.connectionType !== "USB" || Date.now() - last.time < 4 * 86400000) return;
      if (Date.now() - Number(localStorage.getItem("orbitAttempt")) < 3600000) return;
      localStorage.setItem("orbitAttempt", String(Date.now()));
      void installOrbit(true);
    };
    tick();
    const timer = window.setInterval(tick, 60000);
    return () => window.clearInterval(timer);
  }, [autoRenew, loggedInAs, selectedDevice, version, operationState, installOrbit]);

  const attempted = useRef(new Set<string>());
  const initialSync = useRef("");
  const [syncEpoch, setSyncEpoch] = useState(0);
  useEffect(() => {
    if (!loggedInAs || !selectedDevice) {
      initialSync.current = "";
      attempted.current.clear();
      return;
    }
    if (selectedDevice.connectionType !== "USB" || operationState || syncing || inProgress.current) return;
    const last = JSON.parse(localStorage.getItem("orbitLast") || "null");
    if (last?.device !== selectedDevice.udid || last.account !== loggedInAs) return;
    const key = JSON.stringify(last);
    if (initialSync.current !== key) {
      initialSync.current = key;
      void refreshLibrary(false).finally(() => setSyncEpoch(n => n + 1));
      return;
    }
    let cancelled = false;
    let reading = false;
    const poll = async () => {
      if (reading || inProgress.current) return;
      reading = true;
      try {
        const names = await invoke<string[]>("pending_import");
        if (cancelled || inProgress.current) return;
        for (const name of attempted.current) if (!names.includes(name)) attempted.current.delete(name);
        const next = names.find(name => /^Orbit-[a-f0-9]{64}\.ipa$/.test(name) && !attempted.current.has(name));
        if (next) {
          attempted.current.add(next);
          await installFromPhone(next, true);
        }
      } catch {
        // A locked or disconnected phone can become available on the next tick.
      } finally { reading = false; }
    };
    void poll();
    const timer = window.setInterval(poll, 8000);
    return () => { cancelled = true; window.clearInterval(timer); };
  }, [loggedInAs, selectedDevice, operationState, syncing, refreshLibrary, version, syncEpoch]);

  const ensuredLoggedIn = useCallback((): boolean => {
    if (loggedInAs) return true;
    toast.error(t("app.must_be_logged_in"));
    return false;
  }, [loggedInAs, t]);

  const ensureSelectedDevice = useCallback((): boolean => {
    if (selectedDevice) return true;
    toast.error(t("app.must_select_device"));
    return false;
  }, [selectedDevice, t]);

  useEffect(() => {
    const handler = (event: KeyboardEvent) => {
      if (event.key === undefined) return;
      const key = event.key.toLowerCase();
      const primaryPressed = platform === "mac" ? event.metaKey : event.ctrlKey;
      if (!primaryPressed) return;

      if (!event.shiftKey && key === "p") {
        event.preventDefault();
        if (!ensureSelectedDevice()) return;
        setOpenModal("pairing");
      } else if (event.shiftKey && key === "c") {
        event.preventDefault();
        if (!ensuredLoggedIn()) return;
        setOpenModal("certificates");
      } else if (event.shiftKey && key === "a") {
        event.preventDefault();
        if (!ensuredLoggedIn()) return;
        setOpenModal("appids");
      } else if (!event.shiftKey && key === "r") {
        event.preventDefault();
        refreshDevicesRef.current?.();
      }
    };

    window.addEventListener("keydown", handler);
    return () => window.removeEventListener("keydown", handler);
  }, [platform, ensureSelectedDevice, ensuredLoggedIn]);

  return (
    <main className="workspace" inert={updating}>
      <header className="workspace-header">
        <div className="header-left">
          <div className="title-block">
            <img src={logo} alt={t("app.logo_alt")} className="logo" />
            <div>
              <h1 className="title">Harness</h1>
              <p className="subtitle">{t("subtitle")}</p>
            </div>
          </div>
          <button className="version-pill" disabled={updating || !!operationState || syncing} onClick={()=>checkVersion(true)} title={t("harness.check")}>
            {updating ? t("harness.updating") : t("version")+" "+version+" ↻"}
          </button>
        </div>
        <div className="header-actions">
          <button type="button" className="toolbar-button"
            onClick={() => openUrl("https://iharness.github.io/Harness-Website/support.html#" + encodeURIComponent(i18n.resolvedLanguage || "en"))
              .catch(() => toast.error(t("harness.support_failed")))}>
            <span aria-hidden="true">♡&nbsp;</span>{t("harness.support")}
          </button>
          <ReportButton />
          <button className="toolbar-button" onClick={() => openUrl("https://github.com/smokedevv").catch(() => toast.error(t("app.open_github_failed")))}>@smokedevv</button>
          <button
            className="toolbar-button"
            onClick={async () => {
              try {
                await openUrl("https://github.com/iHarness/Harness-Website");
              } catch (error) {
                console.error("Failed to open GitHub link", error);
                toast.error(t("app.open_github_failed"));
              }
            }}
          >
            {t("app.github")}
          </button>
        </div>
      </header>
      <div className="workspace-body">
        <aside className="workspace-sidebar">
          <section className="workspace-section">
            <div className="section-header">
              <p className="section-label">{t("app.section_account")}</p>
              {/* here to ensure spacing and stuff is correct */}
              <span className="section-hint placeholder" aria-hidden="true">
                Placeholder
              </span>
            </div>
            <GlassCard className="panel">
              <AppleID
                loggedInAs={loggedInAs}
                setLoggedInAs={setLoggedInAs}
                noKeyringAvailable={noKeyringAvailable}
              />
            </GlassCard>
          </section>
          <section className="workspace-section">
            <p className="section-label">{t("app.section_management")}</p>
            <div className="workspace-list">
              <button
                className="workspace-list-item"
                onClick={() => {
                  if (!ensureSelectedDevice()) return;
                  setOpenModal("pairing");
                }}
              >
                {t("app.manage_pairing_file")}{" "}
                <span aria-hidden="true">{shortcutLabel("⌘P", "Ctrl+P")}</span>
              </button>
              <button
                className="workspace-list-item"
                onClick={() => {
                  refreshDevicesRef.current?.();
                }}
              >
                {t("app.refresh_devices")}{" "}
                <span aria-hidden="true">{shortcutLabel("⌘R", "Ctrl+R")}</span>
              </button>
              <button
                className="workspace-list-item"
                onClick={() => {
                  if (!ensuredLoggedIn()) return;
                  setOpenModal("certificates");
                }}
              >
                {t("app.certificates")}{" "}
                <span aria-hidden="true">
                  {shortcutLabel("⌘⇧C", "Ctrl+Shift+C")}
                </span>
              </button>
              <button
                className="workspace-list-item"
                onClick={() => {
                  if (!ensuredLoggedIn()) return;
                  setOpenModal("appids");
                }}
              >
                {t("app.app_ids")}{" "}
                <span aria-hidden="true">
                  {shortcutLabel("⌘⇧A", "Ctrl+Shift+A")}
                </span>
              </button>
            </div>
          </section>
        </aside>
        <section className="workspace-content">
          <section className="workspace-section">
            <div className="section-header">
              <p className="section-label">{t("app.devices")}</p>
              <span className="section-hint">
                {selectedDevice
                  ? t("app.active_device", {
                      name: `${selectedDevice.name} (${selectedDevice.version})`,
                    })
                  : t("app.select_device")}
              </span>
            </div>
            <GlassCard className="panel">
              <Device
                selectedDevice={selectedDevice}
                setSelectedDevice={setSelectedDevice}
                registerRefresh={(fn) => {
                  refreshDevicesRef.current = fn ?? null;
                }}
              />
            </GlassCard>
          </section>
          <section className="workspace-section">
            <div className="section-header">
              <p className="section-label">{t("app.installers")}</p>
              <span className="section-hint">{!loggedInAs ? t("harness.login") : !selectedDevice ? t("harness.usb") : t("harness.canInstall")}</span>
            </div>
            <GlassCard className="panel">
              <div className="action-row single-row">
                <button className="install-orbit" disabled={setup === "waiting" || fetchingMobile || !loggedInAs || !selectedDevice}
                  onClick={()=>void installOrbit()}>{t(fetchingMobile ? "harness.fetchingMobile" : "harness.install")}</button>
                <button
                  onClick={async () => {
                    if (!ensuredLoggedIn() || !ensureSelectedDevice()) return;
                    let path = await openFileDialog({
                      multiple: false,
                      filters: [
                        { name: t("app.ipa_files"), extensions: ["ipa"] },
                      ],
                    });
                    if (!path) return;
                    try {
                      const watch = await invoke<boolean>("check_ipa", { path });
                      const phoneOnly = watch && await ask(
                        t("harness.watch"),
                        { title: "Apple Watch", okLabel: t("harness.phoneOnly"), cancelLabel: t("harness.keep") },
                      );
                      await startOperation(sideloadOperation, { appPath: path, phoneOnly });
                      await refreshLibrary(false);
                    } catch (error) {
                      if (typeof error === "string") toast.error(error);
                    }
                  }}
                >
                  {t("app.import_ipa")}
                </button>
              </div>
              {usbReady && <div className="first-setup">
                <span role="status">{t("harness.setup."+setup)}</span>
                {setup !== "done" && <button onClick={()=>setSetup(setup === "waiting" ? "cancelled" : "waiting")}
                  disabled={syncing || !!operationState || fetchingMobile}>
                  {t(setup === "waiting" ? "harness.setup.later" : "harness.setup.start")}
                </button>}
              </div>}
              <details className="usb-setup">
                <summary>{t("harness.pair")}</summary>
                <label><input type="checkbox" checked={signingTransfer} disabled={syncing}
                  onChange={e => { setSigningTransfer(e.target.checked); setPairCode(""); }} /> {t("harness.transfer")}</label>
                <p>{t(signingTransfer ? "harness.signHelp" : "harness.pairHelp")}</p>
                <div className="phone-item">
                  <input value={pairCode} aria-label={t("harness.code")} placeholder={t("harness.characters")} maxLength={8}
                    onChange={e => setPairCode(e.target.value.toUpperCase().replace(/[^A-F0-9]/g,""))} />
                  <button disabled={syncing || !!operationState || selectedDevice?.connectionType !== "USB" || pairCode.length !== 8}
                    onClick={async () => {
                      setSyncing(true);
                      try {
                        await invoke("send_pairing",{expectedDevice:selectedDevice?.udid,confirmation:pairCode,signing:signingTransfer});
                        setPairCode("");
                        setSigningTransfer(false);
                        toast.success(signingTransfer ? t("harness.signed") : t("harness.paired"));
                      } catch (error) {
                        toast.error(typeof error === "string" ? error : t("harness.retry"));
                      } finally { setSyncing(false); }
                    }}>{signingTransfer ? t("harness.sendKey") : t("harness.send")}</button>
                </div>
              </details>
              <button className="phone-sync" disabled={syncing || !selectedDevice}
                onClick={() => refreshLibrary()}>{syncing ? t("harness.sync") : t("harness.phone")}</button>
              {phoneFiles.length > 0 && <div className="phone-list">
                <p>{t("harness.queue")}</p>
                {phoneFiles.map(file => <div className="phone-item" key={file}>
                  <span>{/^Orbit-[a-f0-9]{64}\.ipa$/.test(file) ? t("harness.source") + file.slice(6, 14) : file}</span>
                  <button disabled={!loggedInAs || syncing || !!operationState}
                    onClick={() => installFromPhone(file)}>{t("harness.installFile")}</button>
                </div>)}
              </div>}
              <label className="renewal">
                <input type="checkbox" checked={autoRenew} onChange={(event) => {
                  setAutoRenew(event.target.checked);
                  localStorage.setItem("orbitAuto", event.target.checked ? "yes" : "no");
                }} />
                {t("harness.renew")}
              </label>
            </GlassCard>
          </section>
          <section className="workspace-section">
            <details><summary>{t("harness.advanced")}</summary>
            <GlassCard className="panel settings-panel">
              <Settings
                ensureSelectedDevice={ensureSelectedDevice}
                setSelectedDevice={setSelectedDevice}
                platform={platform}
                shortcutLabel={shortcutLabel}
                checkKeyring={checkKeyring}
              />
            </GlassCard>
            </details>
          </section>
          {operationState && (
            <OperationView
              operationState={operationState}
              closeMenu={() => setOperationState(null)}
            />
          )}
        </section>
      </div>
      <Modal
        isOpen={openModal === "certificates"}
        close={() => setOpenModal(null)}
      >
        <Certificates />
      </Modal>
      <Modal isOpen={openModal === "appids"} close={() => setOpenModal(null)}>
        <AppIds />
      </Modal>
      <Modal isOpen={openModal === "pairing"} close={() => setOpenModal(null)}>
        <Pairing />
      </Modal>
    </main>
  );
}

export default App;
