// The flasher on board/flash.md. Nothing leaves this page: files come from this site or your disk and go to the board.
import { Link, SPEED, fits, readImage, revision } from "./board.js";
import { Live } from "./live.js";

const here = (path) => new URL(path, import.meta.url).href;
const WCH = [{ usbVendorId: 0x1a86 }]; // the serial chip behind the board's USB-C port
const phone = /Android/i.test(navigator.userAgent);
const root = document.getElementById("flasher");

const el = (tag, text, cls) => { const e = document.createElement(tag); if (text) e.textContent = text; if (cls) e.className = cls; return e; };
const button = (text, onclick, main) => { const b = el("button", text, `md-button${main ? " md-button--primary" : ""}`); b.type = "button"; b.onclick = onclick; return b; };
const mb = (n) => `${(n / 1e6).toFixed(1)} MB`;

let files = [], version = "", port = null, loader = null, transport = null, chip = 0, pick = null, busy = false, link = null;

const source = el("div"), status = el("p"), bar = el("progress"), actions = el("p", "", "fl-actions");
status.setAttribute("role", "status");
bar.max = 100; bar.hidden = true; bar.setAttribute("aria-label", "Progress");

function say(text, tone = "") { status.textContent = text; status.className = tone; }
const note = (text) => live.line(text, "is-raw");
function progress(percent) { bar.hidden = percent == null; if (percent != null) bar.value = percent; }
function offer(...buttons) { actions.replaceChildren(...buttons); }

/** Runs one step. Only one at a time, and a failure always ends with the port closed and a way on. */
async function step(work) {
  if (busy) return;
  busy = true; offer(); source.inert = true; live.hold(true);
  let awake = null;
  try { awake = await navigator.wakeLock?.request("screen"); } catch { /* the screen may turn off */ }
  try { await work(); } catch (e) {
    await release();
    if (link?.lost) await hangUp();
    progress(null);
    note(String(e?.stack || e));
    if (e?.name === "NotFoundError") say("No board chosen.");
    else say(explain(e), "is-stop");
    start();
  } finally {
    busy = false; source.inert = false; live.hold(false);
    awake?.release().catch(() => {});
  }
}

function explain(e) {
  const text = String(e?.message || e);
  if (/Failed to connect with the device/i.test(text)) return "The board doesn't answer. Hold its BOOT button, press and release RESET, let go of BOOT, and connect again.";
  if (/open serial port|claim|Access denied|setting up device/i.test(text)) return "The port is in use or blocked. Close other programs that use the board, and connect again.";
  if (/device has been lost|disconnected|data stream stopped|timeout|no serial data/i.test(text)) return "The connection to the board broke off. Unplug the board, plug it in, and connect again. If writing had started, write it again.";
  if (/MD5/i.test(text)) return "What is on the board doesn't match the file. Write it again.";
  return text;
}

async function release() {
  const t = transport; transport = loader = null;
  if (t) try { await t.disconnect(); } catch { /* unplugged */ }
}

/** Chrome on Android reaches the board over WebUSB, which needs no newer Android. Computers use Web Serial. */
async function choosePort() {
  if (phone && navigator.usb) {
    const { serial } = await import(here("../vendor/web-serial-polyfill.js"));
    return serial.requestPort({ filters: WCH });
  }
  return navigator.serial.requestPort({ filters: WCH });
}

const connect = () => step(async () => {
  const chosen = await choosePort();
  await hangUp();
  port = chosen;
  say("Connecting…");
  const { ESPLoader, Transport } = await import(here("../vendor/esptool.js"));
  transport = new Transport(port);
  loader = new ESPLoader({ transport, baudrate: SPEED, terminal: { clean() {}, write() {}, writeLine: note } });
  await loader.detectChip();
  if (loader.chip.CHIP_NAME !== "ESP32-P4") throw new Error(`This is an ${loader.chip.CHIP_NAME}. The firmware is for the ESP32-P4 only, so nothing was written.`);
  if (loader.secureDownloadMode) throw new Error("This chip is locked by its secure download mode, so nothing was written.");
  chip = await loader.chip.getChipRevision(loader);
  note(`Chip revision ${revision(chip)}`);
  pick = files.find((f) => fits(f, chip));
  if (!pick) {
    const why = files.length ? `The chip is ${revision(chip)}, and no file here is for it. Nothing was written.` : `The chip is ${revision(chip)}. Choose a file for it first.`;
    await restart();
    say(why, "is-stop");
    return start();
  }
  say(`Found an ESP32-P4, ${revision(chip)}. The file for it is ${pick.name}.`, "is-ok");
  offer(button("Write the firmware", write, true), button("Cancel", () => step(async () => { await restart(); say("Nothing was written."); start(); })));
});

/** Starts the firmware on the board again, and frees the port. */
async function restart() {
  try { await loader.after("hard_reset", false); } catch (e) { note(String(e)); }
  await release();
}

async function load(file) {
  if (file.bytes) return file.bytes;
  const answer = await fetch(file.url);
  if (!answer.ok) throw new Error(`Couldn't download ${file.name}.`);
  const bytes = new Uint8Array(await answer.arrayBuffer());
  const sum = [...new Uint8Array(await crypto.subtle.digest("SHA-256", bytes))].map((b) => b.toString(16).padStart(2, "0")).join("");
  if (sum !== file.sha256) throw new Error(`${file.name} arrived damaged. Nothing was written.`);
  return bytes;
}

const write = () => step(async () => {
  say("Getting the file…");
  const data = await load(pick);
  if (!fits(readImage(data), chip)) throw new Error("This file isn't for the chip on your board. Nothing was written.");
  say("Preparing the board…");
  await loader.chip.postConnect(loader);
  await loader.runStub();
  await loader.changeBaud();
  const size = await loader.detectFlashSize();
  if (size && loader.flashSizeBytes(size) < data.length) throw new Error("The board's memory is too small for this file. Nothing was written.");
  say("Writing. Keep the cable in and this page open.");
  window.addEventListener("beforeunload", hold);
  try {
    await loader.writeFlash({
      fileArray: [{ data, address: 0 }], flashMode: "keep", flashFreq: "keep", flashSize: "keep", eraseAll: false, compress: true,
      reportProgress: (_, done, total) => progress((100 * done) / total),
    });
  } finally { window.removeEventListener("beforeunload", hold); }
  progress(null);
  say("Written and checked. Starting the board…");
  await restart();
  await open();
  await ask(true);
});
const hold = (e) => e.preventDefault();

/** Opens the chosen port for the running firmware, and the live view with it. */
async function open(baudRate = SPEED) {
  await hangUp();
  await port.open({ baudRate, bufferSize: 65536 });
  await port.setSignals({ dataTerminalReady: false, requestToSend: false });
  link = new Link(port, live.hear);
  live.speed.value = baudRate;
  live.attach(link);
}

async function hangUp() {
  const old = link; link = null;
  if (!old) return;
  live.attach(null);
  await old.close(); // without the page, the board locks itself after 10 seconds
}

/** Asks the running firmware how the board's second chip, the radio, is doing. The port stays open for the live view. */
async function ask(fresh) {
  const hello = await link.hello(() => say(`${fresh ? "Written and checked" : "The board runs"}. The radio chip is starting, which can take 30 seconds…`));
  if (link.lost) throw link.lost;
  const first = fresh ? "The firmware is written and checked" : "The board runs";
  const again = () => offer(button("Check the board", check, true), button("Start over", over));
  if (!hello) {
    say(`${fresh ? `${first}, but the` : "The"} board doesn't answer yet. Unplug it, plug it in, and check it again. Anything it sends shows in the live view.`, "is-wait");
    return again();
  }
  const runs = `${first}${fresh ? "" : ` firmware ${hello.fw}`}`;
  if (hello.radio?.state === "ready") { say(`Firmware ${hello.fw} runs, and the radio chip is ready. You can unplug the board.`, "is-ok"); return offer(button("Start over", over)); }
  if (hello.radio?.state === "outdated") {
    say(`${runs}. The radio chip still needs its own update.`, "is-wait");
    return offer(button("Update the radio chip", radio, true), button("Later", over));
  }
  if (hello.radio?.state !== "offline") { say(`${runs}. The radio chip is still busy. Check the board again in a minute.`, "is-wait"); return again(); }
  say(`${runs}, but the radio chip doesn't answer. The live view shows what the board reports about it. It may have to be flashed by wire, as described below.`, "is-wait");
  again();
}

const check = () => step(async () => {
  if (!link || link.lost) { port = await choosePort(); await open(); }
  say("Asking the board…");
  await ask(false);
});

const radio = () => step(async () => {
  say("Updating the radio chip. Keep the cable in and this page open.");
  window.addEventListener("beforeunload", hold);
  let now;
  try {
    if (!link || link.lost) await open();
    if (!(await link.hello())) throw new Error("The board doesn't answer. Unplug it, plug it in, and check it again.");
    now = await link.updateRadio(progress);
  } finally { window.removeEventListener("beforeunload", hold); }
  progress(null);
  say(`Done. Firmware ${now.fw} runs, and the radio chip is ready. You can unplug the board.`, "is-ok");
  offer(button("Start over", over));
});

const live = new Live({
  radio,
  lost: () => { if (!busy) step(async () => { await hangUp(); say("The connection to the board broke off. Plug it in and open the live view again.", "is-wait"); start(); }); },
  disconnect: () => step(async () => { await hangUp(); say("Disconnected."); start(); }),
  speed: (baud) => step(async () => { await open(baud); live.line(`Listening at ${baud} baud`, "is-raw"); say(baud === SPEED ? "Connected." : "Listening for start-up text. Restart the board to see it. Commands need the other speed.", baud === SPEED ? "is-ok" : ""); start(); }),
  restart: () => step(async () => {
    live.line("Restarting the board", "is-raw");
    await port.setSignals({ dataTerminalReady: false, requestToSend: true }); // holds the chip's reset line
    await new Promise((done) => setTimeout(done, 100));
    await port.setSignals({ dataTerminalReady: false, requestToSend: false });
    say("Restarted. The live view shows what the board sends."); start();
  }),
});
const over = () => step(async () => { await hangUp(); say(""); start(); });

function start() {
  offer(button("Connect the board", connect, files.length > 0), ...(link ? [] : [button("Open the live view", check)]));
}

const input = el("input"); input.type = "file"; input.accept = ".bin"; input.multiple = true; input.id = "fl-file"; input.hidden = true;
input.onchange = async () => {
  const chosen = [], bad = [];
  for (const f of input.files) {
    try { const bytes = new Uint8Array(await f.arrayBuffer()); chosen.push({ name: f.name, size: f.size, bytes, ...readImage(bytes) }); } catch (e) { bad.push(`${f.name}: ${e.message}`); }
  }
  input.value = "";
  if (chosen.length) { files = chosen; version = ""; }
  show();
  say(bad.join(" "), bad.length ? "is-stop" : "");
  start();
};

function show() {
  const head = version ? `Version ${version}, from the newest release` : files.length ? "Your own files" : "No release has files for the board yet. Choose a .bin file from your disk.";
  const list = el("ul");
  for (const f of files) list.append(el("li", `${f.name}, ${mb(f.size)}, for chips from ${revision(f.min)}${f.max < 9900 ? ` to ${revision(f.max)}` : ""}`));
  source.replaceChildren(el("p", head), list, button(files.length ? "Choose another file" : "Choose a file", () => input.click()), input);
}

async function main() {
  if (!(phone ? navigator.usb || navigator.serial : navigator.serial)) {
    root.replaceChildren(el("p", phone ? "This browser can't reach the board. Open this page in Chrome." : "This browser can't reach the board. Open this page in Chrome, Edge, or Firefox 151 or newer.", "is-wait"));
    return;
  }
  try {
    const list = await (await fetch(here("../firmware/files.json"), { cache: "no-cache" })).json();
    version = list.version;
    files = list.files.map((f) => ({ ...f, url: here(`../firmware/${encodeURIComponent(f.name)}`) }));
  } catch { /* no release with board files yet */ }
  show(); start();
  root.replaceChildren(source, status, bar, actions, live.root);
}
if (root) main();
