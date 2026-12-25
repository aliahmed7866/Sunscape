#!/data/data/com.termux/files/usr/bin/bash
set -u
export GIT_TERMINAL_PROMPT=0

APP_NAME="Sunscape"
APP_DIR="${SUNSCAPE_APP_DIR:-$HOME/sunscape}"
BRANCH="${SUNSCAPE_BRANCH:-main}"
SERVICE="${SUNSCAPE_SERVICE:-sunscape}"
PORT="${SUNSCAPE_PORT:-8081}"
INTERVAL="${SUNSCAPE_DEPLOY_INTERVAL:-60}"
STATE_DIR="${SUNSCAPE_DEPLOY_STATE_DIR:-$HOME/.local/state/sunscape}"
LOG_PREFIX="[Sunscape deploy]"

mkdir -p "$STATE_DIR"

log() { printf '%s %s\n' "$LOG_PREFIX" "$*"; }

health_ok() {
  curl -fsS --max-time 8 "http://127.0.0.1:$PORT/health" 2>/dev/null |
    python -c 'import json,sys; sys.exit(json.load(sys.stdin).get("service") != "sunscape")' 2>/dev/null
}

deploy_once() {
  cd "$APP_DIR" || { log "App directory missing: $APP_DIR"; return 1; }

  if [ -n "$(git -c core.fileMode=false status --porcelain 2>/dev/null)" ]; then
    log "Working tree is dirty; skipping automatic deploy."
    git -c core.fileMode=false status --short
    return 1
  fi

  remote_sha="$(git ls-remote origin "refs/heads/$BRANCH" 2>/dev/null | awk 'NR==1{print $1}')"
  [ -n "$remote_sha" ] || { log "Could not read origin/$BRANCH"; return 1; }

  local_sha="$(git rev-parse HEAD 2>/dev/null || true)"
  if [ "$remote_sha" = "$local_sha" ] && [ "$(cat "$STATE_DIR/pending-sha" 2>/dev/null)" != "$remote_sha" ]; then
    return 0
  fi

  log "New origin/$BRANCH commit detected: ${remote_sha:0:12}"
  git fetch --quiet origin "$BRANCH" || { log "Fetch failed"; return 1; }
  [ "$(git branch --show-current)" = "$BRANCH" ] || { log "Checkout is on a different branch."; return 1; }
  printf '%s\n' "$remote_sha" > "$STATE_DIR/pending-sha" || return 1
  git -c core.fileMode=false merge --ff-only --quiet "origin/$BRANCH" || { log "Fast-forward failed; no restart performed"; return 1; }

  if [ -x "$APP_DIR/.venv/bin/pip" ] && [ -f requirements.txt ]; then
    "$APP_DIR/.venv/bin/pip" install -q -r requirements.txt || { log "Dependency install failed"; return 1; }
  fi

  bash termux/install-boot.sh || return 1
  local service_dir="${SVDIR:-$PREFIX/var/service}/$SERVICE"
  if [ -e "$service_dir/down" ]; then
    printf '%s\n' "$remote_sha" > "$STATE_DIR/last_successful_sha"
    rm -f "$STATE_DIR/pending-sha"
    log "Updated files. Sunscape remains off."
    return 0
  fi
  # Signal the current process only. A simultaneous Stop always wins.
  if ! sv term "$service_dir" >/dev/null 2>&1; then
    log "Service restart failed: $SERVICE"
    return 1
  fi

  if [ -f "${SUNSCAPE_CONFIG_DIR:-$HOME/.config/sunscape}/service.json" ]; then
    PORT="$(python -c 'import json,sys; print(int(json.load(open(sys.argv[1]))["port"]))' "${SUNSCAPE_CONFIG_DIR:-$HOME/.config/sunscape}/service.json")" || return 1
  fi
  for _ in 1 2 3 4 5 6; do
    sleep 2
    if health_ok; then
      printf '%s\n' "$remote_sha" > "$STATE_DIR/last_successful_sha"
      rm -f "$STATE_DIR/pending-sha"
      log "Deployed ${remote_sha:0:12}; health check passed."
      return 0
    fi
  done

  log "Deploy completed but health check failed on port $PORT"
  return 1
}

# Serialise changes with Admin Hub and the other Termux app updaters.
# Only a one-shot command from the Hub runs under its parent's lock.
coordinated_deploy() {
  if [ "${1:-}" = "--once" ] && [ "${AYCF_HUB_UPDATE_TARGET:-}" = "sunscape" ]; then
    deploy_once
    return $?
  fi
  local gate="$HOME/.local/state/termux-apps"
  mkdir -p "$gate" || return 1
  {
    flock -n 7 || { echo "Another app is changing. Update deferred." >&2; return 75; }
    # Keep the gate in this shell, never in an installed service or idle sleep.
    deploy_once 7>&-
  } 7>>"$gate/change.lock"
}

if [ "${1:-}" = "--once" ]; then
  coordinated_deploy --once
  exit $?
fi

log "Watching origin/$BRANCH every ${INTERVAL}s"
coordinated_deploy || true
sleep "$INTERVAL"
exec bash "$APP_DIR/termux/auto-deploy.sh"
