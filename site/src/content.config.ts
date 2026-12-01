import { defineCollection } from "astro:content";
import { glob } from "astro/loaders";
import { z } from "astro/zod";

// YAML turns an unquoted 2026-11-30 into a Date and a quoted one into a string.
// Accept both and keep a plain ISO day, so a hand edit can't change a datePublished.
const isoDate = z
  .union([z.string(), z.date()])
  .transform((v) => (typeof v === "string" ? v : v.toISOString().slice(0, 10)));

const guides = defineCollection({
  loader: glob({ pattern: "**/*.md", base: "./src/content/guides" }),
  schema: z.object({
    /** Position in the guides list. Lower first. */
    order: z.number().int(),
    /** The <title>, written for a search result. */
    title: z.string(),
    /** The page heading. */
    h1: z.string(),
    /** The meta description. */
    description: z.string(),
    published: isoDate,
    /** Last day the facts were checked. Never bump `published` to fake freshness. */
    modified: isoDate,
    /** A named author. Left out, the byline and schema say "The Couchjet team". */
    author: z.object({ name: z.string(), url: z.string().optional() }).optional(),
    /** Drafts build in dev and with SHOW_DRAFTS=1, never in a normal production build. */
    draft: z.boolean().default(false),
  }),
});

export const collections = { guides };
