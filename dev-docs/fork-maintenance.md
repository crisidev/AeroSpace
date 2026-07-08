# Fork maintenance (crisidev/AeroSpace)

This fork adds one feature that upstream deliberately does not ship — **native window
borders** — and distributes the result via a **Homebrew tap**. This doc explains how the fork
stays easy to sync with upstream `nikitabobko/AeroSpace`.

> Upstream rejects native borders as out of scope (issue #85; README "practical features"
> value). This is intentionally a fork-only feature. See the reference community PR
> `nikitabobko/AeroSpace#2107` for the original (focused-window-only) blueprint.

I might try in the future to upstream this work.

## Design principle: keep the upstream diff tiny

Everything is built to minimize merge conflicts with `upstream/main`:

- **Feature logic is in new files** (new files never conflict on merge):
  - `Sources/AppBundle/ui/WindowBorder.swift` — overlay panels, manager, SwiftUI view, color parser.
  - `Sources/AppBundle/config/parseWindowBorder.swift` — the `[border]` config struct + parser.
  - `script/publish-fork-release.sh`, `.github/workflows/release-fork.yml` — release/tap tooling.
  - `dev-docs/fork-maintenance.md` — this file.
- **Edits to upstream files are minimal and appended** (the only conflict surface):
  - `Sources/AppBundle/config/Config.swift` — one field: `var border: WindowBorderConfig = .default`.
  - `Sources/AppBundle/config/parseConfig.swift` — one entry: `"border": Parser(\.border, parseWindowBorder)`.
  - `Sources/AppBundle/layout/refresh.swift` — two calls in `layoutWorkspaces()`
    (`WindowBorderManager.shared.hideAll()` when disabled; `await refreshWindowBorders()` at the end).
  - `docs/config-examples/default-config.toml` — an additive `border.*` block.

Grep for `Fork-only` to find every fork-specific edit.

## Syncing with upstream

One-time:

```sh
git remote add upstream https://github.com/nikitabobko/AeroSpace.git
```

Each time you want upstream's changes:

```sh
git fetch upstream
git merge upstream/main         # conflicts, if any, are limited to the 4 edited lines
                                # above + the default-config.toml border block
./build-debug.sh && ./test.sh   # on macOS — verify it still builds & tests pass
```

## Cutting a release (no local Mac required)

Releases are built on GitHub's macOS runners by `.github/workflows/release-fork.yml`.

1. One-time GitHub setup:
   - Rename the tap repo to **`crisidev/homebrew-taps`** (so `brew tap crisidev/taps`
     resolves — Homebrew maps `user/taps` → `github.com/user/homebrew-taps`).
   - Add repo secret **`TAP_PUSH_TOKEN`**: a PAT with write access to `crisidev/homebrew-taps`.
2. Tag and push (track the upstream version you merged, with a fork suffix):

   ```sh
   git tag v0.19.2-crisidev.0
   git push origin v0.19.2-crisidev.0
   ```

3. CI then, on a macOS runner: builds the patched app (ad-hoc signed), creates the GitHub
   release with `AeroSpace-v<version>.zip`, generates the Homebrew cask pointing at that zip,
   rewrites the `homepage` to this fork, and commits `Casks/aerospace.rb` to the tap.

You can also run it manually from the Actions tab (`workflow_dispatch`, supply the version), or
locally on a Mac: `./script/publish-fork-release.sh --build-version 0.19.2-crisidev.0`
(add `--no-push-tap` to only generate the cask).

## Installing from the tap

```sh
brew tap crisidev/taps
brew install --cask crisidev/taps/aerospace
```

Ad-hoc signing is fine: the generated cask's `postflight` strips the `com.apple.quarantine`
attribute, so no Apple Developer certificate is needed.

## The `[border]` config

See the `border.*` block in `docs/config-examples/default-config.toml`. Off by default; set
`border.enabled = true`. Colors are `0xAARRGGBB` (JankyBorders format). Borders are drawn on
every visible window with distinct `active-color`/`inactive-color`; optional linear
`border.gradient`. `radius` is a single global value (macOS exposes no per-window radius);
`inset` pulls the stroke into the window so its own rounded corner hides any radius mismatch.
