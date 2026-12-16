#!/bin/zsh
# Builds a Developer ID–signed Release of Rap, zips it (for updates)
# and makes Rap.dmg (for first installs: drag it to Applications).
#
#   scripts/release.sh                       # build + sign + verify + zip
#   scripts/release.sh --notarize            # ...then notarize and staple (zip is re-made)
#   scripts/release.sh --notarize --install  # ...and copy to /Applications
#   scripts/release.sh --publish             # notarize, then publish it as an update
#
# The version is <MARKETING_VERSION in project.yml>.<build>, where <build> is
# the commit count (always increasing on main): 0.1.431. RAP_BUILD
# overrides the build number (local test builds only).
#
# --publish makes GitHub release v<version> holding the zip, Rap.dmg
# (always the same name, so releases/latest/download/Rap.dmg is the
# download link), delta updates
# from the last few releases, and appcast.xml: the feed installed copies of
# Rap read (Info.plist SUFeedURL; Rap/App/Updater.swift). The feed is
# signed with the "rap" EdDSA key in your login keychain, made once with
# Sparkle's `generate_keys --account rap`; its public half is
# SUPublicEDKey in project.yml. It needs a clean tree at origin/main.
# Every push to main runs it (scripts/publish-on-push.sh).
#
# Notarization credentials, either:
#   • App Store Connect API key:
#       export RAP_ASC_KEY_ID=…  RAP_ASC_ISSUER_ID=…
#     with the key at ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8
#   • or a notarytool keychain profile (default "Rap", else Toasty's):
#       xcrun notarytool store-credentials Rap
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="martyvasquez/rap"
KEY_ACCOUNT="rap"
# GitHub releases kept; older ones (and their tags) are deleted on publish.
# The feed only ever points at the newest few.
KEEP_RELEASES=5
PROFILE="${RAP_NOTARY_PROFILE:-Rap}"
# Same Apple account as Toasty: its stored profile works when Rap has none.
if [[ -z "${RAP_NOTARY_PROFILE:-}" ]] && ! xcrun notarytool history --keychain-profile Rap >/dev/null 2>&1; then
  PROFILE=Toasty
fi
OUT=build/release
ARCHIVE="$OUT/Rap.xcarchive"
APP="$OUT/export/Rap.app"
ZIP="$OUT/Rap.zip"
DMG="$OUT/Rap.dmg"
# Kept between releases: the last few zips (deltas are made against them)
# and the feed.
UPDATES=build/updates
# Swift packages resolve here, so Sparkle's tools have a known path.
PACKAGES=build/SourcePackages
SPARKLE_BIN="$PACKAGES/artifacts/sparkle/Sparkle/bin"

NOTARIZE=0; INSTALL=0; PUBLISH=0
for arg in "$@"; do
  case "$arg" in
    --notarize) NOTARIZE=1 ;;
    --install) INSTALL=1 ;;
    --publish) PUBLISH=1; NOTARIZE=1 ;;
    *) echo "unknown option $arg"; exit 2 ;;
  esac
done

BUILD="${RAP_BUILD:-$(git rev-list --count HEAD)}"
BASE="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)"
[[ "$BASE" =~ '^[0-9]+\.[0-9]+$' ]] || { echo "MARKETING_VERSION in project.yml should be x.y (is \"$BASE\")"; exit 1; }
VERSION="$BASE.$BUILD"
TAG="v$VERSION"
COMMIT="$(git rev-parse HEAD)"

KEY_ID="${RAP_ASC_KEY_ID:-}"; ISSUER_ID="${RAP_ASC_ISSUER_ID:-}"
NOTARY_AUTH=(--keychain-profile "$PROFILE")
if [[ -n "$KEY_ID" && -n "$ISSUER_ID" ]]; then
  KEY_PATH="$HOME/.appstoreconnect/private_keys/AuthKey_${KEY_ID}.p8"
  [[ -f "$KEY_PATH" ]] || { echo "API key not found at $KEY_PATH"; exit 1; }
  NOTARY_AUTH=(--key "$KEY_PATH" --key-id "$KEY_ID" --issuer "$ISSUER_ID")
fi

# Everything that can stop a release is checked before the long build.
if (( NOTARIZE )); then
  xcrun notarytool history "${NOTARY_AUTH[@]}" >/dev/null 2>&1 || {
    echo "No notarization credentials. Run once:  xcrun notarytool store-credentials $PROFILE"; exit 1; }
fi
if (( PUBLISH )); then
  [[ -z "${RAP_BUILD:-}" ]] || { echo "RAP_BUILD is for local test builds; not with --publish."; exit 1; }
  [[ -z "$(git status --porcelain)" ]] || { echo "Working tree not clean; commit first."; exit 1; }
  git fetch -q origin main
  [[ "$COMMIT" == "$(git rev-parse origin/main)" ]] || { echo "HEAD is not origin/main; push (or pull) first."; exit 1; }
  if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then echo "Release $TAG already exists."; exit 1; fi
fi

[[ -d Vendor/GhosttyVt.xcframework ]] || { echo "▸ Building libghostty-vt…"; scripts/build-ghostty-vt.sh; }

rm -rf "$OUT"; mkdir -p "$OUT"
xcodegen generate -q

echo "▸ Archiving Rap $VERSION (Release)…"
xcodebuild -project Rap.xcodeproj -scheme Rap -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  -clonedSourcePackagesDirPath "$PACKAGES" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD" archive -quiet

echo "▸ Exporting with Developer ID…"
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist scripts/ExportOptions.plist \
  -exportPath "$OUT/export" -quiet

echo "▸ Verifying signature…"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign -dvv "$APP" 2>&1 | grep -E "Authority=Developer ID Application|TeamIdentifier|Runtime"

if (( NOTARIZE )); then
  echo "▸ Notarizing…"
  ditto -c -k --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait
  echo "▸ Stapling…"
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose=2 "$APP"
fi

echo "▸ Zipping…"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

# The disk image people download: Rap beside a link to Applications, to
# drag it onto. Signed like the app and, when notarizing, notarized and
# stapled itself (so it opens without a warning even offline).
echo "▸ Making the disk image…"
STAGE="$OUT/dmg"
rm -rf "$STAGE" "$DMG"; mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Rap.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Rap" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
rm -rf "$STAGE"
IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)/\1/p' | head -1)"
codesign --sign "$IDENTITY" --timestamp "$DMG"
if (( NOTARIZE )); then
  echo "▸ Notarizing the disk image…"
  xcrun notarytool submit "$DMG" "${NOTARY_AUTH[@]}" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

if (( PUBLISH )); then
  [[ -x "$SPARKLE_BIN/generate_appcast" ]] || { echo "Sparkle's tools not found in $SPARKLE_BIN"; exit 1; }
  mkdir -p "$UPDATES"
  cp -c "$ZIP" "$UPDATES/Rap-$VERSION.zip" 2>/dev/null || cp "$ZIP" "$UPDATES/Rap-$VERSION.zip"

  # What changed: the commits since the last release.
  LAST="$(gh release list --repo "$REPO" --limit 1 --exclude-drafts --json tagName --jq '.[0].tagName // empty')"
  SINCE=""
  if [[ -n "$LAST" ]]; then
    SINCE="$(gh release view "$LAST" --repo "$REPO" --json targetCommitish --jq .targetCommitish)"
    git cat-file -e "$SINCE^{commit}" 2>/dev/null && git merge-base --is-ancestor "$SINCE" HEAD || SINCE=""
  fi
  NOTES_MD="$OUT/notes.md"; NOTES_HTML="$UPDATES/Rap-$VERSION.html"
  if [[ -n "$SINCE" ]]; then RANGE=("$SINCE..HEAD"); else RANGE=(-1 HEAD); fi
  git log --no-merges --format='- %s' "${RANGE[@]}" > "$NOTES_MD"
  { echo "<ul>"
    git log --no-merges --format='%s' "${RANGE[@]}" \
      | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's|.*|<li>&</li>|'
    echo "</ul>"; } > "$NOTES_HTML"

  echo "▸ Writing the update feed…"
  "$SPARKLE_BIN/generate_appcast" --account "$KEY_ACCOUNT" \
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
    --link "https://github.com/$REPO" \
    --embed-release-notes \
    --maximum-versions 3 --maximum-deltas 3 \
    -o "$UPDATES/appcast.xml" "$UPDATES"
  # generate_appcast points every entry at this release; older entries'
  # files are in their own releases.
  sed -i '' -E \
    -e 's#/download/[^/"]*/Rap-([0-9.]+)\.zip#/download/v\1/Rap-\1.zip#g' \
    -e "s#/download/[^/\"]*/Rap([0-9]+)-#/download/v$BASE.\\1/Rap\\1-#g" "$UPDATES/appcast.xml"
  grep -q "sparkle:version>$BUILD<" "$UPDATES/appcast.xml" || { echo "The feed doesn't list build $BUILD"; exit 1; }
  grep -q 'sparkle:edSignature' "$UPDATES/appcast.xml" || { echo "The feed is missing its EdDSA signature"; exit 1; }
  # Zips the feed no longer lists are moved here; they're published already.
  rm -rf "$UPDATES/old_updates"

  echo "▸ Publishing $TAG…"
  # Deltas to this build from the releases before it (Rap<build>-<from>.delta).
  DELTAS=("$UPDATES"/Rap"$BUILD"-*.delta(N))
  gh release create "$TAG" "$UPDATES/Rap-$VERSION.zip" "$DMG" "${DELTAS[@]}" "$UPDATES/appcast.xml" \
    --repo "$REPO" --title "Rap $VERSION" --notes-file "$NOTES_MD" --target "$COMMIT"
  # Deltas to older builds are no use to anyone now.
  for delta in "$UPDATES"/*.delta(N); do
    (( ${DELTAS[(Ie)$delta]} )) || rm -f "$delta"
  done

  # Old releases: nothing points at them once they leave the feed.
  gh release list --repo "$REPO" --limit 200 --json tagName,createdAt \
      --jq 'sort_by(.createdAt) | reverse | .[].tagName' \
    | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | tail -n +$((KEEP_RELEASES + 1)) \
    | while read -r old; do
        echo "  removing old release $old"
        gh release delete "$old" --repo "$REPO" --cleanup-tag --yes || true
      done
  echo "✓ Published https://github.com/$REPO/releases/tag/$TAG"
fi

if (( INSTALL )); then
  echo "▸ Installing to /Applications…"
  osascript -e 'tell application id "com.martyvasquez.rap" to quit' >/dev/null 2>&1 || true
  sleep 1
  rm -rf /Applications/Rap.app
  ditto "$APP" /Applications/Rap.app
  echo "Installed /Applications/Rap.app"
fi
echo "✓ Done: $ZIP and $DMG"
