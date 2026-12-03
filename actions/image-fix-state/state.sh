#!/usr/bin/env bash
# Gives each finding in $FINDINGS a fix `state`, following the plan from plan.sh ($PLAN):
#
# - `fix-published`: a third-party image's finding that the newest image under its tag
#   ($NEWEST_FINDINGS) no longer has, so updating the image fixes it.
# - `rebuilding`: a fixable finding in one of our images, when $REBUILD_WORKFLOW is set; the
#   workflow's `rebuild` job dispatches it.
# - `upstream-pending`: everything else, waiting for a fix to be published.
#
# Writes the findings with their states to a new file (the `findings` output), whether to dispatch
# the rebuild (the `rebuild` output), and the findings to the job summary.
set -euo pipefail

mkdir -p "${RUNNER_TEMP:-/tmp}"
out=$(mktemp "${RUNNER_TEMP:-/tmp}/image-fix-state-findings.XXXXXX")
# Empty when there was no newest image to scan, and the scan was skipped. Then nothing is compared:
# a finding missing from findings that were never made doesn't mean a fix.
newest=${NEWEST_FINDINGS:-}
compared=true
if [ -z "$newest" ]; then
  compared=false
  newest=$(mktemp "${RUNNER_TEMP:-/tmp}/image-fix-state-newest.XXXXXX")
  echo '[]' > "$newest"
fi

jq --slurpfile plan "$PLAN" --slurpfile newest "$newest" --arg rebuild "${REBUILD_WORKFLOW:-}" \
  --argjson compared "$compared" '
  ($plan[0] | map({key: .target, value: .}) | from_entries) as $plan
  | $newest[0] as $newest
  | map(
      . as $finding
      | ($plan[$finding.target] // {}) as $image
      | .state = (
          if $image.own == true then
            if $rebuild != "" and $finding.fixed != "" then "rebuilding" else "upstream-pending" end
          elif $compared and $image.newest != null then
            if any($newest[]; .target == $image.newest and .id == $finding.id and .package == $finding.package)
            then "upstream-pending" else "fix-published" end
          else "upstream-pending" end))' "$FINDINGS" > "$out"

echo "findings=$out" >> "$GITHUB_OUTPUT"
echo "rebuild=$(jq 'any(.[]; .state == "rebuilding")' "$out")" >> "$GITHUB_OUTPUT"

# grype-scan's own tables, now with the states. The whole repo is checked out for an action, so its
# sibling action's script is there, at the same commit.
FINDINGS="$out" "$(dirname "$0")/../grype-scan/summary.sh"

# The annotation grype-scan makes with `fail-on: none`, which leaves it to whoever writes the summary.
fixable=$(jq '[.[] | select(.fixed != "")] | length' "$out")
if [ "$fixable" -gt 0 ]; then
  echo "::warning::$fixable $SEVERITY vulnerabilities have a fix available; see the job summary."
fi
