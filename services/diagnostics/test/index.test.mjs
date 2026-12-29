import test from "node:test";
import assert from "node:assert/strict";
import { handleRequest } from "../src/index.ts";

function makeKV() {
  const map = new Map();
  return {
    async put(k, v) { map.set(k, v); },
    async get(k) { return map.get(k) ?? null; },
  };
}

test("POST /v1/reports stores anonymized report and GET retrieves with bearer token", async () => {
  const env = { REPORTS: makeKV(), DIAG_ADMIN_TOKEN: "test-secret" };
  const postRes = await handleRequest(
    new Request("https://bumper-diagnostics.signalnerve.workers.dev/v1/reports", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ appVersion: "0.9.0", platform: "tvOS", connectionMode: "remote" }),
    }),
    env
  );
  assert.equal(postRes.status, 201);
  const { id } = await postRes.json();
  assert.match(id, /^BMP-[2-9A-HJ-NP-Z]{4}$/);

  const unauth = await handleRequest(
    new Request(`https://bumper-diagnostics.signalnerve.workers.dev/v1/reports/${id}`),
    env
  );
  assert.equal(unauth.status, 401);

  const fetched = await handleRequest(
    new Request(`https://bumper-diagnostics.signalnerve.workers.dev/v1/reports/${id}`, {
      headers: { Authorization: "Bearer test-secret" },
    }),
    env
  );
  assert.equal(fetched.status, 200);
  const body = await fetched.json();
  assert.equal(body.id, id);
  assert.equal(body.report.platform, "tvOS");
});

test("POST /v1/reports rejects oversized payloads", async () => {
  const env = { REPORTS: makeKV(), DIAG_ADMIN_TOKEN: "test-secret" };
  const huge = JSON.stringify({ pad: "x".repeat(300 * 1024) });
  const res = await handleRequest(
    new Request("https://bumper-diagnostics.signalnerve.workers.dev/v1/reports", {
      method: "POST",
      body: huge,
    }),
    env
  );
  assert.equal(res.status, 413);
});
