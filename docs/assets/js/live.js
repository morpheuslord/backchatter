// The live view under the flasher: what the board sends, and a line to send commands. Everything stays in this page.
import { COMMAND, EVENT, LOG, PACKET, REPLY, SPEED, fields, oneLine, readable } from "./board.js";

const NO_LAB = ["hello", "ping", "status", "lab.open", "lab.close", "job.stop", "radio.update", "display.chip"];
const KEEP = 20000, KEEP_BYTES = 8e6, SHOWN = 800; // messages and bytes kept for the file, and messages on the page

const el = (tag, text, cls) => { const e = document.createElement(tag); if (text) e.textContent = text; if (cls) e.className = cls; return e; };
const button = (text, onclick) => { const b = el("button", text, "md-button"); b.type = "button"; b.onclick = onclick; return b; };
const clock = (d = new Date()) => `${d.toTimeString().slice(0, 8)}.${String(d.getMilliseconds()).padStart(3, "0")}`;

/** "wifi.send kind=probe channel=6" or a JSON object, as [op, parameters]. */
export function parse(line) {
  if (line.startsWith("{")) {
    const { id, op, ...params } = JSON.parse(line);
    if (typeof op !== "string") throw new Error('A command needs an "op".');
    return [op, params];
  }
  const [op] = line.split(/\s/, 1), rest = line.slice(op.length).trim();
  const params = (rest ? rest.split(/\s(?=\w+=)/) : []).map((part) => {
    const at = part.indexOf("="), text = part.slice(at + 1).trim();
    if (at < 1) throw new Error(`"${part}" isn't name=value.`);
    try { return [part.slice(0, at), JSON.parse(text)]; } catch { return [part.slice(0, at), text]; }
  });
  return [op, Object.fromEntries(params)];
}

/** How one byte looks, and how many fit side by side in `columns` characters, with their text beside them. */
const hex = (b) => b.toString(16).padStart(2, "0"), binary = (b) => b.toString(2).padStart(8, "0");
function dump(bytes, form, columns, parts) {
  const cell = form === "hex" ? hex : binary, wide = form === "hex" ? 3 : 9, per = [16, 8, 4, 2].find((n) => n * (wide + 1) + 3 <= columns) ?? 2, out = [];
  for (const [at, n, meaning] of parts) {
    for (let i = at; i < at + n; i += per) {
      const row = bytes.slice(i, Math.min(i + per, at + n));
      const side = meaning ? (i === at ? meaning : "") : Array.from(row, (b) => (b > 31 && b < 127 ? String.fromCharCode(b) : ".")).join("");
      out.push(`  ${Array.from(row, cell).join(" ").padEnd(per * wide)} ${side}`.trimEnd());
    }
  }
  return out.join("\n");
}

export class Live {
  /** `run` starts one of the page's own steps, `connect`, `disconnect`, `restart` and `speed` act on the port. */
  constructor(acts) {
    this.acts = acts; this.link = null; this.items = []; this.size = 0; this.fresh = []; this.past = []; this.at = 0; this.other = {}; this.state = {};
    this.root = el("section", "", "fl-live"); this.root.hidden = true; this.root.setAttribute("aria-label", "Live view");
    this.title = el("p", "Live view", "fl-title");
    this.out = el("pre"); this.out.tabIndex = 0; this.out.setAttribute("role", "log"); this.out.setAttribute("aria-live", "off"); this.out.setAttribute("aria-label", "What the board sends");
    this.input = el("input"); this.input.type = "text"; this.input.placeholder = "hello"; this.input.autocomplete = this.input.autocapitalize = "off"; this.input.spellcheck = false;
    this.input.setAttribute("aria-label", "Command"); this.input.setAttribute("list", "fl-ops");
    this.ops = el("datalist"); this.ops.id = "fl-ops"; this.offer([]);
    this.send = el("button", "Send", "md-button"); this.send.type = "submit";
    const form = el("form"); form.append(this.input, this.ops, this.send);
    form.onsubmit = (e) => { e.preventDefault(); this.enter(); };
    this.input.onkeydown = (e) => this.recall(e);
    this.form = el("select"); this.form.setAttribute("aria-label", "Show as");
    for (const [n, t] of [["text", "Decoded"], ["hex", "Decoded, with hex"], ["binary", "Decoded, with binary"]]) { const o = el("option", t); o.value = n; this.form.append(o); }
    this.all = el("input"); this.all.type = "checkbox"; this.form.onchange = this.all.onchange = () => this.redraw();
    const every = el("label"); every.append(this.all, " Every message");
    this.speed = el("select"); this.speed.setAttribute("aria-label", "Speed");
    for (const [n, t] of [[SPEED, "921600 baud, the firmware"], [115200, "115200 baud, start-up text"]]) { const o = el("option", t); o.value = n; this.speed.append(o); }
    this.speed.onchange = () => acts.speed(Number(this.speed.value));
    const choices = el("p", "", "fl-choices"); choices.append(this.form, this.speed, every);
    this.reset = button("Restart the board", acts.restart); this.off = button("Disconnect", acts.disconnect);
    this.copied = button("Copy", () => this.copy());
    const tools = el("p", "", "fl-actions"); tools.append(this.reset, this.off, this.copied, button("Save", () => this.save()), button("Clear", () => { this.items = []; this.fresh = []; this.size = 0; this.out.replaceChildren(); }));
    this.root.append(this.title, this.out, form, choices, tools);
    this.attach(null);
  }

  offer(ops) { this.ops.replaceChildren(...[...new Set([...NO_LAB.filter((o) => o !== "ping"), ...ops])].map((o) => { const e = el("option"); e.value = o; return e; })); }

  /** Follows an open link, or none. */
  attach(link) {
    clearInterval(this.timer);
    this.link = link; this.state = {};
    this.hold(this.held);
    this.title.textContent = link ? "Live view, connected" : "Live view, not connected";
    if (link) { this.root.hidden = false; this.timer = setInterval(() => this.tick(), 1000); this.beat = 0; } else this.count();
  }

  /** While the page works with the board, the log goes on and the controls wait. */
  hold(held) {
    this.held = held;
    for (const e of [this.input, this.send, this.reset, this.off, this.speed]) e.disabled = held || !this.link;
  }

  /** Adds one message. `extra` ones, such as a status without news, show only with "Every message". */
  line(text, cls = "", { bytes = null, parts = null, extra = false } = {}) {
    this.root.hidden = false;
    const item = { at: clock(), text: String(text).replace(/\n+$/, ""), cls, bytes: bytes && Uint8Array.from(bytes), parts, extra };
    this.items.push(item); this.size += item.bytes?.length ?? 0;
    while (this.items.length > KEEP || this.size > KEEP_BYTES) this.size -= this.items.shift().bytes?.length ?? 0;
    if (extra && !this.all.checked) return;
    this.fresh.push(item);
    if (this.fresh.length > SHOWN) this.fresh.shift();
    this.drawing ??= setTimeout(() => this.draw(), 50);
  }

  render(item) {
    const head = item.text.split("\n").map((t) => `${item.at} ${t}`).join("\n");
    if (this.form.value === "text" || !item.bytes?.length) return head;
    const columns = Math.floor((this.out.clientWidth || 600) / 7.2);
    return `${head}\n${dump(item.bytes, this.form.value, columns, item.parts ?? [[0, item.bytes.length, ""]])}`;
  }

  draw() {
    this.drawing = null;
    const stay = this.out.scrollTop + this.out.clientHeight > this.out.scrollHeight - 30;
    this.out.append(...this.fresh.map((i) => el("span", `${this.render(i)}\n`, i.cls)));
    this.fresh = [];
    while (this.out.childElementCount > SHOWN) this.out.firstChild.remove();
    if (stay) this.out.scrollTop = this.out.scrollHeight;
  }

  visible() { return this.items.filter((i) => this.all.checked || !i.extra); }
  redraw() { this.out.replaceChildren(); this.fresh = this.visible().slice(-SHOWN); this.draw(); this.out.scrollTop = this.out.scrollHeight; }

  /** Everything a link hears ends up here. */
  hear = (kind, value) => {
    if (kind === "raw") { const text = readable(value); if (text.trim()) this.line(text, "is-raw", { bytes: value }); return; }
    if (kind === "gap") return this.line(`${value} ${value === 1 ? "message" : "messages"} from the board got lost`, "is-wait");
    if (kind === "lost") { this.line("The connection broke off.", "is-stop"); return this.acts.lost(); }
    const { type, body, bytes } = value, of = { bytes, parts: fields(bytes), extra: !!value.quiet };
    let cls = type === COMMAND ? "is-sent" : "";
    if (type === LOG) {
      const text = body.replace(/\x1b\[[\d;]*m/g, "");
      return this.line(text, text.startsWith("E ") ? "is-stop" : text.startsWith("W ") ? "is-wait" : "", of);
    }
    if (type === REPLY) { this.learn(body); if (!body.ok) cls = "is-stop"; }
    else if (type === EVENT) {
      if (body.phase === "failed" || body.result === "failed") cls = "is-stop";
      of.extra = !this.news(body);
    } else if (type !== COMMAND) {
      const name = type === PACKET ? "frames" : "samples";
      this.other[name] = (this.other[name] ?? 0) + 1;
      of.extra = true;
    }
    this.line(oneLine(value), cls, of);
  };

  learn(hello) { if (hello.ops) { this.offer(hello.ops); this.state.jobs = hello.ops; } }

  /** Takes note of an event. False when it only repeats what is known: a status comes every second. */
  news(e) {
    if (e.ev === "hello") { this.learn(e); this.state.lab = false; }
    if (e.ev === "progress") return false;
    if (e.ev !== "status") return true;
    this.state.lab = !!e.lab?.open;
    const now = JSON.stringify([e.lab?.open, e.radio, e.parts, e.job && [e.job.id, e.job.phase], e.link]), same = now === this.state.news;
    this.state.news = now;
    return !same;
  }

  count() {
    if (!this.all.checked) for (const [name, n] of Object.entries(this.other)) this.line(`${n} ${name === "frames" ? "radio frames" : "blocks of radio samples"} received. Turn on "Every message" to see them.`, "is-raw");
    this.other = {};
  }

  tick() {
    this.count();
    if (this.state.lab && ++this.beat % 4 === 0) this.link?.command("ping", { quiet: true }).catch(() => {}); // the board locks itself after 10 silent seconds
  }

  async enter() {
    const text = this.input.value.trim();
    if (!text || !this.link) return;
    if (this.past.at(-1) !== text) this.past.push(text);
    this.at = this.past.length; this.input.value = "";
    const link = this.link;
    try {
      const [op, params] = parse(text);
      if (op === "radio.update") return this.acts.radio();
      if (op === "link.baud") return this.line("Choose the speed in the list below. This page stays at the two speeds there.", "is-wait");
      if (this.state.jobs?.includes(op) && !this.state.lab && op !== "usb.type") {
        const open = await link.command("lab.open", { seconds: 900 });
        if (open?.ok) this.state.lab = true;
      }
      if (!NO_LAB.includes(op) && !this.state.jobs) this.line("The board hasn't answered hello yet, so this may go nowhere.", "is-wait");
      if (!(await link.command(op, { ...params, wait: 3000 })) && this.link === link) this.line(`No answer to ${op}.`, "is-wait");
    } catch (e) { this.line(e.message, "is-stop"); }
  }

  recall(e) {
    if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return;
    const to = this.at + (e.key === "ArrowUp" ? -1 : 1);
    if (to < 0 || to > this.past.length) return;
    e.preventDefault(); this.at = to; this.input.value = this.past[to] ?? "";
  }

  /** What the view shows, as far back as the page remembers. */
  text() { return `${this.visible().map((i) => this.render(i)).join("\n")}\n`; }

  async copy() {
    try { await navigator.clipboard.writeText(this.text()); this.copied.textContent = "Copied"; } catch { this.copied.textContent = "Couldn't copy"; }
    setTimeout(() => { this.copied.textContent = "Copy"; }, 1500);
  }

  save() {
    const a = el("a"); a.href = URL.createObjectURL(new Blob([this.text()], { type: "text/plain" }));
    a.download = `backchatter-board-${new Date().toISOString().slice(0, 19).replace(/[:T]/g, "-")}.txt`;
    a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 10000);
  }
}
