#!/bin/sh
set -eu

# What to Test for a fork's own TestFlight build (docs/testflight-fork.md): the message of
# the commit it was built from, as the fork's GitHub workflow writes it. Xcode Cloud reads
# the notes from TestFlight/, beside the project, when it uploads the app it signed for
# TestFlight. Hex's own builds carry none, and a build never fails for want of them.
[ "${CI_TEAM_ID:-5NZ4Q7NXJ4}" != 5NZ4Q7NXJ4 ] || exit 0
[ -d "${CI_APP_STORE_SIGNED_APP_PATH:-}" ] || exit 0
cd "$CI_PRIMARY_REPOSITORY_PATH"
notes=ios/TestFlight/WhatToTest.en-US.txt
mkdir -p ios/TestFlight
if git log -1 --format=%B | python3 .github/testflight/asc.py what-to-test --commit "${CI_COMMIT:-}" > "$notes"; then
  echo "What to Test:"
  cat "$notes"
else
  rm -f "$notes"
  echo "warning: this build has no What to Test" >&2
fi
