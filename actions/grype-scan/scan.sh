#!/usr/bin/env bash
# Scans each target in $TARGETS, writes the combined findings to a JSON file (the `findings`
# output), a table of them to the job summary (unless $SUMMARY is false), and fails according to
# $FAIL_ON.
set -euo pipefail

# A directory of its own for each run, so a second scan in the same job (e.g. scheduled-image-scan's
# scan of the newest images) doesn't overwrite the first one's findings.
mkdir -p "${RUNNER_TEMP:-/tmp}"
out=$(mktemp -d "${RUNNER_TEMP:-/tmp}/grype-scan.XXXXXX")
findings="$out/findings.json"
echo '[]' > "$findings"

config_args=()
[ -f "$CONFIG" ] && config_args=(--config "$CONFIG")
[ -n "${PLATFORM:-}" ] && config_args+=(--platform "$PLATFORM")

# $CACHE_DIR holds the findings of an earlier scan with the same key (see key.sh), if it was
# restored, and is where this scan's findings go to be cached.
cached="${CACHE_DIR:+$CACHE_DIR/findings.json}"
if [ -n "$cached" ] && [ -f "$cached" ]; then
  echo "Reusing the findings of an earlier scan of the same packages with the same database"
  cp "$cached" "$findings"
  TARGETS=""
fi

while IFS= read -r target; do
  target=$(echo "$target" | xargs)  # trims surrounding whitespace
  [ -z "$target" ] && continue
  echo "::group::Scanning $target"
  report="$out/report.json"
  # --by-cve: report CVE IDs where the advisory has one (rather than e.g. a GHSA ID), so other
  # scanners' findings and the issues opened from them line up.
  grype "$target" --by-cve --quiet --output json --file "$report" ${config_args[@]+"${config_args[@]}"}
  # The target as shown in summaries and issues, without Grype's scheme prefix.
  label=$(sed -E 's/^(sbom|registry|docker|oci-archive|docker-archive|dir|file):(\/\/)?//' <<< "$target")
  jq --arg target "$label" --arg types "$PKG_TYPES" --arg severity "$SEVERITY" '
    ($types | split(",") | map(select(. != ""))) as $types
    | ($severity | ascii_upcase | split(",")) as $severities
    | [.matches[]
        | select(($types | length) == 0 or (.artifact.type | IN($types[])))
        | select(.vulnerability.severity | ascii_upcase | IN($severities[]))
        | {
            id: .vulnerability.id,
            severity: (.vulnerability.severity | ascii_upcase),
            title: ((.vulnerability.description // ([.relatedVulnerabilities[]?.description | select(. != null)][0]) // "")
              | split("\n")[0] | .[0:200]),
            url: (.vulnerability.dataSource // ""),
            target: $target,
            package: .artifact.name,
            installed: .artifact.version,
            type: .artifact.type,
            fixed: (if .vulnerability.fix.state == "fixed" then (.vulnerability.fix.versions | join(", ")) else "" end),
            # Whether it is on the CISA Known Exploited Vulnerabilities catalog, which the Grype database
            # includes. The related records count too, in case the entry is on an alias of the reported ID.
            kev: ([.vulnerability.knownExploited[]?, .relatedVulnerabilities[]?.knownExploited[]?] | length > 0)
          }]
    | unique' "$report" > "$out/target.json"
  jq -s 'add' "$findings" "$out/target.json" > "$out/combined.json"
  mv "$out/combined.json" "$findings"
  jq -r '.[] | [.id, .severity, .type, .package, .installed, (if .fixed == "" then "no fix" else .fixed end)] | @tsv' \
    "$out/target.json" | column -t -s $'\t' || true
  echo "::endgroup::"
done <<< "$TARGETS"

echo "findings=$findings" >> "$GITHUB_OUTPUT"
# Before failing on the findings below, so failing scans get cached too.
if [ -n "$cached" ] && [ ! -f "$cached" ]; then
  mkdir -p "$CACHE_DIR"
  cp "$findings" "$cached"
  echo "cache=save" >> "$GITHUB_OUTPUT"
fi

total=$(jq length "$findings")
fixable=$(jq '[.[] | select(.fixed != "")] | length' "$findings")
if [ "${SUMMARY:-true}" = true ]; then
  FINDINGS="$findings" "$(dirname "$0")/summary.sh"
fi

case "$FAIL_ON" in
  none)
    # An annotation, so it shows on the run's (and a PR's) checks rather than only in the log. Not
    # without the summary it points to: a caller that reports the findings itself warns itself.
    if [ "$fixable" -gt 0 ] && [ "${SUMMARY:-true}" = true ]; then
      echo "::warning::$fixable $SEVERITY vulnerabilities have a fix available; see the job summary."
    fi
    ;;
  any)
    if [ "$total" -gt 0 ]; then
      echo "::error::$total $SEVERITY vulnerabilities found; see the job summary."
      exit 1
    fi
    ;;
  fixable)
    if [ "$fixable" -gt 0 ]; then
      echo "::error::$fixable $SEVERITY vulnerabilities have a fix available; see the job summary. Update the affected packages (often by rebuilding on a newer base image), or, if one can't apply here, add an ignore rule with the reason to $CONFIG."
      exit 1
    fi
    ;;
  *) echo "::error::Unknown fail-on value: $FAIL_ON"; exit 1 ;;
esac
