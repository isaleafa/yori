#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PBXPROJ="$ROOT/ios/F50.xcodeproj/project.pbxproj"
ICON_SRC="$ROOT/ios/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
REMOTE_HOST="${YORI_REMOTE_HOST:-your-server}"
REMOTE_DIR="${YORI_REMOTE_RELEASES_DIR:-/opt/yori/data/releases}"
PUBLIC_ORIGIN="${YORI_PUBLIC_ORIGIN:-https://yori.example.com:19443}"
BUNDLE_ID="${YORI_BUNDLE_ID:-com.example.yori}"
SKIP_BUILD=0

if [[ "${1:-}" == "--skip-build" ]]; then
  SKIP_BUILD=1
  shift
fi

NOTES="${*:-常规优化与问题修复}"

VERSION="$(awk -F'[=; ]+' '/MARKETING_VERSION/{print $3; exit}' "$PBXPROJ")"
BUILD_VER="$(awk -F'[=; ]+' '/CURRENT_PROJECT_VERSION/{print $3; exit}' "$PBXPROJ")"
if [[ -z "$VERSION" || -z "$BUILD_VER" ]]; then
  echo "Failed to read MARKETING_VERSION / CURRENT_PROJECT_VERSION from $PBXPROJ" >&2
  exit 1
fi

IPA_NAME="Yori-v${VERSION}-b${BUILD_VER}.ipa"
IPA_PATH="$ROOT/ios/build/${IPA_NAME}"
RUN_ID="$(date +%s)-$$"

if [[ "$SKIP_BUILD" -eq 0 ]]; then
  echo "[1/4] Building Yori v${VERSION} (build ${BUILD_VER}) Release..."
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
    -project "$ROOT/ios/F50.xcodeproj" \
    -scheme F50 \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$ROOT/ios/build/DerivedData" \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    build >/tmp/yori-ios-release-build.log

  rm -rf "$ROOT/ios/build/Payload" "$IPA_PATH"
  mkdir -p "$ROOT/ios/build/Payload"
  cp -R "$ROOT/ios/build/DerivedData/Build/Products/Release-iphoneos/F50.app" "$ROOT/ios/build/Payload/"
  (cd "$ROOT/ios/build" && zip -qr "$IPA_NAME" Payload)
fi

if [[ ! -f "$IPA_PATH" ]]; then
  echo "IPA not found: $IPA_PATH" >&2
  exit 1
fi

# Verify IPA Info.plist matches expected version, build number, and bundle ID
python3 - "$IPA_PATH" "$VERSION" "$BUILD_VER" "$BUNDLE_ID" <<'PYEOF'
import plistlib, sys, zipfile
ipa_path, want_ver, want_build, want_bid = sys.argv[1:5]
with zipfile.ZipFile(ipa_path, "r") as zf:
    plist_bytes = zf.read("Payload/F50.app/Info.plist")
info = plistlib.loads(plist_bytes)
got_ver = str(info.get("CFBundleShortVersionString", ""))
got_build = str(info.get("CFBundleVersion", ""))
got_bid = str(info.get("CFBundleIdentifier", ""))
if (got_ver, got_build, got_bid) != (want_ver, want_build, want_bid):
    raise SystemExit(
        f"IPA Info.plist mismatch: got ({got_ver}, {got_build}, {got_bid}), "
        f"want ({want_ver}, {want_build}, {want_bid})"
    )
PYEOF

IPA_SIZE="$(stat -f%z "$IPA_PATH")"
IPA_SHA256="$(shasum -a 256 "$IPA_PATH" | awk '{print tolower($1)}')"
RELEASE_DATE="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

echo "[2/4] Uploading ${IPA_NAME} (${IPA_SIZE} bytes, sha256=${IPA_SHA256:0:12}...) to ${REMOTE_HOST}..."
ssh "$REMOTE_HOST" "mkdir -p '$REMOTE_DIR'"
scp -q "$IPA_PATH" "${REMOTE_HOST}:${REMOTE_DIR}/${IPA_NAME}.${RUN_ID}.tmp"
scp -q "$ICON_SRC" "${REMOTE_HOST}:${REMOTE_DIR}/icon.png.${RUN_ID}.tmp"

echo "[3/4] Updating remote manifest.json atomically under lock..."
NOTES_B64="$(printf '%s' "$NOTES" | base64 | tr -d '\n')"
ssh "$REMOTE_HOST" "python3 - '$REMOTE_DIR' '$VERSION' '$BUILD_VER' '$RELEASE_DATE' '$IPA_NAME' '$IPA_SIZE' '$IPA_SHA256' '$NOTES_B64' '$RUN_ID'" <<'PYEOF'
import base64
import fcntl
import hashlib
import json
import os
import pathlib
import sys

rel_dir = pathlib.Path(sys.argv[1])
version, build_ver, date_str, ipa_name, size_str, sha256, notes_b64, run_id = sys.argv[2:10]
notes = base64.b64decode(notes_b64).decode("utf-8")
size = int(size_str)

ipa_tmp = rel_dir / f"{ipa_name}.{run_id}.tmp"
icon_tmp = rel_dir / f"icon.png.{run_id}.tmp"
manifest_tmp = rel_dir / f"manifest.json.{run_id}.tmp"

lock_path = rel_dir / ".release.lock"
try:
    with open(lock_path, "w", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)

        manifest_path = rel_dir / "manifest.json"
        if manifest_path.exists():
            # Fail closed if existing manifest is unreadable or corrupt; never wipe history.
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            if not isinstance(manifest, dict) or not isinstance(manifest.get("versions", []), list):
                raise SystemExit("Existing manifest.json has invalid structure; aborting release.")
        else:
            manifest = {}

        old_versions = list(manifest.get("versions", []))

        # Never silently mutate an already-published IPA with the same version+build filename.
        ipa_dest = rel_dir / ipa_name
        if ipa_dest.exists():
            existing_sha = hashlib.sha256(ipa_dest.read_bytes()).hexdigest().lower()
            if existing_sha != sha256:
                raise SystemExit(
                    f"Refusing to overwrite existing {ipa_name} with different sha256 "
                    f"({existing_sha[:12]} != {sha256[:12]}); bump CURRENT_PROJECT_VERSION first."
                )
            ipa_tmp.unlink(missing_ok=True)
        else:
            os.replace(ipa_tmp, ipa_dest)

        os.replace(icon_tmp, rel_dir / "icon.png")

        manifest.setdefault("name", "Yori Private Releases")
        manifest.setdefault("identifier", os.environ.get("YORI_BUNDLE_ID", "com.example.yori") + ".source")
        manifest.setdefault("subtitle", "Yori 个人私有更新源")
        manifest.setdefault("description", "Yori iOS 客户端自动化私有发布源")
        manifest.setdefault("tintColor", "#1d8a56")
        manifest.setdefault("developerName", os.environ.get("YORI_DEVELOPER_NAME", "Yori Self-Hosted"))
        manifest.setdefault("appName", "Yori")
        manifest.setdefault("bundleIdentifier", os.environ.get("YORI_BUNDLE_ID", "com.example.yori"))
        manifest.setdefault("appSubtitle", "短信、播报与个人收件箱")
        manifest.setdefault("appDescription", "Yori iOS 原生客户端，集成短信转发、AI 播报、个人多设备收件箱与运维工具。")

        entry = {
            "version": version,
            "buildVersion": build_ver,
            "date": date_str,
            "localizedDescription": notes,
            "file": ipa_name,
            "size": size,
            "sha256": sha256,
            "minOSVersion": "17.0",
        }

        prev = [v for v in old_versions if not (v.get("version") == version and v.get("buildVersion") == build_ver)]
        kept = [entry, *prev[:4]]
        manifest["versions"] = kept

        manifest_tmp.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        os.replace(manifest_tmp, manifest_path)

        # Prune ONLY previously manifest-tracked IPAs that were rotated out.
        old_tracked = {v.get("file") for v in old_versions if isinstance(v, dict) and v.get("file")}
        keep_files = {v["file"] for v in kept}
        for stale in old_tracked - keep_files:
            target = rel_dir / stale
            if target.parent == rel_dir and target.suffix == ".ipa" and not target.is_symlink():
                target.unlink(missing_ok=True)

        print(f"Published Yori v{version} (build {build_ver}), retained {len(kept)} version(s).")
finally:
    for p in (ipa_tmp, icon_tmp, manifest_tmp):
        p.unlink(missing_ok=True)
PYEOF

echo "[4/4] Verifying live source.json and IPA download on ${REMOTE_HOST}..."
ssh "$REMOTE_HOST" "python3 - '$REMOTE_DIR' '$PUBLIC_ORIGIN' '$VERSION' '$BUILD_VER' '$IPA_SIZE' '$IPA_SHA256'" <<'PYEOF'
import hashlib, json, pathlib, sys, urllib.request
rel_dir = pathlib.Path(sys.argv[1])
pub_origin = sys.argv[2].rstrip("/")
want_ver, want_build, want_size, want_sha = sys.argv[3], sys.argv[4], int(sys.argv[5]), sys.argv[6]
tok_path = rel_dir.parent.parent / "private" / "app_dist"
if not tok_path.exists():
    print(f"WARN: {tok_path} not found on remote yet; skipping live curl check.")
    raise SystemExit(0)
token = tok_path.read_text(encoding="utf-8").strip()
url = f"{pub_origin}/app/{token}/source.json"
with urllib.request.urlopen(url, timeout=15) as resp:
    data = json.loads(resp.read().decode("utf-8"))
app = data["apps"][0]
v0 = app["versions"][0]
assert app["version"] == want_ver, f"version mismatch: {app['version']}"
assert v0["buildVersion"] == want_build, f"buildVersion mismatch: {v0['buildVersion']}"
assert v0["sha256"] == want_sha, "sha256 mismatch"
assert int(v0["size"]) == want_size, f"size mismatch: {v0['size']}"
with urllib.request.urlopen(v0["downloadURL"], timeout=30) as dl:
    body = dl.read()
assert len(body) == want_size, f"downloaded bytes {len(body)} != {want_size}"
assert hashlib.sha256(body).hexdigest() == want_sha, "downloaded sha256 mismatch"
print(f"Live verified: source.json + IPA download OK -> Yori v{app['version']} ({v0['buildVersion']}), {len(body)} bytes")
PYEOF
