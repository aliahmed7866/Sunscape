#!/data/data/com.termux/files/usr/bin/bash
set -euo pipefail
APP_DIR="${SUNSCAPE_APP_DIR:-$HOME/sunscape}"
BRANCH="${SUNSCAPE_BRANCH:-main}"
cd "$APP_DIR"
# The detached Hub worker already serialises a delegated update.
if [ "${AYCF_HUB_UPDATE_TARGET:-}" != sunscape ]; then
  mkdir -p "$HOME/.local/state/termux-apps"
  exec 7>>"$HOME/.local/state/termux-apps/change.lock"
  flock -n 7 || { echo "Another app is changing. Try again when it finishes." >&2; exit 75; }
fi
if [ -n "$(git -c core.fileMode=false status --porcelain --untracked-files=no)" ]; then
  echo 'Sunscape has local changes; preserve them before updating.' >&2
  git -c core.fileMode=false status --short --untracked-files=no >&2
  exit 1
fi
git fetch origin "$BRANCH"
[ "$(git branch --show-current)" = "$BRANCH" ] || { echo "Expected branch $BRANCH; checkout was preserved." >&2; exit 1; }
git -c core.fileMode=false merge --ff-only "origin/$BRANCH"
# Reuse saved endpoint and repair missing supervision on every update.
bash termux/install-service.sh 7>&-
