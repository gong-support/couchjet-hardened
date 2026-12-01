// @ts-check
import { defineConfig } from "astro/config";
import tailwindcss from "@tailwindcss/vite";

// Deployed on Cloudflare Pages: static output, no base path.
// `file` format emits guides/x.html, which Pages serves at /guides/x with no slash.
export default defineConfig({
  site: /** @type {any} */ (globalThis).process?.env?.PUBLIC_SITE_URL || "https://couchjet.app",
  build: { format: "file" },
  trailingSlash: "never",
  vite: {
    plugins: [tailwindcss()],
  },
});
