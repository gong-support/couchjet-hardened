// Anonymous install and active counter for Couchjet.
//
// This worker never reads request.headers, request.cf or the client IP. It looks only at the
// method, the path and the JSON body, and stores three strings: event, platform, version.

const MAX_BODY = 1024;
const EVENTS = new Set(["install", "active"]);
const PLATFORMS = new Set(["macos", "ipados", "android", "androidtv"]);
const VERSION = /^[0-9A-Za-z.+-]{1,32}$/;

const reply = (status) => new Response(null, { status });

export default {
  async fetch(request, env) {
    if (new URL(request.url).pathname !== "/v1") return reply(404);
    if (request.method !== "POST") return reply(405);

    const body = await readCapped(request, MAX_BODY);
    if (body === null) return reply(413);

    let data;
    try {
      data = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(body));
    } catch {
      return reply(400);
    }
    if (data === null || typeof data !== "object" || Array.isArray(data)) return reply(400);
    const { event, platform, version } = data;
    if (
      typeof event !== "string" || !EVENTS.has(event) ||
      typeof platform !== "string" || !PLATFORMS.has(platform) ||
      typeof version !== "string" || !VERSION.test(version)
    ) {
      return reply(400);
    }

    // Not awaited: it returns at once and the write happens after the response.
    env.COUNTS.writeDataPoint({ blobs: [event, platform, version], indexes: [platform] });
    return reply(204);
  },
};

/** The body's bytes, or null when it is longer than `max`. Never holds more than `max` + one chunk. */
async function readCapped(request, max) {
  if (!request.body) return new Uint8Array(0);
  const reader = request.body.getReader();
  const chunks = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > max) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const out = new Uint8Array(size);
  let at = 0;
  for (const c of chunks) {
    out.set(c, at);
    at += c.byteLength;
  }
  return out;
}
