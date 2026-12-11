#!/usr/bin/env node
// Screenshot of a lab web page (Grafana) in a separate, signed-out browser profile,
// over the Chrome DevTools Protocol on 127.0.0.1:9222. Opens its own tab, never
// touches other tabs, closes the tab afterwards.
// usage: node tools/cdp_shot.mjs <url> <out.png> [width=1920] [height=1080] [wait_s=8]
import { writeFileSync } from "node:fs";
const [url, out, w = "1920", h = "1080", wait = "8"] = process.argv.slice(2);
if (!url || !out) { console.error("usage: cdp_shot.mjs <url> <out.png> [w] [h] [wait_s]"); process.exit(2); }
if (!/^http:\/\/(127\.0\.0\.1|localhost):\d+\//.test(url)) { console.error("refusing: lab pages on 127.0.0.1 only"); process.exit(2); }
const CDP = "http://127.0.0.1:9222";
const tab = await (await fetch(`${CDP}/json/new?about:blank`, { method: "PUT" })).json();
const ws = new WebSocket(tab.webSocketDebuggerUrl);
await new Promise((r, e) => { ws.onopen = r; ws.onerror = e; });
let id = 0; const pending = new Map();
ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id && pending.has(d.id)) { pending.get(d.id)(d); pending.delete(d.id); } };
const send = (method, params = {}) => new Promise((r) => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
try {
  await send("Emulation.setDeviceMetricsOverride", { width: +w, height: +h, deviceScaleFactor: 1, mobile: false });
  await send("Page.enable");
  await send("Page.navigate", { url });
  await new Promise((r) => setTimeout(r, +wait * 1000));
  const shot = await send("Page.captureScreenshot", { format: "png", clip: { x: 0, y: 0, width: +w, height: +h, scale: 1 } });
  if (!shot.result) throw new Error(JSON.stringify(shot.error));
  writeFileSync(out, Buffer.from(shot.result.data, "base64"));
  console.log(`wrote ${out} (${w}x${h})`);
} finally {
  ws.close(); await fetch(`${CDP}/json/close/${tab.id}`).catch(() => {});
}
