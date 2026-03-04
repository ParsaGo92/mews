const appShell = document.getElementById("appShell");
const loginView = document.getElementById("loginView");
const loginForm = document.getElementById("loginForm");
const loginHint = document.getElementById("loginHint");
const loginMessageEl = document.getElementById("loginMessage");
const loginSubmitBtn = document.getElementById("loginSubmitBtn");
const authWarning = document.getElementById("authWarning");
const securityBanner = document.getElementById("securityBanner");
const logoutBtn = document.getElementById("logoutBtn");
const adminUsername = document.getElementById("adminUsername");

const usersBody = document.getElementById("usersBody");
const messageEl = document.getElementById("message");
const createUserForm = document.getElementById("createUserForm");
const settingsForm = document.getElementById("settingsForm");
const passwordForm = document.getElementById("passwordForm");
const refreshBtn = document.getElementById("refreshBtn");
const saveAndRestartBtn = document.getElementById("saveAndRestart");
const navButtons = document.querySelectorAll(".nav-btn");
const viewPanes = document.querySelectorAll(".view-pane");
const themeOptions = document.querySelectorAll("[data-theme-select]");
const preferDarkMedia = window.matchMedia ? window.matchMedia("(prefers-color-scheme: dark)") : null;

const setupGate = document.getElementById("setupGate");
const setupStatusText = document.getElementById("setupStatusText");
const setupPreflightBtn = document.getElementById("setupPreflightBtn");
const setupForm = document.getElementById("setupForm");
const setupVlessFields = document.querySelectorAll(".setup-vless-field");
const setupStep1 = document.getElementById("setupStep1");
const setupStep2 = document.getElementById("setupStep2");
const setupStep3 = document.getElementById("setupStep3");
const setupStep4 = document.getElementById("setupStep4");
const settingsVlessFields = document.querySelectorAll(".settings-vless-field");
const vlessProfileCard = document.getElementById("vlessProfileCard");
const vlessLocalPortInput = document.getElementById("vlessLocalPort");
const vlessLocalLinkInput = document.getElementById("vlessLocalLink");
const vlessCopyBtn = document.getElementById("vlessCopyBtn");
const vlessRefreshBtn = document.getElementById("vlessRefreshBtn");

const lbForm = document.getElementById("lbForm");
const lbTargets = document.getElementById("lbTargets");
const lbAddTargetBtn = document.getElementById("lbAddTargetBtn");
const lbDisableBtn = document.getElementById("lbDisableBtn");
const lbRefreshBtn = document.getElementById("lbRefreshBtn");
const diagRefreshBtn = document.getElementById("diagRefreshBtn");
const reconfigureBtn = document.getElementById("reconfigureBtn");
const checkPreflightBtn = document.getElementById("checkPreflightBtn");

const VIEW_KEY = "dnstt_panel_active_view";
const THEME_KEY = "oreyzon_theme";

let panelGated = true;
let preflightDone = false;
let authV2Enabled = false;
let csrfToken = "";
let isAuthenticated = false;
let lastSetupState = null;

class ApiError extends Error {
  constructor(message, status, code, data) {
    super(message);
    this.name = "ApiError";
    this.status = status;
    this.code = code;
    this.data = data;
  }
}

function say(text = "", kind = "") {
  messageEl.textContent = text;
  messageEl.className = `message ${kind}`.trim();
}

function sayLogin(text = "", kind = "") {
  loginMessageEl.textContent = text;
  loginMessageEl.className = `message ${kind}`.trim();
}

function markSetupSteps(step) {
  const mapping = [setupStep1, setupStep2, setupStep3, setupStep4];
  mapping.forEach((node, idx) => {
    node.classList.toggle("active", idx < step);
  });
}

function setGated(gated) {
  panelGated = gated;
  document.body.classList.toggle("gated", gated);
  setupGate.classList.toggle("hidden", !gated);
  if (gated) {
    viewPanes.forEach((pane) => pane.classList.remove("active"));
    navButtons.forEach((btn) => btn.classList.remove("active"));
  } else {
    setView(localStorage.getItem(VIEW_KEY) || "dashboard");
  }
}

function statusFa(status) {
  const map = {
    active: "فعال",
    disabled: "غیرفعال",
    expired: "منقضی",
    inactive: "غیرفعال",
    failed: "خطا",
    unknown: "نامشخص",
    enabled: "فعال",
    static: "ثابت",
    indirect: "غیرفعال",
  };
  return map[String(status || "").toLowerCase()] || String(status || "-");
}

function localizeError(message, code = "", data = {}) {
  const c = String(code || "").toUpperCase();
  if (c === "AUTH_INVALID_CREDENTIALS") return "نام کاربری یا رمز عبور اشتباه است.";
  if (c === "AUTH_LOCKED") {
    const remain = Number(data?.remaining_seconds || 0);
    const mins = Math.max(1, Math.ceil(remain / 60));
    return `ورود موقتاً قفل شده است. ${mins} دقیقه دیگر تلاش کنید.`;
  }
  if (c === "ADMIN_NOT_INITIALIZED") return "ادمین اولیه تعریف نشده است.";
  if (c === "INVALID_PASSWORD_POLICY") return "رمز جدید باید حداقل ۸ کاراکتر قابل چاپ باشد.";
  if (c === "CSRF_INVALID") return "نشست معتبر نیست. دوباره وارد شوید.";
  if (c === "UNAUTHORIZED") return "نیاز به ورود مجدد دارید.";
  if (c === "AGENT_SOCKET_MISSING") return "Agent backend در دسترس نیست.";
  if (c === "AGENT_TOKEN_MISSING") return "توکن Agent پیدا نشد.";
  if (c === "SYSTEMD_UNAVAILABLE") return "systemd در این محیط در دسترس نیست.";
  if (c === "INVALID_DOMAIN") return "دامنه واردشده معتبر نیست.";
  if (c === "INVALID_TUNNEL_MODE") return "حالت تونل معتبر نیست.";
  if (c === "INVALID_VLESS_PORT") return "پورت VLESS معتبر نیست.";
  if (c === "INVALID_VLESS_UUID") return "UUID معتبر نیست.";
  if (c === "XRAY_INSTALL_FAILED") return "نصب Xray انجام نشد.";
  if (c === "XRAY_SERVICE_FAILED") return "سرویس Xray اجرا نشد.";
  if (c === "VLESS_CONFIG_FAILED") return "کانفیگ VLESS ساخته نشد.";
  if (c === "INVALID_TARGETS") return "لیست Targetها معتبر نیست.";
  if (c === "AUTH_V2_DISABLED") return "حالت لاگین جدید غیرفعال است.";
  if (c === "UNHANDLED_ERROR") return "عملیات با خطای سیستمی متوقف شد.";

  const text = String(message || "");
  if (!text) return "خطا";
  if (text.includes("username already exists")) return "نام کاربری تکراری است.";
  if (text.includes("password must be at least")) return "رمز عبور کوتاه است.";
  if (text.includes("invalid username")) return "نام کاربری معتبر نیست.";
  if (text.includes("user not found")) return "کاربر پیدا نشد.";
  return text;
}

function formatGB(bytes) {
  return `${(Number(bytes || 0) / 1024 ** 3).toFixed(2)} GB`;
}

function setView(view) {
  if (panelGated) return;
  const target = view || "dashboard";
  navButtons.forEach((btn) => btn.classList.toggle("active", btn.dataset.viewTarget === target));
  viewPanes.forEach((pane) => pane.classList.toggle("active", pane.dataset.viewPane === target));
  localStorage.setItem(VIEW_KEY, target);
}

function getInitialTheme() {
  const saved = localStorage.getItem(THEME_KEY);
  if (saved === "dark" || saved === "light") return saved;
  return window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches ? "dark" : "light";
}

function setTheme(theme, persist = true) {
  const next = theme === "dark" ? "dark" : "light";
  document.documentElement.setAttribute("data-theme", next);
  document.documentElement.style.colorScheme = next;
  themeOptions.forEach((button) => {
    button.classList.toggle("active", button.dataset.themeSelect === next);
  });
  if (persist) localStorage.setItem(THEME_KEY, next);
}

function setServiceButtonsDisabled(disabled) {
  document.querySelectorAll("[data-service]").forEach((btn) => {
    btn.disabled = disabled;
  });
}

function setDashboard(data) {
  const service = data.service || {};
  const users = data.users || {};

  const serviceAvailable = Boolean(service.available);
  const activeText = serviceAvailable ? statusFa(service.active) : "در دسترس نیست";
  const enabledText = serviceAvailable ? statusFa(service.enabled) : "غیرفعال";

  document.getElementById("serviceState").textContent = activeText;
  document.getElementById("serviceEnabled").textContent = `فعال‌سازی: ${enabledText}`;
  document.getElementById("usersTotal").textContent = users.total ?? 0;
  document.getElementById("usersBreakdown").textContent = `فعال ${users.active ?? 0} | منقضی ${users.expired ?? 0} | غیرفعال ${users.disabled ?? 0}`;
  document.getElementById("trafficUsed").textContent = formatGB(users.used_bytes);
  document.getElementById("trafficQuota").textContent = `سقف ${formatGB(users.quota_bytes)}`;
  document.getElementById("trafficPercent").textContent = `${users.usage_pct ?? 0}%`;
  document.getElementById("trafficRemain").textContent = `باقی‌مانده ${formatGB(users.remaining_bytes)}`;

  setServiceButtonsDisabled(!serviceAvailable);
}

function renderUsers(users) {
  if (!Array.isArray(users) || users.length === 0) {
    usersBody.innerHTML = `<div class="user-row empty">کاربری نیست.</div>`;
    return;
  }

  usersBody.innerHTML = users
    .map((user) => {
      const status = user.effective_status || user.status || "active";
      const usagePct = Math.max(0, Math.min(100, Number(user.usage_pct || 0)));
      const expiry = user.expires_at || "بدون انقضا";
      return `
        <div class="user-row">
          <div class="user-meta">
            <strong>${user.username}</strong>
            <span class="mono">${user.id}</span>
          </div>
          <div class="user-status">
            <span class="status ${status}">${statusFa(status)}</span>
            <span class="mono">${user.ip_limit} آی‌پی</span>
          </div>
          <div class="user-usage">
            <small>${user.used_gb} از ${user.quota_gb} GB</small>
            <div class="bar"><span style="width:${usagePct}%"></span></div>
            <small class="mono">${expiry}</small>
          </div>
          <div class="tiny-actions">
            <button data-action="toggle" data-id="${user.id}" data-status="${status}">
              <svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 12h16M12 4l8 8-8 8"></path></svg>
              <span>${status === "disabled" ? "فعال" : "غیرفعال"}</span>
            </button>
            <button data-action="plus1" data-id="${user.id}">
              <svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5v14M5 12h14"></path></svg>
              <span>1GB+</span>
            </button>
            <button data-action="reset" data-id="${user.id}">
              <svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M20 12a8 8 0 1 1-2.3-5.6M20 4v6h-6"></path></svg>
              <span>ریست</span>
            </button>
            <button data-action="delete" data-id="${user.id}" class="ghost">
              <svg class="icon" viewBox="0 0 24 24" aria-hidden="true"><path d="M6 7h12M9 7V5h6v2m-7 0v12m4-12v12m4-12v12M5 7l1 13h12l1-13"></path></svg>
              <span>حذف</span>
            </button>
          </div>
        </div>
      `;
    })
    .join("");
}

function applySettings(settings) {
  const conf = settings.config || {};
  const run = settings.runtime || {};
  for (const [key, val] of Object.entries(conf)) {
    if (settingsForm.elements[key]) settingsForm.elements[key].value = val || "";
  }
  for (const [key, val] of Object.entries(run)) {
    if (settingsForm.elements[key]) settingsForm.elements[key].value = val || "";
  }
  updateVlessUiState(getActiveTunnelMode());
}

function getActiveTunnelMode() {
  return String(
    settingsForm?.elements?.TUNNEL_MODE?.value
    || setupForm?.elements?.tunnel_mode?.value
    || lastSetupState?.config?.tunnel_mode
    || "socks",
  ).toLowerCase();
}

function updateVlessUiState(mode) {
  const vless = String(mode || "").toLowerCase() === "vless";
  setupVlessFields.forEach((node) => node.classList.toggle("hidden", !vless));
  settingsVlessFields.forEach((node) => node.classList.toggle("hidden", !vless));
  vlessProfileCard?.classList.toggle("hidden", !vless);
  if (!vless && vlessLocalLinkInput) {
    vlessLocalLinkInput.value = "";
  }
}

function addLbTargetRow(target = {}) {
  const row = document.createElement("div");
  row.className = "lb-target";
  row.innerHTML = `
    <input data-k="name" placeholder="name" value="${target.name || ""}" />
    <input data-k="host" placeholder="host" value="${target.host || "127.0.0.1"}" />
    <input data-k="port" type="number" min="1" max="65535" placeholder="port" value="${target.port || 22}" />
    <input data-k="weight" type="number" min="1" max="100" placeholder="weight" value="${target.weight || 1}" />
    <select data-k="enabled">
      <option value="true" ${target.enabled !== false ? "selected" : ""}>enabled</option>
      <option value="false" ${target.enabled === false ? "selected" : ""}>disabled</option>
    </select>
    <button type="button" class="ghost lb-remove-target">حذف</button>
  `;
  lbTargets.appendChild(row);
}

function collectLbConfig() {
  const fd = new FormData(lbForm);
  const listenPort = Number(fd.get("listen_port"));
  const algorithm = String(fd.get("algorithm") || "weighted_round_robin");
  const targets = [...lbTargets.querySelectorAll(".lb-target")].map((row, idx) => {
    const read = (k) => row.querySelector(`[data-k="${k}"]`)?.value ?? "";
    return {
      name: read("name") || `be-${idx + 1}`,
      host: read("host"),
      port: Number(read("port")),
      weight: Number(read("weight") || 1),
      enabled: read("enabled") !== "false",
    };
  });
  return { listen_port: listenPort, algorithm, targets };
}

function setAuthVisualMode() {
  logoutBtn.classList.toggle("hidden", !authV2Enabled);
  if (!authV2Enabled) {
    adminUsername.textContent = "Legacy";
  }
}

function renderDiagnostics(payload = {}) {
  const auth = payload.auth || {};
  const setup = payload.setup || {};
  const preflight = payload.preflight || {};
  const agent = payload.agent || {};
  const service = payload.service || {};
  const lb = payload.loadbalancer || {};
  const runtime = payload.runtime || {};

  const authMode = auth.v2_enabled ? "Session" : "Legacy";
  const authMeta = auth.v2_enabled
    ? (auth.admin_exists ? `admin آماده | timeout ${Math.round(Number(auth.session_ttl_seconds || 0) / 3600)}h` : "admin تعریف نشده")
    : "Basic Auth/بدون سشن";
  document.getElementById("diagAuthValue").textContent = authMode;
  document.getElementById("diagAuthMeta").textContent = authMeta;

  const setupOk = Boolean(setup.ok && setup.data?.is_configured);
  document.getElementById("diagSetupValue").textContent = setupOk ? "کامل" : "ناقص";
  document.getElementById("diagSetupMeta").textContent = `preflight: ${preflight.ok ? "ok" : "fail"}`;

  const agentReady = Boolean(agent.socket_exists && agent.token_available);
  document.getElementById("diagAgentValue").textContent = agentReady ? "ready" : "missing";
  document.getElementById("diagAgentMeta").textContent = `sock:${agent.socket_exists ? "ok" : "no"} | token:${agent.token_available ? "ok" : "no"}`;

  document.getElementById("diagServiceValue").textContent = statusFa(service.active || "unknown");
  document.getElementById("diagServiceMeta").textContent = `enabled: ${statusFa(service.enabled || "unknown")}`;

  const lbEnabled = Boolean(lb.data?.enabled);
  document.getElementById("diagLbValue").textContent = lbEnabled ? "فعال" : "غیرفعال";
  document.getElementById("diagLbMeta").textContent = lbEnabled
    ? `port: ${lb.data?.listen_port ?? "-"}`
    : "direct target";

  const profile = runtime.network_profile || "-";
  const mode = runtime.tunnel_mode || "-";
  const mtu = runtime.mtu || "-";
  const vlessMeta = String(mode).toLowerCase() === "vless" ? ` | vless:${runtime.vless_port || "-"}` : "";
  document.getElementById("diagRuntimeValue").textContent = `${profile} | ${mode}`;
  document.getElementById("diagRuntimeMeta").textContent = `mtu:${mtu} | target:${runtime.target_port || "-"} | udp:${runtime.udp_port || "-"}${vlessMeta}`;
}

function setAuthWarning(text) {
  const has = Boolean(text);
  authWarning.classList.toggle("hidden", !has);
  securityBanner.classList.toggle("hidden", !has);
  authWarning.textContent = has ? text : "";
  securityBanner.textContent = has ? text : "";
}

function showLogin() {
  loginView.classList.remove("hidden");
  appShell.classList.add("hidden");
  setGated(true);
  isAuthenticated = false;
}

function showApp(username) {
  appShell.classList.remove("hidden");
  loginView.classList.add("hidden");
  adminUsername.textContent = username || "admin";
  isAuthenticated = true;
}

function clearAuthState() {
  csrfToken = "";
  isAuthenticated = false;
}

async function api(path, options = {}, config = {}) {
  const method = String(options.method || "GET").toUpperCase();
  const mutating = method === "POST" || method === "PUT" || method === "PATCH" || method === "DELETE";

  const headers = { ...(options.headers || {}) };
  if (!(options.body instanceof FormData) && !headers["Content-Type"] && options.body !== undefined) {
    headers["Content-Type"] = "application/json";
  }
  if (authV2Enabled && mutating && !config.publicRoute && csrfToken) {
    headers["X-CSRF-Token"] = csrfToken;
  }

  const response = await fetch(path, {
    credentials: "include",
    ...options,
    method,
    headers,
  });

  const body = await response.json().catch(() => ({}));

  if (response.status === 401 && authV2Enabled && !config.allow401) {
    clearAuthState();
    showLogin();
    say("");
    sayLogin("نشست شما منقضی شد. دوباره وارد شوید.", "error");
  }

  if (!response.ok) {
    const code = String(body.code || `HTTP_${response.status}`);
    const data = body.data || {};
    const rawMessage = body.message || body.error || `HTTP ${response.status}`;
    throw new ApiError(localizeError(rawMessage, code, data), response.status, code, data);
  }

  return body;
}

async function refreshLbState() {
  const result = await api("/api/loadbalancer");
  const data = result.data || {};
  lbForm.elements.listen_port.value = data.listen_port || 19080;
  lbForm.elements.algorithm.value = data.algorithm || "weighted_round_robin";
  lbTargets.innerHTML = "";
  const targets = Array.isArray(data.targets) ? data.targets : [];
  if (targets.length === 0) {
    addLbTargetRow();
  } else {
    targets.forEach((target) => addLbTargetRow(target));
  }
}

async function refreshDiagnostics() {
  const diagnostics = await api("/api/system/diagnostics");
  renderDiagnostics(diagnostics);
}

async function refreshVlessProfile() {
  if (getActiveTunnelMode() !== "vless") {
    if (vlessLocalLinkInput) vlessLocalLinkInput.value = "";
    return;
  }
  const localPort = Number(vlessLocalPortInput?.value || 1081);
  const safePort = Number.isFinite(localPort) && localPort >= 1 && localPort <= 65535 ? localPort : 1081;
  const result = await api(`/api/vless/profile?local_port=${safePort}`);
  const data = result.data || {};
  if (vlessLocalLinkInput) {
    vlessLocalLinkInput.value = data.enabled ? String(data.local_link || "") : "";
  }
}

function firstNonEmpty(...values) {
  for (const value of values) {
    const text = String(value ?? "").trim();
    if (text) return text;
  }
  return "";
}

function buildReconfigurePayload() {
  const setupConfig = (lastSetupState && lastSetupState.config) || {};
  const nsSubdomain = firstNonEmpty(
    settingsForm?.elements?.NS_SUBDOMAIN?.value,
    settingsForm?.elements?.DNSTT_DOMAIN?.value,
    setupForm?.elements?.ns_subdomain?.value,
    setupConfig.ns_subdomain,
  );
  const networkProfile = firstNonEmpty(
    settingsForm?.elements?.NETWORK_PROFILE?.value,
    setupForm?.elements?.network_profile?.value,
    setupConfig.network_profile,
    "balanced",
  );
  const tunnelMode = firstNonEmpty(
    settingsForm?.elements?.TUNNEL_MODE?.value,
    setupForm?.elements?.tunnel_mode?.value,
    setupConfig.tunnel_mode,
    "socks",
  );
  const adaptiveMtu = firstNonEmpty(
    settingsForm?.elements?.ADAPTIVE_MTU?.value,
    setupForm?.elements?.adaptive_mtu?.value,
    setupConfig.adaptive_mtu,
    "true",
  );
  const mtuRaw = firstNonEmpty(
    settingsForm?.elements?.MTU_VALUE?.value,
    setupForm?.elements?.mtu?.value,
    setupConfig.mtu,
    "1100",
  );
  const mtu = Number(mtuRaw);
  const vlessPortRaw = firstNonEmpty(
    settingsForm?.elements?.VLESS_PORT?.value,
    setupForm?.elements?.vless_port?.value,
    setupConfig.vless_port,
    "21080",
  );
  const vlessUuid = firstNonEmpty(
    settingsForm?.elements?.VLESS_UUID?.value,
    setupForm?.elements?.vless_uuid?.value,
    setupConfig.vless_uuid,
  );
  if (!nsSubdomain) throw new Error("دامنه NS تنظیم نشده است.");
  if (!Number.isFinite(mtu)) throw new Error("MTU معتبر نیست.");
  const payload = {
    ns_subdomain: nsSubdomain,
    network_profile: networkProfile,
    tunnel_mode: tunnelMode,
    adaptive_mtu: adaptiveMtu.toLowerCase() === "false" ? "false" : "true",
    mtu,
  };
  if (tunnelMode === "vless") {
    const vlessPort = Number(vlessPortRaw);
    if (!Number.isFinite(vlessPort) || vlessPort < 1 || vlessPort > 65535) {
      throw new Error("پورت VLESS معتبر نیست.");
    }
    payload.vless_port = vlessPort;
    if (vlessUuid) payload.vless_uuid = vlessUuid;
  }
  return payload;
}

async function checkSetupState() {
  const result = await api("/api/setup/state");
  const data = result.data || {};
  lastSetupState = data;
  const configured = Boolean(data.is_configured);
  if (configured) {
    setGated(false);
    setupStatusText.textContent = "نصب کامل است";
    markSetupSteps(4);
  } else {
    setGated(true);
    setupStatusText.textContent = "نصب کامل نشده";
    markSetupSteps(preflightDone ? 2 : 1);
    if (data.config && data.config.ns_subdomain && setupForm.elements.ns_subdomain) {
      setupForm.elements.ns_subdomain.value = data.config.ns_subdomain;
    }
    if (data.config && data.config.network_profile && setupForm.elements.network_profile) {
      setupForm.elements.network_profile.value = data.config.network_profile;
    }
    if (data.config && data.config.tunnel_mode && setupForm.elements.tunnel_mode) {
      setupForm.elements.tunnel_mode.value = data.config.tunnel_mode;
    }
    if (data.config && data.config.vless_port && setupForm.elements.vless_port) {
      setupForm.elements.vless_port.value = data.config.vless_port;
    }
    if (data.config && data.config.vless_uuid && setupForm.elements.vless_uuid) {
      setupForm.elements.vless_uuid.value = data.config.vless_uuid;
    }
    if (data.config && data.config.mtu && setupForm.elements.mtu) {
      setupForm.elements.mtu.value = data.config.mtu;
    }
    if (data.config && data.config.adaptive_mtu && setupForm.elements.adaptive_mtu) {
      setupForm.elements.adaptive_mtu.value = data.config.adaptive_mtu;
    }
  }
  updateVlessUiState(getActiveTunnelMode());
  return configured;
}

async function refreshAll() {
  const configured = await checkSetupState();
  await refreshDiagnostics();
  if (!configured) return;

  const [dashboard, users, settings] = await Promise.all([
    api("/api/dashboard"),
    api("/api/users"),
    api("/api/settings"),
  ]);
  setDashboard(dashboard);
  renderUsers(users.users || []);
  applySettings(settings);
  await refreshVlessProfile();
  await refreshLbState();
  await refreshDiagnostics();
}

async function runPreflightCheck() {
  const result = await api("/api/setup/preflight", { method: "POST", body: "{}" });
  const data = result.data || {};
  if (!data.is_root) {
    throw new Error("برای نصب اولیه باید backend با دسترسی root اجرا شود.");
  }
  preflightDone = true;
  markSetupSteps(2);
  setupStatusText.textContent = "Preflight موفق";
}

async function checkAuthBootstrap() {
  let bootstrap;
  try {
    bootstrap = await api("/api/auth/bootstrap-status", {}, { publicRoute: true, allow401: true });
  } catch (error) {
    if (error instanceof ApiError && (error.status === 401 || error.status === 404)) {
      authV2Enabled = false;
      setAuthVisualMode();
      setAuthWarning("");
      return { bypassLogin: true };
    }
    throw error;
  }
  const data = bootstrap.data || {};
  authV2Enabled = Boolean(data.auth_v2_enabled);
  setAuthVisualMode();

  if (!authV2Enabled) {
    setAuthWarning("");
    return { bypassLogin: true };
  }

  if (data.insecure_transport_warning) {
    setAuthWarning("هشدار امنیتی: پنل روی HTTP اجرا شده است. برای محیط عملیاتی از HTTPS استفاده کنید.");
  } else {
    setAuthWarning("");
  }

  if (!data.admin_exists) {
    showLogin();
    loginHint.textContent = "ادمین اولیه تعریف نشده است.";
    sayLogin("با دستور CLI رمز ادمین را ست کنید: python3 panel/admin_cli.py reset-password --username admin --password '...'", "error");
    loginSubmitBtn.disabled = true;
    return { halt: true };
  }

  loginHint.textContent = "برای مدیریت پنل وارد شوید.";
  loginSubmitBtn.disabled = false;

  try {
    const me = await api("/api/auth/me", { method: "GET" }, { allow401: true });
    const meData = me.data || {};
    csrfToken = String(meData.csrf_token || "");
    showApp(String(meData.username || "admin"));
    return { alreadyLoggedIn: true };
  } catch (error) {
    if (error instanceof ApiError && error.status === 401) {
      showLogin();
      return { requireLogin: true };
    }
    throw error;
  }
}

setupForm?.elements?.tunnel_mode?.addEventListener("change", (event) => {
  updateVlessUiState(String(event.target.value || ""));
});

settingsForm?.elements?.TUNNEL_MODE?.addEventListener("change", (event) => {
  updateVlessUiState(String(event.target.value || ""));
});

vlessRefreshBtn?.addEventListener("click", async () => {
  try {
    await refreshVlessProfile();
    say("لینک VLESS بروزرسانی شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

vlessLocalPortInput?.addEventListener("change", async () => {
  try {
    await refreshVlessProfile();
  } catch (_error) {
    // ignore auto-refresh errors, user can click refresh explicitly.
  }
});

vlessCopyBtn?.addEventListener("click", async () => {
  const text = String(vlessLocalLinkInput?.value || "").trim();
  if (!text) {
    say("ابتدا لینک VLESS را بسازید.", "error");
    return;
  }
  try {
    await navigator.clipboard.writeText(text);
    say("لینک کپی شد.", "ok");
  } catch (_error) {
    say("کپی انجام نشد.", "error");
  }
});

setupPreflightBtn.addEventListener("click", async () => {
  say();
  try {
    await runPreflightCheck();
    await refreshDiagnostics();
    say("پیش‌نیازها بررسی شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

setupForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  say();
  const payload = Object.fromEntries(new FormData(setupForm).entries());
  payload.mtu = Number(payload.mtu || 1100);
  if (String(payload.tunnel_mode || "").toLowerCase() === "vless") {
    payload.vless_port = Number(payload.vless_port || 21080);
    if (!String(payload.vless_uuid || "").trim()) delete payload.vless_uuid;
  } else {
    delete payload.vless_port;
    delete payload.vless_uuid;
  }
  markSetupSteps(4);
  setupStatusText.textContent = "در حال نصب...";
  try {
    await api("/api/setup/install", { method: "POST", body: JSON.stringify(payload) });
    setupStatusText.textContent = "نصب کامل شد";
    setGated(false);
    await refreshAll();
    say("راه‌اندازی کامل شد.", "ok");
  } catch (error) {
    setupStatusText.textContent = "نصب ناموفق";
    markSetupSteps(2);
    say(error.message, "error");
  }
});

loginForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (!authV2Enabled) return;
  sayLogin("");

  const payload = Object.fromEntries(new FormData(loginForm).entries());
  loginSubmitBtn.disabled = true;
  try {
    const result = await api("/api/auth/login", {
      method: "POST",
      body: JSON.stringify({
        username: String(payload.username || "").trim(),
        password: String(payload.password || ""),
      }),
    }, { publicRoute: true, allow401: true });

    csrfToken = String(result?.data?.csrf_token || "");
    showApp(String(result?.data?.username || "admin"));
    loginForm.reset();
    await refreshAll();
    say("", "");
  } catch (error) {
    sayLogin(error.message, "error");
  } finally {
    loginSubmitBtn.disabled = false;
  }
});

logoutBtn.addEventListener("click", async () => {
  if (!authV2Enabled) return;
  say();
  try {
    await api("/api/auth/logout", { method: "POST", body: "{}" });
  } catch (error) {
    // If session is already gone, continue to login view.
  }
  clearAuthState();
  showLogin();
  sayLogin("از پنل خارج شدید.", "ok");
});

createUserForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  say();
  const payload = Object.fromEntries(new FormData(createUserForm).entries());
  payload.quota_gb = Number(payload.quota_gb || 0);
  payload.ip_limit = Number(payload.ip_limit || 1);
  if (!payload.expires_at) delete payload.expires_at;

  try {
    await api("/api/users", { method: "POST", body: JSON.stringify(payload) });
    createUserForm.reset();
    createUserForm.elements.quota_gb.value = 10;
    createUserForm.elements.ip_limit.value = 1;
    await refreshAll();
  } catch (error) {
    say(error.message, "error");
  }
});

usersBody.addEventListener("click", async (event) => {
  const target = event.target.closest("button");
  if (!target) return;
  const action = target.dataset.action;
  const id = target.dataset.id;
  if (!action || !id) return;

  say();
  try {
    if (action === "delete") {
      await api(`/api/users/${id}`, { method: "DELETE" });
    } else if (action === "reset") {
      await api(`/api/users/${id}`, { method: "PATCH", body: JSON.stringify({ reset_usage: true }) });
    } else if (action === "plus1") {
      await api(`/api/users/${id}`, { method: "PATCH", body: JSON.stringify({ add_used_gb: 1 }) });
    } else if (action === "toggle") {
      const status = target.dataset.status;
      const next = status === "disabled" ? "active" : "disabled";
      await api(`/api/users/${id}`, { method: "PATCH", body: JSON.stringify({ status: next }) });
    }
    await refreshAll();
  } catch (error) {
    say(error.message, "error");
  }
});

document.querySelectorAll("[data-service]").forEach((button) => {
  button.addEventListener("click", async () => {
    const action = button.dataset.service;
    if (!action) return;
    say();
    try {
      await api(`/api/service/${action}`, { method: "POST", body: "{}" });
      await refreshAll();
    } catch (error) {
      say(error.message, "error");
    }
  });
});

refreshBtn.addEventListener("click", async () => {
  say();
  try {
    await refreshAll();
  } catch (error) {
    say(error.message, "error");
  }
});

settingsForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  say();
  const payload = Object.fromEntries(new FormData(settingsForm).entries());
  Object.keys(payload).forEach((key) => {
    if (payload[key] === "") delete payload[key];
  });
  if (String(payload.TUNNEL_MODE || "").toLowerCase() !== "vless") {
    delete payload.VLESS_PORT;
    delete payload.VLESS_UUID;
  }
  try {
    await api("/api/settings", { method: "PUT", body: JSON.stringify(payload) });
    await refreshAll();
    say("تنظیمات ذخیره شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

saveAndRestartBtn.addEventListener("click", async () => {
  say();
  const payload = Object.fromEntries(new FormData(settingsForm).entries());
  Object.keys(payload).forEach((key) => {
    if (payload[key] === "") delete payload[key];
  });
  if (String(payload.TUNNEL_MODE || "").toLowerCase() !== "vless") {
    delete payload.VLESS_PORT;
    delete payload.VLESS_UUID;
  }
  try {
    await api("/api/settings", { method: "PUT", body: JSON.stringify(payload) });
    await api("/api/service/restart", { method: "POST", body: "{}" });
    await refreshAll();
    say("تنظیمات ذخیره و سرویس ریستارت شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

passwordForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  if (!authV2Enabled) {
    say("این قابلیت فقط در حالت Auth V2 فعال است.", "error");
    return;
  }

  const fd = new FormData(passwordForm);
  const payload = {
    current_password: String(fd.get("current_password") || ""),
    new_password: String(fd.get("new_password") || ""),
  };

  try {
    const result = await api("/api/auth/change-password", {
      method: "POST",
      body: JSON.stringify(payload),
    });
    csrfToken = String(result?.data?.csrf_token || csrfToken);
    passwordForm.reset();
    say("رمز ادمین تغییر کرد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

lbAddTargetBtn.addEventListener("click", () => addLbTargetRow());

lbTargets.addEventListener("click", (event) => {
  const btn = event.target.closest(".lb-remove-target");
  if (!btn) return;
  const row = btn.closest(".lb-target");
  if (!row) return;
  row.remove();
  if (lbTargets.querySelectorAll(".lb-target").length === 0) addLbTargetRow();
});

lbForm.addEventListener("submit", async (event) => {
  event.preventDefault();
  say();
  try {
    const config = collectLbConfig();
    await api("/api/loadbalancer", { method: "PUT", body: JSON.stringify(config) });
    await refreshLbState();
    say("Load Balancer اعمال شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

lbDisableBtn.addEventListener("click", async () => {
  say();
  try {
    await api("/api/loadbalancer/disable", { method: "POST", body: "{}" });
    await refreshLbState();
    say("Load Balancer غیرفعال شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

lbRefreshBtn.addEventListener("click", async () => {
  say();
  try {
    await refreshLbState();
    say("وضعیت LB بروزرسانی شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

diagRefreshBtn.addEventListener("click", async () => {
  say();
  try {
    await refreshDiagnostics();
    say("سلامت سیستم بروزرسانی شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

checkPreflightBtn.addEventListener("click", async () => {
  say();
  try {
    await runPreflightCheck();
    await refreshDiagnostics();
    say("Preflight موفق بود.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

reconfigureBtn.addEventListener("click", async () => {
  say();
  try {
    const payload = buildReconfigurePayload();
    await api("/api/setup/reconfigure", { method: "POST", body: JSON.stringify(payload) });
    await refreshAll();
    say("بازپیکربندی انجام شد.", "ok");
  } catch (error) {
    say(error.message, "error");
  }
});

navButtons.forEach((button) => {
  button.addEventListener("click", () => setView(button.dataset.viewTarget || "dashboard"));
});

themeOptions.forEach((button) => {
  button.addEventListener("click", () => {
    setTheme(button.dataset.themeSelect === "dark" ? "dark" : "light");
  });
});

if (preferDarkMedia) {
  preferDarkMedia.addEventListener("change", (event) => {
    if (localStorage.getItem(THEME_KEY)) return;
    setTheme(event.matches ? "dark" : "light", false);
  });
}

(async () => {
  try {
    setTheme(getInitialTheme(), false);

    const authState = await checkAuthBootstrap();
    if (authState.halt) return;

    if (authState.bypassLogin || authState.alreadyLoggedIn) {
      if (authState.bypassLogin) {
        showApp("Legacy");
      }
      await refreshAll();
      return;
    }

    if (authState.requireLogin) {
      sayLogin("", "");
      return;
    }

    await refreshAll();
  } catch (error) {
    if (!authV2Enabled) {
      showApp("Legacy");
      say(error.message || "خطا در راه‌اندازی پنل", "error");
      return;
    }
    clearAuthState();
    showLogin();
    sayLogin(error.message || "خطا در راه‌اندازی پنل", "error");
  }
})();
