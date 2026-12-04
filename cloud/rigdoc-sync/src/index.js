// 機醫 RigDoc 多台設備同步中繼（Cloudflare Worker＋KV）
// 只存「已加密」的資料：金鑰由配對碼在使用者電腦上算出，從不送到這裡，所以中繼看不懂內容。
// 網址：
//   GET    /v1/g/<群組>            列出群組裡的設備（id、更新時間、大小）
//   GET    /v1/g/<群組>/<設備>     下載某台的加密資料
//   PUT    /v1/g/<群組>/<設備>     上傳這台的加密資料（要帶 X-Device-Key）
//   DELETE /v1/g/<群組>/<設備>     刪掉這台的資料（離開群組，要帶 X-Device-Key）
// 群組、設備都是 32 位 16 進位亂數；群組 id 是配對碼的雜湊，猜不到。
// X-Device-Key：每台設備自己的亂數，第一次上傳時存它的雜湊，之後只有同一台能覆寫或刪除，同群組的別台也不行。

const MAX_BYTES = 4 * 1024 * 1024;   // 一台 30 天的資料壓縮加密後約 100～300 KB，留餘裕
const TTL_SECONDS = 90 * 86400;      // 90 天沒更新的設備自動刪除
const MAX_DEVICES = 20;              // 一個群組最多幾台
const MAGIC = [0x52, 0x44, 0x31];    // "RD1"：RigDoc 加密格式第 1 版

const json = (obj, status = 200) => new Response(JSON.stringify(obj), { status, headers: { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' } });
const text = (s, status) => new Response(s, { status, headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' } });

async function sha256Hex(s) {
  const h = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s));
  return [...new Uint8Array(h)].map(b => b.toString(16).padStart(2, '0')).join('');
}

// 群組索引 i/<群組>：{ <設備>: { u: 更新時間, s: 大小 } }。
// 為什麼要索引：KV list 要等 30～60 秒才看得到剛寫的資料（實測 29 秒），A 剛按「建立」、B 馬上輸入代碼會說找不到群組；
// 單一 key 的 get 在同一個機房是寫完就看得到。兩台同時上傳時索引可能漏掉一台，所以列出時再和 KV list 合併補回。
const indexKey = gid => `i/${gid}`;
async function readIndex(env, gid) {
  try { return (await env.KV.get(indexKey(gid), 'json')) || {}; } catch { return {}; }
}
async function writeIndex(env, gid, idx) {
  if (Object.keys(idx).length) await env.KV.put(indexKey(gid), JSON.stringify(idx), { expirationTtl: TTL_SECONDS });
  else await env.KV.delete(indexKey(gid));
}

// 列出群組裡所有設備（KV list 一次最多 1000 筆，群組最多 20 台，一次就夠）
async function listGroup(env, gid) {
  const out = new Map();
  const r = await env.KV.list({ prefix: `g/${gid}/` });
  for (const k of r.keys) out.set(k.name.slice(gid.length + 3), { u: k.metadata?.u ?? null, s: k.metadata?.s ?? null });
  const cutoff = Date.now() - TTL_SECONDS * 1000;   // 資料過期被 KV 刪掉的，索引裡也不算
  for (const [id, v] of Object.entries(await readIndex(env, gid))) {
    if (!/^[0-9a-f]{32}$/.test(id) || !(Date.parse(v?.u) > cutoff)) continue;
    const cur = out.get(id);
    if (!cur || (v.u && (!cur.u || v.u > cur.u))) out.set(id, { u: v.u, s: v.s ?? null });   // 取比較新的那筆
  }
  return [...out].map(([id, v]) => ({ id, updated: v.u, size: v.s }));
}

export async function handle(req, env) {
  const url = new URL(req.url);
  if (url.pathname === '/') return text('RigDoc sync relay', 200);
  const m = url.pathname.match(/^\/v1\/g\/([0-9a-f]{32})(?:\/([0-9a-f]{32}))?$/);
  if (!m) return text('not found', 404);
  const [, gid, did] = m;

  if (!did) {
    if (req.method !== 'GET') return text('method not allowed', 405);
    return json({ devices: await listGroup(env, gid) });
  }

  const key = `g/${gid}/${did}`;
  if (req.method === 'GET') {
    const v = await env.KV.get(key, 'arrayBuffer');
    if (!v) return text('not found', 404);
    return new Response(v, { headers: { 'content-type': 'application/octet-stream', 'cache-control': 'no-store' } });
  }
  if (req.method !== 'PUT' && req.method !== 'DELETE') return text('method not allowed', 405);

  // 只有當初上傳的那台能覆寫／刪除
  const devKey = req.headers.get('x-device-key') || '';
  if (!/^[0-9a-f]{64}$/.test(devKey)) return text('device key required', 401);
  const kh = await sha256Hex(devKey);
  const old = await env.KV.getWithMetadata(key, 'stream');
  if (old.value) await old.value.cancel();
  if (old.metadata && old.metadata.k !== kh) return text('forbidden', 403);

  if (req.method === 'DELETE') {
    if (old.metadata) await env.KV.delete(key);
    const idx = await readIndex(env, gid);
    if (idx[did] || !Object.keys(idx).length) { delete idx[did]; await writeIndex(env, gid, idx); }   // 空索引也順手刪掉
    return json({ ok: true });
  }

  const len = Number(req.headers.get('content-length') || 0);
  if (len > MAX_BYTES) return text('too large', 413);
  const body = await req.arrayBuffer();
  if (body.byteLength > MAX_BYTES) return text('too large', 413);
  const head = new Uint8Array(body, 0, Math.min(3, body.byteLength));
  if (body.byteLength < 3 + 16 + 16 + 32 || MAGIC.some((b, i) => head[i] !== b)) return text('bad format', 400);   // 不是 RigDoc 加密格式就不收
  if (!old.metadata && (await listGroup(env, gid)).length >= MAX_DEVICES) return text('group full', 403);
  const u = new Date().toISOString();
  await env.KV.put(key, body, { expirationTtl: TTL_SECONDS, metadata: { k: kh, u, s: body.byteLength } });
  const idx = await readIndex(env, gid);
  idx[did] = { u, s: body.byteLength };
  await writeIndex(env, gid, idx);
  return json({ ok: true });
}

export default { fetch: (req, env) => handle(req, env).catch(() => text('error', 500)) };
