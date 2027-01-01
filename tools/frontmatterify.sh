#!/usr/bin/env bash
# Convert a top-level Markdown heading into YAML frontmatter and localize
# bounded raster images uploaded to GitHub Issues.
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
script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if (($# > 1)); then
    printf 'Usage: %s [POST_TITLE]\n' "$0" >&2
    exit 2
fi
has_title_override=false
post_title=${1-}
if (($# == 1)); then
    has_title_override=true
fi

read_line() {
    line=''
    if IFS= read -r line; then
        line_ending=$'\n'
        return 0
    fi
    if [[ -n "$line" ]]; then
        line_ending=''
        return 0
    fi
    return 1
}

header_found=false
# Frontmatter must be first; otherwise a top-level heading must precede text.
while read_line; do
    match_line=${line%$'\r'}
    if [[ "$match_line" =~ ^#([^#]{1}.*) ]]; then
        if [[ "$has_title_override" != true ]]; then
            title="${BASH_REMATCH[1]}"
            title="${title#"${title%%[![:space:]]*}"}"
            title="${title%"${title##*[![:space:]]}"}"
        else
            title=$post_title
        fi
        title=${title//$'\r'/ }
        title=${title//$'\n'/ }
        if [[ -z "$title" ]]; then
            printf 'ERROR: title heading is empty\n' >&2
            exit 1
        fi
        title=$(printf '%s' "$title" | sed "s/'/''/g")
        printf '%s\n' '---'
        printf "title: '%s'\n" "$title"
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

# Process body images one at a time so ordinary links remain untouched.
image_re='!\[([^]]*)\]\(https://([^)]*)\)'
while read_line; do
    match_line=${line%$'\r'}
    while [[ "$match_line" =~ $image_re ]]; do
        image_match=${BASH_REMATCH[0]}
        image_alt=${BASH_REMATCH[1]}
        url="https://${BASH_REMATCH[2]}"
        if ! image_name=$(timeout 45s python3 "$script_dir/download_issue_image.py" "$url" ../assets/img); then
            printf 'ERROR: failed to process GitHub issue image attachment\n' >&2
            exit 1
        fi
        replacement="![${image_alt}](/assets/img/$image_name)"
        line=${line/"$image_match"/"$replacement"}
        match_line=${line%$'\r'}
    done
    printf '%s%s' "$line" "$line_ending"
done
