import { defineConfig } from "astro/config";
import { securityHeadersIntegration } from "./scripts/csp.mjs";
export default defineConfig({
  output: "static",
  trailingSlash: "always",
  // Styles ship inside each page, so nothing blocks the first paint.
  build: { inlineStylesheets: "always" },
  integrations: [securityHeadersIntegration()],
  site: process.env.SITE_URL || "https://rotahud.com",
});
