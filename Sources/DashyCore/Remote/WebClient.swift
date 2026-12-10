// Served at GET / by RemoteServer. Plain HTML/CSS/JS, no build step, no external resources.
public enum WebClient {
    public static let html = #"""
<!doctype html>
<html lang="en"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="theme-color" content="#f6f6f8">
<meta name="mobile-web-app-capable" content="yes">
<link rel="manifest" href="/manifest.json">
<title>Dashy</title>
<style>
:root{--bg:#f6f6f8;--card:#fff;--line:#e3e3e6;--text:#1d1d1f;--muted:#6e6e73;--faint:#a1a1a6;--accent:#0a66e6;--need:#e8780c;--needbg:#fff4e8;--work:#1f9d55;--done:#7d4ddc;--err:#d93126;--bgy:#f2c20f;--mono:ui-monospace,Menlo,monospace;--sat:env(safe-area-inset-top,0px);--sab:env(safe-area-inset-bottom,0px);--sal:env(safe-area-inset-left,0px);--sar:env(safe-area-inset-right,0px)}
*{box-sizing:border-box;margin:0;padding:0;-webkit-tap-highlight-color:transparent}
html,body{height:100%;background:var(--bg);color:var(--text);font:15px/1.45 system-ui,-apple-system,Roboto,sans-serif;overscroll-behavior:none}
button{font:inherit;color:inherit;background:none;border:0;cursor:pointer}
button:disabled{opacity:.45}
input,textarea{font:inherit;color:inherit}
#app{height:100dvh;display:flex;flex-direction:column;padding-left:var(--sal);padding-right:var(--sar);position:relative}
#top{flex:none;display:flex;align-items:center;gap:8px;padding:calc(var(--sat) + 6px) 12px 6px;min-height:56px}
#top .t{flex:1;min-width:0}
#top .tt{font-weight:700;font-size:19px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#top .sub{font-size:12px;color:var(--muted);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;display:flex;align-items:center;gap:6px}
.ic{width:44px;height:44px;border-radius:50%;display:flex;align-items:center;justify-content:center;font-size:20px;color:var(--muted);flex:none}
.ic:active{background:#ececf0}
.badge{background:var(--need);color:#fff;border-radius:999px;padding:0 8px;font-size:12px;font-weight:700;margin-left:8px;vertical-align:middle}
#conn{flex:none;margin:0 12px 6px;padding:5px 12px;border-radius:999px;font-size:12px;display:flex;gap:8px;align-items:center;background:#eaf8ef;color:var(--work)}
#conn.warn{background:#fff4e8;color:var(--need)}#conn.bad{background:#f3f3f5;color:var(--muted)}
#conn.hidden{display:none}
.dot{width:9px;height:9px;border-radius:50%;background:var(--faint);flex:none;display:inline-block}
.dot.need{background:var(--need)}.dot.work{background:var(--work)}.dot.done{background:var(--done)}.dot.err{background:var(--err)}.dot.bg{background:var(--bgy)}
#main{flex:1;min-height:0;display:flex;flex-direction:column;position:relative}
#main.scroll{overflow-y:auto;padding:4px 12px calc(var(--sab) + 90px);gap:10px}
#main.scroll>*{flex:none}
.chips{display:flex;gap:6px;flex-wrap:wrap}
.chip{min-height:36px;padding:0 13px;border-radius:999px;background:#ececf0;color:#444;font-size:13px;display:inline-flex;align-items:center}
.chip.on{background:var(--accent);color:#fff}
.sec{font-size:12px;font-weight:700;letter-spacing:.06em;color:var(--faint);text-transform:uppercase;padding:8px 2px 0}
.nc{background:#fff;border:2px solid var(--need);border-radius:16px;padding:12px;display:flex;flex-direction:column;gap:8px}
.nc .hd{display:flex;gap:10px;align-items:flex-start;min-height:44px;cursor:pointer}
.ti{font-weight:600;font-size:15px;overflow-wrap:anywhere}
.meta{color:var(--muted);font-size:12.5px}
.req{background:var(--needbg);border-radius:12px;padding:10px;display:flex;flex-direction:column;gap:8px}
.req .q{font-weight:600;font-size:14px;overflow-wrap:anywhere}
.req .plan{font-size:13.5px;white-space:pre-wrap;max-height:240px;overflow:auto;overflow-wrap:anywhere}
.cmd{font-family:var(--mono);font-size:12.5px;background:#1f2328;color:#e6edf3;border-radius:8px;padding:8px 10px;white-space:pre-wrap;overflow-wrap:anywhere;max-height:220px;overflow:auto}
.btns{display:flex;gap:8px}
.btn{flex:1;min-height:46px;padding:0 12px;border-radius:12px;font-weight:600;border:1px solid #d8d8dd;background:#fff;display:flex;align-items:center;justify-content:center;text-align:center}
.btn.p{background:var(--accent);border-color:var(--accent);color:#fff}
.btn.d{color:var(--err)}
.btn.sm{flex:none;min-height:44px}
.hold{position:relative;overflow:hidden;user-select:none;-webkit-user-select:none;-webkit-touch-callout:none;touch-action:manipulation}
.hold .fill{position:absolute;left:0;top:0;bottom:0;width:0;background:rgba(0,0,0,.3)}
.hold.holding .fill{width:100%;transition:width .7s linear}
.hold .lb{position:relative}
.more{display:flex;flex-direction:column;gap:6px}
.row{background:#fff;border:1px solid var(--line);border-radius:14px;padding:10px 12px;display:flex;gap:10px;align-items:flex-start;min-height:56px;cursor:pointer}
.row .dot{margin-top:6px}
.row .b{flex:1;min-width:0}
.row .sn{color:var(--muted);font-size:12.5px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.row .tm{color:var(--faint);font-size:12px;flex:none;display:flex;flex-direction:column;align-items:flex-end;gap:4px}
.ring{display:inline-flex;align-items:center;gap:3px;font-size:11px;color:var(--muted)}
.ring i{font-style:normal}
.ring svg{display:block}
.fab{position:fixed;right:calc(18px + var(--sar));bottom:calc(18px + var(--sab));width:58px;height:58px;border-radius:19px;background:var(--accent);color:#fff;font-size:30px;display:flex;align-items:center;justify-content:center;box-shadow:0 4px 14px rgba(10,102,230,.4);z-index:5}
.empty{color:var(--muted);text-align:center;padding:40px 10px}
.bd{width:9px;height:9px;border-radius:50%;flex:none;margin-top:7px;background:transparent}.bd.u{background:var(--accent)}
.row.dn .ti{font-weight:500;color:var(--muted)}
.chp{display:inline-block;font-size:11px;font-weight:600;border-radius:999px;padding:0 8px;background:#ececf0;color:#555;margin-right:6px}
.chp.d{background:#fdf1e6;color:#a85408}.chp.a{background:#fdecea;color:var(--err)}
.bdy{background:#fff;border:1px solid var(--line);border-radius:14px;padding:12px 14px;overflow-wrap:anywhere}
.bdy p{margin:6px 0}.bdy ul,.bdy ol{margin:6px 0 6px 20px}.bdy h4{margin:8px 0 2px}.bdy a{color:var(--accent)}
.bmsg{border-radius:12px;padding:8px 12px;background:#f0f0f3;overflow-wrap:anywhere}.bmsg.u{background:#eaf2ff}
.bmsg .w{font-size:11.5px;font-weight:700;color:var(--muted);margin-bottom:2px}
.bwait{color:var(--need);font-size:13px;padding:2px 4px}
.field{background:#fff;border:1px solid var(--line);border-radius:12px;padding:10px 12px;width:100%}
.field:focus{outline:2px solid var(--accent);outline-offset:-1px}
textarea.field{resize:none;display:block}
.lbl{font-size:12px;color:var(--faint);text-transform:uppercase;letter-spacing:.05em;padding-top:4px}
.projs{display:flex;gap:6px;flex-wrap:wrap;max-height:200px;overflow:auto}
.sw{display:flex;align-items:center;justify-content:space-between;min-height:48px;background:#fff;border:1px solid var(--line);border-radius:12px;padding:0 12px;width:100%}
.sw .k{width:44px;height:26px;border-radius:13px;background:#d0d0d6;position:relative;transition:background .15s}
.sw .k::after{content:"";position:absolute;left:3px;top:3px;width:20px;height:20px;border-radius:50%;background:#fff;transition:left .15s}
.sw.on .k{background:var(--accent)}.sw.on .k::after{left:21px}
.center{flex:1;display:flex;flex-direction:column;gap:12px;justify-content:center;padding:20px 8px}
.center h2{font-size:22px}
.center .err{color:var(--err);font-size:13px}
/* thread */
#strip{flex:none;margin:0 12px 6px;background:#fff;border:1px solid var(--line);border-radius:12px;font-size:13px}
#strip .sh{min-height:40px;padding:0 12px;display:flex;align-items:center;justify-content:space-between;width:100%;color:var(--muted)}
#strip .sb{padding:0 12px 10px;display:flex;flex-direction:column;gap:4px;max-height:35vh;overflow:auto}
#strip .sb .g{font-size:11px;font-weight:700;text-transform:uppercase;letter-spacing:.05em;color:var(--faint);padding-top:4px}
#tbody{flex:1;min-height:0;overflow-y:auto;padding:6px 12px;display:flex;flex-direction:column;gap:8px}
#tbody>*{flex:none}
.pill{position:absolute;left:50%;transform:translateX(-50%);bottom:12px;background:var(--accent);color:#fff;border-radius:999px;padding:8px 16px;font-size:13px;font-weight:600;box-shadow:0 3px 10px rgba(0,0,0,.25);z-index:4;min-height:40px}
.msg{max-width:90%;padding:8px 12px;border-radius:16px;overflow-wrap:anywhere;font-size:15px}
.msg.u{align-self:flex-end;background:var(--accent);color:#fff;border-bottom-right-radius:4px;white-space:pre-wrap}
.msg.a{align-self:flex-start;background:#fff;border:1px solid var(--line);border-bottom-left-radius:4px}
.msg.a p{margin:0 0 6px}.msg.a p:last-child{margin-bottom:0}
.msg.a h4{margin:6px 0 4px;font-size:15px}
.msg.a ul,.msg.a ol{margin:2px 0 6px 20px}
.msg.a code{font-family:var(--mono);font-size:13px;background:#efeff2;border-radius:4px;padding:1px 4px}
.msg.a pre.code{font-family:var(--mono);font-size:12.5px;background:#1f2328;color:#e6edf3;border-radius:8px;padding:8px 10px;overflow:auto;margin:4px 0;white-space:pre}
.msg.a a{color:var(--accent)}
.th{align-self:flex-start;color:var(--faint);font-size:13px;font-style:italic;min-height:32px;text-align:left;max-width:90%}
.th .x{white-space:pre-wrap;font-style:normal;margin-top:2px;overflow-wrap:anywhere}
.tool{align-self:stretch;background:#efeff2;border-radius:10px;font-size:12.5px;color:var(--muted)}
.tool>.l{display:flex;gap:8px;align-items:center;min-height:36px;padding:0 10px;width:100%;text-align:left}
.tool .l .tl{flex:1;min-width:0;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;font-family:var(--mono)}
.tool .st.f{color:var(--err)}.tool .st.c{color:var(--work)}
.tool .dt{display:none;padding:0 10px 10px;flex-direction:column;gap:6px}
.tool.open .dt{display:flex}
.tool pre{font-family:var(--mono);font-size:12px;white-space:pre-wrap;overflow-wrap:anywhere;background:#fff;border-radius:6px;padding:6px 8px;color:var(--text);max-height:260px;overflow:auto}
.tool pre.cmd{background:#1f2328;color:#e6edf3}
.df{font-family:var(--mono);font-size:11.5px;background:#fff;border-radius:6px;overflow:auto;color:var(--text)}
.df .p{font-weight:600;padding:4px 8px;background:#f6f6f8}
.df div.ln{white-space:pre;padding:0 8px}
.df .ln.a{background:#e6f6ec;color:#116b36}.df .ln.r{background:#fdeceb;color:#a3201a}
.note{align-self:center;color:var(--muted);font-size:12.5px;text-align:center;max-width:90%;overflow-wrap:anywhere}
.note.e{color:var(--err);background:#fdeceb;border-radius:10px;padding:6px 10px}
.turn{height:1px;background:var(--line);margin:4px 0}
.earlier{align-self:center;min-height:44px;padding:0 16px;color:var(--accent);font-weight:600}
#pinned{flex:none;display:flex;flex-direction:column;gap:8px;padding:0 12px 6px;max-height:45vh;overflow:auto}
#pinned:empty{display:none}
#pinned .req{border:2px solid var(--need)}
#comp{flex:none;padding:8px 10px calc(var(--sab) + 8px);background:#fff;border-top:1px solid var(--line);display:flex;flex-direction:column;gap:6px}
#comp .inp{display:flex;gap:6px;align-items:flex-end}
#comp textarea{flex:1;background:#f1f1f4;border:0;border-radius:20px;padding:11px 14px;max-height:140px;min-height:44px;outline:none}
#comp .ic{background:#f1f1f4}
#comp .send{height:44px;padding:0 16px;border-radius:22px;background:var(--accent);color:#fff;font-weight:600}
#comp .stop{height:44px;padding:0 14px;border-radius:22px;background:#fdeceb;color:var(--err);font-weight:600}
.thumbs{display:flex;gap:6px;flex-wrap:wrap}
.thumbs .chip{min-height:32px;font-size:12px}
/* overlay */
#ov{position:fixed;inset:0;z-index:20;display:none}
#ov.on{display:block}
#ov .scrim{position:absolute;inset:0;background:rgba(0,0,0,.32)}
#ov .sheet{position:absolute;left:0;right:0;bottom:0;background:#fff;border-radius:20px 20px 0 0;padding:10px 16px calc(var(--sab) + 16px);display:flex;flex-direction:column;gap:6px;max-height:80vh;overflow:auto}
#ov .grab{width:38px;height:4px;border-radius:2px;background:#d0d0d6;align-self:center;margin-bottom:6px}
#ov .item{min-height:48px;display:flex;align-items:center;text-align:left;width:100%;font-size:16px;padding:0 4px}
#ov .item.d{color:var(--err)}
#ov .kv{display:flex;justify-content:space-between;gap:12px;min-height:36px;align-items:center;font-size:14px}
#ov .kv span:first-child{color:var(--muted)}
#toast{position:fixed;left:50%;transform:translateX(-50%);bottom:calc(var(--sab) + 90px);background:#1d1d1f;color:#fff;padding:10px 16px;border-radius:12px;font-size:13px;z-index:30;max-width:85vw;display:none}
</style></head><body>
<div id="app"><div id="top"></div><div id="conn"></div><div id="main"></div></div>
<div id="ov"></div><div id="toast"></div>
<script>
'use strict';
var PROTOCOL = 1;
var RISKY = /\brm\b|sudo|\bdd\b|mkfs|curl[^|]*\|\s*(sh|bash)|git\s+push\s+.*(--force|-f\b)|chmod\s+-R|>\s*\/dev\//;
var S = {
  conn: 'retry', everConnected: false, authed: false, lastSeen: null, attempts: 0,
  agents: [], projects: null, filter: 'all', host: localStorage.getItem('dashy.host') || '',
  device: localStorage.getItem('dashy.device') || '', thread: null, route: { v: 'home' },
  pair: { need: false, busy: false, error: '' }, pairCode: null, hold: null, dirty: false,
  drafts: {}, nd: { project: null, filter: '', text: '', plan: false }, view: '', viewKey: '',
  board: [], boardUnread: 0, boardShowDone: false, entry: null
};

/* ---------- helpers ---------- */
function esc(s) {
  return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
    return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
  });
}
function h(tag, props) {
  var e = document.createElement(tag);
  if (props) for (var k in props) {
    var v = props[k];
    if (v == null || v === false) continue;
    if (k === 'class') e.className = v;
    else if (k.slice(0, 2) === 'on') e.addEventListener(k.slice(2), v);
    else if (k === 'text') e.textContent = v;
    else if (k === 'value' || k === 'disabled' || k === 'checked') e[k] = v;
    else e.setAttribute(k, v === true ? '' : v);
  }
  for (var i = 2; i < arguments.length; i++) add(e, arguments[i]);
  return e;
}
function add(e, c) {
  if (c == null || c === false) return;
  if (Array.isArray(c)) { c.forEach(function (x) { add(e, x); }); return; }
  e.appendChild(c.nodeType ? c : document.createTextNode(String(c)));
}
function $(s) { return document.querySelector(s); }
function rel(iso) {
  var t = typeof iso === 'number' ? iso : Date.parse(iso);
  if (!t) return '';
  var s = Math.max(0, (Date.now() - t) / 1000);
  if (s < 45) return 'now';
  if (s < 3600) return Math.round(s / 60) + 'm';
  if (s < 86400) return Math.round(s / 3600) + 'h';
  return Math.round(s / 86400) + 'd';
}
function dotClass(st) {
  return { 'needs-you': 'need', error: 'err', working: 'work', starting: 'work', background: 'bg', done: 'done', planned: 'done' }[st] || '';
}
function toast(msg) {
  var t = $('#toast'); t.textContent = msg; t.style.display = 'block';
  clearTimeout(toast.t); toast.t = setTimeout(function () { t.style.display = 'none'; }, 3500);
}
function cardOf(id) { for (var i = 0; i < S.agents.length; i++) if (S.agents[i].id === id) return S.agents[i]; return null; }
function offline() { return S.conn !== 'ok'; }
function ring(v) {
  if (v == null) return null;
  var p = Math.max(0, Math.min(1, +v || 0)), c = 2 * Math.PI * 7;
  var col = p > 0.9 ? '#d93126' : p > 0.75 ? '#e8780c' : '#0a66e6';
  var w = h('span', { class: 'ring', title: 'Context ' + Math.round(p * 100) + '%' });
  w.innerHTML = '<svg width="20" height="20" viewBox="0 0 20 20"><circle cx="10" cy="10" r="7" fill="none" stroke="#e3e3e6" stroke-width="3"/><circle cx="10" cy="10" r="7" fill="none" stroke="' + col + '" stroke-width="3" stroke-dasharray="' + (c * p).toFixed(1) + ' ' + c.toFixed(1) + '" transform="rotate(-90 10 10)"/></svg><i>' + Math.round(p * 100) + '%</i>';
  return w;
}

/* ---------- markdown (escape first) ---------- */
function inline(s) {
  var out = esc(s), codes = [];
  out = out.replace(/`([^`\n]+)`/g, function (m, c) { codes.push(c); return '\u0000' + (codes.length - 1) + '\u0000'; });
  out = out.replace(/\*\*([^*\n]+)\*\*/g, '<b>$1</b>');
  out = out.replace(/\[([^\]\n]+)\]\((https?:\/\/[^\s)]+)\)/g, function (m, t, u) {
    return '<a href="' + u + '" target="_blank" rel="noopener">' + t + '</a>';
  });
  out = out.replace(/(^|[\s(])(https?:\/\/[^\s<)]+)/g, function (m, p, u) {
    return p + '<a href="' + u + '" target="_blank" rel="noopener">' + u + '</a>';
  });
  out = out.replace(/\u0000(\d+)\u0000/g, function (m, i) { return '<code>' + codes[+i] + '</code>'; });
  return out;
}
function block(t) {
  var lines = t.split('\n'), o = '', list = null, para = [];
  function fp() { if (para.length) { o += '<p>' + para.map(inline).join('<br>') + '</p>'; para = []; } }
  function fl() { if (list) { o += '<' + list.t + '>' + list.items.map(function (x) { return '<li>' + inline(x) + '</li>'; }).join('') + '</' + list.t + '>'; list = null; } }
  lines.forEach(function (ln) {
    var m;
    if (!ln.trim()) { fp(); fl(); return; }
    if ((m = /^(#{1,6})\s+(.*)$/.exec(ln))) { fp(); fl(); o += '<h4>' + inline(m[2]) + '</h4>'; return; }
    if ((m = /^\s*[-*]\s+(.*)$/.exec(ln))) { fp(); if (!list || list.t !== 'ul') { fl(); list = { t: 'ul', items: [] }; } list.items.push(m[1]); return; }
    if ((m = /^\s*\d+[.)]\s+(.*)$/.exec(ln))) { fp(); if (!list || list.t !== 'ol') { fl(); list = { t: 'ol', items: [] }; } list.items.push(m[1]); return; }
    fl(); para.push(ln);
  });
  fp(); fl();
  return o;
}
function md(src) {
  var parts = String(src || '').split('```'), html = '';
  parts.forEach(function (p, i) {
    if (i % 2 === 1) {
      var nl = p.indexOf('\n');
      var code = nl >= 0 && /^[\w+#.-]*$/.test(p.slice(0, nl).trim()) ? p.slice(nl + 1) : p;
      html += '<pre class="code">' + esc(code.replace(/\n$/, '')) + '</pre>';
    } else html += block(p);
  });
  return html;
}

/* ---------- transport ---------- */
var ws = null, rid = 0, pend = new Map(), rtimer = null;
function rpc(cmd, args) {
  return new Promise(function (res, rej) {
    if (!ws || ws.readyState !== 1) { rej(new Error('Not connected')); return; }
    var id = ++rid;
    pend.set(id, { res: res, rej: rej });
    try { ws.send(JSON.stringify({ id: id, cmd: cmd, args: args || {} })); }
    catch (e) { pend.delete(id); rej(e); }
  });
}
function connect() {
  clearTimeout(rtimer);
  if (ws && ws.readyState < 2) return;
  setConn(S.attempts > 3 ? 'down' : 'retry');
  var w;
  try { w = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/ws'); }
  catch (e) { scheduleReconnect(); return; }
  ws = w;
  w.onopen = function () { if (ws === w) onOpen().catch(function (e) { console.error(e); }); };
  w.onmessage = function (ev) {
    if (ws !== w) return;
    var m; try { m = JSON.parse(ev.data); } catch (e) { return; }
    try { onFrame(m); } catch (e) { console.error(e); }
  };
  w.onerror = function () {};
  w.onclose = function () {
    if (ws !== w) return;
    ws = null; S.authed = false;
    pend.forEach(function (p) { p.rej(new Error('disconnected')); });
    pend.clear();
    if (S.pair.need) { setConn('down'); render(); return; }
    S.attempts++;
    scheduleReconnect();
  };
}
function scheduleReconnect() {
  setConn(S.attempts > 3 ? 'down' : 'retry');
  clearTimeout(rtimer);
  rtimer = setTimeout(connect, Math.min(15000, 1000 * Math.pow(2, Math.max(0, S.attempts - 1))));
}
async function onOpen() {
  var token = localStorage.getItem('dashy.token');
  var m = /pair=([^&]+)/.exec(location.hash);
  var code = S.pairCode || (m && decodeURIComponent(m[1]));
  if (code) { await doPair(code); return; }
  if (token) {
    try {
      var r = await rpc('hello', { protocol: PROTOCOL, token: token });
      authed(r.host, r.device && r.device.name);
    } catch (e) {
      if (e.message === 'disconnected' || e.message === 'Not connected') return;
      localStorage.removeItem('dashy.token');
      S.pair.need = true; S.pair.error = 'This Mac no longer knows this phone. Pair again.';
      render();
    }
    return;
  }
  S.pair.need = true; setConn('down'); render();
}
async function doPair(code) {
  S.pair.busy = true; S.pair.error = ''; render();
  var name = S.pairName;
  if (!name) {
    var def = (navigator.userAgentData && navigator.userAgentData.model) || 'Phone';
    name = prompt('Name this device', def) || def;
    S.pairName = name;
  }
  try {
    var r = await rpc('pair', { code: code, name: name });
    localStorage.setItem('dashy.token', r.token);
    localStorage.setItem('dashy.device', name);
    S.pairCode = null; S.pairName = null; S.pair.busy = false;
    history.replaceState(null, '', location.pathname + location.search + '#/');
    authed(r.host, name);
  } catch (e) {
    S.pairCode = null; S.pair.busy = false; S.pair.need = true;
    if (e.message !== 'disconnected') S.pair.error = e.message;
    history.replaceState(null, '', location.pathname + location.search + '#/');
    render();
  }
}
function authed(host, device) {
  S.authed = true; S.attempts = 0; S.everConnected = true; S.pair.need = false; S.pair.error = '';
  if (host) { S.host = host; localStorage.setItem('dashy.host', host); }
  if (device) { S.device = device; localStorage.setItem('dashy.device', device); }
  S.lastSeen = Date.now();
  setConn('ok');
  if (S.route.v === 'thread') openThread();
  if (S.route.v === 'new') loadProjects();
  loadBoard();
  if (S.route.v === 'entry') loadEntry();
  render();
}
function onFrame(m) {
  if (m.id != null && pend.has(m.id)) {
    var p = pend.get(m.id); pend.delete(m.id);
    if (m.ok) p.res(m.result || {}); else p.rej(new Error(m.error || 'Error'));
    return;
  }
  if (m.event) {
    S.lastSeen = Date.now();
    var f = EV[m.event];
    if (f) f(m.data || {});
  }
}
var EV = {
  agents: function (d) { S.agents = d.agents || []; render(); },
  thread: function (d) {
    var t = S.thread;
    if (!t || d.agent !== t.id) return;
    if (d.reset) { t.entries = new Map(); t.hasMore = true; t.stick = true; }
    addEntries(t, d.entries);
    if (d.total != null) t.total = d.total;
    if (d.meta) t.meta = d.meta;
    if (d.reset) t.hasMore = minI(t) > 0;
    schedule();
  }
};
function addEntries(t, es) { (es || []).forEach(function (e) { if (e && e.id != null) t.entries.set(e.id, e); }); }
function minI(t) { var m = Infinity; t.entries.forEach(function (e) { if (e.i < m) m = e.i; }); return m === Infinity ? 0 : m; }
setInterval(function () { if (ws && ws.readyState === 1 && S.authed) rpc('ping').catch(function () {}); }, 25000);
setInterval(function () { setConn(S.conn); if (S.route.v === 'home') render(); }, 20000);
document.addEventListener('visibilitychange', function () {
  if (!document.hidden && !ws && !S.pair.need) { S.attempts = 0; connect(); }
});

/* ---------- connection strip ---------- */
function setConn(c) {
  S.conn = c;
  var e = $('#conn');
  e.className = c === 'ok' ? '' : c === 'retry' ? 'warn' : 'bad';
  if (S.pair.need && !S.authed) e.classList.add('hidden');
  var txt = c === 'ok' ? (S.host || 'Mac') + ' · connected'
    : c === 'retry' ? (S.everConnected ? 'Reconnecting…' : 'Connecting…')
    : 'Unreachable · last seen ' + (S.lastSeen ? rel(S.lastSeen) + ' ago' : 'never');
  e.replaceChildren(h('span', { class: 'dot ' + (c === 'ok' ? 'work' : c === 'retry' ? 'need' : '') }), txt);
  applyConn();
}
function applyConn() {
  document.querySelectorAll('.act').forEach(function (b) { b.disabled = offline() || b.dataset.lock === '1'; });
  updateSend(); updateStart();
}

/* ---------- actions ---------- */
async function call(cmd, args, btn) {
  if (btn) { btn.dataset.lock = '1'; btn.disabled = true; }
  try { return await rpc(cmd, args); }
  catch (e) { toast(e.message || 'Failed'); throw e; }
  finally { if (btn) { delete btn.dataset.lock; btn.disabled = offline(); } }
}
function go(hash) { location.hash = hash; }
function routeOf() {
  var m = /^#\/a\/(.+)$/.exec(location.hash);
  if (m) return { v: 'thread', id: decodeURIComponent(m[1]) };
  if (location.hash === '#/new') return { v: 'new' };
  var b = /^#\/board\/(.+)$/.exec(location.hash);
  if (b) return { v: 'entry', id: decodeURIComponent(b[1]) };
  if (location.hash === '#/board') return { v: 'board' };
  return { v: 'home' };
}
function handleRoute() {
  var r = routeOf(), old = S.thread;
  S.route = r; closeSheet();
  if (old && !(r.v === 'thread' && r.id === old.id)) {
    if (S.authed) rpc('close').catch(function () {});
    S.thread = null;
  }
  if (r.v === 'thread' && (!S.thread || S.thread.id !== r.id)) {
    S.thread = { id: r.id, entries: new Map(), total: 0, hasMore: false, meta: null, card: null, stick: true, images: [], lastMax: -1, planOpen: false };
    if (S.authed) openThread();
  }
  if (r.v === 'new' && S.authed) loadProjects();
  if (r.v === 'board' && S.authed) loadBoard();
  if (r.v === 'entry') { S.entry = null; if (S.authed) loadEntry(); }
  render();
}

/* ---------- board ---------- */
function loadBoard() {
  if (!S.authed) return Promise.resolve();
  return rpc('board', { limit: 50 }).then(function (r) {
    S.board = r.board || []; S.boardUnread = r.unread || 0; render();
  }).catch(function () {});
}
function loadEntry() {
  if (!S.authed || S.route.v !== 'entry') return Promise.resolve();
  var id = S.route.id;
  return rpc('board.read', { id: id }).then(function (e) {
    if (S.route.v === 'entry' && S.route.id === id) {
      S.entry = e; render();
      // Opening it is reading it, so the dot clears; replies that arrive while it is open clear it on the next refresh.
      if (e.status === 'unread') call('board.mark', { id: id, unread: false }).then(loadBoard).catch(function () {});
    }
  }).catch(function (e) { if (S.route.v === 'entry') { S.entry = { missing: true, error: e.message }; render(); } });
}
setInterval(function () {
  if (!S.authed || document.hidden) return;
  loadBoard();
  if (S.route.v === 'entry') loadEntry();
}, 8000);
function boardView() {
  var list = S.board.filter(function (e) { return S.boardShowDone || e.status !== 'done'; });
  var out = [h('div', { class: 'chips' },
    h('button', { class: 'chip' + (S.boardShowDone ? ' on' : ''), type: 'button', text: 'Show done', onclick: function () { S.boardShowDone = !S.boardShowDone; render(); } }))];
  list.forEach(function (e) {
    var n = e.replies || 0;
    out.push(h('div', { class: 'row' + (e.status === 'done' ? ' dn' : ''), onclick: function () { go('#/board/' + encodeURIComponent(e.id)); } },
      h('span', { class: 'bd' + (e.status === 'unread' ? ' u' : '') }),
      h('div', { class: 'b' }, h('div', { class: 'ti', text: e.title }), h('div', { class: 'sn', text: e.summary || '' }),
        h('div', { class: 'meta' },
          h('span', { class: 'chp', text: (e.source || '').split(' · ')[0] }),
          e.kind === 'decision' ? h('span', { class: 'chp d', text: 'decision' }) : null,
          e.kind === 'alert' ? h('span', { class: 'chp a', text: 'alert' }) : null,
          n ? h('span', { class: 'chp d', text: n + (n === 1 ? ' reply' : ' replies') }) : null)),
      h('div', { class: 'tm' }, h('span', { text: rel(e.posted) }))));
  });
  if (!list.length) out.push(h('div', { class: 'empty', text: S.authed ? 'Nothing on the board.' : 'Waiting for the Mac…' }));
  return out;
}
function entryView() {
  var e = S.entry;
  if (!e) return [h('div', { class: 'empty', text: S.authed ? 'Loading…' : 'Waiting for the Mac…' })];
  if (e.missing) return [h('div', { class: 'empty', text: e.error || 'That entry is gone.' })];
  var id = e.id, out = [];
  var body = h('div', { class: 'bdy' }); body.innerHTML = md(e.body);
  out.push(body);
  (e.links || []).forEach(function (l) { out.push(h('a', { class: 'chip', href: l, target: '_blank', rel: 'noopener', text: l.replace(/^https?:\/\//, '') })); });
  if ((e.buttons || []).length) {
    out.push(h('div', { class: 'btns' }, e.buttons.map(function (b, i) {
      var btn = h('button', { class: 'btn act' + (i === 0 ? ' p' : ''), type: 'button', text: b.label, onclick: function () {
        call('board.reply', { id: id, text: b.text }, btn).then(loadEntry).catch(function () {});
      } });
      btn.disabled = offline(); return btn;
    })));
  }
  var th = e.thread || [];
  if (th.length) out.push(h('div', { class: 'sec', text: 'Thread · ' + th.length }));
  th.forEach(function (t) {
    var m = h('div', { class: 'bmsg' + (t.author === 'user' ? ' u' : '') }, h('div', { class: 'w', text: (t.author === 'user' ? 'You' : 'Agent') + ' · ' + rel(t.date) }));
    var c = h('div', {}); c.innerHTML = md(t.text); m.append(c); out.push(m);
  });
  if (th.length && th[th.length - 1].author === 'user' && e.poster !== 'gone') out.push(h('div', { class: 'bwait', text: 'The agent is answering…' }));
  var ta = h('textarea', { class: 'field', rows: '2', placeholder: e.poster === 'gone' ? 'Reply (starts a new agent from this entry)…' : e.poster === 'archived' ? 'Reply, it wakes from the archive…' : 'Reply to the agent…' });
  ta.value = S.drafts['board:' + id] || '';
  ta.addEventListener('input', function () { S.drafts['board:' + id] = ta.value; });
  var send = h('button', { class: 'btn p act', type: 'button', text: 'Send', onclick: function () {
    var text = ta.value.trim(); if (!text) return;
    call('board.reply', { id: id, text: text }, send).then(function () { ta.value = ''; delete S.drafts['board:' + id]; ta.blur(); return loadEntry(); }).catch(function () {});
  } });
  send.disabled = offline();
  out.push(h('div', { class: 'more' }, ta, h('div', { class: 'btns' }, send,
    h('button', { class: 'btn act', type: 'button', text: e.status === 'done' ? 'Reopen' : 'Done', onclick: function (ev) {
      call('board.mark', { id: id, done: e.status !== 'done', unread: false }, ev.currentTarget).then(function () { return loadBoard(); }).then(function () { if (e.status !== 'done') back(); else loadEntry(); }).catch(function () {});
    } }))));
  return out;
}
window.addEventListener('hashchange', handleRoute);
function back() { if (S.pushed) history.back(); else go('#/'); }

/* ---------- request cards ---------- */
function holdBtn(label, cls, fire) {
  var fill = h('span', { class: 'fill' });
  var b = h('button', { class: 'btn p act hold ' + cls, type: 'button' }, fill, h('span', { class: 'lb', text: label + ' (hold)' }));
  b.disabled = offline();
  var tm = null, fired = false;
  function end(ok) {
    clearTimeout(tm); tm = null;
    b.classList.remove('holding');
    if (S.hold === b) S.hold = null;
    if (ok) { fired = true; setTimeout(function () { fired = false; }, 400); fire(b); }
    flushSoon();
  }
  b.addEventListener('pointerdown', function (e) {
    if (b.disabled || tm) return;
    S.hold = b; b.classList.add('holding');
    tm = setTimeout(function () { tm = null; end(true); }, 700);
  });
  ['pointerup', 'pointerleave', 'pointercancel'].forEach(function (n) {
    b.addEventListener(n, function () { if (tm) end(false); });
  });
  b.addEventListener('contextmenu', function (e) { e.preventDefault(); });
  b.addEventListener('click', function () { if (!fired && !b.disabled) toast('Press and hold to approve'); });
  return b;
}
function reqView(card, req, inThread) {
  var box = h('div', { class: 'req' }), agent = card.id, qid = req.id;
  var kind = req.kind;
  if (kind === 'permission') {
    var once = (req.options || []).filter(function (o) { return o.kind === 'allow_once'; });
    var extra = once.slice(1);
    var risky = !req.plan && !!req.command && RISKY.test(req.command);
    if (req.plan) {
      box.append(h('div', { class: 'q', text: 'Plan ready. Start implementing?' }), h('div', { class: 'plan', text: req.summary || '' }));
    } else {
      box.append(h('div', { class: 'q', text: req.summary || 'Permission needed' }));
      if (req.command) box.append(h('pre', { class: 'cmd', text: req.command }));
      else if (req.detail) box.append(h('pre', { class: 'cmd', text: req.detail }));
    }
    var approve = function (optId) {
      var go1 = function (b) {
        var a = { agent: agent, request: qid };
        if (optId) a.option = optId;
        call('approve', a, b).catch(function () {});
      };
      var label = optId ? (once.filter(function (o) { return o.id === optId; })[0] || {}).name || 'Approve' : 'Approve';
      if (risky) return holdBtn(label, '', go1);
      var b = h('button', { class: 'btn p act', type: 'button', text: label, onclick: function () { go1(b); } });
      b.disabled = offline();
      return b;
    };
    var deny = h('button', { class: 'btn d act', type: 'button', text: req.plan ? 'Keep planning' : 'Deny', onclick: function (e) {
      call('deny', { agent: agent, request: qid }, e.currentTarget).catch(function () {});
    } });
    deny.disabled = offline();
    box.append(h('div', { class: 'btns' }, deny, approve(null)));
    if (extra.length) {
      var more = h('div', { class: 'more' }); more.style.display = 'none';
      extra.forEach(function (o) { more.append(approve(o.id)); });
      box.append(h('button', { class: 'btn sm', type: 'button', text: 'More', onclick: function (e) {
        var open = more.style.display === 'none';
        more.style.display = open ? 'flex' : 'none';
        e.currentTarget.textContent = open ? 'Less' : 'More';
      } }), more);
    }
  } else if (kind === 'question') {
    box.append(h('div', { class: 'q', text: req.summary || 'Question' }));
    (req.questions || []).forEach(function (q) {
      box.append(h('div', { class: 'meta', text: q.question }));
      var chips = h('div', { class: 'chips' });
      (q.options || []).forEach(function (o) {
        var c = h('button', { class: 'chip act', type: 'button', text: o, onclick: function (e) {
          call('send', { agent: agent, text: String(o) }, e.currentTarget).catch(function () {});
        } });
        c.style.minHeight = '44px'; c.disabled = offline();
        chips.append(c);
      });
      box.append(chips);
    });
    var key = 'q:' + qid;
    var inp = h('input', { class: 'field', type: 'text', placeholder: 'Type an answer', value: S.drafts[key] || '' });
    inp.addEventListener('input', function () { S.drafts[key] = inp.value; });
    var sb = h('button', { class: 'btn p sm act', type: 'button', text: 'Send', onclick: function (e) {
      var t = inp.value.trim(); if (!t) return;
      call('send', { agent: agent, text: t }, e.currentTarget).then(function () { delete S.drafts[key]; inp.value = ''; }).catch(function () {});
    } });
    sb.disabled = offline();
    box.append(h('div', { class: 'btns' }, inp, sb));
  } else {
    box.append(h('div', { class: 'q', text: req.summary || 'Needs your input' }),
      h('div', { class: 'meta', text: 'Open on Mac to answer this ' + (kind === 'url' ? 'link request' : 'form') + '.' }));
    if (!inThread) box.append(h('button', { class: 'btn', type: 'button', text: 'Open thread', onclick: function () { go('#/a/' + encodeURIComponent(agent)); } }));
  }
  return box;
}

/* ---------- rendering core ---------- */
var raf = 0;
function schedule() { if (!raf) raf = requestAnimationFrame(function () { raf = 0; render(); }); }
function busy(root) {
  if (!root) return false;
  if (S.hold && root.contains(S.hold)) return true;
  var a = document.activeElement;
  return !!(a && root.contains(a) && (a.tagName === 'TEXTAREA' || a.tagName === 'INPUT'));
}
function flushSoon() { setTimeout(function () { if (S.dirty && !S.hold) render(); }, 450); }
document.addEventListener('focusout', flushSoon);

function render() {
  try { renderInner(); } catch (e) { console.error(e); }
}
function renderInner() {
  var needs = S.agents.filter(function (a) { return a.state === 'needs-you'; }).length;
  document.title = (needs ? '(' + needs + ') ' : '') + 'Dashy';
  var main = $('#main');
  var view = S.pair.need && !S.authed ? 'pair' : S.route.v;
  var key = view + (view === 'thread' || view === 'entry' ? ':' + S.route.id : '');
  renderTop(view, needs);
  $('#conn').classList.toggle('hidden', view === 'pair');
  if (key !== S.viewKey) {
    S.viewKey = key; S.view = view; S.dirty = false;
    main.className = view === 'thread' ? '' : 'scroll';
    main.replaceChildren();
    if (S.thread) S.thread.dom = null;
    main.scrollTop = 0;
  }
  if (view === 'thread') { renderThread(); return; }
  if (busy(main)) { S.dirty = true; return; }
  S.dirty = false;
  var st = main.scrollTop;
  var nodes = view === 'pair' ? pairView() : view === 'new' ? newView() : view === 'board' ? boardView() : view === 'entry' ? entryView() : homeView();
  main.replaceChildren.apply(main, nodes);
  main.scrollTop = st;
  applyConn();
}
function renderTop(view, needs) {
  var top = $('#top'), kids = [];
  var gear = h('button', { class: 'ic', type: 'button', text: '⚙', 'aria-label': 'Settings', onclick: settingsSheet });
  if (view === 'home') {
    var inbox = h('button', { class: 'ic', type: 'button', 'aria-label': 'Board', onclick: function () { go('#/board'); } }, '✉',
      S.boardUnread ? h('span', { class: 'badge', style: 'margin-left:2px;font-size:11px', text: String(S.boardUnread) }) : null);
    kids.push(h('div', { class: 't' }, h('div', { class: 'tt' }, 'Dashy', needs ? h('span', { class: 'badge', text: String(needs) }) : null)), inbox, gear);
  } else if (view === 'board' || view === 'entry') {
    kids.push(h('button', { class: 'ic', type: 'button', text: '←', 'aria-label': 'Back', onclick: back }),
      h('div', { class: 't' }, h('div', { class: 'tt', text: view === 'board' ? 'Board' : (S.entry && S.entry.title) || 'Board' }),
        view === 'entry' && S.entry && S.entry.source ? h('div', { class: 'sub', text: S.entry.source }) : null));
  } else if (view === 'new') {
    kids.push(h('button', { class: 'ic', type: 'button', text: '←', 'aria-label': 'Back', onclick: back }), h('div', { class: 't' }, h('div', { class: 'tt', text: 'New agent' })));
  } else if (view === 'thread') {
    var t = S.thread, c = cardOf(t.id) || t.card || {}, mt = t.meta || {};
    var st = c.state || mt.state || '';
    kids.push(h('button', { class: 'ic', type: 'button', text: '←', 'aria-label': 'Back', onclick: back }),
      h('div', { class: 't' }, h('div', { class: 'tt', text: c.title || mt.title || 'Agent' }),
        h('div', { class: 'sub' }, h('span', { class: 'dot ' + dotClass(st) }), h('span', { text: c.activity || mt.activity || st }))),
      h('button', { class: 'ic', type: 'button', text: '⋮', 'aria-label': 'More', onclick: overflowSheet }));
  } else {
    kids.push(h('div', { class: 't' }, h('div', { class: 'tt', text: 'Dashy' })));
  }
  top.replaceChildren.apply(top, kids);
}

/* ---------- home ---------- */
function group(a) {
  var s = a.state;
  if (s === 'needs-you') return 'needs';
  if (s === 'working' || s === 'starting' || s === 'background') return 'working';
  if (s === 'idle') return 'idle';
  return 'done';
}
function byUpdated(a, b) { return (Date.parse(b.updated) || 0) - (Date.parse(a.updated) || 0); }
function homeView() {
  var g = { needs: [], working: [], done: [], idle: [] };
  S.agents.slice().sort(byUpdated).forEach(function (a) { g[group(a)].push(a); });
  var out = [];
  var labels = [['all', 'All', S.agents.length], ['needs', 'Needs you', g.needs.length], ['working', 'Working', g.working.length], ['done', 'Done', g.done.length], ['idle', 'Idle', g.idle.length]];
  out.push(h('div', { class: 'chips' }, labels.map(function (l) {
    return h('button', { class: 'chip' + (S.filter === l[0] ? ' on' : ''), type: 'button', text: l[1] + ' · ' + l[2], onclick: function () { S.filter = l[0]; render(); } });
  })));
  var titles = { needs: 'Needs you', working: 'Working', done: 'Done / unread', idle: 'Idle' };
  var any = false;
  ['needs', 'working', 'done', 'idle'].forEach(function (k) {
    if (S.filter !== 'all' && S.filter !== k) return;
    if (!g[k].length) return;
    any = true;
    out.push(h('div', { class: 'sec', text: titles[k] + ' · ' + g[k].length }));
    g[k].forEach(function (a) { out.push(k === 'needs' ? needCard(a) : agentRow(a)); });
  });
  if (!any) out.push(h('div', { class: 'empty', text: S.authed ? 'No agents here. Tap + to start one.' : 'Waiting for the Mac…' }));
  out.push(h('button', { class: 'fab act', type: 'button', text: '+', 'aria-label': 'New agent', onclick: function () { go('#/new'); } }));
  return out;
}
function needCard(a) {
  var open = function () { go('#/a/' + encodeURIComponent(a.id)); };
  var reqs = a.pendingRequests || [];
  var c = h('div', { class: 'nc' },
    h('div', { class: 'hd', onclick: open },
      h('div', { style: 'flex:1;min-width:0' }, h('div', { class: 'ti', text: a.title || 'Agent' }), h('div', { class: 'meta', text: [a.providerName, a.project, a.mode].filter(Boolean).join(' · ') })),
      ring(a.context)));
  if (!reqs.length) c.append(h('div', { class: 'meta', text: a.activity || 'Waiting for you' }), h('button', { class: 'btn', type: 'button', text: 'Open thread', onclick: open }));
  reqs.forEach(function (r) { c.append(reqView(a, r, false)); });
  return c;
}
function agentRow(a) {
  var sn = a.error || a.lastMessage || a.activity || '';
  return h('div', { class: 'row', onclick: function () { go('#/a/' + encodeURIComponent(a.id)); } },
    h('span', { class: 'dot ' + dotClass(a.state) }),
    h('div', { class: 'b' }, h('div', { class: 'ti', text: a.title || 'Agent' }),
      h('div', { class: 'meta', text: [a.providerName, a.project].filter(Boolean).join(' · ') }), h('div', { class: 'sn', text: sn.replace(/\s+/g, ' ') })),
    h('div', { class: 'tm' }, h('span', { text: rel(a.updated) }), ring(a.context)));
}

/* ---------- pair ---------- */
function pairView() {
  var inp = h('input', { class: 'field', type: 'text', inputmode: 'numeric', autocomplete: 'off', placeholder: 'Pairing code' });
  var submit = function () {
    var code = inp.value.trim(); if (!code) return;
    S.pair.error = '';
    if (ws && ws.readyState === 1 && !S.authed) doPair(code);
    else { S.pairCode = code; S.attempts = 0; connect(); }
  };
  inp.addEventListener('keydown', function (e) { if (e.key === 'Enter') submit(); });
  return [h('div', { class: 'center' },
    h('h2', { text: 'Pair with your Mac' }),
    h('div', { class: 'meta', text: 'Scan the QR code on the Mac (Settings → Remote), or enter the pairing code shown there.' }),
    inp,
    S.pair.error ? h('div', { class: 'err', text: S.pair.error }) : null,
    h('button', { class: 'btn p', type: 'button', text: S.pair.busy ? 'Pairing…' : 'Pair', disabled: S.pair.busy, onclick: submit }))];
}

/* ---------- new agent ---------- */
function loadProjects() {
  // The agents on offer (empty while only Claude is on, so nothing shows).
  rpc('options').then(function (r) { S.agents = r.providers || []; S.defAgent = r.provider; if (S.route.v === 'new') render(); }).catch(function () {});
  rpc('projects').then(function (r) { S.projects = r.projects || []; if (S.route.v === 'new') render(); }).catch(function () {});
}
var startBtn = null;
function updateStart() {
  if (!startBtn || !startBtn.isConnected) return;
  startBtn.disabled = offline() || startBtn.dataset.lock === '1' || !S.nd.project || !S.nd.text.trim();
}
function newView() {
  var chips = h('div', { class: 'projs' });
  var fillChips = function () {
    var f = S.nd.filter.toLowerCase();
    var list = (S.projects || []).filter(function (p) { return !f || (p.name + ' ' + p.path).toLowerCase().indexOf(f) >= 0; });
    var nodes = list.map(function (p) {
      return h('button', { class: 'chip' + (S.nd.project === p.path ? ' on' : ''), type: 'button', text: p.name, onclick: function () { S.nd.project = p.path; fillChips(); updateStart(); } });
    });
    if (!nodes.length) nodes = [h('span', { class: 'meta', text: S.projects ? 'No projects match.' : 'Loading projects…' })];
    chips.replaceChildren.apply(chips, nodes);
  };
  fillChips();
  var flt = h('input', { class: 'field', type: 'text', placeholder: 'Filter projects', value: S.nd.filter });
  flt.addEventListener('input', function () { S.nd.filter = flt.value; fillChips(); });
  var ta = h('textarea', { class: 'field', rows: '5', placeholder: 'What should the agent do?' });
  ta.value = S.nd.text;
  ta.addEventListener('input', function () { S.nd.text = ta.value; updateStart(); });
  var sw = h('button', { class: 'sw' + (S.nd.plan ? ' on' : ''), type: 'button', onclick: function () { S.nd.plan = !S.nd.plan; sw.classList.toggle('on', S.nd.plan); } },
    h('span', { text: 'Plan first' }), h('span', { class: 'k' }));
  startBtn = h('button', { class: 'btn p', type: 'button', text: 'Start', onclick: function () {
    var b = startBtn; b.dataset.lock = '1'; updateStart();
    rpc('start', { project: S.nd.project, prompt: S.nd.text.trim(), plan: S.nd.plan, provider: S.nd.provider || undefined })
      .then(function () { S.nd.text = ''; S.nd.plan = false; S.nd.provider = null; go('#/'); })
      .catch(function (e) { toast(e.message || 'Failed to start'); })
      .then(function () { delete b.dataset.lock; updateStart(); });
  } });
  setTimeout(updateStart, 0);
  var agents = [];
  if ((S.agents || []).length > 1) {
    var row = h('div', { class: 'projs' });
    var fillAgents = function () {
      var cur = S.nd.provider || S.defAgent;
      row.replaceChildren.apply(row, S.agents.map(function (p) {
        return h('button', { class: 'chip' + (cur === p.id ? ' on' : ''), type: 'button', text: p.name, onclick: function () { S.nd.provider = p.id; fillAgents(); } });
      }));
    };
    fillAgents();
    agents = [h('div', { class: 'lbl', text: 'Agent' }), row];
  }
  return [h('div', { class: 'lbl', text: 'Project' }), flt, chips].concat(agents, [h('div', { class: 'lbl', text: 'Message' }), ta, sw, startBtn]);
}

/* ---------- thread ---------- */
async function openThread() {
  var t = S.thread; if (!t) return;
  try {
    var r = await rpc('open', { agent: t.id });
    if (S.thread !== t) return;
    addEntries(t, r.entries);
    t.total = r.total; t.hasMore = !!r.hasMore; t.meta = r.meta || t.meta; t.card = r.agent || t.card;
    t.loaded = true; t.stick = true; t.error = null;
  } catch (e) { if (S.thread === t) t.error = e.message; }
  schedule();
}
async function loadEarlier(btn) {
  var t = S.thread; if (!t) return;
  try {
    var r = await call('history', { agent: t.id, before: minI(t), limit: 80 }, btn);
    addEntries(t, r.entries); t.hasMore = !!r.hasMore; t.prepending = true;
    schedule();
  } catch (e) {}
}
function buildThread(t) {
  var strip = h('div', { id: 'strip' });
  var body = h('div', { id: 'tbody' });
  var pill = h('button', { class: 'pill', type: 'button', text: 'New messages ↓', onclick: function () { body.scrollTop = body.scrollHeight; pill.style.display = 'none'; } });
  pill.style.display = 'none';
  body.addEventListener('scroll', function () {
    if (body.scrollHeight - body.scrollTop - body.clientHeight < 140) pill.style.display = 'none';
  });
  var pinned = h('div', { id: 'pinned' });
  var key = 't:' + t.id;
  var ta = h('textarea', { rows: '1', placeholder: 'Message', enterkeyhint: 'enter' });
  ta.value = S.drafts[key] || '';
  var grow = function () { ta.style.height = 'auto'; ta.style.height = Math.min(140, ta.scrollHeight) + 'px'; };
  ta.addEventListener('input', function () { S.drafts[key] = ta.value; grow(); updateSend(); });
  var file = h('input', { type: 'file', accept: 'image/*', multiple: true, style: 'display:none' });
  file.addEventListener('change', async function () {
    var fs = Array.prototype.slice.call(file.files || []);
    file.value = '';
    for (var i = 0; i < fs.length && t.images.length < 4; i++) {
      try { t.images.push({ mime: 'image/jpeg', data: await downscale(fs[i]), name: fs[i].name }); }
      catch (e) { toast('Could not read image'); }
    }
    renderThumbs(t); updateSend();
  });
  var attach = h('button', { class: 'ic act', type: 'button', text: '📎', 'aria-label': 'Attach image', onclick: function () { file.click(); } });
  var stop = h('button', { class: 'stop act', type: 'button', text: 'Stop', onclick: function (e) { call('stop', { agent: t.id }, e.currentTarget).catch(function () {}); } });
  stop.style.display = 'none';
  var send = h('button', { class: 'send', type: 'button', text: 'Send', onclick: async function () {
    var text = ta.value.trim();
    if (!text && !t.images.length) return;
    var args = { agent: t.id, text: text };
    if (t.images.length) args.images = t.images.map(function (x) { return { mime: x.mime, data: x.data }; });
    try {
      await call('send', args, send);
      ta.value = ''; delete S.drafts[key]; t.images = []; grow(); renderThumbs(t); t.stick = true; updateSend();
    } catch (e) {}
  } });
  var thumbs = h('div', { class: 'thumbs' });
  var comp = h('div', { id: 'comp' }, thumbs, h('div', { class: 'inp' }, attach, ta, stop, send, file));
  var main = $('#main');
  main.replaceChildren(strip, body, pill, pinned, comp);
  t.dom = { strip: strip, body: body, pill: pill, pinned: pinned, comp: comp, ta: ta, send: send, stop: stop, thumbs: thumbs };
  setTimeout(grow, 0);
}
function renderThumbs(t) {
  var th = t.dom.thumbs;
  th.replaceChildren.apply(th, t.images.map(function (im, i) {
    return h('button', { class: 'chip', type: 'button', text: 'image ' + (i + 1) + ' ×', onclick: function () { t.images.splice(i, 1); renderThumbs(t); updateSend(); } });
  }));
}
function updateSend() {
  var t = S.thread;
  if (!t || !t.dom || !t.dom.send.isConnected) return;
  var empty = !t.dom.ta.value.trim() && !t.images.length;
  t.dom.send.disabled = offline() || empty || t.dom.send.dataset.lock === '1';
}
function downscale(file) {
  return new Promise(function (res, rej) {
    var url = URL.createObjectURL(file), img = new Image();
    img.onload = function () {
      var s = Math.min(1, 1600 / Math.max(img.width, img.height));
      var c = document.createElement('canvas');
      c.width = Math.max(1, Math.round(img.width * s)); c.height = Math.max(1, Math.round(img.height * s));
      var x = c.getContext('2d'); x.fillStyle = '#fff'; x.fillRect(0, 0, c.width, c.height); x.drawImage(img, 0, 0, c.width, c.height);
      URL.revokeObjectURL(url);
      res(c.toDataURL('image/jpeg', 0.85).split(',')[1]);
    };
    img.onerror = function () { URL.revokeObjectURL(url); rej(new Error('bad image')); };
    img.src = url;
  });
}
function renderThread() {
  var t = S.thread; if (!t) return;
  if (!t.dom || !t.dom.body.isConnected) buildThread(t);
  var d = t.dom, c = cardOf(t.id) || t.card || {}, mt = t.meta || {};
  var state = c.state || mt.state;
  d.stop.style.display = state === 'working' ? '' : 'none';
  applyConn();
  updateStrip(t);
  updatePinned(t, c, mt);
  updateBody(t);
}
function updateStrip(t) {
  var s = t.dom.strip, m = t.meta || {};
  var plan = m.plan || [], bg = m.background || [], sub = m.subagents || [];
  if (!plan.length && !bg.length && !sub.length) { s.style.display = 'none'; return; }
  s.style.display = '';
  var done = plan.filter(function (p) { return p.status === 'completed'; }).length;
  var parts = [];
  if (plan.length) parts.push('Plan ' + done + '/' + plan.length);
  if (bg.length) parts.push(bg.length + ' background');
  if (sub.length) parts.push(sub.length + ' subagent' + (sub.length > 1 ? 's' : ''));
  var kids = [h('button', { class: 'sh', type: 'button', onclick: function () { t.planOpen = !t.planOpen; updateStrip(t); } },
    h('span', { text: parts.join(' · ') }), h('span', { text: t.planOpen ? '▴' : '▾' }))];
  if (t.planOpen) {
    var b = h('div', { class: 'sb' });
    if (plan.length) { b.append(h('div', { class: 'g', text: 'Plan' })); plan.forEach(function (p) { b.append(h('div', { text: (p.status === 'completed' ? '☑ ' : p.status === 'in_progress' ? '▶ ' : '☐ ') + p.content })); }); }
    if (bg.length) { b.append(h('div', { class: 'g', text: 'Background' })); bg.forEach(function (p) { b.append(h('div', { text: p.title + ' · ' + p.state })); }); }
    if (sub.length) { b.append(h('div', { class: 'g', text: 'Subagents' })); sub.forEach(function (p) { b.append(h('div', { text: p.label + ' · ' + p.state })); }); }
    kids.push(b);
  }
  s.replaceChildren.apply(s, kids);
}
function updatePinned(t, c, mt) {
  var p = t.dom.pinned;
  var reqs = c.pendingRequests || (mt && mt.pendingRequests) || [];
  var sig = reqs.map(function (r) { return r.id; }).join(',') + '|' + (offline() ? 1 : 0);
  if (sig === t.pinSig) return;
  if (busy(p)) return;
  t.pinSig = sig;
  p.replaceChildren.apply(p, reqs.map(function (r) { return reqView({ id: t.id }, r, true); }));
}
function toolNode(e) {
  var tl = e.tool || {};
  var icons = { read: '▤', edit: '✎', execute: '❯', search: '⌕', fetch: '⇩', think: '…' };
  var stc = tl.status === 'failed' ? 'f' : tl.status === 'completed' ? 'c' : '';
  var stx = tl.status === 'failed' ? '✗' : tl.status === 'completed' ? '✓' : '…';
  var dt = h('div', { class: 'dt' });
  if (tl.command) dt.append(h('pre', { class: 'cmd', text: tl.command }));
  if (tl.description) dt.append(h('div', { text: tl.description }));
  if (tl.paths && tl.paths.length) dt.append(h('div', { text: tl.paths.join('\n'), style: 'white-space:pre-wrap;overflow-wrap:anywhere' }));
  (tl.diffs || []).forEach(function (df) {
    var box = h('div', { class: 'df' }, h('div', { class: 'p', text: df.path + '  +' + df.added + ' -' + df.removed }));
    (df.lines || []).forEach(function (l) { box.append(h('div', { class: 'ln ' + (l.t === '+' ? 'a' : l.t === '-' ? 'r' : ''), text: (l.t || ' ') + l.text })); });
    dt.append(box);
  });
  if (tl.output) dt.append(h('pre', { text: tl.output }));
  if (tl.exitCode != null) dt.append(h('div', { text: 'exit ' + tl.exitCode }));
  var n = h('div', { class: 'tool' + (S.expanded && S.expanded[e.id] ? ' open' : '') },
    h('button', { class: 'l', type: 'button', onclick: function () {
      S.expanded = S.expanded || {}; S.expanded[e.id] = !S.expanded[e.id]; n.classList.toggle('open', !!S.expanded[e.id]);
    } }, h('span', { text: icons[tl.kind] || '•' }), h('span', { class: 'tl', text: tl.title || e.text || 'tool' }), h('span', { class: 'st ' + stc, text: stx })), dt);
  return n;
}
function entryNode(e) {
  switch (e.kind) {
    case 'user': return h('div', { class: 'msg u', text: e.text || '' });
    case 'agent': { var m = h('div', { class: 'msg a' }); m.innerHTML = md(e.text); return m; }
    case 'thought': {
      var x = h('div', { class: 'x', text: e.text || '' }); x.style.display = 'none';
      var k = 'th' + e.id;
      if (S.expanded && S.expanded[k]) x.style.display = '';
      return h('button', { class: 'th', type: 'button', onclick: function () { S.expanded = S.expanded || {}; S.expanded[k] = !S.expanded[k]; x.style.display = S.expanded[k] ? '' : 'none'; } }, 'Thinking…', x);
    }
    case 'tool': return toolNode(e);
    case 'turnEnd': return h('div', { class: 'turn' });
    case 'error': return h('div', { class: 'note e', text: e.text || 'Error' });
    default: return h('div', { class: 'note', text: e.text || e.kind || '' });
  }
}
function updateBody(t) {
  var b = t.dom.body;
  var sorted = Array.from(t.entries.values()).sort(function (a, c) { return a.i - c.i; });
  var near = b.scrollHeight - b.scrollTop - b.clientHeight < 140;
  var prevH = b.scrollHeight, prevTop = b.scrollTop;
  var maxI = sorted.length ? sorted[sorted.length - 1].i : -1;
  var nodes = [];
  if (t.error) nodes.push(h('div', { class: 'note e', text: t.error }));
  if (!t.loaded && !t.error) nodes.push(h('div', { class: 'note', text: S.authed ? 'Loading…' : 'Waiting for connection…' }));
  if (t.hasMore && sorted.length) nodes.push(h('button', { class: 'earlier act', type: 'button', text: 'Load earlier', onclick: function (ev) { loadEarlier(ev.currentTarget); } }));
  sorted.forEach(function (e) { try { nodes.push(entryNode(e)); } catch (err) { console.error(err); } });
  b.replaceChildren.apply(b, nodes);
  applyConn();
  if (t.prepending) { b.scrollTop = prevTop + (b.scrollHeight - prevH); t.prepending = false; }
  else if (t.stick || near) { b.scrollTop = b.scrollHeight; t.stick = false; t.dom.pill.style.display = 'none'; }
  else {
    b.scrollTop = prevTop;
    if (maxI > t.lastMax) t.dom.pill.style.display = '';
  }
  t.lastMax = maxI;
}

/* ---------- sheets ---------- */
function openSheet(nodes) {
  var ov = $('#ov');
  var sheet = h('div', { class: 'sheet' }, h('div', { class: 'grab' }), nodes);
  ov.replaceChildren(h('div', { class: 'scrim', onclick: closeSheet }), sheet);
  ov.className = 'on';
}
function closeSheet() { var ov = $('#ov'); ov.className = ''; ov.replaceChildren(); }
function settingsSheet() {
  openSheet([
    h('div', { class: 'kv' }, h('span', { text: 'Mac' }), h('span', { text: S.host || 'unknown' })),
    h('div', { class: 'kv' }, h('span', { text: 'This device' }), h('span', { text: S.device || 'unnamed' })),
    h('div', { class: 'kv' }, h('span', { text: 'Protocol' }), h('span', { text: String(PROTOCOL) })),
    h('button', { class: 'item d', type: 'button', text: 'Forget this Mac', onclick: function () {
      confirmSheet('Forget this Mac? You will need to pair again.', 'Forget', function () {
        localStorage.removeItem('dashy.token'); localStorage.removeItem('dashy.device'); localStorage.removeItem('dashy.host');
        S.device = ''; S.host = ''; S.agents = []; S.authed = false; S.pair.need = true; S.thread = null;
        clearTimeout(rtimer);
        if (ws) { try { ws.close(); } catch (e) {} }
        history.replaceState(null, '', location.pathname + location.search + '#/');
        S.route = { v: 'home' };
        closeSheet(); setConn('down'); render();
      });
    } }),
    h('button', { class: 'item', type: 'button', text: 'Close', onclick: closeSheet })
  ]);
}
function confirmSheet(msg, label, fn) {
  openSheet([h('div', { class: 'q', style: 'font-weight:600;padding:4px', text: msg }),
    h('button', { class: 'item d', type: 'button', text: label, onclick: function () { closeSheet(); fn(); } }),
    h('button', { class: 'item', type: 'button', text: 'Cancel', onclick: closeSheet })]);
}
function overflowSheet() {
  var t = S.thread; if (!t) return;
  var c = cardOf(t.id) || t.card || {};
  var item = function (txt, cls, fn) { var b = h('button', { class: 'item act ' + cls, type: 'button', text: txt, onclick: fn }); b.disabled = offline(); return b; };
  openSheet([
    item(c.bookmarked ? 'Remove bookmark' : 'Bookmark', '', function () { closeSheet(); call('bookmark', { agent: t.id, on: !c.bookmarked }).catch(function () {}); }),
    item('Fork', '', function () { closeSheet(); call('fork', { agent: t.id }).then(function (r) { if (r.agent) go('#/a/' + encodeURIComponent(r.agent.id)); }).catch(function () {}); }),
    item('Archive', 'd', function () { confirmSheet('Archive this agent?', 'Archive', function () { call('archive', { agent: t.id }).then(function () { go('#/'); }).catch(function () {}); }); }),
    h('button', { class: 'item', type: 'button', text: 'Close', onclick: closeSheet })
  ]);
}

/* ---------- init ---------- */
(function init() {
  S.pushed = false;
  window.addEventListener('hashchange', function () { S.pushed = true; });
  var token = localStorage.getItem('dashy.token');
  var hasCode = /pair=([^&]+)/.test(location.hash);
  if (!token && !hasCode) S.pair.need = true;
  S.route = routeOf();
  if (S.route.v === 'thread') S.thread = { id: S.route.id, entries: new Map(), total: 0, hasMore: false, meta: null, card: null, stick: true, images: [], lastMax: -1, planOpen: false };
  setConn(S.pair.need ? 'down' : 'retry');
  render();
  connect();
})();
</script>
</body></html>
"""#
}
