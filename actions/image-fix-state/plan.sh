#!/usr/bin/env bash
# Sorts the images in $IMAGES into ours (by the prefixes in $OWN_IMAGES) and third-party ones, and
# for each third-party image pinned by digest under a tag (`name:tag@sha256:...`), names the newest
# image under that tag (`name:tag`) to compare it with. Writes the plan as JSON (the `plan` output)
# and the newest images to scan as Grype targets (the `newest` output).
set -euo pipefail

# Images under the caller's own ghcr.io namespace are ours by default; GitHub owner names may have
# capitals, while image names never do.
own_images=${OWN_IMAGES:-ghcr.io/${OWNER:?}/}

mkdir -p "${RUNNER_TEMP:-/tmp}"
plan=$(mktemp "${RUNNER_TEMP:-/tmp}/image-fix-state-plan.XXXXXX")
jq -n --arg images "$IMAGES" --arg own "$own_images" '
  def trim: sub("^\\s+"; "") | sub("\\s+$"; "");
  ($own | split("\n") | map(trim | ascii_downcase | select(. != ""))) as $prefixes
  | [$images | split("\n")[] | trim | select(. != "")
      | . as $target
      | ($target | ascii_downcase) as $lower
      | ($target | sub("@sha256:[0-9a-f]+$"; "")) as $named
      | any($prefixes[]; . as $prefix | $lower | startswith($prefix)) as $own
      | {
          target: $target,
          own: $own,
          # Without a digest, the tag is what runs, so there is nothing newer to compare with; without
          # a tag (`name@sha256:...` only), there is no telling which newer image would replace it.
          # A port in the registry host (`host:5000/name`) is not a tag: a tag has no slash after it.
          newest: (if ($own | not) and $named != $target and ($named | test(":[^:/]+$")) then $named else null end)
        }]' > "$plan"

echo "plan=$plan" >> "$GITHUB_OUTPUT"
{
  echo 'newest<<EOF'
  jq -r '[.[].newest | select(. != null)] | unique[] | "registry:\(.)"' "$plan"
  echo EOF
} >> "$GITHUB_OUTPUT"
jq -r '.[] | "\(.target): \(if .own then "ours" elif .newest then "third-party, compared with \(.newest)" else "third-party, nothing to compare with" end)"' "$plan"
