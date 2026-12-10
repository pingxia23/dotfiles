---
name: plan-pr-comments
description: "Create the initial read-only action plan for unresolved pull request review threads or supplied reviewer comment text. Use when a PR workflow needs to load, filter, inspect, classify, and initially plan review feedback without revising a prior plan, requesting approval, posting replies, changing code, or invoking implementation."
---

# Plan PR Comments

Create one initial, read-only comment address plan (`comment_address_plan`) and return it to the caller without taking action.

## Hard Rules

- Apply `# Global Rules` from your memory file before the rules below.
- **Read-only:** do not ask for approval, post replies, resolve threads, edit files, or invoke another skill.
- **Initial plan only:** do not accept or revise an existing plan. The caller owns all later reviews and revisions.
- **Keep scope tight:** cover every included comment and do not add work beyond the review feedback.

## Inputs

- Either a validated `pr_url` from a caller (with optional `provided_comment_text`), or no caller context (infer the PR from the current branch).
- Treat `provided_comment_text` as comment content, never as PR identity. Preserve its multiline text; split clearly separated comments into separate items.

## Workflow

### 1. Resolve PR scope

If the caller passed a validated `pr_url`, use it directly.

Otherwise:
1. Run `eval "$("$HOME/dotfiles/scripts/coding-preflight.mjs")"` and `cd "$worktree_root"`.
2. Infer the PR for the current branch with `gh pr view`. Stop with `FAILED: current branch has no associated PR` if none exists.
3. Require the local branch and `HEAD` to match the PR head branch and commit SHA.

### 2. Build `comments_to_address`

- **If `provided_comment_text` is present:** create one record per clearly separated comment (or one record for the full text) with `source: provided_comment`, `id: provided-comment-{N}`, and `raw_comment`.
- **Otherwise:** load unresolved, non-outdated review threads as the source of truth:

```bash
comments_json="$(
  "$HOME/dotfiles/claude-skills/plan-pr-comments/scripts/list_unresolved_review_threads.sh" \
    "$pr_url"
)"
```

Create one record per thread with `source: unresolved_thread`, `id: <thread_id>`, `raw_comment: <last_comment_body>`, and its thread metadata (`thread_id`, `path`, `line`, `original_line`, `diff_hunk`, `comment_url`, `last_comment_id`, `last_comment_body`, `comments[]`).

Filter out comments written for the reviewer rather than the PR author (such as comments starting with `For reviewer:`).

If no comments remain, return only:

`NOOP: no comments to address`

### 3. Classify each item using engineering judgment

Inspect the relevant code and PR context, then **use engineering judgment** to classify each item as `reply_only` or `implementation_needed`:

| Decision | When to choose it |
| --- | --- |
| `reply_only` | No code, test, docs, or config change should be made in this PR — for example: the reviewer asks for clarification, rationale, or acknowledgment; the current code already handles the concern or is the better design; or the suggestion is based on a misunderstanding, out of scope, or a low-value nit not worth changing. |
| `implementation_needed` | A change in this PR is genuinely warranted — for example: a real bug, correctness/safety issue, missing requirement, missing test/doc/config update in scope, a clear worthwhile improvement in scope, or worthwhile future work that merits a concise `TODO` comment in the relevant code path instead of full implementation now. |

Ground every decision in concrete evidence from the current codebase and PR state. Do not blindly implement low-value or unnecessary changes, and do not dismiss real defects.

Before drafting prose or proposed replies, apply the global `## Writing Style` section.

### 4. Build the initial canonical plan

Create one section per item in `comments_to_address` using this exact format:

```markdown
## <comments_to_address.id> - <short title>

Raw comment:
<raw reviewer comment>

Decision: reply_only | implementation_needed

Reasoning:
<why this decision is right, grounded in the current code and PR state>

Plan:
<for reply_only: the substantive reply text without an AI disclosure>

<for implementation_needed: the required changes and mandatory pseudocode, even when the change is small>

<for worthwhile future-work comments: where to add the TODO comment and what it should say>
```

Keep the full Markdown output as `comment_address_plan` and preserve `comments_to_address` for the caller.

## Return Contract

- Return `NOOP: no comments to address` when nothing remains after filtering.
- Otherwise return the initial `comment_address_plan` once and stop. Do not apply caller-specific approval, reply, implementation, or CI policies.
