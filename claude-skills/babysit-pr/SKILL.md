---
name: babysit-pr
description: "Babysit the GitHub PR associated with the current branch: resolve merge conflicts, use judgment to plan unresolved review comments after at most two plan-review rounds, reply to reply-only comments, and implement actionable ones, loop on `dd-gitlab/*` CI checks until green (merging latest base for external failures or using `code-implement-loop --skip-full-branch-review` for PR-caused failures), and update the PR body at the end."
---

# Babysit PR

Bring the current branch's GitHub pull request (PR) to green CI by running five sequential phases:

```text
[0. Preflight] -> [1. Merge Conflicts] -> [2. Review Comments (once)] -> [3. CI Loop until green] -> [4. PR Body] -> [5. Final Status]
                                                 |                                 ^
                                                 | (reply_only: reply, no resolve) | (external failure: merge base + commit-smart)
                                                 | (actionable: code-implement-loop| (PR failure: code-implement-loop --skip-full-branch-review)
                                                 +---------------------------------+
```

## Hard Rules

- Apply `# Global Rules` from your memory file before the rules below.
- Infer the PR from the current branch with `gh`, and require the local checkout to match it.
- Stay strictly in scope: merge conflicts against the base branch, unresolved actionable review comments, failing `dd-gitlab/*` CI jobs, and updating the PR body at the end.
- **Use engineering judgment on PR comments:** classify each comment as `reply_only` vs `implementation_needed` based on code evidence and PR scope. Reply to `reply_only` threads; never resolve a review thread.
- Always invoke `code-implement-loop` with `--skip-full-branch-review` (that flag skips both `full-branch-review` and nested `babysit-pr`, preventing recursion).
- Treat `dd-gitlab/default-pipeline` as a rollup check, never as a fetchable job log source.

---

## Phase 0: Preflight

1. Validate repo and branch state, then move to the repository root:

```bash
eval "$("$HOME/dotfiles/scripts/coding-preflight.mjs")"
cd "$worktree_root"
```

Require `inside_worktree`, `worktree_root`, `worktree_path`, `branch`, `repo`, `in_dd_scope`, `origin_branch_ref`, `origin_branch_exists`, `local_ahead_count`, and `origin_ahead_count`. Stop as `BLOCKED` if the helper fails.

2. Load the PR for the current branch:

```bash
if ! pr_meta_json="$(gh pr view --repo "$repo" "$branch" --json number,url,baseRefName,headRefName,headRefOid)"; then
  echo "FAILED: current branch has no associated PR"
  exit 1
fi
pr_number="$(jq -r '.number' <<<"$pr_meta_json")"
pr_url="$(jq -r '.url' <<<"$pr_meta_json")"
base_ref="$(jq -r '.baseRefName' <<<"$pr_meta_json")"
head_ref="$(jq -r '.headRefName' <<<"$pr_meta_json")"
head_sha="$(jq -r '.headRefOid' <<<"$pr_meta_json")"
```

3. Stop if `pr_url` is empty/`null` (`FAILED: current branch has no associated PR`), or if `branch != head_ref` or `git rev-parse HEAD != head_sha` (report the exact mismatch).

4. Get the authenticated GitHub login for reply disclosures and already-replied checks:

```bash
comment_author_login="$(gh api user --jq '.login')"
```

Stop with `FAILED: unable to determine authenticated GitHub login` if it is empty.

---

## Phase 1: Check And Resolve Merge Conflicts

1. Check mergeability on GitHub:

```bash
merge_state_json="$(gh pr view --repo "$repo" "$pr_url" --json mergeable,mergeStateStatus)"
mergeable="$(jq -r '.mergeable' <<<"$merge_state_json")"
merge_state_status="$(jq -r '.mergeStateStatus' <<<"$merge_state_json")"
```

If `mergeable == "UNKNOWN"`, wait briefly and repoll a few times.

2. Act on the result:
   - **`MERGEABLE`**: continue to Phase 2.
   - **`CONFLICTING`**:
     1. Run `git fetch origin "$base_ref"` and `git merge --no-ff "origin/$base_ref"`.
     2. Resolve conflicts with the smallest change that preserves intended PR behavior, and run minimum targeted verification.
     3. Invoke `commit-smart` to commit and push the merge, then continue to Phase 2.
   - **Anything else / persistent `UNKNOWN`**: stop and return `BLOCKED: merge conflict check failed | PR: <url> | Error: <mergeable / mergeStateStatus>`.

---

## Phase 2: Process Unresolved Review Comments (Once)

Run this phase once before the CI loop. Do not rerun it during Phase 3.

### 2a. Plan once

1. Invoke `$HOME/dotfiles/claude-skills/plan-pr-comments/SKILL.md` **once** with the validated `pr_url` and no `provided_comment_text`.
   - Use engineering judgment to decide `reply_only` (no change needed, already handled, out of scope, or low-value nit) vs `implementation_needed` (real defect, missing test/requirement, worthwhile in-scope fix, or worthwhile `TODO`).
2. If it returns `NOOP: no comments to address`, record 0 processed comments and jump to Phase 3.
3. Otherwise, keep `comments_to_address` and `comment_address_plan` inside this skill. Never invoke `plan-pr-comments` again or reload threads.

### 2b. Auto-review the plan (at most 2 rounds)

Run up to 2 review rounds with:

```bash
plan_review_result="$(
  node "$HOME/dotfiles/claude-skills/babysit-pr/scripts/run_auto_comment_plan_review.mjs" \
    --worktree-root "$worktree_root" \
    --pr-url "$pr_url" \
    <<<"$comment_address_plan"
)"
```

Parse strict JSON (`status`, `comments`, `overall_explanation`, `reviewers`):
- **Invalid JSON or `status == "blocked"`**: stop and return `BLOCKED: automatic comment plan review failed | PR: <url> | Error: <summary>`. Never implement an unreviewed plan.
- **`status == "approved"`**: stop reviewing and keep the current plan as `reviewed_comment_address_plan`.
- **`status == "revise"`**: revise only the plan to address every review comment while keeping one section per original item in `comments_to_address`.
  - After round 1: run round 2.
  - After round 2: apply the round 2 comments once, save as `reviewed_comment_address_plan`, and stop (no round 3).

### 2c. Reply to reply-only items and implement actionable items

1. For each `reply_only` section in `reviewed_comment_address_plan` whose item has `source: unresolved_thread`:
   - Skip it if the thread's last comment (`comments[-1].author`) is `comment_author_login`: an earlier run already replied and the thread is waiting on the reviewer. Count it as already replied.
   - Otherwise, set `reply_body` to the section's `Plan` text prefixed with the global GitHub pull request comment disclosure, using `comment_author_login`. Post it with:

     ```bash
     "$HOME/dotfiles/claude-skills/address-pr-comments/scripts/reply_to_review_thread.sh" \
       "$repo" "$pr_number" "<last_comment_id>" - <<<"$reply_body"
     ```

   - Do **not** resolve the thread.
   - If a reply fails, record the thread ID and error, continue with the next item, and report the failures in Phase 5.
2. Build `implementation_plan` by copying **only** the `implementation_needed` sections verbatim (heading, raw comment, decision, reasoning, plan) in original order.
3. Verify `implementation_plan` has zero `reply_only` sections; otherwise stop with `BLOCKED: failed to build actionable comment implementation plan | PR: <url>`.
4. If `implementation_plan` is empty, record the reply counts and continue to Phase 3.
5. Otherwise, invoke `code-implement-loop --skip-full-branch-review` once with `implementation_plan` as inline input, and save its full output as `comment_implementation_result`.
   - Do **not** block or stop here even if `comment_implementation_result` failed or blocked—carry its status/error into Phase 5 and continue to Phase 3 so CI validates the current PR head.

---

## Phase 3: Loop `dd-gitlab/*` CI Until Green

Repeat this loop until all `dd-gitlab/*` checks pass, then go to Phase 4.

### 3a. Poll until checks are terminal

```bash
checks_json="$(gh pr checks --repo "$repo" "$pr_url" --json name,workflow,state,bucket,link)"
ddci_status_checks_json="$(jq 'map(select(.name == "DDCI Status"))' <<<"$checks_json")"
dd_gitlab_checks_json="$(jq 'map(select(.name | startswith("dd-gitlab/")))' <<<"$checks_json")"
```

- **Sleep ~60s and repoll** if any of these hold:
  - zero `DDCI Status` checks exist, or any `DDCI Status` check has `bucket == "pending"` (orchestration may still add jobs);
  - zero `dd-gitlab/*` checks exist, or any `dd-gitlab/*` check has `bucket == "pending"`.
- **Exit the loop** once `DDCI Status` is terminal, at least one `dd-gitlab/*` check exists, none are pending, and all `dd-gitlab/*` checks have `bucket == "pass"`.

### 3b. Inspect and classify failures

1. Partition failed checks (`bucket == "fail"` or `"cancel"`) into:
   - `fetchable_failed_jobs`: `link` contains both `taskId=gitlab` and `taskExecutionId=`
   - `rollup_only_failures`: checks without `taskExecutionId=` (such as `dd-gitlab/default-pipeline`)
2. If `fetchable_failed_jobs` is empty, stop with `BLOCKED: rollup-only dd-gitlab failure without fetchable jobs | PR: <url>`.
3. For each job in `fetchable_failed_jobs`:
   - Fetch the log with `node "$HOME/dotfiles/scripts/fetch-mosaic-ci-log.mjs" "<mosaic-link>"` (source of truth for `web_url` and `trace_file`).
   - Read `trace_file` and extract: failing Bazel target or stage, failing test/command, concrete error/exception, and a concise summary.
   - Classify the job as **`likely caused by this PR`** or **`likely not caused by this PR`**. Treat these as `likely not caused by this PR` unless stronger evidence points to the PR:
     - checkout/bootstrap or runner environment failures before repo code runs
     - `gitretriever fetch failed` or source fetch / checkout cleanup failures
     - truncated logs with no concrete repo target, test, or command failure

### 3c. Remediate and re-poll

| Classification | Action |
| --- | --- |
| **Any job is `likely not caused by this PR`** | Refresh base first (do **not** run `code-implement-loop` yet): run `git fetch origin "$base_ref"` (stop as `BLOCKED` on failure). If the branch already contains `origin/$base_ref`, stop with `BLOCKED: external-looking dd-gitlab failure but branch already includes latest base | PR: <url>`. Otherwise run `git merge --no-ff "origin/$base_ref"`, resolve any conflict minimally, run minimum verification, run `commit-smart`, sleep ~60s, and re-poll. |
| **All remaining jobs are `likely caused by this PR`** | Invoke `code-implement-loop --skip-full-branch-review` with the raw failure context (PR URL, `web_url`, `trace_file`, and failure summary for each job) as the entire scope. If it blocks, stop with `BLOCKED: CI code-implement-loop failed | PR: <url> | Error: <summary>`. If it succeeds, re-poll CI. |

Example handoff to `code-implement-loop`:

```text
Fix the failing dd-gitlab CI jobs for PR https://github.com/DataDog/dd-source/pull/406053 only.

- dd-gitlab/test-all:unit
  PR: https://github.com/DataDog/dd-source/pull/406053
  GitLab job: https://gitlab.ddbuild.io/DataDog/dd-source/-/jobs/1620901756
  Trace file: /tmp/mosaic-ci-1620901756/job-1620901756.log
  Summary: //domains/assistant/apps/apis/assistant_api:py_default_test failed because test_background_worker.py::test_run_command_agent_populates_background_worker_payload raised TypeError: object MagicMock can't be used in 'await' expression
```

---

## Phase 4: Update PR Body

- If this `babysit-pr` run made **no code changes**, skip this phase and go to Phase 5.
- Otherwise, invoke `$HOME/dotfiles/claude-skills/pr-body/SKILL.md` with `pr_url`.
- Treat `UPDATED` and `SKIPPED` as success; stop on `BLOCKED`.

---

## Phase 5: Return Final Status

### Success (choose one)
- `SUCCESS: review comments processed (<actionable-count> actionable, <replied-count> replied, <already-replied-count> already replied), dd-gitlab checks green, and PR body updated | PR: <url>`
- `SUCCESS: review comments processed (<actionable-count> actionable, <replied-count> replied, <already-replied-count> already replied), dd-gitlab checks green, and PR body left unchanged because existing body is unmarked | PR: <url>`
- `SUCCESS: review comments processed (<actionable-count> actionable, <replied-count> replied, <already-replied-count> already replied), dd-gitlab checks green, and PR body update skipped because no code changes were made | PR: <url>`

If `code-implement-loop` ran for review comments in Phase 2c, append `| Comment implementation result: <status and exact error summary, if any>` (never convert that into `BLOCKED`).

If any reply failed in Phase 2c, append `| Reply failures: <thread ID and error for each>` (never convert that into `BLOCKED`).

### Blocked
- `BLOCKED: merge conflict check failed | PR: <url> | Error: <summary>`
- `BLOCKED: automatic comment plan review failed | PR: <url> | Error: <summary>`
- `BLOCKED: failed to build actionable comment implementation plan | PR: <url>`
- `BLOCKED: rollup-only dd-gitlab failure without fetchable jobs | PR: <url>`
- `BLOCKED: external-looking dd-gitlab failure but branch already includes latest base | PR: <url>`
- `BLOCKED: CI code-implement-loop failed | PR: <url> | Error: <summary>`
- `BLOCKED: <reason> | PR: <url>`
