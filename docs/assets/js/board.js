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

/** One command as it goes over the wire. */
export function encode(seq, command) {
  const body = new TextEncoder().encode(JSON.stringify(command));
  const frame = new Uint8Array(8 + body.length), view = new DataView(frame.buffer);
  frame[0] = 1; frame[1] = 1;
  view.setUint16(2, seq & 0xffff, true);
  frame.set(body, 4);
  view.setUint32(4 + body.length, crc32(frame.subarray(0, 4 + body.length)), true);
  return Uint8Array.from([...cobs(frame), 0]);
}

/** A reply (2) or event (3) as {type, body}. Null for anything else, such as the chip's own boot text. */
export function decode(bytes) {
  const frame = uncobs(bytes);
  if (!frame || frame.length < 8 || frame[0] !== 1 || (frame[1] !== 2 && frame[1] !== 3)) return null;
  const end = frame.length - 4;
  if (new DataView(frame.buffer).getUint32(end, true) !== crc32(frame.subarray(0, end))) return null;
  try { return { type: frame[1], body: JSON.parse(new TextDecoder().decode(frame.subarray(4, end))) }; } catch { return null; }
}

const sleep = (ms) => new Promise((done) => setTimeout(done, ms));

/** Talks to the running firmware over an open serial port. */
export class Link {
  constructor(port) {
    this.port = port; this.seq = 0; this.id = 0; this.replies = new Map(); this.onEvent = () => {};
    this.ended = this.read();
  }

  async read() {
    this.reader = this.port.readable.getReader();
    let held = [];
    try {
      for (;;) {
        const { value, done } = await this.reader.read();
        if (done) break;
        for (const b of value) {
          if (b) { if (held.length < 8192) held.push(b); continue; }
          const got = held.length ? decode(held) : null;
          held = [];
          if (got?.type === 2) this.replies.get(got.body.id)?.(got.body);
          else if (got) this.onEvent(got.body);
        }
      }
    } catch (e) { this.lost = e; } finally { this.reader.releaseLock(); }
  }

  async command(op, wait = 1000) {
    const id = ++this.id, writer = this.port.writable.getWriter();
    const reply = new Promise((done) => this.replies.set(id, done));
    try { await writer.write(encode(this.seq++, { id, op })); } finally { writer.releaseLock(); }
    const got = await Promise.race([reply, sleep(wait)]);
    this.replies.delete(id);
    return got ?? null;
  }

  /** Asks until the firmware answers, and the radio chip has finished starting. That takes 15 seconds with the radio's factory firmware. */
  async hello(onStarting = () => {}, ms = 15000, startingMs = 30000) {
    let until = Date.now() + ms, last = null;
    while (Date.now() < until && !this.lost) {
      const now = await this.command("hello");
      if (now?.ok && now.radio?.state !== "starting") return now;
      if (now?.ok && !last) { until = Date.now() + startingMs; onStarting(); }
      last = now ?? last;
      await sleep(300);
    }
    return last;
  }

  /** Installs the radio firmware the main chip carries. Ends with the board's new hello. */
  async updateRadio(onPercent, ms = 300000) {
    let failed = false, restarted = false;
    this.onEvent = (e) => {
      if (e.ev === "hello") restarted = true;
      if (e.ev !== "radio.update") return;
      if (e.phase === "failed") failed = true;
      if (typeof e.percent === "number") onPercent(e.percent);
    };
    const reply = await this.command("radio.update", 5000);
    if (!reply?.ok) throw new Error(reply?.msg || "The board didn't accept the radio update.");
    for (const until = Date.now() + ms; Date.now() < until && !failed && !this.lost; await sleep(200)) {
      if (!restarted) continue;
      const now = await this.hello();
      if (now?.radio?.state === "ready") return now;
      if (now?.radio?.state === "outdated") failed = true; // any other state can still change
    }
    throw new Error("The radio update didn't finish.");
  }

  async close() {
    try { await this.reader.cancel(); } catch { /* already gone */ }
    await this.ended;
    try { await this.port.close(); } catch { /* unplugged */ }
  }
}
