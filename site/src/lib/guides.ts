import { getCollection } from "astro:content";

const showDrafts = import.meta.env.DEV || import.meta.env.SHOW_DRAFTS === "1";

export const guidePath = (id: string) => `/guides/${id}`;

export async function getGuides() {
  const all = await getCollection("guides", (g) => showDrafts || !g.data.draft);
  return all.sort((a, b) => a.data.order - b.data.order);
}
