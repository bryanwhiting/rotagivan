// Security headers for the built pages, added to dist/_headers after a build.
// Inline scripts are allowed by hash, so an injected script does not run.
import { createHash } from "node:crypto";
import { appendFileSync, readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const INLINE_SCRIPT = /<script\b([^>]*)>([\s\S]*?)<\/script>/g;

/** The `_headers` rule for the given pages' HTML. */
export function securityHeaders(pages) {
  const hashes = new Set();
  for (const html of pages) {
    for (const [, attributes, code] of html.matchAll(INLINE_SCRIPT)) {
      // JSON-LD is data: it never runs, so the policy does not apply to it.
      if (/\ssrc=/.test(attributes) || attributes.includes("application/ld+json")) continue;
      hashes.add(`'sha256-${createHash("sha256").update(code).digest("base64")}'`);
    }
  }
  const policy = [
    "default-src 'self'",
    // Cloudflare adds its Web Analytics beacon to pages as it serves them.
    `script-src ${["'self'", "https://static.cloudflareinsights.com", ...[...hashes].sort()].join(" ")}`,
    "connect-src 'self' https://cloudflareinsights.com",
    // Pages use style attributes, which hashes cannot allow.
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob:",
    "object-src 'none'",
    "base-uri 'none'",
    "form-action 'self'",
    "frame-ancestors 'none'",
  ].join("; ");
  const lines = [
    "/*",
    `  Content-Security-Policy: ${policy}`,
    "  X-Frame-Options: DENY",
    "  Strict-Transport-Security: max-age=31536000",
  ];
  if (lines.some((line) => line.length >= 2000)) throw new Error("A _headers line is over Cloudflare's 2,000 character limit.");
  return lines.join("\n");
}

/** Astro integration: hash what was built, then write the rule. */
export function securityHeadersIntegration() {
  return {
    name: "security-headers",
    hooks: {
      "astro:build:done": ({ dir }) => {
        const root = fileURLToPath(dir);
        const pages = readdirSync(root, { recursive: true })
          .filter((file) => file.endsWith(".html"))
          .map((file) => readFileSync(join(root, file), "utf8"));
        appendFileSync(join(root, "_headers"), `\n${securityHeaders(pages)}\n`);
      },
    },
  };
}
