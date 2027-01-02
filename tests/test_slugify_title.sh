#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
script="$repo_root/tools/slugify_title.sh"

assert_slug() {
  local input="$1" issue="$2" expected="$3" actual
  actual=$(bash "$script" "$input" "$issue")
  if [[ "$actual" != "$expected" ]]; then
    printf 'FAIL: slug for %q: expected %q, got %q\n' "$input" "$expected" "$actual" >&2
    exit 1
  fi
}

assert_slug 'Proxmox: Create an LXC container!' 42 'proxmox-create-an-lxc-container-42'
assert_slug '../../etc/passwd' 7 'etc-passwd-7'
assert_slug "$(printf 'title\nsecond line')" 13 'title-second-line-13'
assert_slug '日本語' 9 'issue-9'

long_title=$(printf 'A%.0s' {1..160})
slug=$(bash "$script" "$long_title" 12)
if [[ ${#slug} -ne 120 || "$slug" != "${slug,,}" ]]; then
  printf 'FAIL: long title slug should be lowercase and at most 120 characters\n' >&2
  exit 1
fi

echo 'PASS: title slugs are path-safe, bounded, and have an empty-title fallback'
