# Contributing

AgentDeck is a Swift package with no Xcode project. Build and test with `swift build && swift test`, or `./build.sh --open` to run the app.

## Before you push

Run `scripts/setup.sh` once per clone to turn on the pre-push hook. The hook runs `scripts/check.sh`, the one gate a change must pass: a clean whitespace diff, a build, a from-scratch build with no warnings, the tests, a render smoke test, and a `CHANGELOG.md` entry for the version in `VERSION`. `scripts/status.sh` shows the branch against main, the last check result and open pull requests. CI runs the build and tests on every pull request.

## Checking a drawing change

The debug binary draws views from demo data to a PNG without opening a window:

```sh
.build/debug/AgentDeck --render-overview out.png [--dark]
.build/debug/AgentDeck --render-deck out.png --demo [--size 900x600] [--palette night] [--storm 0.7]
.build/debug/AgentDeck --render-chat out.png [--plain] [--bridge] [--composer [--activity] [--draft 1500]]
.build/debug/AgentDeck --render-launch out.png [--draft 1500] [--dark]
.build/debug/AgentDeck --render-environment out.png --demo [--dark]
.build/debug/AgentDeck --usage-report --store /tmp/h.json --render out.png
```

Check a Deck change in a light theme and in `night`, and look at the image before calling it done. Scrolling, focus, popovers and anything that types into iTerm need the installed app; say in the pull request if those were not tried.

## Getting a change in

1. Branch from `main`.
2. Open a pull request using the template, saying what was checked by hand and what was not.
3. A change in behaviour bumps `VERSION` and adds a `CHANGELOG.md` entry in the same pull request.
4. Nothing may make a model request, call a paid API, or add a network request without discussion.
