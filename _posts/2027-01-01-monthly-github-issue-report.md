---
title: "Build a Monthly GitHub Issue Report with the REST API"
date: 2027-01-01 12:25:00 -0800
layout: post
categories: [GitHub]
tags: [GitHub, API, Bash, REST]
---

A monthly issue report can answer two simple questions: who opened the issues, and who applied the label used to track them? The GitHub REST API provides the issue data and the timeline events needed to build that report.

This example uses the [`github-monthly-issues-report` script](https://github.com/locus313/github-api-scripts/tree/main/reporting/github-monthly-issues-report) from my [GitHub API scripts repository](https://github.com/locus313/github-api-scripts). It reports on one repository and is intentionally label-specific: it includes issues that **currently** have the `Linked [AC]` label.

## What the report contains

For an inclusive start and end date, the script:

1. Lists repository issues with the `Linked [AC]` label.
2. Follows the API's pagination links to collect every results page.
3. Compares each issue's `created_at` UTC calendar date with the requested range and excludes pull requests.
4. Reads each issue's timeline, follows its pagination links, and finds the most recent event that applied the matching label.
5. Produces an HTML report with counts grouped by issue author and labeler.

The script only reads GitHub data; it does not add labels, edit issues, or change repository settings.

## Requirements and token access

You need Bash, `curl`, and `jq`. The script uses a token with read access to repository issue data and metadata. A fine-grained token should be limited to the target repository and given the minimum required read permissions. A classic token may use the broader `repo` scope when fine-grained access is not available for your setup.

Do not paste a real token into a command that will be saved in shell history or commit it to the repository. Export it through your preferred secret manager or a local, untracked environment file.

## Configure and run

Clone the scripts repository and set the report parameters:

```bash
git clone https://github.com/locus313/github-api-scripts.git
cd github-api-scripts

read -rsp "GitHub token: " GITHUB_TOKEN
printf '\n'
export GITHUB_TOKEN
export ORG="your-organization"
export REPO="your-repository"
export MONTH_START="2026-12-01"
export MONTH_END="2026-12-31"

# Optional; defaults to ./reports
export REPORT_DIR="./reports"

./reporting/github-monthly-issues-report/github-monthly-issues-report.sh
```

The dates must be real calendar dates in `YYYY-MM-DD` form, and the end date cannot precede the start date. Both endpoints are included. The script compares the first ten characters of GitHub's ISO `created_at` timestamp, so the date boundary is UTC—not your local time zone. `REPORT_DIR` is optional; if you leave it unset, output goes under `./reports`.

The report is written to a timestamped file such as:

```text
reports/issues-report-20270101_120000.html
```

Open that file in a browser to view the author and labeler tables. The exact timestamp reflects when you run the script.

## How pagination and attribution work

GitHub returns paginated REST results with a `Link` response header. Rather than guessing a page count, the helper follows the `rel="next"` URL until there are no more pages. The issue timeline endpoint is paginated too; a label event on a later page must still be considered when finding the most recent labeler.

The issue-list endpoint can also return pull requests because GitHub models them as issues. The script skips entries that contain a `pull_request` field, so the counts are for issues only.

## Important scope limits

This is not a general activity or billing report:

- The label is currently hardcoded to `Linked [AC]` in the script.
- The issue must still carry that label when the report runs. An issue whose label was removed is not returned by the current-label filter, even if it had that label earlier in the month.
- The report summarizes one repository and groups by issue creator and the most recent matching labeler. It does not list every issue or count comments and commits.

If your workflow needs a different label or historical label membership, adjust the query and reporting logic, then add tests for that behavior before relying on the results.

## Verify the script

The repository includes mocked functional tests for date boundaries, pull-request exclusion, issue and timeline pagination, labeler attribution, and empty results. Run the complete suite from the repository root with:

```bash
bats tests/
```

For more detail, see the [script README](https://github.com/locus313/github-api-scripts/blob/main/README.md#monthly-issues-report), the [issue-list API](https://docs.github.com/en/rest/issues/issues#list-repository-issues), the [timeline API](https://docs.github.com/en/rest/issues/timeline#list-timeline-events-for-an-issue), and GitHub's guide to [REST API pagination](https://docs.github.com/en/rest/using-the-rest-api/using-pagination-in-the-rest-api).
