#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  printf 'Usage: %s POST_FILENAME POST_SLUG\n' "$0" >&2
  exit 2
fi

post_file=$1
post_slug=$2
if [[ "$post_file" == */* || ! "$post_file" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-[a-z0-9]+(-[a-z0-9]+)*[.]md$ ]]; then
  printf 'ERROR: unsafe or invalid post filename: %s\n' "$post_file" >&2
  exit 1
fi
if [[ ! "$post_slug" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
  printf 'ERROR: unsafe or invalid post slug: %s\n' "$post_slug" >&2
  exit 1
fi

post_file_slug=${post_file#??????????-}
post_file_slug=${post_file_slug%.md}
if [[ "$post_file_slug" != "$post_slug" ]]; then
  printf 'ERROR: post filename and permalink slug do not match\n' >&2
  exit 1
fi
if [[ -e "$post_file" || -L "$post_file" ]]; then
  printf 'ERROR: post file already exists: %s\n' "$post_file" >&2
  exit 1
fi

for existing_post in *.md; do
  [[ -f "$existing_post" ]] || continue
  if [[ "$existing_post" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}-(.+)[.]md$ ]]; then
    existing_slug=${BASH_REMATCH[1]}
    if [[ "$existing_slug" == "$post_slug" ]]; then
      printf 'ERROR: permalink slug already exists in %s\n' "$existing_post" >&2
      exit 1
    fi
  fi
done
