import { getVersion } from "@tauri-apps/api/app";
import { openUrl } from "@tauri-apps/plugin-opener";
import { useTranslation } from "react-i18next";
import { toast } from "sonner";
import { usePlatform } from "../PlatformContext";

export function ReportButton({ className = "toolbar-button" }: { className?: string }) {
  const { platform } = usePlatform();
  const { t, i18n } = useTranslation();

  async function openReport() {
    const url = new URL("https://iharness.github.io/Harness-Website/report.html");
    // The browser keeps the fragment local. Never include error text or account data.
    const fields = new URLSearchParams();
    if (platform !== "mac") fields.set("platform", platform === "linux" ? "Linux" : "Windows");
    fields.set("lang", i18n.resolvedLanguage || "en");
    const version = await getVersion().catch(() => "");
    if (version) fields.set("version", version);
    url.hash = fields.toString();
    await openUrl(url.href).catch(() => toast.error(t("harness.report_failed")));
  }

  return <button type="button" className={className} onClick={openReport}>{t("harness.report")}</button>;
}
