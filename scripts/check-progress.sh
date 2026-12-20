#!/usr/bin/env bash
# Aggregates verification status across Modules 00–09.
set -uo pipefail

LAB_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

printf "\n%-38s %s\n" "MODULE" "STATUS"
printf "%-38s %s\n" "--------------------------------------" "----------"

passed=0
total=0

for mod_dir in "$LAB_ROOT"/modules/[0-9][0-9]-*; do
  mod_name="$(basename "$mod_dir")"
  [[ "$mod_name" == "10-mock-exam" ]] && continue
  if [[ -x "$mod_dir/verify.sh" ]]; then
    total=$((total + 1))
    if "$mod_dir/verify.sh" >/dev/null 2>&1; then
      printf "%-38s \033[0;32mPASS\033[0m\n" "$mod_name"
      passed=$((passed + 1))
    else
      printf "%-38s \033[1;33mINCOMPLETE\033[0m\n" "$mod_name"
    fi
  fi
done

printf "\nCompleted: %d / %d modules\n\n" "$passed" "$total"
