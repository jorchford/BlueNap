#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PBXPROJ="$ROOT_DIR/src/Bluesnooze.xcodeproj/project.pbxproj"
TAP_DIR_DEFAULT="/opt/homebrew/Library/Taps/jorchford/homebrew-bluenap"
REDSITE_DIR_DEFAULT="/Volumes/data/opencode/redsite"
REDSITE_HOST_DEFAULT="redvps"
REDSITE_REMOTE_PATH_DEFAULT="/var/www/redsite/public/downloads/BlueNap.app.zip"

VERSION=""
BUILD_NUMBER=""
RELEASE_TITLE=""
NOTES_FILE=""
COMMIT_MESSAGE=""
TAP_DIR="$TAP_DIR_DEFAULT"
REDSITE_DIR="$REDSITE_DIR_DEFAULT"
REDSITE_HOST="$REDSITE_HOST_DEFAULT"
REDSITE_REMOTE_PATH="$REDSITE_REMOTE_PATH_DEFAULT"
SKIP_LINT=false
SKIP_COMMIT=false
SKIP_REDSITE=false
ONLY_REDSITE=false
DRY_RUN=false
INSTALL_APP=false

usage() {
  cat <<'EOF'
Usage: ./release.sh [VERSION] [OPTIONS]

Build, package, verify, and publish BlueNap across all targets:
  1. GitHub   (origin branch + tag + GitHub Release with BlueNap.dmg & BlueNap.app.zip)
  2. Gitee    (gitee branch + tag + downloads/BlueNap.app.zip fast mirror; optional Gitee Release if GITEE_TOKEN is set)
  3. Homebrew (jorchford/homebrew-bluenap Casks/bluenap.rb update & push)
  4. RedSite  (commit/push public/downloads/BlueNap.app.zip to redsite repo + upload zip to redvps)

Arguments:
  VERSION                      Release version (e.g. 2.5 or v2.5). Defaults to MARKETING_VERSION in project.pbxproj.

Options:
  --build-number N             Override CURRENT_PROJECT_VERSION in project.pbxproj
  --title TITLE                GitHub Release title (default: "BlueNap <VERSION> (蓝憩)")
  --notes-file PATH            Custom release notes Markdown file (default: extracted from CHANGELOG.md)
  --commit-message MSG         Git commit message (default: "chore: release v<VERSION>")
  --tap-dir PATH               Local Homebrew tap path (default: /opt/homebrew/Library/Taps/jorchford/homebrew-bluenap)
  --redsite-dir PATH           Local redsite git repo path (default: /Volumes/data/opencode/redsite)
  --redsite-host HOST          SSH host for redsite server (default: redvps)
  --redsite-remote-path PATH   Remote zip path on server (default: /var/www/redsite/public/downloads/BlueNap.app.zip)
  --skip-redsite               Skip committing/uploading to redsite
  --only-redsite               Only commit/push existing BlueNap.app.zip to redsite & upload to redvps
  --install                    Install built BlueNap.app to /Applications/BlueNap.app
  --skip-lint                  Skip swiftlint --strict check
  --skip-commit                Skip git commit and tag creation
  --dry-run, --skip-push       Build, package, and update local cask files without pushing or publishing
  -h, --help                   Show this help message
EOF
}

log() {
  printf '\n==> %s\n' "$*"
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --build-number)
      [[ $# -ge 2 ]] || die "--build-number requires a value"
      BUILD_NUMBER="$2"
      shift 2
      ;;
    --title)
      [[ $# -ge 2 ]] || die "--title requires a value"
      RELEASE_TITLE="$2"
      shift 2
      ;;
    --notes-file)
      [[ $# -ge 2 ]] || die "--notes-file requires a value"
      NOTES_FILE="$2"
      shift 2
      ;;
    --commit-message)
      [[ $# -ge 2 ]] || die "--commit-message requires a value"
      COMMIT_MESSAGE="$2"
      shift 2
      ;;
    --tap-dir)
      [[ $# -ge 2 ]] || die "--tap-dir requires a value"
      TAP_DIR="$2"
      shift 2
      ;;
    --redsite-dir)
      [[ $# -ge 2 ]] || die "--redsite-dir requires a value"
      REDSITE_DIR="$2"
      shift 2
      ;;
    --redsite-host)
      [[ $# -ge 2 ]] || die "--redsite-host requires a value"
      REDSITE_HOST="$2"
      shift 2
      ;;
    --redsite-remote-path)
      [[ $# -ge 2 ]] || die "--redsite-remote-path requires a value"
      REDSITE_REMOTE_PATH="$2"
      shift 2
      ;;
    --skip-redsite)
      SKIP_REDSITE=true
      shift
      ;;
    --only-redsite)
      ONLY_REDSITE=true
      shift
      ;;
    --install)
      INSTALL_APP=true
      shift
      ;;
    --skip-lint)
      SKIP_LINT=true
      shift
      ;;
    --skip-commit)
      SKIP_COMMIT=true
      shift
      ;;
    --dry-run|--skip-push)
      DRY_RUN=true
      shift
      ;;
    -*)
      die "Unknown option: $1"
      ;;
    *)
      if [[ -z "$VERSION" ]]; then
        VERSION="${1#v}"
      else
        die "Unexpected positional argument: $1"
      fi
      shift
      ;;
  esac
done

for cmd in xcodebuild swiftc lipo hdiutil ditto shasum codesign git gh plutil python3 ssh scp; do
  require_cmd "$cmd"
done

if [[ -z "$VERSION" ]]; then
  VERSION="$(grep -m1 'MARKETING_VERSION = ' "$PBXPROJ" | sed -E 's/.*MARKETING_VERSION = ([^;]+);/\1/' | tr -d '[:space:]')"
fi
[[ -n "$VERSION" ]] || die "Unable to determine release version"

TAG="v$VERSION"
RELEASE_TITLE="${RELEASE_TITLE:-BlueNap ${VERSION} (蓝憩)}"
COMMIT_MESSAGE="${COMMIT_MESSAGE:-chore: release ${TAG}}"
CURRENT_BRANCH="$(git -C "$ROOT_DIR" rev-parse --abbrev-ref HEAD)"

publish_redsite() {
  local zip_src="$ROOT_DIR/BlueNap.app.zip"
  [[ -f "$zip_src" ]] || zip_src="$ROOT_DIR/downloads/BlueNap.app.zip"
  [[ -f "$zip_src" ]] || die "BlueNap.app.zip not found for RedSite publish"

  local local_zip_sha
  local_zip_sha="$(shasum -a 256 "$zip_src" | awk '{print $1}')"

  log "[4/4] Publishing to RedSite ($REDSITE_DIR + $REDSITE_HOST:$REDSITE_REMOTE_PATH)"
  mkdir -p "$REDSITE_DIR/public/downloads"
  cp -f "$zip_src" "$REDSITE_DIR/public/downloads/BlueNap.app.zip"

  local redsite_branch
  redsite_branch="$(git -C "$REDSITE_DIR" rev-parse --abbrev-ref HEAD)"
  git -C "$REDSITE_DIR" add -- public/downloads/BlueNap.app.zip
  if ! git -C "$REDSITE_DIR" diff --cached --quiet -- public/downloads/BlueNap.app.zip; then
    git -C "$REDSITE_DIR" commit -m "release(bluenap): update BlueNap.app.zip to ${TAG}" -- public/downloads/BlueNap.app.zip
  else
    echo "RedSite public/downloads/BlueNap.app.zip unchanged; skipping commit."
  fi
  git -C "$REDSITE_DIR" push origin "$redsite_branch"

  local remote_dir remote_tmp remote_sha
  remote_dir="$(dirname "$REDSITE_REMOTE_PATH")"
  remote_tmp="${REDSITE_REMOTE_PATH}.tmp.$$"
  ssh "$REDSITE_HOST" "mkdir -p '$remote_dir'"
  scp -q "$zip_src" "${REDSITE_HOST}:${remote_tmp}"
  ssh "$REDSITE_HOST" "chmod 644 '$remote_tmp' && mv -f '$remote_tmp' '$REDSITE_REMOTE_PATH'"

  remote_sha="$(ssh "$REDSITE_HOST" "sha256sum '$REDSITE_REMOTE_PATH' | awk '{print \$1}'")"
  if [[ "$remote_sha" != "$local_zip_sha" ]]; then
    die "Remote RedSite SHA256 mismatch: $remote_sha != $local_zip_sha"
  fi
  echo "RedSite zip uploaded and verified (SHA256: $remote_sha)"
}

if [[ "$ONLY_REDSITE" == "true" ]]; then
  [[ -d "$REDSITE_DIR/.git" ]] || die "RedSite git repo not found at $REDSITE_DIR"
  publish_redsite
  exit 0
fi

log "Preparing release $TAG (branch: $CURRENT_BRANCH, dry-run: $DRY_RUN)"

if [[ "$DRY_RUN" == "false" ]]; then
  gh auth status >/dev/null 2>&1 || die "GitHub CLI (gh) is not authenticated"
  git -C "$ROOT_DIR" remote get-url origin >/dev/null 2>&1 || die "Git remote 'origin' not configured"
  git -C "$ROOT_DIR" remote get-url gitee >/dev/null 2>&1 || die "Git remote 'gitee' not configured"
  [[ -d "$TAP_DIR/.git" ]] || die "Homebrew tap git repo not found at $TAP_DIR"
  if [[ "$SKIP_REDSITE" == "false" ]]; then
    [[ -d "$REDSITE_DIR/.git" ]] || die "RedSite git repo not found at $REDSITE_DIR"
  fi
fi

# 1. Sync version numbers in project & Swift fallback strings if needed
CURRENT_MARKETING="$(grep -m1 'MARKETING_VERSION = ' "$PBXPROJ" | sed -E 's/.*MARKETING_VERSION = ([^;]+);/\1/' | tr -d '[:space:]')"
if [[ "$CURRENT_MARKETING" != "$VERSION" || -n "$BUILD_NUMBER" ]]; then
  log "Updating project version metadata to $VERSION"
  python3 - "$ROOT_DIR" "$VERSION" "$BUILD_NUMBER" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
version = sys.argv[2]
build_num = sys.argv[3]

pbxproj = root / "src/Bluesnooze.xcodeproj/project.pbxproj"
text = pbxproj.read_text(encoding="utf-8")
text = re.sub(r'(MARKETING_VERSION = )[^;]+;', rf'\g<1>{version};', text)
if build_num:
    text = re.sub(r'(CURRENT_PROJECT_VERSION = )[^;]+;', rf'\g<1>{build_num};', text)
pbxproj.write_text(text, encoding="utf-8")

for rel in [
    "src/Bluesnooze/Classes/AboutPreferencesTab.swift",
    "src/Bluesnooze/Classes/AppDelegate+MenuBuilder.swift",
]:
    p = root / rel
    if p.exists():
        content = p.read_text(encoding="utf-8")
        content = re.sub(r'(\?\? ")[0-9]+(?:\.[0-9]+)+(")', rf'\g<1>{version}\g<2>', content)
        p.write_text(content, encoding="utf-8")
PY
fi

# 2. Code quality check
if [[ "$SKIP_LINT" == "false" ]]; then
  if command -v swiftlint >/dev/null 2>&1; then
    log "Running swiftlint --strict"
    (cd "$ROOT_DIR" && swiftlint lint --strict)
  else
    echo "Warning: swiftlint not installed; skipping lint check"
  fi
fi

# 3. Build universal daemon binary
log "Building universal bluenap-wifid daemon"
"$ROOT_DIR/daemon/build.sh"

# 4. Build Release BlueNap.app (Universal x86_64 + arm64)
WORK_DIR="$(mktemp -d /tmp/bluenap-release.XXXXXX)"
trap 'rm -rf "$WORK_DIR"' EXIT

DERIVED_DATA="$WORK_DIR/DerivedData"
BUILD_LOG="$WORK_DIR/xcodebuild.log"
STAGE_DIR="$WORK_DIR/stage"
DMG_STAGE="$WORK_DIR/dmg_stage"
mkdir -p "$STAGE_DIR" "$DMG_STAGE"

log "Building Release BlueNap.app (Universal arm64 + x86_64)"
if ! xcodebuild \
  -project "$ROOT_DIR/src/Bluesnooze.xcodeproj" \
  -scheme Bluesnooze \
  -configuration Release \
  -derivedDataPath "$DERIVED_DATA" \
  ONLY_ACTIVE_ARCH=NO \
  clean build >"$BUILD_LOG" 2>&1; then
  grep -E -C 2 "error:" "$BUILD_LOG" | head -n 60 >&2 || true
  tail -n 30 "$BUILD_LOG" >&2
  die "xcodebuild Release build failed"
fi

BUILT_APP="$DERIVED_DATA/Build/Products/Release/BlueNap.app"
[[ -d "$BUILT_APP" ]] || die "Built app bundle not found at $BUILT_APP"

log "Verifying built bundle architecture, version, and code signature"
ARCHS="$(lipo -archs "$BUILT_APP/Contents/MacOS/BlueNap")"
echo "Binary archs: $ARCHS"
[[ "$ARCHS" == *"arm64"* && "$ARCHS" == *"x86_64"* ]] || die "Expected Universal binary (arm64 + x86_64), got: $ARCHS"

BUILT_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$BUILT_APP/Contents/Info.plist")"
[[ "$BUILT_VERSION" == "$VERSION" ]] || die "Built Info.plist version ($BUILT_VERSION) != expected ($VERSION)"

codesign --verify --deep --strict "$BUILT_APP" || die "codesign verification failed"

# 5. Package BlueNap.app.zip, downloads/BlueNap.app.zip, and BlueNap.dmg
log "Packaging BlueNap.app.zip and BlueNap.dmg"
ditto "$BUILT_APP" "$STAGE_DIR/BlueNap.app"
ditto -c -k --sequesterRsrc --keepParent "$STAGE_DIR/BlueNap.app" "$ROOT_DIR/BlueNap.app.zip"
mkdir -p "$ROOT_DIR/downloads"
cp -f "$ROOT_DIR/BlueNap.app.zip" "$ROOT_DIR/downloads/BlueNap.app.zip"

ditto "$STAGE_DIR/BlueNap.app" "$DMG_STAGE/BlueNap.app"
ln -s /Applications "$DMG_STAGE/Applications"
rm -f "$ROOT_DIR/BlueNap.dmg"
hdiutil create \
  -volname "BlueNap" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format UDZO \
  "$ROOT_DIR/BlueNap.dmg" >/dev/null

DMG_SHA256="$(shasum -a 256 "$ROOT_DIR/BlueNap.dmg" | awk '{print $1}')"
ZIP_SHA256="$(shasum -a 256 "$ROOT_DIR/BlueNap.app.zip" | awk '{print $1}')"
DMG_SIZE="$(du -h "$ROOT_DIR/BlueNap.dmg" | awk '{print $1}')"
ZIP_SIZE="$(du -h "$ROOT_DIR/BlueNap.app.zip" | awk '{print $1}')"

echo "BlueNap.dmg     : $DMG_SIZE (SHA256: $DMG_SHA256)"
echo "BlueNap.app.zip : $ZIP_SIZE (SHA256: $ZIP_SHA256)"

# 6. Update bluenap.rb in repo and local Homebrew Tap
log "Updating bluenap.rb (repo + Homebrew tap)"
python3 - "$ROOT_DIR/bluenap.rb" "$VERSION" "$DMG_SHA256" <<'PY'
import pathlib, re, sys

rb_path = pathlib.Path(sys.argv[1])
version = sys.argv[2]
sha256 = sys.argv[3]

text = rb_path.read_text(encoding="utf-8")
text = re.sub(r'^(\s*version\s+)"[^"]+"', rf'\1"{version}"', text, flags=re.MULTILINE)
text = re.sub(r'^(\s*sha256\s+)"[^"]+"', rf'\1"{sha256}"', text, flags=re.MULTILINE)
rb_path.write_text(text, encoding="utf-8")
PY

if [[ -d "$TAP_DIR/Casks" ]]; then
  cp -f "$ROOT_DIR/bluenap.rb" "$TAP_DIR/Casks/bluenap.rb"
fi

# Generate release notes file
GENERATED_NOTES="$WORK_DIR/release_notes.md"
if [[ -n "$NOTES_FILE" ]]; then
  [[ -f "$NOTES_FILE" ]] || die "Notes file not found: $NOTES_FILE"
  cp -f "$NOTES_FILE" "$GENERATED_NOTES"
else
  python3 - "$ROOT_DIR/CHANGELOG.md" "$VERSION" "$DMG_SHA256" "$ZIP_SHA256" "$GENERATED_NOTES" <<'PY'
import pathlib, re, sys

changelog_path = pathlib.Path(sys.argv[1])
version = sys.argv[2]
dmg_sha = sys.argv[3]
zip_sha = sys.argv[4]
out_path = pathlib.Path(sys.argv[5])

section_body = ""
if changelog_path.exists():
    lines = changelog_path.read_text(encoding="utf-8").splitlines()
    pattern = re.compile(rf'^## \[{re.escape(version)}(?:\.0)?\]')
    capturing = False
    collected = []
    for line in lines:
        if line.startswith("## ["):
            if capturing:
                break
            if pattern.match(line):
                capturing = True
                continue
        elif capturing:
            collected.append(line)
    section_body = "\n".join(collected).strip()

if not section_body:
    section_body = f"Release v{version}"

notes = f"""## 🚀 BlueNap {version} (蓝憩)

{section_body}

---

### 📦 安装方式 (Installation)

#### 方式一：Homebrew 一键安装 / 升级
```bash
brew install --cask jorchford/bluenap/bluenap
# 或升级 / Or upgrade:
brew upgrade --cask bluenap
```

#### 方式二：直接下载 DMG / ZIP
- **DMG SHA256**: `{dmg_sha}`
- **ZIP SHA256**: `{zip_sha}`
"""
out_path.write_text(notes, encoding="utf-8")
PY
fi

if [[ "$INSTALL_APP" == "true" ]]; then
  log "Installing BlueNap.app to /Applications/BlueNap.app"
  WAS_RUNNING=false
  if pgrep -x "BlueNap" >/dev/null 2>&1; then
    WAS_RUNNING=true
    pkill -x "BlueNap" || true
    sleep 0.5
  fi
  rm -rf /Applications/BlueNap.app
  ditto "$STAGE_DIR/BlueNap.app" /Applications/BlueNap.app
  if [[ "$WAS_RUNNING" == "true" ]]; then
    open /Applications/BlueNap.app
  fi
fi

if [[ "$DRY_RUN" == "true" ]]; then
  log "Dry-run complete. Skipped git commit/tag and three-platform push."
  echo "Generated release notes preview: $GENERATED_NOTES"
  exit 0
fi

# 7. Commit & Tag
if [[ "$SKIP_COMMIT" == "false" ]]; then
  log "Committing release changes and creating tag $TAG"
  git -C "$ROOT_DIR" add -A
  if ! git -C "$ROOT_DIR" diff --cached --quiet; then
    git -C "$ROOT_DIR" commit -m "$COMMIT_MESSAGE"
  else
    echo "No repository changes to commit."
  fi

  HEAD_SHA="$(git -C "$ROOT_DIR" rev-parse HEAD)"
  if git -C "$ROOT_DIR" rev-parse "$TAG" >/dev/null 2>&1; then
    TAG_SHA="$(git -C "$ROOT_DIR" rev-list -n 1 "$TAG")"
    if [[ "$TAG_SHA" != "$HEAD_SHA" ]]; then
      die "Tag $TAG already exists on $TAG_SHA (HEAD is $HEAD_SHA). Delete or bump version."
    fi
    echo "Tag $TAG already points to HEAD ($HEAD_SHA)."
  else
    git -C "$ROOT_DIR" tag -a "$TAG" -m "$RELEASE_TITLE"
  fi
fi

# 8. Platform 1: GitHub (origin + Release)
log "[1/4] Publishing to GitHub (origin + GitHub Release)"
git -C "$ROOT_DIR" push origin "$CURRENT_BRANCH" --tags

if gh release view "$TAG" >/dev/null 2>&1; then
  gh release upload "$TAG" "$ROOT_DIR/BlueNap.dmg" "$ROOT_DIR/BlueNap.app.zip" --clobber
  gh release edit "$TAG" --title "$RELEASE_TITLE" --notes-file "$GENERATED_NOTES"
else
  gh release create "$TAG" "$ROOT_DIR/BlueNap.dmg" "$ROOT_DIR/BlueNap.app.zip" \
    --title "$RELEASE_TITLE" \
    --notes-file "$GENERATED_NOTES"
fi

# 9. Platform 2: Gitee (gitee mirror + downloads/BlueNap.app.zip)
log "[2/4] Publishing to Gitee (gitee mirror)"
git -C "$ROOT_DIR" push gitee "$CURRENT_BRANCH" --tags

if [[ -n "${GITEE_TOKEN:-}" ]]; then
  echo "Creating Gitee Release via Open API..."
  python3 - "$TAG" "$RELEASE_TITLE" "$GENERATED_NOTES" "$CURRENT_BRANCH" <<'PY'
import json, os, pathlib, sys, urllib.request, urllib.error

tag, title, notes_path, branch = sys.argv[1:5]
token = os.environ["GITEE_TOKEN"]
body = pathlib.Path(notes_path).read_text(encoding="utf-8")
payload = json.dumps({
    "access_token": token,
    "tag_name": tag,
    "name": title,
    "body": body,
    "target_commitish": branch,
}).encode("utf-8")
req = urllib.request.Request(
    "https://gitee.com/api/v5/repos/jorchford/BlueNap/releases",
    data=payload,
    headers={"Content-Type": "application/json"},
    method="POST",
)
try:
    with urllib.request.urlopen(req, timeout=15) as resp:
        print(f"Gitee release status: {resp.status}")
except urllib.error.HTTPError as exc:
    print(f"Warning: Gitee release API returned {exc.code}: {exc.read().decode('utf-8', 'ignore')}", file=sys.stderr)
PY
fi

# 10. Platform 3: Homebrew Tap (jorchford/homebrew-bluenap)
log "[3/4] Publishing to Homebrew Tap ($TAP_DIR)"
TAP_BRANCH="$(git -C "$TAP_DIR" rev-parse --abbrev-ref HEAD)"
git -C "$TAP_DIR" add Casks/bluenap.rb
if ! git -C "$TAP_DIR" diff --cached --quiet; then
  git -C "$TAP_DIR" commit -m "chore(cask): update bluenap to ${VERSION}"
fi
git -C "$TAP_DIR" push origin "$TAP_BRANCH"

# 11. Platform 4: RedSite (git commit/push + upload zip to redvps)
if [[ "$SKIP_REDSITE" == "false" ]]; then
  publish_redsite
fi

log "Multi-platform release $TAG completed!"
echo "GitHub Release : https://github.com/jorchford/BlueNap/releases/tag/$TAG"
echo "Gitee Mirror   : https://gitee.com/jorchford/BlueNap/releases/tag/$TAG"
echo "Gitee Zip URL  : https://gitee.com/jorchford/BlueNap/raw/$CURRENT_BRANCH/downloads/BlueNap.app.zip"
echo "Homebrew Cask  : brew upgrade --cask bluenap"
if [[ "$SKIP_REDSITE" == "false" ]]; then
  echo "RedSite Mirror : https://www.needai.top/downloads/BlueNap.app.zip"
fi
