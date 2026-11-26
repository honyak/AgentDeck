#!/bin/zsh
# One-time setup for a fresh clone: turn on the repo's git hooks.
cd "$(dirname "$0")/.."
git config core.hooksPath .githooks
echo "Git hooks on: every push runs scripts/check.sh first."
