#!/bin/bash
# Runs a test against each of its mutants: run.sh <mull-runner> <config> <test> [<runner option>...]
set -euo pipefail

runner=$1
export MULL_CONFIG=$PWD/$2
test=$3
shift 3
reports=${TEST_UNDECLARED_OUTPUTS_DIR:-.}
status=0
"$runner" --no-cache --ide-reporter-show-killed --reporters IDE --reporters Elements \
  --report-dir "$reports" --report-name mull "$@" "$test" || status=$?
[[ ! -f $reports/mull.txt ]] || cat "$reports/mull.txt"
exit $status
