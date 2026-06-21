# nanobot-slack-launcher — design & go/no-go

**Status:** validated against HKUDS/nanobot **v0.2.1** (tag `v0.2.1`, commit
`f309982bb0a2dca76dd038473ee6f1be803bd503`).
**Verdict:** **GO** for the local single-host launcher. Zero adopt-blockers — every
requirement is met with config + compose + env + persona files. **No nanobot source
is modified.**

> The build prompt cited commit `6da56f3`; the actual `v0.2.1` tag is `f309982`. Same
> release tag, so the pin holds — this doc cites `f309982`. nanobot is pre-1.0 and
> ships roughly every ~11 days, so re-run the "Verify-first" table below before any
> version bump.

---

## 1. Goal & scope

Run **one vanilla nanobot per tenant ("plugin")** on a single host, driven by
`./run.sh <plugin> <mode>`. Each instance:

- connects to **its own** Slack app over Socket Mode (outbound WS — no ingress),
- validates config and passes a health check on `:18790`,
- answers `@`-mentions via **OpenRouter**,
- runs read-only tools through a **remote MCP proxy**,
- is fully isolated from every other plugin (own config, workspace, volume, compose
  project, Slack app).

**In scope:** the local launcher (this repo).
**Out of scope (documented, not built):** Kubernetes/Helm prod path (§7), the
`slack_rich` plugin, HA/multi-replica, OpenTelemetry/structured audit.

---

## 2. Hard constraints & how they are met

| Constraint | How it's satisfied | Evidence |
|---|---|---|
| **No fork** — never edit `nanobot/` | Image is **built from the pinned upstream tag**; all behavior comes from `config.json` + compose + env + persona files | `docker-compose.yml` `build.context`; this repo touches no upstream file |
| **Instance per plugin** | One compose project `nb-<plugin>`, one container, one Slack app, one `.runtime/<plugin>` volume | `run.sh`, `docker-compose.yml` |
| **Secrets only via env** | `config.json` holds only `${VAR}`; nanobot resolves them in memory at startup and never writes them back on the `gateway` path | loader.py:92-153; nanobot.py:59 — verified, §6 |
| **Safety rail** | Per-plugin `secrets.env`; README forbids pointing at any production bot; example plugin is `flow-testing` | README, `personas/*/secrets.env.example` |
| **Single replica** | `container_name: nb-<plugin>` + project `nb-<plugin>` make a second container for the same plugin a name collision; one Slack app = one container | `docker-compose.yml` |

---

## 3. Architecture

```
host
└─ docker compose project  nb-<plugin>
   └─ container nb-<plugin>   (image nanobot-slack-launcher:0.2.1, USER 1000, read-only rootfs)
        nanobot gateway --config /data/nbhome/config.json --workspace /data/nbhome/workspace
          • Slack Socket Mode  ───────────── outbound WSS ──▶ Slack
          • OpenRouter provider ──────────── HTTPS ─────────▶ openrouter.ai
          • MCP proxy (streamableHttp + Bearer) ─ HTTPS ────▶ your remote proxy
          • health server  GET :18790/health → {"status":"ok"}
        volume:  ./.runtime/<plugin>/nbhome  →  /data/nbhome   (writable, persistent)
                   ├─ config.json            (data dir = this parent: media/, pairing.json)
                   └─ workspace/             (SOUL.md, skills/, sessions/, cron/jobs.json, memory/)
```

**Config layering.** `${VAR}` substitution only touches string *values* — it cannot
inject a JSON array. So the split is:

- **Structural** per-plugin values (policies, `enabledTools`, model) come from
  `personas/<plugin>/config.overlay.json`, deep-merged over
  `config/config.template.json` by `jq` (`(.[0] * (.[1] // {}))`; objects merge, arrays
  replace), then the model slug is injected.
- **Secrets** come from env as `${VAR}` (shared `.env` + per-plugin `secrets.env`).

**Why per-plugin secrets.** One tenant = one Slack app = one bot/app token pair. A
single shared token pair would either share one app across "isolated" instances or
force two containers onto the same app — the forbidden Socket-Mode split-brain. The
rendered `config.json` is therefore identical and secret-free across plugins; only the
*env source* differs (`env_file: [.env, personas/<plugin>/secrets.env]`).

---

## 4. Capability mapping (verified)

| Capability | nanobot mechanism (v0.2.1) | Evidence |
|---|---|---|
| Model backend | `providers.openrouter.apiKey`; first-class gateway provider; base URL default `https://openrouter.ai/api/v1` (registry, not a config default); model IDs pass through verbatim | schema.py:196, providers/registry.py:139-148, openai_compat_provider.py:622-634 |
| Deterministic routing | preset `provider: "openrouter"` forces the gateway — without it, an `anthropic/…` slug would auto-route to the keyless `anthropic` provider | schema.py:94-103, 368-434 |
| Model presets | `modelPresets.<name>.{provider, model, contextWindowTokens}`; name `default` is reserved; `agents.defaults.modelPreset` must name an existing preset | schema.py:323-343 |
| System prompt / persona | **file-based only** — `SOUL.md` (+ `AGENTS.md`, `USER.md`) at the workspace root, loaded into the system prompt; **no inline config key** | agent/context.py:54, 66-109; agent/memory.py:58 |
| Skills | `workspace/skills/<name>/SKILL.md` (YAML frontmatter), progressively discovered; workspace skills shadow builtins | agent/skills.py |
| Persona stability | `agents.defaults.dream.enabled: false` stops the background Dream job from editing `SOUL.md`/`MEMORY.md` | schema.py:46-64; commands.py:1206 |
| Slack transport | `slack_sdk` Socket Mode (outbound WSS); `mode` must be `"socket"` (other values refuse to start) | channels/slack.py:10-12,93-103 |
| Slack access control | `dm.{enabled,policy,allowFrom}` + `groupPolicy`/`groupAllowFrom`; top-level `allowFrom` is **inert** for Slack; defaults permissive; `"*"` not honored | channels/slack.py:25-50, 638-665 |
| WebUI (opt-in) | `channels.websocket` serves the bundled SPA + live WS on 8765 (`enabled:false`, `host:127.0.0.1`, `websocketRequiresToken:true` by default); coexists with Slack. **Static page loads unauthenticated; the agent-driving WS requires the token** — verified empirically | channels/websocket.py:119-160; manager.py:24-118; bundled dist at `nanobot/web/dist` |
| MCP remote tools | `tools.mcpServers.<n>.{type,url,headers,enabledTools}`; `type ∈ {stdio,sse,streamableHttp}`; static `${VAR}` headers; no OAuth | schema.py:264-275; agent/tools/mcp.py:491-498 |
| Per-instance tool scoping | `enabledTools` **allow-list only** (no deny-list); `["*"]`=all, `[]`=none; names are raw or `mcp_<server>_<tool>` (never `proxy/tool`); MCP is process-global → isolate via separate `--config` | schema.py:275; agent/tools/mcp.py |
| No nanobot-side tool gate | nanobot adds **no** confirmation/audit for MCP tools; the proxy's gate is external and preserved; `enabledTools` only narrows | agent/tools/mcp.py (call path ungated) |
| Shell hardening | `tools.exec.enable: false` removes the shell tool; with exec off, bubblewrap is never used (no extra caps needed) | agent/tools/shell.py:54-56,141-142 |
| Health | `gateway` runs an inline raw-asyncio server; exact `GET /health` → `200 {"status":"ok"}`; everything else 404 | cli/commands.py:1156-1197 |
| Bind host | `gateway.host` default `127.0.0.1`; **must** be `0.0.0.0` for published/probe reach; `gateway` has no `--host` flag, so it comes from config | schema.py:259; commands.py (gateway flags) |
| Data dir | `get_data_dir()` = config-file **parent**; sessions/cron live under the **workspace** — both must be writable | config/paths.py; §6 |
| Secret resolution | `${VAR}` (braces required), resolved in memory at startup; missing var → `ValueError` (fail-fast); never written back on the `gateway` path | loader.py:92-153; nanobot.py:59 |

---

## 5. Corrections to the naive scaffolding (gotchas found by reading source)

1. **No published image.** Upstream `docker-compose.yml` uses `build:`, and
   `docs/deployment.md` disclaims registry images → the launcher **builds from the
   pinned tag** and tags `nanobot-slack-launcher:0.2.1` for reuse.
2. **SIGTERM is ignored.** The gateway runs as PID 1 with no SIGTERM handler; only
   SIGINT triggers the graceful flush/close path. `docker stop` would block then
   SIGKILL (no flush). Fixed with `stop_signal: SIGINT`.
3. **`read_only` rootfs vs. the entrypoint.** `entrypoint.sh` exits 1 if
   `$HOME/.nanobot` exists-but-unwritable; with a read-only rootfs `/home/nanobot/.nanobot`
   is unwritable. Fixed by `HOME=/data/nbhome` (writable mount; no `.nanobot` subdir
   there, so the check is skipped) — **verified to boot**, §6.
4. **Slack `allowFrom` is a no-op.** `SlackChannel.is_allowed()` always returns True
   and never reads top-level `allowFrom`. Real gating is `dm.*` / `group*`. The
   template uses the real keys.
5. **Healthcheck uses `curl`, not `wget`.** `curl` is in the image; `wget` is not.
6. **Dream drift.** Dream is on by default and edits `SOUL.md`/`MEMORY.md` at runtime.
   Disabled so the seeded persona is deterministic.
7. **Preset `provider`.** Set explicitly to `openrouter` to avoid `anthropic/…`
   prefix auto-routing to the keyless anthropic provider.
8. **Both config-parent and workspace must be writable** — sessions/cron live under
   the workspace, media/pairing under the config parent. A single `/data/nbhome`
   mount covers both.

---

## 6. Verification performed

Built the image from the pinned clone and exercised the launcher with **dummy**
throwaway secrets (no real Slack/OpenRouter/proxy creds). Live Slack/MCP round-trips
are user-verified (require real tokens); everything below was run here:

| Check | Method | Result |
|---|---|---|
| Image builds | `docker build` from pinned `v0.2.1` clone | ✅ `nanobot-slack-launcher:0.2.1`, ~425 MB |
| Render correctness | `run.sh` → inspect `config.json` | ✅ model slug, overlay (`botName`), `exec=false`, `dream=false` |
| Secrets stay on-disk as `${VAR}` | fixed-string grep of rendered `config.json` | ✅ all 5 placeholders present; no `xoxb-`/`xapp-`/`sk-or-` values |
| Mode changes only the model | diff sonnet vs opus renders (model deleted) | ✅ identical apart from the slug |
| Plugin isolation | render second plugin `readonly-ops` | ✅ separate `.runtime/`, allowlist policy, narrowed `enabledTools`, distinct `botName` |
| Real config validates + resolves | in-container `resolve_config_env_vars(load_config(...))` with dummy env | ✅ `CONFIG_OK` (Pydantic + camelCase + `${VAR}` all pass) |
| Fail-fast on missing secret | same, with `OPENROUTER_API_KEY` unset | ✅ `rc=1`, `ValueError: Environment variable 'OPENROUTER_API_KEY' … is not set` |
| Boots under `read_only` + `HOME` | `docker run --read-only`, gateway, `GET /health` | ✅ `200 {"status":"ok"}`; stable; `Dream: disabled`; git store init OK; **no exec tool registered** |

> The `/health` boot test runs with `channels.slack.enabled:false` so the (bogus-token)
> Slack connection can't crash the process — the gateway gathers
> `agent.run()`, `channels.start_all()`, and the health server together, and a
> channel-connect exception propagates through `asyncio.gather`. That isolates the
> config/health/rootfs verification from the live Slack path (commands.py:1253-1264).

**Residual (user-verified) DoD items:** a real `@`-mention reply via OpenRouter; a
read-only MCP tool succeeding through the proxy; a write tool tripping the proxy's
confirmation gate. These need real credentials and a live proxy.

---

## 7. Production path — Kubernetes/Helm (NOT built here)

The same image and config model lift to Kubernetes as **one Deployment per plugin**:

- `replicas: 1`, `strategy: Recreate` (single Socket-Mode connection; no rolling two
  pods on one Slack app).
- `config.json` from a ConfigMap (or rendered by the same overlay step in CI); secrets
  from a Secret (ESO/Vault) injected as env so `${VAR}` resolves in-pod.
- `gateway.host: "0.0.0.0"`; `readinessProbe`/`livenessProbe` → `httpGet /health :18790`.
- PVC for `/data/nbhome` (sessions/cron/media persistence; `ReadWriteOnce` is fine —
  single replica).
- `terminationGracePeriodSeconds ≥ 30`; container `STOPSIGNAL`/preStop must deliver
  **SIGINT** for a graceful flush (same reason as `stop_signal` locally).
- NetworkPolicy egress to Slack, OpenRouter, and the MCP proxy only; `exec.enable:false`
  means no `SYS_ADMIN`/bubblewrap caps are needed.

> **Important:** `docs/deployment.md` gives **only** Docker / Compose / systemd /
> launchd — **zero** Kubernetes guidance. The topology above is **our** design, not an
> upstream reference. The single-replica / Socket-Mode-split-brain constraint is
> likewise self-derived (Socket Mode splits events across connections + per-pod
> session/cron disk + cron double-fire with no leader election); upstream docs are
> silent on it.

---

## 8. Risk register

| Risk | Severity | Mitigation |
|---|---|---|
| nanobot pre-1.0 churn renames a config key on a minor bump | Med | Pin `NANOBOT_REF`; re-run §4 table before bumping; config load fails fast on bad keys |
| Same Slack app run twice → split-brain | High | One container per plugin by construction; single replica; documented |
| MCP proxy token is long-lived (no OAuth/refresh in nanobot) | Med | Keep the token rotatable/short-TTL on the proxy side; it's `${VAR}`, never on disk |
| Built-in `web_fetch`/`web_search`/file tools remain enabled | Low–Med | They're workspace/web-scoped, not shell; restrict via egress NetworkPolicy in prod; `restrictToWorkspace`/bwrap available if needed |
| `read_only` rootfs misses an unanticipated write path | Low | Verified boot + git/session writes land on `/data/nbhome`; `HOME` redirected; relax `read_only` if a future version writes elsewhere |
| Persona drift if Dream is re-enabled | Low | `dream.enabled:false`; treat `SOUL.md` as a seed if turned back on |

---

## 9. Out of scope

- Kubernetes/Helm/ESO/NetworkPolicy prod deployment (§7 is the design, not an impl).
- `slack_rich` out-of-tree plugin (modals/slash/ephemeral/streaming/strict dedup) —
  the vanilla channel covers text/mrkdwn/buttons/threads/files/reactions.
- HA / multiple replicas per plugin (architecturally unsupported — single replica).
- OpenTelemetry / structured audit. Langfuse tracing **is** wired for the OpenRouter
  path (`openai_compat_provider.py:403`) but activates only when `LANGFUSE_SECRET_KEY`
  is set **and** the `langfuse` pip package is in the image — the stock build omits it.
  To enable: extend the image with `uv pip install langfuse` (an out-of-tree addition,
  not a fork) and set the `LANGFUSE_*` env vars. Interim observability = proxy audit +
  container logs.
