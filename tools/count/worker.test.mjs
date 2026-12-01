import test from "node:test";
import assert from "node:assert/strict";
import worker from "./worker.js";

function fakeEnv() {
  const writes = [];
  return { writes, COUNTS: { writeDataPoint: (p) => writes.push(p) } };
}

const send = (body, { path = "/v1", method = "POST" } = {}) =>
  new Request(`https://count.example${path}`, {
    method,
    body: method === "GET" || method === "HEAD" ? undefined : typeof body === "string" ? body : JSON.stringify(body),
  });

const valid = { event: "install", platform: "macos", version: "0.1.0" };

test("a valid event is written and answered with 204", async () => {
  const env = fakeEnv();
  const res = await worker.fetch(send(valid), env);
  assert.equal(res.status, 204);
  assert.deepEqual(env.writes, [{ blobs: ["install", "macos", "0.1.0"], indexes: ["macos"] }]);
});

test("every event and platform is accepted", async () => {
  for (const event of ["install", "active"]) {
    for (const platform of ["macos", "ipados", "android", "androidtv"]) {
      const env = fakeEnv();
      const res = await worker.fetch(send({ event, platform, version: "1.2.3-beta+4" }), env);
      assert.equal(res.status, 204);
      assert.equal(env.writes.length, 1);
    }
  }
});

test("a bad event, platform or version is a 400 and writes nothing", async () => {
  const bad = [
    { ...valid, event: "launch" },
    { ...valid, event: undefined },
    { ...valid, platform: "windows" },
    { ...valid, platform: 1 },
    { ...valid, version: "" },
    { ...valid, version: "1 0" },
    { ...valid, version: "a".repeat(33) },
    { ...valid, version: "1.0/../x" },
    { ...valid, version: 1 },
    [],
    null,
  ];
  for (const b of bad) {
    const env = fakeEnv();
    const res = await worker.fetch(send(JSON.stringify(b)), env);
    assert.equal(res.status, 400, JSON.stringify(b));
    assert.equal(env.writes.length, 0);
  }
  const env = fakeEnv();
  assert.equal((await worker.fetch(send("not json at all"), env)).status, 400);
  assert.equal(env.writes.length, 0);
});

test("a 32 character version is fine", async () => {
  const env = fakeEnv();
  const res = await worker.fetch(send({ ...valid, version: "a".repeat(32) }), env);
  assert.equal(res.status, 204);
});

test("a body over 1024 bytes is a 413", async () => {
  const env = fakeEnv();
  const res = await worker.fetch(send({ ...valid, pad: "x".repeat(1100) }), env);
  assert.equal(res.status, 413);
  assert.equal(env.writes.length, 0);
});

test("only POST to /v1", async () => {
  const env = fakeEnv();
  assert.equal((await worker.fetch(send(valid, { method: "GET" }), env)).status, 405);
  assert.equal((await worker.fetch(send(valid, { method: "PUT" }), env)).status, 405);
  assert.equal((await worker.fetch(send(valid, { path: "/" }), env)).status, 404);
  assert.equal((await worker.fetch(send(valid, { path: "/v2" }), env)).status, 404);
  assert.equal((await worker.fetch(send(valid, { method: "GET", path: "/x" }), env)).status, 404);
  assert.equal(env.writes.length, 0);
});
