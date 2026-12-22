#!/usr/bin/env bash
# runs the real nightly-publish.sh against this repository with dummy files
set -euo pipefail
R=$GITHUB_REPOSITORY
[ -z "$(gh release list -R "$R" --json tagName --jq '.[]|select(.tagName|startswith("nightly"))')" ]
! gh api "repos/$R/git/ref/tags/nightly" > /dev/null 2>&1
touch mine
sed -i -e 's/^Unsigned test builds of commit/AUTOMATED TEST with dummy files, NOT Darling. Commit/' -e 's/--title "Nightly/--title "TEST, not Darling:/' nightly-publish.sh
grep -c 'NOT Darling\|TEST, not Darling' nightly-publish.sh | grep -qx 2
export DATE; DATE=$(date -u +%Y%m%d); first=07d05ccd33ecdeabd2cdd0d9dd46b750ee58a817 second=$(git rev-parse HEAD) gone=2856004016ae35f6fb5b798b47b55f43af6232d3
files() { rm -rf "$1"; mkdir "$1"; for f in ubuntu-26.04-x86_64 debian-13-arm64 arch-x86_64; do echo "dummy $1 $f" > "$1/darling-$f.tar"; done; }
pause() { sleep 45; } # the nights are a day apart, and the release list lags
state() { # <expected commit> <expected dummy set>
  gh api "repos/$R/releases/tags/nightly" --jq '"public release \(.id): draft=\(.draft) prerelease=\(.prerelease) assets=\(.assets|length) title=\(.name)"'
  gh api "repos/$R/releases/tags/nightly" --jq '.draft==false and .prerelease==true and (.assets|length)==4' | grep -qx true
  [ "$(gh api "repos/$R/git/ref/tags/nightly" --jq .object.sha)" = "$1" ] || { echo "tag is not at $1"; return 1; }
  local i got ids
  for i in 1 2 3 4 5 6 7 8; do
    rm -rf get; mkdir get
    got=$(cd get; for f in SHA256SUMS darling-ubuntu-26.04-x86_64.tar darling-debian-13-arm64.tar darling-arch-x86_64.tar; do curl -fsSL -O "https://github.com/$R/releases/download/nightly/$f"; done; sha256sum --quiet -c SHA256SUMS && cat ./*.tar | cut -d' ' -f2 | sort | uniq -c | paste -sd' ') || got="download or checksum failed"
    ids=$(gh api --paginate "repos/$R/releases" --jq '.[]|select(.tag_name|startswith("nightly"))|"\(.id):\(.tag_name):draft=\(.draft)"' | paste -sd' ')
    echo "  try $i: files [$got] releases [$ids]"
    [ "$(echo $got)" = "3 $2" ] && [ "$(wc -w <<<"$ids")" = 1 ] && return 0
    sleep 10
  done
  return 1
}
echo "=== first publish, no tag yet"; files one; GITHUB_SHA=$first GITHUB_RUN_ID=100 bash nightly-publish.sh one; state "$first" one
pause; echo "=== second publish, other commit with other workflow files"; files two; GITHUB_SHA=$second GITHUB_RUN_ID=200 bash nightly-publish.sh two; state "$second" two
pause; echo "=== older run must not replace it"; files three; GITHUB_SHA=$first GITHUB_RUN_ID=150 bash nightly-publish.sh three; state "$second" two
pause; echo "=== stopped after hiding the release, then a night with nothing"
id=$(gh api "repos/$R/releases/tags/nightly" --jq .id); gh api -X PATCH "repos/$R/releases/$id" -f tag_name=nightly-old -F draft=true > /dev/null
if gh api "repos/$R/releases/tags/nightly" > /dev/null 2>&1; then echo "still public"; exit 1; fi
if GITHUB_SHA=$first GITHUB_RUN_ID=300 bash nightly-publish.sh none; then echo "should have failed"; exit 1; fi
state "$second" two
pause; echo "=== a commit whose workflow file is on no branch any more: new files, old tag, a warning"
files four; GITHUB_SHA=$gone GITHUB_RUN_ID=400 bash nightly-publish.sh four | tee last.log; grep -q '^::warning::' last.log; state "$second" four
pause; echo "=== the next publish moves the tag again"; files five; GITHUB_SHA=$first GITHUB_RUN_ID=500 bash nightly-publish.sh five; state "$first" five
echo "ALL PASSED"
