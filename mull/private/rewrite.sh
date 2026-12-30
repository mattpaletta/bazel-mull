#!/bin/bash
# Finds the mutants of C++ sources with mull-instrument and writes them into copies of the sources
# with mull-rewriter. Called by the mutated_library rule in defs.bzl.
#
# rewrite.sh <output dir> [<source>...] -- [<compiler flag>...]
# Tools come from the environment: CLANG, INSTRUMENT, REWRITER, RUNNER, RESOURCE_HEADER.
set -euo pipefail

out=$1
shift
sources=()
while [[ $1 != -- ]]; do
  sources+=("$1")
  shift
done
shift

# The parent of include/, a header Clang ships with is passed to find it.
resource_dir=$(dirname "$(dirname "$RESOURCE_HEADER")")
flags=("-resource-dir=$PWD/$resource_dir" "$@")
if [[ $(uname) == Darwin ]]; then
  sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
  # Clang from nix adds its own libc++, which does not work with this SDK.
  flags+=(-isysroot "$sdk" -nostdinc++ -isystem "$sdk/usr/include/c++/v1")
fi

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

json() { printf '%s' "$1" | sed 's/[\\"]/\\&/g; s/^/"/; s/$/"/'; }

separator=
echo '[' > "$work/compile_commands.json"
for i in "${!sources[@]}"; do
  source=${sources[$i]}
  base=$work/$i
  # Mull locates the mutants by debug info, and parses the source again with the recorded flags.
  "$CLANG" "${flags[@]}" -O0 -g -grecord-command-line -emit-llvm -c "$source" -o "$base.bc"
  "$INSTRUMENT" "$base.bc" -o "$base.mutated.bc"
  "$CLANG" -Qunused-arguments -Wno-override-module -c "$base.mutated.bc" -o "$base.o"
  # Only reads the mutants of the object file, the test program is not used.
  "$RUNNER" --dry-run --allow-surviving --no-cache --test-program /usr/bin/true \
    --reporters SQLite --report-dir "$work" --report-name report "$base.o"

  printf '%s{"directory": %s, "file": %s, "arguments": [' \
    "$separator" "$(json "$PWD")" "$(json "$source")" >> "$work/compile_commands.json"
  for argument in "$PWD/$CLANG" "${flags[@]}" -c; do
    printf '%s, ' "$(json "$argument")" >> "$work/compile_commands.json"
  done
  printf '%s]}' "$(json "$source")" >> "$work/compile_commands.json"
  separator=,
done
echo ']' >> "$work/compile_commands.json"

"$REWRITER" --report "$work/report.sqlite" -p "$work" --root / --output-dir "$work/rewritten"

# The rewriter writes only the files with mutants, at their real path.
for source in "${sources[@]}"; do
  rewritten=$work/rewritten$(realpath "$source")
  mkdir -p "$(dirname "$out/$source")"
  if [[ -f $rewritten ]]; then
    cp "$rewritten" "$out/$source"
    rm "$rewritten"
  else
    cp "$source" "$out/$source"
  fi
done
if [[ -d $work/rewritten ]]; then
  find "$work/rewritten" -type f | sed "s|^$work/rewritten|Not tested, mutants in a header: |"
fi
