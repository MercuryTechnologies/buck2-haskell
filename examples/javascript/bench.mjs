// Times the bouncing-balls page in a headless Chromium, in real time:
//
//   node bench.mjs CHROMIUM URL
//
// URL is the page with `?bench=N`, served over HTTP (`serve.mjs`). The
// script loads it with the cache off, waits for the page's title to say
// "bench done", and prints one line of JSON: when the first frame came and
// when the page loaded, and the milliseconds a frame spent stepping and
// drawing. Chromium is driven through its DevTools protocol, so the page
// runs on the real clock rather than `--virtual-time-budget`'s.
import { spawn } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [chromium, url] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), "bench-"));
const browser = spawn(
  chromium,
  [
    "--headless",
    "--no-sandbox",
    "--disable-gpu",
    "--remote-debugging-port=0",
    `--user-data-dir=${profile}`,
    "--disable-background-timer-throttling",
    "--disable-renderer-backgrounding",
    "about:blank",
  ],
  { env: { ...process.env, HOME: profile } },
);

// Chromium prints the DevTools address on stderr.
const devtools = await new Promise((resolve, reject) => {
  let err = "";
  browser.stderr.on("data", (d) => {
    err += d;
    const m = err.match(/ws:\/\/\S+/);
    if (m) resolve(new URL(m[0]));
  });
  setTimeout(() => reject(new Error("Chromium printed no DevTools address")), 20000);
});
const targets = await (await fetch(`http://${devtools.host}/json`)).json();
const ws = new WebSocket(targets.find((t) => t.type === "page").webSocketDebuggerUrl);
await new Promise((resolve) => (ws.onopen = resolve));

let next = 0;
const pending = new Map();
ws.onmessage = (e) => {
  const m = JSON.parse(e.data);
  pending.get(m.id)?.(m);
  pending.delete(m.id);
};
const send = (method, params = {}) =>
  new Promise((resolve) => {
    const id = ++next;
    pending.set(id, resolve);
    ws.send(JSON.stringify({ id, method, params }));
  });
const evaluate = async (expression) =>
  (await send("Runtime.evaluate", { expression, returnByValue: true })).result?.result?.value;

await send("Network.enable");
await send("Network.setCacheDisabled", { cacheDisabled: true });
await send("Page.navigate", { url });

const read = `({
  first: +document.getElementById("bench-first").textContent,
  load: performance.getEntriesByType("navigation")[0].loadEventEnd,
  step: +document.getElementById("bench-step").textContent,
  draw: +document.getElementById("bench-draw").textContent,
})`;
let result = null;
for (const start = Date.now(); Date.now() - start < 120000; ) {
  await new Promise((resolve) => setTimeout(resolve, 200));
  if ((await evaluate("document.title")) === "bench done") {
    result = await evaluate(read);
    break;
  }
}
console.log(JSON.stringify(result));
ws.close();
browser.kill("SIGKILL");
process.exit(result ? 0 : 1);
