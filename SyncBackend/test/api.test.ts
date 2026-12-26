import { env } from 'cloudflare:workers';
import { SELF } from 'cloudflare:test';
import { beforeAll, beforeEach, expect, it } from 'vitest';
import schema from '../migrations/0001_accounts.sql?raw';
import sessionVersions from '../migrations/0002_session_versions.sql?raw';
import vaultSchema from '../migrations/0003_vault.sql?raw';
import { vaultMessage, grantMessage } from '../src/vault';
import worker from '../src/index';

type Login = { token: string; userID: string; email: string };
const password = 'a test password that is never used elsewhere';
async function call(path: string, method = 'GET', payload?: unknown, token?: string, ip = crypto.randomUUID()) {
  return SELF.fetch(`https://sync.test/v1/${path}`, { method,
    headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': ip, ...(token ? { Authorization: `Bearer ${token}` } : {}) },
    body: payload === undefined ? undefined : JSON.stringify(payload) });
}
async function register(email = `${crypto.randomUUID()}@example.test`): Promise<Login> {
  const response = await call('register', 'POST', { email, password });
  expect(response.status).toBe(200);
  return response.json<Login>();
}
beforeAll(async () => {
  for (const sql of (schema + sessionVersions + vaultSchema).split(';').map(s => s.trim()).filter(Boolean)) await env.DB.prepare(sql).run();
});
beforeEach(async () => {
  await env.DB.batch(['sessions','settings','users','auth_limits'].map(table => env.DB.prepare(`DELETE FROM ${table}`)));
});
it('stores salted hashes, accepts normalized email, and rejects wrong passwords', async () => {
  const a = await register('Person@Example.test');
  const b = await register();
  const hashes = await env.DB.prepare('SELECT password_hash FROM users').all<{password_hash:string}>();
  expect(hashes.results.every(row => /^scrypt-v1\$[a-f0-9]{32}\$[a-f0-9]{64}$/.test(row.password_hash))).toBe(true);
  expect(hashes.results[0].password_hash).not.toBe(hashes.results[1].password_hash);
  const login = await call('login','POST',{email:' PERSON@example.test ',password});
  expect(login.status).toBe(200);
  expect((await login.json<Login>()).userID).toBe(a.userID);
  expect((await call('login','POST',{email:a.email,password:'incorrect password'})).status).toBe(401);
  expect((await call('login','POST',{email:'absent@example.test',password})).status).toBe(401);
  expect((await call('register','POST',{email:a.email,password})).status).toBe(409);
  const sessions = await env.DB.prepare('SELECT token_hash FROM sessions').all<{token_hash:string}>();
  expect(sessions.results.every(row => row.token_hash !== a.token && row.token_hash !== b.token)).toBe(true);
});
it('isolates two accounts and supports login from a second device', async () => {
  const a = await register(), b = await register();
  expect((await call('settings')).status).toBe(401);
  expect((await call('settings','PUT',{yaml:'formatVersion: 1',baseRevision:0},a.token)).status).toBe(200);
  const other = await call('settings','GET',undefined,b.token);
  expect(await other.json()).toMatchObject({yaml:null,revision:0});
  const secondDevice = await (await call('login','POST',{email:a.email,password})).json<Login>();
  const same = await call('settings','GET',undefined,secondDevice.token);
  expect(await same.json()).toMatchObject({yaml:'formatVersion: 1',revision:1});
  expect((await call('settings','PUT',{yaml:'bad',baseRevision:0,userID:a.userID},b.token)).status).toBe(400);
});
it('rejects stale or racing writes without overwriting data', async () => {
  const a = await register();
  const results = await Promise.all(['first','second'].map(yaml=>call('settings','PUT',{yaml,baseRevision:0},a.token)));
  expect(results.map(r=>r.status).sort()).toEqual([200,409]);
  const value = await (await call('settings','GET',undefined,a.token)).json<{yaml:string;revision:number}>();
  expect(value.revision).toBe(1);
  expect((await call('settings','PUT',{yaml:'stale',baseRevision:0},a.token)).status).toBe(409);
  expect((await (await call('settings','GET',undefined,a.token)).json()).yaml).toBe(value.yaml);
  expect((await call('settings','PUT',{yaml:'next',baseRevision:1},a.token)).status).toBe(200);
});
it('prevents old clients from downgrading encrypted settings to plaintext', async () => {
  const a = await register();
  const first = 'rota-e2ee-settings-v1:opaque-first';
  expect((await call('settings','PUT',{yaml:'legacy settings',baseRevision:0},a.token)).status).toBe(200);
  expect((await call('settings','PUT',{yaml:first,baseRevision:1},a.token)).status).toBe(200);
  expect((await call('settings','PUT',{yaml:'plaintext downgrade',baseRevision:2},a.token)).status).toBe(409);
  expect(await (await call('settings','GET',undefined,a.token)).json()).toMatchObject({yaml:first,revision:2});
  expect((await call('settings','PUT',{yaml:'rota-e2ee-settings-v1:opaque-next',baseRevision:2},a.token)).status).toBe(200);
});
it('answers unchanged polls with 304 and a revision ETag, never a body', async () => {
  const a = await register();
  const empty = await call('settings','GET',undefined,a.token);
  expect(empty.headers.get('etag')).toBe('"0"');
  const unchanged = await SELF.fetch('https://sync.test/v1/settings', { headers: {
    'CF-Connecting-IP': crypto.randomUUID(), Authorization: `Bearer ${a.token}`, 'If-None-Match': '"0"' } });
  expect(unchanged.status).toBe(304);
  expect(await unchanged.text()).toBe('');
  expect(unchanged.headers.get('cache-control')).toBe('no-store');
  const put = await call('settings','PUT',{yaml:'rota-e2ee-settings-v1:opaque',baseRevision:0},a.token);
  expect(put.headers.get('etag')).toBe('"1"');
  const stale = await SELF.fetch('https://sync.test/v1/settings', { headers: {
    'CF-Connecting-IP': crypto.randomUUID(), Authorization: `Bearer ${a.token}`, 'If-None-Match': '"0", "7"' } });
  expect(stale.status).toBe(200);
  expect(stale.headers.get('etag')).toBe('"1"');
  expect(await stale.json()).toMatchObject({yaml:'rota-e2ee-settings-v1:opaque',revision:1});
  // A conditional request never bypasses authentication.
  const anonymous = await SELF.fetch('https://sync.test/v1/settings', { headers: { 'If-None-Match': '"1"' } });
  expect(anonymous.status).toBe(401);
});
it('revokes sessions at logout and expiry', async () => {
  const a = await register();
  expect((await call('logout','POST',{},a.token)).status).toBe(200);
  expect((await call('settings','GET',undefined,a.token)).status).toBe(401);
  const b = await register();
  await env.DB.prepare('UPDATE sessions SET expires_at=0 WHERE user_id=?').bind(b.userID).run();
  expect((await call('settings','GET',undefined,b.token)).status).toBe(401);
});
it('changes passwords and revokes all old device tokens', async () => {
  const a = await register();
  const newPassword = 'a different long password';
  const changed = await call('password','POST',{currentPassword:password,newPassword},a.token);
  expect(changed.status).toBe(200);
  const next = await changed.json<Login>();
  expect((await call('settings','GET',undefined,a.token)).status).toBe(401);
  expect((await call('settings','GET',undefined,next.token)).status).toBe(200);
  expect((await call('login','POST',{email:a.email,password})).status).toBe(401);
  expect((await call('login','POST',{email:a.email,password:newPassword})).status).toBe(200);
});
it('enforces global email attempt limits across IPs', async () => {
  const email = 'limited@example.test';
  await env.DB.prepare('INSERT INTO auth_limits(key,count,expires_at) VALUES (?,10,?)')
    .bind('email:' + Buffer.from(await crypto.subtle.digest('SHA-256',new TextEncoder().encode(email))).toString('hex'), Math.floor(Date.now()/1000)+60).run();
  expect((await call('login','POST',{email,password})).status).toBe(429);
});
it('lets the owner sign in from a known network while strangers exhaust the email limit', async () => {
  const email = 'victim@example.test', home = '198.51.100.7';
  expect((await call('register','POST',{email,password},undefined,home)).status).toBe(200);
  for (let i = 0; i < 10; i++) await call('login','POST',{email,password:'a wrong password'});
  // Password guessing stays blocked everywhere else, even with the right password.
  expect((await call('login','POST',{email,password})).status).toBe(429);
  expect((await call('login','POST',{email,password},undefined,home)).status).toBe(200);
  // The known network has a bounded budget of its own, and only for its own account.
  let last = 200;
  for (let i = 0; i < 10; i++) last = (await call('login','POST',{email,password:'a wrong password'},undefined,home)).status;
  expect(last).toBe(429);
});
it('counts one IPv6 /64 as one client', async () => {
  const statuses = [];
  for (let i = 0; i < 22; i++) statuses.push((await call('login','POST',{},undefined,`2001:db8:1:2::${i.toString(16)}`)).status);
  expect(statuses).toContain(429);
  expect((await call('login','POST',{},undefined,'2001:db8:1:3::1')).status).toBe(400);
  expect((await call('login','POST',{},undefined,'2001:db8::1')).status).toBe(400);
});
it('answers an unchanged poll in two round trips without reading the document', async () => {
  const a = await register();
  await call('settings','PUT',{yaml:'large document',baseRevision:0},a.token);
  const rows: unknown[] = [];
  let trips = 0;
  const native = new WeakMap<object, D1PreparedStatement>();
  const wrap = (statement: D1PreparedStatement): D1PreparedStatement => {
    const counted = {
      bind: (...values: unknown[]) => wrap(statement.bind(...values)),
      first: async () => { trips++; const row = await statement.first(); rows.push(row); return row; },
      run: async () => { trips++; return statement.run(); }
    } as unknown as D1PreparedStatement;
    native.set(counted, statement);
    return counted;
  };
  const DB = { prepare: (sql: string) => wrap(env.DB.prepare(sql)),
    batch: async (statements: D1PreparedStatement[]) => { trips++; return env.DB.batch(statements.map(s => native.get(s)!)); } };
  const response = await worker.fetch(new Request('https://sync.test/v1/settings', { headers: {
    Authorization: `Bearer ${a.token}`, 'If-None-Match': '"1"' } }) as never, { ...env, DB } as unknown as Env);
  expect(response.status).toBe(304);
  expect(JSON.stringify(rows)).not.toContain('large document');
  expect(trips).toBe(2);
});
it('limits authenticated requests per user', async () => {
  const a = await register();
  await env.DB.prepare('INSERT INTO auth_limits(key,count,expires_at) VALUES (?,119,?)').bind(`user:${a.userID}`, Math.floor(Date.now()/1000)+60).run();
  expect((await call('settings','GET',undefined,a.token)).status).toBe(200);
  expect((await call('settings','GET',undefined,a.token)).status).toBe(429);
  await env.DB.prepare('UPDATE auth_limits SET expires_at=0').run();
  expect((await call('settings','GET',undefined,a.token)).status).toBe(200);
});
it('rejects a stale auth-version token even if issued after password rotation', async () => {
  const a = await register();
  await env.DB.prepare('UPDATE users SET auth_version=auth_version+1 WHERE id=?').bind(a.userID).run();
  // Model an old-password login finishing after the password-change transaction.
  await env.DB.prepare('UPDATE sessions SET expires_at=? WHERE user_id=?').bind(Math.floor(Date.now()/1000)+3600,a.userID).run();
  expect((await call('settings','GET',undefined,a.token)).status).toBe(401);
});
it('rejects oversized and malformed input, browser origins, and weak passwords', async () => {
  expect((await call('register','POST',{email:'bad',password})).status).toBe(400);
  expect((await call('register','POST',{email:'a@example.test',password:'short'})).status).toBe(400);
  expect((await call('register','POST',{email:'a@example.test',password:'a'.repeat(5000)})).status).toBe(413);
  const browser = await SELF.fetch('https://sync.test/v1/login',{method:'POST',headers:{Origin:'https://evil.test'}});
  expect(browser.status).toBe(403);
  const a = await register();
  expect((await call('settings','PUT',{yaml:'x',baseRevision:-1},a.token)).status).toBe(400);
  expect((await call('settings','PUT',{yaml:'x'.repeat(1_048_577),baseRevision:0},a.token)).status).toBe(400);
});

async function vaultSigner() {
  const keys = await crypto.subtle.generateKey('Ed25519', true, ['sign', 'verify']);
  return {
    publicKey: Buffer.from(await crypto.subtle.exportKey('raw', keys.publicKey)).toString('base64'),
    sign: async (message: string) => Buffer.from(await crypto.subtle.sign('Ed25519', keys.privateKey, new TextEncoder().encode(message))).toString('base64')
  };
}
const cipher = () => Buffer.from(crypto.getRandomValues(new Uint8Array(80))).toString('base64');
it('keeps vault ciphertext isolated and requires root signatures, immutable identity and CAS', async () => {
  const a = await register(), b = await register(), signer = await vaultSigner();
  const vaultID = crypto.randomUUID(), ciphertext = cipher();
  const create = { vaultID, publicKey: signer.publicKey, ciphertext, baseRevision: 0,
    signature: await signer.sign(vaultMessage(a.userID, vaultID, 1, ciphertext)) };
  expect((await call('vault')).status).toBe(401);
  expect((await call('vault','PUT',{...create,apiKey:'plaintext-forbidden'},a.token)).status).toBe(400);
  expect((await call('vault','PUT',create,b.token)).status).toBe(403);
  expect((await call('vault','PUT',create,a.token)).status).toBe(200);
  expect(await (await call('vault','GET',undefined,b.token)).json()).toEqual({vault:null,devices:[]});
  expect((await call('vault','PUT',create,a.token)).status).toBe(409);
  const next = cipher();
  const update = {...create, ciphertext: next, baseRevision: 1, signature: await signer.sign(vaultMessage(a.userID,vaultID,2,next))};
  expect((await call('vault','PUT',{...update,ciphertext:cipher()},a.token)).status).toBe(403);
  const race = await Promise.all([call('vault','PUT',update,a.token),call('vault','PUT',update,a.token)]);
  expect(race.map(r=>r.status).sort()).toEqual([200,409]);
  const row = await env.DB.prepare('SELECT * FROM vaults WHERE user_id=?').bind(a.userID).first();
  expect(row?.ciphertext).toBe(next);
  expect(JSON.stringify(row)).not.toContain('plaintext-forbidden');
  const stranger = await vaultSigner();
  expect((await call('vault','PUT',{...update,baseRevision:2,publicKey:stranger.publicKey},a.token)).status).toBe(409);
  const response = await call('vault','GET',undefined,a.token);
  expect(response.headers.get('cache-control')).toBe('no-store');
});
it('relays only signed grants bound to the account and recipient; requests expire', async () => {
  const a = await register(), b = await register(), signer = await vaultSigner();
  const vaultID = crypto.randomUUID(), ciphertext = cipher();
  await call('vault','PUT',{vaultID,publicKey:signer.publicKey,ciphertext,baseRevision:0,
    signature:await signer.sign(vaultMessage(a.userID,vaultID,1,ciphertext))},a.token);
  const publicKey = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64');
  const response = await call('vault/devices','POST',{publicKey,name:'Home'},a.token);
  expect(response.status).toBe(200);
  const device = await response.json<{id:string;publicKey:string;grant:null}>();
  expect(device.grant).toBeNull();
  expect((await call('vault/devices','POST',{publicKey,name:'Home',deviceID:'replace'},a.token)).status).toBe(400);
  const grantCipher = Buffer.from(crypto.getRandomValues(new Uint8Array(60))).toString('base64');
  const ephemeralKey = Buffer.from(crypto.getRandomValues(new Uint8Array(32))).toString('base64');
  const signature = await signer.sign(grantMessage(a.userID,vaultID,device.id,publicKey,ephemeralKey,grantCipher));
  const grant = {deviceID:device.id,ephemeralKey,ciphertext:grantCipher,signature};
  expect((await call('vault/approve','POST',{...grant,signature:Buffer.alloc(64).toString('base64')},a.token)).status).toBe(403);
  expect((await call('vault/approve','POST',grant,b.token)).status).toBe(404);
  expect((await call('vault/approve','POST',grant,a.token)).status).toBe(200);
  expect((await call('vault/approve','POST',grant,a.token)).status).toBe(200);
  const saved = await env.DB.prepare('SELECT grant_json FROM vault_devices WHERE user_id=? AND device_id=?').bind(a.userID,device.id).first<{grant_json:string}>();
  expect(JSON.parse(saved!.grant_json).ciphertext).toBe(grantCipher);
  const pending = await (await call('vault/devices','POST',{publicKey:Buffer.alloc(32,7).toString('base64'),name:'Expired'},a.token)).json<{id:string}>();
  await env.DB.prepare('UPDATE vault_devices SET created_at=0 WHERE user_id=? AND device_id=?').bind(a.userID,pending.id).run();
  expect((await call('vault/approve','POST',{...grant,deviceID:pending.id},a.token)).status).toBe(404);
});
