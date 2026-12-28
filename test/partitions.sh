#!/usr/bin/env bash
# Runs the whole test suite in parallel: most of it cannot be async, because
# node services are global to a VM, so it is split over several VMs, each with
# a database of its own (secant_service_test1, ...).
#
#   test/partitions.sh [partitions] [mix test options]
#
# The output of a partition is shown when it is done. For some tests only (a
# file, --only, ...) use `mix test`: a partition without any of them fails.
# So does `mix test --failed` afterwards, as the partitions overwrite each
# other's list; the failed tests are listed at the end instead.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

partitions=4
if [[ "${1:-}" =~ ^[0-9]+$ ]]; then partitions=$((10#$1)); shift; fi
(( partitions > 0 )) || { echo "at least one partition is needed" >&2; exit 2; }

for arg in "$@"; do
  case "$arg" in
    --partitions | --partitions=*)
      echo "give the number of partitions as the first argument" >&2; exit 2 ;;
    --only | --only=* | --failed | --stale | test | test/* | ./* | /* | *.exs | *.exs:*)
      echo "$arg selects tests: use mix test" >&2; exit 2 ;;
  esac
done

export MIX_ENV=test
# once, so that they do not wait for each other's build
mix compile || exit 1

# the partitions share the cores
cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)
schedulers=$(( cores / partitions ))
(( schedulers < 2 )) && schedulers=2
export ELIXIR_ERL_OPTIONS="${ELIXIR_ERL_OPTIONS:-} +S $schedulers:$schedulers"

logs=$(mktemp -d) || exit 1
pids=()
trap 'rm -rf "$logs"' EXIT

# shows how far the partitions got
stop() {
  trap - INT TERM
  kill "${pids[@]}" 2>/dev/null
  wait
  tail -n 50 "$logs"/*
  exit "$1"
}
trap 'stop 130' INT
trap 'stop 143' TERM

for (( i = 1; i <= partitions; i++ )); do
  MIX_TEST_PARTITION=$i mix test --partitions "$partitions" "$@" >"$logs/$i" 2>&1 &
  pids+=("$!")
done

failed=()
for (( i = 1; i <= partitions; i++ )); do
  # on GitHub the output of a partition that passed is folded
  if wait "${pids[i - 1]}"; then fold=${GITHUB_ACTIONS:-}; else fold=; failed+=("$i"); fi
  if [[ -n "$fold" ]]; then echo "::group::Partition $i of $partitions"; else echo "== Partition $i of $partitions"; fi
  cat "$logs/$i"
  if [[ -n "$fold" ]]; then echo "::endgroup::"; fi
done

echo
for (( i = 1; i <= partitions; i++ )); do
  grep -E '^(Finished in|Result:)' "$logs/$i" | sed "s/^/partition $i: /"
done
if (( ${#failed[@]} )); then
  echo "Failed partitions: ${failed[*]}" >&2
  grep -hoE '^ +test/[^ ]+\.exs:[0-9]+$' "$logs"/* | sed 's/^ */  mix test /' | sort -u >&2
  exit 1
fi
