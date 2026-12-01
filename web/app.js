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
    if (canvas.width !== width || canvas.height !== height) {
      canvas.width = width;
      canvas.height = height;
    }
    ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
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
    ws.onopen = () => { control.textContent = "Control on"; };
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
      control.textContent = "Reconnecting";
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
    const url = cfg.wsScheme + "://" + window.location.hostname + ":" +
      cfg.wsPort + "/?mode=mjpeg";
    ws = new WebSocket(url);
    ws.binaryType = "arraybuffer";
    const img = new Image();
    let busy = false;
    ws.onopen = () => { control.textContent = "Control on"; };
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
      const objectUrl = URL.createObjectURL(new Blob([event.data], { type: "image/jpeg" }));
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
    ws.onclose = () => {
      control.textContent = "Reconnecting";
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
      control.textContent = "View only";
      return;
    }
    clearTimeout(wsTimer);
    const url = cfg.wsScheme + "://" + window.location.hostname + ":" + cfg.wsPort + "/";
    ws = new WebSocket(url);
    ws.onopen = () => { control.textContent = "Control on"; };
    ws.onclose = () => {
      control.textContent = "Control reconnecting";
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

  function contentRect() {
    const rect = stage.getBoundingClientRect();
    const vw = canvas.hidden ? (video.videoWidth || cfg.width) : (canvas.width || cfg.width);
    const vh = canvas.hidden ? (video.videoHeight || cfg.height) : (canvas.height || cfg.height);
    const scale = Math.min(rect.width / Math.max(1, vw), rect.height / Math.max(1, vh));
    const width = vw * scale;
    const height = vh * scale;
    return {
      left: rect.left + (rect.width - width) / 2,
      top: rect.top + (rect.height - height) / 2,
      width,
      height
    };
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

  function release(ev) {
    if (cfg.viewOnly) return;
    const button = buttons[ev.button] || 1;
    if (pressed.has(button)) {
      pressed.delete(button);
      send({ t: "b", button, down: false });
    }
  }

  for (const surface of surfaces) {
    surface.addEventListener("pointerdown", (ev) => {
      if (cfg.viewOnly) return;
      ev.preventDefault();
      try { surface.setPointerCapture(ev.pointerId); } catch (_) { /* touch */ }
      const [x, y] = norm(ev);
      send({ t: "m", x, y });
      const button = buttons[ev.button] || 1;
      pressed.add(button);
      send({ t: "b", button, down: true });
    });

    surface.addEventListener("pointermove", (ev) => {
      if (cfg.viewOnly) return;
      const [x, y] = norm(ev);
      send({ t: "m", x, y });
    });

    surface.addEventListener("pointerup", release);
    surface.addEventListener("pointercancel", release);
    surface.addEventListener("contextmenu", (ev) => ev.preventDefault());
    surface.addEventListener("wheel", (ev) => {
      if (cfg.viewOnly) return;
      ev.preventDefault();
      send({ t: "w", dx: ev.deltaX, dy: ev.deltaY });
    }, { passive: false });
  }

  const keys = new Set();

  window.addEventListener("keydown", (ev) => {
    if (cfg.viewOnly) return;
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
    if (keys.delete(ev.key)) send({ t: "ku", key: ev.key });
  });

  window.addEventListener("blur", () => {
    for (const key of keys) send({ t: "ku", key });
    keys.clear();
    for (const button of pressed) send({ t: "b", button, down: false });
    pressed.clear();
  });

  full.addEventListener("click", async () => {
    full.blur();
    try {
      if (document.fullscreenElement) await document.exitFullscreen();
      else await stage.requestFullscreen();
    } catch (_) { /* denied */ }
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

  if (cfg.transport === "webcodecs") {
    connectWebCodecs();
  } else {
    connectVideo();
    connectInput();
  }
})();
