#!/usr/bin/env bash
# Writes the findings in $FINDINGS (scan.sh's format) to the job summary as tables, fixable ones
# first. Findings that carry a fix `state` (the image-fix-state action adds one) get a State column.
# A script of its own so that image-fix-state can write the same tables once it knows the states.
set -euo pipefail

total=$(jq length "$FINDINGS")
fixable=$(jq '[.[] | select(.fixed != "")] | length' "$FINDINGS")
types=${PKG_TYPES:-all}
with_state=$(jq 'any(.[]; has("state"))' "$FINDINGS")
{
  echo "### Grype: $SEVERITY vulnerabilities ($types packages)"
  echo
  if [ "$total" -eq 0 ]; then
    echo "None found in:"
    echo
    # shellcheck disable=SC2016 # the backticks are literal Markdown, not command substitution
    grep -v '^[[:space:]]*$' <<< "$TARGETS" | sed 's/^[[:space:]]*/- `/; s/[[:space:]]*$/`/'
  else
    echo "$total found, $fixable with a fix."
    # shellcheck disable=SC2016 # a jq string; the backticks are literal Markdown
    row='"| `\(.target)` | [\(.id)](\(.url)) | \(.severity)\(if .kev == true then " (KEV)" else "" end) | \(.type) | \(.package) | \(.installed) | \(if .fixed == "" then "no fix yet" else .fixed end) |'
    header='| Found in | Vulnerability | Severity | Type | Package | Installed | Fixed in |'
    separator='| --- | --- | --- | --- | --- | --- | --- |'
    if [ "$with_state" = true ]; then
      row+=' \(.state // "") |'
      header+=' State |'
      separator+=' --- |'
    fi
    row+='"'
    if [ "$fixable" -gt 0 ]; then
      echo
      echo "$header"
      echo "$separator"
      jq -r ".[] | select(.fixed != \"\") | $row" "$FINDINGS"
    fi
    # Unfixable ones are mostly the distro's won't-fix entries; listed, but out of the way.
    if [ "$fixable" -lt "$total" ]; then
      echo
      echo "<details><summary>$((total - fixable)) without a fix</summary>"
      echo
      echo "$header"
      echo "$separator"
      jq -r ".[] | select(.fixed == \"\") | $row" "$FINDINGS"
      echo
      echo "</details>"
    fi
  fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
