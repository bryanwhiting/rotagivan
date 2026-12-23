// Workers Static Assets ignores Range and answers 200 with the whole file.
// Apple requires byte ranges for video in Safari, and seeking ahead of the
// download needs them in any browser, so the Worker slices the file.

/** Answers a single `bytes=` range from a complete 200 asset response; anything else passes through. */
export async function serveRange(request, asset) {
  if (asset.status !== 200) return asset;
  const headers = new Headers(asset.headers);
  headers.set("accept-ranges", "bytes");
  const whole = () => new Response(asset.body, { status: 200, headers });
  const match = /^bytes=(\d*)-(\d*)$/.exec(request.headers.get("range")?.trim() ?? "");
  const ifRange = request.headers.get("if-range");
  if (request.method !== "GET" || !match || !(match[1] || match[2])) return whole();
  if (ifRange && ifRange !== asset.headers.get("etag")) return whole();

  const bytes = await asset.arrayBuffer();
  const size = bytes.byteLength;
  const start = match[1] ? Number(match[1]) : Math.max(0, size - Number(match[2]));
  const end = match[1] && match[2] ? Math.min(Number(match[2]), size - 1) : size - 1;
  if (match[1] && match[2] && Number(match[2]) < start) {
    // An invalid range is ignored, per RFC 9110.
    headers.set("content-length", String(size));
    return new Response(bytes, { status: 200, headers });
  }
  if (start >= size) {
    headers.set("content-range", `bytes */${size}`);
    headers.delete("content-length");
    return new Response(null, { status: 416, headers });
  }
  headers.set("content-range", `bytes ${start}-${end}/${size}`);
  headers.set("content-length", String(end - start + 1));
  return new Response(bytes.slice(start, end + 1), { status: 206, headers });
}
