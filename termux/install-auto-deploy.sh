#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail

APP_DIR="${SUNSCAPE_APP_DIR:-$HOME/sunscape}"
SERVICE_DIR="$PREFIX/var/service/sunscape-deploy"

cd "$APP_DIR"

if ! command -v sv >/dev/null 2>&1; then
  pkg install -y termux-services
fi

mkdir -p "$SERVICE_DIR"
{
  printf '#!%s/bin/bash\nexec 2>&1\n' "$PREFIX"
  printf 'cd %q\nexec bash %q\n' "$APP_DIR" "$APP_DIR/termux/auto-deploy.sh"
} > "$SERVICE_DIR/run.new"
chmod 700 "$SERVICE_DIR/run.new"
mv "$SERVICE_DIR/run.new" "$SERVICE_DIR/run"

# Updating an existing launcher must not enable a paused watcher.
[ "${1:-}" != --refresh ] || exit 0

sv-enable sunscape-deploy >/dev/null 2>&1 || true
sv up sunscape-deploy >/dev/null 2>&1 || true

echo "[Sunscape] Auto-deploy watcher installed."
sv status sunscape-deploy || true
