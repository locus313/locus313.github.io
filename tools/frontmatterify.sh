#!/usr/bin/env bash
# Convert a top-level Markdown heading into YAML frontmatter while preserving
# the issue's Markdown body, including GitHub-hosted image URLs.
#
# Example:
#   $ printf '# foo bar\nbaz\n' | ./frontmatterify.sh
#   ---
#   title: 'foo bar'
#   layout: post
#   categories: [uncategorized]
#   ---
#   baz

set -euo pipefail
if (($# > 2)); then
    printf 'Usage: %s [POST_TITLE [POST_SLUG]]\n' "$0" >&2
    exit 2
fi
has_title_override=false
post_title=${1-}
post_slug=${2-}
if (($# >= 1)); then
    has_title_override=true
fi
if [[ -n "$post_slug" && ! "$post_slug" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
    printf 'ERROR: post slug is unsafe or invalid\n' >&2
    exit 1
fi

read_line() {
    line=''
    if IFS= read -r line; then
        return 0
    fi
    if [[ -n "$line" ]]; then
        return 0
    fi
    return 1
}

header_found=false
# Frontmatter must be first; otherwise a top-level heading must precede text.
while read_line; do
    match_line=${line%$'\r'}
    if [[ "$match_line" =~ ^#[[:space:]]+(.*)$ ]]; then
        heading_title="${BASH_REMATCH[1]}"
        if [[ "$heading_title" =~ ^#+[[:space:]]*$ ]]; then
            heading_title=''
        else
            heading_title=$(printf '%s' "$heading_title" | sed -E 's/[[:space:]]+#+[[:space:]]*$//')
            heading_title="${heading_title#"${heading_title%%[![:space:]]*}"}"
            heading_title="${heading_title%"${heading_title##*[![:space:]]}"}"
        fi
        if [[ -z "$heading_title" ]]; then
            printf '%s\n' 'ERROR: title heading is empty' >&2
            exit 1
        fi
        if [[ "$has_title_override" != true ]]; then
            title=$heading_title
        else
            title=$post_title
        fi
        title=${title//$'\r'/ }
        title=${title//$'\n'/ }
        title="${title#"${title%%[![:space:]]*}"}"
        title="${title%"${title##*[![:space:]]}"}"
        if [[ -z "$title" ]]; then
            printf 'ERROR: title heading is empty\n' >&2
            exit 1
        fi
        title=$(printf '%s' "$title" | sed "s/'/''/g")
        printf '%s\n' '---'
        printf "title: '%s'\n" "$title"
        if [[ -n "$post_slug" ]]; then
            printf 'permalink: /posts/%s/\n' "$post_slug"
        fi
        printf '%s\n' 'layout: post' 'categories: [uncategorized]' '---'
        header_found=true
        break
    elif [[ "$match_line" == '---' || "$match_line" == '+++' ]]; then
        printf 'ERROR: issue body must not supply frontmatter; start with a title heading\n' >&2
        exit 1
    elif [[ "$match_line" =~ [^[:space:]] ]]; then
        printf 'ERROR: expected frontmatter or a top-level heading before body text\n' >&2
        exit 1
    fi
done

if [[ "$header_found" != true ]]; then
    printf 'ERROR: expected frontmatter or a top-level heading\n' >&2
    exit 1
fi

cat
