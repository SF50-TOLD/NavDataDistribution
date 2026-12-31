#!/usr/bin/env bash
# Generates a cycle's database and publishes it as a release.
#
# Usage: publish-cycle.sh YYYY-MM-DD
#
# A release that exists is replaced only if the new database has fewer gaps, or if REPLACE is
# "true". Needs GH_TOKEN.
# shellcheck disable=SC2310 # Predicates report failure as false.
set -euo pipefail
shopt -s inherit_errexit

readonly cycle="$1"
readonly out=out
readonly gaps_file="$out/$cycle.gaps.json"
readonly issue_title="Nav data is incomplete"

previous_release() {
  gh release list --limit 100 --exclude-drafts --json tagName \
    --jq "[.[].tagName | select(test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}$\") and . < \"$cycle\")] | max // empty"
}

generate() {
  local arguments=(--cycle "$cycle" --output "$out") previous
  previous="$(previous_release)"
  if [[ -n "$previous" ]]; then
    gh release download "$previous" --pattern "$previous.plist.lzma" --dir previous --clobber
    arguments+=(--previous "previous/$previous.plist.lzma")
  fi
  rm -rf "$out"
  swift run -c release nav-data-generator "${arguments[@]}"
}

notes() {
  echo "Automated nav-data release for AIRAC cycle $cycle."
  jq -r 'if length > 0 then "\nKnown gaps:\n", (.[] | "- " + .) else empty end' "$gaps_file"
}

published_gap_count() {
  gh release download "$cycle" --pattern "$cycle.gaps.json" --output - 2>/dev/null | jq length ||
    echo 0
}

should_publish() {
  [[ "${REPLACE:-false}" == true ]] ||
    ! gh release view "$cycle" >/dev/null 2>&1 ||
    (($(jq length "$gaps_file") < $(published_gap_count)))
}

publish() {
  if ! gh release view "$cycle" >/dev/null 2>&1; then
    gh release create "$cycle" "$out/$cycle.plist.lzma" "$gaps_file" \
      --title "Nav Data $cycle" --notes "$(notes)"
  else
    gh release upload "$cycle" "$out/$cycle.plist.lzma" "$gaps_file" --clobber
    gh release edit "$cycle" --notes "$(notes)"
  fi
}

# Keeps one issue open while the published database has gaps.
report_gaps() {
  local issue
  issue="$(gh issue list --state open --search "\"$issue_title\" in:title" \
    --json number,title --jq "[.[] | select(.title == \"$issue_title\")][0].number // empty")"

  if [[ "$(jq length "$gaps_file")" -eq 0 ]]; then
    if [[ -n "$issue" ]]; then
      gh issue close "$issue" --comment "The release for cycle $cycle is complete."
    fi
  elif [[ -n "$issue" ]]; then
    gh issue edit "$issue" --body "$(notes)"
  else
    gh issue create --title "$issue_title" --body "$(notes)"
  fi
}

generate
if should_publish; then
  publish
  report_gaps
else
  echo "The new database has as many gaps as the published release of $cycle; keeping the release."
fi
