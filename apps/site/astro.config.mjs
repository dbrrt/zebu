import sitemap from "@astrojs/sitemap";
import { defineConfig } from "astro/config";

export default defineConfig({
  site: "https://dbrrt.github.io",
  base: "/zebu",
  trailingSlash: "always",
  // OpenMint builds /docs from the docs folder. See .github/workflows/pages.yml.
  // Astro does not prefix redirect targets with `base`.
  redirects: {
    "/guide": "/zebu/docs/",
    "/reference": "/zebu/docs/reference/types/",
  },
  devToolbar: { enabled: false },
  integrations: [sitemap()],
});
