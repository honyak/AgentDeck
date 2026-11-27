#!/bin/zsh
# The one gate. Run before every push; the pre-push hook and CI run exactly this.
#   scripts/check.sh          build, test, render smoke test
# Records the result in .build/last-check so scripts/status.sh can report it.
set -uo pipefail
# A git built for Intel runs its hooks under Rosetta, and the test runner then refuses the
# arm64 test bundle. On Apple silicon, always run natively.
if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == 1 && "$(uname -m)" != arm64 ]]; then
  exec arch -arm64 "$0" "$@"
fi
cd "$(dirname "$0")/.."
SHA=$(git rev-parse --short HEAD 2>/dev/null || echo unknown)
DIRTY=$([[ -n "$(git status --porcelain 2>/dev/null)" ]] && echo "+dirty" || echo "")
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
FAILED=()

step() {
  local name=$1; shift
  printf '▸ %-28s' "$name"
  local start=$SECONDS
  if "$@" >"$OUT/log" 2>&1; then
    echo "ok  ($((SECONDS - start))s)"
  else
    echo "FAILED"
    tail -40 "$OUT/log"
    FAILED+=("$name")
  fi
}

whitespace() { git diff --check HEAD && git diff --check "$(git merge-base HEAD origin/main 2>/dev/null || echo HEAD)" HEAD; }
warnings() {
  # From scratch, in its own folder: an incremental build only reports warnings for the
  # files it recompiles, so it would pass a tree that still has them.
  rm -rf .build/warnings
  swift build --build-path .build/warnings --target AgentDeck >"$OUT/build" 2>&1 || { cat "$OUT/build"; return 1; }
  ! grep -E "warning:" "$OUT/build"
}
render() {
  # Draw the Deck and the chat from demo data without opening a window; a blank or
  # missing image means the drawing code crashed or produced nothing.
  .build/debug/AgentDeck --render-deck "$OUT/deck.png" --demo --size 900x600 &&
  .build/debug/AgentDeck --render-deck "$OUT/small.png" --demo --size 420x300 --storm 1 &&
  .build/debug/AgentDeck --render-chat "$OUT/chat.png" &&
  # Every other world too, one of them small and in bad weather.
  .build/debug/AgentDeck --render-deck "$OUT/space.png" --demo --world space --size 900x600 &&
  .build/debug/AgentDeck --render-deck "$OUT/zoo.png" --demo --world zoo --size 420x300 --storm 1 &&
  .build/debug/AgentDeck --render-deck "$OUT/kitchen.png" --demo --world kitchen --size 900x600 --storm 1 &&
  .build/debug/AgentDeck --render-deck "$OUT/camp.png" --demo --world camp --size 640x480 &&
  for f in deck small chat space zoo kitchen camp; do [[ $(stat -f%z "$OUT/$f.png") -gt 5000 ]] || return 1; done
}
version() { [[ "$(cat VERSION)" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] && grep -q "^## $(cat VERSION)" CHANGELOG.md; }

step "whitespace" whitespace
step "build" swift build
step "no warnings" warnings
step "tests" swift test
step "render smoke test" render
step "version has changelog entry" version

mkdir -p .build
if (( ${#FAILED} )); then
  echo "FAIL $SHA$DIRTY $(date '+%Y-%m-%d %H:%M') ${(j:, :)FAILED}" > .build/last-check
  echo "\n✗ check failed: ${(j:, :)FAILED}"
  exit 1
fi
echo "PASS $SHA$DIRTY $(date '+%Y-%m-%d %H:%M')" > .build/last-check
echo "\n✓ all checks passed at $SHA$DIRTY"
