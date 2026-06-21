#!/usr/bin/env sh
set -eu

# ./run.sh <plugin> <mode>
#   ./run.sh flow-testing sonnet
#   ./run.sh flow-testing opus
# Renders the per-plugin config (secrets stay as ${VAR}), then brings up an
# isolated compose project for that plugin. <mode> only changes the model.

PLUGIN="${1:-${PLUGIN:-flow-testing}}"
MODE="${2:-${MODE:-sonnet}}"
IMAGE="nanobot-slack-launcher:0.2.1"

# Friendly aliases -> OpenRouter slugs (verified valid on openrouter.ai, 2026-06).
# A value containing "/" is passed through as a raw OpenRouter slug.
case "$MODE" in
  sonnet)    SLUG="anthropic/claude-sonnet-4.6" ;;
  opus)      SLUG="anthropic/claude-opus-4.8" ;;
  opus-fast) SLUG="anthropic/claude-opus-4.8-fast" ;;
  haiku)     SLUG="anthropic/claude-haiku-4.5" ;;
  fable)     SLUG="anthropic/claude-fable-5" ;;
  */*)       SLUG="$MODE" ;;
  *) echo "unknown MODE: $MODE (use sonnet|opus|opus-fast|haiku|fable or a raw provider/model slug)" >&2; exit 1 ;;
esac

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

command -v jq >/dev/null 2>&1 || { echo "jq is required (brew install jq / apt-get install jq)" >&2; exit 1; }
command -v docker >/dev/null 2>&1 || { echo "docker is required" >&2; exit 1; }

P="personas/$PLUGIN"
[ -d "$P" ] || { echo "no persona dir: $P (copy personas/flow-testing for the layout)" >&2; exit 1; }

[ -f .env ] || { echo "missing .env — run: cp .env.example .env  then fill OPENROUTER_API_KEY + MCP_PROXY_*" >&2; exit 1; }
if [ ! -f "$P/secrets.env" ]; then
  echo "missing $P/secrets.env" >&2
  echo "  cp $P/secrets.env.example $P/secrets.env   then fill this plugin's Slack app tokens" >&2
  exit 1
fi

RUN=".runtime/$PLUGIN"
mkdir -p "$RUN/nbhome/workspace"

# Deep-merge base template with the persona overlay (objects merged, arrays
# replaced), then inject the model slug. Secrets remain ${VAR} placeholders.
OVERLAY="$P/config.overlay.json"
[ -f "$OVERLAY" ] || OVERLAY=/dev/null
jq -s --arg slug "$SLUG" \
  '(.[0] * (.[1] // {})) | .modelPresets.primary.model = $slug' \
  config/config.template.json "$OVERLAY" > "$RUN/nbhome/config.json"

# Persona files land at the workspace root; skills under workspace/skills/.
for f in SOUL.md AGENTS.md USER.md; do
  [ -f "$P/$f" ] && cp "$P/$f" "$RUN/nbhome/workspace/$f"
done
if [ -d "$P/skills" ]; then
  rm -rf "$RUN/nbhome/workspace/skills"
  cp -R "$P/skills" "$RUN/nbhome/workspace/skills"
fi

echo "plugin=$PLUGIN  mode=$MODE  model=$SLUG  -> $RUN/nbhome/config.json"

# WebUI is opt-in per plugin via channels.websocket.enabled in the overlay. When on,
# layer the override compose file that publishes the WebUI port.
COMPOSE="docker compose -f docker-compose.yml"
WEBUI_ON=""
if [ "$(jq -r '.channels.websocket.enabled // false' "$RUN/nbhome/config.json")" = "true" ]; then
  COMPOSE="$COMPOSE -f docker-compose.webui.yml"
  WEBUI_ON=1
  if ! grep -hqs '^WEBUI_TOKEN=.' .env "$P/secrets.env"; then
    echo "warning: channels.websocket is enabled but WEBUI_TOKEN is not set in .env or $P/secrets.env;" >&2
    echo "         the gateway will fail fast at startup until you set it." >&2
  fi
fi

# Build the image once if it isn't present yet.
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "image $IMAGE not found — building from upstream nanobot (one-time, multi-minute)..."
  PLUGIN="$PLUGIN" $COMPOSE build
fi

export PLUGIN MODE

# RENDER_ONLY=1 stops here (config rendered + image ensured), for `make up-detached`.
[ -n "${RENDER_ONLY:-}" ] && { echo "rendered only (RENDER_ONLY set); not starting"; exit 0; }

[ -n "$WEBUI_ON" ] && echo "WebUI: http://localhost:${NB_WEBUI_PORT:-8765}/   (live chat connects with ?token=<WEBUI_TOKEN>)"
exec $COMPOSE -p "nb-$PLUGIN" up
