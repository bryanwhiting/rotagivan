import { test } from "node:test";
import assert from "node:assert/strict";
import { webcrypto } from "node:crypto";
import worker from "../worker/index.js";
import { signStripePayload, verifyStripeEvent, formEncode } from "../worker/stripe.js";
import { LICENSE_PATTERN, generateLicenseKey, verifyEntitlement } from "../worker/license.js";
import { handleCheckout } from "../worker/payments.js";
import { fakeD1, fakeR2 } from "./fake-env.js";

const WEBHOOK_SECRET = "whsec_test_secret";

async function signingKey() {
  const pair = await webcrypto.subtle.generateKey({ name: "Ed25519" }, true, ["sign", "verify"]);
  return {
    secret: Buffer.from(await webcrypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64"),
    publicKey: Buffer.from(await webcrypto.subtle.exportKey("raw", pair.publicKey)).toString("base64"),
  };
}

async function makeEnv(overrides = {}) {
  const keys = await signingKey();
  return {
    env: {
      DB: fakeD1(),
      RELEASES: fakeR2(),
      STRIPE_WEBHOOK_SECRET: WEBHOOK_SECRET,
      LICENSE_SIGNING_KEY: keys.secret,
      SITE_URL: "https://rota.example",
      ...overrides,
    },
    publicKey: keys.publicKey,
  };
}

const call = (env, path, init) => worker.fetch(new Request(`https://rota.example${path}`, init), env);

async function deliver(env, event, { secret = WEBHOOK_SECRET, timestamp = Math.floor(Date.now() / 1000) } = {}) {
  const payload = JSON.stringify(event);
  const signature = await signStripePayload(secret, timestamp, payload);
  return call(env, "/api/stripe/webhook", {
    method: "POST",
    headers: { "stripe-signature": `t=${timestamp},v1=${signature}` },
    body: payload,
  });
}

const completed = (id = "cs_test_1234567890", extra = {}) => ({
  id: `evt_${id}`,
  type: "checkout.session.completed",
  data: {
    object: {
      id,
      mode: "subscription",
      payment_status: "paid",
      customer: "cus_123",
      subscription: "sub_123",
      customer_details: { email: "buyer@example.com" },
      metadata: { product: "rotagivan-voice" },
      ...extra,
    },
  },
});

test("stripe signature verification accepts valid and rejects tampered, stale or missing signatures", async () => {
  const payload = '{"id":"evt_1"}';
  const t = 1_700_000_000;
  const sig = await signStripePayload("whsec_x", t, payload);
  assert.deepEqual(await verifyStripeEvent(payload, `t=${t},v1=${sig}`, "whsec_x", t + 10), { id: "evt_1" });
  assert.deepEqual(await verifyStripeEvent(payload, `t=${t},v1=deadbeef,v1=${sig}`, "whsec_x", t), { id: "evt_1" });
  await assert.rejects(verifyStripeEvent(payload + " ", `t=${t},v1=${sig}`, "whsec_x", t), /mismatch/);
  await assert.rejects(verifyStripeEvent(payload, `t=${t},v1=${sig}`, "whsec_other", t), /mismatch/);
  await assert.rejects(verifyStripeEvent(payload, `t=${t},v1=${sig}`, "whsec_x", t + 301), /tolerance/);
  await assert.rejects(verifyStripeEvent(payload, null, "whsec_x", t), /missing/);
  await assert.rejects(verifyStripeEvent(payload, "v1=abc", "whsec_x", t), /malformed/);
  await assert.rejects(verifyStripeEvent(payload, `t=${t},v1=${sig}`, "", t), /not configured/);
});

test("form encoding uses Stripe bracket syntax", () => {
  const encoded = formEncode({ mode: "payment", line_items: [{ price: "price_1", quantity: 1 }], metadata: { a: "b" } });
  assert.equal(decodeURIComponent(encoded.toString()), "mode=payment&line_items[0][price]=price_1&line_items[0][quantity]=1&metadata[a]=b");
});

test("license keys are well-formed and unique", () => {
  const keys = new Set(Array.from({ length: 200 }, generateLicenseKey));
  assert.equal(keys.size, 200);
  for (const key of keys) assert.match(key, LICENSE_PATTERN);
});

test("checkout reports not configured without Stripe secrets", async () => {
  const { env } = await makeEnv();
  const response = await call(env, "/api/checkout", { method: "POST", body: "{}" });
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error, "payments_not_configured");
});

test("checkout creates a session for the configured price", async () => {
  const { env } = await makeEnv({ STRIPE_SECRET_KEY: "sk_test_x", STRIPE_PRICE_ID_VOICE: "price_voice" });
  let seen;
  const fetcher = async (url, init) => {
    seen = { url, init };
    return new Response(JSON.stringify({ id: "cs_test_abc", url: "https://checkout.stripe.com/c/pay/cs_test_abc" }));
  };
  const request = new Request("https://rota.example/api/checkout", { method: "POST", body: '{"email":"a@b.co"}' });
  const response = await handleCheckout(request, env, fetcher);
  assert.equal(response.status, 200);
  assert.equal((await response.json()).url, "https://checkout.stripe.com/c/pay/cs_test_abc");
  assert.equal(seen.url, "https://api.stripe.com/v1/checkout/sessions");
  assert.equal(seen.init.headers.authorization, "Bearer sk_test_x");
  const form = new URLSearchParams(seen.init.body);
  assert.equal(form.get("line_items[0][price]"), "price_voice");
  assert.equal(form.get("mode"), "subscription");
  assert.equal(form.get("customer_email"), "a@b.co");
  assert.equal(form.get("metadata[product]"), "rotagivan-voice");
  assert.equal(form.get("success_url"), "https://rota.example/purchase/success/?session_id={CHECKOUT_SESSION_ID}");
});

test("webhook rejects bad signatures and does not issue a license", async () => {
  const { env } = await makeEnv();
  const response = await deliver(env, completed(), { secret: "whsec_wrong" });
  assert.equal(response.status, 400);
  assert.equal(env.DB.raw.prepare("SELECT COUNT(*) AS n FROM licenses").get().n, 0);
});

test("purchase -> license -> signed entitlement -> cancellation", async () => {
  const { env, publicKey } = await makeEnv({ LICENSE_MAX_DEVICES: "2" });
  assert.equal((await deliver(env, completed())).status, 200);
  // Retried delivery is idempotent.
  assert.equal((await (await deliver(env, completed())).json()).duplicate, true);
  assert.equal(env.DB.raw.prepare("SELECT COUNT(*) AS n FROM licenses").get().n, 1);

  const session = await (await call(env, "/api/checkout/session?session_id=cs_test_1234567890")).json();
  assert.equal(session.status, "active");
  assert.match(session.licenseKey, LICENSE_PATTERN);

  const verify = (deviceId, licenseKey = session.licenseKey) =>
    call(env, "/api/license/verify", { method: "POST", body: JSON.stringify({ licenseKey, deviceId }) });

  const ok = await verify("device-AAAAAAAA");
  assert.equal(ok.status, 200);
  const body = await ok.json();
  assert.equal(body.valid, true);
  assert.deepEqual(body.entitlements, ["voice"]);
  const claims = await verifyEntitlement(publicKey, body.entitlement);
  assert.equal(claims.deviceId, "device-AAAAAAAA");
  assert.equal(claims.sub, session.licenseKey);
  assert.ok(claims.exp > claims.iat);
  // Tampered payload fails offline verification.
  const forged = Buffer.from(JSON.stringify({ ...claims, entitlements: ["voice", "pro"] })).toString("base64url");
  assert.equal(await verifyEntitlement(publicKey, { ...body.entitlement, payload: forged }), null);

  const keyInfo = await (await call(env, "/api/license/public-key")).json();
  assert.equal(keyInfo.publicKey, publicKey);
  assert.equal(keyInfo.kid, body.entitlement.kid);

  assert.equal((await verify("device-AAAAAAAA")).status, 200); // same device does not use a slot
  assert.equal((await verify("device-BBBBBBBB")).status, 200);
  assert.equal((await verify("device-CCCCCCCC")).status, 409);
  assert.equal((await verify("device-AAAAAAAA", "ROTA-00000-00000-00000-00000")).status, 404);
  assert.equal((await verify("short")).status, 400);
  assert.equal((await verify("device-AAAAAAAA", "nope")).status, 400);

  await deliver(env, {
    id: "evt_cancel",
    type: "customer.subscription.deleted",
    data: { object: { id: "sub_123", status: "canceled" } },
  });
  const cancelled = await verify("device-AAAAAAAA");
  assert.equal(cancelled.status, 403);
  assert.equal((await cancelled.json()).status, "canceled");
});

test("unpaid async checkout does not issue a license until payment succeeds", async () => {
  const { env } = await makeEnv();
  await deliver(env, completed("cs_test_async_000001", { payment_status: "unpaid", mode: "payment", payment_intent: "pi_1" }));
  assert.equal((await call(env, "/api/checkout/session?session_id=cs_test_async_000001")).status, 202);
  await deliver(env, { ...completed("cs_test_async_000001", { mode: "payment", payment_intent: "pi_1" }), id: "evt_async_ok", type: "checkout.session.async_payment_succeeded" });
  assert.equal((await call(env, "/api/checkout/session?session_id=cs_test_async_000001")).status, 200);
  await deliver(env, { id: "evt_refund", type: "charge.refunded", data: { object: { payment_intent: "pi_1", refunded: true } } });
  const row = env.DB.raw.prepare("SELECT status FROM licenses WHERE stripe_payment_intent_id = 'pi_1'").get();
  assert.equal(row.status, "refunded");
});

test("licensing endpoints report not configured without a signing key", async () => {
  const { env } = await makeEnv({ LICENSE_SIGNING_KEY: undefined });
  assert.equal((await call(env, "/api/license/public-key")).status, 503);
  const response = await call(env, "/api/license/verify", {
    method: "POST",
    body: JSON.stringify({ licenseKey: "ROTA-00000-00000-00000-00000", deviceId: "device-AAAAAAAA" }),
  });
  assert.equal(response.status, 503);
});

test("release routes redirect to and serve versioned files", async () => {
  const manifest = {
    version: "1.2.3",
    build: "45",
    url: "https://rota.example/releases/Rota-1.2.3-45.dmg",
    zip: { url: "https://rota.example/releases/Rota-1.2.3-45.zip" },
  };
  const { env } = await makeEnv({
    RELEASES: fakeR2({
      "latest.json": JSON.stringify(manifest),
      "releases/Rota-1.2.3-45.dmg": "dmg-bytes",
      "releases/Rota-1.2.3-45.zip": "zip-bytes",
    }),
  });
  const latest = await call(env, "/download/latest");
  assert.equal(latest.status, 302);
  assert.equal(latest.headers.get("location"), "/releases/Rota-1.2.3-45.dmg");
  assert.equal((await call(env, "/download/latest.zip")).headers.get("location"), "/releases/Rota-1.2.3-45.zip");
  const json = await call(env, "/latest.json");
  assert.equal(json.headers.get("access-control-allow-origin"), "*");
  assert.deepEqual(await json.json(), manifest);
  const file = await call(env, "/releases/Rota-1.2.3-45.dmg");
  assert.equal(file.status, 200);
  assert.equal(file.headers.get("content-type"), "application/x-apple-diskimage");
  assert.equal(file.headers.get("content-length"), "9");
  assert.equal(await file.text(), "dmg-bytes");
  const head = await call(env, "/releases/Rota-1.2.3-45.dmg", { method: "HEAD" });
  assert.equal(head.headers.get("content-length"), "9");
  const partial = await call(env, "/releases/Rota-1.2.3-45.dmg", { headers: { range: "bytes=0-2" } });
  assert.equal(partial.status, 206);
  assert.equal(await partial.text(), "dmg");
  assert.equal((await call(env, "/releases/..%2Fsecret")).status, 404);
  assert.equal((await call(env, "/releases/missing.dmg")).status, 404);
});

test("alias hosts redirect pages to the site but keep serving releases and the API", async () => {
  const manifest = {
    version: "1.2.3",
    build: "45",
    url: "https://rota.example/releases/Rota-1.2.3-45.dmg",
    zip: { url: "https://rota.example/releases/Rota-1.2.3-45.zip", sha256: "ab" },
  };
  const { env } = await makeEnv({
    REDIRECT_HOSTS: "www.rota.example, old.example",
    RELEASES: fakeR2({ "latest.json": JSON.stringify(manifest) }),
  });
  const at = (host, path, init) => worker.fetch(new Request(`https://${host}${path}`, init), env);

  const www = await at("www.rota.example", "/pricing/?ref=x");
  assert.equal(www.status, 301);
  assert.equal(www.headers.get("location"), "https://rota.example/pricing/?ref=x");
  assert.equal((await at("old.example", "/")).headers.get("location"), "https://rota.example/");
  assert.equal((await at("old.example", "/download/")).status, 301, "the download page is a page");

  // Service paths answer on the old host, with download URLs on that same host.
  const old = await at("old.example", "/latest.json");
  assert.equal(old.status, 200);
  const rehosted = await old.json();
  assert.equal(rehosted.url, "https://old.example/releases/Rota-1.2.3-45.dmg");
  assert.equal(rehosted.zip.url, "https://old.example/releases/Rota-1.2.3-45.zip");
  assert.equal(rehosted.zip.sha256, "ab");
  assert.equal((await at("old.example", "/download/latest")).status, 302);
  assert.equal((await at("old.example", "/api/license/public-key")).status, 200);
  assert.equal((await at("old.example", "/latest.json", { method: "HEAD" })).status, 200);

  // The canonical host is never redirected, and an unknown host (preview, local dev) is left alone.
  assert.equal((await at("rota.example", "/pricing/")).status, 404, "falls through to assets (none in tests)");
  assert.equal((await at("localhost:8787", "/pricing/")).status, 404);
  const canonical = await at("rota.example", "/latest.json");
  assert.deepEqual(await canonical.json(), manifest);
});

test("no release yet is a clean 404", async () => {
  const { env } = await makeEnv();
  assert.equal((await call(env, "/download/latest")).status, 404);
  assert.equal((await call(env, "/latest.json")).status, 404);
  assert.equal((await call(env, "/api/unknown")).status, 404);
});

test("releases.json lists every release manifest, newest first, on the asked host", async () => {
  const release = (version, build, extra = {}) => ({
    version,
    build,
    url: `https://rota.example/releases/Rota-${version}-${build}.dmg`,
    zip: { url: `https://rota.example/releases/Rota-${version}-${build}.zip`, sha256: "ab" },
    ...extra,
  });
  const newest = release("1.2.0", "230", { publishedAt: "2026-12-01T10:00:00Z", notes: ["Glass HUD.", "Faster sync."] });
  const middle = release("1.1.219", "221", { publishedAt: "2026-11-02T10:00:00+00:00" });
  // Legacy manifests use the old product name and may lack publishedAt.
  const legacy = release("1.1.218", "220");
  const legacyOlder = release("1.1.9", "12");
  const { env } = await makeEnv({
    REDIRECT_HOSTS: "old.example",
    RELEASES: fakeR2(
      {
        "latest.json": JSON.stringify(newest),
        "releases/Rota-1.1.219-221.json": JSON.stringify(middle),
        "releases/Rotagivan-1.1.218-220.json": JSON.stringify(legacy),
        "releases/Rota-1.2.0-230.json": JSON.stringify(newest),
        "releases/Rotagivan-1.1.9-12.json": JSON.stringify(legacyOlder),
        "releases/Rota-1.2.0-230.dmg": "dmg-bytes",
        "releases/Rota-1.2.0-230.zip": "zip-bytes",
        "releases/broken.json": "{not json",
        "releases/list.json": "[1, 2]",
        "other/Rota-9.9.9-999.json": JSON.stringify(release("9.9.9", "999")),
      },
      { pageSize: 2 },
    ),
  });

  const response = await call(env, "/releases.json");
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("cache-control"), "public, max-age=60");
  assert.match(response.headers.get("content-type"), /^application\/json/);
  const { releases } = await response.json();
  assert.deepEqual(
    releases.map((r) => `${r.version}-${r.build}`),
    ["1.2.0-230", "1.1.219-221", "1.1.218-220", "1.1.9-12"],
  );
  assert.deepEqual(releases[0], newest, "manifests pass through unchanged on the canonical host");
  assert.deepEqual(releases[0].notes, ["Glass HUD.", "Faster sync."]);
  assert.equal(releases[1].notes, undefined, "notes stay optional");

  // Like /latest.json, an alias host gets download URLs on that same host.
  const old = await worker.fetch(new Request("https://old.example/releases.json"), env);
  assert.equal(old.status, 200, "a service path, not redirected");
  const rehosted = (await old.json()).releases;
  assert.equal(rehosted[2].url, "https://old.example/releases/Rota-1.1.218-220.dmg");
  assert.equal(rehosted[2].zip.url, "https://old.example/releases/Rota-1.1.218-220.zip");

  const head = await call(env, "/releases.json", { method: "HEAD" });
  assert.equal(head.status, 200);
  assert.equal(await head.text(), "");
  assert.equal((await call(env, "/releases.json", { method: "POST" })).status, 404, "falls through to assets");
});

test("releases.json is an empty list before anything is published", async () => {
  const { env } = await makeEnv();
  const response = await call(env, "/releases.json");
  assert.equal(response.status, 200);
  assert.deepEqual(await response.json(), { releases: [] });
});

test("release ordering falls back to version, then build, when dates are missing or equal", async () => {
  const { newestFirst, compareVersions } = await import("../worker/releases.js");
  assert.ok(compareVersions("1.10.0", "1.9.9") > 0);
  assert.ok(compareVersions("1.1.218", "1.1.218") === 0);
  assert.ok(compareVersions("220", "99") > 0);
  const sorted = [
    { version: "1.1.9", build: "12" },
    { version: "1.1.10", build: "15" },
    { version: "1.1.10", build: "16" },
    { version: "1.0.0", build: "1", publishedAt: "2026-01-01T00:00:00Z" },
    { version: "0.9.0", build: "1", publishedAt: "2026-02-01T00:00:00Z" },
  ].sort(newestFirst);
  assert.deepEqual(
    sorted.map((r) => `${r.version}-${r.build}`).slice(0, 3),
    ["1.1.10-16", "1.1.10-15", "1.1.9-12"],
  );
  const dated = sorted.filter((r) => r.publishedAt).map((r) => r.version);
  assert.deepEqual(dated, ["0.9.0", "1.0.0"], "a later publishedAt wins over a higher version");
});

test("the tour video answers byte ranges, for Safari and for seeking", async () => {
  const ASSETS = {
    fetch: async (request) =>
      new URL(request.url).pathname === "/rota-tour.mp4"
        ? new Response("0123456789", { headers: { "content-type": "video/mp4", "content-length": "10", etag: '"v1"' } })
        : new Response("page", { headers: { "content-type": "text/html" } }),
  };
  const { env } = await makeEnv({ ASSETS });
  const get = (range, headers = {}) => call(env, "/rota-tour.mp4", { headers: { ...(range ? { range } : {}), ...headers } });

  const probe = await get("bytes=0-1");
  assert.equal(probe.status, 206);
  assert.equal(probe.headers.get("content-range"), "bytes 0-1/10");
  assert.equal(probe.headers.get("content-length"), "2");
  assert.equal(probe.headers.get("content-type"), "video/mp4");
  assert.equal(await probe.text(), "01");
  assert.equal(await (await get("bytes=7-")).text(), "789");
  assert.equal(await (await get("bytes=-3")).text(), "789");
  const clamped = await get("bytes=8-99");
  assert.equal(clamped.headers.get("content-range"), "bytes 8-9/10");
  assert.equal(await (await get("bytes=2-3", { "if-range": '"v1"' })).text(), "23");

  const beyond = await get("bytes=10-");
  assert.equal(beyond.status, 416);
  assert.equal(beyond.headers.get("content-range"), "bytes */10");

  // No range, a changed file, and ranges we do not serve all get the whole file.
  for (const response of [await get(), await get("bytes=0-1", { "if-range": '"v0"' }), await get("bytes=0-1,4-5"), await get("bytes=5-2")]) {
    assert.equal(response.status, 200);
    assert.equal(response.headers.get("accept-ranges"), "bytes");
    assert.equal(await response.text(), "0123456789");
  }
  const page = await call(env, "/pricing/", { headers: { range: "bytes=0-1" } });
  assert.equal(page.status, 200);
  assert.equal(page.headers.get("accept-ranges"), null);
});

test("hashed assets are cached for a year, but a missing one is not", async () => {
  const status = { "/_astro/a.js": 200, "/_astro/b.js": 304, "/_astro/gone.js": 404 };
  const ASSETS = { fetch: async (request) => new Response(null, { status: status[new URL(request.url).pathname] }) };
  const { env } = await makeEnv({ ASSETS });
  const cache = async (path) => (await call(env, path)).headers.get("cache-control");
  assert.equal(await cache("/_astro/a.js"), "public, max-age=31536000, immutable");
  assert.equal(await cache("/_astro/b.js"), "public, max-age=31536000, immutable");
  assert.equal(await cache("/_astro/gone.js"), "no-store");
});

test("an alias host never redirects off the site", async () => {
  const { env } = await makeEnv({ REDIRECT_HOSTS: "www.rota.example" });
  for (const path of ["//evil.example/", "/\\evil.example/", "///evil.example/a?b=c"]) {
    const response = await worker.fetch(new Request(`https://www.rota.example${path}`), env);
    assert.equal(response.status, 301);
    assert.equal(new URL(response.headers.get("location")).host, "rota.example", path);
  }
});

test("a badly escaped release path is not found, not a failure", async () => {
  const { env } = await makeEnv();
  assert.equal((await call(env, "/releases/%")).status, 404);
});

test("request bodies are cut off at the limit instead of being buffered", async () => {
  const { env } = await makeEnv();
  for (const [path, limit] of [["/api/license/verify", 16 * 1024], ["/api/stripe/webhook", 1024 * 1024]]) {
    let sent = 0;
    const body = new ReadableStream({
      pull(controller) {
        sent += 65536;
        if (sent > 16 * 1024 * 1024) controller.close();
        else controller.enqueue(new Uint8Array(65536));
      },
    });
    const response = await call(env, path, { method: "POST", body, duplex: "half" });
    assert.equal(response.status, 413, path);
    assert.ok(sent <= limit + 4 * 65536, `${path} read ${sent} bytes`);
  }
});

test("racing activations cannot exceed the device limit", async () => {
  const { env } = await makeEnv({ LICENSE_MAX_DEVICES: "2" });
  await deliver(env, completed());
  const licenseKey = env.DB.raw.prepare("SELECT license_key FROM licenses").get().license_key;
  const verify = (deviceId) => call(env, "/api/license/verify", { method: "POST", body: JSON.stringify({ licenseKey, deviceId }) });
  const statuses = (await Promise.all(Array.from({ length: 6 }, (_, i) => verify(`device-0000000${i}`)))).map((r) => r.status);
  assert.deepEqual(statuses.sort(), [200, 200, 409, 409, 409, 409]);
  assert.equal(env.DB.raw.prepare("SELECT COUNT(*) AS n FROM activations").get().n, 2);
});

test("a webhook that dies before its license is saved is processed when Stripe retries", async () => {
  const { env } = await makeEnv();
  // The Worker is evicted: the license is never written and no cleanup runs.
  const { prepare, batch } = env.DB;
  const dead = () => Promise.reject(new Error("evicted"));
  env.DB.prepare = (sql) => (/INTO licenses|DELETE FROM stripe_events/.test(sql) ? { bind: () => ({ run: dead, runNow() { throw new Error("evicted"); } }) } : prepare(sql));
  await deliver(env, completed()).catch(() => {});
  Object.assign(env.DB, { prepare, batch });
  const retry = await deliver(env, completed());
  assert.equal(retry.status, 200);
  assert.equal(env.DB.raw.prepare("SELECT COUNT(*) AS n FROM licenses").get().n, 1);
});

test("a late subscription update does not revive a canceled license", async () => {
  const { env } = await makeEnv();
  await deliver(env, completed());
  const event = (id, type, status) => ({ id, type, data: { object: { id: "sub_123", status } } });
  const status = () => env.DB.raw.prepare("SELECT status FROM licenses").get().status;
  await deliver(env, event("evt_a", "customer.subscription.updated", "past_due"));
  await deliver(env, event("evt_b", "customer.subscription.updated", "active"));
  assert.equal(status(), "active", "a paid invoice restores a past due license");
  await deliver(env, event("evt_c", "customer.subscription.deleted", "canceled"));
  await deliver(env, event("evt_d", "customer.subscription.updated", "active"));
  assert.equal(status(), "canceled");
});

test("releases.json reads the bucket once a minute per host, whatever the query", async () => {
  const RELEASES = fakeR2({ "releases/Rota-1.0.0-1.json": JSON.stringify({ version: "1.0.0", build: "1", url: "/releases/Rota-1.0.0-1.dmg" }) });
  let lists = 0;
  const { env } = await makeEnv({ REDIRECT_HOSTS: "old.example", RELEASES: { ...RELEASES, list: (o) => (lists++, RELEASES.list(o)) } });
  const store = new Map();
  globalThis.caches = {
    default: {
      match: async (key) => store.get(key.url ?? key)?.clone(),
      put: async (key, response) => void store.set(key.url ?? key, response),
    },
  };
  try {
    const first = await (await call(env, "/releases.json")).text();
    const second = await call(env, "/releases.json?bust=1");
    assert.equal(await second.text(), first);
    assert.equal(second.headers.get("cache-control"), "public, max-age=60");
    assert.equal(lists, 1);
    const old = await (await worker.fetch(new Request("https://old.example/releases.json"), env)).json();
    assert.equal(old.releases[0].url, "https://old.example/releases/Rota-1.0.0-1.dmg");
  } finally {
    delete globalThis.caches;
  }
});

test("Worker responses forbid content sniffing", async () => {
  const { env } = await makeEnv({ RELEASES: fakeR2({ "latest.json": "{}", "releases/a.txt": "<script>" }) });
  for (const path of ["/latest.json", "/releases.json", "/releases/a.txt", "/api/unknown"]) {
    assert.equal((await call(env, path)).headers.get("x-content-type-options"), "nosniff", path);
  }
});

test("the content security policy allows exactly the built inline scripts", async () => {
  const { securityHeaders } = await import("../scripts/csp.mjs");
  const html = '<script type="module">let a=1;</script><script src="/x.js"></script><script type="application/ld+json">{}</script>';
  const policy = securityHeaders([html, html]);
  const hash = Buffer.from(await webcrypto.subtle.digest("SHA-256", Buffer.from("let a=1;"))).toString("base64");
  assert.match(policy, new RegExp(`script-src 'self' https://static\\.cloudflareinsights\\.com 'sha256-${hash.replace(/[+/]/g, "\\$&")}';`));
  assert.match(policy, /frame-ancestors 'none'/);
  assert.match(policy, /X-Frame-Options: DENY/);
  assert.ok(policy.split("\n").every((line) => line.length < 2000), "Cloudflare's _headers line limit");
});
