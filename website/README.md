# Rota website

Astro static marketing site for Cloudflare Workers Static Assets. Pages: home, download (direct DMG link from `/latest.json`, the latest release notes, three install steps, checksum), changelog (every published build and its notes, from `/releases.json`), pricing (Voice mode checkout), purchase success, and a custom 404.

The site is styled after the macOS app rather than a generic landing page: system font (SF on a Mac) throughout, a 36px menu bar with a live clock, hairline cards, and the app's RotaTokens for radii, spacing, control sizes and the petrol accent. Inner pages share the same sky behind their heading, with a large static Air wheel (`src/components/Sky.astro`; each page lights a different tile). It follows the system appearance; the hero and closing "stages" sit on an SVG wallpaper (`src/components/Wallpaper.astro`) that switches from day to night colours with it.

The hero is a working Air HUD (`src/components/Wheel.astro`, `src/scripts/wheel.ts`, tiles, copy and geometry in `src/scripts/wheel-data.ts`). The geometry is ported from `Rota/ExplorerAppearance.swift`: a 304pt graphite glass disk (the only element with `backdrop-filter`) over two blurred desktop windows, hairline rounded-wedge sectors, a breadcrumb ring, a hub that closes the wheel at the root and goes back when nested, and the light-blue glass lens that glides between tiles in the pointer's direction. Tiles respond to the pointer, a click, or keys 1 to 8 while the pointer or focus is on the wheel; group tiles open a nested wheel and Escape goes back, then closes. Reduced motion drops the glide and entrance animations; reduced transparency swaps the glass for an opaque disk and a filled sector.

Below the hero: how it works (static `MiniWheel.astro` illustrations), the tour video in a window frame, a clickable replica of the Settings window (`src/components/SettingsWindow.astro`, `src/scripts/settings-window.ts`; the HUD pane's tile count redraws a preview wheel), a privacy list and the download block. Icons are SF Symbols-style strokes in `src/icons.ts`, rendered by `src/components/Icon.astro`.

`/demo/` (not linked, noindex) keeps the earlier fake-desktop demo (`src/components/Demo.astro`, `src/styles/demo.css`) because `video/record.mjs` records the tour from it.

## Local preview

```sh
cd website
npm ci
npm run dev
```

Open http://127.0.0.1:4321. Use Node 22.19+ (a Wrangler transitive dependency requires it). The site also built and passed a deployment dry-run on the initial development Mac's Node 22.16, with that engine warning.

```sh
npm run check
npm run build
npm run deploy:check
```

Download links point at `/download/latest` in the HTML and switch to the DMG URL from `/latest.json` once it loads (`src/scripts/latest.ts` shares one request per page). Pages that show a manifest pass it to `Layout` as `manifest`, which preloads it; the page reads completely without it, and room is reserved so nothing moves when it arrives. The changelog says so after 3 seconds and offers a retry after 20. The download page hides the right-click › Open step when the manifest reports `notarized: true`, and lists the manifest's `notes` (an optional array of short plain-text strings) under "What's new". `astro preview` does not run the Worker, so `/latest.json` and `/releases.json` 404 there and the pages show their fallbacks (the changelog shows its error state); mock those two routes in the browser to see the pages filled in. The Voice mode checkout posts to the Worker's `/api/checkout`; until Stripe is configured it shows "purchases open soon".

## Cloudflare deployment

The Worker `rotagivan-website` (`worker/index.js`) serves `dist/` as static
assets at https://rotahud.com (Workers custom domains; `www.rotahud.com` and
`rota.silvermine.dev` are aliases for installed apps). `assets.run_worker_first`
sends everything except the icons, poster and social image to the Worker, which
handles its own routes and hands the rest to the assets binding: release downloads from the
`rotagivan-releases` R2 bucket (`/download/latest`, `/latest.json`,
`/releases.json`, `/releases/*`), and the Voice mode payments API under
`/api/*`, backed by the `rotagivan-licenses` D1 database. The Worker does not
touch `rotagivan-sync`.

`/releases.json` returns `{"releases": [manifest, …]}`, newest first by
`publishedAt` (then version, then build). It lists every `releases/*.json`
manifest in R2, including the legacy `Rotagivan-*` names, rewrites each
manifest's URLs for the requesting host like `/latest.json` does, and is
cached for 60 seconds.

```sh
npm test            # Worker tests (node:test; in-memory D1/R2)
npm run deploy      # astro build + wrangler deploy
npm run db:migrate  # apply migrations/ to the remote D1 database
```

`scripts/cloudflare.mjs` runs Wrangler with an existing OAuth login or with
Cloudflare credentials from the environment or `~/.env`, and never prints
them. Publish app builds with `../scripts/release.sh`. For payments setup and
the app licensing contract, see `../docs/payments.md`. For signing,
notarization and the Gatekeeper status, see `../docs/customer-distribution.md`.

## Speed

- **CSS is inlined** in every page (`build.inlineStylesheets`), so the first response paints. `src/styles/global.css` holds what all pages share; `src/styles/stage.css` holds the home page's older sections and is added by `Layout` only when `stage` is set. Put page-only styles in their own file, not in `global.css`.
- **Links are ready before the click.** Speculation rules prerender Download, Pricing and Changelog on hover and prefetch home; browsers without them fetch the page on hover or touch.
- **Caching:** `/_astro/*` is immutable for a year, set in `worker/index.js` so that a 404 during a rollout is never kept. Pages last 60 seconds and images (`/hero/*` included) and the video a day (`public/_headers`). Cloudflare compresses text itself.
- **Security headers:** `scripts/csp.mjs` adds the content security policy, frame and HSTS headers to `dist/_headers` after each build, allowing the page's own inline scripts by hash. A third-party script, image or request needs a matching source there.
- **The tour video** answers byte ranges through `worker/range.js`, because Workers Static Assets does not.

`public/og.jpg` and `public/apple-touch-icon.png` are drawn by `scripts/social-image.mjs`. Add new public pages to `public/sitemap.xml`.

## Still to decide before launch

- The Voice mode price (`src/pricing.ts` plus the Stripe price) and the Stripe setup in `docs/payments.md`.
- A Developer ID-signed, notarized build. Until then, the first launch needs Open Anyway.
- Verified macOS versions and architectures. Releases currently contain whatever `build.sh` produced on this Mac (arm64).
- Support contact, terms and privacy pages.

## Verification

`astro check`, the production build, `npm test` and Wrangler's dry-run are the release checks for this static site. Check home, download, changelog and pricing at phone width (16px gutters, no horizontal scroll) in both light and dark appearance after visual changes. Cloudflare authentication/deployment must be verified separately; a dry-run is not a deployment.
