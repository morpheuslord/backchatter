'use client';
import {useState} from 'react';
import {api, ApiError, useData} from '@/lib/api';
import {size} from '@/lib/format';
import {attempt, Empty, Head, Icon, KV, snack, State} from '@/components/ui';

type Conn = {matched: boolean; version: string | null; cipher: string | null; reason: string | null; records: number; bytes: number; host: string | null; app?: string | null};
type Result = {connections: Conn[]; matched: number; total: number; keys: number};

/** Import a TLS key log and open packets from a pcap with it. The keys stay encrypted on the server, never logged. */
export default function KeyLog() {
  const q = useData('/keylog');
  const [text, setText] = useState('');
  const [res, setRes] = useState<Result | null>(null);
  const [err, setErr] = useState('');
  const [busy, setBusy] = useState(false);
  const d = q.data;

  const save = async () => {
    if (!text.trim()) return;
    if (await attempt(() => api('/keylog', {method: 'POST', body: {text}}), 'Keys imported.')) { setText(''); q.reload(); }
  };
  const clear = async () => { if (await attempt(() => api('/keylog', {method: 'DELETE'}), 'Cleared.')) { setRes(null); q.reload(); } };

  const decrypt = async (file: File) => {
    setErr(''); setBusy(true); setRes(null);
    try {
      const r = await fetch('/api/keylog/decrypt', {method: 'POST', body: file, headers: {'content-type': 'application/octet-stream'}});
      const v = await r.json().catch(() => null);
      if (!r.ok) throw new ApiError(r.status, typeof v?.detail === 'string' ? v.detail : `The server answered ${r.status}.`);
      setRes(v); snack(`Opened ${v.matched} of ${v.total}.`);
    } catch (e: any) { setErr(e.message ?? 'That didn’t work.'); }
    setBusy(false);
  };

  return <><Head title="TLS keys" /><State of={q} />{d && <div className="split">
    <div className="scroll">
      <div className="pad">
        <p className="dim">Import a TLS key log (the file SSLKEYLOGFILE produces, which Wireshark reads) captured from one end of a connection. Then open a capture with it, for any app. The keys decrypt real traffic, so they are kept encrypted on this server, scoped to you, and never logged or sent on. Use them only with your own captures.</p>
        {d.total > 0
          ? <div style={{marginTop: 14}}><KV of={{Sessions: d.total, 'TLS 1.2 master keys': d.tls12, 'TLS 1.3 secrets': d.tls13, Kept: 'Encrypted on this server'}} /></div>
          : <div style={{marginTop: 14}}><Empty title="No keys yet">Paste a key log below, then upload a capture to open it.</Empty></div>}
        <h3 className="f">Add keys</h3>
        <textarea className="fd mono" rows={6} spellCheck={false} placeholder="CLIENT_RANDOM …" value={text} onChange={e => setText(e.target.value)} style={{width: '100%', resize: 'vertical'}} />
        <div className="row" style={{marginTop: 10}}>
          <button className="btn" disabled={!text.trim()} onClick={save}><Icon n="file-up" /> Import</button>
          {d.total > 0 && <button className="btn o" onClick={clear}><Icon n="trash-2" /> Clear keys</button>}
        </div>
      </div>
    </div>
    <div className="pan"><div className="pad">
      <h3 className="f">Open a capture</h3>
      <p className="dim">Upload a pcap Backchatter or any tool recorded. The server opens the TLS 1.2 and 1.3 connections whose keys are in the log, and says why the others stayed closed. QUIC isn’t covered yet.</p>
      <label className="btn o" style={{marginTop: 12, display: 'inline-flex', cursor: 'pointer'}}>
        <Icon n="unlock" /> {busy ? 'Opening…' : 'Choose a pcap'}
        <input type="file" accept=".pcap,.pcapng,application/octet-stream" hidden disabled={busy || d.total === 0} onChange={e => { const f = e.target.files?.[0]; if (f) decrypt(f); e.target.value = ''; }} />
      </label>
      {d.total === 0 && <p className="dim" style={{marginTop: 8}}>Import keys first.</p>}
      {err && <p className="c-stop" role="alert" style={{marginTop: 10}}>{err}</p>}
      {res && <div style={{marginTop: 16}}>
        <div className="h3 f">Connections <span>{res.matched} of {res.total} opened</span></div>
        {res.connections.length === 0 && <p className="dim">No TLS connections in that capture.</p>}
        {res.connections.map((c, i) => <div key={i} className="li">
          <Icon n={c.matched ? 'unlock' : 'lock'} c={c.matched ? 'c-ok' : ''} />
          <span><b className="brk">{c.host || c.app || 'Connection'}</b><small className={c.matched ? 'c-ok' : 'dim'}>
            {c.matched ? `TLS ${c.version ?? ''}, ${c.records} record${c.records === 1 ? '' : 's'}, ${size(c.bytes)}` : c.reason}
          </small></span>
        </div>)}
      </div>}
    </div></div>
  </div>}</>;
}
