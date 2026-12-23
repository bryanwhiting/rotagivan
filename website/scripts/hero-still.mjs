// Renders the hero trackpad's still images (public/hero/pad-*) from the
// live three.js scene, so the still and the canvas that replaces it match.
// Run after changing src/scripts/hero3d.ts or `space` in wheel-data.ts:
//   npm run build && npm run preview &
//   PLAYWRIGHT=/path/to/playwright-core/index.mjs node scripts/hero-still.mjs [url]
// Needs Google Chrome; playwright-core is not a dependency of the site.
import { mkdir, writeFile } from "node:fs/promises";
import sharp from "sharp"; // comes with Astro
const { chromium } = await import(process.env.PLAYWRIGHT ?? "playwright-core");
const url = process.argv[2] ?? "http://127.0.0.1:4321/";
const out = new URL("../public/hero/", import.meta.url);
const SIZES = { "": 960, "-small": 560 };

await mkdir(out, { recursive: true });
const browser = await chromium.launch({ channel: "chrome", args: ["--use-angle=metal"] });
for (const colorScheme of ["light", "dark"]) {
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2, colorScheme });
  await page.goto(url);
  // Focusing a tile lights it and keeps the opening gesture from playing.
  await page.locator("[data-buttons] [data-i='1']").focus();
  await page.waitForSelector(".scene.live");
  await page.addStyleTag({
    content: `*{visibility:hidden!important}html,body,.home-hero{background:none!important}
      .home-hero{overflow:visible!important}.scene-canvas{visibility:visible!important}`,
  });
  await page.waitForTimeout(1500);
  const png = await page.locator("[data-canvas]").screenshot({ omitBackground: true });
  // AVIF keeps the soft shadows smooth in half the bytes. WebP is the fallback.
  const save = async (name, image) => {
    const bytes = await image.toBuffer();
    await writeFile(new URL(name, out), bytes);
    console.log(`${name} ${bytes.length} bytes`);
  };
  for (const [suffix, size] of Object.entries(SIZES))
    await save(`pad-${colorScheme}${suffix}.avif`, sharp(png).resize(size, size).avif({ quality: 58, effort: 8 }));
  await save(`pad-${colorScheme}.webp`, sharp(png).resize(960, 960).webp({ quality: 74, alphaQuality: 90, effort: 6, smartSubsample: true }));
  await page.close();
}
await browser.close();
