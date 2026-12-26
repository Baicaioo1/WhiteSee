#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MACOS_DIR="$ROOT_DIR/macos"
REPO="${GITHUB_REPO:-Baicaioo1/WhiteSee}"

RAW_TAG=""
INSTALL_LOCAL=0
SKIP_VERIFY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --install-local) INSTALL_LOCAL=1 ;;
        --skip-verify) SKIP_VERIFY=1 ;;
        -h|--help)
            echo "Usage: $0 [vX.Y.Z] [--install-local] [--skip-verify]"
            exit 0
            ;;
        *)
            if [[ -z "$RAW_TAG" ]]; then
                RAW_TAG="$1"
            else
                echo "ERROR: Unexpected argument: $1" >&2
                echo "Usage: $0 [vX.Y.Z] [--install-local] [--skip-verify]" >&2
                exit 2
            fi
            ;;
    esac
    shift
done

if [[ -z "$RAW_TAG" ]]; then
    RAW_TAG="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MACOS_DIR/Info.plist")"
fi
VER="${RAW_TAG#v}"
TAG="v${VER}"

if ! xcodebuild -version >/dev/null 2>&1; then
    echo "ERROR: WhiteSee requires full Xcode.app (CommandLineTools lacks SwiftUIMacros for SwiftUI @State)." >&2
    echo "Install Xcode from the App Store, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer" >&2
    exit 1
fi

echo "==> Building WhiteSee ${TAG} (macOS Universal)..."
cd "$MACOS_DIR"
zsh build.sh

if [[ "$SKIP_VERIFY" == "0" ]]; then
    echo "==> Running isolated self-test..."
    python3 Tools/run_selftest.py
fi

echo "==> Packaging DMG and PKG..."
rm -rf dist release
python3 Tools/make_release.py dist

if [[ "$SKIP_VERIFY" == "0" ]]; then
    VERIFY_ARGS=(dist)
    if [[ "$INSTALL_LOCAL" == "1" ]]; then
        VERIFY_ARGS+=(--install-local)
    fi
    echo "==> Verifying release artifacts..."
    python3 Tools/verify_release.py "${VERIFY_ARGS[@]}"
fi

mkdir -p release
DMG_SRC="$(find dist -maxdepth 1 -name '*.dmg' | head -n 1)"
PKG_SRC="$(find dist -maxdepth 1 -name '*.pkg' | head -n 1)"
if [[ -z "$DMG_SRC" || -z "$PKG_SRC" ]]; then
    echo "ERROR: Expected .dmg and .pkg outputs missing in macos/dist/" >&2
    exit 1
fi
DMG_OUT="release/WhiteSee-${VER}-macOS-Universal.dmg"
PKG_OUT="release/WhiteSee-${VER}-macOS-Universal.pkg"
cp -f "$DMG_SRC" "$DMG_OUT"
cp -f "$PKG_SRC" "$PKG_OUT"

# Clean built .app and unregister from LaunchServices so "Open With" never shows duplicates.
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -d "build/WhiteSee.app" ]]; then
    if [[ -x "$LSREG" ]]; then
        "$LSREG" -u "$MACOS_DIR/build/WhiteSee.app" >/dev/null 2>&1 || true
    fi
    rm -rf "build/WhiteSee.app"
fi

echo "==> Uploading macOS artifacts to ${REPO} Release ${TAG}..."
cd "$ROOT_DIR"
SUMS_MERGED="$(mktemp)"
if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
    EXISTING_DIR="$(mktemp -d)"
    if gh release download "$TAG" -p SHA256SUMS.txt -D "$EXISTING_DIR" --repo "$REPO" >/dev/null 2>&1 && [[ -s "$EXISTING_DIR/SHA256SUMS.txt" ]]; then
        grep -vE 'WhiteSee-.*-macOS-Universal\.(dmg|pkg)$' "$EXISTING_DIR/SHA256SUMS.txt" > "$SUMS_MERGED" || true
    fi
    rm -rf "$EXISTING_DIR"
    cat "$MACOS_DIR/dist/SHA256SUMS.txt" >> "$SUMS_MERGED"
    cp -f "$SUMS_MERGED" "$MACOS_DIR/release/SHA256SUMS.txt"
    rm -f "$SUMS_MERGED"
    gh release upload "$TAG" "$MACOS_DIR/$DMG_OUT" "$MACOS_DIR/$PKG_OUT" "$MACOS_DIR/release/SHA256SUMS.txt" --repo "$REPO" --clobber
else
    cp -f "$MACOS_DIR/dist/SHA256SUMS.txt" "$MACOS_DIR/release/SHA256SUMS.txt"
    rm -f "$SUMS_MERGED"
    NOTES_TMP="$(mktemp)"
    python3 - "$TAG" "$NOTES_TMP" << 'PYEOF'
import pathlib, re, sys
tag, out_path = sys.argv[1], sys.argv[2]
text = pathlib.Path("CHANGELOG.md").read_text(encoding="utf-8")
m = re.search(rf"^##\s+{re.escape(tag)}\b[^\n]*\n(.*?)(?=^##\s+|\Z)", text, re.M | re.S)
body = m.group(1).strip() if m else f"- WhiteSee {tag} macOS Universal 发布。"
pathlib.Path(out_path).write_text(
    f"## WhiteSee {tag}\n\n<!-- WHITESEE_CHANGELOG_START -->\n{body}\n<!-- WHITESEE_CHANGELOG_END -->\n",
    encoding="utf-8",
)
PYEOF
    gh release create "$TAG" "$MACOS_DIR/$DMG_OUT" "$MACOS_DIR/$PKG_OUT" "$MACOS_DIR/release/SHA256SUMS.txt" \
        --repo "$REPO" \
        --title "WhiteSee ${TAG}" \
        --notes-file "$NOTES_TMP"
    rm -f "$NOTES_TMP"
fi

gh workflow run sync-readme.yml --repo "$REPO" >/dev/null 2>&1 || true
echo "==> Done: https://github.com/${REPO}/releases/tag/${TAG}"
