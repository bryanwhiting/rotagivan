// Draws public/og.jpg (1200x630) and public/apple-touch-icon.png (180x180).
// Run after changing the headline or the wheel: `npm ci --prefix video`, then
// `node scripts/social-image.mjs`.
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";
import { tilePath, root, slotAngle, iconMarkup } from "../src/scripts/wheel-data.ts";

const { chromium } = createRequire(new URL("../video/package.json", import.meta.url))("playwright");
const out = (name) => fileURLToPath(new URL(`../public/${name}`, import.meta.url));
const mark = readFileSync(out("favicon.svg"), "utf8");
const icon = (tile, i) => {
  const a = (slotAngle(i, 8) * Math.PI) / 180;
  return `<svg x="${152 + 108 * Math.cos(a) - 16}" y="${152 + 108 * Math.sin(a) - 16}" width="32" height="32" viewBox="0 0 24 24" fill="none" stroke="${i === 1 ? "#fff" : "#94ccff"}" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round">${iconMarkup(tile)}</svg>`;
};
const card = `<!doctype html><style>
  body { margin: 0; width: 1200px; height: 630px; overflow: hidden; position: relative; color: #f5f7fa; font-family: system-ui, "Helvetica Neue", Arial, sans-serif;
    background: radial-gradient(720px 520px at 80% 62%, rgba(10,135,148,.75), transparent), radial-gradient(600px 460px at 6% 100%, rgba(118,92,214,.42), transparent), linear-gradient(#060912, #0c1628 60%, #18303f); }
  .brand { position: absolute; left: 72px; top: 64px; display: flex; align-items: center; gap: 16px; font-size: 34px; font-weight: 700; }
  .brand svg { width: 52px; height: 52px; }
  h1 { position: absolute; left: 72px; top: 206px; margin: 0; font-size: 92px; line-height: 1; letter-spacing: -.04em; }
  p { position: absolute; left: 72px; top: 440px; margin: 0; font-size: 31px; line-height: 1.35; color: #bccbd6; }
  .wheel { position: absolute; left: 656px; top: 61px; width: 508px; height: 508px; filter: drop-shadow(0 24px 50px rgba(0,0,0,.55)); }
</style><div class="brand">${mark}Rota</div><h1>Your Mac,<br>one tap away.</h1><p>A wheel of your apps, windows,<br>tabs and macros. Free for Mac.</p>
<svg class="wheel" viewBox="0 0 304 304"><circle cx="152" cy="152" r="151" fill="rgba(26,28,33,.82)" stroke="rgba(255,255,255,.3)"/>
${root.map((_, i) => `<path d="${tilePath(i, 8)}" fill="${i === 1 ? "rgba(148,204,255,.34)" : "rgba(255,255,255,.045)"}" stroke="${i === 1 ? "#b9e0ff" : "rgba(255,255,255,.14)"}"/>`).join("")}
${root.map(icon).join("")}<circle cx="152" cy="152" r="27" fill="#17181b" stroke="rgba(148,204,255,.5)"/></svg>`;

const browser = await chromium.launch({ executablePath: process.env.CHROMIUM || undefined });
const page = await browser.newPage({ viewport: { width: 1200, height: 630 } });
await page.setContent(card);
await page.screenshot({ path: out("og.jpg"), type: "jpeg", quality: 86 });
await page.setViewportSize({ width: 180, height: 180 });
// iOS rounds the corners itself, so the tile fills the square.
await page.setContent(`<style>body{margin:0;background:#0a8794}svg{display:block;width:180px;height:180px}</style>${mark}`);
await page.screenshot({ path: out("apple-touch-icon.png") });
await browser.close();
