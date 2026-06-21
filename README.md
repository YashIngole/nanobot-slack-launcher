# nanobot-slack-launcher

Stand up **one vanilla [HKUDS/nanobot](https://github.com/HKUDS/nanobot) instance
per "plugin" (tenant)** — its own Slack app, its own persona, its own workspace —
with a single command:

```sh
./run.sh <plugin> <mode>
#   ./run.sh flow-testing sonnet
#   ./run.sh flow-testing opus      # same bot, different model
#   ./run.sh readonly-ops sonnet    # a second, fully isolated instance
```

- **`<plugin>`** — a directory under `personas/<plugin>/` holding that bot's system
  prompt (`SOUL.md`), optional `skills/`, a per-plugin config overlay, and its own
  Slack app tokens.
- **`<mode>`** — a model selector (`sonnet` | `opus` | `opus-fast` | `haiku` | `fable`,
  or a raw OpenRouter slug). Switching mode changes **only** the model.

Each instance connects to Slack over **Socket Mode** (an outbound WebSocket — no
inbound port, no ingress, no public URL), answers `@`-mentions via **OpenRouter**,
and runs read-only tools through a **remote MCP proxy**. Secrets never touch disk:
`config.json` holds only `${VAR}` placeholders that nanobot resolves in memory at
startup.

This is the **local / single-host launcher**. The Kubernetes/Helm production path
is described separately in [`docs/DESIGN.md`](docs/DESIGN.md) and is **not** built here.

> Pinned to nanobot **v0.2.1** (commit `f309982`). nanobot is pre-1.0 and moves
> fast — before adopting, bump `NANOBOT_REF` and re-check `docs/DESIGN.md`'s
> "verify-first" table.

---

## Prerequisites

- Docker (Engine 24+ / Docker Desktop) with `docker compose`
- `jq`
- An [OpenRouter](https://openrouter.ai) API key
- A remote MCP proxy you control (URL + bearer token)
- A throwaway Slack app in **your own** dev workspace (see below)

The first `./run.sh` **builds the nanobot image from source** (there is no published
upstream image). That build clones the pinned tag and compiles the WhatsApp bridge,
so it needs network and takes a few minutes. It runs **once** — every plugin reuses
the same `nanobot-slack-launcher:0.2.1` image.

---

## ⚠️ Safety rail — read this first

Real deployments often have a **production helpdesk bot** (call it `prod-helpdesk`)
running on a live Slack workspace.

- **Only ever test with a throwaway Slack app** (the example plugin is called
  `flow-testing`). Use **your own** dev Slack workspace.
- **Never** put a production bot's tokens in any `secrets.env`, and never point a
  launcher at a production Slack app.
- **One Slack app per plugin, one replica per plugin.** Two containers on the same
  Slack app tokens split Socket Mode events across connections and corrupt the
  per-container session/cron state (split-brain). The launcher enforces a single
  container per plugin by construction; don't work around it.

---

## Quickstart

### 1. Create the throwaway Slack app

**Fastest:** <https://api.slack.com/apps> → **Create New App** → **From an app
manifest** → pick your dev workspace → paste [`slack/app-manifest.example.yml`](slack/app-manifest.example.yml)
→ **Create** → **Install to Workspace**. The manifest sets Socket Mode, the bot
scopes, the event subscriptions, and the DM (Messages) tab for you.

Then grab the two tokens:

- `SLACK_BOT_TOKEN` — **OAuth & Permissions** → *Bot User OAuth Token* (`xoxb-…`).
- `SLACK_APP_TOKEN` — **Basic Information** → *App-Level Tokens* → **Generate Token
  & Scopes** → add `connections:write` → create (`xapp-…`). App-level tokens can't
  live in a manifest, so you create this one by hand. Socket Mode needs it.

(Manual route, if you'd rather not use the manifest: create *From scratch*, enable
Socket Mode + the App-Level Token, add the same bot scopes under OAuth & Permissions,
and subscribe to `app_mention` / `message.im` / `message.channels` under Event
Subscriptions. The manifest just does all of that in one paste.)

### 2. Fill the shared secrets

```sh
cp .env.example .env
# edit .env: OPENROUTER_API_KEY, MCP_PROXY_URL, MCP_PROXY_TOKEN
```

### 3. Fill this plugin's Slack tokens (per-plugin!)

```sh
cp personas/flow-testing/secrets.env.example personas/flow-testing/secrets.env
# edit it: SLACK_BOT_TOKEN=xoxb-…   SLACK_APP_TOKEN=xapp-…
#          WEBUI_TOKEN=<long random>   (flow-testing enables the WebUI; see below)
```

### 4. Launch

```sh
./run.sh flow-testing sonnet
```

You should see the config validate, the Slack channel connect over Socket Mode, and
`✓ Health endpoint: http://0.0.0.0:18790/health`. Check it from the host:

```sh
curl -s http://127.0.0.1:18790/health      # => {"status": "ok"}
```

If instead the container restarts in a loop, the Slack connection failed at
startup — see [Troubleshooting](#troubleshooting).

In Slack, `@flow-testing hello` should get a coherent reply (generated via
OpenRouter). The persona answers `ping` with `pong` as a quick round-trip check.

### 5. Switch the model (only the model changes)

```sh
./run.sh flow-testing opus
```

Re-renders `config.json` with the opus slug and restarts the same instance — no
other files change.

---

## Adding a plugin

```sh
mkdir -p personas/my-bot
cp personas/flow-testing/SOUL.md            personas/my-bot/SOUL.md      # then edit
cp personas/flow-testing/config.overlay.json personas/my-bot/config.overlay.json
cp personas/flow-testing/secrets.env.example personas/my-bot/secrets.env  # new Slack app tokens
./run.sh my-bot sonnet
```

That's a **fully isolated** second instance: its own compose project
(`-p nb-my-bot`), its own `.runtime/my-bot/` workspace volume, its own Slack app.
It cannot interfere with `flow-testing`.

- **`SOUL.md`** — the system prompt / persona. Dropped at the workspace root and
  loaded into the agent's system prompt. Optional `AGENTS.md` (workspace conventions)
  and `USER.md` (durable user facts) work the same way.
- **`skills/<name>/SKILL.md`** — optional progressively-discovered skills (YAML
  frontmatter `name` + `description`). See `personas/flow-testing/skills/`.
- **`config.overlay.json`** — per-plugin structural config, deep-merged over
  `config/config.template.json` (objects merged, arrays replaced).

### Two example personas

| Plugin | Purpose |
|---|---|
| `flow-testing` | the throwaway test bot; permissive, all proxy tools (`enabledTools: ["*"]`) |
| `readonly-ops` | the **locked-down** pattern: `allowlist` DM/channel policy + a narrowed read-only `enabledTools` list |

---

## Access control (important — not what it looks like)

nanobot's Slack channel **ignores** the top-level `channels.slack.allowFrom` field.
The real gates are:

- **DMs:** `channels.slack.dm.policy` (`"open"` default, or `"allowlist"`) +
  `channels.slack.dm.allowFrom: [<user IDs>]`. `dm.enabled: false` disables DMs.
- **Channels:** `channels.slack.groupPolicy` (`"mention"` default, or `"allowlist"`) +
  `channels.slack.groupAllowFrom: [<channel IDs>]` (matches the **channel** id, not
  the sender).

Defaults are **permissive** (anyone can DM; bot answers any `@`-mention).
`"*"` is **not** a wildcard in Slack's lists — enumerate real IDs. See `readonly-ops`
for a deny-by-default example. (These are user/channel IDs, not secrets, so they live
in the committed overlay, not in `secrets.env`.)

---

## What's hardened

- `tools.exec.enable: false` — no shell tool; all real tools come via the MCP proxy.
- `agents.defaults.dream.enabled: false` — the persona (`SOUL.md`) is a fixed seed
  and won't be mutated by nanobot's background memory-consolidation job.
- `read_only` root filesystem + a single writable mount for state.
- `enabledTools` is an **allow-list only** (no deny-list). The proxy's own
  write-confirmation/audit gate is preserved automatically; `enabledTools` only
  narrows further. `["*"]` registers all proxy tools (read tools work, write tools
  still hit the proxy's confirmation gate).

---

## WebUI (optional, per plugin)

nanobot ships a browser WebUI (chat console with live streaming, threads, settings)
— it's already built into the image. It's served by the `websocket` channel on
**8765** and runs *alongside* Slack in the same container, so it doubles as an
operator console for the same agent/workspace.

It's **opt-in per plugin.** A plugin enables it by adding a `channels.websocket` block
to its overlay (the `flow-testing` example already does):

```jsonc
"channels": {
  "websocket": {
    "enabled": true,
    "host": "0.0.0.0",
    "port": 8765,
    "token": "${WEBUI_TOKEN}",
    "websocketRequiresToken": true
  }
}
```

When `run.sh` sees `websocket.enabled: true` it layers `docker-compose.webui.yml`
(which publishes the port) and requires `WEBUI_TOKEN` in the plugin's `secrets.env`.
Open it at `http://localhost:8765/`.

**Auth, precisely:** the static UI page loads without a token, but the live agent
connection (the WebSocket) requires `WEBUI_TOKEN` (`websocketRequiresToken: true`).
The token is the real gate on *driving* the bot — so still keep `8765` on localhost
or a trusted network, don't expose it to the open internet.

`readonly-ops` leaves the WebUI off — a Slack-only plugin doesn't publish `8765` at all.

## Ports & health

- `18790` — gateway health, exact path **`GET /health`** → `200 {"status":"ok"}`.
  Published by default (host port overridable with `NB_HEALTH_PORT`).
- `8765` — WebUI/WebSocket, published only when the plugin enables `channels.websocket`
  (host port overridable with `NB_WEBUI_PORT`).

**Running several plugins at once** → the host ports collide unless you vary them:

```sh
NB_HEALTH_PORT=18791 NB_WEBUI_PORT=8766 ./run.sh readonly-ops sonnet
```

(The in-container healthcheck always uses 18790 internally, so it's unaffected; the
host port is only for reaching it from your machine.)

---

## Operating it

```sh
make up        PLUGIN=flow-testing MODE=sonnet    # = ./run.sh
make logs      PLUGIN=flow-testing
make down      PLUGIN=flow-testing                # graceful (SIGINT)
make health
make clean     PLUGIN=flow-testing                # deletes that plugin's session/cron state
```

`docker stop` is configured to send **SIGINT** (`stop_signal: SIGINT`) because the
gateway only flushes sessions/closes MCP on SIGINT; a plain SIGTERM is ignored by the
PID-1 process and would block until the grace period, then SIGKILL (no flush).

### Linux host note

The container runs as UID 1000 and writes to the bind mount `.runtime/<plugin>/nbhome`.
On Docker Desktop (macOS/Windows) this is seamless. On a **Linux** host, make sure the
host directory is writable by UID 1000 (e.g. `sudo chown -R 1000:1000 .runtime/<plugin>`)
or the container can't persist sessions.

---

## Troubleshooting

**The container crash-loops on startup / `/health` never turns green.**
The Slack Socket Mode connection failed during startup, and that failure brings the
whole gateway down — the health server runs alongside the channel, so it goes down too,
and `restart: unless-stopped` keeps retrying. Check the logs:

```sh
make logs PLUGIN=<plugin>      # or: docker compose -p nb-<plugin> logs -f
```

Common causes:
- **Bad/missing tokens.** `SLACK_APP_TOKEN` must be an `xapp-…` App-Level Token with
  scope `connections:write`; `SLACK_BOT_TOKEN` must be the installed `xoxb-…` bot token.
- **Outbound WebSocket blocked.** Socket Mode is an outbound WSS connection; slack-sdk
  does **not** apply `HTTP(S)_PROXY` to it. If you see "WebSocket handshake timed out",
  your egress is blocking Slack WebSockets.
- **A missing `${VAR}`.** Any unset env var referenced in `config.json` fails fast at
  startup with `ValueError: Environment variable '…' is not set`. Fill `.env` and the
  plugin's `secrets.env`.

**`config validates` but the bot ignores me in a channel.** It only responds to
`@`-mentions by default (`groupPolicy: "mention"`), and `readonly-ops`-style allowlists
match real user/channel IDs (no `"*"` wildcard). See [Access control](#access-control-important--not-what-it-looks-like).

---

## How it works (one screen)

```
./run.sh flow-testing sonnet
  │  jq deep-merge:  config/config.template.json  ✕  personas/flow-testing/config.overlay.json
  │  inject model slug → .runtime/flow-testing/nbhome/config.json   (secrets still ${VAR})
  │  copy SOUL.md + skills/ → .runtime/flow-testing/nbhome/workspace/
  └─ docker compose -p nb-flow-testing up
        nanobot gateway --config /data/nbhome/config.json --workspace /data/nbhome/workspace
          ├─ resolve ${VAR} from env (.env + personas/flow-testing/secrets.env) in memory
          ├─ Slack Socket Mode  (outbound WS)            ── @mention ─▶ OpenRouter
          ├─ MCP proxy (streamableHttp, Bearer token)    ── read-only tools
          └─ GET :18790/health → {"status":"ok"}
```

---

## Out of scope (see `docs/DESIGN.md`)

- Kubernetes / Helm / ESO / NetworkPolicy production deployment.
- The `slack_rich` out-of-tree plugin (modals / slash / ephemeral / streaming / strict
  dedup). The vanilla channel covers text, mrkdwn, buttons, threads, files, reactions.
- HA / multiple replicas per plugin (architecturally unsupported — single replica only).
- OpenTelemetry / structured audit. Langfuse tracing is wired in nanobot for the
  OpenRouter path but the stock image doesn't include the `langfuse` package — see
  `docs/DESIGN.md` for how to enable it.
