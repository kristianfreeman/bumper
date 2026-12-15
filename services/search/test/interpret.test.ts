import { describe, expect, it, vi } from "vitest";
import worker, { type Env } from "../src/index";
import { normalize } from "../src/normalize";
import { CLEF_MODEL, extractExactMinutes, questions, toIntent, type Answers, type DecisionBinding } from "../src/decision";

function memoryKV(): KVNamespace {
  const store = new Map<string, string>();
  return {
    get: async (k: string, type?: string) => (store.has(k) ? (type === "json" ? JSON.parse(store.get(k)!) : store.get(k)) : null),
    put: async (k: string, v: string) => void store.set(k, v),
  } as unknown as KVNamespace;
}

const post = (query: string) => new Request("https://search.local/v1/interpret", { method: "POST", body: JSON.stringify({ query }) });

describe("normalize", () => {
  it("drops filler and ignores word order", () => {
    expect(normalize("I want to watch a funny 1980s comedy").key).toBe("1980s comedy funny");
    expect(normalize("Comedy — funny, 1980s!").key).toBe("1980s comedy funny");
    expect(normalize("not too long").tokens).toEqual(["long", "not", "too"]); // negations survive
    expect(normalize("a show I haven't seen").tokens).toEqual(["haven't", "seen", "show"]);
  });
});

describe("Clef 2.0 / Jev answers → filter", () => {
  it("keeps confident answers (with or without type tag) and drops unsure ones", () => {
    // Clef 2.0 answers omit the `type` discriminator and return `choice`/`noul` directly.
    const answers: Answers = {
      kind: { choice: "browse", confidence: 0.98, probabilities: { title: 0.02, browse: 0.98 } },
      genre: { choice: "comedy", confidence: 0.91 },
      decade: { choice: "d1980", confidence: 0.83 },
      length: { choice: "under_90", confidence: 0.4 }, // unsure: ignored
      watched: { choice: "unwatched", confidence: 0.7 },
      added: { choice: "any", confidence: 0.9 },
      acclaimed: { noul: 0.12 },
      favourites: { noul: 0.88 },
    };
    expect(toIntent(answers)).toEqual({
      v: 1,
      kind: "browse",
      media: "any",
      genre: "comedy",
      decade: 1980,
      watched: "unwatched",
      added: "any",
      favourites: true,
    });
    for (const q of Object.values(questions())) if (q.type === "choice") expect(Object.keys(q.criteria).length).toBeLessThanOrEqual(255);
  });

  it("extracts exact runtimes deterministically", () => {
    expect(extractExactMinutes("a movie under 75 minutes")).toBe(75);
    expect(extractExactMinutes("something under an hour and a half")).toBe(90);
    expect(extractExactMinutes("under 2 hours")).toBe(120);
    expect(extractExactMinutes("funny 80s comedy")).toBeUndefined();
    const intent = toIntent({ kind: { choice: "browse", confidence: 0.95 }, length: { choice: "under_90", confidence: 0.8 } }, "under 75 minutes");
    expect(intent.maxMinutes).toBe(75);
  });
});

describe("worker", () => {
  it("calls Clef 2.0 on Workers AI once, then answers from KV cache for any word order", async () => {
    const run = vi.fn(async () => ({
      answers: {
        kind: { choice: "browse", confidence: 0.96 },
        genre: { choice: "comedy", confidence: 0.92 },
        decade: { choice: "d1980", confidence: 0.91 },
      },
    }));
    const env: Env = { INTENTS: memoryKV(), SEARCH_ENABLED: "true", AI: { run } as DecisionBinding };
    const first = (await (await worker.fetch(post("a funny 1980s comedy"), env)).json()) as {
      source: string;
      genre: string;
      decade: number;
    };
    expect(first).toMatchObject({ source: "clef-2", genre: "comedy", decade: 1980 });
    expect(run).toHaveBeenCalledWith(CLEF_MODEL, expect.objectContaining({ model: "clef-2", state: "a funny 1980s comedy" }));

    const second = (await (await worker.fetch(post("comedy, funny, 1980s"), env)).json()) as { source: string };
    expect(second.source).toBe("cache");
    expect(run).toHaveBeenCalledTimes(1);
  });

  it("falls back to Jev when Workers AI binding is absent and TYPESAFE_API_KEY is set", async () => {
    const env: Env = { INTENTS: memoryKV(), SEARCH_ENABLED: "true", TYPESAFE_API_KEY: "test" };
    const jev = vi.fn(async () =>
      new Response(
        JSON.stringify({
          answers: {
            kind: { type: "choice", choice: "browse", confidence: 0.95 },
            genre: { type: "choice", choice: "comedy", confidence: 0.9 },
            decade: { type: "choice", choice: "d1980", confidence: 0.9 },
          },
        }),
      ),
    );
    vi.stubGlobal("fetch", jev);
    const res = (await (await worker.fetch(post("a funny 1980s comedy"), env)).json()) as { source: string; genre: string; decade: number };
    expect(res).toMatchObject({ source: "jev", genre: "comedy", decade: 1980 });
    expect(jev).toHaveBeenCalledTimes(1);
    vi.unstubAllGlobals();
  });

  it("health check and flag: 204 with AI binding or key, 503 when off; 502 on model error", async () => {
    const head = new Request("https://search.local/v1/interpret", { method: "HEAD" });
    const ai: DecisionBinding = { run: vi.fn(async () => ({ answers: {} })) };
    expect((await worker.fetch(head, { INTENTS: memoryKV(), SEARCH_ENABLED: "true", AI: ai })).status).toBe(204);
    expect((await worker.fetch(head, { INTENTS: memoryKV(), SEARCH_ENABLED: "true", TYPESAFE_API_KEY: "k" })).status).toBe(204);
    expect((await worker.fetch(head, { INTENTS: memoryKV(), SEARCH_ENABLED: "true" })).status).toBe(503);
    expect((await worker.fetch(head, { INTENTS: memoryKV(), SEARCH_ENABLED: "false", AI: ai })).status).toBe(503);

    const failingAI: DecisionBinding = { run: vi.fn(async () => { throw new Error("boom"); }) };
    expect((await worker.fetch(post("scary"), { INTENTS: memoryKV(), SEARCH_ENABLED: "true", AI: failingAI })).status).toBe(502);
  });
});
