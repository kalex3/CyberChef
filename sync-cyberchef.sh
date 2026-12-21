#!/usr/bin/env bash
# Sync the CyberChef fork (kalex3/cyberchef) with upstream (gchq/CyberChef).
# Usage: ~/Projects/cyberchef/sync-cyberchef.sh
#
# fetch -> rebase -> verify -> push. Rebasing instead of merging keeps the
# history linear with no merge commits; this also linearizes any history left
# over from the old merge-based sync. It is a no-op when the branch is already
# up to date and linear.
set -uo pipefail

REPO=$(cd "$(dirname "$0")" && pwd)
export GPG_TTY="$(tty 2>/dev/null || true)"

cd "$REPO" || exit 1

BRANCH=$(git branch --show-current)
[ "$BRANCH" = "master" ] || { echo "ERROR: not on master (on '$BRANCH')"; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "ERROR: uncommitted changes; commit or stash first"; exit 1; }

echo "== Fetching upstream (gchq/CyberChef) and fork =="
git fetch upstream master || exit 1
git fetch origin master || exit 1

BEHIND=$(git rev-list --count HEAD..upstream/master)
if [ "$BEHIND" -eq 0 ]; then
  echo "No new upstream commits."
else
  echo "== Rebasing local commits onto $BEHIND upstream commit(s) — approve the pinentry dialog if prompted =="
fi
if ! git rebase upstream/master; then
  echo
  echo "Rebase conflict: resolve the files, then run:"
  echo "  git add <files> && git rebase --continue"
  echo "Repeat until the rebase finishes, then rerun this script."
  echo "(git rebase --abort undoes the whole rebase.)"
  exit 1
fi

echo "== Verifying =="
# Make sure we are back on master after the rebase.
BRANCH=$(git branch --show-current)
[ "$BRANCH" = "master" ] || { echo "ERROR: not on master"; exit 1; }
if [ -d node_modules ]; then
  if command -v npm >/dev/null 2>&1; then
    npm install --no-audit --no-fund || { echo "ERROR: npm install failed"; exit 1; }
    npm test || { echo "ERROR: tests failed"; exit 1; }
  elif command -v bun >/dev/null 2>&1; then
    # The test scripts call node/npx; shim them to bun so "bun run test" works
    # on machines without Node.js installed. /run/user/<uid> is session-scoped,
    # so recreating the shims each run is cheap and keeps the repo clean.
    SHIM=/run/user/$(id -u)/bun-shim
    mkdir -p "$SHIM"
    printf '#!/bin/sh\nexec %s "$@"\n' "$(command -v bun)" > "$SHIM/node"
    printf '#!/bin/sh\nexec %s x "$@"\n' "$(command -v bun)" > "$SHIM/npx"
    chmod +x "$SHIM/node" "$SHIM/npx"
    PATH="$SHIM:$PATH" bun install --no-save || { echo "ERROR: bun install failed"; exit 1; }
    # Under bun (no Node.js on this machine), three tests fail purely because
    # bun's runtime differs from node's; their expected values were recorded
    # under node. Treat exactly those as known noise and fail on anything else.
    KNOWN_BUN_FAILURES=(
      "JPath Expression: Empty JSON"
      "To MessagePack: no content"
      "Generate QR Code : PNG"
    )
    TEST_OUT=$(PATH="$SHIM:$PATH" bun run test 2>&1) || {
      FAILN=$(awk '/^FAILING/ { n = $2 } END { print n + 0 }' <<<"$TEST_OUT")
      if [ "$FAILN" -ne "${#KNOWN_BUN_FAILURES[@]}" ]; then
        echo "$TEST_OUT"
        echo "ERROR: $FAILN test failure(s), expected exactly ${#KNOWN_BUN_FAILURES[@]} known bun artifacts — not pushing."
        exit 1
      fi
      for name in "${KNOWN_BUN_FAILURES[@]}"; do
        grep -qF "$name" <<<"$TEST_OUT" || {
          echo "$TEST_OUT"
          echo "ERROR: failure set does not match the known bun artifacts ('$name' missing) — not pushing."
          exit 1
        }
      done
      echo "WARNING: only known bun-vs-node test failures — continuing."
    }
  else
    echo "Neither npm nor bun found — skipping tests."
  fi
else
  echo "node_modules missing — skipping tests (install dependencies first)."
fi

echo "== Pushing to fork =="
# Rebasing rewrites local history, so this needs a force push; --force-with-lease
# refuses to overwrite the fork if master moved since the last fetch.
git push --force-with-lease origin master || exit 1

echo
echo "Done. Fork is synced with upstream and the history is linear."