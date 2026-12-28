#!/usr/bin/env bash
# Runs the test suite in parallel: most of it cannot be async, because node
# services are global to a VM, so it is split over several VMs, each with a
# database of its own (secant_service_test1, ...).
#
#   test/partitions.sh [partitions] [mix test options]
#
# The output of a partition is shown when it is done.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

partitions=4
if [[ "${1:-}" =~ ^[1-9][0-9]*$ ]]; then partitions=$1; shift; fi

export MIX_ENV=test
# the partitions share the cores
schedulers=$(( $(nproc) / partitions ))
(( schedulers < 2 )) && schedulers=2
export ELIXIR_ERL_OPTIONS="${ELIXIR_ERL_OPTIONS:-} +S $schedulers:$schedulers"

# once, so that they do not wait for each other's build
mix compile || exit 1

logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
trap 'kill $(jobs -p) 2>/dev/null; exit 130' INT TERM

for i in $(seq "$partitions"); do
  MIX_TEST_PARTITION=$i mix test --partitions "$partitions" "$@" >"$logs/$i" 2>&1 &
  pids[i]=$!
done

failed=()
for i in $(seq "$partitions"); do
  wait "${pids[i]}" || failed+=("$i")
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::group::Partition $i of $partitions" || echo "== Partition $i of $partitions"
  cat "$logs/$i"
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::endgroup::"
done

echo
grep -H -E '^(Finished in|Result:)' "$logs"/* | sed "s|^$logs/|partition |"
if (( ${#failed[@]} )); then
  echo "Failed partitions: ${failed[*]}" >&2
  exit 1
fi
