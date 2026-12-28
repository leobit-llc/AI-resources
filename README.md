# AI Resources — Shared Claude Code Review Pipeline

Reusable GitHub Actions workflow that runs automated code reviews on pull requests using Claude.

## Quick Start

### 1. Add the API key

Add `ANTHROPIC_API_KEY` as a repository secret in your GitHub repo settings.

### 2. Create the workflow

Add `.github/workflows/claude-review.yml` to your repo:

```yaml
name: Claude Code Review

on:
  pull_request:
    types: [opened, ready_for_review]
    branches: [main]
  workflow_dispatch:
    inputs:
      pr_number:
        description: 'PR number to review'
        required: true

permissions:
  contents: read
  pull-requests: write

jobs:
  review:
    uses: leobit-llc/AI-resources/.github/workflows/claude-review.yml@main
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
```

That's it. Open a PR and the review will run automatically.

Each PR is reviewed automatically only once. To request another review, run the workflow manually: **Actions > Claude Code Review > Run workflow**, then enter the PR number.

## Project-Specific Review Guidelines

By default, the pipeline applies company-wide review guidelines from [`defaults/REVIEW.md`](defaults/REVIEW.md).

To add project-specific rules, create a `REVIEW.md` in your repo root (or any path) with additions like tech stack conventions, naming rules, or domain-specific checks. These get **appended** to the base guidelines — they don't replace them.

To use a custom path:

```yaml
permissions:
  contents: read
  pull-requests: write

jobs:
  review:
    uses: leobit-llc/AI-resources/.github/workflows/claude-review.yml@main
    with:
      review_guidelines_path: .claude/REVIEW.md
    secrets:
      ANTHROPIC_API_KEY: ${{ secrets.ANTHROPIC_API_KEY }}
```

## Inputs

| Input | Type | Default | Description |
|---|---|---|---|
| `review_guidelines_path` | string | `REVIEW.md` | Path to project-specific review guidelines in the consumer repo |
| `ai_resources_ref` | string | `main` | Branch or tag of this repo to take the base guidelines and posting script from |

To test a branch of this repo, set both the workflow ref and the input:

```yaml
    uses: leobit-llc/AI-resources/.github/workflows/claude-review.yml@my-branch
    with:
      ai_resources_ref: my-branch
```

## Limits

- PRs over 150 files or 20,000 diff lines are not reviewed. The bot posts a "Skipped" comment and the job passes. Lock files don't count.
- PRs from forks are not supported.
- The job times out after 30 minutes.

## How It Works

1. Triggers on PR events in the consuming repo, and stops if the PR already has a review
2. Checks out the head commit of the PR and generates a diff with 10 lines of context
3. Merges base + project-specific review guidelines
4. Runs Claude to check the architecture against the rest of the repo, then review the diff, and produce structured JSON comments
5. Posts inline comments on specific lines, and general comments on the PR

## Troubleshooting

### Inline comments appear as general comments
GitHub accepts inline comments only on lines it treats as part of the PR diff. If it rejects a line, or the line is not in the diff, the comment is posted as a general one with the file and line. This is expected behavior.
