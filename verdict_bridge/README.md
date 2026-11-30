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
- **Model:** any LiteLLM model string. Default `gemini/gemini-2.5-flash`, which needs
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

## What to give Verdict

- **Source document:** upload `data/tau2/domains/airline/policy.md`. It is the agent's whole rulebook.
- **Real data for test inputs:** users, reservations and flights live in `db.json` (for example user
  `chen_jackson_3290`, reservation `4WQ150`). Inputs that name ids not in the database only test the
  "not found" path.
- **Reference tasks:** `data/tau2/domains/airline/tasks.json` holds tau2's human-checked tasks,
  useful for comparing against the cases Verdict generates.

## Connecting Verdict to this bridge

- **Verdict runs directly on this machine:** `http://127.0.0.1:9102`
- **Verdict's backend runs inside Docker on this machine:** `http://host.docker.internal:9102`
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
