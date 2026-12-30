import { LuHouse, LuPackageOpen, LuSettings, LuSlidersHorizontal, LuCircleHelp, LuPanelBottomClose, LuRefreshCw, LuArrowDown, LuCheck, LuChevronDown, LuFileUp } from "react-icons/lu";
import { getCurrentWebview } from "@tauri-apps/api/webview";
import { singleIPA,nextStep } from "./workspace";
import "./Shell.css";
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
      await startOperation(sideloadOperation, { appPath: "", fromPhone: name, phoneOnly: true, targetDevice: selectedDevice.udid, expectedDevice: automatic ? selectedDevice.udid : undefined });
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
  const [release,setRelease] = useState("");
  const [dismissed,setDismissed] = useState("");
  const checkVersion = useCallback((manual:boolean) => {
    void checkForUpdates(manual,()=>occupied.current || inProgress.current,(value)=>{
      inProgress.current = value;
      setUpdating(value);
    },setRelease);
  },[]);
  useEffect(()=>{
    let last = 0;
    const refresh = () => {
      if (Date.now() - last < 60000) return;
      last = Date.now();
      checkVersion(false);
    };
    refresh();
    const online = () => checkVersion(false);
    window.addEventListener("focus",refresh);
    window.addEventListener("online",online);
    const timer = window.setInterval(refresh,12*60*60*1000);
    return ()=>{
      window.removeEventListener("focus",refresh);
      window.removeEventListener("online",online);
      window.clearInterval(timer);
    };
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
      await startOperation(sideloadOperation, { appPath, targetDevice:selectedDevice.udid });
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
    if (setup === "waiting" || !autoRenew || !loggedInAs || !selectedDevice || !version || operationState) return;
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
  }, [autoRenew, loggedInAs, selectedDevice, version, operationState, installOrbit, setup]);

  const attempted = useRef(new Set<string>());
  const initialSync = useRef("");
  const [syncEpoch, setSyncEpoch] = useState(0);
  useEffect(() => {
    if (!loggedInAs || !selectedDevice) {
      initialSync.current = "";
      attempted.current.clear();
      return;
    }
    if (selectedDevice.connectionType !== "USB" || operationState || syncing || inProgress.current || setup==="waiting") return;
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
  }, [loggedInAs, selectedDevice, operationState, syncing, refreshLibrary, version, syncEpoch, setup]);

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

  const [page,setPage] = useState("home");
  const [expanded,setExpanded] = useState<number|null>(null);
  const [drag,setDrag] = useState(false);
  const [ipa,setIpa] = useState<string|null>(null);
  const step = nextStep(!!selectedDevice,!!loggedInAs);
  const finished = setup==="done";
  const active = expanded ?? (finished ? -1 : step);
  const blocked = !!operationState || syncing || updating || fetchingMobile || setup==="waiting";
  useEffect(()=>{setExpanded(null)},[step,setup]);
  const acceptFiles = useCallback((paths:string[])=>{
    const path = singleIPA(paths);
    if (!path) { toast.error(t("v5.invalid")); return; }
    setIpa(path); setPage("ipa");
  },[t]);
  useEffect(()=>{
    let gone=false;
    const sub = getCurrentWebview().onDragDropEvent(({payload})=>{
      if (gone) return;
      setDrag(payload.type==="enter" || payload.type==="over");
      if(payload.type==="drop" && !occupied.current && !inProgress.current) acceptFiles(payload.paths);
    });
    return ()=>{gone=true;void sub.then(stop=>stop()).catch(()=>{});};
  },[acceptFiles]);
  async function installFile(path:string) {
    if (blocked || !ensuredLoggedIn() || !ensureSelectedDevice()) return;
    try {
      const watch = await invoke<boolean>("check_ipa", { path });
      const phoneOnly = watch && await ask(t("harness.watch"),
        {title:"Apple Watch", okLabel:t("harness.phoneOnly"),cancelLabel:t("harness.keep")});
      await startOperation(sideloadOperation, {appPath:path,phoneOnly,targetDevice:selectedDevice?.udid});
      setIpa(null);
      await refreshLibrary(false);
    } catch(error) {if(typeof error==="string") toast.error(error)}
  }
  const pages = [
    ["home",LuHouse],["ipa",LuPackageOpen],["tools",LuSlidersHorizontal],
    ["preferences",LuSettings],["help",LuCircleHelp]
  ] as const;
  const titles = ["phone","account","install"];
  const rows = [
    <Device selectedDevice={selectedDevice} setSelectedDevice={setSelectedDevice} paused={blocked}
        registerRefresh={(fn)=>{refreshDevicesRef.current=fn??null}} />,
    <AppleID loggedInAs={loggedInAs} setLoggedInAs={setLoggedInAs} noKeyringAvailable={noKeyringAvailable}/>,
    <div>
      {!finished && setup!=="waiting" && <button className="install-orbit" disabled={blocked || step<2}
        onClick={()=>void installOrbit()}>{t(fetchingMobile?"harness.fetchingMobile":"harness.install")}</button>}
      {usbReady && <div className="first-setup">
                <span role="status">{t("harness.setup."+setup)}</span>
                {setup !== "done" && <button onClick={()=>setSetup(setup === "waiting" ? "cancelled" : "waiting")}
                  disabled={syncing || !!operationState || fetchingMobile}>
                  {t(setup === "waiting" ? "harness.setup.later" : "harness.setup.start")}
                </button>}
              </div>}
    </div>
  ];
  return (
    <main className="workspace shell" inert={updating}>
      <aside className="rail">
        <div className="brand"><img src={logo} alt="" />Harness</div>
        <nav>{pages.map(([key,Icon])=><button key={key} aria-current={page===key?"page":undefined}
          onClick={()=>setPage(key)}><Icon aria-hidden/>{t("v5."+key)}</button>)}</nav>
        <div className="rail-bottom">
          <button disabled={blocked} onClick={()=>invoke("minimize_to_tray",{language:i18n.language.slice(0,2)}).catch(()=>toast.error(t("v5.trayError")))}><LuPanelBottomClose/>{t("v5.tray")}</button>
          <button disabled={blocked} onClick={()=>checkVersion(true)} title={t("harness.check")}><LuRefreshCw/>{t("version")} {version}</button>
        </div>
      </aside>
      <div className="surface">
        <div className="v5-top">
          <strong>Harness　/　{t("v5."+page)}</strong>
          <button className="phone-link" onClick={()=>{setPage("home");setExpanded(0)}}>
            <i className={selectedDevice?"lit":""}/>{selectedDevice?.name || t("v5.noPhone")}
          </button>
        </div>
        {release && dismissed!==release && <div className="release-banner" role="status">
          <strong>{t("v5.newRelease",{version:release})}</strong>
          <button disabled={blocked} onClick={()=>checkVersion(true)}>{t("v5.installUpdate")}</button>
          <button onClick={()=>setDismissed(release)}>{t("v5.later")}</button>
        </div>}
        <section hidden={page!=="home"}>
          <div className="welcome">
            <div><h1>{t(finished?"v5.done":"v5.welcome")}</h1>
              <p>{t(finished?"harness.setup.done":"v5.intro")}</p></div>
            <div className="drawing" aria-hidden><div className="orbit-line"/><div className="phone-art"><img src={logo} alt=""/></div>
              <div className="badge">{finished?<LuCheck/>:<LuArrowDown/>}</div></div>
          </div>
          {rows.map((row,i)=>{
            const done=i<step || (i===2 && finished);
            const open=active===i;
            return <div key={i} className={"stepbox "+(open?"is-open ":"")+(done?"passed":"")}>
              <button className="step-title" aria-expanded={open} aria-controls={"step"+i}
                onClick={()=>setExpanded(open?-1:i)}>
                <span className="num">{done?<LuCheck/>:i+1}</span>
                <span>{t("v5."+titles[i])}</span>
                {done && <small>{i===0?selectedDevice?.name:i===1?loggedInAs:t("v5.done")}</small>}
                <LuChevronDown/>
              </button>
              <div id={"step"+i} hidden={!open} className="step-body">
                {i===2 && step<2 && <p>{t(step===0?"harness.usb":"harness.login")}</p>}
                {row}
              </div>
            </div>
          })}
          {finished && <button className="install-orbit" onClick={()=>setPage("ipa")}>{t("app.import_ipa")}</button>}
        </section>
        <section hidden={page!=="ipa"}>
          <h1>{t("v5.ipa")}</h1>
          <div className="dropzone">
            <LuFileUp size={38}/>
            <h2>{ipa?ipa.split(/[\\/]/).pop():t("v5.drop")}</h2>
            <button disabled={blocked} onClick={async()=>{
              const path=await openFileDialog({multiple:false,filters:[{name:t("app.ipa_files"),extensions:["ipa"]}]});
              if(path) acceptFiles([path]);
            }}>{t("app.import_ipa")}</button>
            {ipa && (step<2?<button onClick={()=>setPage("home")}>{t(step===0?"harness.usb":"harness.login")}</button>:
            <button className="install-orbit" disabled={blocked} onClick={()=>installFile(ipa)}>{t("harness.installFile")} · {selectedDevice?.name}</button>)}
          </div>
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
        </section>
        <section hidden={page!=="tools"}>
          <h1>{t("v5.tools")}</h1>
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
        </section>
        <section hidden={page!=="preferences"}>
          <h1>{t("v5.preferences")}</h1>
          <GlassCard className="panel">
            <label className="renewal">
                <input type="checkbox" checked={autoRenew} onChange={(event) => {
                  setAutoRenew(event.target.checked);
                  localStorage.setItem("orbitAuto", event.target.checked ? "yes" : "no");
                }} />
                {t("harness.renew")}
              </label>
            <Settings
                ensureSelectedDevice={ensureSelectedDevice}
                setSelectedDevice={setSelectedDevice}
                platform={platform}
                shortcutLabel={shortcutLabel}
                checkKeyring={checkKeyring}
              />
          </GlassCard>
        </section>
        <section hidden={page!=="help"}>
          <h1>{t("v5.help")}</h1>
          <div className="support-links">
            <button onClick={()=>openUrl("https://iharness.github.io/Harness-Website/")}>Harness ↗</button>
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
        </section>
        {drag && <div className="drag-cover"><LuFileUp size={40}/>{t("v5.drop")}</div>}
        {operationState && (
            <OperationView
              operationState={operationState}
              closeMenu={() => setOperationState(null)}
            />
          )}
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
