// 連線與裝置: Tailscale Funnel & standard remote access settings, QR pairing, and device sessions.
import { $, esc, icon, api, toast, busy, fmtTime, nav, sheet, session } from "./core.js";
import { ApiPaths } from "./contract.js";
import { qrSVG } from "./qr.js";

function platformIcon(platform, name = "") {
  const p = (platform || "").toLowerCase();
  const n = (name || "").toLowerCase();
  if (p === "android" || p === "ios" || n.includes("iphone") || n.includes("pixel")) return "smartphone";
  if (p === "windows" || p === "linux") return "desktop_windows";
  if (p === "macos" || n.includes("mac")) return "laptop_mac";
  return "devices";
}

function copyText(text) {
  if (navigator.clipboard?.writeText) return navigator.clipboard.writeText(text).catch(() => {});
  const ta = document.createElement("textarea");
  ta.value = text;
  ta.style.position = "fixed";
  ta.style.opacity = "0";
  document.body.appendChild(ta);
  ta.select();
  try { document.execCommand("copy"); } catch {}
  ta.remove();
}

function formatCountdown(ms) {
  const s = Math.max(0, Math.ceil(ms / 1000));
  const mm = String(Math.floor(s / 60)).padStart(2, "0");
  const ss = String(s % 60).padStart(2, "0");
  return `剩餘 ${mm}:${ss}`;
}

// ---- Reusable QR Pairing Dialog (used by both Admin Connect page and User menu) ----
export async function openPairDialog({ users = null, onPaired = null } = {}) {
  const allowPicker = Array.isArray(users) && users.length > 0 && session.me?.isAdmin;
  let currentPair = null;
  let tickTimer = null;
  let pollTimer = null;
  let fbTimer = null;
  let closed = false;

  const stopTimers = () => {
    clearInterval(tickTimer);
    clearInterval(pollTimer);
    clearTimeout(fbTimer);
  };

  await sheet(`
    <div class="dlg-h">
      <h3>掃碼配對新裝置</h3>
      <button type="button" class="ib" data-close aria-label="關閉">${icon("close")}</button>
    </div>
    <div id="pairStateQr" class="pair-stack">
      ${allowPicker ? `<label>配對給哪位使用者
        <select id="pairUser">${users.map((u) => `<option value="${esc(u.id)}" ${u.id === session.me?.id ? "selected" : ""}>${esc(u.username)}${u.id === session.me?.id ? "（你 · 管理員）" : u.isAdmin ? "（管理員）" : "（家人）"}</option>`).join("")}</select>
      </label>` : ""}
      <div class="qr-stage">
        <div class="qr-frame" id="qrCanvas"><div class="loading" style="padding:48px">${icon("progress_activity")}</div></div>
        <div class="qr-ttl">
          <div class="qr-ttl-row"><span>一次性配對碼 · 僅存雜湊</span><span class="num" id="qrCountdown">剩餘 03:00</span></div>
          <div class="qr-bar"><i id="qrBarFill" style="width:100%"></i></div>
        </div>
        <div class="qr-routes" id="qrRouteTags"></div>
        <div class="qr-hint" id="qrRouteHint" hidden></div>
      </div>
      <div id="dlgFeedback" class="dlg-feedback" hidden>${icon("check_circle", "f")}<span id="dlgFeedbackText"></span></div>
      <div class="dlg-acts spread">
        <button type="button" class="btn out sm" id="regenPairBtn">${icon("refresh")}重新產生</button>
        <button type="button" class="btn pri sm" id="copyPairBtn">${icon("link")}複製配對連結</button>
      </div>
    </div>

    <div id="pairStateApprove" class="pair-stack" hidden>
      <div class="approve-box">
        <div class="tag warn" style="margin:0 auto">等待核准新裝置</div>
        <div class="approve-meta" id="approveMeta"></div>
        <div class="code-6" id="approveCode">000 000</div>
        <div class="qr-ttl">
          <div class="qr-ttl-row"><span>請確認手機顯示相同核對碼</span><span class="num" id="approveCountdown">剩餘 03:00</span></div>
          <div class="qr-bar"><i id="approveBarFill" style="width:100%"></i></div>
        </div>
      </div>
      <div class="dlg-acts">
        <button type="button" class="btn out bad-t" id="rejectPairBtn">拒絕</button>
        <button type="button" class="btn pri" id="approvePairBtn">${icon("check")}核准並登入</button>
      </div>
    </div>

    <div id="pairStateDone" class="pair-stack" hidden>
      <div class="approve-box">
        <span class="i f" style="font-size:40px;color:var(--ok);margin:0 auto">check_circle</span>
        <div style="font-size:16px;font-weight:600">已完成裝置配對</div>
        <div class="approve-meta" id="doneMeta"></div>
      </div>
      <div class="dlg-acts">
        <button type="button" class="btn pri" data-close>完成</button>
      </div>
    </div>
  `, (form, close) => {
    const dlg = $("#dlg");
    const origClose = dlg.onclose;
    dlg.onclose = () => { closed = true; stopTimers(); origClose?.(); };

    const showState = (which) => {
      $("#pairStateQr", form).hidden = which !== "qr";
      $("#pairStateApprove", form).hidden = which !== "approve";
      $("#pairStateDone", form).hidden = which !== "done";
    };

    const showFb = (msg) => {
      $("#dlgFeedbackText", form).textContent = msg;
      $("#dlgFeedback", form).hidden = false;
      clearTimeout(fbTimer);
      fbTimer = setTimeout(() => { if (!closed) $("#dlgFeedback", form).hidden = true; }, 3200);
    };

    const updateTick = () => {
      if (!currentPair) return;
      const left = new Date(currentPair.expiresAt).getTime() - Date.now();
      const txt = formatCountdown(left);
      const pct = `${Math.max(0, Math.min(100, Math.round((left / 180000) * 100)))}%`;
      $("#qrCountdown", form).textContent = txt;
      $("#qrBarFill", form).style.width = pct;
      $("#approveCountdown", form).textContent = txt;
      $("#approveBarFill", form).style.width = pct;
      if (left <= 0 && !$("#pairStateDone", form).hidden === false) {
        if (!$("#pairStateQr", form).hidden) createNew();
        else {
          stopTimers();
          close();
          toast("配對請求已逾時過期", true);
        }
      }
    };

    const pollStatus = async () => {
      if (closed || !currentPair) return;
      try {
        const st = await api("GET", ApiPaths.pairStatus(currentPair.id));
        if (closed || !currentPair || st.id !== currentPair.id) return;
        if (st.status === "pending" && $("#pairStateApprove", form).hidden) {
          const viaLabel = st.via === "lan" ? "區網直連" : "外網連線";
          $("#approveMeta", form).innerHTML = `<b>${esc(st.deviceName || "新裝置")}</b> 正在配對為 <b>${esc(st.username)}</b><br>來源：${esc(viaLabel)} · <span class="mono">${esc(st.ip || "")}</span>`;
          $("#approveCode", form).textContent = st.verifyCode || "";
          showState("approve");
        } else if (st.status === "approved") {
          stopTimers();
          $("#doneMeta", form).innerHTML = `<b>${esc(st.deviceName || "新裝置")}</b> 已配對為 <b>${esc(st.username)}</b>並加入裝置清單。`;
          showState("done");
          onPaired?.();
        } else if (st.status === "rejected" || st.status === "expired") {
          stopTimers();
          close();
          toast(st.status === "rejected" ? "配對請求已拒絕" : "配對碼已過期");
        }
      } catch {}
    };

    const createNew = async () => {
      stopTimers();
      $("#dlgFeedback", form).hidden = true;
      showState("qr");
      try {
        const userId = allowPicker ? $("#pairUser", form).value : "";
        const res = await api("POST", ApiPaths.pairCreate, userId ? { userId } : {});
        if (closed) return;
        currentPair = res;
        $("#qrCanvas", form).innerHTML = qrSVG(res.uri);
        $("#qrRouteTags", form).innerHTML = res.wanServer
          ? `<span class="tag acc">外網 HTTPS</span><span class="tag ok">區網自動直連</span>`
          : `<span class="tag ok">僅限區網直連</span><span class="tag neu">未開啟外網登入</span>`;
        const hint = $("#qrRouteHint", form);
        if (res.wanServer) {
          hint.textContent = res.lanServer ? `外網 ${res.wanServer} · 區網 ${res.lanServer}` : `外網 ${res.wanServer}`;
          hint.hidden = false;
        } else if (session.me?.isAdmin) {
          hint.innerHTML = `${location.protocol === "https:"
            ? `目前已透過 <span class="mono">${esc(location.origin)}</span> 連線，但尚未設定外網公開網址，配對碼僅包含區網位址。`
            : "尚未設定外網公開網址，手機目前只會用區網位址連線。"
          } <button type="button" class="qr-hint-link" id="qrGoConnect">前往「連線與裝置」開啟外網存取</button>`;
          hint.hidden = false;
          $("#qrGoConnect", form).onclick = () => { close(); location.hash = "#/admin/connect"; };
        } else {
          hint.textContent = "目前僅限同一區網 Wi-Fi 內掃碼配對；如需外網登入請洽管理員。";
          hint.hidden = false;
        }
        updateTick();
        tickTimer = setInterval(updateTick, 1000);
        pollTimer = setInterval(pollStatus, 1500);
      } catch (e) {
        $("#qrCanvas", form).innerHTML = `<p class="field-err">${esc(e.message)}</p>`;
      }
    };

    $("#pairUser", form)?.addEventListener("change", () => createNew());
    $("#regenPairBtn", form).onclick = () => busy($("#regenPairBtn", form), async () => {
      await createNew();
      showFb("已重新產生一次性配對碼，舊碼立即失效");
    });
    $("#copyPairBtn", form).onclick = () => {
      if (!currentPair) return;
      copyText(currentPair.uri);
      const btn = $("#copyPairBtn", form);
      btn.innerHTML = `${icon("check")}已複製連結`;
      showFb("已複製配對連結（3 分鐘內單次有效）");
      setTimeout(() => { if (!closed) btn.innerHTML = `${icon("link")}複製配對連結`; }, 2200);
    };
    $("#approvePairBtn", form).onclick = () => busy($("#approvePairBtn", form), async () => {
      if (!currentPair) return;
      await api("POST", ApiPaths.pairApprove(currentPair.id));
      stopTimers();
      $("#doneMeta", form).innerHTML = `已核准新裝置登入並寫入連線設定。`;
      showState("done");
      onPaired?.();
    });
    $("#rejectPairBtn", form).onclick = () => busy($("#rejectPairBtn", form), async () => {
      if (!currentPair) return;
      await api("POST", ApiPaths.pairReject(currentPair.id));
      stopTimers();
      close();
      toast("已拒絕配對請求，一次性配對碼已作廢");
    });

    createNew();
  });
}

// ---- Reusable User Own Devices Dialog ----
export async function openMyDevicesDialog() {
  await sheet(`
    <div class="dlg-h">
      <h3>已登入裝置</h3>
      <button type="button" class="ib" data-close aria-label="關閉">${icon("close")}</button>
    </div>
    <p class="dim">閒置 30 天自動過期。可單獨撤銷遺失裝置，不影響其他裝置。</p>
    <div id="myDevList" class="box-list"><div class="loading" style="padding:24px">${icon("progress_activity")}</div></div>
    <div class="dlg-acts"><button type="button" class="btn ton" data-close>關閉</button></div>
  `, (form) => {
    const draw = async () => {
      try {
        const list = await api("GET", ApiPaths.sessions);
        $("#myDevList", form).innerHTML = list.length ? list.map((d) => `
          <div class="vrow">
            ${icon(platformIcon(d.platform, d.deviceName))}
            <div style="flex:1;min-width:0">
              <div class="n">${esc(d.deviceName)}${d.current ? ' <span class="dim">（目前）</span>' : ""}</div>
              <div class="dim" style="font-size:12px">${d.via === "lan" ? "區網直連" : "外網 HTTPS"} · <span class="mono">${esc(d.lastIp)}</span> · ${fmtTime(d.lastSeenAt)}</div>
            </div>
            ${d.current ? "" : `<button type="button" class="btn out sm bad-t" data-rev="${esc(d.id)}">撤銷</button>`}
          </div>
        `).join("") : `<p class="dim" style="padding:12px">目前沒有其他裝置。</p>`;
        form.querySelectorAll("[data-rev]").forEach((b) => {
          b.onclick = () => busy(b, async () => {
            await api("DELETE", ApiPaths.sessionDelete(b.dataset.rev));
            toast("已撤銷該裝置憑證");
            await draw();
          });
        });
      } catch (e) {
        $("#myDevList", form).innerHTML = `<p class="field-err" style="padding:12px">${esc(e.message)}</p>`;
      }
    };
    draw();
  });
}

// ---- Admin「連線與裝置」Page ----
export async function connectPage(view) {
  const g = nav.gen;
  const [cfgInit, sessionsInit, usersInit] = await Promise.all([
    api("GET", "/admin/connect"),
    api("GET", "/admin/sessions"),
    api("GET", "/admin/users"),
  ]);
  if (g !== nav.gen) return;

  let cfg = cfgInit;
  let sessions = sessionsInit;
  const users = usersInit;

  view.innerHTML = `
    <div class="head">
      <div class="ptitle">連線與裝置</div>
      <span class="psub" id="connHeadSub"></span>
      <span class="grow"></span>
      <button type="button" class="btn pri" id="openPairBtn">${icon("qr_code_2")}掃碼配對新裝置</button>
    </div>
    <div class="scroll admin">
      <div class="conn-wrap">
        <section>
          <div class="conn-sec-h"><h2>連線方式</h2><span class="mono dim" style="font-size:12px">id: ${esc(cfg.serverId || "—")}</span></div>
          <div class="mode-tabs" role="radiogroup" aria-label="選擇連線方式">
            <button type="button" role="radio" id="modeFunnel" class="mode-tab" aria-checked="false">
              <span class="m-ic">${icon("hub")}</span>
              <span class="m-txt">
                <span class="m-title">方式一：Tailscale Funnel</span>
                <span class="m-sub">免買網域、免公網 IP、免開路由器 Port</span>
              </span>
              <span class="m-dot">${icon("check")}</span>
            </button>
            <button type="button" role="radio" id="modeStandard" class="mode-tab" aria-checked="false">
              <span class="m-ic">${icon("public")}</span>
              <span class="m-txt">
                <span class="m-title">方式二：一般標準連線</span>
                <span class="m-sub">自備反代 / DuckDNS / 網域 / 純區網</span>
              </span>
              <span class="m-dot">${icon("check")}</span>
            </button>
          </div>

          <!-- 方式一：Tailscale Funnel -->
          <div class="conn-surface" id="panelFunnel" hidden>
            <div class="ep-bar">
              <div class="ep-info">
                <div class="ep-url">
                  <span class="led ok" id="funnelLed"></span>
                  <span id="funnelUrlText"></span>
                  <span class="tag ok">TLS 本機終止</span>
                </div>
                <div class="ep-sub"><span>免開路由器 Port · 手機無需安裝 Tailscale App</span></div>
              </div>
              <div class="ep-acts">
                <button type="button" class="btn out sm" id="copyFunnelBtn">${icon("content_copy")}複製網址</button>
              </div>
            </div>
            <div class="ts-steps">
              <div class="ts-head">
                <b>外網設定進度</b><span class="tag neu" id="tsSummary">檢查中…</span>
                <span class="grow"></span>
                <button type="button" class="btn ton sm" id="tsRecheck">${icon("refresh")}重新檢查</button>
              </div>
              <div id="tsNote" class="probe-msg" hidden></div>
              <div id="tsRows"></div>
            </div>
            <form id="funnelForm" class="conn-form" novalidate>
              <div class="conn-grid">
                <label>Tailscale Funnel 網址（HTTPS）
                  <span class="field affix"><span>https://</span><input type="text" id="funnelUrlInput" class="mono" placeholder="neko.your-tailnet" autocapitalize="off" spellcheck="false" aria-label="Funnel 主機名稱（機器名稱.tailnet）"><span>.ts.net</span></span>
                </label>
                <label>外網開放範圍
                  <select id="funnelScope">
                    <option value="all">完整遠端存取（App 與公開分享）</option>
                    <option value="share">僅公開分享連結 /s/*（登入鎖區網）</option>
                  </select>
                </label>
              </div>
              <div class="conn-foot">
                <span class="dim" style="font-size:13px">在家優先走區網：<span class="mono" id="funnelLanText"></span></span>
                <button type="submit" class="btn ton sm" id="saveFunnelBtn">儲存 Funnel 設定</button>
              </div>
            </form>
            <details class="snippet">
              <summary>${icon("terminal")}<span>啟動指令（Docker / 主機）</span>${icon("expand_more", "chev")}</summary>
              <pre># Docker Compose 內建 profile（先設定 TS_AUTHKEY 與 NEKO_TRUST_PROXY=1）
docker compose --profile tailscale up -d

# 或在 NAS 主機直接啟用 Funnel
tailscale funnel --bg <span id="tsCmdTarget">http://127.0.0.1:8080</span></pre>
            </details>
          </div>

          <!-- 方式二：一般標準連線 -->
          <div class="conn-surface" id="panelStandard" hidden>
            <div class="ep-bar">
              <div class="ep-info">
                <div class="ep-url">
                  <span class="led ok"></span>
                  <span id="stdUrlPreview"></span>
                  <span class="tag acc" id="stdBadge">不經第三方中繼</span>
                </div>
                <div class="ep-sub"><span>適用 Caddy / Nginx / 免費 DuckDNS / 自有網域 / 純區網</span></div>
              </div>
              <div class="ep-acts">
                <button type="button" class="btn out sm" id="copyStdBtn">${icon("content_copy")}複製網址</button>
                <button type="button" class="btn ton sm" id="probeStdBtn">${icon("network_check")}檢測連線</button>
              </div>
            </div>
            <div id="probeStdMsg" class="probe-msg" hidden></div>
            <form id="stdForm" class="conn-form" novalidate>
              <div class="conn-grid">
                <label>外網公開網址（選填，留空則僅限區網）
                  <input type="url" id="stdWanInput" class="mono" placeholder="https://my-neko.duckdns.org">
                  <span class="hint">非區網網址必須以 https:// 開頭</span>
                </label>
                <label>區網直連位址
                  <input type="url" id="stdLanInput" class="mono" placeholder="http://192.168.1.24:8080">
                  <span class="hint">手機連回 Wi-Fi 時自動切換全速備份</span>
                </label>
              </div>
              <div class="conn-foot">
                <label class="check"><input type="checkbox" id="stdTrustProxy">信任反向代理標頭 <code>X-Forwarded-Proto</code>（修正 HTTPS Cookie）</label>
                <button type="submit" class="btn ton sm" id="saveStdBtn">儲存連線設定</button>
              </div>
            </form>
            <details class="snippet">
              <summary>${icon("code")}<span>Caddy 反向代理範本（含管理頁鎖區網）</span>${icon("expand_more", "chev")}</summary>
              <pre># Docker Compose 內建 profile（設定 NEKO_DOMAIN=my-neko.duckdns.org）
docker compose --profile caddy up -d</pre>
            </details>
          </div>
        </section>

        <section>
          <div class="conn-sec-h"><h2>安全防護</h2></div>
          <div class="sec-list">
            <div class="sec-row">
              <div>
                <b>新裝置掃碼需由網頁核准</b>
                <small>掃完 QR Code 後須於此確認 6 位核對碼並允許登入，避免配對連結外洩。</small>
              </div>
              <button type="button" class="sw" id="swApproval" role="switch" aria-checked="true" aria-label="新裝置掃碼需由網頁核准"></button>
            </div>
            <div class="sec-row">
              <div>
                <b>管理介面 <code>/api/admin</code> 僅限區網存取</b>
                <small>外網僅允許一般相片、檔案與公開分享，系統管理需回到家裡 Wi-Fi 操作。</small>
              </div>
              <button type="button" class="sw" id="swAdminLan" role="switch" aria-checked="false" aria-label="管理介面僅限區網存取"></button>
            </div>
            <div class="sec-row">
              <div>
                <b>登入防暴破限流與初始化保護</b>
                <small>同 IP 或帳號連續失敗 5 次鎖定 5 分鐘；配對碼僅存 SHA-256 雜湊、3 分鐘自動作廢。</small>
              </div>
              <span class="tag ok">已啟用</span>
            </div>
          </div>
        </section>

        <section>
          <div class="conn-sec-h"><h2>已登入裝置（<span id="devCount" class="num">0</span>）</h2><span class="dim" style="font-size:12px">閒置 30 天自動過期</span></div>
          <table class="grid-t">
            <thead><tr><th>裝置與帳號</th><th>目前路徑</th><th>最後活躍</th><th></th></tr></thead>
            <tbody id="devRows"></tbody>
          </table>
        </section>
      </div>
    </div>
  `;

  // Only "<machine>.<tailnet>" is editable; a pasted full URL is trimmed down to that part.
  const funnelHost = (u) => (u || "").trim().replace(/^https?:\/\//i, "").replace(/\/+$/, "").replace(/\.ts\.net$/i, "");
  const funnelUrl = () => {
    const h = funnelHost($("#funnelUrlInput", view).value);
    return h ? `https://${h}.ts.net` : "";
  };

  const syncDirty = () => {
    const stdDirty = $("#stdWanInput", view).value.trim().replace(/\/+$/, "") !== (cfg.wanUrl || "")
      || $("#stdLanInput", view).value.trim().replace(/\/+$/, "") !== (cfg.lanUrl || "")
      || $("#stdTrustProxy", view).checked !== !!cfg.trustProxy;
    $("#saveStdBtn", view).className = stdDirty ? "btn pri sm" : "btn ton sm";

    const fDirty = funnelUrl() !== (cfg.funnelUrl || "")
      || $("#funnelScope", view).value !== (cfg.funnelScope || "all");
    $("#saveFunnelBtn", view).className = fDirty ? "btn pri sm" : "btn ton sm";
  };

  const renderCfg = () => {
    const isFunnel = cfg.mode === "funnel";
    $("#modeFunnel", view).classList.toggle("on", isFunnel);
    $("#modeFunnel", view).setAttribute("aria-checked", String(isFunnel));
    $("#modeStandard", view).classList.toggle("on", !isFunnel);
    $("#modeStandard", view).setAttribute("aria-checked", String(!isFunnel));
    $("#panelFunnel", view).hidden = !isFunnel;
    $("#panelStandard", view).hidden = isFunnel;

    $("#funnelUrlInput", view).value = funnelHost(cfg.funnelUrl);
    $("#funnelUrlText", view).textContent = cfg.funnelUrl || "尚未填入 Funnel 網址";
    $("#funnelLed", view).className = "led " + (cfg.funnelUrl ? "ok" : "warn");
    $("#funnelScope", view).value = cfg.funnelScope || "all";
    $("#funnelLanText", view).textContent = cfg.lanUrl || location.origin;

    $("#stdWanInput", view).value = cfg.wanUrl || "";
    $("#stdLanInput", view).value = cfg.lanUrl || "";
    $("#stdTrustProxy", view).checked = !!cfg.trustProxy;
    $("#stdUrlPreview", view).textContent = cfg.wanUrl || cfg.lanUrl || location.origin;
    $("#stdBadge", view).textContent = cfg.wanUrl ? "不經第三方中繼" : "僅限區網模式";
    $("#stdBadge", view).className = cfg.wanUrl ? "tag acc" : "tag neu";

    $("#swApproval", view).setAttribute("aria-checked", String(!!cfg.requireApproval));
    $("#swAdminLan", view).setAttribute("aria-checked", String(!!cfg.adminLanOnly));
    $("#connHeadSub", view).textContent = isFunnel
      ? (cfg.funnelScope === "share" ? "Tailscale Funnel（僅公開分享走外網）· 區網直連" : "Tailscale Funnel · 區網自動加速")
      : (cfg.wanUrl ? `一般標準連線（${cfg.wanUrl.replace(/^https?:\/\//, "")}）· 區網自動加速` : "一般標準連線（僅限區網）");
    syncDirty();
  };

  const renderSessions = () => {
    $("#devCount", view).textContent = String(sessions.length);
    $("#devRows", view).innerHTML = sessions.length ? sessions.map((d) => `
      <tr>
        <td>
          <div class="dev-cell">
            <div class="dev-ic">${icon(platformIcon(d.platform, d.deviceName))}</div>
            <div>
              <div class="dev-name">${esc(d.deviceName)}</div>
              <div class="dev-meta">${esc(d.username)}${d.current ? " · 目前裝置" : ""} · <span class="mono">${esc(d.lastIp)}</span></div>
            </div>
          </div>
        </td>
        <td><span class="tag ${d.via === "lan" ? "ok" : "acc"}">${d.via === "lan" ? "區網直連" : "外網 HTTPS"}</span></td>
        <td class="num dim">${d.current ? "目前使用中" : fmtTime(d.lastSeenAt)}</td>
        <td class="actions">${d.current ? `<span class="dim" style="font-size:12px">本機工作階段</span>` : `<button type="button" class="btn out sm bad-t" data-rev="${esc(d.id)}" data-name="${esc(d.deviceName)}">撤銷</button>`}</td>
      </tr>
    `).join("") : `<tr><td colspan="4" class="dim">目前沒有已登入裝置。</td></tr>`;
    view.querySelectorAll("[data-rev]").forEach((b) => {
      b.onclick = () => busy(b, async () => {
        await api("DELETE", `/admin/sessions/${b.dataset.rev}`);
        toast(`已撤銷「${b.dataset.name}」的連線憑證`);
        sessions = await api("GET", "/admin/sessions");
        renderSessions();
      });
    });
  };

  const patchCfg = async (patch, msg) => {
    cfg = await api("PUT", "/admin/connect", patch);
    renderCfg();
    renderFunnelSteps();
    if (msg) toast(msg);
  };

  $("#modeStandard", view).onclick = () => busy(null, () => patchCfg({ mode: "standard" }));

  $("#funnelUrlInput", view).oninput = syncDirty;
  $("#funnelUrlInput", view).onchange = (e) => { e.target.value = funnelHost(e.target.value); };
  $("#funnelScope", view).onchange = syncDirty;
  $("#stdWanInput", view).oninput = syncDirty;
  $("#stdLanInput", view).oninput = syncDirty;
  $("#stdTrustProxy", view).onchange = syncDirty;

  $("#funnelForm", view).onsubmit = (e) => {
    e.preventDefault();
    busy($("#saveFunnelBtn", view), async () => {
      await patchCfg({
        mode: "funnel",
        funnelUrl: funnelUrl(),
        funnelScope: $("#funnelScope", view).value,
      }, "已儲存 Tailscale Funnel 設定");
      checkFunnel(); // the checked host follows the saved URL
    });
  };

  $("#stdForm", view).onsubmit = (e) => {
    e.preventDefault();
    const box = $("#probeStdMsg", view);
    const wan = $("#stdWanInput", view).value.trim();
    if (wan && !/^https:\/\//.test(wan)) {
      box.hidden = false;
      box.className = "probe-msg err";
      box.innerHTML = `${icon("error", "f")}<span>外網公開網址請以 https:// 開頭，避免憑證與相片明文外洩。</span>`;
      return;
    }
    box.hidden = true;
    busy($("#saveStdBtn", view), () => patchCfg({
      mode: "standard",
      wanUrl: wan,
      lanUrl: $("#stdLanInput", view).value.trim(),
      trustProxy: $("#stdTrustProxy", view).checked,
    }, wan ? "已儲存一般標準連線設定" : "已儲存為僅限區網模式"));
  };

  const runProbe = async (btn, box, url) => {
    box.hidden = true;
    await busy(btn, async () => {
      const r = await api("POST", "/admin/connect/probe", { url });
      box.hidden = false;
      if (r.ok) {
        box.className = "probe-msg";
        box.innerHTML = `${icon("check_circle", "f")}<span>連線正常：${esc(r.url)} 回應正常（${r.latencyMs} ms${r.https ? " · HTTPS" : ""}）。</span>`;
      } else {
        box.className = "probe-msg err";
        box.innerHTML = `${icon("error", "f")}<span>${esc(r.error || "連線檢測失敗")}</span>`;
      }
    });
  };
  $("#probeStdBtn", view).onclick = () => runProbe($("#probeStdBtn", view), $("#probeStdMsg", view), $("#stdWanInput", view).value.trim() || $("#stdLanInput", view).value.trim());

  $("#copyFunnelBtn", view).onclick = () => {
    const u = cfg.funnelUrl || cfg.lanUrl;
    if (!u) return toast("尚未設定網址", true);
    copyText(u);
    toast("已複製連線網址");
  };
  $("#copyStdBtn", view).onclick = () => {
    const u = cfg.wanUrl || cfg.lanUrl || location.origin;
    copyText(u);
    toast("已複製連線網址");
  };

  $("#swApproval", view).onclick = () => busy(null, () => patchCfg({ requireApproval: !cfg.requireApproval }, !cfg.requireApproval ? "已開啟新裝置網頁核准" : "已關閉二次核准（掃碼即登入）"));
  $("#swAdminLan", view).onclick = () => busy(null, () => patchCfg({ adminLanOnly: !cfg.adminLanOnly }, !cfg.adminLanOnly ? "管理介面已鎖定為僅限區網" : "已允許外網存取管理介面"));

  $("#openPairBtn", view).onclick = () => openPairDialog({
    users,
    onPaired: async () => {
      sessions = await api("GET", "/admin/sessions");
      renderSessions();
    },
  });

  // ---- Tailscale Funnel setup checklist ----
  let tsSt = null;
  let tsTimer = null;
  let tsFastUntil = 0; // after a login/enable click, re-check quickly while the admin approves in Tailscale
  let tsChecking = false;
  let tsRenaming = false;

  const tsStep = (state, title, detail, action = "") => `
    <div class="sec-row ts-step">
      <span class="ts-dot ${state}">${icon({ ok: "check", warn: "priority_high", busy: "progress_activity" }[state] || "remove")}</span>
      <div class="ts-txt"><b>${title}</b><small>${detail}</small></div>
      ${action}
    </div>`;
  const tsBtn = (attr, label, pri = true) => `<button type="button" class="btn ${pri ? "pri" : "out"} sm" ${attr}>${label}</button>`;

  const renderFunnelSteps = () => {
    const st = tsSt;
    const rows = [];
    const ts = st?.tailscale;
    rows.push(ts === "missing"
      ? ["warn", "安裝 Tailscale", "這台主機找不到 Tailscale，安裝後按「重新檢查」。若 Tailscale 跑在 Docker 容器，請在容器內登入並開 Funnel，下方的外網檢查一樣有效。",
        `<a class="btn pri sm" href="https://tailscale.com/download" target="_blank" rel="noopener">${icon("download")}下載</a>`]
      : ["ok", "已安裝 Tailscale", "這台主機可以直接管理 Funnel"]);
    const [machine, ...tailnet] = (st?.dnsName || "").split(".");
    rows.push(ts === "ok" && tsRenaming ? ["ok", "更改機器名稱", `
        <form class="ts-rename" id="tsRenameForm">
          <span class="field affix"><span>https://</span><input type="text" id="tsName" class="mono" value="${esc(machine)}" autocapitalize="off" spellcheck="false" aria-label="機器名稱"><span>.${esc(tailnet.join("."))}</span></span>
          <button type="submit" class="btn pri sm" id="tsNameSave">儲存</button>
          <button type="button" class="btn out sm" id="tsNameCancel">取消</button>
        </form>
        外網網址會跟著變。已配對的裝置下次在家連上 Wi-Fi 時會自動換成新網址；當下在外面的裝置要先回家連一次。`]
      : ts === "ok" ? ["ok", "已登入 tailnet", `<span class="mono">${esc(st.dnsName)}</span>`, tsBtn("data-rename", "改名", false)]
      : ts === "logged_out" ? ["warn", "登入 Tailscale", "按「登入」後在 Tailscale 頁面登入你的帳號，這裡會自動往下走。", tsBtn('data-ts="login"', "登入")]
      : ts === "stopped" ? ["warn", "Tailscale 已停止", "啟動後這台會重新連上你的 tailnet。", tsBtn('data-ts="up"', "啟動")]
      : ["todo", "登入 Tailscale", "先完成上一步"]);
    const target = esc(st?.expectTarget || "");
    rows.push(st?.funnel === "on" ? ["ok", "Funnel 已開啟", `<span class="mono">https://${esc(st.dnsName)} → ${esc(st.funnelTarget)}</span>`]
      : st?.funnel === "off" ? ["warn", "開啟 Funnel", `把 https://${esc(st.dnsName)} 公開轉到這台（${target}）。第一次會要你在 Tailscale 後台允許 Funnel。`, tsBtn('data-ts="enable"', "開啟 Funnel")]
      : st?.funnel === "wrong_target" ? ["warn", "Funnel 轉到別的服務", `目前轉到 <span class="mono">${esc(st.funnelTarget)}</span>，這台是 <span class="mono">${target}</span>。`, tsBtn('data-ts="enable"', "改轉到這台")]
      : ["todo", "開啟 Funnel", ts === "missing" ? "在 Tailscale 所在的主機或容器開啟 Funnel" : "先完成上一步"]);
    const want = st?.dnsName ? `https://${st.dnsName}` : "";
    rows.push(want && cfg.funnelUrl === want ? ["ok", "已套用到配對 QR Code", `<span class="mono">${esc(want)}</span>`]
      : want ? ["warn", "套用外網網址", `把 <span class="mono">${esc(want)}</span> 寫進配對 QR Code，手機在外面也能連。`, tsBtn(`data-apply="${esc(want)}"`, "套用")]
      : cfg.funnelUrl ? ["ok", "已設定外網網址", `<span class="mono">${esc(cfg.funnelUrl)}</span>`]
      : ["todo", "填入外網網址", "完成上面步驟會自動帶入，也可以在下方手動填寫"]);
    rows.push(st?.publicDns === "ok" ? ["ok", "公開 DNS 已生效", `指向 Tailscale 公開入口 <span class="mono">${esc((st.publicIps || []).join("、"))}</span>`]
      : st?.publicDns === "pending" ? ["busy", "公開 DNS 生效中", "第一次開 Funnel 需要幾分鐘讓網址公開，這頁每 20 秒自動重查。"]
      : st?.publicDns === "fail" ? ["warn", "公開 DNS 查不到這個網址", esc(st.error || "請確認 Funnel 已開啟")]
      : ["todo", "公開 DNS", "先完成上面步驟"]);
    rows.push(st?.https === "ok" ? ["ok", "外網連得到這台", `${st.latencyMs} ms · 手機用行動網路也能掃碼登入`]
      : st?.https === "fail" ? ["warn", "外網連不到這台", esc(st.error || "")]
      : ["todo", "外網連線", "先完成上面步驟"]);

    const typed = $("#tsName", view)?.value; // keep what's being typed across auto re-checks
    $("#tsRows", view).innerHTML = rows.map((r) => tsStep(...r)).join("");
    if (typed != null && $("#tsName", view)) $("#tsName", view).value = typed;
    const left = rows.filter((r) => r[0] !== "ok").length;
    const sum = $("#tsSummary", view);
    sum.textContent = !st ? "無法檢查" : left ? `還差 ${left} 步` : "外網已就緒";
    sum.className = "tag " + (!st ? "neu" : left ? "warn" : "ok");
    $("#funnelLed", view).className = "led " + (st?.https === "ok" ? "ok" : "warn");
    if (st?.expectTarget) $("#tsCmdTarget", view).textContent = st.expectTarget;

    view.querySelectorAll("[data-ts]").forEach((b) => {
      b.onclick = () => busy(b, async () => {
        const r = await api("POST", `/admin/connect/funnel/${b.dataset.ts}`);
        tsFastUntil = Date.now() + 5 * 60 * 1000;
        const note = $("#tsNote", view);
        if (r.url) {
          window.open(r.url, "_blank", "noopener");
          note.hidden = false;
          note.className = "probe-msg";
          note.innerHTML = `${icon("open_in_new", "f")}<span>請在 Tailscale 頁面完成授權：<a href="${esc(r.url)}" target="_blank" rel="noopener">${esc(r.url)}</a>（沒自動開啟的話點這個連結）</span>`;
        } else {
          note.hidden = true;
        }
        await checkFunnel();
      });
    });
    const rn = $("[data-rename]", view);
    if (rn) rn.onclick = () => { tsRenaming = true; renderFunnelSteps(); $("#tsName", view).select(); };
    const rf = $("#tsRenameForm", view);
    if (rf) {
      $("#tsName", view).oninput = (e) => { e.target.value = e.target.value.toLowerCase().replace(/[^a-z0-9-]/g, ""); };
      $("#tsNameCancel", view).onclick = () => { tsRenaming = false; renderFunnelSteps(); };
      rf.onsubmit = (e) => {
        e.preventDefault();
        busy($("#tsNameSave", view), async () => {
          const r = await api("POST", "/admin/connect/funnel/rename", { name: $("#tsName", view).value });
          tsRenaming = false;
          cfg = await api("GET", "/admin/connect");
          renderCfg();
          toast(`已改名為 ${r.dnsName}，新網址的公開 DNS 需要幾分鐘生效`);
          tsFastUntil = Date.now() + 5 * 60 * 1000;
          await checkFunnel();
        });
      };
    }
    view.querySelectorAll("[data-apply]").forEach((b) => {
      b.onclick = () => busy(b, () => patchCfg({ mode: "funnel", funnelUrl: b.dataset.apply }, "已套用外網網址，配對 QR Code 會帶上它"));
    });
  };

  const checkFunnel = async () => {
    clearTimeout(tsTimer);
    if (g !== nav.gen || cfg.mode !== "funnel" || tsChecking) return;
    tsChecking = true;
    $("#tsSummary", view).textContent = "檢查中…";
    $("#tsSummary", view).className = "tag neu";
    try {
      tsSt = await api("GET", "/admin/connect/funnel");
    } catch {
      tsSt = null;
    } finally {
      tsChecking = false;
    }
    if (g !== nav.gen) return;
    renderFunnelSteps();
    if (tsSt?.https === "ok") {
      tsFastUntil = 0;
      $("#tsNote", view).hidden = true;
    }
    const fast = Date.now() < tsFastUntil;
    if (fast || tsSt?.publicDns === "pending") tsTimer = setTimeout(checkFunnel, fast ? 4000 : 20000);
  };

  $("#tsRecheck", view).onclick = () => busy($("#tsRecheck", view), checkFunnel);
  $("#modeFunnel", view).onclick = () => busy(null, async () => {
    await patchCfg({ mode: "funnel" });
    checkFunnel();
  });

  renderCfg();
  renderSessions();
  renderFunnelSteps();
  checkFunnel();
}
