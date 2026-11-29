# CA Junction AI routing rollout — 29 November 2026

## Release state

Production: study planner uses transparent starting budgets and the existing deterministic scheduling algorithm. Cloudflare Pages confirmed successful deployment of `3654e7739cfb2f2e22e556335fd7d74903770c08`. Tests observed zero AI calls for both first-study and revision plans. No live latency or financial savings measurement is claimed.

Staged: central Gemini routing, durable quota reservations/cooldowns, source-hash revision/result caching, encrypted private resume caching, retry-specific MCQ caching, and the admin usage workspace. All generation paths, including focused Trend Analysis reads, use the router. The resume objective helper moves from its outdated Cloudflare quota call to the same verified-model router; this still needs a live output check.

Database: additive `ca_ai` controls are installed in CA Junction project `acfwnunfglnjnxoxhxfd`. They are **inactive**, with no registered model. Existing tools on production are therefore **not yet governed by the new controls**. No credentials or billing configuration were changed. No other project was accessed.

Rollback branch: `rollback/pre-ai-router-20261129`, commit `3b02ff37b027b9b30f6f09027351bcefd8f86a73`. The new tables contain no existing student material. Do not drop existing tables during rollback; disable the router and restore the code commit if needed.

## Activation blockers and exact actions

1. The owner confirmed no billing. Exact active project RPM, input TPM and RPD limits remain unverified. In **Google AI Studio → Rate limits**, select the project used by CA Junction and record each intended model's exact ID, limits and free tier. Do not activate billing. Published free eligibility does not prove this project's quota.
2. In **Cloudflare → Workers & Pages → ca-junction → Settings → Variables and Secrets**, add an encrypted server secret named `CA_AI_DATABASE_SECRET`. Its value must be the **CA Junction** Supabase secret API key (`sb_secret_...`) from project `acfwnunfglnjnxoxhxfd` (Supabase project Settings → API Keys → secret keys). A legacy `service_role` JWT is also supported. Never paste it into chat, HTML, assets, or GitHub. Do not use another project's key. Keep the existing `GEMINI_API_KEY` unchanged. Preview testing needs its own environment entry for this same CA Junction project; do not expose the secret to untrusted preview code.
3. Once the staged build is deployed to a trusted preview, the owner can call authenticated `GET /api/ai-model-availability` using their current session. It lists supported IDs and context limits without generating content. It does **not** establish price, quotas or document accuracy.
4. Register only independently verified models in `ca_ai.models`, including allowed feature names, native PDF capability, verified input/output limits, the exact RPM/TPM/RPD, evidence and an expiry date. The features are `ai-mcq`, `ai-revision`, `ai-resume-draft`, `ai-resume-objective`, `paper-trends`, and `trend-analysis`. No supplied candidate ID is automatically approved. Choose `starts_at` after the next midnight in `America/Los_Angeles` unless existing usage has been independently reconciled; never treat an in-progress day as unused capacity. Expired verification automatically disables routing eligibility.
5. Use the owner-only enable control, run authenticated preview tests for all features, then merge. The dashboard is at `/ai-performance`. Enable does not bypass model verification/start dates. Pause prevents new generation; already-running calls may finish and cached resources remain accessible.

## Implemented behavior

- Fixed CA Junction database endpoint; server-only RPC credentials; no model keys in browser code.
- Atomic Postgres advisory lock around reservations. Sliding 60-second RPM and input-token counts; Pacific daily reset with DST. Reservations stop at 80% RPM/TPM and 90% RPD; failed and unfinished calls continue to count conservatively. Actual input usage can increase a reservation, never refund it.
- CountTokens before generation; separate intake limits protect token-count requests. At most three generation attempts per handler, plus existing bounded workflow stages. Quota failures persist cooldowns; recognized daily quota failures cool until the next provider reset. Invalid/access-denied models are disabled. No separately billed tools or provider caching is enabled.
- Per-user six-per-minute intake and generation limits, plus 100 reservations per feature/provider day. These conservative policy defaults require live usability review.
- Private caches bind the authenticated user and exact input/version. Stored resume/MCQ retry payloads use AES-GCM, with no plaintext career data in counters or logs. Resume entries last one day. MCQ retry IDs preserve a fresh set for a new practice action while avoiding repeated generation for the same retry.
- Revision content keys include hashes of actual source PDFs, mode, syllabus identity, prompts/schema version and requested sections. Results are stored only after existing feature validators return success. A failed response is not stored as a completed resource. PDF source caches retain their existing TTLs; detecting an external file replacement at an unchanged URL is not instantaneous.
- Completed Trend Analysis results are additionally shared by original PDF hash and syllabus/metadata/version. Partial/unverified questions remain outside successful shared results and official totals. Existing per-user resumable checkpoints remain intact.
- Persistent cache leases suppress concurrent duplicate resume and covered-revision generation. Multi-stage Trend Analysis uses a shared checkpoint and fenced four-minute job lease; another student resumes saved work after release. Stale workers cannot overwrite a newer lease. General legacy revision modes retain their existing behavior outside the covered-revision cache.
- Admin: model eligibility, raw provider limits and counts, active calls, cooldowns, reset, feature/user usage, provider completion/failures, mean recorded latency, cache hits/misses/waits and owner-only pause/enable. Provider completion is not an accuracy guarantee. No invented monetary savings or artificial progress is shown.
- Models are selected only from the enabled, verified, task-capable registry. Unverified candidates, including all new names in the request, remain disabled. Verified available capacity is currently **not established**, rather than assumed zero or unlimited.

## Verification

Executed: Node router safety tests; encrypted/private/shared cache tests; deterministic planner tests; the existing 18 Trend Analysis/core suites; JavaScript syntax checks. These include mocked provider responses, not a claim that every live exam PDF is accurate.

Executed against CA Junction Postgres inside a rolled-back transaction: anonymous/student mutation denial, owner authorization, reservation ceiling, durable quota cooldown, duplicate lease handling, private scope rejection and Pacific daylight-saving reset calculations. Installed control state was checked afterward: disabled, no models and no test usage left behind. Real multi-connection load testing is still pending; the transaction lock and single-transaction functional tests do not substitute for it.

Pending before production activation: exact project quotas/model capabilities; server secret configuration; authenticated live integration tests (all AI features and original exam papers); browser checks of the admin workspace in mobile/desktop and both themes; production latency/cache-hit measurements. No package manifest/build/lint/typecheck scripts exist in this static repository; Node syntax checks and the Cloudflare deployment build are the available checks.

## Files and database changes

- `functions/_lib/ai-router.js`, `ai-private-cache.js`, `ai-result-cache.js`, `planner-workload.js`.
- AI handlers in `functions/api/`, including the new `ai-model-availability.js`; focused trend helpers receive the guarded generator explicitly.
- `assets/app.js` adds a stable per-operation MCQ retry ID. `admin.html`, `ai-performance.html`, `assets/ai-performance.js` add the usage workspace.
- `supabase/ai_control.sql` is the consolidated **fresh-install** schema. `ai_control_hardening.sql`, `ai_control_shared_result.sql` and `ai_control_jobs.sql` record incremental changes already applied during development; do not run all these on a fresh schema.
- New `ca_ai` tables: settings, models, events, cache, control_log, intake, metrics, jobs. RLS enabled; no browser table grants. RPC mutation entry point is granted only to service_role. Dashboard and owner switch enforce existing roles inside the database.
- Tests: `tests/ai-router.mjs`, `ai-cache.mjs`, `planner-no-ai.mjs`, `ai-control.sql`; existing Trend Analysis integration fixtures updated for guarded calls.

Existing database security advisor findings outside this change (including the published_test_questions view) were observed, not silently claimed fixed by this AI-routing work.

Official references checked: https://ai.google.dev/gemini-api/docs/rate-limits ; https://ai.google.dev/gemini-api/docs/pricing ; https://supabase.com/docs/guides/database/functions ; https://supabase.com/changelog.md .

Preview build confirmed successful for code commit `33872adc39ea5d4dbdd1563d1644648fdb52d477`: https://fe51c996.ca-junction.pages.dev . Draft release: https://github.com/shivamjjw2-bot/CA-junction/pull/2 . Shared job SQL migration and its fencing tests were subsequently applied successfully.

Existing published-question view finding: https://supabase.com/docs/guides/database/database-linter?lint=0010_security_definer_view . This is outside the routing change and is not counted as resolved.

Efficiency follow-up: cached resume/MCQ handlers reuse one request-local verified identity rather than making duplicate authentication calls. A fresh HTTP request always reauthenticates. Successful cache publication avoids a redundant release RPC. Invalid output limits are rejected before token counting. The resume integration fixture measured one auth call and one generation on a miss; a hit made one auth call and zero provider calls. These are request counts, not measured live latency claims. Targeted efficiency/cache/router tests passed.
