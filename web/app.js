(() => {
  "use strict";

  const body = document.body;
  const cfg = {
    wsPort: parseInt(body.dataset.wsPort || "8766", 10),
    wsScheme: body.dataset.wsScheme ||
      (window.location.protocol === "https:" ? "wss" : "ws"),
    viewOnly: body.dataset.viewOnly === "true",
    transport: body.dataset.transport || "webcodecs",
    width: parseInt(body.dataset.width || "1280", 10),
    height: parseInt(body.dataset.height || "720", 10)
  };

  const stage = document.getElementById("stage");
  const video = document.getElementById("screen");
  const canvas = document.getElementById("screen-canvas");
  const ctx = canvas.getContext("2d", { alpha: false });
  const overlay = document.getElementById("overlay");
  const statusEl = document.getElementById("status");
  const retry = document.getElementById("retry");
  const hud = document.getElementById("hud");
  const hudFps = document.getElementById("hud-fps");
  const hudRate = document.getElementById("hud-rate");
  const full = document.getElementById("full");
  const control = document.getElementById("control");
  const menu = document.getElementById("menu");
  const panel = document.getElementById("touch-panel");
  const touchClose = document.getElementById("touch-close");
  const touchFull = document.getElementById("touch-full");
  const touchDrag = document.getElementById("touch-drag");
  const softInput = document.getElementById("soft-input");
  const touchStatus = document.getElementById("touch-status");
  const zoomLabel = document.getElementById("zoom-label");
  const zoomOut = document.getElementById("zoom-out");
  const zoomIn = document.getElementById("zoom-in");
  const zoomReset = document.getElementById("zoom-reset");

  const isTouch = navigator.maxTouchPoints > 0 ||
    (window.matchMedia && window.matchMedia("(pointer: coarse)").matches);
  if (isTouch) body.classList.add("touch");
  let pointerMode = isTouch ? "touchpad" : "absolute";

  let viewMode = "fit";
  let zoom = 1;
  try {
    const savedView = localStorage.getItem("lfa.view");
    if (["fit", "stretch", "fill", "native"].includes(savedView)) {
      viewMode = savedView;
    }
    const savedZoom = parseFloat(localStorage.getItem("lfa.zoom") || "1");
    if (Number.isFinite(savedZoom) && savedZoom >= 0.5 && savedZoom <= 2) {
      zoom = savedZoom;
    }
  } catch (_) { /* storage can be blocked */ }

  let pc = null;
  let ws = null;
  let wsTimer = null;
  let retryTimer = null;
  let decoder = null;
  let lastBytes = 0;
  let lastFrames = 0;
  let lastStats = 0;
  let decodedFrames = 0;
  let decodedBytes = 0;

  function setStatus(text, show) {
    statusEl.textContent = text;
    overlay.hidden = !show;
  }

  function setControl(text) {
    control.textContent = text;
    if (touchStatus) touchStatus.textContent = text;
  }

  function reconnect() {
    if (cfg.transport === "webcodecs") connectWebCodecs();
    else connectVideo();
  }

  function scheduleRetry(message) {
    setStatus(message, true);
    retry.hidden = false;
    clearTimeout(retryTimer);
    retryTimer = setTimeout(reconnect, 2000);
  }

  function applyLowLatency() {
    if (!pc) return;
    for (const receiver of pc.getReceivers()) {
      try { receiver.playoutDelayHint = 0; } catch (_) { /* older browser */ }
      try { receiver.jitterBufferTarget = 0; } catch (_) { /* older browser */ }
    }
  }

  async function connectVideo() {
    clearTimeout(retryTimer);
    retry.hidden = true;
    setStatus("Connecting video...", true);
    if (pc) {
      try { pc.close(); } catch (_) { /* already closed */ }
      pc = null;
    }
    pc = new RTCPeerConnection({ iceServers: [] });
    pc.addTransceiver("video", { direction: "recvonly" });
    pc.ontrack = (event) => {
      const stream = event.streams[0] || new MediaStream([event.track]);
      video.srcObject = stream;
      video.hidden = false;
      canvas.hidden = true;
      video.play().catch(() => { /* autoplay is allowed because muted */ });
      video.addEventListener("loadedmetadata", applyViewMode, { once: true });
      applyViewMode();
    };
    pc.onconnectionstatechange = () => {
      const state = pc ? pc.connectionState : "closed";
      if (state === "connected") {
        setStatus("", false);
        hud.hidden = false;
        applyLowLatency();
      } else if (state === "failed" || state === "disconnected") {
        scheduleRetry("Video disconnected. Reconnecting...");
      }
    };
    try {
      const offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      const res = await fetch("/api/webrtc", {
        method: "POST",
        headers: { "Content-Type": "application/sdp" },
        body: offer.sdp
      });
      if (!res.ok) throw new Error("signaling " + res.status);
      const answer = await res.text();
      await pc.setRemoteDescription({ type: "answer", sdp: answer });
      applyLowLatency();
    } catch (err) {
      scheduleRetry("Video failed: " + err.message);
    }
  }

  function paint(width, height, source) {
    const changed = canvas.width !== width || canvas.height !== height;
    if (changed) {
      canvas.width = width;
      canvas.height = height;
    }
    ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
    if (changed) applyViewMode();
    decodedFrames += 1;
    if (!overlay.hidden) {
      setStatus("", false);
      hud.hidden = false;
    }
  }

  function drawFrame(frame) {
    paint(frame.displayWidth || frame.width || cfg.width,
          frame.displayHeight || frame.height || cfg.height,
          frame);
    frame.close();
  }

  function configureDecoder(config) {
    if (typeof VideoDecoder === "undefined") {
      setStatus("This browser has no WebCodecs support. Use Chrome, Edge, or Safari 16.4+.", true);
      return;
    }
    if (decoder) {
      try { decoder.close(); } catch (_) { /* already closed */ }
    }
    decoder = new VideoDecoder({
      output: drawFrame,
      error: (err) => scheduleRetry("Decoder: " + err.message)
    });
    const base = {
      codec: config.codec || "avc1.42E01F",
      optimizeForLatency: true
    };
    try {
      decoder.configure({ ...base, avc: { format: "annexb" } });
    } catch (_) {
      decoder.configure(base);
    }
    canvas.width = 0;
    canvas.height = 0;
    canvas.hidden = false;
    video.hidden = true;
    applyViewMode();
  }

  function handleVideo(data) {
    if (!(data instanceof ArrayBuffer) || data.byteLength < 10 || !decoder) return;
    const view = new DataView(data);
    const key = view.getUint8(0) === 1;
    const timestamp = Number(view.getBigUint64(1));
    const payload = new Uint8Array(data, 9);
    decodedBytes += payload.byteLength;
    try {
      decoder.decode(new EncodedVideoChunk({
        type: key ? "key" : "delta",
        timestamp,
        data: payload
      }));
    } catch (err) {
      scheduleRetry("Decode failed: " + err.message);
    }
  }

  function connectWebCodecs() {
    clearTimeout(retryTimer);
    retry.hidden = true;
    if (ws) {
      try { ws.close(); } catch (_) { /* already closed */ }
      ws = null;
    }
    if (typeof VideoDecoder === "undefined") {
      connectMjpeg();
      return;
    }
    setStatus("Waiting for video...", true);
    const url = cfg.wsScheme + "://" + window.location.hostname + ":" + cfg.wsPort + "/";
    ws = new WebSocket(url);
    ws.binaryType = "arraybuffer";
    ws.onopen = () => { setControl("Control on"); };
    ws.onmessage = (event) => {
      if (typeof event.data === "string") {
        let msg;
        try { msg = JSON.parse(event.data); } catch (_) { return; }
        if (msg.t === "config") configureDecoder(msg);
        else if (msg.t === "error") setStatus(msg.message || "Video error", true);
      } else {
        handleVideo(event.data);
      }
    };
    ws.onclose = () => {
      setControl("Reconnecting");
      setStatus("Connection lost. Reconnecting...", true);
      clearTimeout(wsTimer);
      wsTimer = setTimeout(connectWebCodecs, 2000);
    };
    ws.onerror = () => {
      try { ws.close(); } catch (_) { /* already closed */ }
    };
  }

  function connectMjpeg() {
    clearTimeout(retryTimer);
    retry.hidden = true;
    if (ws) {
      try { ws.close(); } catch (_) { /* already closed */ }
      ws = null;
    }
    setStatus("Using the MJPEG fallback. Waiting for video...", true);
    canvas.width = 0;
    canvas.height = 0;
    canvas.hidden = false;
    video.hidden = true;
    applyViewMode();
    const url = cfg.wsScheme + "://" + window.location.hostname + ":" +
      cfg.wsPort + "/?mode=mjpeg";
    ws = new WebSocket(url);
    ws.binaryType = "arraybuffer";
    let busy = false;
    const showJpeg = (data) => {
      if (typeof createImageBitmap === "function") {
        createImageBitmap(new Blob([data], { type: "image/jpeg" })).then((bitmap) => {
          paint(bitmap.width, bitmap.height, bitmap);
          bitmap.close();
          busy = false;
        }).catch(() => { busy = false; });
        return;
      }
      const objectUrl = URL.createObjectURL(new Blob([data], { type: "image/jpeg" }));
      const img = new Image();
      img.onload = () => {
        URL.revokeObjectURL(objectUrl);
        paint(img.naturalWidth || cfg.width, img.naturalHeight || cfg.height, img);
        busy = false;
      };
      img.onerror = () => {
        URL.revokeObjectURL(objectUrl);
        busy = false;
      };
      img.src = objectUrl;
    };
    ws.onopen = () => { setControl("Control on"); };
    ws.onmessage = (event) => {
      if (typeof event.data === "string") {
        let msg;
        try { msg = JSON.parse(event.data); } catch (_) { return; }
        if (msg.t === "error") setStatus(msg.message || "Video error", true);
        return;
      }
      if (busy) return;
      busy = true;
      decodedBytes += event.data.byteLength;
      showJpeg(event.data);
    };
    ws.onclose = () => {
      setControl("Reconnecting");
      setStatus("Connection lost. Reconnecting...", true);
      clearTimeout(wsTimer);
      wsTimer = setTimeout(connectMjpeg, 2000);
    };
    ws.onerror = () => {
      try { ws.close(); } catch (_) { /* already closed */ }
    };
  }

  function connectInput() {
    if (cfg.viewOnly) {
      setControl("View only");
      return;
    }
    clearTimeout(wsTimer);
    const url = cfg.wsScheme + "://" + window.location.hostname + ":" + cfg.wsPort + "/";
    ws = new WebSocket(url);
    ws.onopen = () => { setControl("Control on"); };
    ws.onclose = () => {
      setControl("Control reconnecting");
      wsTimer = setTimeout(connectInput, 2000);
    };
    ws.onerror = () => {
      try { ws.close(); } catch (_) { /* already closed */ }
    };
  }

  function send(event) {
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    ws.send(JSON.stringify(event));
  }

  function frameSize() {
    if (!canvas.hidden) {
      return [canvas.width || cfg.width, canvas.height || cfg.height];
    }
    return [video.videoWidth || cfg.width, video.videoHeight || cfg.height];
  }

  function applyViewMode() {
    const el = canvas.hidden ? video : canvas;
    const [vw, vh] = frameSize();
    if (!el || !vw || !vh) return;
    const rect = stage.getBoundingClientRect();
    let width;
    let height;
    if (viewMode === "stretch") {
      width = rect.width;
      height = rect.height;
    } else if (viewMode === "fill") {
      const scale = Math.max(rect.width / vw, rect.height / vh);
      width = vw * scale;
      height = vh * scale;
    } else if (viewMode === "native") {
      width = vw;
      height = vh;
    } else {
      const scale = Math.min(rect.width / vw, rect.height / vh);
      width = vw * scale;
      height = vh * scale;
    }
    width *= zoom;
    height *= zoom;
    el.style.width = width + "px";
    el.style.height = height + "px";
    el.style.objectFit = "fill";
    el.style.position = "absolute";
    el.style.left = "50%";
    el.style.top = "50%";
    el.style.transform = "translate(-50%, -50%)";
    if (zoomLabel) zoomLabel.textContent = Math.round(zoom * 100) + "%";
  }

  function contentRect() {
    const el = canvas.hidden ? video : canvas;
    const rect = el.getBoundingClientRect();
    return { left: rect.left, top: rect.top, width: rect.width, height: rect.height };
  }

  function norm(ev) {
    const rect = contentRect();
    const x = (ev.clientX - rect.left) / Math.max(1, rect.width);
    const y = (ev.clientY - rect.top) / Math.max(1, rect.height);
    return [Math.min(1, Math.max(0, x)), Math.min(1, Math.max(0, y))];
  }

  const buttons = { 0: 1, 1: 2, 2: 3 };
  const pressed = new Set();
  const surfaces = [video, canvas];
  const activePointers = new Map();
  let tap = null;
  let dragging = false;

  function release(ev) {
    if (cfg.viewOnly) return;
    const button = buttons[ev.button] || 1;
    if (pressed.has(button)) {
      pressed.delete(button);
      send({ t: "b", button, down: false });
    }
  }

  function touchpadMode(ev) {
    return pointerMode === "touchpad" && ev.pointerType !== "mouse";
  }

  function touchpadDown(surface, ev) {
    try { surface.setPointerCapture(ev.pointerId); } catch (_) { /* touch */ }
    activePointers.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
    if (activePointers.size === 1) {
      tap = { id: ev.pointerId, time: Date.now(), moved: 0 };
    } else {
      tap = null;
    }
  }

  function touchpadMove(ev) {
    const prev = activePointers.get(ev.pointerId);
    if (!prev) return;
    const dx = ev.clientX - prev.x;
    const dy = ev.clientY - prev.y;
    activePointers.set(ev.pointerId, { x: ev.clientX, y: ev.clientY });
    if (tap) tap.moved += Math.abs(dx) + Math.abs(dy);
    if (activePointers.size >= 2) {
      send({ t: "w", dy: dy * 4, dx: 0 });
      return;
    }
    if (!dx && !dy) return;
    const rect = contentRect();
    const scale = 1.7;
    send({
      t: "mr",
      dx: (dx * scale) / Math.max(1, rect.width),
      dy: (dy * scale) / Math.max(1, rect.height)
    });
  }

  function touchpadUp(ev) {
    activePointers.delete(ev.pointerId);
    if (tap && tap.id === ev.pointerId && tap.moved < 8 &&
        Date.now() - tap.time < 350) {
      send({ t: "b", button: 1, down: true });
      send({ t: "b", button: 1, down: false });
    }
    if (activePointers.size === 0) tap = null;
  }

  for (const surface of surfaces) {
    surface.addEventListener("pointerdown", (ev) => {
      if (cfg.viewOnly) return;
      ev.preventDefault();
      if (touchpadMode(ev)) {
        touchpadDown(surface, ev);
        return;
      }
      try { surface.setPointerCapture(ev.pointerId); } catch (_) { /* touch */ }
      const [x, y] = norm(ev);
      send({ t: "m", x, y });
      const button = buttons[ev.button] || 1;
      pressed.add(button);
      send({ t: "b", button, down: true });
    });

    surface.addEventListener("pointermove", (ev) => {
      if (cfg.viewOnly) return;
      if (touchpadMode(ev)) {
        ev.preventDefault();
        touchpadMove(ev);
        return;
      }
      const [x, y] = norm(ev);
      send({ t: "m", x, y });
    });

    surface.addEventListener("pointerup", (ev) => {
      if (touchpadMode(ev)) {
        touchpadUp(ev);
      } else {
        release(ev);
      }
    });
    surface.addEventListener("pointercancel", (ev) => {
      if (touchpadMode(ev)) {
        activePointers.delete(ev.pointerId);
        tap = null;
      } else {
        release(ev);
      }
    });
    surface.addEventListener("contextmenu", (ev) => ev.preventDefault());
    surface.addEventListener("wheel", (ev) => {
      if (cfg.viewOnly) return;
      ev.preventDefault();
      send({ t: "w", dx: ev.deltaX, dy: ev.deltaY });
    }, { passive: false });
  }

  const latched = new Set();

  function setPanel(open) {
    panel.hidden = !open;
    menu.setAttribute("aria-expanded", open ? "true" : "false");
    if (!open && dragging) {
      dragging = false;
      send({ t: "b", button: 1, down: false });
      touchDrag.textContent = "Hold drag";
      touchDrag.classList.remove("active");
    }
  }

  menu.addEventListener("click", () => {
    setPanel(panel.hidden);
    menu.blur();
  });
  touchClose.addEventListener("click", () => {
    setPanel(false);
    touchClose.blur();
  });

  panel.querySelectorAll("[data-mode]").forEach((button) => {
    button.addEventListener("click", () => {
      pointerMode = button.dataset.mode;
      panel.querySelectorAll("[data-mode]").forEach((other) => {
        other.classList.toggle("active", other === button);
      });
      button.blur();
    });
  });

  const viewButtons = panel.querySelectorAll("[data-view]");

  function setView(mode) {
    viewMode = mode;
    viewButtons.forEach((button) => {
      button.classList.toggle("active", button.dataset.view === mode);
    });
    try { localStorage.setItem("lfa.view", mode); } catch (_) { /* blocked */ }
    applyViewMode();
  }

  viewButtons.forEach((button) => {
    button.addEventListener("click", () => {
      setView(button.dataset.view);
      button.blur();
    });
    button.classList.toggle("active", button.dataset.view === viewMode);
  });

  function setZoom(value) {
    zoom = Math.min(2, Math.max(0.5, Math.round(value * 100) / 100));
    try { localStorage.setItem("lfa.zoom", String(zoom)); } catch (_) { /* blocked */ }
    applyViewMode();
  }

  zoomOut.addEventListener("click", () => { setZoom(zoom - 0.25); zoomOut.blur(); });
  zoomIn.addEventListener("click", () => { setZoom(zoom + 0.25); zoomIn.blur(); });
  zoomReset.addEventListener("click", () => { setZoom(1); zoomReset.blur(); });

  panel.querySelectorAll("[data-button]").forEach((button) => {
    button.addEventListener("click", () => {
      const number = Number(button.dataset.button);
      send({ t: "b", button: number, down: true });
      send({ t: "b", button: number, down: false });
      button.blur();
    });
  });

  panel.querySelectorAll("[data-wheel]").forEach((button) => {
    button.addEventListener("click", () => {
      send({ t: "w", dy: Number(button.dataset.wheel), dx: 0 });
      button.blur();
    });
  });

  function sendKeyTap(key) {
    send({ t: "kd", key });
    send({ t: "ku", key });
  }

  let keepKeyboard = false;

  function rememberKeyboard(button) {
    button.addEventListener("pointerdown", () => {
      keepKeyboard = document.activeElement === softInput;
    });
  }

  function restoreKeyboard() {
    if (!keepKeyboard) return;
    keepKeyboard = false;
    try { softInput.focus({ preventScroll: true }); } catch (_) { softInput.focus(); }
  }

  panel.querySelectorAll("[data-key]").forEach((button) => {
    rememberKeyboard(button);
    button.addEventListener("click", () => {
      sendKeyTap(button.dataset.key);
      button.blur();
      restoreKeyboard();
    });
  });

  function updateMods() {
    panel.querySelectorAll("[data-mod]").forEach((button) => {
      button.classList.toggle("on", latched.has(button.dataset.mod));
    });
  }

  panel.querySelectorAll("[data-mod]").forEach((button) => {
    rememberKeyboard(button);
    button.addEventListener("click", () => {
      const mod = button.dataset.mod;
      if (latched.has(mod)) latched.delete(mod);
      else latched.add(mod);
      updateMods();
      button.blur();
      restoreKeyboard();
    });
  });

  touchDrag.addEventListener("click", () => {
    dragging = !dragging;
    send({ t: "b", button: 1, down: dragging });
    touchDrag.textContent = dragging ? "Release drag" : "Hold drag";
    touchDrag.classList.toggle("active", dragging);
    touchDrag.blur();
  });

  function needsShift(ch) {
    return /[A-Z]/.test(ch) || "~!@#$%^&*()_+{}|:\"<>?".includes(ch);
  }

  function sendChar(ch) {
    if (ch === "\n" || ch === "\r") {
      sendKeyTap("Enter");
      return;
    }
    const mods = [];
    if (latched.has("Control")) mods.push("Control");
    if (latched.has("Alt")) mods.push("Alt");
    if (latched.has("Shift") || needsShift(ch)) mods.push("Shift");
    for (const mod of mods) send({ t: "kd", key: mod });
    send({ t: "kd", key: ch });
    send({ t: "ku", key: ch });
    for (const mod of mods.slice().reverse()) send({ t: "ku", key: mod });
    latched.clear();
    updateMods();
  }

  const SENTINEL = "\u200b";
  let composing = false;

  function resetSoftInput() {
    softInput.value = SENTINEL;
  }

  softInput.value = "";
  softInput.addEventListener("focus", () => {
    resetSoftInput();
    setTimeout(() => softInput.scrollIntoView({ block: "center" }), 250);
  });
  softInput.addEventListener("blur", () => { softInput.value = ""; });
  softInput.addEventListener("compositionstart", () => { composing = true; });
  softInput.addEventListener("compositionend", (ev) => {
    composing = false;
    const text = ev.data || softInput.value.split(SENTINEL).join("");
    for (const ch of text) sendChar(ch);
    resetSoftInput();
  });
  softInput.addEventListener("beforeinput", (ev) => {
    if (composing) return;
    if (ev.inputType === "insertText") {
      for (const ch of (ev.data || "")) sendChar(ch);
      ev.preventDefault();
      resetSoftInput();
    } else if (ev.inputType === "deleteContentBackward") {
      sendKeyTap("BackSpace");
      ev.preventDefault();
      resetSoftInput();
    } else if (ev.inputType === "insertLineBreak" ||
               ev.inputType === "insertParagraph") {
      sendKeyTap("Enter");
      ev.preventDefault();
      resetSoftInput();
    }
  });
  softInput.addEventListener("keydown", (ev) => {
    if (ev.key === "Enter") {
      sendKeyTap("Enter");
      ev.preventDefault();
    } else if (ev.key === "Backspace" && softInput.value === SENTINEL) {
      sendKeyTap("BackSpace");
      ev.preventDefault();
    }
  });

  const keys = new Set();

  window.addEventListener("keydown", (ev) => {
    if (cfg.viewOnly) return;
    if (ev.target === softInput) return;
    if (ev.target instanceof Element && ev.target.closest("#touch-panel")) return;
    if (ev.key === "Escape" && document.fullscreenElement) return;
    if (ev.metaKey) return;
    if (ev.ctrlKey && (ev.key === "F11" || ev.key === "F12")) return;
    ev.preventDefault();
    if (keys.has(ev.key)) return;
    keys.add(ev.key);
    send({ t: "kd", key: ev.key });
  });

  window.addEventListener("keyup", (ev) => {
    if (cfg.viewOnly) return;
    if (ev.target === softInput) return;
    if (ev.target instanceof Element && ev.target.closest("#touch-panel")) return;
    if (keys.delete(ev.key)) send({ t: "ku", key: ev.key });
  });

  window.addEventListener("blur", () => {
    for (const key of keys) send({ t: "ku", key });
    keys.clear();
    for (const button of pressed) send({ t: "b", button, down: false });
    pressed.clear();
    if (dragging) {
      dragging = false;
      send({ t: "b", button: 1, down: false });
      touchDrag.textContent = "Hold drag";
      touchDrag.classList.remove("active");
    }
    latched.clear();
    updateMods();
  });

  async function toggleFullscreen() {
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else await stage.requestFullscreen();
    } catch (_) { /* denied */ }
  }

  full.addEventListener("click", () => {
    full.blur();
    toggleFullscreen();
  });
  touchFull.addEventListener("click", () => {
    touchFull.blur();
    toggleFullscreen();
  });

  async function stats() {
    if (cfg.transport === "webcodecs") {
      const now = performance.now();
      if (lastStats) {
        const dt = Math.max(0.001, (now - lastStats) / 1000);
        const frames = decodedFrames - lastFrames;
        const bytes = decodedBytes - lastBytes;
        hudFps.textContent = Math.round(frames / dt) + " fps";
        hudRate.textContent = (bytes * 8 / 1e6 / dt).toFixed(1) + " Mbps";
      }
      lastStats = now;
      lastFrames = decodedFrames;
      lastBytes = decodedBytes;
      return;
    }
    if (!pc || pc.connectionState !== "connected") return;
    try {
      const report = await pc.getStats();
      report.forEach((s) => {
        if (s.type !== "inbound-rtp" || s.kind !== "video") return;
        const now = s.timestamp;
        if (lastStats) {
          const dt = Math.max(0.001, (now - lastStats) / 1000);
          const frames = (s.framesDecoded || 0) - lastFrames;
          const bytes = (s.bytesReceived || 0) - lastBytes;
          hudFps.textContent = Math.round(frames / dt) + " fps";
          hudRate.textContent = (bytes * 8 / 1e6 / dt).toFixed(1) + " Mbps";
        }
        lastStats = now;
        lastFrames = s.framesDecoded || 0;
        lastBytes = s.bytesReceived || 0;
      });
    } catch (_) { /* stats are optional */ }
  }

  setInterval(stats, 1000);
  retry.addEventListener("click", () => {
    retry.blur();
    reconnect();
  });
  document.addEventListener("visibilitychange", () => {
    if (!document.hidden && cfg.transport === "webrtc" && pc &&
        pc.connectionState === "failed") {
      connectVideo();
    }
  });

  applyViewMode();
  window.addEventListener("resize", applyViewMode);
  document.addEventListener("fullscreenchange", applyViewMode);

  if (cfg.transport === "webcodecs") {
    connectWebCodecs();
  } else {
    connectVideo();
    connectInput();
  }
})();
