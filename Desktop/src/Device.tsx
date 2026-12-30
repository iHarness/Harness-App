import {deviceChanged} from "./workspace";
import {usePlatform} from "./PlatformContext";
import { useCallback, useEffect, useRef, useState } from "react";
import "./Device.css";
import { invoke } from "@tauri-apps/api/core";
import { toast } from "sonner";
import { useTranslation } from "react-i18next";
import { Modal } from "./components/Modal";
import { useError } from "./ErrorContext";
import { AppError } from "./errors";

export type DeviceInfo = {
  name: string;
  id: number;
  udid: string;
  connectionType: "USB" | "Network" | "Unknown";
  version: string;
};

export const Device = ({
  selectedDevice,
  setSelectedDevice,
  registerRefresh,
  paused,
}: {
  selectedDevice: DeviceInfo | null;
  setSelectedDevice: (device: DeviceInfo | null) => void;
  paused:boolean;
  registerRefresh?: (fn?: () => void) => void;
}) => {
  const { t } = useTranslation();
  const {platform}=usePlatform();
  const [health,setHealth]=useState<"checking"|"online"|"offline">("checking");
  const [devices, setDevices] = useState<DeviceInfo[]>([]);
  const [waitingToPair, setWaitingToPair] = useState<DeviceInfo | null>(null);
  const [showPairingModal, setShowPairingModal] = useState(false);

  const listingDevices = useRef<boolean>(false);
  const pairingRequestId = useRef<number>(0);
  const pairingModalTimer = useRef<ReturnType<typeof setTimeout> | null>(null);

  const { err } = useError();

  const clearPairingModalTimer = useCallback(() => {
    if (pairingModalTimer.current) {
      clearTimeout(pairingModalTimer.current);
      pairingModalTimer.current = null;
    }
  }, []);

  useEffect(() => {
    return () => {
      clearPairingModalTimer();
    };
  }, [clearPairingModalTimer]);

  const selectDevice = useCallback(
    (device: DeviceInfo | null) => {
      const requestId = ++pairingRequestId.current;
      clearPairingModalTimer();
      setShowPairingModal(false);
      setWaitingToPair(device);

      if (device) {
        pairingModalTimer.current = setTimeout(() => {
          if (pairingRequestId.current === requestId) {
            setShowPairingModal(true);
          }
        }, 100);
      }

      setSelectedDevice(null);
      invoke("set_selected_device", { device })
        .then(() => {
          if (pairingRequestId.current !== requestId) {
            return;
          }
          clearPairingModalTimer();
          setShowPairingModal(false);
          setWaitingToPair(null);
          setSelectedDevice(device);
        })
        .catch((e) => {
          if (pairingRequestId.current !== requestId) {
            return;
          }

          const message = String((e.message ?? e) ?? "Unknown error");
          if (message !== "Pairing cancelled") {
            toast.error(err(t("device.failed_select"), e));
          }
          clearPairingModalTimer();
          setShowPairingModal(false);
          setWaitingToPair(null);
        });
    },
    [clearPairingModalTimer, setSelectedDevice, t],
  );

  const loadDevices = useCallback(async (silent = false) => {
    if (listingDevices.current) return;
    const promise = new Promise<number>(async (resolve, reject) => {
      listingDevices.current = true;
      try {
        const results = await invoke<
          Array<{ Ok: DeviceInfo } | { Err: AppError }>
        >("list_devices");

        const devices: DeviceInfo[] = [];
        for (const result of results) {
          if ("Ok" in result) {
            devices.push(result.Ok);
          } else if ("Err" in result) {
            if (!silent) toast.error(err(t("device.unable_load_devices_prefix"), result.Err));
          }
        }

        setDevices(devices);
        setHealth("online");
        const retained = devices.some(d=>d.id === selectedDevice?.id && d.udid === selectedDevice.udid);
        if (!retained) {
          if (selectedDevice) selectDevice(null);
          else if (devices.length === 1) selectDevice(devices[0]);
        }
        listingDevices.current = false;
        resolve(devices.length);
      } catch (e) {
        setHealth("offline");
        setDevices([]);
        selectDevice(null);
        listingDevices.current = false;
        reject(e);
      }
    });

    if (silent) { await promise.catch(()=>{}); return; }
    toast.promise(promise, {
      loading: t("device.loading_devices"),
      success: (count) => {
        if (count === 0) {
          return t("device.no_devices_found");
        }
        return count > 1 ? t("device.found_devices") : t("device.found_device");
      },
      error: (e) => err(t("device.unable_load_devices_prefix"), e),
    });
  }, [selectedDevice, setDevices, selectDevice, t]);
  const initial = useRef(false);
  useEffect(() => {
    if (!initial.current) { initial.current = true; void loadDevices(true); }
    if (paused || waitingToPair) return;
    let stopped=false, running=false;
    const timer = window.setInterval(async()=>{
      if (running || listingDevices.current || document.hidden) return;
      running=true;
      try {
        const ids = await invoke<number[]>("device_status");
        if (!stopped && (health==="offline" || deviceChanged(ids,devices))) await loadDevices(true);
      } catch {
        if (!stopped) {
          setHealth("offline");
          if (selectedDevice) selectDevice(null);
          setDevices([]);
        }
      } finally {running=false}
    },4000);
    return ()=>{ stopped=true; window.clearInterval(timer); };
  }, [loadDevices,devices,health,paused,waitingToPair,selectDevice,selectedDevice]);

  useEffect(() => {
    registerRefresh?.(loadDevices);
    return () => registerRefresh?.(undefined);
  }, [registerRefresh, loadDevices]);

  return (
    <>
      <Modal
        isOpen={showPairingModal && waitingToPair !== null}
        close={() => {
          pairingRequestId.current += 1;
          clearPairingModalTimer();
          setShowPairingModal(false);
          invoke("cancel_pairing").catch(() => { });
          setWaitingToPair(null);
        }}
      >
        <div className="pairing-modal-content">
          <div className="spinner" />
          <h2>
            {t("device.pairing_in_progress_header", {
              device: waitingToPair?.name ?? "Unknown Device",
            })}
          </h2>
          <p>{t("device.pairing_in_progress_hint")}</p>
          <button
            onClick={async () => {
              pairingRequestId.current += 1;
              clearPairingModalTimer();
              setShowPairingModal(false);
              await invoke("cancel_pairing");
              setWaitingToPair(null);
            }}
          >
            {t("device.pairing_cancel")}
          </button>
        </div>
      </Modal>
      <div className={"driver-state "+health} role="status">
        <i/>{t("v5."+ (health === "offline" ? (platform==="windows"?"driverWin":"driverLinux") : health))}
      </div>
      <div className="credentials-container">
        {devices.length === 0 && health === "online" && (
          <div>{t("device.no_devices_found_period")}</div>
        )}
        {devices.map((device) => {
          const isActive = selectedDevice?.id === device.id;
          return (
            <button
              key={device.id}
              className={"device-card card" + (isActive ? " active" : "")}
              onClick={() => selectDevice(device)}
              disabled={paused || waitingToPair !== null}
            >
              <div className="device-meta">
                <span className="device-name">{device.name}</span>
                <span className="device-connection">
                  {device.connectionType} · iOS {device.version}
                </span>
              </div>
              {isActive && (
                <span className="device-selected-pill">
                  {t("device.selected")}
                </span>
              )}
            </button>
          );
        })}
        <button disabled={paused || waitingToPair !== null} onClick={()=>void loadDevices()}>
          {t("common.refresh")}
        </button>
      </div>
    </>
  );
};
