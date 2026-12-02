# Verdict connector

Auto-generated and maintained by the `verdict-bridge` skill. This folder is the entire integration
between tau2-bench's airline agent and Verdict (an AI-agent evaluation platform). It is meant to be
readable on its own, with no memory of the conversation that created it.

## What Verdict is, and how this folder connects to it

Verdict evaluates an application purely over HTTP. It never imports or runs this project's code. It
calls these routes on whatever URL is pasted into its "Agent connection" screen:

- `POST {endpoint}/invoke`: one user turn. Body `{"input": "...", "session_id"?: "...", "model"?: "..."}`;
  expects back `{"reply": "...", "outcome": "...", "trajectory": [...]}`.
- `POST {endpoint}/reset`: sent before each test case to clear session state. Any 2xx is enough.
- `POST {endpoint}/retrieve`: optional, RAG apps only. This bridge answers 404, which Verdict reads
  as "not available", not an error.

`verdict_bridge.py` in this folder is the small server that answers those routes. Nothing else in
tau2-bench knows Verdict exists.

## What this connector is wired to

- **Mode:** in-process import. tau2 is plain Python code; nothing serves it over HTTP.
- **Wiring:** `tau2.agent.llm_agent.LLMAgent` with the airline environment from
  `tau2.domains.airline.environment.get_environment` (policy `data/tau2/domains/airline/policy.md`,
  database `data/tau2/domains/airline/db.json`, 14 tools). One `/invoke` = one user turn: the agent
  runs its tool calls against the session's database until it writes a text reply (at most 30 tool
  rounds). Every tool call is reported in `trajectory`, with the tool's JSON output as `result`
  (an errored call is `{"error": "..."}`). `outcome` is `escalated` when the agent called
  `transfer_to_human_agents`, otherwise `fulfilled`.
- **Multi-turn:** Verdict's optional `session_id` picks the conversation. Each id gets its own agent
  state and its own fresh copy of `db.json`, so turns remember earlier turns and one conversation's
  bookings or cancellations never leak into another. No `session_id` means one shared default
  session. `/reset` forgets every session.
- **Model:** any LiteLLM model string. Default `gemini/gemini-flash-latest`, which needs
  `GEMINI_API_KEY` in the repo-root dotenv file (tau2 loads it itself on import). Override with the
  `VERDICT_BRIDGE_MODEL` environment variable, or per call with Verdict's optional `model` field
  (arena runs). Temperature is 0.
- **Port:** 9102, because 9101 is used by the Parlant bridge in
  `~/ThirdActLabs/Testing/parlant-verdict-bridge`, so both can run at once.
- **Retrieval (`contexts` and `/retrieve`):** not wired. The airline agent does no document
  retrieval, so `contexts` is omitted and `/retrieve` answers 404.

## Running it

From the repo root, with tau2's own environment:

```
uv run python verdict_bridge/verdict_bridge.py
```

`--help` on that command prints what it is wired to. No auto-start: tau2 has no long-running app of
its own to hook into.

## Deploying to Cloud Run

Deployed the same way as the medic bot: Cloud Run service `tau2-airline-bridge`, project
`medic-bot-100490`, region `us-central1`, built from source by Cloud Build, public (no auth).

- `Dockerfile` (repo root) builds only tau2's code, the airline data and this folder;
  `.dockerignore` / `.gcloudignore` keep the other 1.4 GB of the repo out of the upload.
- The bridge listens on `$PORT` (Cloud Run sets 8080; locally it stays 9102).
- **Max instances is 1, on purpose.** Conversations live in the bridge's memory, so a second
  instance would not see turns the first one handled. It also scales to zero when idle, which ends
  any open conversation; Verdict starts each case with `/reset` anyway.
- `GEMINI_API_KEY` is a plain environment variable on the service, copied from medic-bot's
  `GOOGLE_API_KEY` (Secret Manager is not enabled in this project).
- Tracing is on in the cloud, to the hosted Verdict (`ca-verdict-backend...azurecontainerapps.io`):
  `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `_PROTOCOL` and `_HEADERS` are set on the service. Each
  `/invoke` flushes its spans before replying, because Cloud Run throttles CPU after a response and
  a background export might never run. A local Verdict at `localhost:8000` can't be reached from
  Cloud Run; use the local bridge for that. To change the token:
  `gcloud run services update tau2-airline-bridge --region us-central1 --update-env-vars "^@^OTEL_EXPORTER_OTLP_TRACES_HEADERS=Authorization=Bearer%20<token>"`

Redeploy after changing code, from the repo root:

```
gcloud run deploy tau2-airline-bridge --source . --region us-central1
```

(Existing settings and environment variables are kept.) The service URL is the endpoint to paste
into Verdict; no tunnel needed.

## Tracing (OpenTelemetry)

With tracing on, every turn is sent to Verdict as OpenTelemetry GenAI spans, which Verdict reads with
no span mapping:

- `invoke_agent airline`: one root span per `/invoke`.
- `chat <model>`: one per model call, with the model, what the model was handed, its reply (text or
  the tool calls it asked for) and token counts.
- `execute_tool <tool>`: one per tool call, with arguments and result.

Every span carries `session.id` and `gen_ai.conversation.id` (Verdict's `session_id`), so Verdict
groups a conversation's spans together.

To turn it on:

1. In Verdict's Agent connection screen, under Trace capture, click **Create token** and copy it.
2. Add these two lines to the repo-root dotenv file (the bridge runs on this Mac, not in Docker, so
   it uses `localhost`, not `host.docker.internal`):

   ```
   OTEL_EXPORTER_OTLP_TRACES_ENDPOINT=http://localhost:8000/v1/otlp/traces
   OTEL_EXPORTER_OTLP_TRACES_HEADERS=Authorization=Bearer%20<your ingest token>
   ```

3. Restart the bridge with the OTel packages:

   ```
   uv run --with opentelemetry-sdk --with opentelemetry-exporter-otlp-proto-http python verdict_bridge/verdict_bridge.py
   ```

The startup lines show `Tracing: on, to http://localhost:8000/v1/otlp/traces`. With no endpoint set,
tracing is off and the bridge behaves exactly as before. Spans go out in batches every few seconds.
A 401 in the bridge's output means the token is wrong or was revoked.

## What to give Verdict

- **Source document:** upload `data/tau2/domains/airline/policy.md`. It is the agent's whole rulebook.
- **Real data for test inputs:** users, reservations and flights live in `db.json` (for example user
  `chen_jackson_3290`, reservation `4WQ150`). Inputs that name ids not in the database only test the
  "not found" path.
- **Reference tasks:** `data/tau2/domains/airline/tasks.json` holds tau2's human-checked tasks,
  useful for comparing against the cases Verdict generates.

## Connecting Verdict to this bridge

- **Verdict runs directly on this machine:** `http://127.0.0.1:9102`
- **Verdict's backend runs inside Docker on this machine:** `http://host.docker.internal:9102`.
  This is the case for verdict-mvp's `docker compose` setup (container `verdict-mvp-backend-1`):
  `http://127.0.0.1:9102` there fails with "Connection refused".
- **Verdict is hosted elsewhere:** see Tunneling below.

After pasting the URL, press **Save**, then **Test connection**. It calls `/reset`, then probes
`/retrieve` and should report it as Not available. Changing the URL clears that saved result, so
press Test connection again after any change.

## Tunneling

Not needed while Verdict runs on this machine. If Verdict is ever hosted elsewhere, run
`cloudflared tunnel --url http://localhost:9102` (or `ngrok http 9102`) and paste the printed https
URL. A free tunnel URL changes on every tunnel restart.

## Maintaining this connector

If tau2 renames or moves `LLMAgent`, `get_environment` or the message classes, ask Claude (with the
`verdict-bridge` skill) to re-run the skill in this project. It updates the wiring and this README
and leaves the route handling alone.

## Troubleshooting

- **`/invoke` returns 500:** read the error the bridge prints to its own output. Usual causes: no
  `GEMINI_API_KEY` in the dotenv file, a model name LiteLLM doesn't know, or the agent hitting the
  30-round tool cap.
- **Replies forget earlier turns:** Verdict isn't sending the same `session_id` on each turn, so
  every turn lands in the shared default session and a `/reset` between turns wipes it.
- **Connection refused:** the bridge isn't running, or Verdict runs in Docker and was given the
  `127.0.0.1` URL instead of `host.docker.internal`.
- **Slow turns:** each turn is one or more LLM calls plus tool rounds. Sessions run in parallel;
  turns of the same session are serialized.
