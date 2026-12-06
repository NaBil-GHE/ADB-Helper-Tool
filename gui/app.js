/* ADB Helper Workbench — Client Controller */

const state = {
  devices: [],
  selectedSerial: "",
  recent: [],
  qrTimer: null,
  logcatTimer: null,
};

const $ = (id) => document.getElementById(id);

function showBanner(text, kind = "ok") {
  const el = $("banner");
  el.textContent = text;
  el.className = `banner ${kind === "err" ? "is-err" : "is-ok"}`;
  el.hidden = false;
}

async function apiGet(url) {
  const res = await fetch(url);
  return res.json();
}

async function apiPost(url, payload = {}) {
  const res = await fetch(url, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
  return res.json();
}

/* ---------------------------------------------------------------
   Tabs
   --------------------------------------------------------------- */
document.querySelectorAll(".mode-tab").forEach((btn) => {
  btn.addEventListener("click", () => {
    const target = btn.dataset.tab;
    document.querySelectorAll(".mode-tab").forEach((b) => {
      const active = b === btn;
      b.classList.toggle("is-active", active);
      b.setAttribute("aria-selected", String(active));
    });
    document.querySelectorAll(".panel-view").forEach((panel) => {
      const active = panel.id === `tab-${target}`;
      panel.classList.toggle("is-active", active);
      panel.hidden = !active;
    });
  });
});

/* ---------------------------------------------------------------
   Device Bay & Status Polling
   --------------------------------------------------------------- */
function renderDevices() {
  const host = $("device-list");
  host.innerHTML = "";

  if (!state.devices.length) {
    state.selectedSerial = "";
    host.innerHTML = '<div class="empty-well">No devices detected. Pair via QR, connect by IP, or plug in a USB cable.</div>';
    $("mirror-target").textContent = "No device selected";
    return;
  }

  const readyDevices = state.devices.filter((d) => d.state === "device");
  if (!readyDevices.some((d) => d.serial === state.selectedSerial)) {
    state.selectedSerial = readyDevices[0] ? readyDevices[0].serial : "";
  }

  state.devices.forEach((dev) => {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = `device-item${dev.serial === state.selectedSerial ? " is-selected" : ""}`;
    btn.setAttribute("role", "option");
    btn.setAttribute("aria-selected", String(dev.serial === state.selectedSerial));

    const ledClass = dev.state === "device" ? "is-ready" : dev.state === "unauthorized" ? "is-warn" : "is-err";
    const label = dev.model || (dev.transport === "wifi" ? "Wireless device" : "USB device");
    const statusSuffix = dev.state === "device" ? dev.transport.toUpperCase() : dev.state;

    btn.innerHTML = `
      <span class="device-meta">
        <span class="device-name">${escapeHtml(label)}</span>
        <span class="device-serial">${escapeHtml(dev.serial)} (${escapeHtml(statusSuffix)})</span>
      </span>
      <span class="led ${ledClass}" title="${escapeHtml(dev.state)}"></span>
    `;

    btn.addEventListener("click", () => {
      if (dev.state !== "device") {
        showBanner(`Device ${dev.serial} is ${dev.state}. Accept the USB Debugging prompt or reconnect it.`, "err");
        return;
      }
      state.selectedSerial = dev.serial;
      renderDevices();
    });

    host.appendChild(btn);
  });

  $("mirror-target").textContent = state.selectedSerial || "No ready device";
}

function renderRecent() {
  const host = $("recent-list");
  const clearBtn = $("btn-clear-recent");
  host.innerHTML = "";

  if (!state.recent.length) {
    clearBtn.hidden = true;
    host.innerHTML = '<p class="muted-note">Saved wireless endpoints appear here after you connect.</p>';
    return;
  }

  clearBtn.hidden = false;
  state.recent.forEach((item) => {
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "recent-item";
    btn.innerHTML = `
      <span class="recent-ep">${escapeHtml(item.endpoint)}</span>
      <span class="recent-time">${escapeHtml(item.lastUsed || "")}</span>
    `;
    btn.addEventListener("click", async () => {
      btn.disabled = true;
      const res = await apiPost("/api/connect", { endpoint: item.endpoint });
      btn.disabled = false;
      showBanner(res.message || res.error, res.ok ? "ok" : "err");
      refreshStatus();
    });
    host.appendChild(btn);
  });
}

async function refreshStatus() {
  try {
    const data = await apiGet("/api/status");
    state.devices = data.devices || [];
    state.recent = data.recent || [];

    const adbEl = $("status-adb");
    adbEl.textContent = data.adb ? "Ready" : "Missing";
    adbEl.className = `led-badge ${data.adb ? "is-ok" : "is-missing"}`;

    const scrcpyEl = $("status-scrcpy");
    scrcpyEl.textContent = data.scrcpy ? "Ready" : "Missing";
    scrcpyEl.className = `led-badge ${data.scrcpy ? "is-ok" : "is-missing"}`;

    renderDevices();
    renderRecent();
  } catch (err) {
    showBanner("Cannot reach local ADB Helper backend.", "err");
  }
}

$("btn-refresh").addEventListener("click", refreshStatus);

$("btn-disconnect-all").addEventListener("click", async () => {
  const res = await apiPost("/api/disconnect");
  showBanner(res.message || "Disconnected.", res.ok ? "ok" : "err");
  refreshStatus();
});

$("btn-clear-recent").addEventListener("click", async () => {
  await apiPost("/api/recent/clear");
  refreshStatus();
});

/* ---------------------------------------------------------------
   Connect & Pair
   --------------------------------------------------------------- */
$("btn-usb-switch").addEventListener("click", async (e) => {
  const btn = e.currentTarget;
  btn.disabled = true;
  btn.textContent = "Switching USB...";
  const res = await apiPost("/api/usb-tcpip");
  btn.disabled = false;
  btn.textContent = "Switch USB to wireless";
  showBanner(res.message || res.error, res.ok ? "ok" : "err");
  refreshStatus();
});

$("form-connect").addEventListener("submit", async (e) => {
  e.preventDefault();
  const ip = $("input-ip").value.trim();
  const port = $("input-port").value.trim() || "5555";
  const res = await apiPost("/api/connect", { ip, port });
  showBanner(res.message || res.error, res.ok ? "ok" : "err");
  if (res.ok) refreshStatus();
});

function updateQrUi(session) {
  const pill = $("qr-state-pill");
  const msg = $("qr-message");
  const payloadEl = $("qr-payload");
  const svgHost = $("qr-svg-host");
  const placeholder = $("qr-placeholder");

  const labels = {
    idle: ["Idle", ""],
    waiting: ["Listening on Wi-Fi", "is-waiting"],
    pairing: ["Pairing...", "is-waiting"],
    connecting: ["Connecting...", "is-waiting"],
    connected: ["Connected", "is-connected"],
    timeout: ["Timed out", "is-error"],
    error: ["Error", "is-error"],
  };
  const [text, cls] = labels[session.status] || ["Idle", ""];
  pill.textContent = text;
  pill.className = `state-pill ${cls}`;
  msg.textContent = session.message || "";

  if (session.payload) {
    payloadEl.textContent = session.payload;
    payloadEl.hidden = false;
  }

  if (session.svg) {
    svgHost.innerHTML = session.svg;
    svgHost.hidden = false;
    placeholder.hidden = true;
  } else if (session.payload) {
    svgHost.hidden = true;
    placeholder.hidden = false;
    placeholder.querySelector("p").textContent = "Install Python 'qrcode' library (pip install qrcode) to render the QR graphic, or copy the payload below.";
  }

  if (session.status === "connected") {
    clearInterval(state.qrTimer);
    state.qrTimer = null;
    showBanner(session.message, "ok");
    refreshStatus();
  } else if (session.status === "timeout" || session.status === "error") {
    clearInterval(state.qrTimer);
    state.qrTimer = null;
  }
}

$("btn-qr-start").addEventListener("click", async () => {
  if (state.qrTimer) clearInterval(state.qrTimer);
  const res = await apiPost("/api/qr/start");
  if (res.ok && res.session) {
    updateQrUi(res.session);
    state.qrTimer = setInterval(async () => {
      const s = await apiGet("/api/qr/status");
      updateQrUi(s);
    }, 1000);
  }
});

/* ---------------------------------------------------------------
   Screen Mirror
   --------------------------------------------------------------- */
document.querySelectorAll('input[name="mirror-preset"]').forEach((radio) => {
  radio.addEventListener("change", () => {
    document.querySelectorAll(".preset-option").forEach((el) => {
      el.classList.toggle("is-selected", el.querySelector("input").checked);
    });
    $("custom-mirror-fields").hidden = radio.value !== "custom";
  });
});

$("btn-launch-mirror").addEventListener("click", async () => {
  const preset = document.querySelector('input[name="mirror-preset"]:checked').value;
  const payload = { serial: state.selectedSerial, preset };
  if (preset === "custom") {
    payload.maxSize = $("mirror-size").value.trim();
    payload.bitrate = $("mirror-bitrate").value.trim();
    payload.maxFps = $("mirror-fps").value.trim();
    payload.recordFile = $("mirror-record").value.trim();
    payload.noAudio = $("mirror-no-audio").checked;
    payload.screenOff = $("mirror-screen-off").checked;
  }
  const res = await apiPost("/api/mirror", payload);
  showBanner(res.message || res.error, res.ok ? "ok" : "err");
});

/* ---------------------------------------------------------------
   Device Tools
   --------------------------------------------------------------- */
$("btn-load-info").addEventListener("click", async () => {
  if (!state.selectedSerial) {
    showBanner("Select a connected device first.", "err");
    return;
  }
  const res = await apiGet(`/api/info?serial=${encodeURIComponent(state.selectedSerial)}`);
  if (!res.ok) {
    showBanner(res.error, "err");
    return;
  }
  const info = res.info;
  $("info-model").textContent = info.model;
  $("info-android").textContent = info.android;
  $("info-battery").textContent = info.battery;
  $("info-res").textContent = info.resolution;
  $("info-ip").textContent = info.wifiIp;
});

$("btn-screenshot").addEventListener("click", async (e) => {
  if (!state.selectedSerial) {
    showBanner("Select a connected device first.", "err");
    return;
  }
  const btn = e.currentTarget;
  btn.disabled = true;
  btn.textContent = "Capturing...";
  const res = await apiPost("/api/screenshot", { serial: state.selectedSerial });
  btn.disabled = false;
  btn.textContent = "Capture screenshot";
  if (!res.ok) {
    showBanner(res.error, "err");
    return;
  }
  $("screenshot-well").innerHTML = `<img src="${res.url}" alt="Captured phone screen" />`;
  const pathEl = $("screenshot-path");
  pathEl.textContent = res.path;
  pathEl.hidden = false;
  showBanner(`Saved ${res.file}`, "ok");
});

$("form-apk").addEventListener("submit", async (e) => {
  e.preventDefault();
  const path = $("input-apk").value.trim();
  const res = await apiPost("/api/install", { serial: state.selectedSerial, path });
  showBanner(res.message || res.error, res.ok ? "ok" : "err");
});

document.querySelectorAll('input[name="transfer-dir"]').forEach((r) => {
  r.addEventListener("change", () => {
    const isPush = r.value === "push";
    $("transfer-src-label").textContent = isPush ? "Local source path" : "Phone source path";
    $("input-transfer-src").placeholder = isPush ? "/path/to/file.pdf" : "/sdcard/Download/file.pdf";
    $("transfer-dst-label").textContent = isPush ? "Phone destination" : "Local destination (optional)";
    $("input-transfer-dst").placeholder = isPush ? "/sdcard/Download/" : "Tool folder";
  });
});

$("form-transfer").addEventListener("submit", async (e) => {
  e.preventDefault();
  const direction = document.querySelector('input[name="transfer-dir"]:checked').value;
  const source = $("input-transfer-src").value.trim();
  const destination = $("input-transfer-dst").value.trim();
  const res = await apiPost("/api/transfer", { serial: state.selectedSerial, direction, source, destination });
  showBanner(res.message || res.error, res.ok ? "ok" : "err");
});

async function loadPackages() {
  if (!state.selectedSerial) {
    showBanner("Select a connected device first.", "err");
    return;
  }
  const q = $("input-pkg-query").value.trim();
  const host = $("pkg-list");
  host.innerHTML = '<p class="muted-note">Loading packages...</p>';
  const res = await apiGet(`/api/packages?serial=${encodeURIComponent(state.selectedSerial)}&q=${encodeURIComponent(q)}`);
  if (!res.ok) {
    host.innerHTML = `<p class="muted-note">${escapeHtml(res.error)}</p>`;
    return;
  }
  if (!res.packages.length) {
    host.innerHTML = '<p class="muted-note">No matching third-party packages found.</p>';
    return;
  }
  host.innerHTML = "";
  res.packages.forEach((pkg) => {
    const row = document.createElement("div");
    row.className = "pkg-row";
    row.innerHTML = `
      <span class="pkg-name">${escapeHtml(pkg)}</span>
      <span class="btn-group">
        <button type="button" class="btn-secondary btn-sm" data-act="clear">Clear data</button>
        <button type="button" class="btn-secondary btn-sm" data-act="stop">Force stop</button>
        <button type="button" class="btn-danger-outline btn-sm" data-act="uninstall">Uninstall</button>
      </span>
    `;
    row.querySelectorAll("button").forEach((b) => {
      b.addEventListener("click", async () => {
        const action = b.dataset.act;
        if (action === "uninstall" && !confirm(`Uninstall ${pkg}?`)) return;
        const r = await apiPost("/api/package-action", { serial: state.selectedSerial, package: pkg, action });
        showBanner(r.message || r.error, r.ok ? "ok" : "err");
        if (action === "uninstall" && r.ok) loadPackages();
      });
    });
    host.appendChild(row);
  });
}

$("form-pkg-search").addEventListener("submit", (e) => {
  e.preventDefault();
  loadPackages();
});

document.querySelectorAll("[data-reboot]").forEach((btn) => {
  btn.addEventListener("click", async () => {
    const mode = btn.dataset.reboot;
    const res = await apiPost("/api/reboot", { serial: state.selectedSerial, mode });
    showBanner(res.message || res.error, res.ok ? "ok" : "err");
  });
});

$("btn-restart-adb").addEventListener("click", async () => {
  const res = await apiPost("/api/restart-adb");
  showBanner(res.message || res.error, res.ok ? "ok" : "err");
  refreshStatus();
});

/* ---------------------------------------------------------------
   Live Logcat
   --------------------------------------------------------------- */
async function pollLogcat() {
  if (!state.selectedSerial) return;
  const flt = $("input-logcat-filter").value.trim();
  const res = await apiGet(`/api/logcat?serial=${encodeURIComponent(state.selectedSerial)}&filter=${encodeURIComponent(flt)}`);
  if (res.ok) {
    const well = $("logcat-well");
    well.textContent = res.lines.length ? res.lines.join("\n") : "No matching log entries.";
    well.scrollTop = well.scrollHeight;
  }
}

$("btn-logcat-toggle").addEventListener("click", () => {
  const btn = $("btn-logcat-toggle");
  if (state.logcatTimer) {
    clearInterval(state.logcatTimer);
    state.logcatTimer = null;
    btn.textContent = "Start stream";
    return;
  }
  if (!state.selectedSerial) {
    showBanner("Select a connected device first.", "err");
    return;
  }
  btn.textContent = "Stop stream";
  pollLogcat();
  state.logcatTimer = setInterval(pollLogcat, 2000);
});

$("btn-logcat-clear").addEventListener("click", () => {
  $("logcat-well").textContent = "";
});

function escapeHtml(str) {
  return String(str)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

/* Boot */
refreshStatus();
setInterval(refreshStatus, 5000);
