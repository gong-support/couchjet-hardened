/** Set when the first release is published. While null the page says "coming soon". */
export const sourceUrl = "https://github.com/thevrus/couchjet";
export const downloadUrl: string | null = `${sourceUrl}/releases/latest`;
/** One link per platform; null shows "Soon" in the download menu until that build is published. */
export const downloads: { name: string; url: string | null }[] = [
  { name: "Mac", url: downloadUrl },
  { name: "iPad", url: downloadUrl },
  { name: "Android phone", url: downloadUrl },
  { name: "Android TV", url: downloadUrl },
];

/** The site's public origin, no trailing slash. Set by `site` in astro.config.mjs (PUBLIC_SITE_URL overrides it for preview builds). */
export const siteUrl: string = import.meta.env.SITE.replace(/\/$/, "");
/** Absolute URL for a site path. "/" gives the bare origin. */
export const abs = (path: string) => `${siteUrl}${path === "/" ? "" : path}`;
