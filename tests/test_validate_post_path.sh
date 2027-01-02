#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
helper="$repo_root/tools/validate_post_path.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/_posts"

(
  cd "$tmp/_posts"
  bash "$helper" 2027-01-01-unique-title.md unique-title
  touch 2026-12-31-existing-title.md
  if bash "$helper" 2027-01-01-existing-title.md existing-title; then
    echo 'FAIL: duplicate permalink slug was accepted' >&2
    exit 1
  fi
  if bash "$helper" 2026-12-31-existing-title.md existing-title; then
    echo 'FAIL: an existing post filename was accepted' >&2
    exit 1
  fi
  ln -s 2026-12-31-existing-title.md 2027-01-01-linked-title.md
  if bash "$helper" 2027-01-01-linked-title.md linked-title; then
    echo 'FAIL: a symlink post path was accepted' >&2
    exit 1
  fi
  if bash "$helper" ../outside.md outside; then
    echo 'FAIL: a path containing a directory was accepted' >&2
    exit 1
  fi
)

echo 'PASS: post paths are safe and duplicate permalink slugs are rejected'
