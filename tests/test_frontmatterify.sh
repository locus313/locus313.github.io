#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/work" "$tmp/assets/img" "$tmp/bin"
touch "$tmp/work/alpha" "$tmp/work/beta"

cat > "$tmp/work/input.md" <<'INPUT'
# A * draft's "quoted" title

* Bullet with [brackets] and \* literal
body with  two spaces
![chart](https://user-images.githubusercontent.com/123/chart.png?download=1) ![copy](https://github.com/user-attachments/assets/chart.png) ![plot](https://user-images.githubusercontent.com/123/plot.png) [docs](https://docs.example/article)
![titled](https://user-images.githubusercontent.com/123/titled.png "image title")
```markdown
![example](https://example.com/example.png)
```
INPUT
cat > "$tmp/work/expected.md" <<'EXPECTED'
---
title: 'A * draft''s "quoted" title'
layout: post
categories: [uncategorized]
---

* Bullet with [brackets] and \* literal
body with  two spaces
![chart](https://user-images.githubusercontent.com/123/chart.png?download=1) ![copy](https://github.com/user-attachments/assets/chart.png) ![plot](https://user-images.githubusercontent.com/123/plot.png) [docs](https://docs.example/article)
![titled](https://user-images.githubusercontent.com/123/titled.png "image title")
```markdown
![example](https://example.com/example.png)
```
EXPECTED
(
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" < input.md > actual.md
)
if ! diff -u "$tmp/work/expected.md" "$tmp/work/actual.md"; then
  echo "frontmatterify changed Markdown content or rewrote an ordinary link" >&2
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
  bash "$repo_root/tools/frontmatterify.sh" 'Issue title 100%' 'issue-title-100-42' < override-title.md > override-title-output.md
)
cat > "$tmp/work/override-title-expected.md" <<'EXPECTED_OVERRIDE'
---
title: 'Issue title 100%'
permalink: /posts/issue-title-100-42/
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

printf '%s\n' '#42 is related to this draft.' 'Body text.' > "$tmp/work/issue-reference.md"
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" 'Issue title 42' 'issue-title-42' < issue-reference.md > issue-reference-output.md 2> issue-reference-error.log
); then
  echo "Expected an issue-number reference to be preserved as body text, not removed as a heading" >&2
  exit 1
fi
if [[ -s "$tmp/work/issue-reference-output.md" ]] || ! grep -Fq 'ERROR: expected frontmatter or a top-level heading before body text' "$tmp/work/issue-reference-error.log"; then
  echo "Expected a clear error without partial output for a non-heading issue reference" >&2
  cat "$tmp/work/issue-reference-error.log" >&2
  exit 1
fi

printf '%s\n' '#   ' 'Body text.' > "$tmp/work/blank-heading.md"
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" 'Issue title 42' 'issue-title-42' < blank-heading.md > blank-heading-output.md 2> blank-heading-error.log
); then
  echo "Expected a whitespace-only heading to be rejected even with a title override" >&2
  exit 1
fi
if [[ -s "$tmp/work/blank-heading-output.md" ]] || ! grep -Fq 'ERROR: title heading is empty' "$tmp/work/blank-heading-error.log"; then
  echo "Expected a clear error without partial output for a whitespace-only heading" >&2
  cat "$tmp/work/blank-heading-error.log" >&2
  exit 1
fi

printf '%s\n' '# ###' 'Body text.' > "$tmp/work/closing-only-heading.md"
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" 'Issue title 42' 'issue-title-42' < closing-only-heading.md > closing-only-output.md 2> closing-only-error.log
); then
  echo "Expected a heading containing only closing hashes to be rejected" >&2
  exit 1
fi
if [[ -s "$tmp/work/closing-only-output.md" ]] || ! grep -Fq 'ERROR: title heading is empty' "$tmp/work/closing-only-error.log"; then
  echo "Expected a clear error without partial output for closing-hash-only title" >&2
  cat "$tmp/work/closing-only-error.log" >&2
  exit 1
fi

printf '%s\n' '# Valid heading' 'Body text.' > "$tmp/work/blank-override.md"
if (
  cd "$tmp/work"
  bash "$repo_root/tools/frontmatterify.sh" '   ' 'issue-title-42' < blank-override.md > blank-override-output.md 2> blank-override-error.log
); then
  echo "Expected a whitespace-only title override to be rejected" >&2
  exit 1
fi
if [[ -s "$tmp/work/blank-override-output.md" ]] || ! grep -Fq 'ERROR: title heading is empty' "$tmp/work/blank-override-error.log"; then
  echo "Expected a clear error without partial output for a whitespace-only override" >&2
  cat "$tmp/work/blank-override-error.log" >&2
  exit 1
fi

echo "PASS: frontmatter generation preserves Markdown and hosted images"
