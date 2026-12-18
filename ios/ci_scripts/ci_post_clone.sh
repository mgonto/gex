#!/bin/sh
set -eu

# The Xcode project is generated; the full dependency graph is checked in.
if [ -n "${CI_PRIMARY_REPOSITORY_PATH:-}" ]; then
  cd "$CI_PRIMARY_REPOSITORY_PATH/ios"
else
  cd "$(dirname "$0")/.."
fi
command -v xcodegen >/dev/null || brew install xcodegen
# A fork's own Xcode Cloud (docs/testflight-fork.md) builds for another team than Hex's, and
# its workflow names that team and the fork's app. Signing for them is the rewrite a fork runs
# on a Mac, made here in Apple's clone, where nothing is committed. IOS_DISPLAY_NAME, an
# environment variable of the fork's workflow, is the name iOS shows for its app.
if [ "${CI_TEAM_ID:-5NZ4Q7NXJ4}" != 5NZ4Q7NXJ4 ]; then
  if [ -n "${IOS_DISPLAY_NAME:-}" ]; then
    python3 scripts/personal-signing.py "$CI_TEAM_ID" --app-id "$CI_BUNDLE_ID" --name "$IOS_DISPLAY_NAME"
  else
    python3 scripts/personal-signing.py "$CI_TEAM_ID" --app-id "$CI_BUNDLE_ID"
  fi
fi
# An App Store build is tagged ios-beta-appstore-<version> (e.g. ios-beta-appstore-0.2.1):
# it is stamped with that version, while the repo and TestFlight stay on project.yml's.
case "${CI_TAG:-}" in
  ios-beta-appstore-*)
    version="${CI_TAG#ios-beta-appstore-}"
    case "$version" in
      *[!0-9.]* | "" | .* | *.) echo "Bad App Store version in tag: $CI_TAG" >&2; exit 1 ;;
    esac
    sed -i '' -E "s/^( +MARKETING_VERSION: ).*/\1$version/" project.yml
    grep -n 'MARKETING_VERSION' project.yml
    ;;
esac
# Send feedback's Bellhop report key is set in HEXMobile/Feedback.xcconfig. An Xcode Cloud
# BELLHOP_REPORT_KEY secret, if one is ever set (say, mid-rotation), overrides it.
if [ -n "${BELLHOP_REPORT_KEY:-}" ]; then
  printf 'BELLHOP_REPORT_KEY = %s\n' "$BELLHOP_REPORT_KEY" > HEXMobile/Feedback.local.xcconfig
fi
xcodegen generate
pins=HEXMobile.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$pins"
cp Package.resolved "$pins/Package.resolved"
xcodebuild -resolvePackageDependencies -project HEXMobile.xcodeproj -scheme HEXMobile \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile
