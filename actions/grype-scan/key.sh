#!/usr/bin/env bash
# Prints the cache key of this scan's findings to $GITHUB_OUTPUT as `key`, or an empty key when the
# findings can't be reused. A scan of the same packages with the same database, Grype, config and
# filters finds the same, so a hit lets the action skip unpacking the database, which is most of the
# scan's time. The database changes about daily, so findings are reused for a day at most.
#
# Only SBOM targets are cached: an image tag can point at a new image without the target changing.
#
# The SBOM's own packages are left out of the key: they're the code being scanned, and their
# versions and references name the commit, so the key would change with every commit. A package is
# left out when every reference it has points at $REPOSITORY (an ESP-IDF SBOM lists the project and
# its own components that way). The document's name, namespace and creation time change with every
# build too, and Grype doesn't match on them.
set -euo pipefail

key_input=$(mktemp)
trap 'rm -f "$key_input"' EXIT

{
  echo "grype $(grype version -o json | jq -r .version)"
  echo "db $DB"
  echo "pkg-types $PKG_TYPES"
  echo "severity $SEVERITY"
  echo "platform ${PLATFORM:-}"
  if [ -f "$CONFIG" ]; then
    echo "config $(sha256sum < "$CONFIG" | cut -d' ' -f1)"
  fi
} > "$key_input"

while IFS= read -r target; do
  target=$(echo "$target" | xargs)  # trims surrounding whitespace
  [ -z "$target" ] && continue
  if [[ "$target" != sbom:* ]]; then
    echo "Not caching the findings: $target isn't an SBOM"
    echo "key=" >> "$GITHUB_OUTPUT"
    exit 0
  fi
  file=${target#sbom:}
  # SPDX and CycloneDX JSON reduced to what Grype matches on; any other format as it is.
  packages=$(jq -c --arg repo "${REPOSITORY:-}" '
    ($repo | gsub("\\."; "\\.")) as $pattern
    | def own: $pattern != "" and test("github(\\.com)?[:/]" + $pattern + "([@#/]|$)"; "i");
    if .spdxVersion then
      [.packages[]
        | {name, version: .versionInfo, refs: ([.externalRefs[]?.referenceLocator] | sort)}
        | select((.refs | length) == 0 or (.refs | all(own) | not))]
    elif .bomFormat == "CycloneDX" then
      [.. | objects | select(has("bom-ref") and has("name"))
        | {name, version, type, purl, cpe, group}
        | select(([.purl, .cpe] | map(select(. != null)) | length) == 0
            or ([.purl, .cpe] | map(select(. != null)) | all(own) | not))]
    else error("unknown format") end
    | sort_by(.name, .version)' "$file" 2>/dev/null) || packages="file $(sha256sum < "$file" | cut -d' ' -f1)"
  echo "target $target $(sha256sum <<< "$packages" | cut -d' ' -f1)" >> "$key_input"
done <<< "$TARGETS"

echo "key=grype-findings-$(sha256sum < "$key_input" | cut -d' ' -f1)" >> "$GITHUB_OUTPUT"
