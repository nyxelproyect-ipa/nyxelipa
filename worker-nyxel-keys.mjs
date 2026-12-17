// Nyxel · servidor de licencias (key + UDID aprobado), panel, vendedores y API.
const KP = 'dz_key:', UP = 'udid:', VP = 'vendor:', TP = 'trash:', AP = 'apitok:';
const CFG = 'cfg:app', APW = 'cfg:adminpw', LOGP = 'log:', REPP = 'rep:', RLP = 'rl:', BKP = 'backup:', MODES_KEY = 'cfg:modes';
const ALPH = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const enc = new TextEncoder();
const MAXTS = 9999999999999, HOUR = 3600e3, DAY = 86400e3;
const RE_KEY = /^[A-Z0-9-]{4,40}$/, RE_UDID = /^[0-9A-F-]{24,40}$/, RE_USER = /^[a-z0-9_]{3,20}$/;

const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const clip = (s, n) => String(s ?? '').slice(0, n);
const now = () => Date.now();
const json = (o, s = 200, h = {}) => new Response(JSON.stringify(o), { status: s, headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', ...h } });
const fail = (code, message, s = 403, extra = {}) => json({ success: false, error_code: code, message, ...extra }, s);
const redirect = (loc, headers = {}) => new Response(null, { status: 303, headers: { location: loc, ...headers } });
const rev = () => String(MAXTS - now()).padStart(13, '0') + ':' + rand(4);
const normKey = s => String(s ?? '').trim().toUpperCase();
const normUdid = s => String(s ?? '').trim().toUpperCase().replace(/\s/g, '');

function rand(n) {
  const b = crypto.getRandomValues(new Uint8Array(n));
  let s = '';
  for (const x of b) s += ALPH[x % ALPH.length];
  return s;
}
const newKey = () => `NX-${rand(4)}-${rand(4)}`;
const b64url = u8 => btoa(String.fromCharCode(...u8)).replace(/[+/=]/g, c => ({ '+': '-', '/': '_', '=': '' }[c]));
async function hmac(secret, msg) {
  const k = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  return b64url(new Uint8Array(await crypto.subtle.sign('HMAC', k, enc.encode(msg))));
}
async function sha256hex(s) {
  const d = new Uint8Array(await crypto.subtle.digest('SHA-256', enc.encode(s)));
  return [...d].map(x => x.toString(16).padStart(2, '0')).join('');
}

// ---------- Firma de dispositivo (Secure Enclave, ECDSA P-256) ----------
// El cliente firma  `ts|path|sha256hex(body)`  con una clave P-256 que vive en el
// Secure Enclave (no exportable). Aquí verificamos esa firma con su clave pública
// (formato X9.63 de 65 bytes). Esto ancla cada request a un dispositivo físico real
// y hace que la decisión de servir dependa del servidor, no de un booleano local.
const SIG_WINDOW_MS = 120000; // ventana anti-replay (±2 min de desfase de reloj)

function b64ToU8(s) {
  const bin = atob(String(s || ''));
  const u = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) u[i] = bin.charCodeAt(i);
  return u;
}

// Firma ECDSA DER (SEQUENCE{INTEGER r, INTEGER s}) → raw r||s de 64 bytes (lo que
// espera WebCrypto para P-256). Devuelve null si el DER es inválido.
function ecdsaDerToRaw(der) {
  let i = 0;
  if (der[i++] !== 0x30) return null;
  let seqLen = der[i++];
  if (seqLen & 0x80) { let n = seqLen & 0x7f; seqLen = 0; while (n--) seqLen = (seqLen << 8) | der[i++]; }
  const readInt = () => {
    if (der[i++] !== 0x02) return null;
    let len = der[i++];
    if (len & 0x80) { let n = len & 0x7f; len = 0; while (n--) len = (len << 8) | der[i++]; }
    let v = der.slice(i, i + len); i += len;
    while (v.length > 1 && v[0] === 0x00) v = v.slice(1);
    return v;
  };
  const r = readInt(); if (!r || r.length > 32) return null;
  const s = readInt(); if (!s || s.length > 32) return null;
  const out = new Uint8Array(64);
  out.set(r, 32 - r.length);
  out.set(s, 64 - s.length);
  return out;
}

async function ecdsaVerify(pubB64, sigB64, messageStr) {
  try {
    const pub = b64ToU8(pubB64);
    if (pub.length !== 65 || pub[0] !== 0x04) return false; // X9.63 sin comprimir
    const raw = ecdsaDerToRaw(b64ToU8(sigB64));
    if (!raw) return false;
    const key = await crypto.subtle.importKey('raw', pub, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify']);
    return await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, key, raw, enc.encode(messageStr));
  } catch { return false; }
}

// Verifica la firma de dispositivo de una request.
// Devuelve { status, pub } donde status ∈ 'none' (no vino firmada) | 'bad'
// (cabeceras incompletas o firma inválida) | 'stale' (fuera de ventana, posible
// replay) | 'ok' (válida; `pub` es la clave pública del dispositivo).
async function checkDeviceSig(req, rawBody, pathname) {
  const pub = req.headers.get('x-nx-pk');
  const sig = req.headers.get('x-nx-sig');
  const ts  = req.headers.get('x-nx-ts');
  if (!pub && !sig && !ts) return { status: 'none' };
  if (!pub || !sig || !ts) return { status: 'bad' };
  const tsn = parseInt(ts, 10);
  if (!Number.isFinite(tsn) || Math.abs(now() - tsn) > SIG_WINDOW_MS) return { status: 'stale' };
  const message = `${ts}|${pathname}|${await sha256hex(rawBody)}`;
  return (await ecdsaVerify(pub, sig, message)) ? { status: 'ok', pub } : { status: 'bad' };
}

// Interruptor de activación gradual: por variable de entorno (wrangler) o por
// config (panel). Mientras esté en false, las firmas se validan y vinculan pero
// NO se exigen → despliegas los clientes firmados, miras telemetría, y luego
// lo enciendes sin dejar a nadie fuera.
const sigRequired = (env, cfg) => env.REQUIRE_DEVICE_SIG === '1' || !!(cfg && cfg.security && cfg.security.requireSig);

// ---------- Tiempo: duración, periodos congelados y vencimiento ----------
const durSec = r => r.durationSeconds || (r.days || 0) * 86400;
const isOpen = p => p[1] == null;
function keyPeriods(r, t) {
  const p = Array.isArray(r.pauses) ? r.pauses.map(x => [x[0], x[1] ?? null]) : [];
  if (r.paused && !p.some(isOpen)) p.push([r.pausedAt || t, null]);
  return p;
}
function allPeriods(r, ctx) {
  const p = keyPeriods(r, ctx.t);
  for (const f of ctx.cfg.freezes || []) p.push([f.from, f.to ?? null]);
  const v = r.vendor && ctx.vendors[r.vendor];
  if (v) for (const f of v.freezes || []) p.push([Math.max(f.from, r.vendorSince || 0), f.to ?? null]);
  return p;
}
function expiryWith(r, periods, t) {
  const d = durSec(r);
  if (!d || !r.activated) return null;
  let end = r.activated + d * 1000;
  const ps = periods.map(([a, b]) => [a, Math.min(b ?? t, t)]).filter(([a, b]) => b > a).sort((x, y) => x[0] - y[0]);
  const m = [];
  for (const p of ps) {
    const last = m[m.length - 1];
    if (last && p[0] <= last[1]) last[1] = Math.max(last[1], p[1]); else m.push([p[0], p[1]]);
  }
  for (const [a, b] of m) {
    const s = Math.max(a, r.activated);
    if (s >= end) break;
    if (b <= s) continue;
    end += b - s;
  }
  return end;
}
const expiresAt = (r, ctx) => expiryWith(r, allPeriods(r, ctx), ctx.t);
function remainingSec(r, ctx) {
  const d = durSec(r);
  if (!d) return null;
  if (!r.activated) return d;
  return Math.max(0, Math.floor((expiresAt(r, ctx) - ctx.t) / 1000));
}
const vendorPaused = (r, ctx) => !!(r.vendor && ctx.vendors[r.vendor]?.paused);
function keyState(r, ctx) {
  const e = expiresAt(r, ctx);
  if (e && e <= ctx.t) return 'expired';
  if (r.paused || vendorPaused(r, ctx)) return 'paused';
  return r.activated ? 'active' : 'unused';
}
function pushPause(list, t) { const l = Array.isArray(list) ? list : []; if (!l.some(isOpen)) l.push([t, null]); return l.slice(-500); }
function closePause(list, t) { const l = Array.isArray(list) ? list : []; for (const p of l) if (isOpen(p)) p[1] = t; return l; }
function startFreeze(holder, why, t) {
  holder.freezes = (holder.freezes || []).filter(f => f.to == null || f.to > t - 3700 * DAY).slice(-500);
  if (!holder.freezes.some(f => f.why === why && f.to == null)) holder.freezes.push({ from: t, to: null, why });
}
function endFreeze(holder, why, t) { for (const f of holder.freezes || []) if (f.why === why && f.to == null) f.to = t; }

function addHist(r, who, what, t = now()) { r.hist = [...(Array.isArray(r.hist) ? r.hist : []), [t, clip(who, 40), clip(what, 140)]].slice(-50); }
function bakeVendor(r, ctx, t) {
  const v = r.vendor && ctx.vendors[r.vendor];
  r.pauses = keyPeriods(r, t);
  if (v) for (const f of v.freezes || []) { const a = Math.max(f.from, r.vendorSince || 0), b = Math.min(f.to ?? t, t); if (b > a) r.pauses.push([a, b]); }
}

function fmtDur(sec) {
  if (sec == null) return '∞';
  if (sec <= 0) return '0m';
  const d = Math.floor(sec / 86400), h = Math.floor(sec % 86400 / 3600), m = Math.floor(sec % 3600 / 60);
  return d ? `${d}d ${h}h` : h ? `${h}h ${m}m` : `${m}m`;
}
function planLabel(sec) {
  if (!sec) return 'Permanente';
  const d = sec / 86400;
  if (d < 1) return `${Math.max(1, Math.round(sec / 3600))} horas`;
  if (d <= 1) return 'Día';
  if (d <= 7) return 'Semana';
  if (d <= 15) return 'Quincena';
  if (d <= 31) return 'Mes';
  return `${Math.round(d)} días`;
}
const fmtDate = ms => ms ? new Date(ms).toLocaleString('es-MX', { timeZone: 'America/Mexico_City', dateStyle: 'short', timeStyle: 'short' }) : '—';
const mask = k => k.length > 6 ? k.slice(0, 3) + '•'.repeat(Math.max(3, k.length - 7)) + k.slice(-4) : k;
const money = n => '$' + (Math.round((n || 0) * 100) / 100).toLocaleString('es-MX');

// ---------- KV ----------
async function getJSON(env, k) { const v = await env.KEYS.get(k); if (!v) return null; try { return JSON.parse(v); } catch { return null; } }
const putJSON = (env, k, v, o) => env.KEYS.put(k, JSON.stringify(v), o);
const CFG_DEFAULT = () => ({ whatsapp: '', notice: { on: false }, maintenance: { on: false, msg: '' }, pauseAll: { on: false }, freezes: [], security: { requireSig: false } });
async function getCfg(env) {
  const c = (await getJSON(env, CFG)) || {};
  const d = CFG_DEFAULT();
  return { ...d, ...c, maintenance: { ...d.maintenance, ...(c.maintenance || {}) }, pauseAll: { ...d.pauseAll, ...(c.pauseAll || {}) }, security: { ...d.security, ...(c.security || {}) } };
}
const putCfg = (env, c) => putJSON(env, CFG, c);
async function putUdid(env, udid, u) {
  await putJSON(env, UP + udid, u, { metadata: { s: u.status, k: u.key || '', m: clip(u.model, 30), c: u.created || 0, l: u.lastSeen || 0 } });
}
async function ev(env, type, detail) {
  await putJSON(env, LOGP + rev(), { type, detail: clip(detail, 300), ts: now() }, { expirationTtl: 15 * 86400, metadata: { y: type, t: now() } });
}
async function hit(env, id, limit, win) {
  const k = RLP + id, c = parseInt(await env.KEYS.get(k) || '0', 10) + 1;
  if (c > limit) return false;
  await env.KEYS.put(k, String(c), { expirationTtl: win });
  return true;
}
async function listAll(env, prefix, max = 10000) {
  const out = []; let cursor;
  do {
    const r = await env.KEYS.list({ prefix, cursor, limit: 1000 });
    out.push(...r.keys); cursor = r.list_complete ? null : r.cursor;
  } while (cursor && out.length < max);
  return out;
}
async function getMany(env, names) {
  const res = [];
  for (let i = 0; i < names.length; i += 40) res.push(...await Promise.all(names.slice(i, i + 40).map(n => getJSON(env, n))));
  return res;
}
async function loadVendors(env) {
  const names = (await listAll(env, VP)).map(k => k.name);
  const vals = await getMany(env, names);
  const m = {};
  names.forEach((n, i) => { if (vals[i]) m[n.slice(VP.length)] = vals[i]; });
  return m;
}
async function loadCtx(env) { return { cfg: await getCfg(env), vendors: await loadVendors(env), t: now() }; }
async function loadKeys(env) {
  const names = (await listAll(env, KP)).map(k => k.name);
  const vals = await getMany(env, names);
  return names.map((n, i) => ({ key: n.slice(KP.length), r: vals[i] })).filter(x => x.r);
}
const ENV_LABEL = { ff: 'Free Fire', ffmax: 'Free Fire MAX' };
const normEnv = v => ({ ff: 'ff', normal: 'ff', freefire: 'ff', ffmax: 'ffmax', max: 'ffmax', freefiremax: 'ffmax' })[String(v || '').toLowerCase().replace(/[^a-z]/g, '')] || '';
const GAME_ST = { online: 'EN LÍNEA', update: 'ACTUALIZANDO', down: 'FUERA DE SERVICIO' };
function gameOf(cfg) { const g = cfg.game || {}, st = GAME_ST[g.status] ? g.status : 'online'; return { ob: g.ob || '', version: g.version || '', game_app_version: g.appVersion || '', status: st, status_label: GAME_ST[st] }; }
function appOf(cfg) { const a = cfg.app || {}; return { min_build: a.minBuild || 0, latest: a.latest || '', update_url: a.url || '', message: a.msg || '' }; }
function needsUpdate(cfg, build) { const m = +(cfg.app?.minBuild) || 0, b = parseInt(build, 10); return m > 0 && !(b >= m); }

function noticeOf(cfg) {
  const n = cfg.notice || {};
  return n.on ? { id: n.id, title: n.title || '', body: n.body || '', level: n.level || 'info' } : null;
}
function makeKeyRecord(k, secs, o = {}) {
  return {
    key: k, days: Math.floor(secs / 86400), durationSeconds: secs, created: now(), activated: 0, hwid: '', udid: '', paused: false,
    note: clip(o.note, 80), client: clip(o.client, 80), base: secs, vendor: clip(o.vendor, 40), device: {}, uses: 0, trial: !!o.trial, price: Math.max(0, +o.price || 0),
    soldBy: o.soldBy || o.vendor || 'admin', keyType: 'v2', ...(o.extra || {}),
    hist: [[now(), clip(o.soldBy || o.vendor || 'admin', 40), `Creada · ${secs ? fmtDur(secs) : 'permanente'}`]]
  };
}
async function createKeys(env, count, secs, o) {
  const out = [];
  for (let i = 0; i < count; i++) {
    let k = o.name; if (!k) do { k = newKey(); } while (await env.KEYS.get(KP + k) || await env.KEYS.get(TP + k));
    await putJSON(env, KP + k, makeKeyRecord(k, secs, o));
    out.push(k);
  }
  return out;
}

// ---------- API de la app ----------
async function apiLogin(req, env, ctxw) {
  const ip = req.headers.get('cf-connecting-ip') || '0';
  const rawBody = await req.text();
  let b; try { b = JSON.parse(rawBody); } catch { return fail('BAD_REQUEST', 'Solicitud inválida', 400); }
  const sig = await checkDeviceSig(req, rawBody, new URL(req.url).pathname);
  const key = normKey(b.key), udid = normUdid(b.udid);
  if (!RE_KEY.test(key)) return fail('KEY_INVALID', 'Key no válida', 400);
  if (!RE_UDID.test(udid)) return fail('UDID_INVALID', 'UDID no válido', 400);
  const cfg = await getCfg(env);
  const mustSign = sigRequired(env, cfg);
  if (mustSign && sig.status !== 'ok') {
    await ev(env, 'sig', `login sin firma válida (${sig.status}) · ${key} · ${ip}`);
    return fail('SIGNATURE_REQUIRED', 'Este dispositivo no pudo firmar la solicitud de forma segura. Reinstala Nyxel.', 401, { sig_status: sig.status });
  }
  if (cfg.maintenance.on) return fail('MAINTENANCE', cfg.maintenance.msg || 'Servidor en mantenimiento. Tu tiempo no corre mientras tanto.', 503);
  if (needsUpdate(cfg, b.build)) return fail('UPDATE_REQUIRED', cfg.app.msg || 'Hay una nueva versión de Nyxel. Actualiza para seguir usándola.', 426, { update_url: cfg.app.url || '', latest: cfg.app.latest || '' });

  const rec = await getJSON(env, KP + key);
  if (!rec) {
    if (!await hit(env, 'k:' + ip, 30, 600)) return fail('RATE_LIMIT', 'Demasiados intentos. Espera unos minutos.', 429);
    return fail('KEY_NOT_FOUND', 'Key no válida', 404);
  }
  const vend = rec.vendor ? await getJSON(env, VP + rec.vendor) : null;
  const ctx = { cfg, vendors: vend ? { [rec.vendor]: vend } : {}, t: now() };
  const st = keyState(rec, ctx);
  if (st === 'expired') return fail('KEY_EXPIRED', 'Tu key ya venció');
  if (cfg.pauseAll.on) return fail('KEY_PAUSED', 'Las keys están pausadas por un momento. Tu tiempo no corre.');
  if (st === 'paused') return fail('KEY_PAUSED', 'Key pausada. Tu tiempo no corre. Contacta a soporte.');
  const t = ctx.t;
  let u = await getJSON(env, UP + udid);
  if (u?.status === 'blocked') return fail('UDID_BLOCKED', 'Este dispositivo está bloqueado', 403, { udid_status: 'blocked' });
  if (rec.udid && rec.udid !== udid) {
    const sh = rec.shared || {};
    if (sh.u !== udid || t - (sh.t || 0) > HOUR) {
      const nuevo = sh.u !== udid;
      rec.shared = { n: (sh.n || 0) + 1, u: udid, t };
      addHist(rec, 'app', `Intentaron usarla en otro iPhone · ${udid.slice(0, 8)}…`, t);
      await putJSON(env, KP + key, rec);
      if (nuevo) await ev(env, 'compartida', `${key} · intento desde ${udid} (vinculada a ${rec.udid})`);
    }
    return fail('KEY_OTHER_DEVICE', 'Esta key ya está vinculada a otro dispositivo');
  }

  // Vinculación de la clave del Secure Enclave. La clave privada no sale del chip,
  // así que esto ata la licencia a ESTE dispositivo de forma que no se puede clonar
  // ni mover —y, a diferencia del UDID (un string que el cliente manda), no se puede
  // falsificar—. Llegados aquí, el UDID ya coincide con el vinculado (o la key está
  // libre), porque el candado KEY_OTHER_DEVICE va antes.
  //
  // IMPORTANTE: NO se re-vincula en caliente. Si cambia la clave de hardware
  // (reinstalación o equipo nuevo) el admin tiene que reiniciar el candado
  // (desvincular la key). Si re-vinculáramos solo por coincidir el UDID, alguien
  // que conozca el UDID podría secuestrar la licencia.
  let sePubChanged = false;
  if (sig.status === 'ok') {
    if (!rec.sePub) {
      rec.sePub = sig.pub; sePubChanged = true;   // primera vinculación (key nueva o migración)
    } else if (rec.sePub !== sig.pub && mustSign) {
      await ev(env, 'sig', `clave de dispositivo distinta · ${key} · ${udid.slice(0, 8)}…`);
      return fail('DEVICE_CHANGED', 'Reinstalaste o cambiaste de equipo. Pide a soporte que reinicie el candado de tu key.', 403, { udid_status: u?.status });
    }
  }

  const info = { model: clip(b.model, 40), ios: clip(b.ios, 20), build: clip(b.build, 20) };
  const hwid = clip(String(b.hwid ?? '').replace(/[^A-Za-z0-9-]/g, ''), 64);
  if (!u) {
    u = { status: 'pending', created: t, lastSeen: t, key, ...info };
    await putUdid(env, udid, u);
    await ev(env, 'udid_nuevo', `${udid} · ${key} · ${info.model}`);
  } else if (u.status === 'rejected') {
    return fail('UDID_REJECTED', 'Tu dispositivo no fue aprobado', 403, { udid_status: 'rejected' });
  } else if (u.status !== 'approved') {
    if (t - (u.lastSeen || 0) > HOUR || u.key !== key) { u.lastSeen = t; u.key = key; Object.assign(u, info); await putUdid(env, udid, u); }
  }
  const udidApproved = u.status === 'approved';

  const genv = normEnv(b.game_env), envChange = !!genv && genv !== rec.device?.env;
  if (envChange) rec.device = { ...(rec.device || {}), env: genv };
  const first = !rec.activated, bind = !rec.udid;
  if (first || bind || envChange || sePubChanged || t - (rec.lastSeen || 0) > 10 * 60e3) {
    if (first) rec.activated = t;
    if (bind) rec.udid = udid;
    if (first || bind) addHist(rec, 'app', `${first ? 'Activada' : 'Vinculada'} en ${info.model || 'iPhone'} · ${udid.slice(0, 8)}…`, t);
    rec.uses = (rec.uses || 0) + 1;
    rec.lastSeen = t;
    rec.device = { ...(rec.device || {}), ...info, ...(hwid ? { hwid } : {}) };
    await putJSON(env, KP + key, rec);
    if (first) await ev(env, 'key_activada', `${key} · ${udid}`);
  }
  if (t - (u.lastSeen || 0) > HOUR || u.key !== key) { u.lastSeen = t; u.key = key; Object.assign(u, info); await putUdid(env, udid, u); }

  const d = durSec(rec), exp = expiresAt(rec, ctx);
  const [files, modes] = await Promise.all([fileClientList(env), getModes(env)]);
  return json({
    success: true, message: udidApproved ? 'ok' : 'Dispositivo pendiente de aprobación',
    data: {
      key_masked: mask(key), plan: planLabel(d), trial: !!rec.trial,
      activated_at: rec.activated, duration_seconds: d || null, expires_at: exp,
      remaining_seconds: remainingSec(rec, ctx), udid_status: u.status, server_time: t,
      notice: noticeOf(cfg), whatsapp: cfg.whatsapp || '',
      game_env: rec.device?.env || null, game: gameOf(cfg), app: appOf(cfg),
      files, modes: modesForClient(modes, files)
    }
  });
}

async function apiLogs(req, env) {
  let b; try { b = await req.json(); } catch { return fail('BAD_REQUEST', 'Solicitud inválida', 400); }
  const key = normKey(b.key), udid = normUdid(b.udid), text = clip(b.text, 20000);
  if (!text) return fail('EMPTY', 'Sin logs', 400);
  if (!RE_KEY.test(key) || !RE_UDID.test(udid)) return fail('UNAUTHORIZED', 'No autorizado', 401);
  const rec = await getJSON(env, KP + key), u = await getJSON(env, UP + udid);
  if (!rec || !u || u.status !== 'approved') return fail('UNAUTHORIZED', 'No autorizado', 401);
  const ip = req.headers.get('cf-connecting-ip') || '0';
  if (!await hit(env, 'l:' + ip, 10, 3600)) return fail('RATE_LIMIT', 'Ya enviaste varios reportes. Intenta más tarde.', 429);
  await putJSON(env, REPP + rev(), { key, udid, text, ts: now(), model: u.model || '' }, { expirationTtl: 30 * 86400, metadata: { k: key, u: udid, n: text.length, t: now() } });
  await ev(env, 'reporte', `${key} · ${text.length} caracteres`);
  return json({ success: true, message: 'Reporte enviado' });
}

async function apiConfig(env) {
  const cfg = await getCfg(env);
  const [files, modes] = await Promise.all([fileClientList(env), getModes(env)]);
  return json({ success: true, data: { notice: noticeOf(cfg), whatsapp: cfg.whatsapp || '', maintenance: cfg.maintenance.on ? (cfg.maintenance.msg || 'Mantenimiento') : null, keys_paused: !!cfg.pauseAll.on, game: gameOf(cfg), app: appOf(cfg), files, modes: modesForClient(modes, files) } });
}
async function apiFile(req, env, id) {
  const rawBody = await req.text();
  let b; try { b = JSON.parse(rawBody); } catch { return fail('BAD_REQUEST', 'Solicitud inválida', 400); }
  const sig = await checkDeviceSig(req, rawBody, new URL(req.url).pathname);
  const key = normKey(b.key), udid = normUdid(b.udid);
  if (!RE_KEY.test(key) || !RE_UDID.test(udid)) return fail('UNAUTHORIZED', 'No autorizado', 401);
  if (!await hit(env, 'file:' + key, 120, 60)) return fail('RATE_LIMIT', 'Demasiadas descargas; intenta de nuevo en un momento.', 429);
  const rec = await getJSON(env, KP + key), u = await getJSON(env, UP + udid);
  if (!rec || !u || u.status === 'blocked' || u.status === 'rejected') return fail('UNAUTHORIZED', 'Key o dispositivo no autorizado', 401);
  const cfg = await getCfg(env);
  // El payload inyectable solo se sirve a un dispositivo firmado y vinculado.
  if (sigRequired(env, cfg)) {
    if (sig.status !== 'ok') return fail('SIGNATURE_REQUIRED', 'Solicitud sin firma de dispositivo válida', 401, { sig_status: sig.status });
    if (rec.sePub && rec.sePub !== sig.pub) return fail('DEVICE_MISMATCH', 'Archivo vinculado al Secure Enclave de otro dispositivo', 403);
  }
  if (cfg.maintenance.on) return fail('MAINTENANCE', cfg.maintenance.msg || 'Servidor en mantenimiento', 503);
  if (cfg.pauseAll.on) return fail('KEY_PAUSED', 'Las keys están pausadas', 403);
  const vendor = rec.vendor ? await getJSON(env, VP + rec.vendor) : null;
  const ctx = { cfg, vendors: vendor ? { [rec.vendor]: vendor } : {}, t: now() };
  const state = keyState(rec, ctx);
  if (state === 'expired') return fail('KEY_EXPIRED', 'Tu key ya venció', 403);
  if (state !== 'active') return fail('KEY_PAUSED', 'La key no está activa', 403);
  const reqId = String(id || '').toLowerCase();
  let file = await getManagedFile(env, reqId);
  if (!file) file = await resolveFileByModeId(env, reqId);
  if (!file || file.enabled === false) return fail('FILE_NOT_FOUND', 'Recurso no encontrado', 404);
  let bytes, replaces, mime, name;
  if (file.slots) {
    const slotKey = reqId.endsWith('-ff') ? 'ff' : 'ffmax';
    const slot = file.slots[slotKey];
    if (!slot || !slot.replaces) return fail('FILE_NOT_FOUND', 'Recurso no encontrado para este juego', 404);
    replaces = slot.replaces;
    mime = slot.mime || file.mime || 'application/octet-stream';
    name = slot.name || file.name || reqId;
    const slotData = await getJSON(env, `fileslot:${file.id}:${slotKey}`);
    if (!slotData || !slotData.content) return fail('FILE_NOT_FOUND', 'Contenido no disponible', 404);
    bytes = fileFromB64(slotData.content);
  } else {
    if (!file.ipaLabel || !file.replaces) return fail('FILE_NOT_FOUND', 'Recurso no encontrado', 404);
    replaces = file.replaces;
    mime = file.mime;
    name = file.name;
    bytes = fileFromB64(file.content);
  }
  const asciiName = safeFileName(name).replace(/[^\x20-\x7e]/g, '_').replace(/["\\]/g, '_');
  const encodedName = encodeURIComponent(safeFileName(name)).replace(/[!'()*]/g, c => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  return new Response(bytes, { headers: { 'content-type': safeFileMime(mime), 'content-length': String(bytes.length), 'content-disposition': `attachment; filename="${asciiName}"; filename*=UTF-8''${encodedName}`, 'cache-control': 'private, no-store', 'x-content-type-options': 'nosniff', 'x-nyxel-replace-target': encodeURIComponent(replaces) } });
}

// ---------- API con token (bots, dispensador) ----------
async function apiTokenAuth(req, env) {
  const m = (req.headers.get('authorization') || '').match(/^Bearer\s+(nxk_[A-Za-z0-9_-]{20,80})$/);
  if (!m) return null;
  const id = await sha256hex(m[1]);
  const tok = await getJSON(env, AP + id);
  if (!tok || tok.revoked) return null;
  if (now() - (tok.last || 0) > 10 * 60e3) { tok.last = now(); await putJSON(env, AP + id, tok); }
  return { id, ...tok };
}
function keyInfo(key, r, ctx) {
  return { key, state: keyState(r, ctx), plan: planLabel(durSec(r)), duration_seconds: durSec(r) || null, remaining_seconds: remainingSec(r, ctx), activated_at: r.activated || null, expires_at: expiresAt(r, ctx), device_bound: !!r.udid, paused: !!r.paused, trial: !!r.trial, vendor: r.vendor || '', note: r.note || '', client: r.client || '', created: r.created || null };
}
async function apiKeys(req, env, p) {
  const tok = await apiTokenAuth(req, env);
  if (!tok) return fail('UNAUTHORIZED', 'Token inválido', 401);
  if (!await hit(env, 'tok:' + tok.id.slice(0, 16), 300, 600)) return fail('RATE_LIMIT', 'Demasiadas solicitudes', 429);
  const perm = tok.perms || {};
  const ctx = await loadCtx(env);
  if (tok.vendor && !ctx.vendors[tok.vendor]?.hash) return fail('FORBIDDEN', 'La cuenta del vendedor de este token ya no existe');
  if (p === '/api/v1/keys' && req.method === 'POST') {
    if (!perm.create) return fail('FORBIDDEN', 'Este token no puede crear keys');
    let b; try { b = await req.json(); } catch { return fail('BAD_REQUEST', 'JSON inválido', 400); }
    let count = Math.min(50, Math.max(1, parseInt(b.count, 10) || 1));
    const secs = b.permanent ? 0 : Math.round((+b.days || 0) * 86400 + (+b.hours || 0) * 3600);
    if (!b.permanent && (secs < 3600 || secs > 3650 * 86400)) return fail('BAD_DURATION', 'Pon days u hours (mínimo 1 hora) o permanent: true', 400);
    let vend = null;
    if (tok.vendor) {
      vend = ctx.vendors[tok.vendor];
      if (vend.credits != null && vend.credits < count) return fail('NO_CREDITS', `Créditos insuficientes (quedan ${vend.credits})`, 402);
    }
    const keys = await createKeys(env, count, secs, { note: b.note, client: b.client, vendor: tok.vendor || clip(b.vendor, 40), trial: !!b.trial, price: b.price, soldBy: tok.vendor || 'api:' + tok.name });
    if (vend && vend.credits != null) { vend.credits -= count; await putJSON(env, VP + tok.vendor, vend); }
    await ev(env, 'api', `${tok.name} creó ${count} key(s) · ${secs ? fmtDur(secs) : 'permanente'}`);
    return json({ success: true, keys });
  }
  const m = p.match(/^\/api\/v1\/keys\/([A-Za-z0-9-]{4,40})(?:\/(pause|resume))?$/);
  if (!m) return fail('NOT_FOUND', 'Ruta no encontrada', 404);
  const key = normKey(m[1]), r = await getJSON(env, KP + key);
  if (!r || (tok.vendor && r.vendor !== tok.vendor)) return fail('KEY_NOT_FOUND', 'Key no encontrada', 404);
  if (!m[2] && req.method === 'GET') {
    if (!perm.check) return fail('FORBIDDEN', 'Este token no puede consultar keys');
    return json({ success: true, data: keyInfo(key, r, ctx) });
  }
  if (m[2] && req.method === 'POST') {
    if (!perm.pause) return fail('FORBIDDEN', 'Este token no puede pausar keys');
    setKeyPaused(r, m[2] === 'pause', ctx.t);
    addHist(r, 'api:' + tok.name, m[2] === 'pause' ? 'Pausada' : 'Reanudada', ctx.t);
    await putJSON(env, KP + key, r);
    await ev(env, 'api', `${tok.name} ${m[2] === 'pause' ? 'pausó' : 'reanudó'} ${key}`);
    return json({ success: true, data: keyInfo(key, r, ctx) });
  }
  return fail('NOT_FOUND', 'Ruta no encontrada', 404);
}
function setKeyPaused(r, pause, t) {
  r.pauses = keyPeriods(r, t);
  if (pause) { r.paused = true; r.pausedAt = r.pausedAt || t; r.pauses = pushPause(r.pauses, t); }
  else { r.paused = false; delete r.pausedAt; r.pauses = closePause(r.pauses, t); }
}

// ---------- Obtener UDID (perfil de iOS) ----------
function udidProfile(origin) {
  const body = `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>PayloadContent</key><dict>
<key>URL</key><string>${origin}/udid/cb</string>
<key>DeviceAttributes</key><array><string>UDID</string><string>PRODUCT</string><string>VERSION</string></array>
</dict>
<key>PayloadOrganization</key><string>Nyxel</string>
<key>PayloadDisplayName</key><string>Nyxel · Obtener UDID</string>
<key>PayloadDescription</key><string>Solo lee el UDID de este iPhone para que puedas copiarlo. No instala nada.</string>
<key>PayloadIdentifier</key><string>com.nyxel.udid</string>
<key>PayloadUUID</key><string>${crypto.randomUUID().toUpperCase()}</string>
<key>PayloadVersion</key><integer>1</integer>
<key>PayloadType</key><string>Profile Service</string>
</dict></plist>`;
  return new Response(body, { headers: { 'content-type': 'application/x-apple-aspen-config', 'content-disposition': 'attachment; filename="nyxel-udid.mobileconfig"' } });
}
async function udidCallback(req, origin) {
  const buf = new Uint8Array(await req.arrayBuffer());
  let s = ''; for (let i = 0; i < buf.length; i++) s += String.fromCharCode(buf[i]);
  const pick = k => (s.match(new RegExp(`<key>${k}</key>\\s*<string>([^<]{1,64})</string>`)) || [])[1] || '';
  const q = new URLSearchParams({ u: normUdid(pick('UDID')).replace(/[^0-9A-F-]/g, ''), p: pick('PRODUCT'), v: pick('VERSION') });
  return new Response(null, { status: 301, headers: { location: `${origin}/udid/ok?${q}` } });
}
function udidOk(url) {
  const u = normUdid(url.searchParams.get('u')).replace(/[^0-9A-F-]/g, '');
  const p = url.searchParams.get('p') || '', v = url.searchParams.get('v') || '';
  const inner = u ? `<p class="mut">Tu UDID</p><div class="udid mono">${esc(u)}</div><p class="mut small">${esc(p)} ${v ? '· iOS ' + esc(v) : ''}</p>
    <button class="btn wide" data-copy="${esc(u)}">Copiar UDID</button><a class="btn ghost wide" href="nyxelext://udid?value=${encodeURIComponent(u)}">Abrir Nyxel</a>
    <p class="mut small">Pégalo en Nyxel en el paso <b>UDID</b>. Ya puedes borrar el perfil en Ajustes → General → VPN y gestión de dispositivos.</p>`
    : `<p>No se pudo leer el UDID. Vuelve a intentarlo desde Safari.</p><a class="btn wide" href="/udid">Reintentar</a>`;
  return html(shell('Tu UDID', `<div class="center"><div class="card glass narrow">${brand()}${inner}</div></div>${SCRIPT}`));
}
const udidLanding = () => html(shell('Obtener UDID', `<div class="center"><div class="card glass narrow">${brand()}<h2>Obtener UDID</h2>
  <p class="mut">Abre esta página en <b>Safari</b> desde el iPhone donde usarás Nyxel.</p>
  <ol class="steps"><li>Toca <b>Descargar perfil</b> y acepta.</li><li>Ve a <b>Ajustes → Perfil descargado → Instalar</b>.</li><li>Te regresa aquí con tu UDID listo para copiar.</li></ol>
  <a class="btn wide" href="/udid/profile">Descargar perfil</a></div></div>`));

// ---------- Sesión ----------
const pwHash = (env, salt, pw) => hmac(env.SESSION_SECRET, `pw:${salt}:${pw}`);
async function makeSession(env, user, sv = 0) {
  const exp = now() + 12 * HOUR, u = b64url(enc.encode(user));
  return `${exp}.${u}.${sv}.${await hmac(env.SESSION_SECRET, `nx.${exp}.${u}.${sv}`)}`;
}
const sessCookie = async (env, user, sv) => cookie(await makeSession(env, user, sv), 12 * 3600);
async function getUser(req, env) {
  const m = (req.headers.get('cookie') || '').match(/(?:^|;\s*)nx_s=([^;]+)/);
  if (!m) return null;
  const parts = m[1].split('.');
  if (parts.length !== 4) return null;
  const [exp, u, sv, sig] = parts;
  if (!exp || !u || !/^\d+$/.test(sv) || !sig || +exp < now()) return null;
  if (sig !== await hmac(env.SESSION_SECRET, `nx.${exp}.${u}.${sv}`)) return null;
  let user; try { user = new TextDecoder().decode(Uint8Array.from(atob(u.replace(/-/g, '+').replace(/_/g, '/')), c => c.charCodeAt(0))); } catch { return null; }
  if (user === 'admin') {
    const o = await getJSON(env, APW);
    return String(o?.sv || 0) === sv ? { user, admin: true, sv: +sv } : null;
  }
  const v = await getJSON(env, VP + user);
  if (!v || !v.active || !v.hash || String(v.sv || 0) !== sv) return null;
  return { user, admin: false, vendor: v, sv: +sv };
}
const cookie = (v, age) => `nx_s=${v}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${age}`;
async function checkAdminPw(env, pw) {
  const o = await getJSON(env, APW);
  if (o?.hash) return (await pwHash(env, o.salt, pw)) === o.hash;
  return !!env.ADMIN_PASSWORD && (await hmac(env.SESSION_SECRET, 'pw' + pw)) === (await hmac(env.SESSION_SECRET, 'pw' + env.ADMIN_PASSWORD));
}

// ---------- Verificación en 2 pasos (TOTP, solo admin) ----------
const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
function b32dec(s) { let bits = 0, val = 0; const out = []; for (const c of String(s).toUpperCase()) { const i = B32.indexOf(c); if (i < 0) continue; val = ((val << 5) | i) & 0xffff; bits += 5; if (bits >= 8) { out.push((val >>> (bits - 8)) & 255); bits -= 8; } } return new Uint8Array(out); }
function b32enc(u8) { let bits = 0, val = 0, s = ''; for (const b of u8) { val = ((val << 8) | b) & 0xffff; bits += 8; while (bits >= 5) { s += B32[(val >>> (bits - 5)) & 31]; bits -= 5; } } if (bits > 0) s += B32[(val << (5 - bits)) & 31]; return s; }
async function totpAt(secret, step) {
  const k = await crypto.subtle.importKey('raw', b32dec(secret), { name: 'HMAC', hash: 'SHA-1' }, false, ['sign']);
  const msg = new Uint8Array(8); let x = step; for (let i = 7; i >= 0; i--) { msg[i] = x & 255; x = Math.floor(x / 256); }
  const h = new Uint8Array(await crypto.subtle.sign('HMAC', k, msg)), o = h[19] & 15;
  return String((((h[o] & 127) << 24) | (h[o + 1] << 16) | (h[o + 2] << 8) | h[o + 3]) % 1e6).padStart(6, '0');
}
// Regresa el paso de tiempo que coincide (para evitar reusar el mismo código) o null.
async function totpCheck(secret, code, lastStep = 0) {
  code = String(code || '').replace(/\s/g, '');
  if (!/^\d{6}$/.test(code)) return null;
  const st = Math.floor(now() / 30000);
  for (const s of [st, st - 1, st + 1]) if (s > lastStep && await totpAt(secret, s) === code) return s;
  return null;
}
// Revisa el segundo paso del admin. Acepta código de la app o un código de respaldo (de un solo uso).
async function adminSecondStep(env, o, code) {
  const tf = o?.tfa;
  if (!tf?.on) return true;
  const c = String(code || '').trim();
  const st = await totpCheck(tf.secret, c, tf.last || 0);
  if (st) { tf.last = st; await putJSON(env, APW, o); return true; }
  const norm = c.toUpperCase().replace(/[^A-Z0-9]/g, '');
  if (norm.length === 10) {
    const h = await sha256hex('rc:' + norm), i = (tf.rec || []).indexOf(h);
    if (i >= 0) { tf.rec.splice(i, 1); await putJSON(env, APW, o); await ev(env, 'acceso', `Admin usó un código de respaldo (quedan ${tf.rec.length})`); return true; }
  }
  return false;
}
async function doTfa(req, env, me) {
  const g = await form(req), a = g('a'), o = await getJSON(env, APW) || {};
  if (a === 'start') {
    if (o.tfa?.on) return back('/cuenta', 'Ya está activado', 1);
    o.tfaPending = b32enc(crypto.getRandomValues(new Uint8Array(20)));
    await putJSON(env, APW, o);
    return redirect('/cuenta?tfa=1');
  }
  if (a === 'confirm') {
    if (!o.tfaPending) return back('/cuenta', 'Empieza de nuevo', 1);
    const st = await totpCheck(o.tfaPending, g('code'));
    if (!st) return redirect('/cuenta?tfa=1&err=' + encodeURIComponent('Código incorrecto. Revisa que la hora de tu celular sea automática.'));
    const codes = Array.from({ length: 8 }, () => rand(10));
    o.tfa = { on: true, secret: o.tfaPending, last: st, rec: await Promise.all(codes.map(c => sha256hex('rc:' + c))), at: now() };
    delete o.tfaPending;
    await putJSON(env, APW, o);
    await ev(env, 'acceso', 'Admin activó la verificación en 2 pasos');
    return viewCuenta(env, me, new URL('https://x/cuenta?ok=' + encodeURIComponent('Verificación en 2 pasos activada')), codes);
  }
  if (a === 'off') {
    if (!await checkAdminPw(env, g('cur'))) return back('/cuenta', 'La contraseña no es correcta', 1);
    if (!await adminSecondStep(env, o, g('code'))) return back('/cuenta', 'Código incorrecto', 1);
    delete o.tfa; delete o.tfaPending;
    await putJSON(env, APW, o);
    await ev(env, 'acceso', 'Admin desactivó la verificación en 2 pasos');
    return back('/cuenta', 'Verificación en 2 pasos desactivada');
  }
  return back('/cuenta', 'Acción no válida', 1);
}

// ---------- Vistas ----------
const html = (b, s = 200, h = {}) => new Response(b, { status: s, headers: { 'content-type': 'text/html; charset=utf-8', 'cache-control': 'no-store', 'x-frame-options': 'DENY', 'referrer-policy': 'same-origin', ...h } });
const brand = () => `<div class="brand"><span class="logo">N</span><span>NYXEL</span><span class="tag">STUDIO</span></div>`;
const CSS = `
:root{--bg:#050507;--line:rgba(255,255,255,.09);--txt:#f4f4f6;--mut:#8d8d98;--ok:#34d399;--warn:#fbbf24;--bad:#f87171;--off:#9ca3af;--info:#93c5fd}
*{box-sizing:border-box}html,body{margin:0}body{background:radial-gradient(1200px 600px at 80% -10%,#1b1b22 0,transparent 60%),radial-gradient(900px 500px at -10% 110%,#15151b 0,transparent 55%),var(--bg);color:var(--txt);font:15px/1.45 -apple-system,BlinkMacSystemFont,"SF Pro Text",Inter,system-ui,sans-serif;min-height:100vh;-webkit-font-smoothing:antialiased}
a{color:inherit}.mono{font-family:ui-monospace,"SF Mono",Menlo,monospace}.mut{color:var(--mut)}.small{font-size:12.5px}
.glass{background:linear-gradient(180deg,rgba(255,255,255,.07),rgba(255,255,255,.025));border:1px solid var(--line);box-shadow:inset 0 1px 0 rgba(255,255,255,.08),0 20px 50px rgba(0,0,0,.45);backdrop-filter:blur(22px);-webkit-backdrop-filter:blur(22px)}
.card{border-radius:20px;padding:18px;margin:0 0 14px}.narrow{max-width:420px;width:100%}.center{min-height:100vh;display:grid;place-items:center;padding:20px}
.brand{display:flex;align-items:center;gap:9px;font-weight:800;letter-spacing:.14em;margin-bottom:14px}.logo{width:30px;height:30px;border-radius:10px;display:grid;place-items:center;background:linear-gradient(145deg,#fff,#8a8a94);color:#000;font-weight:900;letter-spacing:0}.tag{font-size:10px;padding:2px 7px;border:1px solid var(--line);border-radius:99px;color:var(--mut)}
header{position:sticky;top:0;z-index:5;padding:12px 16px 0;background:linear-gradient(180deg,rgba(5,5,7,.96),rgba(5,5,7,.78));backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);border-bottom:1px solid var(--line)}
.hrow{display:flex;justify-content:space-between;align-items:center;gap:10px}.hrow .brand{margin:0}.who{font-size:12.5px;color:var(--mut)}
nav{display:flex;gap:6px;overflow-x:auto;padding:12px 0;scrollbar-width:none}nav::-webkit-scrollbar{display:none}
nav a{white-space:nowrap;text-decoration:none;padding:7px 13px;border-radius:99px;color:var(--mut);border:1px solid transparent;font-size:14px}nav a.on{color:#000;background:#fff;font-weight:600}nav a:not(.on):hover{border-color:var(--line);color:var(--txt)}
.badge{display:inline-block;min-width:18px;padding:0 6px;margin-left:4px;border-radius:99px;background:var(--warn);color:#000;font-size:11px;font-weight:700;text-align:center}
main{max-width:980px;margin:0 auto;padding:18px 16px 60px}h1{font-size:24px;margin:4px 0 16px;letter-spacing:-.02em}h2{font-size:17px;margin:0 0 12px}h3{font-size:15px;margin:14px 0 8px}
.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:12px;margin-bottom:14px}.stat{border-radius:18px;padding:16px}.stat b{display:block;font-size:28px;letter-spacing:-.02em}.stat span{color:var(--mut);font-size:13px}
.btn{display:inline-flex;align-items:center;justify-content:center;gap:6px;padding:10px 16px;border-radius:12px;border:0;background:#fff;color:#000;font:600 14px/1 inherit;text-decoration:none;cursor:pointer}.btn.ghost{background:transparent;color:var(--txt);border:1px solid var(--line)}.btn.sm{padding:7px 11px;font-size:13px;border-radius:10px}.btn.bad{background:transparent;color:var(--bad);border:1px solid rgba(248,113,113,.35)}.btn.ok{background:var(--ok);color:#000}.btn.warn{background:var(--warn);color:#000}.wide{width:100%;margin-top:10px}
input,select,textarea{width:100%;background:rgba(255,255,255,.04);border:1px solid var(--line);color:var(--txt);border-radius:12px;padding:11px 12px;font:inherit;outline:none}input:focus,textarea:focus,select:focus{border-color:rgba(255,255,255,.35)}select option{background:#111}label{display:block;font-size:12.5px;color:var(--mut);margin:0 0 6px}
.row{display:grid;gap:10px;grid-template-columns:repeat(auto-fit,minmax(140px,1fr));margin-bottom:12px}.chk{display:flex;align-items:center;gap:8px;color:var(--txt);margin-bottom:10px}.chk input{width:auto}
.chip{display:inline-block;padding:3px 9px;border-radius:99px;font-size:11.5px;font-weight:700;letter-spacing:.04em;white-space:nowrap}.c-active,.c-approved,.c-on{background:rgba(52,211,153,.14);color:var(--ok)}.c-unused,.c-pending,.c-soon{background:rgba(251,191,36,.14);color:var(--warn)}.c-expired,.c-rejected,.c-blocked{background:rgba(248,113,113,.14);color:var(--bad)}.c-paused,.c-off{background:rgba(156,163,175,.16);color:var(--off)}
.tabs{display:flex;gap:6px;flex-wrap:wrap;margin:0 0 12px}.tabs a{text-decoration:none;font-size:13px;padding:6px 11px;border-radius:99px;border:1px solid var(--line);color:var(--mut)}.tabs a.on{color:var(--txt);border-color:rgba(255,255,255,.4)}
.item{border-radius:16px;padding:14px;margin-bottom:10px}.ihead{display:flex;justify-content:space-between;align-items:center;gap:10px}.ihead .mono{font-size:15.5px;font-weight:600;word-break:break-all}.meta{display:flex;flex-wrap:wrap;gap:4px 14px;margin-top:8px;color:var(--mut);font-size:13px}.meta b{color:var(--txt);font-weight:600}
.acts{display:flex;flex-wrap:wrap;gap:6px;margin-top:10px;align-items:center}.acts form{margin:0}.inline{display:flex;gap:6px}.inline input{width:80px;padding:7px 9px}
.search{margin-bottom:12px}.flash{border-radius:14px;padding:12px 14px;margin-bottom:14px;border:1px solid rgba(52,211,153,.35);background:rgba(52,211,153,.08)}.flash.err{border-color:rgba(248,113,113,.4);background:rgba(248,113,113,.08)}
.banner{border-radius:14px;padding:12px 14px;margin-bottom:14px;border:1px solid rgba(251,191,36,.4);background:rgba(251,191,36,.08);font-weight:600}
.udid{font-size:17px;padding:14px;border-radius:14px;border:1px solid var(--line);background:rgba(255,255,255,.04);word-break:break-all;text-align:center;margin:6px 0}
.steps{color:var(--mut);padding-left:20px}.steps li{margin:4px 0}.empty{color:var(--mut);text-align:center;padding:28px 10px}pre{white-space:pre-wrap;word-break:break-word;font-size:12.5px;background:rgba(0,0,0,.35);border:1px solid var(--line);border-radius:14px;padding:14px;max-height:70vh;overflow:auto}
.newkeys{display:grid;gap:6px;margin:10px 0}.newkeys div{padding:10px 12px;border-radius:12px;background:rgba(255,255,255,.05);border:1px solid var(--line)}
table{width:100%;border-collapse:collapse;font-size:14px}td,th{padding:8px 6px;border-bottom:1px solid var(--line);text-align:left}th{color:var(--mut);font-weight:600;font-size:12.5px}.tw{overflow-x:auto}.tw td,.tw th{white-space:nowrap}
summary{cursor:pointer}
.btn.sel{background:#fff;color:#000}.warnbox{border:1px solid rgba(248,113,113,.4);background:rgba(248,113,113,.08);border-radius:14px;padding:12px 14px;margin:0 0 14px}
.pickl{display:flex;align-items:center;gap:10px;min-width:0}.pickl input{width:18px;height:18px;flex:none;accent-color:#fff}.pickl a{color:var(--txt);text-decoration:none;font-size:15.5px;font-weight:600;word-break:break-all}
.bulk{display:flex;flex-wrap:wrap;gap:10px;justify-content:space-between;align-items:center;padding:12px 14px}.bulk .inline input{width:90px}
.kv{display:grid;grid-template-columns:repeat(auto-fill,minmax(135px,1fr));gap:12px 14px;margin:0 0 14px}.kv .wide2{grid-column:1/-1}.kv div{display:flex;flex-direction:column;gap:2px;min-width:0}.kv b{font-weight:600;word-break:break-all}
.chart{display:flex;align-items:flex-end;gap:4px;height:150px;padding:8px 0 0;border-bottom:1px solid var(--line)}.chart .d{flex:1;display:flex;align-items:flex-end;justify-content:center;gap:2px;height:100%;position:relative;cursor:default}.chart .d:hover{background:rgba(255,255,255,.04);border-radius:6px 6px 0 0}
.chart i{display:block;width:42%;max-width:14px;border-radius:4px 4px 0 0;min-height:0}.chart .s1{background:#338ced}.chart .s2{background:#e76624}
.chart .tip{display:none;position:absolute;bottom:100%;left:50%;transform:translateX(-50%);white-space:nowrap;background:#16161c;border:1px solid var(--line);border-radius:10px;padding:6px 9px;font-size:12px;z-index:3;pointer-events:none}.chart .d:hover .tip,.chart .d:focus .tip{display:block}
.xl{display:flex;gap:4px;font-size:11px;color:var(--mut);margin-top:4px}.xl span{flex:1;text-align:center}.leg{display:flex;gap:14px;font-size:12.5px;color:var(--mut);margin-bottom:6px}.leg i{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:5px;vertical-align:-1px}
`;
const SCRIPT = `<script>document.querySelectorAll('[data-copy]').forEach(b=>b.addEventListener('click',e=>{e.preventDefault();navigator.clipboard.writeText(b.dataset.copy).then(()=>{const t=b.textContent;b.textContent='Copiado ✓';setTimeout(()=>b.textContent=t,1200)})}));
const s=document.querySelector('#q');if(s)s.oninput=()=>{const v=s.value.trim().toUpperCase();document.querySelectorAll('[data-q]').forEach(e=>e.style.display=e.dataset.q.includes(v)?'':'none');document.querySelectorAll('.pick').forEach(c=>{if(c.closest('.item').style.display==='none')c.checked=false});cnt()};
const pa=document.querySelector('#pickall'),pn=document.querySelector('#pickn'),cnt=()=>{if(pn)pn.textContent=document.querySelectorAll('.pick:checked').length};
document.querySelectorAll('.pick').forEach(c=>c.addEventListener('change',cnt));
if(pa)pa.onchange=()=>{document.querySelectorAll('.pick').forEach(c=>{c.checked=pa.checked&&c.closest('.item').style.display!=='none'});cnt()};
document.querySelectorAll('[data-plan]').forEach(b=>b.onclick=()=>{const [u,a,p]=b.dataset.plan.split('|'),f=document.querySelector('#newk');f.unit.value=u;f.amount.value=a;f.price.value=p;document.querySelectorAll('[data-plan]').forEach(x=>x.classList.remove('sel'));b.classList.add('sel')});
document.querySelectorAll('form[data-confirm]').forEach(f=>f.addEventListener('submit',e=>{if(!confirm(f.dataset.confirm))e.preventDefault()}));</script>`;
const shell = (title, body) => `<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover"><meta name="theme-color" content="#050507"><title>${esc(title)} · Nyxel</title><style>${CSS}</style></head><body>${body}</body></html>`;
const NAV_ADMIN = [['/', 'Resumen'], ['/keys', 'Keys'], ['/udids', 'UDIDs'], ['/vendedores', 'Vendedores'], ['/ventas', 'Ventas'], ['/sistema', 'Sistema'], ['/files', 'Files'], ['/api-tokens', 'API'], ['/papelera', 'Papelera'], ['/reportes', 'Reportes'], ['/actividad', 'Actividad'], ['/cuenta', 'Cuenta']];
const NAV_VENDOR = [['/', 'Resumen'], ['/keys', 'Mis keys'], ['/cuenta', 'Cuenta']];
async function page(env, me, active, title, body, flash) {
  let nav, banner = '';
  if (me.admin) {
    const pend = (await env.KEYS.list({ prefix: UP, limit: 1000 })).keys.filter(k => k.metadata?.s === 'pending').length;
    nav = NAV_ADMIN.map(([h, l]) => `<a href="${h}" class="${h === active ? 'on' : ''}">${l}${h === '/udids' && pend ? `<span class="badge">${pend}</span>` : ''}</a>`).join('');
  } else nav = NAV_VENDOR.map(([h, l]) => `<a href="${h}" class="${h === active ? 'on' : ''}">${l}</a>`).join('');
  const cfg = await getCfg(env);
  if (cfg.maintenance.on) banner += `<div class="banner">🔧 Mantenimiento activo: nadie puede entrar y el tiempo de las keys está congelado.</div>`;
  if (cfg.pauseAll.on) banner += `<div class="banner">⏸ Todas las keys están pausadas. El tiempo no corre.</div>`;
  if (!me.admin && me.vendor?.paused) banner += `<div class="banner">⏸ Tus keys están pausadas. El tiempo de tus clientes no corre.</div>`;
  const fl = flash ? `<div class="flash ${flash.err ? 'err' : ''}">${esc(flash.msg)}</div>` : '';
  return html(shell(title, `<header><div class="hrow">${brand()}<div><span class="who">${esc(me.admin ? 'Admin' : me.vendor.name || me.user)}</span> <a class="btn ghost sm" href="/logout">Salir</a></div></div><nav>${nav}</nav></header><main><h1>${esc(title)}</h1>${banner}${fl}${body}</main>${SCRIPT}`));
}
const flashOf = url => url.searchParams.get('ok') ? { msg: url.searchParams.get('ok') } : url.searchParams.get('err') ? { msg: url.searchParams.get('err'), err: 1 } : null;
const back = (path, msg, err) => redirect(`${path}${path.includes('?') ? '&' : '?'}${err ? 'err' : 'ok'}=${encodeURIComponent(msg)}`);
const STATE_LABEL = { active: 'ACTIVA', unused: 'SIN USAR', expired: 'VENCIDA', paused: 'PAUSADA', pending: 'PENDIENTE', approved: 'APROBADO', rejected: 'RECHAZADO', blocked: 'BLOQUEADO' };
const hidden = o => Object.entries(o).map(([k, v]) => `<input type="hidden" name="${esc(k)}" value="${esc(v)}">`).join('');
const postBtn = (action, fields, label, cls = 'ghost', conf) => `<form method="post" action="${action}" ${conf ? `data-confirm="${esc(conf)}"` : ''}>${hidden(fields)}<button class="btn sm ${cls}">${label}</button></form>`;
const stat = (n, l) => `<div class="stat glass"><b>${n}</b><span>${l}</span></div>`;

function loginPage(err) {
  return html(shell('Entrar', `<div class="center"><form method="post" action="/login" class="card glass narrow">${brand()}
  <h2>Panel de licencias</h2>${err ? `<div class="flash err">${esc(err)}</div>` : ''}
  <label>Usuario</label><input name="user" autocomplete="username" autocapitalize="none" placeholder="admin" value="admin" required>
  <div style="height:10px"></div><label>Contraseña</label><input type="password" name="password" autocomplete="current-password" autofocus required>
  <div style="height:10px"></div><label>Código de 2 pasos <span class="mut">(solo si lo activaste)</span></label><input name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="14" placeholder="123456">
  <button class="btn wide">Entrar</button></form></div>`));
}

async function viewResumen(env, me, url) {
  const ctx = await loadCtx(env);
  const keys = (await loadKeys(env)).filter(x => me.admin || x.r.vendor === me.user);
  const c = { active: 0, unused: 0, expired: 0, paused: 0 }; let soon = 0, today = 0;
  for (const { r } of keys) {
    const s = keyState(r, ctx); c[s]++;
    const rem = remainingSec(r, ctx);
    if (s === 'active' && rem != null && rem < 86400) soon++;
    if (r.lastSeen && ctx.t - r.lastSeen < DAY) today++;
  }
  const fmtD = ms => new Date(ms).toLocaleDateString('en-CA', { timeZone: 'America/Mexico_City' });
  const days = []; for (let i = 13; i >= 0; i--) days.push(fmtD(ctx.t - i * DAY));
  const idx = Object.fromEntries(days.map((d, i) => [d, i])), cr = days.map(() => 0), ac = days.map(() => 0);
  for (const { r } of keys) {
    if (r.created && r.keyType === 'v2' && idx[fmtD(r.created)] != null) cr[idx[fmtD(r.created)]]++;
    if (r.activated && idx[fmtD(r.activated)] != null) ac[idx[fmtD(r.activated)]]++;
  }
  const mx = Math.max(1, ...cr, ...ac), pct = n => n ? Math.max(3, Math.round(n / mx * 100)) : 0;
  const dd = d => d.slice(8) + '/' + d.slice(5, 7);
  const chart = `<div class="card glass"><h2>Últimos 14 días</h2><div class="leg"><span><i style="background:#338ced"></i>Creadas</span><span><i style="background:#e76624"></i>Activadas</span><span>Máx. ${mx}</span></div>
    <div class="chart" role="img" aria-label="Keys creadas y activadas por día, últimos 14 días">${days.map((d, i) => `<div class="d" tabindex="0"><i class="s1" style="height:${pct(cr[i])}%"></i><i class="s2" style="height:${pct(ac[i])}%"></i><span class="tip"><b>${dd(d)}</b> · ${cr[i]} creadas · ${ac[i]} activadas</span></div>`).join('')}</div>
    <div class="xl">${days.map((d, i) => `<span>${i % 2 ? '' : dd(d)}</span>`).join('')}</div>
    <details style="margin-top:10px"><summary class="mut small">Ver como tabla</summary><div class="tw"><table><thead><tr><th>Día</th><th>Creadas</th><th>Activadas</th></tr></thead><tbody>${days.map((d, i) => `<tr><td>${dd(d)}</td><td>${cr[i]}</td><td>${ac[i]}</td></tr>`).reverse().join('')}</tbody></table></div></details>
    <p class="mut small">Creadas cuenta solo keys nuevas de este panel (las migradas no). Activadas = primera vez que el cliente entró.</p></div>`;
  let body = `<div class="grid">${stat(c.active, 'Keys activas')}${stat(c.unused, 'Sin usar')}${stat(soon, 'Vencen en menos de 24 h')}${stat(today, 'Usadas hoy')}</div>`;
  if (me.admin) {
    const ud = await listAll(env, UP);
    const uc = { pending: 0, approved: 0, rejected: 0 }; for (const k of ud) uc[k.metadata?.s] = (uc[k.metadata?.s] || 0) + 1;
    body += `<div class="grid">${stat(uc.pending, 'UDIDs pendientes')}${stat(uc.approved, 'UDIDs aprobados')}${stat(c.paused, 'Keys pausadas')}${stat(c.expired, 'Keys vencidas')}</div>
    ${await (async () => { const fl = (await env.KEYS.list({ prefix: LOGP, limit: 1000 })).keys.filter(k => k.metadata?.y === 'acceso_fallido' && ctx.t - (k.metadata.t || 0) < DAY).length; return fl ? `<div class="warnbox">⚠ <b>${fl}</b> intento${fl > 1 ? 's' : ''} fallido${fl > 1 ? 's' : ''} de entrar al panel en las últimas 24 h. <a href="/actividad?f=acc">Ver</a></div>` : ''; })()}
    ${(() => { const n = keys.filter(x => x.r.shared).length; return n ? `<div class="warnbox">⚠ <b>${n}</b> key${n > 1 ? 's' : ''} con intento${n > 1 ? 's' : ''} de uso en otro iPhone. <a href="/keys?f=shared">Ver</a></div>` : ''; })()}
    ${uc.pending ? `<a class="btn" href="/udids">Revisar ${uc.pending} UDID${uc.pending > 1 ? 's' : ''} pendiente${uc.pending > 1 ? 's' : ''}</a>` : ''}`;
  } else {
    const v = me.vendor;
    body += `<div class="grid">${stat(v.credits == null ? '∞' : v.credits, 'Créditos (keys que puedes crear)')}${stat(c.paused, 'Pausadas')}${stat(c.expired, 'Vencidas')}</div>
    <div class="card glass"><h2>Pausar todas mis keys</h2><p class="mut small">Congela el tiempo de todos tus clientes y no podrán entrar hasta que reanudes.</p>
    ${v.paused ? (v.pausedBy === 'admin' ? '<p class="mut">El administrador pausó tus keys. Solo él puede reanudarlas.</p>' : postBtn('/mis-keys', { a: 'resume' }, 'Reanudar mis keys', 'ok')) : postBtn('/mis-keys', { a: 'pause' }, 'Pausar mis keys', 'warn', '¿Pausar todas tus keys? Tus clientes no podrán entrar hasta que reanudes.')}</div>`;
  }
  return page(env, me, '/', 'Resumen', body + chart, flashOf(url));
}

const KEY_TABS = [['active', 'Activas'], ['soon', 'Por vencer (48 h)'], ['unused', 'Sin usar'], ['paused', 'Pausadas'], ['expired', 'Vencidas'], ['shared', 'Otro iPhone'], ['all', 'Todas']];
const isSoon = x => x.s === 'active' && x.rem != null && x.rem < 2 * 86400;
const matchTab = (x, k) => k === 'all' || (k === 'soon' ? isSoon(x) : k === 'shared' ? !!x.r.shared : x.s === k);
async function keyRows(env, me, url) {
  const f = KEY_TABS.some(([k]) => k === url.searchParams.get('f')) ? url.searchParams.get('f') : 'active';
  const vf = me.admin ? clip(url.searchParams.get('v'), 40) : '';
  const ctx = await loadCtx(env);
  const keys = (await loadKeys(env)).filter(x => (me.admin || x.r.vendor === me.user) && (!vf || x.r.vendor === vf)).map(x => ({ ...x, s: keyState(x.r, ctx), rem: remainingSec(x.r, ctx) }));
  const list = keys.filter(x => matchTab(x, f)).sort((a, b) => f === 'soon' ? a.rem - b.rem : (b.r.lastSeen || b.r.created || 0) - (a.r.lastSeen || a.r.created || 0));
  return { f, vf, ctx, keys, list };
}
const keyLink = k => `/keys/ver?k=${encodeURIComponent(k)}`;

async function viewKeys(env, me, url, created) {
  const { f, vf, ctx, keys, list } = await keyRows(env, me, url);
  const qs = k => `/keys?f=${k}${vf ? '&v=' + encodeURIComponent(vf) : ''}`;
  const tabs = KEY_TABS.map(([k, l]) => `<a href="${qs(k)}" class="${k === f ? 'on' : ''}">${l} · ${keys.filter(x => matchTab(x, k)).length}</a>`).join('');
  const ret = qs(f);
  const items = list.slice(0, 500).map(({ key, r, s, rem }) => {
    const d = durSec(r), exp = expiresAt(r, ctx);
    const dev = r.udid ? `<span>UDID <b class="mono">${esc(r.udid.slice(0, 8))}…${esc(r.udid.slice(-4))}</b></span>` : r.hwid ? '<span>Dispositivo anterior (aún sin UDID)</span>' : '<span>Sin dispositivo</span>';
    const why = s === 'paused' && !r.paused ? ' · VENDEDOR' : '';
    return `<div class="item glass" data-q="${esc((key + ' ' + (r.note || '') + ' ' + (r.client || '') + ' ' + (r.vendor || '') + ' ' + (r.udid || '')).toUpperCase())}">
      <div class="ihead"><label class="pickl"><input type="checkbox" class="pick" name="keys" value="${esc(key)}" form="bulk"><a class="mono" href="${keyLink(key)}">${esc(key)}</a></label><span class="chip c-${isSoon({ s, rem }) ? 'soon' : s}">${STATE_LABEL[s]}${why}${r.trial ? ' · PRUEBA' : ''}</span>${r.shared ? ' <span class="chip c-rejected">OTRO iPHONE</span>' : ''}</div>
      <div class="meta">${r.client ? `<span>Cliente <b>${esc(r.client)}</b></span>` : ''}<span>Plan <b>${planLabel(d)}</b></span><span>${r.activated ? 'Restante' : 'Duración'} <b>${fmtDur(rem)}</b></span>${r.activated ? `<span>Activada <b>${fmtDate(r.activated)}</b></span>` : ''}${exp ? `<span>Vence <b>${s === 'paused' ? 'congelada' : fmtDate(exp)}</b></span>` : ''}${dev}<span>Usos <b>${r.uses || 0}</b></span>${r.device?.model ? `<span>${esc(r.device.model)} ${r.device.ios ? '· iOS ' + esc(r.device.ios) : ''}</span>` : ''}${me.admin && r.vendor ? `<span>Vendedor <b>${esc(r.vendor)}</b></span>` : ''}${r.price ? `<span>Precio <b>${money(r.price)}</b></span>` : ''}${r.note ? `<span>Nota <b>${esc(r.note)}</b></span>` : ''}</div>
      <div class="acts"><button class="btn sm ghost" data-copy="${esc(key)}">Copiar</button><a class="btn sm ghost" href="${keyLink(key)}">Ver / editar</a>
        ${d ? postBtn('/keys/act', { key, a: 'renew', ret }, 'Renovar', 'ghost', `¿Renovar ${key} con otro ${planLabel(r.base || d).toLowerCase()} (${fmtDur(r.base || d)})?${me.admin ? '' : ' Usa 1 crédito.'}`) : ''}
        ${s === 'expired' ? '' : r.paused ? postBtn('/keys/act', { key, a: 'resume', ret }, 'Reanudar') : postBtn('/keys/act', { key, a: 'pause', ret }, 'Pausar')}
        ${me.admin ? `<form method="post" action="/keys/act" class="inline">${hidden({ key, a: 'add', ret })}<input name="days" type="number" step="any" min="-3650" max="3650" placeholder="días" required><button class="btn sm ghost">+ Tiempo</button></form>` : ''}
        ${(r.udid || r.hwid) ? postBtn('/keys/act', { key, a: 'reset', ret }, 'Liberar dispositivo', 'ghost', 'La key se podrá usar en otro iPhone. ¿Continuar?') : ''}
        ${postBtn('/keys/act', { key, a: 'delete', ret }, 'Borrar', 'bad', `¿Mandar ${key} a la papelera? Se puede restaurar durante 7 días.`)}</div></div>`;
  }).join('') || `<div class="empty">No hay keys en esta lista.</div>`;
  const newBox = created ? `<div class="card glass"><h2>${created.length} key${created.length > 1 ? 's' : ''} creada${created.length > 1 ? 's' : ''}</h2>
    <div class="newkeys mono">${created.map(k => `<div>${esc(k)}</div>`).join('')}</div><button class="btn" data-copy="${esc(created.join('\n'))}">Copiar todas</button></div>` : '';
  const credits = !me.admin && me.vendor.credits != null ? `<p class="mut small">Te quedan <b>${me.vendor.credits}</b> créditos. Cada key usa 1.</p>` : '';
  const vendOpts = me.admin ? `<div><label>Vendedor (opcional)</label><input name="vendor" maxlength="40" list="vlist"><datalist id="vlist">${Object.keys(ctx.vendors).map(v => `<option value="${esc(v)}">`).join('')}</datalist></div>` : '';
  const plans = (ctx.cfg.plans || []).filter(p => me.admin || p.secs);
  const planBtns = plans.length ? `<div class="acts" style="margin:0 0 12px"><span class="mut small">Plan rápido:</span>${plans.map(p => `<button type="button" class="btn sm ghost" data-plan="${p.secs % 86400 === 0 && p.secs ? 'days' : p.secs ? 'hours' : 'perm'}|${p.secs ? (p.secs % 86400 === 0 ? p.secs / 86400 : p.secs / 3600) : 1}|${p.price || ''}">${esc(p.name)}${p.price ? ' · ' + money(p.price) : ''}</button>`).join('')}</div>` : '';
  const bulk = list.length ? `<form id="bulk" method="post" action="/keys/bulk" class="card glass bulk" data-confirm="¿Aplicar la acción a las keys marcadas?">${hidden({ ret })}
    <label class="chk" style="margin:0"><input type="checkbox" id="pickall"> Marcar todas las que se ven · <b id="pickn">0</b> marcadas</label>
    <div class="inline"><select name="a" style="width:auto"><option value="pause">Pausar</option><option value="resume">Reanudar</option><option value="reset">Liberar dispositivo</option><option value="renew">Renovar (mismo plan)</option>${me.admin ? '<option value="add">Sumar días</option>' : ''}<option value="delete">Mandar a la papelera</option></select>
    ${me.admin ? '<input name="days" type="number" step="any" min="-3650" max="3650" placeholder="días">' : ''}<button class="btn sm">Aplicar</button></div>
    <p class="mut small" style="margin:6px 0 0">Máximo 100 keys por vez.</p></form>` : '';
  const body = `${newBox}<details class="card glass" ${created ? '' : 'open'}><summary><b>Crear keys</b></summary><form method="post" action="/keys/new" id="newk" style="margin-top:14px">${credits}${planBtns}
    <div class="row"><div><label>Cantidad</label><input name="count" type="number" min="1" max="100" value="1" required></div>
    <div><label>Duración</label><input name="amount" type="number" step="any" min="1" max="3650" value="7" required></div>
    <div><label>Unidad</label><select name="unit"><option value="days">Días</option><option value="hours">Horas</option>${me.admin ? '<option value="perm">Permanente</option>' : ''}</select></div></div>
    <div class="row"><div><label>Precio por key (opcional)</label><input name="price" type="number" step="any" min="0" placeholder="0"></div><div><label>Nota (opcional)</label><input name="note" maxlength="80" placeholder="Pago, detalles…"></div>${vendOpts}</div>
    <div class="row"><div><label>Cliente (opcional)</label><input name="client" maxlength="80" placeholder="Nombre o WhatsApp del cliente" list="clist"><datalist id="clist">${[...new Set(keys.map(x => x.r.client).filter(Boolean))].slice(0, 300).map(c => `<option value="${esc(c)}">`).join('')}</datalist></div><div><label>Nombre personalizado (opcional, solo si creas 1)</label><input name="name" maxlength="40" class="mono" placeholder="CLIENTE-JUAN" pattern="[A-Za-z0-9-]{4,40}" autocapitalize="characters"></div></div>
    <label class="chk"><input type="checkbox" name="trial" value="1"> Es de prueba</label>
    <p class="mut small">El tiempo empieza a contar cuando el cliente entra por primera vez con su UDID aprobado.</p>
    <button class="btn">Crear</button></form></details>
    ${vf ? `<div class="banner">Mostrando solo keys de <b>${esc(vf)}</b> · <a href="/keys?f=${f}">quitar filtro</a></div>` : ''}
    <div class="acts" style="margin:0 0 12px"><a class="btn sm ghost" href="/keys/csv?f=${f}${vf ? '&v=' + encodeURIComponent(vf) : ''}">Descargar esta lista (Excel)</a></div>
    <input id="q" class="search" placeholder="Buscar key, cliente, nota, vendedor o UDID…"><div class="tabs">${tabs}</div>${bulk}${items}${list.length > 500 ? `<p class="mut small">Mostrando 500 de ${list.length}. Usa el buscador.</p>` : ''}`;
  return page(env, me, '/keys', me.admin ? 'Keys' : 'Mis keys', body, flashOf(url));
}

const csvCell = v => { let s = String(v ?? ''); if (/^[=+\-@\t\r]/.test(s)) s = "'" + s; return /[",\n;]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s; };
async function doCsv(env, me, url) {
  const { f, ctx, list } = await keyRows(env, me, url);
  const head = ['key', 'estado', 'plan', 'duracion', 'restante', 'restante_segundos', 'creada', 'activada', 'vence', 'udid', 'juego', 'modelo', 'usos', 'vendedor', 'precio', 'prueba', 'nota'];
  const rows = list.map(({ key, r, s, rem }) => { const e = expiresAt(r, ctx); return [key, STATE_LABEL[s], planLabel(durSec(r)), durSec(r) ? fmtDur(durSec(r)) : 'permanente', fmtDur(rem), rem ?? '', fmtDate(r.created), fmtDate(r.activated), s === 'paused' ? 'congelada' : fmtDate(e), r.udid || '', ENV_LABEL[r.device?.env] || '', r.device?.model || '', r.uses || 0, r.vendor || '', r.price || 0, r.trial ? 'si' : 'no', r.note || '']; });
  const csv = '﻿' + [head, ...rows].map(r => r.map(csvCell).join(',')).join('\r\n');
  return new Response(csv, { headers: { 'content-type': 'text/csv; charset=utf-8', 'content-disposition': `attachment; filename="nyxel-keys-${f}-${new Date(ctx.t).toISOString().slice(0, 10)}.csv"`, 'cache-control': 'no-store' } });
}

async function viewKey(env, me, url) {
  const key = normKey(url.searchParams.get('k'));
  const r = RE_KEY.test(key) ? await getJSON(env, KP + key) : null;
  if (!r || (!me.admin && r.vendor !== me.user)) return back('/keys', 'Esa key no existe', 1);
  const ctx = await loadCtx(env), s = keyState(r, ctx), rem = remainingSec(r, ctx), d = durSec(r), exp = expiresAt(r, ctx);
  const frozen = exp && r.activated ? Math.max(0, Math.round((exp - r.activated - d * 1000) / 1000)) : 0;
  const u = me.admin && r.udid ? await getJSON(env, UP + r.udid) : null;
  const same = r.client ? (await loadKeys(env)).filter(x => x.key !== key && (me.admin || x.r.vendor === me.user) && (x.r.client || '').toLowerCase() === r.client.toLowerCase()) : [];
  const ret = keyLink(key);
  const kv = (l, v, c = '') => `<div class="${c}"><span class="mut small">${l}</span><b>${v}</b></div>`;
  const info = `<div class="kv">${kv('Estado', `<span class="chip c-${s}">${STATE_LABEL[s]}${s === 'paused' && !r.paused ? ' · VENDEDOR' : ''}</span>`)}${kv('Plan', planLabel(d))}${kv('Duración total', d ? fmtDur(d) : 'Permanente')}${kv(r.activated ? 'Restante' : 'Sin empezar', fmtDur(rem))}
    ${kv('Creada', fmtDate(r.created))}${kv('Activada', fmtDate(r.activated))}${kv('Vence', s === 'paused' ? 'congelada' : fmtDate(exp))}${kv('Tiempo congelado (pausas)', frozen ? fmtDur(frozen) : '—')}
    ${kv('UDID', r.udid ? `<span class="mono small">${esc(r.udid)}</span>${u ? ` <span class="chip c-${u.status}">${STATE_LABEL[u.status]}</span>` : ''}` : r.hwid ? 'Dispositivo anterior' : '—', 'wide2')}${kv('Juego', esc(ENV_LABEL[r.device?.env] || '—'))}${kv('HWID', r.device?.hwid ? `<span class="mono small">${esc(r.device.hwid)}</span>` : '—', 'wide2')}${kv('iPhone', esc([r.device?.model, r.device?.ios && 'iOS ' + r.device.ios].filter(Boolean).join(' · ') || '—'))}${kv('Usos', r.uses || 0)}${kv('Último uso', fmtDate(r.lastSeen))}
    ${kv('Cliente', esc(r.client || '—'))}${kv('Vendedor', esc(r.vendor || '—'))}${kv('Creada por', esc(r.soldBy || '—'))}${kv('Precio', money(r.price))}${kv('Prueba', r.trial ? 'Sí' : 'No')}</div>`;
  const shared = r.shared ? `<div class="warnbox"><b>⚠ Intentaron usar esta key en otro iPhone</b><div class="meta"><span>Veces <b>${r.shared.n}</b></span><span>Último intento <b>${fmtDate(r.shared.t)}</b></span><span>Desde <b class="mono">${esc(r.shared.u)}</b></span></div>
    <div class="acts">${postBtn('/keys/act', { key, a: 'clear_shared', ret }, 'Quitar aviso', 'ghost')}${me.admin ? postBtn('/udids/act', { udid: r.shared.u, a: 'block', f: 'blocked' }, 'Bloquear ese iPhone', 'bad', 'Ese iPhone ya no podrá entrar con ninguna key. ¿Continuar?') : ''}</div></div>` : '';
  const renew = d ? `<form method="post" action="/keys/act" class="inline" data-confirm="¿Renovar con otro ${esc(planLabel(r.base || d).toLowerCase())} (${fmtDur(r.base || d)})?${me.admin ? '' : ' Usa 1 crédito.'}">${hidden({ key, a: 'renew', ret })}<input name="price" type="number" step="any" min="0" placeholder="precio" value="${r.price || ''}"><button class="btn sm ok">Renovar +${fmtDur(r.base || d)}</button></form>` : '';
  const acts = `${shared}<div class="acts">${renew}<button class="btn sm ghost" data-copy="${esc(key)}">Copiar key</button>
    ${s === 'expired' ? '' : r.paused ? postBtn('/keys/act', { key, a: 'resume', ret }, 'Reanudar', 'ok') : postBtn('/keys/act', { key, a: 'pause', ret }, 'Pausar', 'warn')}
    ${me.admin ? `<form method="post" action="/keys/act" class="inline">${hidden({ key, a: 'add', ret })}<input name="days" type="number" step="any" min="-3650" max="3650" placeholder="días" required><button class="btn sm ghost">+ Tiempo</button></form>` : ''}
    ${(r.udid || r.hwid) ? postBtn('/keys/act', { key, a: 'reset', ret }, 'Liberar dispositivo', 'ghost', 'La key se podrá usar en otro iPhone. ¿Continuar?') : ''}
    ${me.admin && r.udid ? `<a class="btn sm ghost" href="/udids?f=${u?.status || 'approved'}">Ver UDID</a>` : ''}
    ${postBtn('/keys/act', { key, a: 'delete', ret: '/keys' }, 'Borrar', 'bad', `¿Mandar ${key} a la papelera? Se puede restaurar durante 7 días.`)}</div>`;
  const unit = !d ? 'perm' : d % 86400 === 0 ? 'days' : 'hours', amt = !d ? '' : unit === 'days' ? d / 86400 : Math.round(d / 36) / 100;
  const sel = (v, l) => `<option value="${v}" ${unit === v ? 'selected' : ''}>${l}</option>`;
  const edit = `<form method="post" action="/keys/edit" class="card glass"><h2>Editar</h2>${hidden({ key })}
    <div class="row"><div><label>Cliente</label><input name="client" maxlength="80" value="${esc(r.client)}"></div><div><label>Nota</label><input name="note" maxlength="80" value="${esc(r.note)}"></div><div><label>Precio</label><input name="price" type="number" step="any" min="0" value="${r.price || ''}"></div>
    ${me.admin ? `<div><label>Vendedor</label><input name="vendor" maxlength="40" list="vlist" value="${esc(r.vendor)}"><datalist id="vlist">${Object.keys(ctx.vendors).map(v => `<option value="${esc(v)}">`).join('')}</datalist></div>` : ''}</div>
    ${me.admin ? `<div class="row"><div><label>Duración total</label><input name="amount" type="number" step="any" min="0" max="3650" value="${amt}"></div><div><label>Unidad</label><select name="unit">${sel('days', 'Días')}${sel('hours', 'Horas')}${sel('perm', 'Permanente')}</select></div></div>
    <p class="mut small">La duración total cuenta desde que se activó. Para sumar o quitar tiempo rápido usa <b>+ Tiempo</b>.</p>` : ''}
    <label class="chk"><input type="checkbox" name="trial" value="1" ${r.trial ? 'checked' : ''}> Es de prueba</label><button class="btn">Guardar cambios</button></form>`;
  let hist = Array.isArray(r.hist) ? r.hist.slice() : [];
  if (!hist.length) { if (r.created) hist.push([r.created, r.soldBy || '', 'Creada']); if (r.activated) hist.push([r.activated, 'app', 'Activada']); }
  const histH = hist.reverse().map(([t, w, x]) => `<tr><td class="small">${fmtDate(t)}</td><td>${esc(x)}</td><td class="mut small">${esc(w)}</td></tr>`).join('') || '<tr><td colspan="3" class="mut">Sin historial.</td></tr>';
  const body = `<p><a href="/keys" class="mut small">← Volver a keys</a></p><div class="card glass">${info}${acts}</div>${edit}
    ${same.length ? `<div class="card glass"><h2>Otras keys de ${esc(r.client)}</h2><div class="acts">${same.map(x => `<a class="btn sm ghost mono" href="${keyLink(x.key)}">${esc(x.key)} · ${STATE_LABEL[keyState(x.r, ctx)]}</a>`).join('')}</div></div>` : ''}
    ${(r.renewals || []).length ? `<div class="card glass"><h2>Renovaciones · ${r.renewals.length}</h2><div class="tw"><table><thead><tr><th>Fecha</th><th>Tiempo</th><th>Precio</th><th>Quién</th></tr></thead><tbody>${r.renewals.slice().reverse().map(([t, w, sx, pr]) => `<tr><td>${fmtDate(t)}</td><td>${fmtDur(sx)}</td><td>${money(pr)}</td><td>${esc(w)}</td></tr>`).join('')}</tbody></table></div></div>` : ''}
    <div class="card glass"><h2>Historial</h2><div class="tw"><table><tbody>${histH}</tbody></table></div>${r.keyType !== 'v2' ? '<p class="mut small">Key migrada: solo se conoce el historial desde la migración.</p>' : ''}</div>`;
  return page(env, me, '/keys', key, body, flashOf(url));
}

async function doKeysEdit(req, env, me) {
  const g = await form(req), key = normKey(g('key')), ret = keyLink(key);
  const r = RE_KEY.test(key) ? await getJSON(env, KP + key) : null;
  if (!r || (!me.admin && r.vendor !== me.user)) return back('/keys', 'Esa key no existe', 1);
  const t = now(), ch = [];
  const note = clip(g('note'), 80); if (note !== (r.note || '')) { r.note = note; ch.push('nota'); }
  const client = clip(g('client'), 80); if (client !== (r.client || '')) { r.client = client; ch.push(`cliente ${client || 'ninguno'}`); }
  const price = Math.max(0, +g('price') || 0); if (price !== (r.price || 0)) { r.price = price; ch.push(`precio ${money(price)}`); }
  const trial = g('trial') === '1'; if (trial !== !!r.trial) { r.trial = trial; ch.push(trial ? 'marcada de prueba' : 'ya no es de prueba'); }
  if (me.admin) {
    const unit = g('unit'), amount = parseFloat(g('amount'));
    if (unit !== 'perm' && !(amount > 0)) return back(ret, 'Pon la duración (mayor que 0) o elige Permanente', 1);
    const secs = unit === 'perm' ? 0 : Math.round(Math.min(3650, amount) * (unit === 'hours' ? 3600 : 86400));
    if (unit !== 'perm' && secs < 3600) return back(ret, 'La duración mínima es 1 hora', 1);
    if (secs !== durSec(r)) { r.durationSeconds = secs; r.days = Math.floor(secs / 86400); ch.push(`duración ${secs ? fmtDur(secs) : 'permanente'}`); }
    const vendor = clip(g('vendor'), 40);
    if (vendor !== (r.vendor || '')) {
      const ctx = await loadCtx(env);
      bakeVendor(r, ctx, t); r.vendor = vendor; r.vendorSince = t;
      ch.push(`vendedor ${vendor || 'ninguno'}`);
    }
  }
  if (!ch.length) return back(ret, 'No cambiaste nada');
  addHist(r, me.user, 'Editada: ' + ch.join(', '), t);
  await putJSON(env, KP + key, r);
  await ev(env, me.admin ? 'admin' : 'vendedor', `${me.user} editó ${key}: ${ch.join(', ')}`);
  return back(ret, 'Cambios guardados');
}

async function viewUdids(env, me, url) {
  const f = url.searchParams.get('f') || 'pending';
  const all = await listAll(env, UP);
  const cnt = s => all.filter(k => k.metadata?.s === s).length;
  const tabs = [['pending', 'Pendientes'], ['approved', 'Aprobados'], ['rejected', 'Rechazados'], ['blocked', 'Bloqueados']].map(([k, l]) => `<a href="/udids?f=${k}" class="${k === f ? 'on' : ''}">${l} · ${cnt(k)}</a>`).join('');
  const names = all.filter(k => k.metadata?.s === f).map(k => k.name);
  const vals = await getMany(env, names);
  const rows = names.map((n, i) => ({ udid: n.slice(UP.length), u: vals[i] })).filter(x => x.u).sort((a, b) => (b.u.lastSeen || 0) - (a.u.lastSeen || 0));
  const byDev = {};
  for (const { key, r } of await loadKeys(env)) if (r.udid) (byDev[r.udid] ||= []).push(key);
  const items = rows.map(({ udid, u }) => `<div class="item glass" data-q="${esc((udid + ' ' + (u.key || '') + ' ' + (u.note || '') + ' ' + (byDev[udid] || []).join(' ')).toUpperCase())}">
    <div class="ihead"><span class="mono">${esc(udid)}</span><span class="chip c-${u.status}">${STATE_LABEL[u.status]}</span></div>
    <div class="meta">${u.model ? `<span><b>${esc(u.model)}</b>${u.ios ? ' · iOS ' + esc(u.ios) : ''}</span>` : ''}${u.key ? `<span>Key <b class="mono">${esc(u.key)}</b></span>` : ''}<span>Pidió acceso <b>${fmtDate(u.created)}</b></span><span>Último intento <b>${fmtDate(u.lastSeen)}</b></span>${u.note ? `<span>Nota <b>${esc(u.note)}</b></span>` : ''}<span>Keys en este iPhone ${(byDev[udid] || []).map(k => `<a class="mono" href="${keyLink(k)}"><b>${esc(k)}</b></a>`).join(', ') || '<b>ninguna todavía</b>'}</span></div>
    <div class="acts">${u.status !== 'approved' ? postBtn('/udids/act', { udid, a: 'approve', f }, 'Aprobar', 'ok') : ''}${u.status === 'pending' ? postBtn('/udids/act', { udid, a: 'reject', f }, 'Rechazar', 'bad') : ''}${u.status === 'approved' ? postBtn('/udids/act', { udid, a: 'reject', f }, 'Quitar acceso', 'bad', 'Este iPhone ya no podrá entrar. ¿Continuar?') : ''}${u.status === 'blocked' ? postBtn('/udids/act', { udid, a: 'unblock', f }, 'Desbloquear', 'ghost', 'Quedará como rechazado; luego lo puedes aprobar. ¿Continuar?') : postBtn('/udids/act', { udid, a: 'block', f }, 'Bloquear', 'bad', 'Bloquear para siempre: este iPhone no podrá entrar con ninguna key. ¿Continuar?') + postBtn('/udids/act', { udid, a: 'delete', f }, 'Borrar', 'ghost', 'Se borra el registro. Si vuelve a intentar, aparecerá como pendiente.')}</div></div>`).join('') || `<div class="empty">Nada por aquí.</div>`;
  const body = `<div class="card glass"><h2>Aprobar un UDID manualmente</h2><form method="post" action="/udids/act">${hidden({ f })}
    <div class="row"><div><label>UDID</label><input name="udid" class="mono" required placeholder="00008110-…"></div><div><label>Nota (opcional)</label><input name="note" maxlength="80"></div></div><button class="btn" name="a" value="add">Aprobar</button> <button class="btn bad" name="a" value="block_add">Bloquear este UDID</button></form>
    <p class="mut small">Los clientes sacan su UDID en <b>/udid</b> desde Safari.</p></div>
    <input id="q" class="search" placeholder="Buscar UDID, key o nota…"><div class="tabs">${tabs}</div>
    ${f === 'pending' && rows.length > 1 ? `<div class="acts" style="margin:0 0 12px">${postBtn('/udids/act', { a: 'approve_all', f }, `Aprobar los ${rows.length} pendientes`, 'ok', `¿Aprobar los ${rows.length} UDIDs pendientes? Todos esos iPhone podrán entrar.`)}</div>` : ''}${items}`;
  return page(env, me, '/udids', 'UDIDs', body, flashOf(url));
}

async function viewVendedores(env, me, url) {
  const ctx = await loadCtx(env), keys = await loadKeys(env);
  const stats = {};
  for (const { r } of keys) {
    if (!r.vendor) continue;
    const s = stats[r.vendor] ||= { active: 0, unused: 0, expired: 0, paused: 0 };
    s[keyState(r, ctx)]++;
  }
  const names = [...new Set([...Object.keys(ctx.vendors), ...Object.keys(stats)])].sort();
  const items = names.map(n => {
    const v = ctx.vendors[n], s = stats[n] || { active: 0, unused: 0, expired: 0, paused: 0 };
    const hasAcc = !!(v && v.hash);
    return `<div class="item glass" data-q="${esc((n + ' ' + (v?.name || '')).toUpperCase())}"><div class="ihead"><span><b>${esc(v?.name || n)}</b> <span class="mut mono small">${esc(n)}</span></span>
      <span>${v?.paused ? '<span class="chip c-paused">KEYS PAUSADAS</span> ' : ''}<span class="chip c-${hasAcc ? (v.active ? 'on' : 'off') : 'off'}">${hasAcc ? (v.active ? 'CON ACCESO' : 'SIN ACCESO') : 'SIN CUENTA'}</span></span></div>
      <div class="meta"><span>Activas <b>${s.active}</b></span><span>Sin usar <b>${s.unused}</b></span><span>Pausadas <b>${s.paused}</b></span><span>Vencidas <b>${s.expired}</b></span>${hasAcc ? `<span>Créditos <b>${v.credits == null ? '∞' : v.credits}</b></span>` : ''}</div>
      <div class="acts">${v?.paused ? postBtn('/vendedores/act', { u: n, a: 'resume' }, 'Reanudar sus keys', 'ok') : postBtn('/vendedores/act', { u: n, a: 'pause' }, 'Pausar sus keys', 'warn', `¿Pausar todas las keys de ${n}? Sus clientes no podrán entrar y el tiempo se congela.`)}
      ${hasAcc ? `<form method="post" action="/vendedores/act" class="inline">${hidden({ u: n, a: 'credits' })}<input name="n" type="number" step="1" placeholder="±" required><button class="btn sm ghost">Créditos</button></form>
      ${postBtn('/vendedores/act', { u: n, a: 'unlimited' }, 'Ilimitado', 'ghost')}
      ${postBtn('/vendedores/act', { u: n, a: v.active ? 'disable' : 'enable' }, v.active ? 'Quitar acceso' : 'Dar acceso', v.active ? 'bad' : 'ok')}
      <form method="post" action="/vendedores/act" class="inline">${hidden({ u: n, a: 'password' })}<input name="pw" type="text" minlength="8" placeholder="nueva clave" style="width:130px" required><button class="btn sm ghost">Cambiar clave</button></form>` : ''}
      <form method="post" action="/vendedores/act" class="inline">${hidden({ u: n, a: 'rename' })}<input name="name" maxlength="40" placeholder="nombre" value="${esc(v?.name || n)}" style="width:130px" required><button class="btn sm ghost">Renombrar</button></form>
      <a class="btn sm ghost" href="/keys?f=all&v=${encodeURIComponent(n)}">Ver sus keys</a>
      ${hasAcc ? postBtn('/vendedores/act', { u: n, a: 'delete_acc' }, 'Borrar cuenta', 'bad', `¿Borrar la cuenta de ${n}? Ya no podrá entrar al panel y se revocan sus tokens API. Sus keys NO se borran y siguen funcionando.`) : ''}</div></div>`;
  }).join('') || '<div class="empty">Todavía no hay vendedores.</div>';
  const body = `<details class="card glass"><summary><b>Crear cuenta de vendedor</b></summary><form method="post" action="/vendedores/act" style="margin-top:14px">${hidden({ a: 'create' })}
    <div class="row"><div><label>Usuario (minúsculas, sin espacios)</label><input name="u" required pattern="[a-z0-9_]{3,20}" autocapitalize="none"></div><div><label>Nombre</label><input name="name" maxlength="40"></div></div>
    <div class="row"><div><label>Contraseña (mínimo 8)</label><input name="pw" type="text" minlength="8" required></div><div><label>Créditos (vacío = ilimitado)</label><input name="credits" type="number" min="0" step="1"></div></div>
    <p class="mut small">El vendedor entra al mismo panel con su usuario. Solo ve y crea sus propias keys; cada key gasta 1 crédito. No puede aprobar UDIDs ni sumar tiempo.</p>
    <button class="btn">Crear vendedor</button></form></details>
    <p class="mut small">Aquí también salen los vendedores que vienen en las keys migradas aunque no tengan cuenta, para que puedas pausar sus keys.</p>
    <input id="q" class="search" placeholder="Buscar vendedor…">${items}`;
  return page(env, me, '/vendedores', 'Vendedores', body, flashOf(url));
}

const mxDay = ms => new Date(ms).toLocaleDateString('en-CA', { timeZone: 'America/Mexico_City' });
async function viewVentas(env, me, url) {
  const keys = await loadKeys(env), t = now();
  const today = mxDay(t), month = today.slice(0, 7);
  const pm = new Date(Date.UTC(+month.slice(0, 4), +month.slice(5, 7) - 2, 1)).toISOString().slice(0, 7);
  const ranges = [['Hoy', x => mxDay(x) === today], ['7 días', x => t - x <= 7 * DAY], ['30 días', x => t - x <= 30 * DAY], ['Este mes', x => mxDay(x).slice(0, 7) === month], ['Mes pasado', x => mxDay(x).slice(0, 7) === pm]];
  const sales = [];
  for (const { key, r } of keys) {
    if (r.created) sales.push({ t: r.created, who: r.soldBy || r.vendor || 'admin', price: r.price || 0, key, kind: 'Nueva', secs: r.base || durSec(r) });
    for (const [rt, w, sx, pr] of r.renewals || []) sales.push({ t: rt, who: w || 'admin', price: pr || 0, key, kind: 'Renovación', secs: sx });
  }
  const by = {}, tot = ranges.map(() => ({ n: 0, m: 0, rn: 0 }));
  for (const sl of sales) {
    const row = by[sl.who] ||= ranges.map(() => ({ n: 0, m: 0, rn: 0 }));
    ranges.forEach(([, fn], i) => { if (fn(sl.t)) { for (const c of [row[i], tot[i]]) { c.n++; c.m += sl.price; if (sl.kind !== 'Nueva') c.rn++; } } });
  }
  const cell = c => `${c.n}${c.rn ? ` <span class="mut small">(${c.rn} ren.)</span>` : ''} · ${money(c.m)}`;
  const v2 = new Set(keys.filter(k => k.r.keyType === 'v2').map(k => k.key));
  const recent = sales.filter(x => x.kind !== 'Nueva' || v2.has(x.key)).sort((a, b) => b.t - a.t).slice(0, 60);
  const body = `<div class="grid">${ranges.map(([l], i) => stat(`${tot[i].n} · ${money(tot[i].m)}`, `Ventas ${l.toLowerCase()}${tot[i].rn ? ` (${tot[i].rn} renovaciones)` : ''}`)).join('')}</div>
  <div class="card glass"><h2>Por vendedor</h2><div class="tw"><table><thead><tr><th>Quién</th>${ranges.map(([l]) => `<th>${l}</th>`).join('')}</tr></thead><tbody>
  ${Object.entries(by).sort((a, b) => b[1][2].m - a[1][2].m || b[1][2].n - a[1][2].n).map(([w, row]) => `<tr><td>${esc(w)}</td>${row.map(c => `<td>${cell(c)}</td>`).join('')}</tr>`).join('') || `<tr><td colspan="${ranges.length + 1}" class="mut">Sin ventas todavía.</td></tr>`}</tbody></table></div></div>
  <div class="card glass"><h2>Últimos movimientos</h2><div class="tw"><table><thead><tr><th>Key</th><th>Tipo</th><th>Tiempo</th><th>Precio</th><th>Quién</th><th>Fecha</th></tr></thead><tbody>
  ${recent.map(x => `<tr><td class="mono"><a href="${keyLink(x.key)}">${esc(x.key)}</a></td><td>${x.kind}</td><td>${x.secs ? fmtDur(x.secs) : 'Permanente'}</td><td>${money(x.price)}</td><td>${esc(x.who)}</td><td>${fmtDate(x.t)}</td></tr>`).join('') || '<tr><td colspan="6" class="mut">Nada todavía.</td></tr>'}</tbody></table></div></div>
  <p class="mut small">Cuenta keys nuevas y renovaciones (panel, API y vendedores). El precio es el que pongas al crear o renovar. Las keys migradas solo cuentan si tienen fecha de creación.</p>`;
  return page(env, me, '/ventas', 'Ventas', body, flashOf(url));
}

async function viewSistema(env, me, url) {
  const c = await getCfg(env), n = c.notice || {}, modes = await getModes(env);
  const lv = v => `<option value="${v}" ${n.level === v ? 'selected' : ''}>${{ info: 'Información', warn: 'Advertencia', ok: 'Buenas noticias' }[v]}</option>`;
  const backups = (await env.KEYS.list({ prefix: BKP, limit: 30 })).keys.sort((a, b) => b.name.localeCompare(a.name));
  const body = `
  <div class="card glass"><h2>Mantenimiento</h2><p class="mut small">Bloquea la app para todos y <b>congela el tiempo</b> de todas las keys mientras esté activo.</p>
    ${c.maintenance.on ? `<p><span class="chip c-on">ACTIVO</span> desde ${fmtDate((c.freezes || []).find(f => f.why === 'mant' && f.to == null)?.from)}</p>${postBtn('/sistema/estado', { a: 'mant_off' }, 'Quitar mantenimiento', 'ok')}`
      : `<form method="post" action="/sistema/estado">${hidden({ a: 'mant_on' })}<label>Mensaje para los clientes</label><input name="msg" maxlength="160" value="${esc(c.maintenance.msg)}" placeholder="Estamos actualizando, vuelve en un rato. Tu tiempo no corre."><button class="btn warn wide">Activar mantenimiento</button></form>`}</div>
  <div class="card glass"><h2>Pausar todas las keys</h2><p class="mut small">Nadie con key puede entrar y el tiempo de todas se congela. Al reanudar, cada cliente recupera el tiempo exacto.</p>
    ${c.pauseAll.on ? `<p><span class="chip c-paused">PAUSADAS</span> desde ${fmtDate((c.freezes || []).find(f => f.why === 'all' && f.to == null)?.from)}</p>${postBtn('/sistema/estado', { a: 'all_off' }, 'Reanudar todas', 'ok')}`
      : postBtn('/sistema/estado', { a: 'all_on' }, 'Pausar todas las keys', 'warn', '¿Pausar TODAS las keys? Nadie podrá entrar hasta que reanudes.')}</div>
  <form method="post" action="/sistema/juego" class="card glass"><h2>Juego y app</h2><p class="mut small">Lo que sale en la tarjeta <b>Info del juego</b> de Nyxel. Cámbialo aquí sin sacar otra IPA.</p>
    <div class="row"><div><label>OB</label><input name="ob" maxlength="12" placeholder="OB55" value="${esc(c.game?.ob)}"></div><div><label>Versión exacta</label><input name="version" maxlength="20" placeholder="1.132.21" value="${esc(c.game?.version)}"></div><div><label>Versión app del juego</label><input name="appVersion" maxlength="20" placeholder="1.132.1" value="${esc(c.game?.appVersion)}"></div>
    <div><label>Estado</label><select name="status">${Object.entries(GAME_ST).map(([k, l]) => `<option value="${k}" ${(c.game?.status || 'online') === k ? 'selected' : ''}>${l}</option>`).join('')}</select></div></div>
    <h3>Versión de Nyxel</h3><p class="mut small">Si pones un <b>build mínimo</b>, quien tenga una IPA más vieja no entra y la app le dice que actualice con tu link. Déjalo en 0 para no exigir nada.</p>
    <div class="row"><div><label>Build mínimo</label><input name="minBuild" type="number" min="0" step="1" value="${c.app?.minBuild || 0}"></div><div><label>Última versión (texto)</label><input name="latest" maxlength="20" placeholder="2.0.1" value="${esc(c.app?.latest)}"></div></div>
    <div class="row"><div><label>Link para actualizar</label><input name="url" maxlength="300" placeholder="https://…" value="${esc(c.app?.url)}"></div><div><label>Mensaje</label><input name="msg" maxlength="160" placeholder="Hay una nueva versión, descárgala aquí." value="${esc(c.app?.msg)}"></div></div>
    <button class="btn">Guardar</button></form>
  <div class="card glass"><h2>Planes rápidos</h2><p class="mut small">Salen como botones al crear keys para no escribir duración y precio cada vez. Los vendedores también los ven (menos los permanentes).</p>
    ${(c.plans || []).map((pl, i) => `<div class="meta"><b>${esc(pl.name)}</b><span>${pl.secs ? fmtDur(pl.secs) : 'Permanente'}</span><span>${money(pl.price)}</span>${postBtn('/sistema/planes', { a: 'del', i }, 'Quitar', 'bad')}</div>`).join('') || '<p class="mut small">Sin planes todavía.</p>'}
    <form method="post" action="/sistema/planes" style="margin-top:12px">${hidden({ a: 'add' })}<div class="row"><div><label>Nombre</label><input name="name" maxlength="24" required placeholder="Semana"></div><div><label>Duración</label><input name="amount" type="number" step="any" min="1" max="3650" value="7"></div>
    <div><label>Unidad</label><select name="unit"><option value="days">Días</option><option value="hours">Horas</option><option value="perm">Permanente</option></select></div><div><label>Precio</label><input name="price" type="number" step="any" min="0" placeholder="0"></div></div><button class="btn sm">Agregar plan</button></form></div>
  <div class="card glass"><h2>Modos de inyección</h2><p class="mut small">La app muestra estos modos al usuario. El <b>ID</b> debe coincidir con el nombre interno del recurso en <a href="/files">Files</a> (para MAX se usa el ID tal cual; para FF normal se le añade <code>_ff</code>).</p>
    ${modes.map((m, i) => `<div class="meta"><span class="mono">${esc(m.id)}</span><b>${esc(m.label)}</b><span>${m.enabled ? '<span class="chip c-active">ON</span>' : '<span class="chip c-off">OFF</span>'}</span><span>MAX: ${m.enabledMax !== false ? '✓' : '✗'} · FF: ${m.enabledNormal !== false ? '✓' : '✗'}</span><span>${m.oneTime ? 'Un solo uso' : 'Reutilizable'}</span>${postBtn('/sistema/modos', { a: 'toggle', i }, m.enabled ? 'Desactivar' : 'Activar', 'ghost')}${postBtn('/sistema/modos', { a: 'del', i }, 'Quitar', 'bad')}</div>`).join('') || '<p class="mut small">Sin modos todavía. Crea un recurso en Files y luego agrega un modo aquí con el mismo ID.</p>'}
    <form method="post" action="/sistema/modos" style="margin-top:14px">${hidden({ a: 'add' })}<div class="row"><div><label>ID (nombre interno)</label><input name="id" maxlength="32" pattern="[a-zA-Z0-9_-]+" required placeholder="skin-premium"></div><div><label>Nombre visible</label><input name="label" maxlength="40" required placeholder="Skin Premium"></div></div>
    <div class="row"><label class="chk"><input type="checkbox" name="enabledMax" value="1" checked> FF MAX</label><label class="chk"><input type="checkbox" name="enabledNormal" value="1" checked> FF Normal</label><label class="chk"><input type="checkbox" name="oneTime" value="1"> Un solo uso</label></div>
    <div class="row"><div><label>Aviso (título, opcional)</label><input name="noticeTitle" maxlength="60"></div><div><label>Aviso (cuerpo, opcional)</label><input name="noticeBody" maxlength="200"></div></div>
    <button class="btn sm">Agregar modo</button></form></div>
  <form method="post" action="/sistema/ajustes">
  <div class="card glass"><h2>Anuncio en la app</h2><p class="mut small">Sale como aviso glass al abrir Nyxel.</p>
    <label class="chk"><input type="checkbox" name="n_on" value="1" ${n.on ? 'checked' : ''}> Mostrar anuncio</label>
    <div class="row"><div><label>Título</label><input name="n_title" maxlength="60" value="${esc(n.title)}"></div><div><label>Tipo</label><select name="n_level">${lv('info')}${lv('warn')}${lv('ok')}</select></div></div>
    <label>Mensaje</label><textarea name="n_body" rows="3" maxlength="400">${esc(n.body)}</textarea></div>
  <div class="card glass"><h2>Botón "Comprar key"</h2><label>Link de WhatsApp</label><input name="whatsapp" maxlength="200" placeholder="https://wa.me/52…" value="${esc(c.whatsapp)}"></div>
  <button class="btn">Guardar ajustes</button></form>
  <div class="card glass" style="margin-top:14px"><h2>Respaldos</h2><p class="mut small">Se hace uno solo cada día (keys, UDIDs y vendedores) y se guardan 15 días.</p>
    <div class="acts">${postBtn('/sistema/respaldo', {}, 'Hacer respaldo ahora', 'ghost')}<a class="btn sm ghost" href="/sistema/descargar?d=live">Descargar todo ahora (JSON)</a></div>
    ${backups.map(b => `<div class="meta"><span class="mono">${esc(b.name.slice(BKP.length))}</span><span>${b.metadata?.n ?? '?'} keys</span><a href="/sistema/descargar?d=${encodeURIComponent(b.name.slice(BKP.length))}">Descargar</a></div>`).join('') || '<p class="mut small">Todavía no hay respaldos.</p>'}</div>`;
  return page(env, me, '/sistema', 'Sistema', body, flashOf(url));
}

async function viewApiTokens(env, me, url, shown) {
  const toks = (await listAll(env, AP)).map(k => k.name);
  const vals = await getMany(env, toks);
  const vendors = await loadVendors(env);
  const items = toks.map((n, i) => ({ id: n.slice(AP.length), t: vals[i] })).filter(x => x.t && !x.t.revoked).sort((a, b) => b.t.created - a.t.created).map(({ id, t }) => `<div class="item glass"><div class="ihead"><b>${esc(t.name)}</b><span class="mut small mono">nxk_…${esc(t.tail || '')}</span></div>
    <div class="meta"><span>Permisos <b>${['create', 'check', 'pause'].filter(p => t.perms?.[p]).map(p => ({ create: 'crear', check: 'consultar', pause: 'pausar' }[p])).join(', ') || 'ninguno'}</b></span>${t.vendor ? `<span>Solo vendedor <b>${esc(t.vendor)}</b></span>` : '<span>Todas las keys</span>'}<span>Creado <b>${fmtDate(t.created)}</b></span><span>Último uso <b>${fmtDate(t.last)}</b></span></div>
    <div class="acts">${postBtn('/api-tokens', { a: 'revoke', id }, 'Revocar', 'bad', `¿Revocar el token ${t.name}? Lo que lo use dejará de funcionar.`)}</div></div>`).join('') || '<div class="empty">No hay tokens.</div>';
  const host = url.origin;
  const body = `${shown ? `<div class="card glass"><h2>Token creado</h2><p class="mut small">Cópialo ahora. <b>No se vuelve a mostrar.</b></p><div class="udid mono">${esc(shown)}</div><button class="btn" data-copy="${esc(shown)}">Copiar token</button></div>` : ''}
  <details class="card glass" ${shown ? '' : 'open'}><summary><b>Crear token</b></summary><form method="post" action="/api-tokens" style="margin-top:14px">${hidden({ a: 'create' })}
    <div class="row"><div><label>Nombre</label><input name="name" maxlength="40" required placeholder="Bot dispensador"></div><div><label>Limitar a un vendedor (opcional)</label><select name="vendor"><option value="">Todas las keys</option>${Object.keys(vendors).map(v => `<option value="${esc(v)}">${esc(v)}</option>`).join('')}</select></div></div>
    <label class="chk"><input type="checkbox" name="p_create" value="1" checked> Crear keys</label><label class="chk"><input type="checkbox" name="p_check" value="1" checked> Consultar keys</label><label class="chk"><input type="checkbox" name="p_pause" value="1"> Pausar / reanudar keys</label>
    <button class="btn">Crear token</button></form></details>
  ${items}
  <div class="card glass"><h2>Cómo usarla</h2><p class="mut small">Manda el token en el encabezado <code>Authorization: Bearer nxk_…</code>.</p>
<pre>Crear keys
POST ${esc(host)}/api/v1/keys
{"count": 1, "days": 7, "note": "cliente", "price": 150}
(usa "hours": 12 o "permanent": true si quieres)
→ {"success": true, "keys": ["NX-XXXX-XXXX"]}

Consultar una key
GET ${esc(host)}/api/v1/keys/NX-XXXX-XXXX
→ {"success": true, "data": {"state": "active", "remaining_seconds": …}}

Pausar / reanudar
POST ${esc(host)}/api/v1/keys/NX-XXXX-XXXX/pause
POST ${esc(host)}/api/v1/keys/NX-XXXX-XXXX/resume</pre></div>`;
  return page(env, me, '/api-tokens', 'API', body, flashOf(url));
}

async function viewPapelera(env, me, url) {
  const ks = (await listAll(env, TP)).map(k => k.name);
  const vals = await getMany(env, ks);
  const items = ks.map((n, i) => ({ key: n.slice(TP.length), r: vals[i] })).filter(x => x.r).sort((a, b) => (b.r.trashedAt || 0) - (a.r.trashedAt || 0)).map(({ key, r }) => `<div class="item glass" data-q="${esc((key + ' ' + (r.note || '') + ' ' + (r.vendor || '')).toUpperCase())}"><div class="ihead"><span class="mono">${esc(key)}</span><span class="mut small">Borrada ${fmtDate(r.trashedAt)}${r.trashedBy ? ' por ' + esc(r.trashedBy) : ''}</span></div>
    <div class="meta"><span>Plan <b>${planLabel(durSec(r))}</b></span>${r.vendor ? `<span>Vendedor <b>${esc(r.vendor)}</b></span>` : ''}${r.note ? `<span>Nota <b>${esc(r.note)}</b></span>` : ''}<span>Se borra sola <b>${fmtDate((r.trashedAt || 0) + 7 * DAY)}</b></span></div>
    <div class="acts">${postBtn('/papelera', { key, a: 'restore' }, 'Restaurar', 'ok')}${postBtn('/papelera', { key, a: 'purge' }, 'Borrar para siempre', 'bad', `¿Borrar ${key} para siempre?`)}</div></div>`).join('') || '<div class="empty">La papelera está vacía.</div>';
  return page(env, me, '/papelera', 'Papelera', `<p class="mut">Las keys borradas se quedan aquí 7 días.</p><input id="q" class="search" placeholder="Buscar…">${items}`, flashOf(url));
}

async function viewReportes(env, me, url) {
  const id = url.searchParams.get('id');
  if (id) {
    const r = await getJSON(env, REPP + id);
    if (!r) return back('/reportes', 'Ese reporte ya no existe', 1);
    return page(env, me, '/reportes', 'Reporte', `<div class="card glass"><div class="meta" style="margin:0 0 10px"><span>Key <b class="mono">${esc(r.key)}</b></span><span>UDID <b class="mono">${esc(r.udid)}</b></span>${r.model ? `<span>${esc(r.model)}</span>` : ''}<span>${fmtDate(r.ts)}</span></div>
      <button class="btn sm ghost" data-copy="${esc(r.text)}">Copiar</button> <a class="btn sm ghost" href="/reportes">Volver</a><pre>${esc(r.text)}</pre></div>`);
  }
  const ks = (await env.KEYS.list({ prefix: REPP, limit: 200 })).keys;
  const items = ks.map(k => `<a class="item glass" style="display:block;text-decoration:none" href="/reportes?id=${encodeURIComponent(k.name.slice(REPP.length))}"><div class="ihead"><span class="mono">${esc(k.metadata?.k || '')}</span><span class="mut small">${fmtDate(k.metadata?.t)}</span></div><div class="meta"><span>${k.metadata?.n || 0} caracteres</span></div></a>`).join('') || `<div class="empty">Todavía no llegan reportes. Los clientes los envían desde Cuenta → Logs.</div>`;
  return page(env, me, '/reportes', 'Reportes', `<p class="mut">Logs enviados desde la app. Se borran solos a los 30 días.</p>${items}`, flashOf(url));
}

async function viewActividad(env, me, url) {
  const GR = { all: ['Todo', null], acc: ['Accesos al panel', ['acceso', 'acceso_fallido']], keys: ['Keys', ['key_activada', 'compartida', 'api']], udid: ['UDIDs', ['udid_nuevo']], panel: ['Cambios', ['admin', 'vendedor', 'sistema']], rep: ['Reportes', ['reporte']] };
  const f = GR[url.searchParams.get('f')] ? url.searchParams.get('f') : 'all';
  const ks = (await env.KEYS.list({ prefix: LOGP, limit: 1000 })).keys;
  const want = GR[f][1], pick = ks.filter(k => !want || want.includes(k.metadata?.y)).slice(0, 200);
  const vals = await getMany(env, pick.map(k => k.name));
  const L = { udid_nuevo: 'UDID nuevo', key_activada: 'Key activada', reporte: 'Reporte', admin: 'Panel', vendedor: 'Vendedor', api: 'API', sistema: 'Sistema', acceso: 'Entrada', acceso_fallido: 'Entrada fallida', compartida: 'Otro iPhone' };
  const C = { udid_nuevo: 'pending', key_activada: 'active', sistema: 'soon', acceso: 'approved', acceso_fallido: 'rejected', compartida: 'rejected' };
  const tabs = Object.entries(GR).map(([k, [l]]) => `<a href="/actividad?f=${k}" class="${k === f ? 'on' : ''}">${l}</a>`).join('');
  const items = vals.filter(v => v && (!want || want.includes(v.type))).map(v => `<div class="item glass"><div class="ihead"><span class="chip c-${C[v.type] || 'paused'}">${esc(L[v.type] || v.type)}</span><span class="mut small">${fmtDate(v.ts)}</span></div><div class="meta"><span class="mono">${esc(v.detail)}</span></div></div>`).join('') || `<div class="empty">Nada por aquí.</div>`;
  return page(env, me, '/actividad', 'Actividad', `<p class="mut">Últimos 15 días.</p><div class="tabs">${tabs}</div>${items}`, flashOf(url));
}
async function viewCuenta(env, me, url, codes) {
  let tfa = '';
  if (me.admin) {
    const o = await getJSON(env, APW) || {};
    if (codes) tfa = `<div class="card glass narrow"><h2>Códigos de respaldo</h2><p class="mut small"><b>Guárdalos ahora, no se vuelven a mostrar.</b> Si pierdes tu celular, cada uno te deja entrar una sola vez en lugar del código de 6 números.</p><div class="newkeys mono">${codes.map(c => `<div>${c.slice(0, 5)}-${c.slice(5)}</div>`).join('')}</div><button class="btn" data-copy="${esc(codes.map(c => c.slice(0, 5) + '-' + c.slice(5)).join('\n'))}">Copiar códigos</button></div>`;
    else if (o.tfa?.on) tfa = `<form method="post" action="/cuenta/2fa" class="card glass narrow">${hidden({ a: 'off' })}<h2>Verificación en 2 pasos <span class="chip c-on">ACTIVA</span></h2><p class="mut small">Al entrar te pide tu contraseña y el código de 6 números de tu app. Te quedan <b>${(o.tfa.rec || []).length}</b> códigos de respaldo.</p>
      <label>Contraseña</label><input type="password" name="cur" required><div style="height:10px"></div><label>Código actual</label><input name="code" inputmode="numeric" required><button class="btn bad wide">Desactivar</button></form>`;
    else if (o.tfaPending && url.searchParams.get('tfa')) {
      const uri = `otpauth://totp/Nyxel:admin?secret=${o.tfaPending}&issuer=Nyxel&digits=6&period=30`;
      tfa = `<form method="post" action="/cuenta/2fa" class="card glass narrow">${hidden({ a: 'confirm' })}<h2>Activar verificación en 2 pasos</h2>
      <ol class="steps"><li>Abre <b>Google Authenticator</b> (o Authy) → <b>+</b> → <b>Ingresar clave de configuración</b>.</li><li>Nombre: <b>Nyxel</b>. Clave: la de abajo. Tipo: <b>basado en tiempo</b>.</li><li>Escribe aquí el código de 6 números que te sale.</li></ol>
      <div class="udid mono">${o.tfaPending.match(/.{1,4}/g).join(' ')}</div><div class="acts"><button class="btn sm ghost" data-copy="${o.tfaPending}">Copiar clave</button><a class="btn sm ghost" href="${uri}">Abrir en la app</a></div>
      <div style="height:10px"></div><label>Código de 6 números</label><input name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" required><button class="btn wide">Activar</button></form>`;
    } else tfa = `<div class="card glass narrow"><h2>Verificación en 2 pasos</h2><p class="mut small">Aunque alguien saque tu contraseña, no podrá entrar sin el código de tu celular. Recomendado.</p>${postBtn('/cuenta/2fa', { a: 'start' }, 'Activar', 'ok')}</div>`;
  }
  const body = `${tfa}<form method="post" action="/cuenta" class="card glass narrow"><h2>Cambiar contraseña</h2>
    <label>Contraseña actual</label><input type="password" name="cur" required autocomplete="current-password">
    <div style="height:10px"></div><label>Nueva contraseña (mínimo 10)</label><input type="password" name="new1" minlength="10" required autocomplete="new-password">
    <div style="height:10px"></div><label>Repite la nueva</label><input type="password" name="new2" minlength="10" required autocomplete="new-password">
    <button class="btn wide">Cambiar</button></form>
    <div class="card glass narrow"><h2>Sesiones</h2><p class="mut small">Saca tu cuenta de cualquier otro celular o computadora donde hayas entrado. Aquí sigues dentro.</p>
    ${postBtn('/cuenta/sesiones', {}, 'Cerrar sesión en todos los demás', 'warn', '¿Cerrar tu sesión en todos los otros dispositivos?')}</div>`;
  return page(env, me, '/cuenta', 'Cuenta', body, flashOf(url));
}

// ---------- Acciones ----------
async function form(req) { const f = await req.formData(); return k => String(f.get(k) ?? '').trim(); }

async function doKeysNew(req, env, me, url) {
  const g = await form(req);
  let count = Math.min(100, Math.max(1, parseInt(g('count'), 10) || 1));
  const unit = g('unit'), amount = Math.min(3650, Math.max(1, parseFloat(g('amount')) || 1));
  if (unit === 'perm' && !me.admin) return back('/keys', 'No puedes crear keys permanentes', 1);
  const secs = unit === 'perm' ? 0 : Math.round(amount * (unit === 'hours' ? 3600 : 86400));
  let name = '';
  if (g('name')) {
    name = normKey(g('name'));
    if (count !== 1) return back('/keys', 'El nombre personalizado solo se puede usar creando 1 key', 1);
    if (!RE_KEY.test(name) || !/[A-Z0-9]/.test(name)) return back('/keys', 'Nombre no válido: solo letras, números y guiones (4 a 40)', 1);
    if (await env.KEYS.get(KP + name) || await env.KEYS.get(TP + name)) return back('/keys', `Ya existe una key ${name} (o está en la papelera)`, 1);
  }
  let vendor = me.admin ? clip(g('vendor'), 40) : me.user;
  if (!me.admin) {
    const v = await getJSON(env, VP + me.user);
    if (v.credits != null && v.credits < count) return back('/keys', v.credits ? `Solo te quedan ${v.credits} créditos` : 'Ya no tienes créditos. Pídele más al administrador.', 1);
    if (v.credits != null) { v.credits -= count; await putJSON(env, VP + me.user, v); me.vendor = v; }
  }
  const out = await createKeys(env, count, secs, { name, note: g('note'), client: g('client'), vendor, trial: g('trial') === '1', price: g('price'), soldBy: me.admin ? (vendor || 'admin') : me.user });
  await ev(env, me.admin ? 'admin' : 'vendedor', `${me.user} creó ${count} key(s) · ${secs ? fmtDur(secs) : 'permanente'}${name ? ' · ' + name : ''}`);
  url.searchParams.set('f', 'unused');
  return viewKeys(env, me, url, out);
}

const safeRet = s => /^\/keys(\/ver)?(\?[A-Za-z0-9=&%._~!'()*-]*)?$/.test(s) ? s : '/keys';
// Aplica una acción a un registro de key en memoria. Regresa texto o {err}.
function applyKeyAction(rec, a, me, t, o, ctx) {
  if (a === 'pause') { if (rec.paused) return { err: 'ya estaba pausada' }; setKeyPaused(rec, true, t); return 'pausada: su tiempo está congelado'; }
  if (a === 'resume') { if (!rec.paused) return { err: 'no estaba pausada' }; setKeyPaused(rec, false, t); return 'reanudada'; }
  if (a === 'reset') { if (!rec.udid && !rec.hwid && !rec.sePub) return { err: 'no tenía dispositivo' }; rec.udid = ''; rec.hwid = ''; if (rec.device) delete rec.device.hwid; delete rec.shared; delete rec.sePub; return 'liberada: se puede usar en otro iPhone'; }
  if (a === 'clear_shared') { if (!rec.shared) return { err: 'no tenía aviso' }; delete rec.shared; return 'aviso de otro iPhone quitado'; }
  if (a === 'add' && me.admin) {
    const days = o.days;
    if (!isFinite(days) || !days) return { err: 'pon cuántos días sumar' };
    const cur = durSec(rec);
    if (!cur) return { err: 'es permanente' };
    rec.durationSeconds = Math.max(3600, cur + Math.round(days * 86400));
    rec.days = Math.floor(rec.durationSeconds / 86400);
    return `${days > 0 ? '+' : ''}${days} días · ahora tiene ${fmtDur(remainingSec(rec, ctx))}`;
  }
  if (a === 'renew') {
    const d = durSec(rec);
    if (!d) return { err: 'es permanente' };
    const base = rec.base || d;
    let add = base;
    if (rec.activated) { const e = expiresAt(rec, ctx); if (e && e <= t) add += Math.ceil((t - e) / 1000); }
    rec.base = base; rec.durationSeconds = d + add; rec.days = Math.floor(rec.durationSeconds / 86400);
    const price = isFinite(o.price) && o.price >= 0 ? o.price : (rec.price || 0);
    rec.renewals = [...(rec.renewals || []), [t, me.admin ? (rec.vendor || 'admin') : me.user, base, price]].slice(-100);
    return `renovada +${fmtDur(base)} · ahora tiene ${fmtDur(remainingSec(rec, ctx))}`;
  }
  return { err: 'acción no válida' };
}
async function trashKey(env, key, rec, who, t) {
  addHist(rec, who, 'Mandada a la papelera', t);
  await putJSON(env, TP + key, { ...rec, trashedAt: t, trashedBy: who }, { expirationTtl: 7 * 86400 });
  await env.KEYS.delete(KP + key);
}
const histText = (msg, extra = '') => msg.split(':')[0].replace(/^./, c => c.toUpperCase()) + extra;
const optPrice = v => v === '' || v == null ? NaN : Math.max(0, +v);

async function doKeysAct(req, env, me) {
  const g = await form(req), key = normKey(g('key')), a = g('a');
  const ret = safeRet(g('ret') || '/keys');
  const rec = RE_KEY.test(key) ? await getJSON(env, KP + key) : null;
  if (!rec || (!me.admin && rec.vendor !== me.user)) return back(ret.startsWith('/keys/ver') ? '/keys' : ret, 'Esa key no existe', 1);
  const t = now(), who = me.admin ? 'admin' : me.user, type = me.admin ? 'admin' : 'vendedor';
  if (a === 'delete') {
    await trashKey(env, key, rec, who, t);
    await ev(env, type, `${who} mandó ${key} a la papelera`);
    return back(ret.startsWith('/keys/ver') ? '/keys' : ret, `Key ${key} enviada a la papelera`);
  }
  let v = null;
  if (a === 'renew' && !me.admin) {
    v = await getJSON(env, VP + me.user);
    if (v.credits != null && v.credits < 1) return back(ret, 'Ya no tienes créditos para renovar. Pídele más al administrador.', 1);
  }
  const ctx = a === 'add' || a === 'renew' ? await loadCtx(env) : null;
  const msg = applyKeyAction(rec, a, me, t, { days: parseFloat(g('days')), price: optPrice(g('price')) }, ctx);
  if (msg.err) return back(ret, `${key}: ${msg.err}`, 1);
  addHist(rec, who, histText(msg), t);
  await putJSON(env, KP + key, rec);
  if (v && v.credits != null) { v.credits -= 1; await putJSON(env, VP + me.user, v); }
  await ev(env, type, `${who}: ${key} ${msg}`);
  return back(ret, `Key ${key} ${msg}`);
}

async function doKeysBulk(req, env, me) {
  const f = await req.formData(), a = String(f.get('a') || ''), ret = safeRet(String(f.get('ret') || '/keys'));
  const keys = [...new Set(f.getAll('keys').map(normKey).filter(k => RE_KEY.test(k)))];
  if (!keys.length) return back(ret, 'No marcaste ninguna key', 1);
  if (keys.length > 100) return back(ret, 'Máximo 100 keys por vez', 1);
  if (!['pause', 'resume', 'reset', 'delete', 'add', 'renew'].includes(a) || (a === 'add' && !me.admin)) return back(ret, 'Acción no válida', 1);
  const days = parseFloat(f.get('days'));
  if (a === 'add' && (!isFinite(days) || !days)) return back(ret, 'Pon cuántos días sumar', 1);
  let v = null;
  if (a === 'renew' && !me.admin) {
    v = await getJSON(env, VP + me.user);
    if (v.credits != null && v.credits < keys.length) return back(ret, `Para renovar ${keys.length} keys necesitas ${keys.length} créditos (tienes ${v.credits})`, 1);
  }
  const t = now(), who = me.admin ? 'admin' : me.user, ctx = await loadCtx(env);
  const recs = await getMany(env, keys.map(k => KP + k));
  let ok = 0, skip = 0;
  for (let i = 0; i < keys.length; i++) {
    const rec = recs[i];
    if (!rec || (!me.admin && rec.vendor !== me.user)) { skip++; continue; }
    if ((a === 'pause' || a === 'resume') && keyState(rec, ctx) === 'expired') { skip++; continue; }
    if (a === 'delete') { await trashKey(env, keys[i], rec, who, t); ok++; continue; }
    const msg = applyKeyAction(rec, a, me, t, { days, price: NaN }, ctx);
    if (msg.err) { skip++; continue; }
    addHist(rec, who, histText(msg, ' (en grupo)'), t);
    await putJSON(env, KP + keys[i], rec); ok++;
  }
  if (v && v.credits != null && ok && a === 'renew') { v.credits = Math.max(0, v.credits - ok); await putJSON(env, VP + me.user, v); }
  const L = { pause: 'pausadas', resume: 'reanudadas', reset: 'liberadas', delete: 'mandadas a la papelera', add: `con ${days > 0 ? '+' : ''}${days} días`, renew: 'renovadas con su mismo plan' };
  const m = `${ok} key(s) ${L[a]}${skip ? ` · ${skip} sin cambio` : ''}`;
  await ev(env, me.admin ? 'admin' : 'vendedor', `${who} en grupo: ${m}`);
  return back(ret, m, !ok);
}

async function doMisKeys(req, env, me) {
  const g = await form(req), a = g('a'), t = now();
  const v = await getJSON(env, VP + me.user);
  if (a === 'pause') { if (!v.paused) { v.paused = true; v.pausedBy = 'self'; startFreeze(v, 'vend', t); } }
  else if (a === 'resume') {
    if (v.paused && v.pausedBy === 'admin') return back('/', 'El administrador pausó tus keys; solo él puede reanudarlas', 1);
    v.paused = false; delete v.pausedBy; endFreeze(v, 'vend', t);
  } else return back('/', 'Acción no válida', 1);
  await putJSON(env, VP + me.user, v);
  await ev(env, 'vendedor', `${me.user} ${a === 'pause' ? 'pausó' : 'reanudó'} todas sus keys`);
  return back('/', a === 'pause' ? 'Tus keys quedaron pausadas y su tiempo congelado' : 'Tus keys se reanudaron');
}

async function doUdidsAct(req, env) {
  const g = await form(req), a = g('a'), f = g('f') || 'pending', udid = normUdid(g('udid'));
  const ret = `/udids?f=${encodeURIComponent(f)}`;
  if (a === 'approve_all') {
    const pend = (await listAll(env, UP)).filter(k => k.metadata?.s === 'pending').map(k => k.name).slice(0, 100);
    const vals = await getMany(env, pend); let n = 0;
    for (let i = 0; i < pend.length; i++) { const u = vals[i]; if (!u || u.status !== 'pending') continue; u.status = 'approved'; u.decidedAt = now(); await putUdid(env, pend[i].slice(UP.length), u); n++; }
    await ev(env, 'admin', `Aprobó ${n} UDID(s) pendientes de un jalón`);
    return back(ret, `${n} UDID(s) aprobados`);
  }
  if (!RE_UDID.test(udid)) return back(ret, 'UDID no válido', 1);
  let u = await getJSON(env, UP + udid);
  if (a === 'delete') { if (u?.status === 'blocked') return back(ret, 'Primero desbloquéalo', 1); await env.KEYS.delete(UP + udid); await ev(env, 'admin', `Borró UDID ${udid}`); return back(ret, 'UDID borrado'); }
  if (a === 'block' || a === 'block_add') {
    u = u || { created: now(), lastSeen: 0 };
    if (a === 'block_add' && g('note')) u.note = clip(g('note'), 80);
    u.status = 'blocked'; u.decidedAt = now();
    await putUdid(env, udid, u); await ev(env, 'admin', `UDID ${udid} bloqueado`);
    return back(ret, 'UDID bloqueado: ya no podrá entrar con ninguna key');
  }
  if (a === 'unblock') { if (!u || u.status !== 'blocked') return back(ret, 'No estaba bloqueado', 1); u.status = 'rejected'; u.decidedAt = now(); await putUdid(env, udid, u); await ev(env, 'admin', `UDID ${udid} desbloqueado`); return back(ret, 'UDID desbloqueado (quedó como rechazado)'); }
  if (u?.status === 'blocked' && (a === 'add' || a === 'approve')) return back(ret, 'Ese UDID está bloqueado. Desbloquéalo primero.', 1);
  if (a === 'add') { u = u || { created: now(), lastSeen: 0 }; u.note = clip(g('note'), 80) || u.note || ''; u.status = 'approved'; }
  else if (!u) return back(ret, 'Ese UDID no existe', 1);
  else if (a === 'approve') u.status = 'approved';
  else if (a === 'reject') u.status = 'rejected';
  else return back(ret, 'Acción no válida', 1);
  u.decidedAt = now();
  await putUdid(env, udid, u);
  const msg = u.status === 'approved' ? 'aprobado' : 'rechazado';
  await ev(env, 'admin', `UDID ${udid} ${msg}`);
  return back(ret, `UDID ${msg}`);
}

async function doVendedores(req, env) {
  const g = await form(req), a = g('a'), t = now();
  const user = a === 'create' ? g('u').toLowerCase() : g('u');
  if (!user || user.length > 40) return back('/vendedores', 'Vendedor no válido', 1);
  let v = await getJSON(env, VP + user);
  if (a === 'create') {
    if (!RE_USER.test(user) || user === 'admin') return back('/vendedores', 'Usuario no válido: 3 a 20 letras minúsculas, números o _', 1);
    if (v?.hash) return back('/vendedores', 'Ese usuario ya existe', 1);
    if (g('pw').length < 8) return back('/vendedores', 'La contraseña debe tener mínimo 8 caracteres', 1);
    const salt = rand(12), cr = g('credits');
    v = { ...(v || {}), user, name: clip(g('name'), 40) || user, salt, hash: await pwHash(env, salt, g('pw')), active: true, credits: cr === '' ? null : Math.max(0, parseInt(cr, 10) || 0), created: t, paused: v?.paused || false, freezes: v?.freezes || [] };
    await putJSON(env, VP + user, v);
    await ev(env, 'admin', `Creó vendedor ${user}`);
    return back('/vendedores', `Vendedor ${user} creado. Entra con su usuario en esta misma página.`);
  }
  v = v || { user, name: user, active: false, freezes: [], paused: false, created: t };
  let msg;
  if (a === 'pause') { if (!v.paused) { v.paused = true; v.pausedBy = 'admin'; startFreeze(v, 'vend', t); } msg = 'keys pausadas'; }
  else if (a === 'resume') { v.paused = false; delete v.pausedBy; endFreeze(v, 'vend', t); msg = 'keys reanudadas'; }
  else if (a === 'credits' && v.hash) { const n = parseInt(g('n'), 10); if (!n) return back('/vendedores', 'Pon cuántos créditos sumar o restar', 1); v.credits = Math.max(0, (v.credits ?? 0) + n); msg = `ahora tiene ${v.credits} créditos`; }
  else if (a === 'unlimited' && v.hash) { v.credits = null; msg = 'créditos ilimitados'; }
  else if (a === 'disable' && v.hash) { v.active = false; v.sv = (v.sv || 0) + 1; msg = 'sin acceso al panel'; }
  else if (a === 'enable' && v.hash) { v.active = true; msg = 'con acceso al panel'; }
  else if (a === 'password' && v.hash) { if (g('pw').length < 8) return back('/vendedores', 'Mínimo 8 caracteres', 1); v.salt = rand(12); v.hash = await pwHash(env, v.salt, g('pw')); v.sv = (v.sv || 0) + 1; msg = 'contraseña cambiada y sesiones cerradas'; }
  else if (a === 'rename') { const nm = clip(g('name'), 40); if (!nm) return back('/vendedores', 'Pon el nombre', 1); v.name = nm; msg = `ahora se llama ${nm}`; }
  else if (a === 'delete_acc' && v.hash) {
    delete v.hash; delete v.salt; v.active = false; v.credits = null; v.sv = (v.sv || 0) + 1;
    const ids = (await listAll(env, AP)).map(k => k.name), toks = await getMany(env, ids);
    let nt = 0;
    for (let i = 0; i < ids.length; i++) if (toks[i]?.vendor === user) { await env.KEYS.delete(ids[i]); nt++; }
    msg = `cuenta borrada${nt ? ` y ${nt} token(s) API revocados` : ''}. Sus keys siguen funcionando`;
    if (!v.paused && !(v.freezes || []).length) { await env.KEYS.delete(VP + user); await ev(env, 'admin', `Vendedor ${user}: ${msg}`); return back('/vendedores', `${user}: ${msg}`); }
  }
  else return back('/vendedores', 'Acción no válida', 1);
  await putJSON(env, VP + user, v);
  await ev(env, 'admin', `Vendedor ${user}: ${msg}`);
  return back('/vendedores', `${user}: ${msg}`);
}

async function doSistemaEstado(req, env) {
  const g = await form(req), a = g('a'), c = await getCfg(env), t = now();
  let msg;
  if (a === 'mant_on') { c.maintenance = { on: true, msg: clip(g('msg'), 160) }; startFreeze(c, 'mant', t); msg = 'Mantenimiento activado: el tiempo de las keys está congelado'; }
  else if (a === 'mant_off') { c.maintenance.on = false; endFreeze(c, 'mant', t); msg = 'Mantenimiento quitado: cada key recuperó el tiempo que estuvo congelada'; }
  else if (a === 'all_on') { c.pauseAll = { on: true }; startFreeze(c, 'all', t); msg = 'Todas las keys pausadas'; }
  else if (a === 'all_off') { c.pauseAll = { on: false }; endFreeze(c, 'all', t); msg = 'Todas las keys reanudadas con su tiempo completo'; }
  else return back('/sistema', 'Acción no válida', 1);
  await putCfg(env, c);
  await ev(env, 'sistema', msg);
  return back('/sistema', msg);
}

async function doSistemaAjustes(req, env) {
  const g = await form(req), c = await getCfg(env);
  const prev = c.notice || {};
  const notice = { on: g('n_on') === '1', title: clip(g('n_title'), 60), body: clip(g('n_body'), 400), level: ['info', 'warn', 'ok'].includes(g('n_level')) ? g('n_level') : 'info' };
  notice.id = (prev.title === notice.title && prev.body === notice.body && prev.id) ? prev.id : rand(6);
  const wa = g('whatsapp');
  if (wa && !/^https:\/\/(wa\.me|api\.whatsapp\.com|chat\.whatsapp\.com)\//.test(wa)) return back('/sistema', 'El link de WhatsApp debe empezar con https://wa.me/', 1);
  c.notice = notice; c.whatsapp = wa;
  await putCfg(env, c);
  await ev(env, 'admin', `Ajustes guardados · anuncio ${notice.on ? 'activo' : 'apagado'}`);
  return back('/sistema', 'Guardado');
}

async function doJuego(req, env) {
  const g = await form(req), c = await getCfg(env);
  const url = g('url');
  if (url && !/^https:\/\/[^\s"'<>]+$/.test(url)) return back('/sistema', 'El link para actualizar debe empezar con https://', 1);
  c.game = { ob: clip(g('ob'), 12), version: clip(g('version'), 20), appVersion: clip(g('appVersion'), 20), status: GAME_ST[g('status')] ? g('status') : 'online' };
  c.app = { minBuild: Math.max(0, parseInt(g('minBuild'), 10) || 0), latest: clip(g('latest'), 20), url: clip(url, 300), msg: clip(g('msg'), 160) };
  delete c.lockUid;
  if (c.app.minBuild && !c.app.url) return back('/sistema', 'Si pones build mínimo, pon también el link para actualizar', 1);
  await putCfg(env, c);
  await ev(env, 'admin', `Juego/app: ${c.game.ob || '—'} ${GAME_ST[c.game.status]} · build mínimo ${c.app.minBuild}`);
  return back('/sistema', 'Guardado');
}
async function doModos(req, env) {
  const g = await form(req), a = g('a'), modes = await getModes(env);
  if (a === 'add') {
    const id = clip(g('id'), 32).replace(/[^a-zA-Z0-9_-]/g, '');
    const label = clip(g('label'), 40);
    if (!id || !label) return back('/sistema', 'ID y nombre son obligatorios', 1);
    if (modes.some(m => m.id === id)) return back('/sistema', `Ya existe un modo con ID "${id}"`, 1);
    modes.push({
      id, label, enabled: true,
      enabledMax: g('enabledMax') === '1', enabledNormal: g('enabledNormal') === '1',
      oneTime: g('oneTime') === '1', accessTier: 'basic',
      noticeTitle: clip(g('noticeTitle'), 60), noticeBody: clip(g('noticeBody'), 200),
      noticeLevel: 'yellow', noticeEnabled: !!(g('noticeTitle'))
    });
    await putModes(env, modes);
    await ev(env, 'admin', `Modo creado: ${id} (${label})`);
    return back('/sistema', `Modo "${label}" creado`);
  }
  const i = parseInt(g('i'), 10);
  if (isNaN(i) || i < 0 || i >= modes.length) return back('/sistema', 'Índice inválido', 1);
  if (a === 'del') {
    const removed = modes.splice(i, 1)[0];
    await putModes(env, modes);
    await ev(env, 'admin', `Modo eliminado: ${removed.id}`);
    return back('/sistema', `Modo "${removed.label}" eliminado`);
  }
  if (a === 'toggle') {
    modes[i].enabled = !modes[i].enabled;
    await putModes(env, modes);
    await ev(env, 'admin', `Modo ${modes[i].id} ${modes[i].enabled ? 'activado' : 'desactivado'}`);
    return back('/sistema', `Modo "${modes[i].label}" ${modes[i].enabled ? 'activado' : 'desactivado'}`);
  }
  return back('/sistema', 'Acción no reconocida', 1);
}

async function doPlanes(req, env) {
  const g = await form(req), a = g('a'), c = await getCfg(env);
  c.plans = Array.isArray(c.plans) ? c.plans : [];
  if (a === 'del') { const i = parseInt(g('i'), 10); if (!(i >= 0 && i < c.plans.length)) return back('/sistema', 'Ese plan no existe', 1); const [x] = c.plans.splice(i, 1); await putCfg(env, c); return back('/sistema', `Plan ${x.name} quitado`); }
  if (a !== 'add') return back('/sistema', 'Acción no válida', 1);
  const name = clip(g('name'), 24), unit = g('unit'), amount = parseFloat(g('amount'));
  if (!name) return back('/sistema', 'Ponle nombre al plan', 1);
  if (c.plans.length >= 12) return back('/sistema', 'Máximo 12 planes', 1);
  if (unit !== 'perm' && !(amount >= 1 && amount <= 3650)) return back('/sistema', 'Duración no válida', 1);
  const secs = unit === 'perm' ? 0 : Math.round(amount * (unit === 'hours' ? 3600 : 86400));
  c.plans.push({ name, secs, price: Math.max(0, +g('price') || 0) });
  await putCfg(env, c); await ev(env, 'admin', `Agregó plan ${name}`);
  return back('/sistema', `Plan ${name} agregado`);
}

async function doBackup(env) {
  const grab = async prefix => { const names = (await listAll(env, prefix)).map(k => k.name); const vals = await getMany(env, names); return names.map((n, i) => vals[i] ? { k: n, v: vals[i] } : null).filter(Boolean); };
  const data = { at: now(), keys: await grab(KP), udids: await grab(UP), vendors: await grab(VP) };
  const d = new Date().toISOString().slice(0, 10);
  await putJSON(env, BKP + d, data, { expirationTtl: 15 * 86400, metadata: { n: data.keys.length, at: data.at } });
  return data;
}
async function doDescargar(env, url) {
  const d = url.searchParams.get('d') || 'live';
  let data;
  if (d === 'live') data = await doBackup(env);
  else { if (!/^\d{4}-\d{2}-\d{2}$/.test(d)) return back('/sistema', 'Fecha no válida', 1); data = await getJSON(env, BKP + d); }
  if (!data) return back('/sistema', 'Ese respaldo ya no existe', 1);
  return new Response(JSON.stringify(data), { headers: { 'content-type': 'application/json', 'content-disposition': `attachment; filename="nyxel-respaldo-${d === 'live' ? new Date().toISOString().slice(0, 10) : d}.json"`, 'cache-control': 'no-store' } });
}

async function doApiTokens(req, env, me, url) {
  const g = await form(req), a = g('a');
  if (a === 'revoke') {
    const id = g('id');
    if (!/^[0-9a-f]{64}$/.test(id)) return back('/api-tokens', 'Token no válido', 1);
    const t = await getJSON(env, AP + id);
    if (!t) return back('/api-tokens', 'Ese token no existe', 1);
    await env.KEYS.delete(AP + id);
    await ev(env, 'admin', `Revocó token API ${t.name}`);
    return back('/api-tokens', `Token ${t.name} revocado`);
  }
  if (a === 'create') {
    const name = clip(g('name'), 40);
    if (!name) return back('/api-tokens', 'Ponle nombre', 1);
    const vendor = g('vendor');
    if (vendor && !await env.KEYS.get(VP + vendor)) return back('/api-tokens', 'Ese vendedor no existe', 1);
    const raw = 'nxk_' + b64url(crypto.getRandomValues(new Uint8Array(30)));
    const perms = { create: g('p_create') === '1', check: g('p_check') === '1', pause: g('p_pause') === '1' };
    await putJSON(env, AP + await sha256hex(raw), { name, perms, vendor, created: now(), last: 0, tail: raw.slice(-4) });
    await ev(env, 'admin', `Creó token API ${name}`);
    return viewApiTokens(env, me, url, raw);
  }
  return back('/api-tokens', 'Acción no válida', 1);
}

async function doPapelera(req, env) {
  const g = await form(req), key = normKey(g('key')), a = g('a');
  const r = await getJSON(env, TP + key);
  if (!r) return back('/papelera', 'Esa key ya no está en la papelera', 1);
  if (a === 'restore') {
    if (await env.KEYS.get(KP + key)) return back('/papelera', 'Ya existe una key con ese nombre', 1);
    delete r.trashedAt; delete r.trashedBy;
    addHist(r, 'admin', 'Restaurada de la papelera');
    await putJSON(env, KP + key, r);
    await env.KEYS.delete(TP + key);
    await ev(env, 'admin', `Restauró ${key}`);
    return back('/papelera', `Key ${key} restaurada`);
  }
  if (a === 'purge') { await env.KEYS.delete(TP + key); await ev(env, 'admin', `Borró para siempre ${key}`); return back('/papelera', `Key ${key} borrada para siempre`); }
  return back('/papelera', 'Acción no válida', 1);
}

async function doCuenta(req, env, me) {
  const g = await form(req);
  if (g('new1').length < 10) return back('/cuenta', 'La nueva debe tener mínimo 10 caracteres', 1);
  if (g('new1') !== g('new2')) return back('/cuenta', 'Las contraseñas nuevas no coinciden', 1);
  const salt = rand(12), hash = await pwHash(env, salt, g('new1'));
  let sv;
  if (me.admin) {
    if (!await checkAdminPw(env, g('cur'))) return back('/cuenta', 'La contraseña actual no es correcta', 1);
    const o = await getJSON(env, APW) || {};
    sv = (o.sv || 0) + 1;
    await putJSON(env, APW, { ...o, salt, hash, at: now(), sv });
  } else {
    const v = await getJSON(env, VP + me.user);
    if ((await pwHash(env, v.salt, g('cur'))) !== v.hash) return back('/cuenta', 'La contraseña actual no es correcta', 1);
    v.salt = salt; v.hash = hash; sv = v.sv = (v.sv || 0) + 1;
    await putJSON(env, VP + me.user, v);
  }
  await ev(env, me.admin ? 'admin' : 'vendedor', `${me.user} cambió su contraseña`);
  return redirect('/cuenta?ok=' + encodeURIComponent('Contraseña cambiada. Se cerró la sesión en tus otros dispositivos.'), { 'set-cookie': await sessCookie(env, me.user, sv) });
}
async function doSesiones(env, me) {
  let sv;
  if (me.admin) { const o = await getJSON(env, APW) || {}; sv = o.sv = (o.sv || 0) + 1; await putJSON(env, APW, o); }
  else { const v = await getJSON(env, VP + me.user); sv = v.sv = (v.sv || 0) + 1; await putJSON(env, VP + me.user, v); }
  await ev(env, me.admin ? 'admin' : 'vendedor', `${me.user} cerró sus otras sesiones`);
  return redirect('/cuenta?ok=' + encodeURIComponent('Listo: se cerró la sesión en todos tus otros dispositivos'), { 'set-cookie': await sessCookie(env, me.user, sv) });
}

async function doLogin(req, env) {
  const ip = req.headers.get('cf-connecting-ip') || '0';
  if (!await hit(env, 'a:' + ip, 8, 900)) return loginPage('Demasiados intentos. Espera 15 minutos.');
  const g = await form(req), user = (g('user') || 'admin').toLowerCase(), pw = g('password');
  const where = `IP ${ip}${req.headers.get('cf-ipcountry') ? ' · ' + req.headers.get('cf-ipcountry') : ''}`;
  let ok = false, sv = 0, why = 'contraseña';
  if (user === 'admin') {
    ok = await checkAdminPw(env, pw);
    const o = await getJSON(env, APW);
    sv = o?.sv || 0;
    if (ok && !await adminSecondStep(env, o, g('code'))) { ok = false; why = 'código de 2 pasos'; }
  }
  else if (RE_USER.test(user)) {
    const v = await getJSON(env, VP + user);
    ok = !!(v && v.active && v.hash && (await pwHash(env, v.salt, pw)) === v.hash);
    sv = v?.sv || 0;
  }
  if (!ok) {
    await ev(env, 'acceso_fallido', `${clip(user, 20)} · ${why} incorrecto · ${where}`);
    return loginPage(why === 'contraseña' ? 'Usuario o contraseña incorrectos' : 'Código de 2 pasos incorrecto');
  }
  await env.KEYS.delete(RLP + 'a:' + ip);
  await ev(env, 'acceso', `${user} entró al panel · ${where}`);
  return redirect('/', { 'set-cookie': await sessCookie(env, user, sv) });
}

// ---------- Files (catálogo administrativo y recursos de IPA) ----------
const FILE_PREFIX = 'file:';
const FILE_CATALOG_KEY = 'cfg:files:catalog';
const FILE_MAX_BYTES = 10 * 1024 * 1024;
const FILE_TEXT_MAX_BYTES = 256 * 1024;
const FILE_CATALOG_MAX = 1000;
const FILE_PAGE_SIZE = 100;
const FILE_ID_RE = /^(?:[a-z0-9](?:[a-z0-9-]{0,47})|[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12})$/i;

function safeFileName(value) {
  let name = String(value || '').replace(/[<>:"|?*\x00-\x1f\x7f]/g, '_').replaceAll('/', '_').replaceAll(String.fromCharCode(92), '_').replace(/\s+/g, ' ').trim().slice(0, 120);
  if (!name || /^\.+$/.test(name)) name = 'archivo.bin';
  return name;
}
function safeFileMime(value) {
  const mime = String(value || '').split(';')[0].trim().toLowerCase();
  return /^[a-z0-9.+-]+\/[a-z0-9.+-]+$/.test(mime) ? mime.slice(0, 100) : 'application/octet-stream';
}
function fileIdOk(id) { return FILE_ID_RE.test(String(id || '')); }
function fileInternalName(value) {
  return String(value || '').normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 48).replace(/-+$/g, '');
}
function fileLabel(value) { return String(value || '').replace(/[\x00-\x1f\x7f]/g, '').trim().slice(0, 100); }
function safeReplaceTarget(value) {
  const target = String(value || '').trim().replaceAll(String.fromCharCode(92), '/').replace(/\/+/g, '/').replace(/[\x00-\x1f\x7f]/g, '').slice(0, 200);
  if (!target || target.startsWith('/') || target.split('/').some(part => part === '.' || part === '..' || !part)) return '';
  return target;
}
function fileToB64(bytes) {
  let binary = '';
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, Math.min(i + 0x8000, bytes.length)));
  return btoa(binary);
}
function fileFromB64(value) {
  const binary = atob(String(value || ''));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}
function filePrettySize(value) {
  const n = Math.max(0, Number(value) || 0);
  if (n < 1024) return `${n} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  return `${(n / (1024 * 1024)).toFixed(2)} MB`;
}
function fileEditable(meta) {
  return Number(meta?.size) <= FILE_TEXT_MAX_BYTES && (/^text\//i.test(meta?.mime || '') || /\.(txt|md|json|csv|xml|html?|css|js|mjs|ts|yaml|yml|toml|ini|log|conf)$/i.test(meta?.name || ''));
}
function fileSummary(record) {
  const id = String(record.id || '');
  return {
    id,
    internalName: fileInternalName(record.internalName || id) || id,
    name: safeFileName(record.name),
    ipaLabel: fileLabel(record.ipaLabel) || safeFileName(record.name),
    webLabel: fileLabel(record.webLabel) || safeFileName(record.name),
    route: `/api/v1/files/${encodeURIComponent(id)}`,
    method: 'POST',
    replaces: safeReplaceTarget(record.replaces),
    enabled: record.enabled !== false,
    mime: safeFileMime(record.mime),
    size: Number(record.size) || 0,
    created: Number(record.created) || 0,
    updated: Number(record.updated) || 0
  };
}
async function getFileCatalog(env) {
  const saved = await getJSON(env, FILE_CATALOG_KEY);
  if (Array.isArray(saved)) return saved.filter(x => x && fileIdOk(x.id)).slice(0, FILE_CATALOG_MAX);
  const keys = await listAll(env, FILE_PREFIX, FILE_CATALOG_MAX);
  const records = [];
  for (let i = 0; i < keys.length; i += 40) {
    const batch = await Promise.all(keys.slice(i, i + 40).map(k => getManagedFile(env, k.name.slice(FILE_PREFIX.length))));
    for (const record of batch) if (record) records.push(record);
  }
  records.sort((a, b) => (Number(a.created) || 0) - (Number(b.created) || 0) || String(a.id).localeCompare(String(b.id)));
  const catalog = records.slice(0, FILE_CATALOG_MAX).map(fileSummary);
  await putJSON(env, FILE_CATALOG_KEY, catalog);
  return catalog;
}
async function saveManagedFile(env, record, previousId = '') {
  record.internalName = fileInternalName(record.internalName || record.id) || record.id;
  record.route = `/api/v1/files/${encodeURIComponent(record.id)}`;
  const metadata = { n: record.name, m: record.mime, s: record.size, c: record.created, u: record.updated, i: record.internalName, a: record.ipaLabel, w: record.webLabel, r: record.replaces, e: record.enabled !== false };
  await env.KEYS.put(FILE_PREFIX + record.id, JSON.stringify(record), { metadata });
  const catalog = await getFileCatalog(env);
  const idx = catalog.findIndex(x => x.id === previousId || x.id === record.id);
  if (idx >= 0) catalog[idx] = fileSummary(record);
  else if (catalog.length < FILE_CATALOG_MAX) catalog.push(fileSummary(record));
  await putJSON(env, FILE_CATALOG_KEY, catalog);
  if (previousId && previousId !== record.id) await env.KEYS.delete(FILE_PREFIX + previousId);
}
async function getManagedFile(env, id) {
  if (!fileIdOk(id)) return null;
  const record = await getJSON(env, FILE_PREFIX + id);
  return record && record.id === id ? record : null;
}
async function resolveFileByModeId(env, modeId) {
  const baseId = modeId.replace(/-ff$/, '');
  const catalog = await getFileCatalog(env);
  for (const entry of catalog) {
    if (entry.enabled === false) continue;
    const label = (entry.ipaLabel || '').toLowerCase().replace(/[^a-z0-9]/g, '');
    if (label === baseId) return await getManagedFile(env, entry.id);
  }
  return null;
}
async function fileClientList(env) {
  const catalog = await getFileCatalog(env);
  const result = [];
  for (const f of catalog) {
    if (f.enabled === false) continue;
    if (f.slots) {
      for (const [slotKey, slot] of Object.entries(f.slots)) {
        if (!slot.replaces) continue;
        const slotId = slotKey === 'ff' ? (f.ipaLabel || f.id).toLowerCase().replace(/[^a-z0-9]/g, '') + '-ff' : (f.ipaLabel || f.id).toLowerCase().replace(/[^a-z0-9]/g, '');
        result.push({ id: slotId, name: slot.name || f.internalName || f.id, ipa_label: f.ipaLabel || f.webLabel || f.id, route: `/api/v1/files/${encodeURIComponent(slotId)}`, method: 'POST', replaces: slot.replaces, mime: slot.mime || f.mime, size: slot.size || 0, updated: slot.updated || f.updated });
      }
    } else if (f.ipaLabel && f.replaces) {
      result.push({ id: f.id, name: f.internalName || f.id, ipa_label: f.ipaLabel, route: f.route || `/api/v1/files/${encodeURIComponent(f.id)}`, method: 'POST', replaces: f.replaces, mime: f.mime, size: f.size, updated: f.updated });
    }
  }
  return result;
}
async function removeFileFromCatalog(env, id) {
  const catalog = await getFileCatalog(env);
  await putJSON(env, FILE_CATALOG_KEY, catalog.filter(f => f.id !== id));
}

// ---------- Modos (catálogo para la app) ----------
async function getModes(env) {
  return (await getJSON(env, MODES_KEY)) || [];
}
async function putModes(env, modes) {
  await putJSON(env, MODES_KEY, modes);
}
function modesForClient(modes, files) {
  const fileZones = new Set();
  for (const f of (files || [])) {
    const lbl = (f.ipa_label || f.name || '').toLowerCase().replace(/[^a-z]/g, '');
    if (lbl) fileZones.add(lbl);
  }
  const hasFiles = fileZones.size > 0;
  return modes.filter(m => m.enabled !== false && (!hasFiles || fileZones.has(m.id))).map(m => ({
    id: m.id, label: m.label || m.id, enabled: m.enabled !== false,
    noticeTitle: m.noticeTitle || '', noticeBody: m.noticeBody || '',
    noticeLevel: m.noticeLevel || 'yellow', noticeEnabled: !!m.noticeEnabled,
    accessTier: m.accessTier || 'basic',
    pathMax: m.pathMax || null, pathNormal: m.pathNormal || null,
    oneTime: !!m.oneTime, consumed: false,
    enabledMax: m.enabledMax !== false, enabledNormal: m.enabledNormal !== false
  }));
}

async function filePage(env, me, url) {
  const catalog = await getFileCatalog(env);
  const maxPage = Math.max(0, Math.ceil(catalog.length / FILE_PAGE_SIZE) - 1);
  const requested = Math.max(0, parseInt(url.searchParams.get('page') || '0', 10) || 0);
  const pageNo = Math.min(requested, maxPage);
  const start = pageNo * FILE_PAGE_SIZE;
  const pageEntries = catalog.slice(start, start + FILE_PAGE_SIZE);
  const records = await Promise.all(pageEntries.map(entry => getManagedFile(env, entry.id)));
  const files = records.filter(Boolean).map(fileSummary);
  const total = files.reduce((sum, f) => sum + f.size, 0);
  const editId = url.searchParams.get('edit') || '';
  let editor = '', editorError = '';
  if (editId) {
    const record = await getManagedFile(env, editId);
    if (!record || !fileEditable(record)) editorError = 'Este archivo no es de texto UTF-8 editable o supera 256 KB.';
    else {
      try {
        const text = new TextDecoder('utf-8', { fatal: true }).decode(fileFromB64(record.content));
        editor = `<section class="card glass"><h2>Editar contenido de texto</h2><p class="mut">${esc(safeFileName(record.name))} · ${filePrettySize(record.size)}</p><form method="post" action="/files"><input type="hidden" name="action" value="save_text"><input type="hidden" name="id" value="${esc(record.id)}"><input type="hidden" name="page" value="${pageNo}"><textarea name="content" rows="16" spellcheck="false" style="width:100%;font:13px ui-monospace,monospace">${esc(text)}</textarea><div class="row"><button class="btn" type="submit">Guardar cambios</button><a class="btn ghost" href="/files?page=${pageNo}">Cancelar</a></div></form></section>`;
      } catch { editorError = 'No se puede editar: el contenido no es UTF-8 válido.'; }
    }
  }
  const cards = files.map(f => {
    const q = esc(`${f.webLabel} ${f.ipaLabel} ${f.name} ${f.mime} ${f.internalName} ${f.replaces}`.toUpperCase());
    const canEdit = fileEditable(f);
    return `<article class="item card glass" data-q="${q}"><div class="row"><b>${esc(f.webLabel)}</b><span class="badge">${filePrettySize(f.size)}</span></div><p class="mut small">Nombre interno: <span class="mono">${esc(f.internalName)}</span> · Archivo guardado: ${esc(f.name)} · ${esc(f.mime)}</p><div class="meta"><span>Etiqueta IPA: <b>${esc(f.ipaLabel)}</b></span><span>Reemplaza: <b class="mono">${esc(f.replaces || 'Sin configurar')}</b></span><span>Creado: ${fmtDate(f.created)}</span><span>Actualizado: ${fmtDate(f.updated)}</span><span>${f.enabled ? '<span class="chip c-active">Disponible en IPA</span>' : '<span class="chip c-off">Deshabilitado</span>'}</span></div><p class="small">Ruta IPA: <button class="btn ghost sm mono" type="button" data-copy="POST ${esc(f.route)}">POST ${esc(f.route)}</button></p><div class="row"><a class="btn ghost" href="/files/download?id=${encodeURIComponent(f.id)}">Descargar</a>${canEdit ? `<a class="btn ghost" href="/files?edit=${encodeURIComponent(f.id)}&page=${pageNo}">Editar texto</a>` : ''}<details><summary class="btn ghost">Administrar</summary><div class="card"><form method="post" action="/files"><input type="hidden" name="action" value="metadata"><input type="hidden" name="id" value="${esc(f.id)}"><input type="hidden" name="page" value="${pageNo}"><label>Nombre interno (define la ruta)<input name="internalName" maxlength="48" value="${esc(f.internalName)}" required></label><div class="row"><label>Cómo aparecerá en la IPA<input name="ipaLabel" maxlength="100" value="${esc(f.ipaLabel)}" required></label><label>Cómo aparecerá en la web<input name="webLabel" maxlength="100" value="${esc(f.webLabel)}" required></label></div><label>Archivo o ruta relativa de la IPA que reemplaza<input name="replaces" maxlength="200" value="${esc(f.replaces)}" placeholder="Ej. carpeta/archivo.ext" required></label><label>Nombre del archivo guardado<input name="storedName" maxlength="120" value="${esc(f.name)}" required></label><label class="chk"><input type="checkbox" name="enabled" value="1" ${f.enabled ? 'checked' : ''}> Publicar este recurso en el catálogo de la IPA</label><button class="btn" type="submit">Guardar datos</button></form><hr><form method="post" action="/files" enctype="multipart/form-data"><input type="hidden" name="action" value="replace"><input type="hidden" name="id" value="${esc(f.id)}"><input type="hidden" name="page" value="${pageNo}"><label>Reemplazar contenido del archivo<input type="file" name="file" required></label><button class="btn" type="submit">Reemplazar archivo</button></form><hr><form method="post" action="/files" data-confirm="¿Borrar permanentemente ${esc(f.webLabel)}? Esta acción no se puede deshacer."><input type="hidden" name="action" value="delete"><input type="hidden" name="id" value="${esc(f.id)}"><button class="btn bad" type="submit">Borrar permanentemente</button></form></div></details></div></article>`;
  }).join('');
  const pages = `<div class="row"><span class="mut">Página ${pageNo + 1} de ${Math.max(1, maxPage + 1)} · ${catalog.length} recursos, en orden de creación</span><span>${pageNo > 0 ? `<a class="btn ghost" href="/files?page=${pageNo - 1}">Anterior</a>` : ''} ${pageNo < maxPage ? `<a class="btn ghost" href="/files?page=${pageNo + 1}">Siguiente</a>` : ''}</span></div>`;
  const body = `<div class="grid"><section class="card glass"><h2>Catálogo Files</h2><p class="mut">Administra recursos para web e IPA. Cada alta queda al final del catálogo. La ruta se crea automáticamente como <code>POST /api/v1/files/&lt;nombre-interno&gt;</code>; la descarga exige una key activa vinculada al UDID aprobado. Máximo ${filePrettySize(FILE_MAX_BYTES)} por archivo y edición de texto hasta ${filePrettySize(FILE_TEXT_MAX_BYTES)}.</p><form method="post" action="/files" enctype="multipart/form-data"><input type="hidden" name="action" value="upload"><div class="row"><label>Nombre interno (genera la ruta)<input name="internalName" maxlength="48" placeholder="ej. skin-premium" required></label><label>Cómo aparecerá en la IPA<input name="ipaLabel" maxlength="100" placeholder="Ej. Skin premium" required></label><label>Cómo aparecerá en la web<input name="webLabel" maxlength="100" placeholder="Ej. Skin premium v2" required></label></div><label>Archivo o ruta relativa de la IPA que reemplaza<input name="replaces" maxlength="200" placeholder="Ej. carpeta/archivo.ext" required></label><label>Archivo del recurso<input type="file" name="file" required></label><button class="btn" type="submit">Crear recurso al final</button></form><p class="mut small">El panel conserva los archivos en el KV existente (${esc(FILE_PREFIX)}). El nombre interno forma un endpoint estable; etiquetas y destino pueden editarse luego. Los archivos no están incluidos en el respaldo actual de keys/UDIDs/vendedores.</p></section>${editor}${editorError ? `<div class="card glass">${esc(editorError)}</div>` : ''}<section class="card glass"><div class="row"><h2>Recursos (${catalog.length})</h2><span class="mut">${filePrettySize(total)} en esta página</span></div><input id="q" placeholder="Buscar nombre, etiqueta, destino o tipo"><div class="grid">${cards || '<p class="mut empty">Todavía no hay recursos en esta página.</p>'}</div>${pages}</section></div>`;
  return page(env, me, '/files', 'Files', body, flashOf(url));
}
async function fileAction(req, env, me) {
  let form;
  try { form = await req.formData(); } catch { return back('/files', 'Formulario inválido', 1); }
  const action = String(form.get('action') || '');
  const id = String(form.get('id') || '');
  const pageNo = Math.max(0, parseInt(form.get('page') || '0', 10) || 0);
  const pageUrl = `/files?page=${pageNo}`;
  const loadUpload = async () => {
    const file = form.get('file');
    if (!file || typeof file === 'string' || typeof file.arrayBuffer !== 'function') return { error: 'Selecciona un archivo.' };
    if (file.size > FILE_MAX_BYTES) return { error: `El límite por archivo es ${filePrettySize(FILE_MAX_BYTES)}.` };
    const bytes = new Uint8Array(await file.arrayBuffer());
    return { file, bytes };
  };
  if (action === 'upload') {
    const internalName = fileInternalName(form.get('internalName'));
    const ipaLabel = fileLabel(form.get('ipaLabel'));
    const webLabel = fileLabel(form.get('webLabel'));
    const replaces = safeReplaceTarget(form.get('replaces'));
    if (!internalName || !ipaLabel || !webLabel || !replaces) return back('/files', 'Completa el nombre interno, ambas etiquetas y el archivo destino con valores válidos.', 1);
    if (!fileIdOk(internalName)) return back('/files', 'El nombre interno no puede generar una ruta válida.', 1);
    if (await getManagedFile(env, internalName)) return back('/files', 'Ese nombre interno ya existe; cada ruta debe ser única.', 1);
    const catalog = await getFileCatalog(env);
    if (catalog.length >= FILE_CATALOG_MAX) return back('/files', `El catálogo alcanzó el límite de ${FILE_CATALOG_MAX} recursos.`, 1);
    const upload = await loadUpload();
    if (upload.error) return back('/files', upload.error, 1);
    const stamp = now();
    const record = { id: internalName, internalName, name: safeFileName(upload.file.name), ipaLabel, webLabel, route: `/api/v1/files/${encodeURIComponent(internalName)}`, method: 'POST', replaces, enabled: true, mime: safeFileMime(upload.file.type), size: upload.bytes.length, created: stamp, updated: stamp, content: fileToB64(upload.bytes) };
    await saveManagedFile(env, record);
    await ev(env, 'files', `admin creó recurso ${internalName} · ${record.size} bytes`);
    return back(`/files?page=${Math.floor(catalog.length / FILE_PAGE_SIZE)}`, 'Recurso creado al final del catálogo');
  }
  if (!fileIdOk(id)) return back(pageUrl, 'Recurso no válido', 1);
  const record = await getManagedFile(env, id);
  if (!record) return back(pageUrl, 'Recurso no encontrado', 1);
  if (action === 'metadata' || action === 'rename') {
    const nextName = fileInternalName(form.get('internalName') || id);
    const ipaLabel = fileLabel(form.get('ipaLabel') || record.ipaLabel || record.name);
    const webLabel = fileLabel(form.get('webLabel') || record.webLabel || record.name);
    const replaces = safeReplaceTarget(form.get('replaces') || record.replaces);
    const storedName = safeFileName(form.get('storedName') || form.get('name') || record.name);
    if (!nextName || !ipaLabel || !webLabel || !replaces) return back(pageUrl, 'Completa los campos del catálogo. El destino debe ser una ruta relativa segura.', 1);
    if (nextName !== id && await getManagedFile(env, nextName)) return back(pageUrl, 'Ese nombre interno ya está en uso.', 1);
    const oldId = id;
    record.id = nextName; record.internalName = nextName; record.name = storedName; record.ipaLabel = ipaLabel; record.webLabel = webLabel; record.replaces = replaces; record.enabled = form.get('enabled') === '1'; record.route = `/api/v1/files/${encodeURIComponent(nextName)}`; record.updated = now();
    await saveManagedFile(env, record, oldId);
    await ev(env, 'files', `admin actualizó metadata del recurso ${oldId}`);
    return back(pageUrl, 'Datos del recurso actualizados');
  }
  if (action === 'replace') {
    const upload = await loadUpload();
    if (upload.error) return back(pageUrl, upload.error, 1);
    record.content = fileToB64(upload.bytes); record.size = upload.bytes.length; record.mime = safeFileMime(upload.file.type); record.name = safeFileName(upload.file.name); record.updated = now();
    await saveManagedFile(env, record);
    await ev(env, 'files', `admin reemplazó recurso ${id} · ${record.size} bytes`);
    return back(pageUrl, 'Contenido reemplazado');
  }
  if (action === 'save_text') {
    if (!fileEditable(record)) return back(pageUrl, 'Este archivo no admite edición de texto', 1);
    const text = String(form.get('content') ?? '').replace(/\r\n?/g, '\n');
    const bytes = enc.encode(text);
    if (bytes.length > FILE_TEXT_MAX_BYTES) return back(`/files?edit=${encodeURIComponent(id)}&page=${pageNo}`, 'El texto supera 256 KB', 1);
    try { new TextDecoder('utf-8', { fatal: true }).decode(bytes); } catch { return back(`/files?edit=${encodeURIComponent(id)}&page=${pageNo}`, 'El texto no es UTF-8 válido', 1); }
    record.content = fileToB64(bytes); record.size = bytes.length; record.mime = /^text\//i.test(record.mime) ? record.mime : 'text/plain'; record.updated = now();
    await saveManagedFile(env, record);
    await ev(env, 'files', `admin editó recurso de texto ${id} · ${record.size} bytes`);
    return back(`/files?edit=${encodeURIComponent(id)}&page=${pageNo}`, 'Cambios guardados');
  }
  if (action === 'delete') {
    await env.KEYS.delete(FILE_PREFIX + id);
    await removeFileFromCatalog(env, id);
    await ev(env, 'files', `admin borró recurso ${id}`);
    return back(pageUrl, 'Recurso borrado permanentemente');
  }
  return back(pageUrl, 'Acción no reconocida', 1);
}
async function fileDownload(env, id) {
  const record = await getManagedFile(env, id);
  if (!record) return html('Archivo no encontrado', 404);
  const bytes = fileFromB64(record.content);
  const asciiName = safeFileName(record.name).replace(/[^\x20-\x7e]/g, '_').replace(/["\\]/g, '_');
  const encodedName = encodeURIComponent(safeFileName(record.name)).replace(/[!'()*]/g, c => `%${c.charCodeAt(0).toString(16).toUpperCase()}`);
  return new Response(bytes, { headers: { 'content-type': safeFileMime(record.mime), 'content-length': String(bytes.length), 'content-disposition': `attachment; filename="${asciiName}"; filename*=UTF-8''${encodedName}`, 'cache-control': 'private, no-store', 'x-content-type-options': 'nosniff' } });
}

// ---------- Router ----------
const CORS = { 'access-control-allow-origin': '*', 'access-control-allow-methods': 'GET,POST,OPTIONS', 'access-control-allow-headers': 'content-type,authorization' };
const ADMIN_ONLY = ['/udids', '/vendedores', '/ventas', '/sistema', '/files', '/api-tokens', '/papelera', '/reportes', '/actividad'];

export default {
  async fetch(req, env, ctxw) {
    const url = new URL(req.url), p = url.pathname, m = req.method;
    try {
      if (p.startsWith('/api/')) {
        if (m === 'OPTIONS') return new Response(null, { headers: CORS });
        let r;
        if (p === '/api/v1/login' && m === 'POST') r = await apiLogin(req, env, ctxw);
        else if (p === '/api/v1/logs' && m === 'POST') r = await apiLogs(req, env);
        else if (p === '/api/v1/config' && m === 'GET') r = await apiConfig(env);
        else if (p.startsWith('/api/v1/files/')) {
          const match = p.match(/^\/api\/v1\/files\/([a-z0-9_-]{1,48})$/i);
          r = match && m === 'POST' ? await apiFile(req, env, match[1]) : fail('NOT_FOUND', 'Ruta no encontrada', 404);
        }
        else if (p === '/api/v1/keys' || p.startsWith('/api/v1/keys/')) r = await apiKeys(req, env, p);
        else if (p === '/api/health') r = json({ ok: true, ts: now() });
        else r = fail('NOT_FOUND', 'Ruta no encontrada', 404);
        for (const [k, v] of Object.entries(CORS)) r.headers.set(k, v);
        return r;
      }
      if (p === '/udid' && m === 'GET') return udidLanding();
      if (p === '/udid/profile' && m === 'GET') return udidProfile(url.origin);
      if (p === '/udid/cb' && m === 'POST') return udidCallback(req, url.origin);
      if (p === '/udid/ok' && m === 'GET') return udidOk(url);

      if (!env.SESSION_SECRET) return html('Falta configurar SESSION_SECRET.', 500);
      if (m === 'POST') {
        const o = req.headers.get('origin'), site = req.headers.get('sec-fetch-site');
        const same = o === url.origin || ((!o || o === 'null') && (!site || site === 'same-origin'));
        if (!same) return html('Origen no permitido', 403);
      }
      if (p === '/login') return m === 'POST' ? doLogin(req, env) : loginPage();
      if (p === '/logout') return redirect('/login', { 'set-cookie': cookie('', 0) });
      const me = await getUser(req, env);
      if (!me) return m === 'GET' ? redirect('/login') : html('Sesión vencida. Vuelve a entrar.', 401);
      if (!me.admin && ADMIN_ONLY.some(x => p === x || p.startsWith(x + '/'))) return redirect('/');

      if (m === 'GET') {
        if (p === '/') return viewResumen(env, me, url);
        if (p === '/keys') return viewKeys(env, me, url);
        if (p === '/keys/ver') return viewKey(env, me, url);
        if (p === '/keys/csv') return doCsv(env, me, url);
        if (p === '/cuenta') return viewCuenta(env, me, url);
        if (p === '/udids') return viewUdids(env, me, url);
        if (p === '/vendedores') return viewVendedores(env, me, url);
        if (p === '/ventas') return viewVentas(env, me, url);
        if (p === '/sistema') return viewSistema(env, me, url);
        if (p === '/sistema/descargar') return doDescargar(env, url);
        if (p === '/files') return filePage(env, me, url);
        if (p === '/files/download') return fileDownload(env, url.searchParams.get('id') || '');
        if (p === '/api-tokens') return viewApiTokens(env, me, url);
        if (p === '/papelera') return viewPapelera(env, me, url);
        if (p === '/reportes') return viewReportes(env, me, url);
        if (p === '/actividad') return viewActividad(env, me, url);
      } else if (m === 'POST') {
        if (p === '/keys/new') return doKeysNew(req, env, me, url);
        if (p === '/keys/act') return doKeysAct(req, env, me);
        if (p === '/keys/bulk') return doKeysBulk(req, env, me);
        if (p === '/keys/edit') return doKeysEdit(req, env, me);
        if (p === '/cuenta/sesiones') return doSesiones(env, me);
        if (p === '/cuenta/2fa' && me.admin) return doTfa(req, env, me);
        if (p === '/mis-keys' && !me.admin) return doMisKeys(req, env, me);
        if (p === '/cuenta') return doCuenta(req, env, me);
        if (p === '/udids/act') return doUdidsAct(req, env);
        if (p === '/vendedores/act') return doVendedores(req, env);
        if (p === '/sistema/estado') return doSistemaEstado(req, env);
        if (p === '/sistema/ajustes') return doSistemaAjustes(req, env);
        if (p === '/sistema/planes') return doPlanes(req, env);
        if (p === '/sistema/modos') return doModos(req, env);
        if (p === '/sistema/juego') return doJuego(req, env);
        if (p === '/sistema/respaldo') { const d = await doBackup(env); return back('/sistema', `Respaldo hecho: ${d.keys.length} keys`); }
        if (p === '/files') return fileAction(req, env, me);
        if (p === '/api-tokens') return doApiTokens(req, env, me, url);
        if (p === '/papelera') return doPapelera(req, env);
      }
      return html(shell('No encontrado', `<div class="center"><div class="card glass narrow">${brand()}<p>Página no encontrada.</p><a class="btn" href="/">Ir al panel</a></div></div>`), 404);
    } catch (e) {
      console.error(e);
      return p.startsWith('/api/') ? fail('SERVER_ERROR', 'Error del servidor', 500) : html('Error del servidor', 500);
    }
  },
  async scheduled(event, env, ctxw) {
    ctxw.waitUntil(doBackup(env));
  }
};

