import { defineConfig } from "astro/config";
export default defineConfig({
  output: "static",
  trailingSlash: "always",
  // One request paints the page; the styles are about 16 KB compressed.
  build: { inlineStylesheets: "always" },
  site: process.env.SITE_URL || "https://rotahud.com",
});
