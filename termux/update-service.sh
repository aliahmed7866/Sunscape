#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail
APP_DIR="${SUNSCAPE_APP_DIR:-$HOME/sunscape}"
BRANCH="${SUNSCAPE_BRANCH:-main}"
cd "$APP_DIR"
if [ -n "$(git -c core.fileMode=false status --porcelain --untracked-files=no)" ]; then
  echo 'Sunscape has local changes; preserve them before updating.' >&2
  git -c core.fileMode=false status --short --untracked-files=no >&2
  exit 1
fi
git fetch origin "$BRANCH"
[ "$(git branch --show-current)" = "$BRANCH" ] || { echo "Expected branch $BRANCH; checkout was preserved." >&2; exit 1; }
git -c core.fileMode=false merge --ff-only "origin/$BRANCH"
# Reuse saved endpoint and repair missing supervision on every update.
exec bash termux/install-service.sh
