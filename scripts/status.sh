#!/bin/zsh
# Where things stand: the working tree, the pull request, main, and what is installed.
#   scripts/status.sh
# A maintainer view: needs `gh` and an install in /Applications.
cd "$(dirname "$0")/.."
git fetch -q origin 2>/dev/null || echo "(offline: remote state may be stale)"
BRANCH=$(git branch --show-current)
HEAD_SHA=$(git rev-parse --short HEAD)
MAIN_SHA=$(git rev-parse --short origin/main)
row() { printf '%-11s %s\n' "$1" "$2"; }

row "Version" "$(cat VERSION)   latest tag: $(git describe --tags --abbrev=0 origin/main 2>/dev/null || echo none)"
DIRTY=$(git status --porcelain | wc -l | tr -d ' ')
row "Branch" "$BRANCH @ $HEAD_SHA   $(git rev-list --count origin/main..HEAD) ahead / $(git rev-list --count HEAD..origin/main) behind main   $([[ $DIRTY -gt 0 ]] && echo "$DIRTY uncommitted file(s)" || echo "clean")"
UNPUSHED=$(git rev-list --count "@{u}..HEAD" 2>/dev/null || echo "no upstream")
row "Pushed" "$([[ $UNPUSHED == 0 ]] && echo yes || echo "no ($UNPUSHED unpushed)")"
row "Main" "$MAIN_SHA  $(git log -1 --format='%s (%cr)' origin/main)"

if [[ -f .build/last-check ]]; then
  read -r RESULT CHECKED REST < .build/last-check
  if [[ ${CHECKED%+dirty} != $HEAD_SHA ]]; then NOTE="   ← stale: HEAD is now $HEAD_SHA"
  elif [[ $CHECKED == *+dirty || $DIRTY -gt 0 ]]; then NOTE="   ← tree had or has uncommitted changes; rerun after committing"
  else NOTE=""; fi
  row "Check" "$RESULT at $CHECKED, $REST$NOTE"
else
  row "Check" "never run (scripts/check.sh)"
fi

if command -v gh >/dev/null; then
  PRS=$(gh pr list --state open --json number,title,headRefName,reviewDecision,statusCheckRollup \
    --jq '.[] | "#\(.number) \(.title) [\(.headRefName)]  checks: \([.statusCheckRollup[]?.conclusion // "PENDING"] | if length == 0 then "none" else (unique | join(",")) end)"' 2>/dev/null)
  row "Open PRs" "${PRS:-none}"
fi

APP=/Applications/AgentDeck.app
if [[ -d $APP ]]; then
  COMMIT=$(defaults read "$APP/Contents/Info" AgentDeckCommit 2>/dev/null || echo "unstamped")
  VER=$(defaults read "$APP/Contents/Info" CFBundleShortVersionString 2>/dev/null)
  BUILT=$(defaults read "$APP/Contents/Info" AgentDeckBuiltAt 2>/dev/null || echo "?")
  BASE=${COMMIT%+dirty}
  if [[ $COMMIT == unstamped ]]; then WHERE="built before version stamping"
  elif [[ $COMMIT == *+dirty ]]; then WHERE="built from uncommitted changes on top of $BASE"
  elif [[ $BASE == $MAIN_SHA ]]; then WHERE="matches main"
  elif git merge-base --is-ancestor "$BASE" origin/main 2>/dev/null; then WHERE="$(git rev-list --count "$BASE..origin/main") commit(s) behind main"
  else WHERE="not on main (a branch build)"; fi
  row "Installed" "$VER ($COMMIT) built $BUILT   ← $WHERE"
  row "Running" "$(pgrep -f "$APP/Contents/MacOS/AgentDeck" >/dev/null && echo yes || echo no)"
else
  row "Installed" "not installed"
fi
