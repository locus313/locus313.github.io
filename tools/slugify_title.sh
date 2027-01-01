#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 || ! $2 =~ ^[0-9]+$ ]]; then
  printf 'Usage: %s TITLE ISSUE_NUMBER\n' "$0" >&2
  exit 2
fi

title=$1
title=${title//$'\r'/ }
title=${title//$'\n'/ }
issue_number=$2
slug=$(printf '%s' "$title" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')
suffix="-${issue_number}"
limit=$((120 - ${#suffix}))
slug=${slug:0:limit}
slug=${slug%-}
if [[ -z "$slug" ]]; then
  slug=issue
fi

printf '%s%s\n' "$slug" "$suffix"
