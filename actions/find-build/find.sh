#!/usr/bin/env bash
# Finds a build workflow's run and checks for, or waits for, an artifact of it. Writes `run-id` and
# `artifact-exists` to the step's outputs and links the run in the job summary. See action.yml for
# the inputs, passed here as environment variables.
set -euo pipefail

: "${REPOSITORY:?}" "${WORKFLOW:?}"
COMMIT=${COMMIT:-} BRANCH=${BRANCH:-} EVENT=${EVENT:-} STATUS=${STATUS:-} RUN_ID=${RUN_ID:-}
ARTIFACT=${ARTIFACT:-} WAIT=${WAIT:-false}
GITHUB_OUTPUT=${GITHUB_OUTPUT:-/dev/stdout}

if [ -n "$BRANCH" ]; then
  what="the latest $WORKFLOW run on $BRANCH"
  filter=(--branch "$BRANCH")
else
  : "${COMMIT:?Give a commit, a branch or a run id}"
  what="$WORKFLOW run of $COMMIT"
  filter=(--commit "$COMMIT")
fi
if [ -n "$EVENT" ]; then
  filter+=(--event "$EVENT")
  what="$what on $EVENT"
fi
if [ -n "$STATUS" ]; then
  filter+=(--status "$STATUS")
  what="$what with status $STATUS"
fi

run_id=$RUN_ID
if [ -z "$run_id" ]; then
  # Waiting, give the run time to be listed: a push starts the build and a pull request's
  # workflows together.
  tries=1
  if [ "$WAIT" = true ]; then
    tries=12
  fi
  for try in $(seq "$tries"); do
    run_id=$(gh run list --repo "$REPOSITORY" --workflow "$WORKFLOW" "${filter[@]}" \
      --limit 1 --json databaseId --jq '.[0].databaseId // empty')
    if [ -n "$run_id" ] || [ "$try" -eq "$tries" ]; then
      break
    fi
    sleep 10
  done
  if [ -z "$run_id" ]; then
    echo "::error::Found no $what."
    exit 1
  fi
fi
run_url="${GITHUB_SERVER_URL:-https://github.com}/$REPOSITORY/actions/runs/$run_id"
echo "run-id=$run_id" >> "$GITHUB_OUTPUT"

if [ -z "$ARTIFACT" ]; then
  echo "artifact-exists=" >> "$GITHUB_OUTPUT"
  echo "Using $run_url" >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
  exit 0
fi

while true; do
  # Read the status first: an artifact uploaded before the run finished is then found below.
  status=$(gh api "repos/$REPOSITORY/actions/runs/$run_id" --jq .status)
  count=$(gh api "repos/$REPOSITORY/actions/runs/$run_id/artifacts?name=$ARTIFACT" --jq .total_count)
  if [ "$count" -gt 0 ]; then
    echo "artifact-exists=true" >> "$GITHUB_OUTPUT"
    echo "Using $ARTIFACT from $run_url" >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
    exit 0
  fi
  if [ "$WAIT" != true ]; then
    echo "artifact-exists=false" >> "$GITHUB_OUTPUT"
    echo "::notice::Run $run_id has no $ARTIFACT artifact."
    exit 0
  fi
  if [ "$status" = completed ]; then
    echo "::error::Run $run_id finished without uploading $ARTIFACT: $run_url"
    exit 1
  fi
  echo "Waiting for run $run_id to upload $ARTIFACT..."
  sleep 30
done
