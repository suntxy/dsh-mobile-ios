/* dsh-mobile-gateway — desktop settings panel ("设置 → 手机连接").
 * Plain browser module, no build step: loaded by the dsh web client module loader.
 * Talks to the gateway admin API same-origin through /dsh-mobile-gateway/mobile-api/v1
 * (registered by index.js on the host webServer), falling back to http://127.0.0.1:30800.
 */
window.__ModuleLoader__.load({
  id: "dsh-mobile-gateway",
  factory: function (require) {
    var module = { exports: {} };
    var exports = module.exports;
    var React = require("react");
    var h = React.createElement;

    // ------------------------------------------------------------------ i18n
    function currentLang() {
      try {
        var tag = (document.documentElement.lang || navigator.language || "zh").toLowerCase();
        return tag.indexOf("zh") === 0 ? "zh" : "en";
      } catch (e) { return "zh"; }
    }
    function useLang() {
      var state = React.useState(currentLang());
      React.useEffect(function () {
        if (typeof MutationObserver === "undefined") return undefined;
        var observer = new MutationObserver(function () { state[1](currentLang()); });
        observer.observe(document.documentElement, { attributes: true, attributeFilter: ["lang"] });
        return function () { observer.disconnect(); };
      }, []);
      return state[0];
    }
    function makeT(lang) {
      return function (zh, en) { return lang === "zh" ? zh : en; };
    }

    // ------------------------------------------------------------------ admin API client
    var API_BASES = ["/dsh-mobile-gateway/mobile-api/v1", "http://127.0.0.1:30800/mobile-api/v1"];
    function makeApi() {
      var preferred = 0;
      return function api(path, options) {
        options = options || {};
        var init = { method: options.method || "GET", headers: {} };
        if (options.body !== undefined) {
          init.headers["content-type"] = "application/json";
          init.body = JSON.stringify(options.body);
        }
        var order = preferred === 0 ? [0, 1] : [1, 0];
        function attempt(idx) {
          if (idx >= order.length) return Promise.reject(new Error("网关不可达"));
          var baseIdx = order[idx];
          var base = API_BASES[baseIdx];
          return fetch(base + path, init).then(function (res) {
            if ((res.status === 404 || res.status === 405) && idx + 1 < order.length) {
              return attempt(idx + 1);
            }
            return res.text().then(function (text) {
              var json = null;
              try { json = text ? JSON.parse(text) : null; } catch (e) { json = null; }
              if (!res.ok) {
                var err = new Error((json && json.error && json.error.message) || ("HTTP " + res.status));
                err.code = json && json.error && json.error.code;
                err.status = res.status;
                throw err;
              }
              preferred = baseIdx;
              return json;
            });
          }, function () {
            if (idx + 1 < order.length) return attempt(idx + 1);
            throw new Error("网关不可达（请确认桌面端插件已启用）");
          });
        }
        return attempt(0);
      };
    }

    // ------------------------------------------------------------------ style tokens
    var C = {
      text: "var(--dsw-alias-label-primary, inherit)",
      muted: "var(--dsw-alias-label-secondary, rgba(128,128,128,0.82))",
      line: "var(--dsw-alias-border-l1, rgba(128,128,128,0.22))",
      line2: "var(--dsw-alias-border-l2, rgba(128,128,128,0.34))",
      card: "var(--dsw-alias-bg-layer-1, rgba(128,128,128,0.06))",
      field: "var(--dsw-alias-bg-layer-2, rgba(128,128,128,0.12))",
      accent: "#4d6bfe",
      green: "#30a14e",
      amber: "#d9822b",
      red: "#e5484d",
      mono: "ui-monospace, SFMono-Regular, Menlo, Consolas, monospace",
    };
    var S = {
      root: { width: "100%", maxWidth: 720, display: "flex", flexDirection: "column", gap: 12, color: C.text, fontSize: 13, lineHeight: 1.5 },
      header: { display: "flex", alignItems: "center", justifyContent: "space-between", gap: 10, padding: "2px 2px 0" },
      h1: { fontSize: 18, fontWeight: 600, letterSpacing: "-0.01em", margin: 0 },
      h2: { fontSize: 13.5, fontWeight: 600, margin: 0 },
      card: { border: "1px solid " + C.line, borderRadius: 12, padding: 14, background: C.card, display: "flex", flexDirection: "column", gap: 10 },
      cardHead: { display: "flex", alignItems: "center", justifyContent: "space-between", gap: 10, flexWrap: "wrap" },
      row: { display: "flex", alignItems: "center", gap: 8, flexWrap: "wrap" },
      col: { display: "flex", flexDirection: "column", gap: 4, minWidth: 0 },
      code: { fontFamily: C.mono, fontSize: 12, background: C.field, borderRadius: 6, padding: "5px 8px", wordBreak: "break-all", userSelect: "text" },
      muted: { color: C.muted, fontSize: 12 },
      small: { fontSize: 12 },
      btn: { padding: "5px 12px", borderRadius: 8, border: "1px solid " + C.line2, background: "transparent", color: "inherit", cursor: "pointer", fontSize: 12.5, lineHeight: 1.5, fontFamily: "inherit" },
      btnPrimary: { padding: "6px 14px", borderRadius: 8, border: "1px solid " + C.accent, background: C.accent, color: "#fff", cursor: "pointer", fontSize: 12.5, fontWeight: 600, lineHeight: 1.5, fontFamily: "inherit" },
      btnDanger: { padding: "4px 10px", borderRadius: 8, border: "1px solid " + C.red, background: "transparent", color: C.red, cursor: "pointer", fontSize: 12, lineHeight: 1.5, fontFamily: "inherit" },
      btnGhost: { padding: "4px 10px", borderRadius: 8, border: "1px solid transparent", background: "transparent", color: C.muted, cursor: "pointer", fontSize: 12, lineHeight: 1.5, fontFamily: "inherit" },
      pill: { display: "inline-flex", alignItems: "center", gap: 5, padding: "2px 9px", borderRadius: 999, fontSize: 11.5, border: "1px solid transparent", whiteSpace: "nowrap" },
      dot: { width: 7, height: 7, borderRadius: 999, display: "inline-block", flex: "0 0 auto" },
      device: { border: "1px solid " + C.line, borderRadius: 10, padding: "10px 12px", display: "flex", flexDirection: "column", gap: 8 },
      toggleGrid: { display: "flex", flexWrap: "wrap", gap: "6px 14px" },
      toggle: { display: "inline-flex", alignItems: "center", gap: 6, fontSize: 12, cursor: "pointer", userSelect: "none" },
      activityRow: { display: "flex", alignItems: "baseline", gap: 8, padding: "4px 0", borderBottom: "1px dashed " + C.line, fontSize: 12 },
      time: { fontFamily: C.mono, fontSize: 11.5, color: C.muted, flex: "0 0 auto" },
      toast: { position: "fixed", left: "50%", bottom: 28, transform: "translateX(-50%)", background: "rgba(20,22,30,0.92)", color: "#fff", padding: "7px 14px", borderRadius: 999, fontSize: 12.5, zIndex: 9999, boxShadow: "0 6px 24px rgba(0,0,0,0.25)" },
      err: { border: "1px solid " + C.red, color: C.red, borderRadius: 8, padding: "6px 10px", fontSize: 12 },
    };

    // ------------------------------------------------------------------ tiny UI atoms
    function card(title, right, children, key) {
      return h("div", { key: key, style: S.card },
        h("div", { style: S.cardHead },
          h("div", { style: S.h2 }, title),
          right ? h("div", { style: S.row }, right) : null),
        children);
    }
    function pill(text, tone) {
      var color = tone === "green" ? C.green : tone === "amber" ? C.amber : tone === "red" ? C.red : C.muted;
      return h("span", { style: Object.assign({}, S.pill, { color: color, borderColor: color === C.muted ? C.line : color, background: "transparent" }) }, text);
    }
    function btn(label, onClick, kind, opts) {
      opts = opts || {};
      var style = kind === "primary" ? S.btnPrimary : kind === "danger" ? S.btnDanger : kind === "ghost" ? S.btnGhost : S.btn;
      if (opts.disabled) style = Object.assign({}, style, { opacity: 0.5, cursor: "default" });
      return h("button", { type: "button", style: style, onClick: opts.disabled ? undefined : onClick, title: opts.title || undefined }, label);
    }
    function toggle(label, checked, onChange, disabled) {
      return h("label", { style: S.toggle, title: label },
        h("input", { type: "checkbox", checked: !!checked, disabled: !!disabled, onChange: function (e) { onChange(e.target.checked); } }),
        h("span", null, label));
    }
    function pad2(n) { return n < 10 ? "0" + n : "" + n; }
    function clockTime(value) {
      try {
        var d = new Date(value);
        if (isNaN(d.getTime())) return "";
        return pad2(d.getHours()) + ":" + pad2(d.getMinutes()) + ":" + pad2(d.getSeconds());
      } catch (e) { return ""; }
    }
    function ago(ts, t) {
      if (!ts) return t("从未", "never");
      var diff = Date.now() - Number(ts);
      if (diff < 60e3) return t("刚刚", "just now");
      if (diff < 3600e3) return Math.floor(diff / 60e3) + t(" 分钟前", " min ago");
      if (diff < 86400e3) return Math.floor(diff / 3600e3) + t(" 小时前", " h ago");
      return new Date(Number(ts)).toLocaleDateString();
    }
    function shortId(id) {
      var s = String(id || "");
      return s.length > 14 ? s.slice(0, 6) + "…" + s.slice(-4) : s;
    }

    var ACTIONS = {
      "pair": ["配对成功", "Device paired", "green"],
      "pair-begin": ["生成配对码", "Pair code issued", ""],
      "input": ["发送指令", "Command sent", ""],
      "allow": ["允许一次", "Allowed once", "green"],
      "deny": ["拒绝", "Denied", "red"],
      "allow-session": ["本次会话允许", "Allowed for session", "green"],
      "auto-allow": ["自动通过 · 未提醒", "Auto-allowed · no prompt", "green"],
      "mode": ["切换审批模式", "Approval mode changed", "amber"],
      "session-create": ["新建会话", "Session created", ""],
      "cancel": ["停止运行", "Run stopped", "amber"],
      "revoked": ["吊销设备", "Device revoked", "red"],
      "revoked-all": ["吊销全部设备", "All devices revoked", "red"],
      "device-update": ["修改设备权限", "Permissions updated", ""],
      "device-rename": ["重命名设备", "Device renamed", ""],
      "job-cancel": ["取消后台任务", "Job cancelled", "amber"],
    };
    function actionMeta(action, t) {
      var m = ACTIONS[action];
      if (!m) return [action, action, ""];
      return [t(m[0], m[1]), action, m[2]];
    }
    function describeActivity(item, t) {
      var parts = []
      if (item.tool) parts.push(item.tool)
      if (item.command) parts.push(String(item.command).split("\n")[0].slice(0, 72))
      if (item.decision && item.action === "mode") parts.push(item.decision === "auto" ? t("→ 免确认", "→ auto") : t("→ 逐次确认", "→ ask"))
      if (item.mode && item.action === "input") parts.push(item.mode === "steer" ? t("插话", "steer") : t("排队", "queue"))
      if (item.action === "input" && item.sessionId) parts.push("#" + shortId(item.sessionId))
      if (item.action === "revoked-all" && item.count !== undefined) parts.push("×" + item.count)
      return parts.join(" · ")
    }

    var PERMISSION_ROWS = [
      { key: "allowInput", zh: "允许发送指令", en: "Send commands" },
      { key: "allowApprove", zh: "允许审批", en: "Approve tool calls" },
      { key: "allowFiles", zh: "允许查看文件与结果", en: "View files & results" },
      { key: "allowTerminal", zh: "允许查看终端 / 任务", en: "View terminals & jobs" },
      { key: "readOnly", zh: "只读模式（只看不发、不可审批）", en: "Read-only (view only)" },
      { key: "followHost", zh: "免确认跟随宿主", en: "Follow host auto mode" },
      { key: "allowToggleAuto", zh: "允许手机切换免确认", en: "Allow phone to toggle auto" },
    ];

    // Actionable hints keyed by the stable `hintCodes` emitted from src/channels.js.
    var CHANNEL_HINTS = {
      lan_disabled: ["局域网直连已关闭（配置 lanEnabled: false）。在插件配置中开启并重启网关后可用。", "LAN direct is disabled (lanEnabled: false). Enable it in the plugin config and restart the gateway."],
      lan_detecting: ["正在检测局域网地址与 Bonjour 广播，请稍后点「重新检测通道」。", "Detecting LAN addresses and Bonjour advertisement — click Re-check channel in a moment."],
      lan_no_address: ["未检测到局域网 IP 地址。请确认 Mac 已连接 Wi‑Fi 或以太网，然后点「重新检测通道」。", "No LAN IP address detected. Make sure this Mac is on Wi-Fi or Ethernet, then click Re-check channel."],
      lan_local_error: ["Bonjour 广播异常。可点「重新检测通道」重试；按 IP 直连通常仍然可用。", "Bonjour advertisement failed. Click Re-check channel to retry; direct IP access usually still works."],
      lan_selfcheck_failed: ["网关自检无法访问自己的局域网地址：请检查 macOS 防火墙是否允许 DeepSeek Harness / dsh 接收传入连接，或更换 Wi‑Fi。", "The gateway could not reach its own LAN address: check that the macOS firewall allows incoming connections to DeepSeek Harness / dsh, or switch Wi-Fi."],
      lan_waiting_phone: ["本机局域网通道已就绪，但还没有手机通过局域网连上：请确认 iPhone 与 Mac 处于同一 Wi‑Fi（非访客网络、未开启 AP 隔离），并在 iPhone「设置 → dsh mobile → 本地网络」中允许访问。", "LAN is ready but no phone has connected over it yet: keep the iPhone and Mac on the same Wi-Fi (not a guest network, no AP isolation) and allow Local Network access for dsh mobile in iOS Settings."],
      lan_phone_failed: ["手机最近一次经局域网连接失败：请确认在同一 Wi‑Fi、关闭路由器 AP 隔离/访客网络，并允许 dsh mobile 的「本地网络」权限。", "The phone's latest LAN attempt failed: use the same Wi-Fi, disable AP isolation / guest network, and allow Local Network permission for dsh mobile."],
      lan_no_device: ["还没有配对的手机：点「生成配对码」并在 iPhone 上完成配对。", "No paired phone yet: generate a pairing code and pair from the iPhone."],
      tailscale_disabled: ["Tailscale 自动通道已关闭（autoTailscale: false 且未配置 publicUrl）。", "Tailscale auto channel is off (autoTailscale: false and no publicUrl configured)."],
      tailscale_detecting: ["正在检测 Tailscale 状态与已开放的 HTTPS 端口，请稍后点「重新检测通道」。", "Detecting Tailscale and open HTTPS ports — click Re-check channel in a moment."],
      tailscale_not_installed: ["未检测到 Tailscale（或命令不可用）。请安装并登录 Tailscale，或仅使用局域网直连。", "Tailscale was not found (or its CLI is unavailable). Install and sign in to Tailscale, or use LAN direct only."],
      tailscale_offline: ["Mac 上的 Tailscale 未连接：请打开 Tailscale 并确认已登录，然后点「重新检测通道」。", "Tailscale on this Mac is not connected: open Tailscale and make sure you are signed in, then click Re-check channel."],
      tailscale_channel_error: ["Tailscale 通道未就绪：请确认 tailscale serve 正常后点「重新检测通道」。", "The Tailscale channel is not ready: make sure tailscale serve is healthy, then click Re-check channel."],
      tailscale_selfcheck_failed: ["网关自检无法经 Tailscale 访问自己的网关：请确认 Mac 的 Tailscale 在线，并点「重新检测通道」。", "The gateway could not reach itself through Tailscale: make sure Tailscale is online on this Mac, then click Re-check channel."],
      tailscale_waiting_phone: ["本机 Tailscale 通道已就绪，但还没有手机经 Tailscale 连上：请在 iPhone 上打开 Tailscale 并登录同一 tailnet。", "The Tailscale channel is ready but no phone has connected through it yet: open Tailscale on the iPhone and sign in to the same tailnet."],
      tailscale_phone_failed: ["手机最近一次经 Tailscale 连接失败：请打开 iPhone 上的 Tailscale，确认已连接并与 Mac 登录同一 tailnet。", "The phone's latest Tailscale attempt failed: open Tailscale on the iPhone and make sure it is connected to the same tailnet as this Mac."],
    };

    // ------------------------------------------------------------------ panel
    function MobileGatewayPanel(props) {
      var lang = useLang();
      var t = makeT(lang);
      var api = props.api;
      var statusState = React.useState(null);
      var status = statusState[0], setStatus = statusState[1];
      var devicesState = React.useState([]);
      var devices = devicesState[0], setDevices = devicesState[1];
      var activityState = React.useState([]);
      var activity = activityState[0], setActivity = activityState[1];
      var errorState = React.useState("");
      var error = errorState[0], setError = errorState[1];
      var pairState = React.useState(null);
      var pair = pairState[0], setPair = pairState[1];
      var qrFailState = React.useState(false);
      var qrFailed = qrFailState[0], setQrFailed = qrFailState[1];
      var confirmState = React.useState("");
      var confirmRevoke = confirmState[0], setConfirmRevoke = confirmState[1];
      var busyState = React.useState("");
      var busy = busyState[0], setBusy = busyState[1];
      var nowState = React.useState(Date.now());
      var now = nowState[0], setNow = nowState[1];
      var toastState = React.useState("");
      var toast = toastState[0], setToast = toastState[1];
      var toastTimer = React.useRef(null);

      function flash(msg) {
        setToast(msg);
        if (toastTimer.current) clearTimeout(toastTimer.current);
        toastTimer.current = setTimeout(function () { setToast(""); }, 1800);
      }
      function copy(text) {
        try {
          if (navigator.clipboard && navigator.clipboard.writeText) {
            navigator.clipboard.writeText(text).then(function () { flash(t("已复制", "Copied")); }, function () { flash(t("复制失败，请手动选择", "Copy failed")); });
            return;
          }
        } catch (e) { /* fall through */ }
        flash(t("请手动选择复制", "Select and copy manually"));
      }
      function refresh() {
        return Promise.all([
          api("/admin/status").then(function (s) { setStatus(s); setError(""); }, function (e) { setError(e.message || String(e)); }),
          api("/admin/devices").then(function (r) { setDevices((r && r.devices) || []); }, function () {}),
          api("/admin/activity?limit=24").then(function (r) { setActivity((r && r.items) || []); }, function () {}),
        ]);
      }
      React.useEffect(function () {
        refresh();
        var timer = setInterval(function () { refresh(); }, 5000);
        var tick = setInterval(function () { setNow(Date.now()); }, 1000);
        return function () { clearInterval(timer); clearInterval(tick); if (toastTimer.current) clearTimeout(toastTimer.current); };
      }, []);

      function startPair() {
        setBusy("pair");
        api("/admin/pair/begin", { method: "POST" }).then(function (res) {
          setPair(res);
          setQrFailed(false);
          setNow(Date.now());
          flash(t("已生成配对码，5 分钟内有效", "Pairing code issued (valid 5 min)"));
          return refresh();
        }).catch(function (e) {
          setError(e.message || String(e));
        }).then(function () { setBusy(""); });
      }
      function refreshChannel() {
        if (busy === "channel") return;
        setBusy("channel");
        var refreshed = false;
        Promise.all([
          api("/admin/tailscale/refresh", { method: "POST" }).catch(function () { return null; }),
          api("/admin/lan/refresh", { method: "POST" }).catch(function () { return null; }),
        ]).then(function (results) {
          if (results[0] || results[1]) refreshed = true;
          return api("/admin/channels/check", { method: "POST" }).catch(function () { return null; });
        }).then(function (checked) {
          if (checked) refreshed = true;
          if (refreshed) flash(t("已重新检测局域网与 Tailscale 通道", "LAN and Tailscale channels re-checked"));
          else setError(t("重新检测失败，请确认桌面端插件已启用", "Re-check failed — make sure the gateway plugin is running"));
          return refresh();
        }).then(function () { setBusy(""); });
      }
      function patchPermissions(dev, key, value) {
        var next = {};
        var perms = dev.permissions || {};
        for (var k in perms) if (Object.prototype.hasOwnProperty.call(perms, k)) next[k] = perms[k];
        next[key] = !!value;
        setBusy(dev.deviceId);
        api("/admin/devices/" + encodeURIComponent(dev.deviceId), { method: "PATCH", body: { permissions: next } }).then(function (res) {
          setDevices(function (list) {
            return list.map(function (d) { return d.deviceId === dev.deviceId && res && res.device ? Object.assign({}, res.device, { self: d.self }) : d; });
          });
        }).catch(function (e) { setError(e.message || String(e)); }).then(function () { setBusy(""); });
      }
      function renameDevice(dev) {
        var name = null;
        try { name = window.prompt(t("新的设备名称", "New device name"), dev.name || ""); } catch (e) { name = null; }
        if (!name || !name.trim()) return;
        setBusy(dev.deviceId);
        api("/admin/devices/" + encodeURIComponent(dev.deviceId), { method: "PATCH", body: { name: name.trim() } }).then(function (res) {
          setDevices(function (list) {
            return list.map(function (d) { return d.deviceId === dev.deviceId && res && res.device ? Object.assign({}, res.device, { self: d.self }) : d; });
          });
          flash(t("已重命名", "Renamed"));
        }).catch(function (e) { setError(e.message || String(e)); }).then(function () { setBusy(""); });
      }
      function revokeDevice(dev) {
        if (confirmRevoke !== dev.deviceId) { setConfirmRevoke(dev.deviceId); return; }
        setConfirmRevoke("");
        setBusy(dev.deviceId);
        api("/admin/devices/" + encodeURIComponent(dev.deviceId), { method: "DELETE" }).then(function () {
          flash(t("已吊销，设备令牌立即失效", "Revoked — token is invalid immediately"));
          return refresh();
        }).catch(function (e) { setError(e.message || String(e)); }).then(function () { setBusy(""); });
      }
      function revokeAll() {
        if (confirmRevoke !== "__all__") { setConfirmRevoke("__all__"); return; }
        setConfirmRevoke("");
        setBusy("__all__");
        api("/admin/devices/revoke-all", { method: "POST" }).then(function (r) {
          flash(t("已吊销全部设备", "All devices revoked") + (r && r.revoked !== undefined ? " ×" + r.revoked : ""));
          return refresh();
        }).catch(function (e) { setError(e.message || String(e)); }).then(function () { setBusy(""); });
      }

      // ---- header ----
      var running = status && status.gateway && status.gateway.listening;
      var channel = status && status.channel ? status.channel : null;
      var channelReady = !!(channel && channel.state === "ready");
      var lan = status && status.lan ? status.lan : null;
      var channels = status && status.channels ? status.channels : null;
      var chLan = channels && channels.lan ? channels.lan : null;
      var chTs = channels && channels.tailscale ? channels.tailscale : null;
      var lanReady = !!(lan && lan.state === "ready" && lan.advertised);
      var lanOrigin = (status && status.lanOrigin) || (lan && lan.origins && lan.origins[0]) || "";
      function chanStatusText(ch, zh, en) {
        if (!ch) return zh + t("状态未知", " unknown");
        if (ch.status === "ok") return zh + t("已连接", " connected");
        if (ch.status === "ready") return zh + t("待手机连接", " waiting for phone");
        if (ch.status === "disabled") return zh + t("已关闭", " off");
        return zh + t("无法连接", " failed");
      }
      function chanStatusTone(ch) {
        if (!ch) return "";
        if (ch.status === "ok") return "green";
        if (ch.status === "ready") return "amber";
        if (ch.status === "disabled") return "";
        return "red";
      }
      function chanStatusColor(ch) {
        if (!ch) return C.muted;
        if (ch.status === "ok") return C.green;
        if (ch.status === "ready") return C.amber;
        if (ch.status === "disabled") return C.muted;
        return C.red;
      }
      var lanPillText = chLan ? chanStatusText(chLan, t("局域网", "LAN") + " ", "") : (lanReady
        ? t("局域网直连 · ", "LAN direct · ") + ((lan.addresses && lan.addresses[0]) || "LAN")
        : (lan && lan.state === "disabled" ? t("局域网已关闭", "LAN off") : t("局域网未就绪", "LAN not ready")));
      var lanPillTone = chLan ? chanStatusTone(chLan) : (lanReady ? "green" : (lan && (lan.state === "unavailable" || lan.state === "error") ? "red" : ""));
      var channelPillText = chTs ? chanStatusText(chTs, "Tailscale ", "") : (channelReady
        ? (channel.mode === "explicit"
          ? t("自定义地址", "Custom URL")
          : (channel.mountAdded
            ? t("Tailscale 自动通道 · 复用 :", "Tailscale auto · reused :") + channel.port
            : t("Tailscale 通道 · :", "Tailscale channel · :") + channel.port))
        : (channel && channel.state === "disconnected" ? t("Tailscale 未连接", "Tailscale offline") : t("Tailscale 通道未就绪", "Tailscale channel not ready")));
      var channelPillTone = chTs ? chanStatusTone(chTs) : (channelReady ? "green" : (channel && channel.state === "disconnected" ? "amber" : (channel && channel.state === "pending" ? "" : "red")));
      var header = h("div", { style: S.header },
        h("div", { style: S.row },
          h("h1", { style: S.h1 }, t("手机连接", "Phone access")),
          status ? pill(t("网关运行中", "Gateway online") + " · :" + status.gateway.port, running ? "green" : "red") : pill(t("连接中…", "Connecting…"), ""),
          status ? pill(channelPillText, channelPillTone) : null,
          status ? pill(lanPillText, lanPillTone) : null,
          status && status.mock ? pill("MOCK", "amber") : null),
        status ? h("div", { style: S.muted }, "dsh-mobile-gateway v" + status.gateway.version + " · API v" + status.gateway.apiVersion) : null);

      var errBanner = error ? h("div", { style: S.err }, t("网关接口不可用：", "Gateway API unavailable: ") + error) : null;

      // ---- channel status + address card ----
      var channelDetail = channelReady
        ? (channel.mode === "explicit"
          ? t("使用显式配置的 publicUrl。", "Using the explicitly configured publicUrl.")
          : (channel.mountAdded
            ? t("已自动复用 Tailscale 已开放的 HTTPS 端口 :" + channel.port + "，并在 " + channel.path + " 提供网关；手机无需任何手动配置。", "Automatically reusing the Tailscale HTTPS port :" + channel.port + " already open, mounted at " + channel.path + " — nothing to configure on the phone.")
            : t("已通过 Tailscale 已开放的 HTTPS 端口 :" + channel.port + " 的 " + channel.path + " 提供访问；无需执行任何命令。", "Served through the Tailscale HTTPS port :" + channel.port + " already open, at " + channel.path + " — no commands to run.")))
        : (channel && channel.state === "pending"
          ? t("正在检测 Tailscale 与已开放端口…", "Detecting Tailscale and open ports…")
          : t("Tailscale 自动通道未就绪：", "Tailscale automatic channel not ready: ") + ((channel && channel.error) || (channel && channel.state) || t("未知原因", "unknown")));
      var lanDetail = !lan
        ? t("网关未返回局域网状态。", "No LAN status reported by the gateway.")
        : lanReady
          ? t("已开启 Bonjour 广播（" + (lan.serviceType || "_dsh-mobile._tcp") + " · " + (lan.serviceName || "dsh-mobile") + "）：同一 Wi‑Fi 下的 iPhone 会自动发现这台 Mac 并优先直连。局域网为明文 HTTP，仅建议在可信网络使用；公共 Wi‑Fi 会回退 Tailscale。", "Bonjour advertising is on (" + (lan.serviceType || "_dsh-mobile._tcp") + " · " + (lan.serviceName || "dsh-mobile") + "): iPhones on the same Wi-Fi discover this Mac and connect directly first. LAN traffic is plaintext HTTP — fine for trusted networks; public Wi-Fi falls back to Tailscale.")
          : lan.state === "disabled"
            ? t("局域网直连已关闭（配置 lanEnabled: false）。", "LAN direct is disabled (lanEnabled: false).")
            : lan.state === "pending"
              ? t("正在检测局域网与 Bonjour 广播…", "Detecting LAN and Bonjour advertisement…")
              : (lan.state === "unavailable"
                ? t("局域网直连未就绪：", "LAN direct not ready: ") + (lan.error || t("未检测到局域网地址", "no LAN address"))
                : t("局域网广播异常：", "LAN advertisement error: ") + (lan.error || lan.state || t("未知原因", "unknown")));

      function channelHintLines(ch) {
        if (!ch) return [];
        var codes = ch.hintCodes || [];
        var fallback = ch.hints || [];
        var out = [];
        var seen = {};
        var phoneReport = ch.phoneReport;
        for (var i = 0; i < codes.length; i++) {
          var code = codes[i];
          var def = CHANNEL_HINTS[code];
          var text = def ? t(def[0], def[1]) : fallback[i];
          if (!text) continue;
          var detail = "";
          if (code === "lan_local_error" || code === "lan_selfcheck_failed") {
            detail = (code === "lan_selfcheck_failed" && ch.selfCheck && ch.selfCheck.error) || ch.localError || "";
          } else if (code === "tailscale_offline" || code === "tailscale_channel_error") {
            detail = ch.localError || (ch.tailscale && ch.tailscale.backendState) || "";
          } else if (code === "lan_phone_failed" || code === "tailscale_phone_failed") {
            detail = (phoneReport && phoneReport.error) || "";
            if (phoneReport && phoneReport.hint) detail = detail ? detail + " · " + phoneReport.hint : phoneReport.hint;
          }
          if (detail && text.indexOf(detail) < 0) {
            if (code === "tailscale_offline" || code === "tailscale_channel_error") text = text.replace(/[。.]$/, "") + t("（", " (") + detail + t("）。", ").");
            else text = text + t("（", " (") + detail + t("）", ")");
          }
          if (!seen[text]) { seen[text] = 1; out.push(text); }
        }
        return out;
      }

      function channelBlock(ch, nameZh, nameEn, origin, note, kindText) {
        if (!ch) return null;
        var statusText = ch.status === "ok" ? t("已连接", "Connected")
          : ch.status === "ready" ? t("通道就绪 · 等待手机连接", "Ready · waiting for phone")
          : ch.status === "disabled" ? t("已关闭", "Disabled") : t("无法连接", "Failed");
        var rows = [];
        rows.push(h("div", { style: S.row },
          h("span", { style: Object.assign({}, S.dot, { background: chanStatusColor(ch) }) }),
          h("span", { style: { fontWeight: 600 } }, t(nameZh, nameEn)),
          pill(statusText, chanStatusTone(ch)),
          channels && channels.current === ch.kind ? pill(t("手机正在使用此通道", "phone on this channel"), "green") : null,
          ch.phoneConnected && ch.connections > 1 ? pill(t("连接数 ", "conns ") + ch.connections, "") : null));
        rows.push(h("div", { style: S.code }, origin || "—"));
        if (ch.phoneConnected && ch.devices && ch.devices.length) {
          rows.push(h("div", { style: { color: C.green, fontSize: 12 } },
            t("已配对的手机已通过此通道连上：", "Phone connected via this channel: ") + ch.devices.map(function (d) { return d.deviceName || d.deviceId || "iPhone"; }).join("、")));
        } else if (ch.phoneReport) {
          var pr = ch.phoneReport;
          rows.push(h("div", { style: pr.ok ? { color: C.green, fontSize: 12 } : S.err },
            t("手机端最近检测（", "Phone last probe (") + ago(pr.at, t) + t("）：", "): ")
            + (pr.ok ? t("成功", "ok") + (pr.latencyMs != null ? " · " + pr.latencyMs + " ms" : "") : t("失败", "failed") + (pr.error ? " · " + pr.error : ""))
            + (pr.deviceName ? " · " + pr.deviceName : "") + (pr.fresh ? "" : t("（已过期）", " (stale)"))));
        } else {
          rows.push(h("div", { style: S.muted }, t("手机端尚未上报此通道的检测结果。", "No probe report from the phone yet.")));
        }
        if (ch.selfCheck) {
          rows.push(h("div", { style: ch.selfCheck.ok ? { color: C.green, fontSize: 12 } : S.err },
            t("网关自检（", "Gateway self-check (") + clockTime(ch.selfCheck.at) + t("）：", "): ")
            + (ch.selfCheck.ok ? t("正常", "ok") + (ch.selfCheck.latencyMs != null ? " · " + ch.selfCheck.latencyMs + " ms" : "") : t("失败", "failed") + (ch.selfCheck.error ? " · " + ch.selfCheck.error : ""))));
        }
        if (note) {
          rows.push(h("div", { style: ch.localReady ? Object.assign({}, S.muted, { fontSize: 12 }) : (ch.status === "disabled" ? S.muted : Object.assign({}, S.err, { fontSize: 12 })) }, note));
        }
        var hints = channelHintLines(ch);
        for (var i = 0; i < hints.length; i++) {
          rows.push(h("div", { key: "hint" + i, style: { display: "flex", gap: 6, alignItems: "flex-start", fontSize: 12, color: C.amber, background: "rgba(217,130,43,0.08)", border: "1px solid rgba(217,130,43,0.28)", borderRadius: 8, padding: "6px 8px" } },
            h("span", { style: { flex: "0 0 auto" } }, "!"),
            h("span", { style: { minWidth: 0 } }, hints[i])));
        }
        return h("div", { key: ch.kind, style: Object.assign({}, S.col, { gap: 6, paddingTop: 8, borderTop: "1px solid " + C.line }) }, rows);
      }

      var primaryCopy = status ? (status.lanOrigin || status.publicOrigin || "") : "";
      var channelsCheckedAt = channels && channels.checkedAt ? clockTime(channels.checkedAt) : "";
      var addrCard = status ? card(t("连接通道与地址", "Channels & connection"), [
        btn(t("复制地址", "Copy URL"), function () { copy(primaryCopy); }, "", { disabled: !primaryCopy }),
        btn(busy === "channel" ? t("检测中…", "Checking…") : t("重新检测通道", "Re-check channel"), refreshChannel, "ghost", { disabled: busy === "channel" }),
      ], h("div", { style: Object.assign({}, S.col, { gap: 8 }) },
        channelBlock(chLan, "局域网直连（同一 Wi‑Fi 优先）", "LAN direct (same Wi-Fi, preferred)", lanOrigin, lanDetail),
        channelBlock(chTs, "Tailscale 远程（不同网络回退）", "Tailscale remote (fallback)", status.publicOrigin, channelDetail),
        h("div", { style: Object.assign({}, S.muted, { paddingTop: 6, borderTop: "1px solid " + C.line }) },
          t("本机回环网关（模拟器 / 本机调试）", "Loopback gateway (simulator / local debugging)") + "：" + (status.loopbackOrigin || ("http://127.0.0.1:" + status.gateway.port))
          + (channelsCheckedAt ? " · " + t("状态更新于 ", "updated ") + channelsCheckedAt : "")
          + (channels && channels.current ? " · " + t("当前手机通道：", "current phone channel: ") + (channels.current === "lan" ? t("局域网直连", "LAN direct") : channels.current === "tailscale" ? "Tailscale" : t("本机回环", "loopback")) : ""))
      )) : null;

      // ---- pairing card ----
      var remainMs = pair ? Math.max(0, pair.expiresAt - now) : 0;
      var expired = pair ? remainMs <= 0 : false;
      var countdown = expired ? t("已过期，请重新生成", "Expired — generate a new code") :
        pad2(Math.floor(remainMs / 60000)) + ":" + pad2(Math.floor((remainMs % 60000) / 1000));
      var qrBase = qrFailed ? "http://127.0.0.1:30800/mobile-api/v1" : "/dsh-mobile-gateway/mobile-api/v1";
      var qrEnabled = status && status.features && status.features.qr;
      var pairCard = card(t("配对一台 iPhone", "Pair an iPhone"), [
        pair ? pill(countdown, expired ? "red" : "amber") : null,
        btn(busy === "pair" ? t("生成中…", "Generating…") : (pair ? t("重新生成配对码", "New code") : t("生成配对码", "Generate code")), startPair, "primary", { disabled: busy === "pair" }),
      ],
        pair ? h("div", { style: { display: "flex", gap: 14, flexWrap: "wrap", alignItems: "flex-start" } },
          qrEnabled !== false && pair.pairUrl ? h("div", { style: { width: 132, height: 132, borderRadius: 10, overflow: "hidden", background: "#fff", border: "1px solid " + C.line, flex: "0 0 auto", opacity: expired ? 0.35 : 1 } },
            h("img", { src: qrBase + "/admin/qr.svg?text=" + encodeURIComponent(pair.pairUrl), alt: "QR", width: 132, height: 132, style: { display: "block", width: 132, height: 132 }, onError: function () { setQrFailed(true); } })) : null,
          h("div", { style: Object.assign({}, S.col, { flex: "1 1 260px", gap: 8 }) },
            h("div", { style: S.col },
              h("div", { style: S.muted }, t("配对码（6 位，一次性）", "Pairing code (6 digits, single use)")),
              h("div", { style: { fontFamily: C.mono, fontSize: 30, fontWeight: 700, letterSpacing: "6px", lineHeight: 1.2, opacity: expired ? 0.4 : 1 } }, String(pair.code || "").replace(/(\d{3})(\d{3})/, "$1 $2"))),
            h("div", { style: S.col },
              h("div", { style: S.muted }, t("配对链接（在手机「配对 → 粘贴链接」使用）", "Pair link (paste in the app)")),
              h("div", { style: S.code }, pair.pairUrl || "—"),
              !pair.pairUrl ? h("div", { style: S.err }, t("自动通道未就绪，暂时无法生成配对链接；请先连接 Wi‑Fi 或登录 Tailscale，再点上方「重新检测通道」。本机模拟器调试可直接使用主机 ", "Automatic channel not ready, so no pair link yet — join Wi-Fi or Tailscale, then re-check the channel above. For a local simulator use host ") + (status.loopbackOrigin || ("http://127.0.0.1:" + status.gateway.port)) + t(" 与此配对码。", " with this code.")) : null),
              pair && pair.pairUrl ? h("div", { style: S.muted }, t("配对链接 / 二维码已包含局域网、Tailscale 与本机回环候选地址；App 会优先局域网直连，失败时自动回退 Tailscale。", "The pair link / QR includes LAN, Tailscale and loopback candidates; the app prefers LAN and falls back to Tailscale automatically.")) : null,
            h("div", { style: S.row },
              btn(t("复制配对链接", "Copy pair link"), function () { copy(pair.pairUrl || ""); }, "", { disabled: !pair.pairUrl }),
              btn(t("复制配对码", "Copy code"), function () { copy(pair.code || ""); }, "ghost"),
              qrEnabled === false ? h("span", { style: S.muted }, t("（二维码组件未安装，可使用配对链接）", "(QR module missing — use the link)")) : null))) :
          h("div", { style: S.muted }, t("生成后：iPhone 打开 dsh mobile，同一 Wi‑Fi 下会自动发现这台 Mac，也可扫码或粘贴配对链接（已包含全部候选地址）。插件会自动复用 Tailscale 已开放端口作为远程回退，全程无需手动配置；配对码 5 分钟有效、仅可使用一次，连续输错 8 次锁定 10 分钟。", "Generate a code: on the same Wi-Fi the iPhone discovers this Mac automatically, or scan the QR / paste the link (all candidates included). The plugin reuses the Tailscale port already open as remote fallback — no manual setup; codes last 5 minutes, work once, and lock for 10 minutes after 8 wrong tries.")));

      // ---- devices card ----
      var devicesCard = card(t("已配对设备", "Paired devices") + "（" + devices.length + "）", [
        devices.length ? btn(confirmRevoke === "__all__" ? t("再点一次确认全部吊销", "Click again to revoke all") : t("全部吊销", "Revoke all"), revokeAll, "danger", { disabled: busy === "__all__" }) : null,
      ],
        devices.length === 0
          ? h("div", { style: S.muted }, t("还没有设备。生成配对码并在手机上完成配对后会出现在这里。", "No devices yet. Generate a code and pair from the phone."))
          : devices.map(function (dev) {
            var perms = dev.permissions || {};
            var eff = dev.effectivePermissions || {};
            var isBusy = busy === dev.deviceId;
            return h("div", { key: dev.deviceId, style: Object.assign({}, S.device, { opacity: isBusy ? 0.6 : 1 }) },
              h("div", { style: S.cardHead },
                h("div", { style: S.row },
                  h("span", { style: Object.assign({}, S.dot, { background: dev.online ? C.green : C.muted, opacity: dev.online ? 1 : 0.5 }) }),
                  h("span", { style: { fontWeight: 600 } }, dev.name || t("未命名设备", "Unnamed device")),
                  dev.online ? pill(t("在线", "online"), "green") : pill(t("离线", "offline"), ""),
                  dev.online && dev.channel ? pill(dev.channel === "lan" ? t("局域网直连", "LAN direct") : dev.channel === "tailscale" ? "Tailscale" : t("本机回环", "loopback"), dev.channel === "lan" ? "green" : dev.channel === "tailscale" ? "amber" : "") : null,
                  dev.self ? pill(t("本机", "this phone"), "") : null,
                  perms.readOnly ? pill(t("只读", "read-only"), "amber") : null,
                  perms.allowToggleAuto ? pill(t("可切换免确认", "can toggle auto"), "amber") : null),
                h("div", { style: S.row },
                  btn(t("重命名", "Rename"), function () { renameDevice(dev); }, "ghost", { disabled: isBusy }),
                  btn(confirmRevoke === dev.deviceId ? t("再点一次确认吊销", "Click again to revoke") : t("吊销", "Revoke"), function () { revokeDevice(dev); }, "danger", { disabled: isBusy }))),
              h("div", { style: Object.assign({}, S.muted, { fontFamily: C.mono }) },
                dev.deviceId + " · " + t("配对 ", "paired ") + (dev.createdAt ? new Date(dev.createdAt).toLocaleString() : "—") + " · " + t("最近活动 ", "last seen ") + ago(dev.lastSeenAt, t)),
              h("div", { style: S.toggleGrid },
                PERMISSION_ROWS.map(function (row) {
                  var checked = row.key === "readOnly" ? !!perms.readOnly : row.key === "followHost" ? perms.followHost !== false : !!perms[row.key];
                  var disabled = isBusy || ((row.key === "allowInput" || row.key === "allowApprove" || row.key === "allowToggleAuto") && !!perms.readOnly);
                  return h("span", { key: row.key }, toggle(t(row.zh, row.en), checked, function (v) { patchPermissions(dev, row.key, v); }, disabled));
                })),
              perms.readOnly ? h("div", { style: S.muted }, t("只读模式已开启：手机只能查看；发送指令 / 审批 / 切换免确认被临时强制关闭，关闭只读后恢复原有授权。", "Read-only is on: the phone can only view; sending, approving and toggling auto are forced off until read-only is turned off.")) : null);
          }));

      // ---- activity card ----
      var activityCard = card(t("最近活动", "Recent activity"), h("span", { style: S.muted }, t("只记设备、动作、工具名与命令摘要，不记消息正文", "Device, action, tool and command summary only — never message bodies")),
        activity.length === 0
          ? h("div", { style: S.muted }, t("暂无活动", "No activity yet"))
          : h("div", { style: { display: "flex", flexDirection: "column" } },
            activity.slice().reverse().slice(0, 16).map(function (item, i) {
              var meta = actionMeta(item.action, t);
              var desc = describeActivity(item, t);
              return h("div", { key: i, style: S.activityRow },
                h("span", { style: S.time }, clockTime(item.ts)),
                h("span", { style: { flex: "0 0 auto", fontWeight: 600, color: meta[2] === "green" ? C.green : meta[2] === "amber" ? C.amber : meta[2] === "red" ? C.red : "inherit" } }, meta[0]),
                desc ? h("span", { style: { minWidth: 0, wordBreak: "break-word", opacity: 0.86 } }, desc) : null,
                item.deviceId ? h("span", { style: Object.assign({}, S.time, { marginLeft: "auto" }) }, shortId(item.deviceId)) : null);
            })));

      var footer = h("div", { style: Object.assign({}, S.muted, { textAlign: "center", padding: "2px 0 6px" }) },
        t("桌面端是本机唯一可信来源：配对码与设备管理只在本机可用；局域网直连为明文 HTTP，设备令牌仍可随时吊销，手机端没有二次确认弹层，审批单击即生效。", "This desktop is the only trusted authority: pairing codes and device management stay local-only; LAN direct is plaintext HTTP, device tokens stay revocable, and approvals on the phone take effect with a single tap."));

      return h("div", { style: S.root },
        header,
        errBanner,
        addrCard,
        pairCard,
        devicesCard,
        activityCard,
        footer,
        toast ? h("div", { style: S.toast }, toast) : null);
    }

    function safeRegister(name, fn) {
      try { fn(); } catch (error) {
        try { console.warn("[dsh-mobile-gateway] register failed, skipped: " + name, error); } catch (e) { /* ignore */ }
      }
    }

    function apply(ctx) {
      var api = makeApi();
      function Section() { return h(MobileGatewayPanel, { api: api }); }
      safeRegister("settings.section", function () {
        ctx.slots.inject("settings.section", function () {
          return ctx.slots.register({
            name: "settings.section",
            id: "mobile-gateway",
            order: 3,
            label: function () { return currentLang() === "zh" ? "手机连接" : "Phone access"; },
            inject: function () { return { api: api }; },
          }, Section);
        });
      });
    }

    module.exports = { name: "dsh-mobile-gateway", inject: ["slots", "connection"], apply: apply };
    return module.exports;
  },
});
