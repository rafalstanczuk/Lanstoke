// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
// Layout QA of a running live status page (lib/lsk-view.html), in headless Chromium at 1280x800, light and dark: after
// each update for <seconds>, no list holds two nodes of one key or a node without one, #slots holds its 3 tiles, no
// element leaves its panel, and the page fits the window. Then a screenshot in each scheme. A dev check, not part of
// the suites (it needs Node 20+ and Chromium): run it against a page started with sample work.
//   node --experimental-websocket lib/tests/view-qa.mjs <page-url> <seconds> <out-dir> <name>
// Prints PASS/FAIL lines; exits 1 when one failed. The browser's profile is a temp folder, removed after.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync, existsSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";

const [url, secs, out, name] = process.argv.slice(2);
if (!url || !secs || !out || !name) {
  console.log("usage: node --experimental-websocket view-qa.mjs <page-url> <seconds> <out-dir> <name>");
  process.exit(2);
}
const browser = ["chromium", "google-chrome", "chromium-browser"].find((b) =>
  process.env.PATH.split(":").some((d) => existsSync(join(d, b))));
if (!browser) { console.log("NOT RUN view QA: no Chromium here"); process.exit(0); }
const prof = mkdtempSync(join(tmpdir(), "lsk-view-qa-"));     // many small files: the system temp folder
const chrome = spawn(browser, ["--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
  `--user-data-dir=${prof}`, "--remote-debugging-port=0", "--window-size=1280,800", "--hide-scrollbars", "about:blank"],
  { stdio: "ignore" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let fails = 0;
const pass = (m) => console.log("PASS " + m);
const fail = (m) => { console.log("FAIL " + m); fails++; };

async function main() {
  let port;
  for (let i = 0; i < 100 && !port; i++) {
    try { port = readFileSync(join(prof, "DevToolsActivePort"), "utf8").split("\n")[0]; } catch { await sleep(100); }
  }
  if (!port) throw new Error("the browser gave no debugging port");
  const pages = await (await fetch(`http://127.0.0.1:${port}/json/list`)).json();
  const ws = new WebSocket(pages.find((p) => p.type === "page").webSocketDebuggerUrl);
  await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
  let id = 0;
  const waiting = new Map();
  ws.onmessage = (e) => {
    const m = JSON.parse(e.data);
    if (m.id && waiting.has(m.id)) { waiting.get(m.id)(m); waiting.delete(m.id); }
  };
  const send = (method, params = {}) => new Promise((r) => { const n = ++id; waiting.set(n, r); ws.send(JSON.stringify({ id: n, method, params })); });
  const evaluate = async (expr) => (await send("Runtime.evaluate", { expression: expr, returnByValue: true })).result.result.value;
  await send("Emulation.setDeviceMetricsOverride", { width: 1280, height: 800, deviceScaleFactor: 1, mobile: false });
  await send("Page.enable");
  await send("Page.navigate", { url });

  const check = `(() => {
    const probs = [], name = (n) => n.id ? "#" + n.id : (n.className || n.tagName);
    const boxes = new Set([...document.querySelectorAll("[data-key]")].map((n) => n.parentElement));
    for (const b of boxes) {
      const ks = [...b.children].filter((c) => c.dataset.key != null).map((c) => c.dataset.key);
      if (new Set(ks).size !== ks.length) probs.push("two nodes of one key in " + name(b) + ": " + ks.join(", "));
      const bare = [...b.children].filter((c) => c.dataset.key == null).length;
      if (bare) probs.push(bare + " node(s) without a key in " + name(b));
    }
    const slots = document.getElementById("slots").children.length;
    if (slots !== 3) probs.push("#slots holds " + slots + " tiles, not 3");
    for (const p of document.querySelectorAll(".panel")) {
      const r = p.getBoundingClientRect(), title = p.querySelector("h2").textContent;
      if (p.scrollWidth > p.clientWidth + 1) probs.push("panel " + title + " scrolls sideways: " + p.scrollWidth + " > " + p.clientWidth);
      for (const e of p.querySelectorAll("*")) {
        const q = e.getBoundingClientRect();
        if (q.width && (q.right > r.right + 1 || q.left < r.left - 1 || q.bottom > r.bottom + 1)) {
          probs.push("in panel " + title + ": " + e.tagName.toLowerCase() + "." + e.className + " at " +
            Math.round(q.left) + "-" + Math.round(q.right) + " x " + Math.round(q.bottom) + ", the panel " +
            Math.round(r.left) + "-" + Math.round(r.right) + " x " + Math.round(r.bottom));
          break;
        }
      }
    }
    const de = document.documentElement;
    if (de.scrollWidth > innerWidth) probs.push("the page is wider than the window: " + de.scrollWidth);
    if (de.scrollHeight > innerHeight) probs.push("the page is taller than the window: " + de.scrollHeight + " > " + innerHeight);
    return { probs, head: document.getElementById("headline").textContent, sub: document.getElementById("sub").textContent,
             rows: document.querySelectorAll(".row").length, slots };
  })()`;

  const seen = new Set();
  let last = null, bad = 0;
  const end = Date.now() + Number(secs) * 1000;
  let dark = false;
  while (Date.now() < end) {
    await sleep(2500);
    dark = !dark;                 // each scheme in turn: both are checked through every update
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: dark ? "dark" : "light" }] });
    await sleep(200);
    last = await evaluate(check);
    seen.add(last.sub);
    for (const p of last.probs) { if (bad++ < 10) fail(`${name} (${dark ? "dark" : "light"}, ${last.sub}): ${p}`); }
  }
  if (!last) throw new Error("no check ran");
  if (seen.size >= 3 && !bad) pass(`${name}: ${seen.size} updates over ${secs} s, light and dark: no key twice, no node without a key, #slots 3 tiles, nothing outside its panel, the page within 1280x800 (${last.rows} rows; "${last.head}")`);
  else if (seen.size < 3) fail(`${name}: only ${seen.size} update(s) seen in ${secs} s: ${[...seen].join(" | ")}`);
  for (const scheme of ["light", "dark"]) {
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: scheme }] });
    await sleep(300);
    const shot = await send("Page.captureScreenshot", { format: "png" });
    const f = join(out, `${name}-${scheme}.png`);
    writeFileSync(f, Buffer.from(shot.result.data, "base64"));
    console.log(`shot ${f}`);
  }
  ws.close();
}

main().catch((e) => fail(`${name}: ${e.message}`)).finally(() => {
  chrome.kill("SIGTERM");
  setTimeout(() => { try { chrome.kill("SIGKILL"); } catch {} rmSync(prof, { recursive: true, force: true }); process.exit(fails ? 1 : 0); }, 800);
});
