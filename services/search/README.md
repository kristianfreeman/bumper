# Bumper search

A Cloudflare Worker that turns what someone types or says ("a funny 80s comedy",
"something short I haven't seen") into a filter the app applies to the library,
and ranks subtitle candidates for a playing file.

1. **Normalize**: lowercase, drop punctuation and filler words, dedupe, sort.
   "I want a funny 80s comedy" and "comedy, 80s, funny" are the same key.
2. **Cache**: Workers KV, keyed `i2:<words>`. A hit answers in a few milliseconds.
3. **Classify** on a miss: one forward pass to **Clef 2.0** (`@cf/cloudflare/clef-2`)
   on Cloudflare Workers AI via the `[ai]` binding — no external network hop,
   no third-party API key, $0 output token cost. Answers under 55% confidence
   are left unset. Exact durations ("under 75 minutes") are extracted
   deterministically without a second model call. The result is cached in KV.

## Why Clef 2.0 (and not Clairic)

- **Clef 2.0 (`@cf/cloudflare/clef-2`)** is a System One *decision* model: it
  evaluates a state against a closed schema of typed `choice` and `noul`
  questions in a single ~100 ms forward pass and returns calibrated probability
  distributions. That maps directly onto both `/v1/interpret` (mood/genre,
  decade, media type, watch state, favourites, acclaimed, title-vs-browse) and
  `/v1/subtitles/rank` (probability distribution over up to 60 candidates).
- **Clairic (`@cf/cloudflare/clairic`)** is a System One *extraction* model for
  open-ended spans, dates and numbers (e.g. invoices/documents). It cannot rank
  subtitle candidates or map implicit moods ("make me laugh" → `comedy`) as
  cleanly, and Bumper's explicit durations are already parsed deterministically
  in 0 ms.

Jev (`api.typesafe.ai`) remains supported as a fallback if `[ai]` is unbound
and `TYPESAFE_API_KEY` is set (or `AI_MODE = "jev"`).

`POST /v1/interpret {"query": "…"}` →

```json
{"v":1,"kind":"browse","media":"any","genre":"comedy","decade":1980,
 "watched":"any","added":"any","key":"80s comedy funny","source":"clef-2","query":"…"}
```

`kind: "title"` means "this names something": the app searches locally and on Jellyfin.

`HEAD /v1/interpret` is the health check: 204 when on, 503 when `SEARCH_ENABLED` isn't
`"true"` (the feature flag). The app pre-warms it when Search opens, and whenever
the service is off, slow (over 1.5 s) or failing, it uses its own word parser.

## Develop

```bash
npm install
npm test
npm run typecheck
npx wrangler dev --env stub           # no Workers AI calls or login; the app's UI test uses this
```

## Deploy

```bash
npx wrangler login
npx wrangler deploy
```

Deployed at `https://bumper-search.signalnerve.workers.dev/v1/interpret` (set as
`BumperSearchEndpoint` in `project.yml`).
Changing the questions in `src/decision.ts`? Bump `CACHE_VERSION` in `src/index.ts`.
