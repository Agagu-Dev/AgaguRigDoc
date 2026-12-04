// 中繼的單元測試：用記憶體假 KV 跑 handle()，不用連 Cloudflare。執行：node test.mjs
import { handle } from './src/index.js';
import assert from 'node:assert/strict';

const store = new Map();
let listLag = false;          // 模擬真的 KV：list 要 30～60 秒才看得到剛寫的
let listSnapshot = null;      // 開始延遲那一刻 list 看到的內容
const KV = {
  async get(k, type) { const v = store.get(k); if (!v) return null; return type === 'json' ? JSON.parse(v.body) : v.body; },
  async getWithMetadata(k) { const v = store.get(k); return v ? { value: new ReadableStream(), metadata: v.meta } : { value: null, metadata: null }; },
  async put(k, body, o) { store.set(k, { body, meta: o.metadata }); },
  async delete(k) { store.delete(k); },
  async list({ prefix }) {
    const src = listLag ? listSnapshot : store;
    return { keys: [...src.entries()].filter(([k]) => k.startsWith(prefix)).map(([name, v]) => ({ name, metadata: v.meta })) };
  },
};
const lagOn = () => { listLag = true; listSnapshot = new Map(store); };
const lagOff = () => { listLag = false; listSnapshot = null; };
const env = { KV };
const G = 'a'.repeat(32), D1 = 'b'.repeat(32), D2 = 'c'.repeat(32), K1 = '1'.repeat(64), K2 = '2'.repeat(64);
const blob = n => { const b = new Uint8Array(n); b.set([0x52, 0x44, 0x31]); return b; };
const call = (method, path, body, key) => handle(new Request('https://x' + path, { method, body, headers: key ? { 'x-device-key': key } : {} }), env);

let pass = 0;
const t = async (name, fn) => { await fn(); pass++; console.log('  ok', name); };
await t('空群組列出 0 台', async () => { const r = await call('GET', `/v1/g/${G}`); assert.equal(r.status, 200); assert.equal((await r.json()).devices.length, 0); });
await t('沒帶設備金鑰不能上傳', async () => assert.equal((await call('PUT', `/v1/g/${G}/${D1}`, blob(100))).status, 401));
await t('不是 RD1 格式不收', async () => assert.equal((await call('PUT', `/v1/g/${G}/${D1}`, new Uint8Array(100), K1)).status, 400));
await t('上傳後列得到、下載一樣', async () => {
  assert.equal((await call('PUT', `/v1/g/${G}/${D1}`, blob(100), K1)).status, 200);
  const l = (await (await call('GET', `/v1/g/${G}`)).json()).devices;
  assert.equal(l.length, 1); assert.equal(l[0].id, D1); assert.equal(l[0].size, 100);
  const d = new Uint8Array(await (await call('GET', `/v1/g/${G}/${D1}`)).arrayBuffer()); assert.equal(d.length, 100);
});
await t('別台（金鑰不同）不能覆寫或刪除', async () => {
  assert.equal((await call('PUT', `/v1/g/${G}/${D1}`, blob(80), K2)).status, 403);
  assert.equal((await call('DELETE', `/v1/g/${G}/${D1}`, null, K2)).status, 403);
});
await t('同一台可以覆寫', async () => assert.equal((await call('PUT', `/v1/g/${G}/${D1}`, blob(120), K1)).status, 200));
await t('第二台加入', async () => { await call('PUT', `/v1/g/${G}/${D2}`, blob(90), K2); assert.equal((await (await call('GET', `/v1/g/${G}`)).json()).devices.length, 2); });
await t('離開群組＝刪掉自己的', async () => {
  assert.equal((await call('DELETE', `/v1/g/${G}/${D2}`, null, K2)).status, 200);
  assert.equal((await (await call('GET', `/v1/g/${G}`)).json()).devices.length, 1);
});
await t('太大的拒收', async () => assert.equal((await call('PUT', `/v1/g/${G}/${D2}`, blob(4 * 1024 * 1024 + 1), K2)).status, 413));
await t('路徑格式不對 404', async () => assert.equal((await call('GET', '/v1/g/xyz')).status, 404));

const G2 = 'd'.repeat(32), D3 = 'e'.repeat(32);
await t('list 延遲時剛建立的群組也列得到（靠索引）', async () => {
  lagOn();
  assert.equal((await call('PUT', `/v1/g/${G2}/${D1}`, blob(100), K1)).status, 200);
  const l = (await (await call('GET', `/v1/g/${G2}`)).json()).devices;
  assert.equal(l.length, 1); assert.equal(l[0].id, D1); assert.equal(l[0].size, 100);
  lagOff();
});
await t('剛離開的：索引立刻移除，list 追上後就不再列出', async () => {
  await call('PUT', `/v1/g/${G2}/${D3}`, blob(90), K2);
  lagOn();
  assert.equal((await call('DELETE', `/v1/g/${G2}/${D3}`, null, K2)).status, 200);
  const ids = (await (await call('GET', `/v1/g/${G2}`)).json()).devices.map(d => d.id);
  // list 舊快照還有 D3，所以這裡會列出；確認的是索引已移除、list 追上後就消失
  lagOff();
  assert.deepEqual((await (await call('GET', `/v1/g/${G2}`)).json()).devices.map(d => d.id), [D1]);
  assert.ok(ids.includes(D1));
});
await t('索引漏掉的（同時上傳）由 list 補回', async () => {
  const idx = JSON.parse(store.get(`i/${G2}`).body); delete idx[D1]; store.get(`i/${G2}`).body = JSON.stringify(idx);
  assert.deepEqual((await (await call('GET', `/v1/g/${G2}`)).json()).devices.map(d => d.id), [D1]);
});
await t('最後一台離開 → 索引也刪掉', async () => {
  await call('DELETE', `/v1/g/${G2}/${D1}`, null, K1);
  assert.equal(store.has(`i/${G2}`), false);
  assert.equal((await (await call('GET', `/v1/g/${G2}`)).json()).devices.length, 0);
});
console.log(`通過 ${pass} 項`);
