#!/usr/bin/env bash
# Fork-only release publisher (NOT part of upstream AeroSpace).
#
# Builds a release of the patched fork, publishes it as a GitHub release, and updates the
# Homebrew cask in the tap repo. It only *wraps* the existing, arg-driven upstream scripts
# (build-release.sh, script/build-brew-cask.sh) — it never edits them — so `git merge
# upstream/main` stays conflict-free. Runs on macOS (locally or on a GitHub-hosted macOS
# runner; see .github/workflows/release-fork.yml).
#
# Auth (env vars, used only when pushing):
#   GH_TOKEN         token for `gh release create` on the release repo (CI: secrets.GITHUB_TOKEN)
#   TAP_PUSH_TOKEN   PAT with write access to the tap repo (CI: secrets.TAP_PUSH_TOKEN)
set -euo pipefail
cd "$(dirname "$0")/.."

build_version=""
release_repo="crisidev/AeroSpace"       # where GitHub releases are created
tap_repo="crisidev/homebrew-taps"       # where Casks/<cask>.rb is committed
cask_name="aerospace"
codesign_identity="-"                   # "-" = ad-hoc sign; no Apple certificate required
push_tap="true"

while test $# -gt 0; do
    case "$1" in
        --build-version) build_version="$2"; shift 2;;
        --release-repo) release_repo="$2"; shift 2;;
        --tap-repo) tap_repo="$2"; shift 2;;
        --cask-name) cask_name="$2"; shift 2;;
        --codesign-identity) codesign_identity="$2"; shift 2;;
        --no-push-tap) push_tap="false"; shift;;
        *) echo "Unknown option $1" >&2; exit 1;;
    esac
done

if test -z "$build_version"; then echo "--build-version is mandatory" >&2; exit 1; fi

tag="v$build_version"
zip=".release/AeroSpace-v$build_version.zip"
download_url="https://github.com/$release_repo/releases/download/$tag/AeroSpace-v$build_version.zip"

echo "==> Building release $tag (codesign identity: $codesign_identity)"
./build-release.sh --build-version "$build_version" --codesign-identity "$codesign_identity"
test -f "$zip" || { echo "Expected $zip after build-release.sh" >&2; exit 1; }

echo "==> Creating GitHub release $tag on $release_repo"
gh release create "$tag" "$zip" \
    --repo "$release_repo" \
    --title "$tag" \
    --notes "Automated fork release of AeroSpace with the native window-border patch." \
    || gh release upload "$tag" "$zip" --repo "$release_repo" --clobber

echo "==> Generating Homebrew cask pointing at the released zip"
./script/build-brew-cask.sh \
    --cask-name "$cask_name" \
    --zip-uri "$download_url" \
    --build-version "$build_version"

cask_file=".release/$cask_name.rb"
# build-brew-cask.sh hardcodes the upstream homepage. Rewrite it here (in the *generated*
# output) so the upstream script stays untouched. `#` sed delimiter avoids escaping slashes.
sed -i.bak "s#homepage \"https://github.com/nikitabobko/AeroSpace\"#homepage \"https://github.com/$release_repo\"#" "$cask_file"
rm -f "$cask_file.bak"

if test "$push_tap" != "true"; then
    echo "==> --no-push-tap set. Generated cask: $cask_file"
    exit 0
fi

echo "==> Publishing cask to tap $tap_repo"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
auth=""
if test -n "${TAP_PUSH_TOKEN:-}"; then auth="x-access-token:$TAP_PUSH_TOKEN@"; fi
git clone --depth 1 "https://${auth}github.com/$tap_repo.git" "$work/tap"
cd "$work/tap"
# Create the initial branch if the tap repo is still empty (no commits yet).
git rev-parse --verify HEAD >/dev/null 2>&1 || git checkout -b main
git config user.name "${GIT_AUTHOR_NAME:-aerospace-fork-bot}"
git config user.email "${GIT_AUTHOR_EMAIL:-aerospace-fork-bot@users.noreply.github.com}"
mkdir -p Casks
cp "$OLDPWD/$cask_file" "Casks/$cask_name.rb"
git add "Casks/$cask_name.rb"
if git diff --cached --quiet; then
    echo "Cask unchanged; nothing to push."
else
    git commit -m "$cask_name $build_version"
    git push origin HEAD
fi
echo "==> Done."
