export interface Env {
  REPORTS: KVNamespace;
  DIAG_ADMIN_TOKEN?: string;
}

const ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ";
const MAX_BYTES = 256 * 1024;
const TTL_SECONDS = 7 * 24 * 60 * 60;

export function makeCode(): string {
  const bytes = new Uint8Array(4);
  crypto.getRandomValues(bytes);
  let suffix = "";
  for (const b of bytes) suffix += ALPHABET[b % ALPHABET.length];
  return `BMP-${suffix}`;
}

export async function handleRequest(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);

  if (request.method === "GET" && url.pathname === "/health") {
    return Response.json({ ok: true });
  }

  if (request.method === "POST" && url.pathname === "/v1/reports") {
    const raw = await request.text();
    if (!raw || raw.length > MAX_BYTES) {
      return Response.json({ error: "Report must be non-empty and under 256 KB" }, { status: 413 });
    }
    let parsed: Record<string, unknown>;
    try {
      parsed = JSON.parse(raw);
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("not object");
    } catch {
      return Response.json({ error: "Invalid JSON payload" }, { status: 400 });
    }
    const id = makeCode();
    const record = {
      id,
      receivedAt: new Date().toISOString(),
      report: parsed,
    };
    await env.REPORTS.put(id, JSON.stringify(record), { expirationTtl: TTL_SECONDS });
    return Response.json({ id }, { status: 201 });
  }

  const match = url.pathname.match(/^\/v1\/reports\/(BMP-[A-Z0-9]{4})$/);
  if (request.method === "GET" && match) {
    const expected = env.DIAG_ADMIN_TOKEN;
    const auth = request.headers.get("Authorization") ?? "";
    if (!expected || auth !== `Bearer ${expected}`) {
      return Response.json({ error: "Unauthorized" }, { status: 401 });
    }
    const stored = await env.REPORTS.get(match[1]);
    if (!stored) return Response.json({ error: "Not found" }, { status: 404 });
    return new Response(stored, {
      status: 200,
      headers: { "Content-Type": "application/json" },
    });
  }

  return Response.json({ error: "Not found" }, { status: 404 });
}

export default {
  fetch: handleRequest,
};
