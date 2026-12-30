#!/usr/bin/env bash
# Prints the AIRAC cycle whose release should be generated now, or nothing.
#
# In order of preference:
#   1. the cycle that takes effect tomorrow, if it has no release
#   2. the cycle in effect, if it has no release
#   3. either of them, if its release has gaps and is no more than a week into its cycle
#
# Needs GH_TOKEN and GH_REPO. TODAY overrides the date.
# shellcheck disable=SC2310 # Predicates report failure as false.
set -euo pipefail
shopt -s inherit_errexit

# The effective date of an AIRAC cycle; cycles are 28 days apart.
readonly AIRAC_DATUM=2020-12-03
readonly CYCLE_DAYS=28
readonly GAP_RETRY_DAYS=7

day_number() { echo $(($(date -u -d "$1" +%s) / 86400)); }
is_released() { gh release view "$1" >/dev/null 2>&1; }

# A release without a list of gaps counts as complete.
has_gaps() {
  local gaps
  gaps="$(gh release download "$1" --pattern "$1.gaps.json" --output - 2>/dev/null)" || return 1
  [[ "$(jq length <<<"$gaps")" -gt 0 ]]
}

today="${TODAY:-$(date -u +%F)}"
days_into_cycle=$((($(day_number "$today") - $(day_number "$AIRAC_DATUM")) % CYCLE_DAYS))
current="$(date -u -d "$today - $days_into_cycle days" +%F)"

candidates=("$current")
if ((days_into_cycle == CYCLE_DAYS - 1)); then
  candidates=("$(date -u -d "$today + 1 day" +%F)" "$current")
fi

for cycle in "${candidates[@]}"; do
  if ! is_released "$cycle"; then
    echo "$cycle"
    exit
  fi
done

for cycle in "${candidates[@]}"; do
  if (($(day_number "$today") - $(day_number "$cycle") <= GAP_RETRY_DAYS)) && has_gaps "$cycle"; then
    echo "$cycle"
    exit
  fi
done
