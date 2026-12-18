---
name: address-pr-comments
description: "Process unresolved PR review threads for the PR associated with the current branch, or classify provided reviewer comment text against that PR: no-op when nothing remains, create a comment address plan, always run automatic plan review on it, wait for user approval (unless `--skip-human-approval`), reply to `reply_only` comments, send actionable work to `code-implement-loop`, and reply once each fix is pushed. Never resolves review threads."
---

# Address PR Comments

The single owner of PR review-comment handling: planning, approval, replies, implementation, and status counts. The plan always goes through automatic plan review. By default it then waits for your approval; `--skip-human-approval` (as `babysit-pr` passes) continues without waiting.

```text
[0. Preflight] -> [1. Plan once] -> [2a. Auto plan review] -> [2b. Human approval] -> [3. Reply reply_only] -> [4. Implement] -> [5. Reply to pushed fixes] -> [6. Return]
                                       (always, up to 2 rounds)     |
                                                                    +-- default: stop at PLAN_READY until the user approves
                                                                    +-- --skip-human-approval: continue with the reviewed plan
```

## Hard Rules

- First, review the `# Global Rules` from your memory file and apply them before the skill-specific rules below.
- Read the comments from GitHub exactly once (Step 1a) and plan them once. Handle every plan revision inside this skill. Never read the threads again; every reply comes from the approved plan.
- Never reply, implement, or post anything before the plan is approved.
- Never resolve a review thread.
- Do not add scope beyond the review feedback. Send only `implementation_needed` sections to `code-implement-loop`; never send `reply_only` sections or discussion URLs.
- Never claim a fix that is not on the PR's remote head.

## Input Contract

- Flags:
  - `--skip-human-approval`: continue with the automatically reviewed plan instead of stopping for the user's approval. Calling skills that run unattended, such as `babysit-pr`, pass it. Without it, the user must approve the plan. The automatic plan review runs either way.
  - `--skip-full-branch-review`: pass this flag on to `code-implement-loop`. `babysit-pr` passes it to prevent `code-implement-loop` from starting a nested `babysit-pr`.
  - Reject any other flag as `FAILED: unsupported flag: <flag>`.
- Accept either no other input or reviewer comment text. Treat all non-flag text as `provided_comment_text`, which is planned instead of unresolved review threads. Treat it as comment content, not as PR identity; do not parse PR or review URLs from it.
- Valid inputs:
  - no input
  - `<provided_comment_text>`

## Workflow

### 0. Preflight

1. Resolve repo scope and enforce the strict coding preflight:
   - `eval "$("$HOME/dotfiles/scripts/coding-preflight.mjs")"`
   - The helper must provide: `inside_worktree`, `worktree_root`, `worktree_path`, `branch`, `repo`, `in_dd_scope`, `origin_branch_ref`, `origin_branch_exists`, `local_ahead_count`, `origin_ahead_count`.
   - If helper exits non-zero, stop and report blocked status with helper stderr.
2. `cd "$worktree_root"`.
3. Load and parse the PR associated with the current branch:

```bash
if ! pr_meta_json="$(gh pr view --repo "$repo" "$branch" --json number,url,headRefName,headRefOid)"; then
  echo "FAILED: current branch has no associated PR"
  exit 1
fi
pr_number="$(jq -r '.number' <<<"$pr_meta_json")"
pr_url="$(jq -r '.url' <<<"$pr_meta_json")"
head_ref="$(jq -r '.headRefName' <<<"$pr_meta_json")"
head_sha="$(jq -r '.headRefOid' <<<"$pr_meta_json")"
```

4. Stop with `FAILED: current branch has no associated PR` if `pr_url` is empty or `null`. Stop and report the exact mismatch if `branch != head_ref` or `git rev-parse HEAD != head_sha`.

5. Get the authenticated GitHub login, used for reply disclosures and to skip threads you already answered:

```bash
comment_author_login="$(gh api user --jq '.login')"
```

Stop with `FAILED: unable to determine authenticated GitHub login` if it is empty.

### 1. Plan once

#### 1a. Build `comments_to_address`

- **If `provided_comment_text` is present:** create one record per clearly separated comment (or one record for the full text) with `source: provided_comment`, `id: provided-comment-{N}`, and `raw_comment`. Preserve its multiline text.
- **Otherwise:** load unresolved, non-outdated review threads as the source of truth:

```bash
comments_json="$(
  "$HOME/dotfiles/claude-skills/address-pr-comments/scripts/list_unresolved_review_threads.sh" \
    "$pr_url"
)"
```

Create one record per thread with `source: unresolved_thread`, `id: <thread_id>`, `raw_comment: <last_comment_body>`, and its thread metadata (`thread_id`, `path`, `line`, `original_line`, `diff_hunk`, `comment_url`, `last_comment_id`, `last_comment_body`, `comments[]`).

Drop comments written for the reviewer rather than the PR author (such as comments starting with `For reviewer:`). Also drop threads whose last comment author is `comment_author_login`: you already answered them, and they are waiting on the reviewer.

If no comments remain, return `NOOP: no comments to address` and stop.

#### 1b. Classify each item

Inspect the relevant code and PR context, then use engineering judgment to classify each item:

| Decision | When to choose it |
| --- | --- |
| `reply_only` | No code, test, docs, or config change should be made in this PR. For example: the reviewer asks for clarification, rationale, or acknowledgment; the current code already handles the concern or is the better design; or the suggestion is based on a misunderstanding, out of scope, or a low-value nit not worth changing. |
| `implementation_needed` | A change in this PR is genuinely warranted. For example: a real bug, correctness or safety issue, missing requirement, missing test, doc, or config update in scope, a clear worthwhile improvement in scope, or worthwhile future work that merits a concise `TODO` comment in the relevant code path instead of full implementation now. |

Ground every decision in concrete evidence from the current codebase and PR state. Do not blindly implement low-value or unnecessary changes, and do not dismiss real defects. Apply the global `## Writing Style` section before drafting reasoning or replies.

#### 1c. Build `comment_address_plan`

Create one section per item in `comments_to_address`, using this exact format:

```markdown
## <comments_to_address.id> - <short title>

Raw comment:
<raw reviewer comment>

Decision: reply_only | implementation_needed

Reasoning:
<why this decision is right, grounded in the current code and PR state>

Plan:
<for reply_only: the exact reply to post, prefixed with the global GitHub pull request comment disclosure using comment_author_login>

<for implementation_needed: the required changes and mandatory pseudocode, even when the change is small>

<for worthwhile future-work comments: where to add the TODO comment and what it should say>
```

Keep `comments_to_address` and `comment_address_plan` inside this skill as the source of truth. Later revisions change only the plan, never `comments_to_address`.

### 2. Review and approve the plan

#### 2a. Automatic plan review

Always run up to 2 automatic review rounds, however this skill was invoked:

```bash
plan_review_result="$(
  node "$HOME/dotfiles/claude-skills/address-pr-comments/scripts/run_auto_comment_plan_review.mjs" \
    --worktree-root "$worktree_root" \
    --pr-url "$pr_url" \
    <<<"$comment_address_plan"
)"
```

Parse strict JSON (`status`, `comments`, `overall_explanation`, `reviewers`):

- **Invalid JSON or `status == "blocked"`**: with `--skip-human-approval`, stop and return `BLOCKED: automatic comment plan review failed | PR: <url> | Error: <summary>`, because nobody else will check the plan. Otherwise, record `Automatic plan review unavailable: <summary>`, keep the current plan as `reviewed_plan`, and continue to 2b, so the user decides.
- **`status == "approved"`**: stop reviewing and keep the current plan as `reviewed_plan`.
- **`status == "revise"`**: revise only the plan to address every review comment, keeping one section per item in `comments_to_address` and the Step 1c reply disclosure prefix.
  - After round 1: run round 2.
  - After round 2: apply the round 2 comments once, keep the result as `reviewed_plan`, and stop reviewing (no round 3).

Record a short review summary: each reviewer's verdict per round, and what changed in the plan.

#### 2b. Human approval (skip if `--skip-human-approval` is set)

With `--skip-human-approval`, skip this step and use `reviewed_plan` as `approved_plan`.

Otherwise:

1. Return only `reviewed_plan`, the review summary, and:
   - `After approval, each implementation_needed thread gets a short "Fixed as of <short-sha>" reply once its fix is pushed.`
   - `PLAN_READY: approve this plan to continue, or request revisions.`
2. If the user requests revisions, revise the plan here, keep the Step 1c reply disclosure prefix, and stop at this gate again. Do not rerun the automatic review.
3. Continue only on an explicit approval of the current plan, such as `approved`, `approve this plan`, `looks good, proceed`, or `continue with this plan`. Keep that exact version as `approved_plan`.

### 3. Reply to `reply_only` items

Post each `reply_only` item's approved `Plan` text, as written, following Posting a reply. Do not rewrite it after approval.

### 4. Implement `implementation_needed` items

1. Build `implementation_plan` by copying only the complete `implementation_needed` sections from `approved_plan`, verbatim (heading, raw comment, decision, reasoning, plan), in original order. Do not reclassify, reinterpret, summarize, or expand them.
2. Verify `implementation_plan` contains no `reply_only` section; otherwise stop and return `BLOCKED: failed to build actionable comment implementation plan | PR: <url>`.
3. If `implementation_plan` is empty, set `implementation_result` to `none` and skip to Step 6.
4. Record `pre_implementation_head="$(git rev-parse HEAD)"`.
5. Invoke `code-implement-loop` once with `implementation_plan` as its inline input, adding `--skip-full-branch-review` when this skill received it. Save its full output as `implementation_result`. Do not stop here if it failed or blocked; continue to Step 5.

Example input to `code-implement-loop`:

```text
# Approved PR comment address plan

## thread-1 - Preserve legacy behavior

Raw comment:
Please preserve the existing caller behavior here.

Decision: implementation_needed

Reasoning:
The existing caller still depends on this behavior.

Plan:
Update the condition and add a regression test for the existing caller.
```

### 5. Reply to pushed fixes

After `code-implement-loop` returns, whatever status it returned (a later step, such as a nested `babysit-pr`, can block after the fix was already pushed), read the PR's remote head:

```bash
remote_head_sha="$(gh pr view --repo "$repo" "$pr_url" --json headRefOid --jq '.headRefOid')"
```

A fix counts as pushed only when all of these are true:

- `remote_head_sha` differs from `pre_implementation_head`;
- `remote_head_sha` equals `git rev-parse HEAD`;
- `git diff "$pre_implementation_head" "$remote_head_sha"` contains the change for that item.

For each pushed item, post `Fixed as of <short-sha>.` followed by one or two sentences on what changed for this comment, taken from the actual diff, following Posting a reply. For a `TODO` item, say where the `TODO` was added and what it says. `<short-sha>` is the first 7 characters of `remote_head_sha`: the PR head that contains the fix, not necessarily the commit that made it.

Do not reply to any other item. Count it as `not_replied` with the reason, for example `code-implement-loop blocked`, `changes left uncommitted`, or `fix not found in diff`.

### 6. Return

Build `<counts>` as:

`comments: <reply-only-count> reply-only replied, <fixed-count> fixed and replied, <not-replied-count> not replied`

Append `| Not replied: <thread ID and reason for each>` when `not-replied-count` is non-zero. For `provided_comment` items, append `| Replies for provided comments: <reply text for each>`.

Return one of:

- `NOOP: no comments to address`
- `PLAN_READY: ...` (without `--skip-human-approval`, waiting for approval)
- `SUCCESS: <counts> | PR: <url>` when `implementation_result` succeeded or is `none`
- `BLOCKED: code-implement-loop failed | PR: <url> | Error: <exact error summary> | <counts>` when `implementation_result` failed or blocked
- `BLOCKED: <reason> | PR: <url>` for any other stop

## Posting a reply

Only items with `source: unresolved_thread` get a GitHub reply. For `source: provided_comment`, return the reply text in Step 6 instead, because there is no thread to post to.

Post from the approved plan and `comments_to_address` only. Do not read the threads from GitHub again.

1. Set `reply_body` to the reply text prefixed with the global GitHub pull request comment disclosure, using `comment_author_login`. Do not add the prefix twice if the text already starts with it.
2. Post it on the item's `last_comment_id` from `comments_to_address`:

   ```bash
   "$HOME/dotfiles/claude-skills/address-pr-comments/scripts/reply_to_review_thread.sh" \
     "$repo" "$pr_number" "<last_comment_id>" - <<<"$reply_body"
   ```

3. If a reply fails, count the item as `not_replied` with reason `reply failed: <error>`, and continue with the next item. A failed reply never blocks the workflow.
