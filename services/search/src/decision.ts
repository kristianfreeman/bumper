import { DECADES, GENRES, type Genre, type Intent } from "./intent";

/// System One decision backend: prefers Cloudflare Workers AI's Clef 2.0
/// (`@cf/cloudflare/clef-2`) natively on the edge (single forward pass, no
/// external network hop, $0 output tokens). Falls back to TypeSafe AI's Jev
/// when no Workers AI binding is configured and `TYPESAFE_API_KEY` is set.
export const CLEF_MODEL = "@cf/cloudflare/clef-2";
export const JEV_ENDPOINT = "https://api.typesafe.ai/v1/systemone";
export const CONFIDENT = 0.55;

export interface DecisionBinding {
  run(model: string, input: Record<string, unknown>): Promise<unknown>;
}

export interface DecisionEnv {
  AI?: DecisionBinding;
  AI_MODE?: string;
  JEV_MODE?: string;
  TYPESAFE_API_KEY?: string;
}

export type Criteria = Record<string, string>;
export type Question =
  | { type: "choice"; instructions: string; criteria: Criteria }
  | { type: "noul"; instructions: string };

export type ChoiceAnswer = {
  type?: "choice";
  choice: string;
  confidence?: number;
  probabilities?: Record<string, number>;
};
export type NoulAnswer = { type?: "noul"; noul: number };
export type Answer = ChoiceAnswer | NoulAnswer;
export type Answers = Record<string, Answer | undefined>;

export function isStub(env: DecisionEnv): boolean {
  return env.AI_MODE === "stub" || env.JEV_MODE === "stub";
}

export function isReady(env: DecisionEnv): boolean {
  return isStub(env) || !!env.AI || !!env.TYPESAFE_API_KEY;
}

export function questions(): Record<string, Question> {
  const decades: Criteria = { none: "No particular era or decade" };
  for (const d of DECADES) decades[`d${d}`] = `The ${d}s (${d}–${d + 9})`;
  return {
    kind: {
      type: "choice",
      instructions:
        "Is the viewer naming a specific film, show, franchise or person to find, or describing what kind of thing they want to watch?",
      criteria: {
        title: "Names a specific film, show, franchise, album or person",
        browse: "Describes a mood, genre, era, length, watch state or kind of thing to browse",
      },
    },
    media: {
      type: "choice",
      instructions: "Does the request ask for films or for TV shows?",
      criteria: { any: "Doesn't say, or either", movie: "A film / movie", series: "A TV show, series or episodes" },
    },
    genre: {
      type: "choice",
      instructions: "Which genre or mood does the request ask for?",
      criteria: { none: "No genre or mood mentioned", ...GENRES },
    },
    decade: { type: "choice", instructions: "Which era does the request ask for?", criteria: decades },
    length: {
      type: "choice",
      instructions: "How long should it be?",
      criteria: {
        any: "Length not mentioned",
        under_60: "Short: under an hour, quick, an episode",
        under_90: "Not too long: under about 90 minutes",
        under_120: "Under two hours",
      },
    },
    watched: {
      type: "choice",
      instructions: "Has the viewer seen it before?",
      criteria: {
        any: "Not mentioned",
        unwatched: "Something new to them, not seen yet",
        watched: "Something seen before, a rewatch",
      },
    },
    added: {
      type: "choice",
      instructions: "Does the request ask for things recently added to the library?",
      criteria: {
        any: "Not mentioned",
        week: "New this week, just added",
        month: "Added recently, this month",
        year: "Added this year",
      },
    },
    acclaimed: { type: "noul", instructions: "Does the request ask for highly rated, acclaimed or the best?" },
    favourites: { type: "noul", instructions: "Does the request ask for the viewer's favourites, favorites or starred items?" },
  };
}

function isChoice(a: Answer | undefined): a is ChoiceAnswer {
  return !!a && typeof (a as ChoiceAnswer).choice === "string";
}

function noulScore(a: Answer | undefined): number | undefined {
  return a && typeof (a as NoulAnswer).noul === "number" ? (a as NoulAnswer).noul : undefined;
}

function chosen(a: Answer | undefined, unset: string): string | undefined {
  if (!isChoice(a)) return undefined;
  const p = a.probabilities?.[a.choice] ?? a.confidence ?? 0;
  return p >= CONFIDENT && a.choice !== unset ? a.choice : undefined;
}

/// Deterministic exact-runtime extraction ("under 75 minutes", "under an hour
/// and a half") so specific durations stay exact without a second AI call.
export function extractExactMinutes(query: string): number | undefined {
  const m = query
    .toLowerCase()
    .match(/\bunder\s+(?:an?\s+)?([0-9]+|an?|one|two|three)\s+(hours?|hrs?|minutes?|mins?)\b(?:\s+and\s+a\s+half)?/);
  if (!m) return undefined;
  const raw = m[1];
  const unit = m[2];
  if (!raw || !unit) return undefined;
  const words: Record<string, number> = { a: 1, an: 1, one: 1, two: 2, three: 3 };
  const n = words[raw] ?? Number(raw);
  if (!Number.isFinite(n) || n <= 0) return undefined;
  let minutes = unit.startsWith("h") ? n * 60 : n;
  if (m[0].includes("and a half")) minutes += 30;
  return minutes;
}

/// Decision model answers → the app's filter.
export function toIntent(answers: Answers, query?: string): Intent {
  const intent: Intent = {
    v: 1,
    kind: chosen(answers.kind, "") === "title" ? "title" : "browse",
    media: (chosen(answers.media, "any") as Intent["media"] | undefined) ?? "any",
    watched: (chosen(answers.watched, "any") as Intent["watched"] | undefined) ?? "any",
    added: (chosen(answers.added, "any") as Intent["added"] | undefined) ?? "any",
  };
  const genre = chosen(answers.genre, "none");
  if (genre && genre in GENRES) intent.genre = genre as Genre;
  const decade = chosen(answers.decade, "none");
  if (decade) intent.decade = Number(decade.slice(1));
  const exactMinutes = query ? extractExactMinutes(query) : undefined;
  if (exactMinutes) {
    intent.maxMinutes = exactMinutes;
  } else {
    const length = chosen(answers.length, "any");
    if (length) intent.maxMinutes = Number(length.split("_")[1]);
  }
  const acclaimed = noulScore(answers.acclaimed);
  if (acclaimed != null && acclaimed >= CONFIDENT) intent.minRating = 7.5;
  const favourites = noulScore(answers.favourites);
  if (favourites != null && favourites >= CONFIDENT) intent.favourites = true;
  return intent;
}

export async function decide(
  state: string,
  q: Record<string, Question>,
  env: DecisionEnv,
  fetcher: typeof fetch = fetch,
): Promise<{ answers: Answers; source: "clef-2" | "jev" }> {
  if (env.AI && env.AI_MODE !== "jev") {
    const raw = (await env.AI.run(CLEF_MODEL, {
      model: "clef-2",
      state,
      questions: q,
    })) as { answers?: Answers; response?: { answers?: Answers } } | null;
    const answers = raw?.answers ?? raw?.response?.answers ?? {};
    return { answers, source: "clef-2" };
  }
  if (env.TYPESAFE_API_KEY) {
    const response = await fetcher(JEV_ENDPOINT, {
      method: "POST",
      headers: { Authorization: `Bearer ${env.TYPESAFE_API_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ model: "jev-latest", state, questions: q }),
    });
    if (!response.ok) throw new Error(`Jev ${response.status}`);
    const body = (await response.json()) as { answers?: Answers };
    return { answers: body.answers ?? {}, source: "jev" };
  }
  throw new Error("No decision backend configured");
}

/// Local development / UI tests: plausible answers without calling Workers AI or Jev.
export function stubAnswers(tokens: string[]): Answers {
  const has = (...w: string[]) => w.some((x) => tokens.includes(x));
  const c = (choice: string): ChoiceAnswer => ({ type: "choice", choice, confidence: 0.9 });
  const genre = has("funny", "comedy", "comedies", "laugh")
    ? "comedy"
    : has("scary", "horror")
      ? "horror"
      : has("space", "scifi", "sci")
        ? "science_fiction"
        : "none";
  const decade = tokens.find((t) => /^(19|20)?[0-9]0s$/.test(t));
  const year = decade
    ? decade.length === 3
      ? (Number(decade[0]) >= 3 ? 1900 : 2000) + Number(decade[0]) * 10
      : Number(decade.slice(0, 4))
    : undefined;
  const fav = has("favourite", "favorite", "favourites", "favorites", "starred");
  return {
    kind: c(genre === "none" && !year && !fav && !has("new", "unwatched", "short") ? "title" : "browse"),
    media: c(has("show", "shows", "series", "episode", "episodes") ? "series" : has("film", "films", "movie", "movies") ? "movie" : "any"),
    genre: c(genre),
    decade: c(year ? `d${year}` : "none"),
    length: c(has("short", "quick") ? "under_90" : "any"),
    watched: c(has("unwatched", "new", "haven't", "havent") ? "unwatched" : "any"),
    added: c(has("week") ? "week" : "any"),
    acclaimed: { type: "noul", noul: has("best", "acclaimed", "good") ? 0.9 : 0.1 },
    favourites: { type: "noul", noul: fav ? 0.9 : 0.05 },
  };
}
