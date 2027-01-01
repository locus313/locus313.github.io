#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/work" "$tmp/assets/img" "$tmp/bin"
touch "$tmp/work/alpha" "$tmp/work/beta"

url_hash() {
  local digest
  digest=$(printf '%s' "$1" | sha256sum)
  printf '%s' "${digest%% *}"
}

image_filename_for_url() {
  local url="$1" image_path raw_name base
  image_path=${url%%\?*}
  image_path=${image_path%%#*}
  raw_name=${image_path##*/}
  base=${raw_name%.*}
  [[ "$base" == "$raw_name" ]] && base=$raw_name
  base=$(printf '%s' "$base" | LC_ALL=C sed -E 's/[^A-Za-z0-9_-]+/-/g; s/^-+//; s/-+$//')
  [[ -n "$base" ]] || base=image
  printf '%s-%s.png' "$base" "$(url_hash "$url")"
}

cat > "$tmp/bin/python3" <<'MOCK_PYTHON'
#!/usr/bin/env bash
set -euo pipefail
script_path=$1
url=$2
destination=$3
if [[ "$script_path" != */download_issue_image.py ]]; then
  echo "Unexpected Python script: $script_path" >&2
  exit 99
fi
printf '%s\n' "$url" >> "$MOCK_DOWNLOAD_LOG"
if [[ "${MOCK_DOWNLOAD_FAIL:-0}" == 1 ]]; then
  exit 7
fi
image_path=${url%%\?*}
image_path=${image_path%%#*}
raw_name=${image_path##*/}
base=${raw_name%.*}
[[ "$base" == "$raw_name" ]] && base=$raw_name
base=$(printf '%s' "$base" | LC_ALL=C sed -E 's/[^A-Za-z0-9_-]+/-/g; s/^-+//; s/-+$//')
[[ -n "$base" ]] || base=image
digest=$(printf '%s' "$url" | sha256sum)
filename="${base}-${digest%% *}.png"
mkdir -p "$destination"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j7+8AAAAASUVORK5CYII=' | base64 --decode > "$destination/$filename"
printf '%s\n' "$filename"
MOCK_PYTHON
chmod +x "$tmp/bin/python3"

chart_user_url='https://user-images.githubusercontent.com/123/chart.png?download=1'
chart_github_url='https://github.com/user-attachments/assets/chart.png'
encoded_url='https://user-images.githubusercontent.com/123/%2e%2e'
plot_url='https://user-images.githubusercontent.com/123/plot.png'
chart_user_file=$(image_filename_for_url "$chart_user_url")
chart_github_file=$(image_filename_for_url "$chart_github_url")
encoded_file=$(image_filename_for_url "$encoded_url")
plot_file=$(image_filename_for_url "$plot_url")
cat > "$tmp/work/input.md" <<'INPUT'
# A * draft's "quoted" title

* Bullet with [brackets] and \* literal
body with  two spaces
![chart](https://user-images.githubusercontent.com/123/chart.png?download=1) ![copy](https://github.com/user-attachments/assets/chart.png) ![encoded](https://user-images.githubusercontent.com/123/%2e%2e) ![plot](https://user-images.githubusercontent.com/123/plot.png) [docs](https://docs.example/article)
INPUT
cat > "$tmp/work/expected.md" <<EXPECTED
---
title: 'A * draft''s "quoted" title'
layout: post
categories: [uncategorized]
---

* Bullet with [brackets] and \* literal
body with  two spaces
![chart](/assets/img/$chart_user_file) ![copy](/assets/img/$chart_github_file) ![encoded](/assets/img/$encoded_file) ![plot](/assets/img/$plot_file) [docs](https://docs.example/article)
EXPECTED
(
  cd "$tmp/work"
  PATH="$tmp/bin:$PATH" MOCK_DOWNLOAD_LOG="$tmp/download-urls" bash "$repo_root/tools/frontmatterify.sh" < input.md > actual.md
)
if ! diff -u "$tmp/work/expected.md" "$tmp/work/actual.md"; then
  echo "frontmatterify changed Markdown content or rewrote an ordinary link" >&2
  exit 1
fi
if [[ $(wc -l < "$tmp/download-urls") -ne 4 || ! -f "$tmp/assets/img/$chart_user_file" || ! -f "$tmp/assets/img/$chart_github_file" || ! -f "$tmp/assets/img/$encoded_file" || ! -f "$tmp/assets/img/$plot_file" ]]; then
  echo "Expected four distinct local image downloads" >&2
  cat "$tmp/download-urls" >&2
  exit 1
fi

if (
  cd "$tmp/work"
  PATH="$tmp/bin:$PATH" MOCK_DOWNLOAD_LOG="$tmp/download-failures" MOCK_DOWNLOAD_FAIL=1 bash "$repo_root/tools/frontmatterify.sh" < input.md > failure.md 2> failure.log
); then
  echo "Expected the script to fail when downloading an image fails" >&2
  exit 1
fi
if ! grep -Fq 'ERROR: failed to process GitHub issue image attachment' "$tmp/work/failure.log" || grep -Fq '/assets/img/' "$tmp/work/failure.md"; then
  echo "Expected image failures to stop before rewriting their Markdown references" >&2
  cat "$tmp/work/failure.log" >&2
  exit 1
fi

cat > "$tmp/work/preamble.md" <<'PREAMBLE'
Intro text that must not be silently discarded.
# Post title
Body.
PREAMBLE
if (
  cd "$tmp/work"
  PATH="$tmp/bin:$PATH" MOCK_DOWNLOAD_LOG="$tmp/download-preamble" bash "$repo_root/tools/frontmatterify.sh" < preamble.md > preamble-output.md 2> preamble-error.log
); then
  echo "Expected pre-heading content to be rejected rather than dropped" >&2
  exit 1
fi
if [[ -s "$tmp/work/preamble-output.md" ]] || ! grep -Fq 'ERROR: expected frontmatter or a top-level heading before body text' "$tmp/work/preamble-error.log"; then
  echo "Expected a clear error without partial output for pre-heading content" >&2
  cat "$tmp/work/preamble-error.log" >&2
  exit 1
fi

printf 'body without a title heading\n' > "$tmp/work/no-title.md"
if (
  cd "$tmp/work"
  PATH="$tmp/bin:$PATH" MOCK_DOWNLOAD_LOG="$tmp/download-no-title" bash "$repo_root/tools/frontmatterify.sh" < no-title.md > no-title-output.md 2> no-title-error.log
); then
  echo "Expected a body without frontmatter or a title heading to fail" >&2
  exit 1
fi
if [[ -s "$tmp/work/no-title-output.md" ]] || ! grep -Fq 'ERROR: expected frontmatter or a top-level heading' "$tmp/work/no-title-error.log"; then
  echo "Expected a clear error for missing title frontmatter" >&2
  cat "$tmp/work/no-title-error.log" >&2
  exit 1
fi

cat > "$tmp/work/malformed-delimiter.md" <<'MALFORMED'
---not-frontmatter
title: Not a valid delimiter
MALFORMED
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" < malformed-delimiter.md > malformed-output.md 2> malformed-error.log
); then
  echo "Expected non-exact frontmatter delimiters to be rejected" >&2
  exit 1
fi
if [[ -s "$tmp/work/malformed-output.md" ]] || ! grep -Fq 'ERROR: expected frontmatter or a top-level heading before body text' "$tmp/work/malformed-error.log"; then
  echo "Expected a clear error and no partial output for a malformed frontmatter delimiter" >&2
  exit 1
fi

cat > "$tmp/work/unclosed-frontmatter.md" <<'UNCLOSED'
---
title: 'Incomplete'
UNCLOSED
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" < unclosed-frontmatter.md > unclosed-output.md 2> unclosed-error.log
); then
  echo "Expected unterminated frontmatter to be rejected" >&2
  exit 1
fi
if [[ -s "$tmp/work/unclosed-output.md" ]] || ! grep -Fq 'ERROR: issue body must not supply frontmatter' "$tmp/work/unclosed-error.log"; then
  echo "Expected a clear error and no partial output for issue-supplied frontmatter" >&2
  cat "$tmp/work/unclosed-error.log" >&2
  exit 1
fi

printf '#   \nBody.\n' > "$tmp/work/empty-title.md"
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" < empty-title.md > empty-title-output.md 2> empty-title-error.log
); then
  echo "Expected a whitespace-only title to be rejected" >&2
  exit 1
fi
if [[ -s "$tmp/work/empty-title-output.md" ]] || ! grep -Fq 'ERROR: title heading is empty' "$tmp/work/empty-title-error.log"; then
  echo "Expected a clear error and no partial output for an empty title" >&2
  cat "$tmp/work/empty-title-error.log" >&2
  exit 1
fi

printf '# Simple title\nbody without a final newline' > "$tmp/work/no-final-newline.md"
{
  printf '%s\n' '---' "title: 'Simple title'" 'layout: post' 'categories: [uncategorized]' '---'
  printf '%s' 'body without a final newline'
} > "$tmp/work/no-final-expected.md"
(
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" < no-final-newline.md > no-final-output.md
)
if ! cmp -s "$tmp/work/no-final-expected.md" "$tmp/work/no-final-output.md"; then
  echo "Expected input body bytes, including a missing final newline, to be preserved" >&2
  diff -u "$tmp/work/no-final-expected.md" "$tmp/work/no-final-output.md" || true
  exit 1
fi

cat > "$tmp/work/existing-frontmatter.md" <<'FRONTMATTER'
---
title: 'Existing "title"'
metadata:
  tags:
    - first
    - second
---
Body line.
FRONTMATTER
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" < existing-frontmatter.md > existing-frontmatter-output.md 2> existing-frontmatter-error.log
); then
  echo "Expected issue-supplied frontmatter to be rejected" >&2
  exit 1
fi
if [[ -s "$tmp/work/existing-frontmatter-output.md" ]] || ! grep -Fq 'ERROR: issue body must not supply frontmatter' "$tmp/work/existing-frontmatter-error.log"; then
  echo "Expected a clear error and no output for issue-supplied frontmatter" >&2
  cat "$tmp/work/existing-frontmatter-error.log" >&2
  exit 1
fi

cat > "$tmp/work/override-title.md" <<'OVERRIDE'
# Body heading
Body line.
OVERRIDE
(
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" 'Issue title 100%' < override-title.md > override-title-output.md
)
cat > "$tmp/work/override-title-expected.md" <<'EXPECTED_OVERRIDE'
---
title: 'Issue title 100%'
layout: post
categories: [uncategorized]
---
Body line.
EXPECTED_OVERRIDE
if ! cmp -s "$tmp/work/override-title-expected.md" "$tmp/work/override-title-output.md"; then
  echo "Expected the issue title to control frontmatter and the generated permalink" >&2
  diff -u "$tmp/work/override-title-expected.md" "$tmp/work/override-title-output.md" || true
  exit 1
fi

echo "PASS: frontmatter and issue-image processing are stable"
