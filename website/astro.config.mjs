import { defineConfig } from "astro/config";
export default defineConfig({
  output: "static",
  trailingSlash: "always",
  // Styles ship inside each page, so nothing blocks the first paint.
  build: { inlineStylesheets: "always" },
  site: process.env.SITE_URL || "https://rotahud.com",
});
