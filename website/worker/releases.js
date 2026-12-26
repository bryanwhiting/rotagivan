// Release downloads served from the private R2 bucket bound as RELEASES.
// The release script uploads versioned files under releases/ and writes
// latest.json last, so the manifest never points at a missing file.
import { error } from "./http.js";

const SAFE_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const TYPES = {
  dmg: "application/x-apple-diskimage",
  zip: "application/zip",
  json: "application/json; charset=utf-8",
  txt: "text/plain; charset=utf-8",
};

export async function readManifest(env) {
  const object = await env.RELEASES.get("latest.json");
  if (!object) return null;
  try {
    return JSON.parse(await object.text());
  } catch {
    return null;
  }
}

/**
 * The manifest's download URLs are rewritten to the host that was asked, so
 * an app that fetched latest.json from rota.silvermine.dev (the hostname in
 * builds before rotahud.com) is offered files on that same host; the app only
 * accepts downloads from the manifest's own host.
 */
export function manifestForHost(manifest, requestURL) {
  const origin = new URL(requestURL);
  const rehost = (value) => {
    if (typeof value !== "string") return value;
    const url = new URL(value, origin);
    url.protocol = origin.protocol;
    url.host = origin.host;
    return url.toString();
  };
  const out = { ...manifest, url: rehost(manifest.url) };
  if (manifest.zip && typeof manifest.zip === "object") out.zip = { ...manifest.zip, url: rehost(manifest.zip.url) };
  return out;
}

export async function handleLatestJSON(request, env) {
  const object = await env.RELEASES.get("latest.json");
  if (!object) return error(404, "no_release", "No release has been published yet.");
  let body = null;
  if (request.method !== "HEAD") {
    try {
      body = JSON.stringify(manifestForHost(JSON.parse(await object.text()), request.url), null, 2) + "\n";
    } catch {
      return error(500, "bad_manifest", "Release manifest is invalid.");
    }
  }
  return new Response(body, {
    headers: {
      "content-type": TYPES.json,
      "cache-control": "public, max-age=60, must-revalidate",
      "x-content-type-options": "nosniff",
      "access-control-allow-origin": "*",
      etag: object.httpEtag,
    },
  });
}

/** Every release manifest in the bucket (releases/*.json), parsed; unreadable ones are skipped. */
export async function listReleaseManifests(env) {
  const keys = [];
  let cursor;
  do {
    const page = await env.RELEASES.list({ prefix: "releases/", cursor });
    for (const object of page.objects ?? []) if (object.key.endsWith(".json")) keys.push(object.key);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  const manifests = await Promise.all(
    keys.map(async (key) => {
      try {
        const object = await env.RELEASES.get(key);
        const manifest = object ? JSON.parse(await object.text()) : null;
        const valid = manifest && typeof manifest === "object" && !Array.isArray(manifest) && typeof manifest.version === "string";
        return valid ? { key, manifest } : null;
      } catch {
        return null;
      }
    }),
  );
  return manifests.filter(Boolean);
}

/** Dotted versions and builds compare part by part, numerically where both parts are numbers. */
export function compareVersions(a = "", b = "") {
  const left = String(a).split(/[.\-+]/);
  const right = String(b).split(/[.\-+]/);
  for (let i = 0; i < Math.max(left.length, right.length); i++) {
    const x = left[i] ?? "";
    const y = right[i] ?? "";
    if (x === y) continue;
    const nx = /^\d+$/.test(x) ? Number(x) : NaN;
    const ny = /^\d+$/.test(y) ? Number(y) : NaN;
    if (!Number.isNaN(nx) && !Number.isNaN(ny)) return nx - ny;
    return x < y ? -1 : 1;
  }
  return 0;
}

/** Newest first: by publishedAt when both have one, else by version, then build. */
export function newestFirst(a, b) {
  const ta = Date.parse(a.publishedAt);
  const tb = Date.parse(b.publishedAt);
  if (Number.isFinite(ta) && Number.isFinite(tb) && ta !== tb) return tb - ta;
  return compareVersions(b.version, a.version) || compareVersions(b.build, a.build);
}

/** GET /releases.json: {"releases": [manifest, ...]}, newest first, download URLs on the asked host. */
export async function handleReleasesJSON(request, env) {
  // One bucket read per release is too much work for every visit, so each edge
  // location keeps the list for its minute. The query is not part of the key.
  const cache = request.method === "GET" ? globalThis.caches?.default : undefined;
  const key = new URL("/releases.json", request.url).toString();
  const cached = await cache?.match(key);
  if (cached) return cached;
  let body = null;
  if (request.method !== "HEAD") {
    const entries = await listReleaseManifests(env);
    entries.sort((a, b) => newestFirst(a.manifest, b.manifest) || (a.key < b.key ? -1 : 1));
    const releases = [];
    for (const { manifest } of entries) {
      try {
        releases.push(manifestForHost(manifest, request.url));
      } catch {
        // A manifest whose URLs do not parse is left out rather than failing the list.
      }
    }
    body = JSON.stringify({ releases }, null, 2) + "\n";
  }
  const response = new Response(body, {
    headers: {
      "content-type": TYPES.json,
      "cache-control": "public, max-age=60",
      "x-content-type-options": "nosniff",
      "access-control-allow-origin": "*",
    },
  });
  await cache?.put(key, response.clone());
  return response;
}

export async function handleLatestDownload(request, env, format = "dmg") {
  const manifest = await readManifest(env);
  const target = format === "zip" ? manifest?.zip?.url : manifest?.url;
  if (!target) return error(404, "no_release", "No release has been published yet.");
  const location = new URL(target, request.url);
  // Only ever redirect to our own versioned files.
  if (!location.pathname.startsWith("/releases/")) return error(500, "bad_manifest", "Release manifest is invalid.");
  return new Response(null, {
    status: 302,
    headers: { location: location.pathname, "cache-control": "no-store" },
  });
}

export async function handleReleaseFile(request, env, name) {
  if (!SAFE_NAME.test(name)) return error(404, "not_found", "Release file not found.");
  const key = `releases/${name}`;
  const isHead = request.method === "HEAD";
  const object = isHead
    ? await env.RELEASES.head(key)
    : await env.RELEASES.get(key, { range: request.headers, onlyIf: request.headers });
  if (!object) return error(404, "not_found", "Release file not found.");
  const headers = new Headers();
  object.writeHttpMetadata(headers);
  const extension = name.split(".").pop().toLowerCase();
  headers.set("content-type", TYPES[extension] ?? "application/octet-stream");
  headers.set("etag", object.httpEtag);
  headers.set("accept-ranges", "bytes");
  headers.set("x-content-type-options", "nosniff");
  // Versioned names never change contents.
  headers.set("cache-control", "public, max-age=31536000, immutable");
  if (extension === "dmg" || extension === "zip") {
    headers.set("content-disposition", `attachment; filename="${name}"`);
  }
  if (isHead) {
    headers.set("content-length", String(object.size));
    return new Response(null, { headers });
  }
  if (!("body" in object) || !object.body) {
    // onlyIf precondition failed.
    return new Response(null, { status: 304, headers });
  }
  if (object.range && request.headers.has("range")) {
    const range = object.range;
    // R2 may name every field and leave the unused ones undefined.
    const length = range.suffix != null ? Math.min(range.suffix, object.size) : (range.length ?? object.size - (range.offset ?? 0));
    const offset = range.suffix != null ? object.size - length : (range.offset ?? 0);
    headers.set("content-range", `bytes ${offset}-${offset + length - 1}/${object.size}`);
    headers.set("content-length", String(length));
    return new Response(object.body, { status: 206, headers });
  }
  headers.set("content-length", String(object.size));
  return new Response(object.body, { headers });
}
