#!/usr/bin/env bash
# Follows the Xcode Cloud build of the pushed HEAD until it is installable from TestFlight.
set -uo pipefail
cd "$(dirname "$0")"
APP=6847118769
GROUP=91fad0a7-0bb0-4188-a82a-0b7b6bfd6dbe
PRODUCT=9286bc7c-9286-466c-ba65-cc4fa500f8ef
WORKFLOW=ADB7A47D-1E81-4026-9B6A-0F54EE28B441
MAIN_REF=36fdbdb4-ad24-4136-b23a-a072a6269844
COMMIT=$(git rev-parse HEAD)

get() { python3 asc.py GET "$1" | tail -n +2; }

find_run() {
  get "/v1/ciProducts/$PRODUCT/buildRuns?limit=50" |
    jq -r --arg c "$COMMIT" '[.data[]? | select(.attributes.sourceCommit.commitSha == $c)] | max_by(.attributes.number) | .id // empty'
}

start_run() {
  python3 asc.py POST /v1/ciBuildRuns "{\"data\":{\"type\":\"ciBuildRuns\",\"attributes\":{\"clean\":false},\"relationships\":{\"workflow\":{\"data\":{\"type\":\"ciWorkflows\",\"id\":\"$WORKFLOW\"}},\"sourceBranchOrTag\":{\"data\":{\"type\":\"scmGitReferences\",\"id\":\"$MAIN_REF\"}}}}}" |
    tail -n +2 | jq -r '.data.id // empty'
}

run=""
for _ in $(seq 1 9); do
  run=$(find_run)
  [ -n "$run" ] && break
  sleep 10
done
if [ -z "$run" ]; then
  echo "push did not start a build; starting one"
  run=$(start_run)
fi
[ -z "$run" ] && { echo "could not start a build"; exit 1; }

while :; do
  state=$(get "/v1/ciBuildRuns/$run" | jq -r '.data.attributes | "\(.number) \(.executionProgress) \(.completionStatus)"')
  case "$state" in *COMPLETE*) break ;; esac
  sleep 20
done
echo "$(date +%T) run $state"
number=${state%% *}
if [[ $state != *SUCCEEDED ]]; then
  action=$(get "/v1/ciBuildRuns/$run/actions" | jq -r '.data[0].id')
  get "/v1/ciBuildActions/$action/issues" | jq -c '.data[].attributes | select(.issueType == "ERROR") | {message, file: .fileSource.path, line: .fileSource.lineNumber}'
  exit 1
fi

for _ in $(seq 1 60); do
  build=$(get "/v1/builds?filter[app]=$APP&filter[version]=$number" | jq -r '.data[0] | select(.attributes.processingState == "VALID") | .id')
  [ -n "$build" ] && break
  sleep 20
done
[ -z "$build" ] && { echo "build $number was not processed in time"; exit 1; }

for _ in $(seq 1 6); do
  status=$(python3 asc.py POST "/v1/betaGroups/$GROUP/relationships/builds" "{\"data\":[{\"type\":\"builds\",\"id\":\"$build\"}]}" | head -1)
  [ "$status" = 204 ] && break
  sleep 20
done
echo "build $number: $(get "/v1/builds/$build?include=buildBetaDetail" | jq -r '.included[0].attributes.internalBuildState')"
[ "$status" = 204 ]
