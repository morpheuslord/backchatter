// What the flasher knows about the board: image headers, and the message format in firmware/PROTOCOL.md.

const P4 = 18; // chip id in every image for the ESP32-P4
// Where a merged file holds its two images. Both carry the chip revisions they were built for.
const PARTS = [["bootloader", 0x2000], ["firmware", 0x10000]];

/** "v1.3" for 103. */
export const revision = (n) => `v${Math.floor(n / 100)}.${n % 100}`;

/** The chip revisions a merged file is for. Throws when it isn't a complete file for this board. */
export function readImage(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let min = 0, max = 65535;
  for (const [name, at] of PARTS) {
    if (bytes.length < at + 24 || view.getUint8(at) !== 0xe9) throw new Error(`No ${name} in this file. It needs the merged file for the board's main chip.`);
    if (view.getUint16(at + 12, true) !== P4) throw new Error("This file is for another chip.");
    min = Math.max(min, view.getUint16(at + 15, true));
    max = Math.min(max, view.getUint16(at + 17, true));
  }
  if (min > max) throw new Error("The parts of this file are for different chip versions.");
  return { min, max };
}

export const fits = (image, chip) => chip >= image.min && chip <= image.max;

const TABLE = Uint32Array.from({ length: 256 }, (_, n) => {
  for (let i = 0; i < 8; i++) n = n & 1 ? (n >>> 1) ^ 0xedb88320 : n >>> 1;
  return n;
});

function crc32(bytes) {
  let c = 0xffffffff;
  for (const b of bytes) c = TABLE[(c ^ b) & 255] ^ (c >>> 8);
  return ~c >>> 0;
}

function cobs(bytes) {
  const out = [0];
  let code = 0;
  for (const b of bytes) {
    if (out.length - code === 255) { out[code] = 255; code = out.length; out.push(0); }
    if (b) out.push(b);
    else { out[code] = out.length - code; code = out.length; out.push(0); }
  }
  out[code] = out.length - code;
  return out;
}

function uncobs(bytes) {
  const out = [];
  for (let at = 0; at < bytes.length;) {
    const code = bytes[at];
    if (!code || at + code > bytes.length) return null;
    for (let i = 1; i < code; i++) out.push(bytes[at + i]);
    at += code;
    if (code < 255 && at < bytes.length) out.push(0);
  }
  return Uint8Array.from(out);
}

/** One command as a frame, before it is packed for the wire. */
function frameOf(seq, command) {
  const body = new TextEncoder().encode(JSON.stringify(command));
  const frame = new Uint8Array(8 + body.length), view = new DataView(frame.buffer);
  frame[0] = 1; frame[1] = 1;
  view.setUint16(2, seq & 0xffff, true);
  frame.set(body, 4);
  view.setUint32(4 + body.length, crc32(frame.subarray(0, 4 + body.length)), true);
  return frame;
}

/** One frame from the board as {type, seq, body, bytes}: an object for replies and events, text for logs, bytes for the rest. Null for anything else. */
export function decode(bytes) {
  const frame = uncobs(bytes);
  if (!frame || frame.length < 8 || frame[0] !== 1) return null;
  const end = frame.length - 4, view = new DataView(frame.buffer);
  if (view.getUint32(end, true) !== crc32(frame.subarray(0, end))) return null;
  const type = frame[1], data = frame.subarray(4, end);
  try {
    const body = type === REPLY || type === EVENT ? JSON.parse(new TextDecoder().decode(data)) : type === LOG ? new TextDecoder().decode(data) : data;
    return { type, seq: view.getUint16(2, true), body, bytes: frame };
  } catch { return null; }
}
export const COMMAND = 1, REPLY = 2, EVENT = 3, PACKET = 0x10, SAMPLES = 0x11, LOG = 0x7f;

const plain = (b) => (b >= 32 && b < 127) || b === 9 || b === 10 || b === 13 || b === 27;
/** Bytes that are no frame, readable: text stays text, everything else becomes \x1f. */
export const readable = (bytes) => Array.from(bytes, (b) => (b === 13 || b === 27 ? "" : plain(b) ? String.fromCharCode(b) : `\\x${b.toString(16).padStart(2, "0")}`)).join("");

const NAMES = { [COMMAND]: "command", [REPLY]: "reply", [EVENT]: "event", [PACKET]: "radio frame", [SAMPLES]: "radio samples", [LOG]: "log" };
const KINDS = ["management", "control", "data", "extension"];
const MGMT = { 0: "join request", 1: "join answer", 4: "probe", 5: "probe answer", 8: "beacon", 10: "leave", 11: "sign-in", 12: "disconnect", 13: "action" };
const mac = (b) => Array.from(b, (x) => x.toString(16).padStart(2, "0")).join(":");

/** Every part of a frame as [offset, length, meaning]. A part without a meaning is shown as bytes only. */
export function fields(bytes) {
  const v = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength), type = bytes[1], end = bytes.length - 4;
  const out = [[0, 1, `format version ${bytes[0]}`], [1, 1, `type: ${NAMES[type] ?? "unknown"}`], [2, 2, `number ${v.getUint16(2, true)}`]];
  const add = (at, n, text) => { if (at + n <= end) out.push([at, n, text]); };
  let at = 4;
  if (type === PACKET && end >= 20) {
    const wifi = bytes[4] === 1, flags = bytes[7];
    add(4, 1, wifi ? "source: Wi-Fi" : bytes[4] === 2 ? "source: Zigbee or Thread" : "source: unknown");
    add(5, 1, `channel ${bytes[5]}`);
    add(6, 1, `${v.getInt8(6)} dBm`);
    add(7, 1, [flags & 1 && "cut short", flags & 2 && "sent by this board"].filter(Boolean).join(", ") || "no flags");
    add(8, 8, `${(Number(v.getBigUint64(8, true)) / 1e6).toFixed(6)} s since the radio started`);
    add(16, 2, `${v.getUint16(16, true)} bytes on the air`);
    add(18, 2, `${v.getUint16(18, true)} bytes follow`);
    at = 20;
    if (wifi && end >= at + 10) {
      const kind = (bytes[at] >> 2) & 3, sub = bytes[at] >> 4;
      add(at, 2, `${KINDS[kind]} frame${kind === 0 && MGMT[sub] ? `: ${MGMT[sub]}` : `, subtype ${sub}`}`);
      add(at + 2, 2, `duration ${v.getUint16(at + 2, true)}`);
      add(at + 4, 6, `to ${mac(bytes.subarray(at + 4, at + 10))}`);
      at += 10;
      if (kind !== 1 && end >= at + 14) {
        add(at, 6, `from ${mac(bytes.subarray(at, at + 6))}`);
        add(at + 6, 6, `third address ${mac(bytes.subarray(at + 6, at + 12))}`);
        add(at + 12, 2, `sequence ${v.getUint16(at + 12, true) >> 4}`);
        at += 14;
      }
    }
  } else if (type === SAMPLES && end >= 44) {
    add(4, 1, `source ${bytes[4]}`);
    add(5, 1, bytes[5] === 1 ? "spectrum" : "raw samples");
    add(6, 2, [bytes[6] & 1 && "signal too strong", bytes[6] & 2 && "one before this was skipped"].filter(Boolean).join(", ") || "no flags");
    add(8, 4, `snapshot ${v.getUint32(8, true)}`);
    add(12, 8, `${(Number(v.getBigUint64(12, true)) / 1e6).toFixed(6)} s since the radio started`);
    add(20, 8, `${Number(v.getBigUint64(20, true)) / 1e6} MHz`);
    add(28, 4, `${v.getUint32(28, true)} samples a second`);
    add(32, 4, `${v.getUint32(32, true)} values in all`);
    add(36, 4, `starts at value ${v.getUint32(36, true)}`);
    add(40, 4, `${v.getUint32(40, true)} values here`);
    at = 44;
  }
  if (end > at) out.push([at, end - at, ""]);
  return [...out, [end, 4, "checksum, correct"]];
}

const show = (v) => (typeof v === "string" && /^[^\s"=]+$/.test(v) ? v : JSON.stringify(v));
/** A command, reply or event on one line, in the same form that commands are typed in. */
export function oneLine({ type, body, bytes }) {
  if (type === LOG) return body;
  if (type === PACKET || type === SAMPLES) return `${NAMES[type]}: ${fields(bytes).slice(3, type === PACKET ? 7 : 8).filter((f) => f[2] && f[2] !== "no flags").map((f) => f[2]).join(", ")}`;
  const { id, op, ev, ...rest } = body;
  const head = type === COMMAND ? `> ${op}` : type === REPLY ? "answer" : ev;
  if (type === EVENT && id !== undefined) rest.id = id;
  return [head, ...Object.entries(rest).map(([k, v]) => `${k}=${show(v)}`)].join(" ");
}

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
export const SPEED = 921600;

/**
 * Talks to the running firmware over an open serial port. `on(kind, value)` hears everything:
 * "sent" ({body, bytes, quiet}), "frame" (what decode() gives, replies to our own polling marked quiet), "raw" (bytes that are no frame),
 * "gap" (how many frames are missing) and "lost" (an error).
 */
export class Link {
  constructor(port, on = () => {}) {
    this.port = port; this.on = on; this.seq = 0; this.id = 0; this.replies = new Map(); this.quiet = new Set(); this.onEvent = () => {};
    this.ended = this.read();
  }

  async read() {
    this.reader = this.port.readable.getReader();
    let held = [], text = true, last = null, idle = 0;
    const raw = () => { clearTimeout(idle); if (held.length) this.on("raw", held); held = []; text = true; };
    try {
      for (;;) {
        const { value, done } = await this.reader.read();
        if (done) break;
        clearTimeout(idle);
        for (const b of value) {
          if (b) {
            held.push(b);
            text &&= plain(b); // a frame always starts with other bytes, so lines of text can go out at once
            if (held.length >= 8192 || (text && b === 10)) raw();
            continue;
          }
          const got = held.length ? decode(held) : null;
          if (!got) { raw(); continue; }
          held = []; text = true;
          const missing = last === null ? 0 : (got.seq - last - 1) & 0xffff;
          last = got.seq;
          if (got.type === EVENT && got.body.ev === "hello") this.restarted = true; // the board counts from the start again
          else if (missing && !this.restarted) this.on("gap", missing);
          else this.restarted = false;
          if (got.type === REPLY) got.quiet = this.quiet.delete(got.body.id);
          this.on("frame", got);
          if (got.type === REPLY) this.replies.get(got.body.id)?.(got.body);
          else if (got.type === EVENT) this.onEvent(got.body);
        }
        if (held.length) idle = setTimeout(raw, 500);
      }
    } catch (e) { this.lost = e; } finally { raw(); this.reader.releaseLock(); }
    if (this.lost) this.on("lost", this.lost);
  }

  async command(op, { wait = 1000, quiet = false, ...params } = {}) {
    const id = ++this.id, writer = this.port.writable.getWriter(), body = { id, op, ...params }, bytes = frameOf(this.seq++, body);
    const reply = new Promise((done) => this.replies.set(id, done));
    if (quiet) this.quiet.add(id);
    this.on("sent", { type: COMMAND, body, bytes, quiet });
    try { await writer.write(Uint8Array.from([...cobs(bytes), 0])); } finally { writer.releaseLock(); }
    const got = await Promise.race([reply, sleep(wait)]);
    this.replies.delete(id);
    return got ?? null;
  }

  /** Asks until the firmware answers, and the radio chip has finished starting. That takes 15 seconds with the radio's factory firmware. */
  async hello(onStarting = () => {}, ms = 15000, startingMs = 30000) {
    let until = Date.now() + ms, last = null, asked = false;
    while (Date.now() < until && !this.lost && !this.closed) {
      const now = await this.command("hello", { quiet: asked });
      asked = true;
      if (now?.ok && now.radio?.state !== "starting") return now;
      if (now?.ok && !last) { until = Date.now() + startingMs; onStarting(); }
      last = now ?? last;
      await sleep(300);
    }
    return last;
  }

  /** Installs the radio firmware the main chip carries. Ends with the board's new hello. */
  async updateRadio(onPercent, ms = 300000) {
    let failed = false, restarting = false, restarted = false;
    this.onEvent = (e) => {
      // The hello after the restart can get lost in the start-up text. A status with a new radio state says the same.
      if (e.ev === "hello" || (restarting && e.ev === "status" && e.radio?.state !== "updating")) restarted = true;
      if (e.ev !== "radio.update") return;
      if (e.phase === "restarting") restarting = true;
      if (e.phase === "failed") failed = true;
      if (typeof e.percent === "number") onPercent(e.percent);
    };
    try {
      const reply = await this.command("radio.update", { wait: 5000 });
      if (!reply?.ok) throw new Error(reply?.msg || "The board didn't accept the radio update.");
      for (const until = Date.now() + ms; Date.now() < until && !failed && !this.lost; await sleep(200)) {
        if (!restarted) continue;
        const now = await this.hello();
        if (now?.radio?.state === "ready") return now;
        if (now?.radio?.state === "outdated") failed = true; // any other state can still change
      }
      throw new Error("The radio update didn't finish.");
    } finally { this.onEvent = () => {}; }
  }

  async close() {
    this.closed = true;
    try { await this.reader.cancel(); } catch { /* already gone */ }
    await this.ended;
    try { await this.port.close(); } catch { /* unplugged */ }
  }
}
