import { $, api, busy, dialog, every } from "./core.js";
import { ApiPaths } from "./contract.js";

export function mountUpdates(body) {
  const check = $("#checkUpdate", body), apply = $("#applyUpdate", body);
  const status = $("#updateStatus", body);
  let current;
  const running = () => ["queued", "running"].includes(current?.state);

  function draw(info) {
    current = info;
    $("#updateVersion", body).textContent = info.current || "未知";
    $("#updateLatest", body).textContent = info.latest || "按下「檢查更新」查詢";
    apply.hidden = !info.available || !info.ready || running();
    status.textContent = {
      queued: `已排程更新至 v${info.target}`,
      running: `正在更新至 v${info.target}，服務可能暫時無法連線。`,
      failed: (info.current || "").replace(/^v/, "") === info.target
        ? `伺服器已在執行 v${info.target}，但上次更新未通過 updater 的部署確認。`
        : `更新至 v${info.target} 失敗，請查看 updater 的容器日誌。`,
      done: `已完成 v${info.target} 更新，請重新整理網頁。`,
    }[info.state] ?? "";
    if (info.available && !info.ready && !running()) {
      status.textContent = "有可用更新。請在 NAS 啟用 Compose 更新服務，或手動更新映像。";
    } else if (!status.textContent) {
      if (info.available) status.textContent = `有可用更新 v${info.latest}`;
      else if (info.latest) status.textContent = "目前版本可從發布頁核對。沒有可直接套用的穩定版更新。";
      else if (!info.ready) status.textContent = "Compose 更新服務尚未啟用。";
    }
  }

  async function refresh(checkRelease = false) {
    try {
      draw(await api("GET", ApiPaths.serverUpdateStatus, null, checkRelease ? { check: "1" } : {}));
    } catch (error) {
      apply.hidden = true;
      status.textContent = running() ? "伺服器暫時無法連線，正在等待重新啟動。" : error.message;
    }
  }

  check.onclick = () => busy(check, () => refresh(true));
  apply.onclick = () => busy(apply, async () => {
    const target = current?.latest;
    if (!target || !await dialog({
      title: `更新伺服器至 v${target}？`,
      text: "更新會重新啟動 Neko Cloud 後端及已啟用的 ML 服務。部署期間可能暫時無法連線。",
      ok: "更新伺服器",
    })) return;
    draw(await api("POST", ApiPaths.serverUpdateApply, { target }));
  });
  refresh();
  every(() => running() ? refresh() : Promise.resolve(), 3000);
}
