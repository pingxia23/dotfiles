---
name: babysit-pr
description: "Babysit the GitHub PR associated with the current branch: resolve merge conflicts, handle unresolved review comments with `address-pr-comments --skip-human-approval` (its automatic plan review still runs), loop on `dd-gitlab/*` CI checks until green (merging latest base for external failures or using `code-implement-loop --skip-full-branch-review` for PR-caused failures), and update the PR body at the end."
---

# Babysit PR

Bring the current branch's GitHub pull request (PR) to green CI by running five sequential phases:

```text
[0. Preflight] -> [1. Merge Conflicts] -> [2. Review Comments (once)] -> [3. CI Loop until green] -> [4. PR Body] -> [5. Final Status]
                                                 |                                 ^
                                                 | (address-pr-comments            | (external failure: merge base + commit-smart)
                                                 |  --skip-human-approval)         | (PR failure: code-implement-loop --skip-full-branch-review)
                                                 +---------------------------------+
```

## Hard Rules

- Apply `# Global Rules` from your memory file before the rules below.
- Infer the PR from the current branch with `gh`, and require the local checkout to match it.
- Stay strictly in scope: merge conflicts against the base branch, unresolved actionable review comments, failing `dd-gitlab/*` CI jobs, and updating the PR body at the end.
- Handle PR review comments through `address-pr-comments`; never resolve a review thread.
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

1. Invoke `$HOME/dotfiles/claude-skills/address-pr-comments/SKILL.md` once with `--skip-human-approval --skip-full-branch-review` and no comment text.
2. Act on its result:
   - **`NOOP: no comments to address`**: record 0 processed comments and continue to Phase 3.
   - **`SUCCESS: ...`** or **`BLOCKED: code-implement-loop failed ...`**: save it as `comment_handling_result` and continue to Phase 3. A failed comment implementation does not stop babysitting, so CI validates the current PR head.
   - **Any other `BLOCKED: ...`**: stop and return it unchanged.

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
- `SUCCESS: review comments processed (<comment counts>), dd-gitlab checks green, and PR body updated | PR: <url>`
- `SUCCESS: review comments processed (<comment counts>), dd-gitlab checks green, and PR body left unchanged because existing body is unmarked | PR: <url>`
- `SUCCESS: review comments processed (<comment counts>), dd-gitlab checks green, and PR body update skipped because no code changes were made | PR: <url>`

`<comment counts>` is the `comments: ...` part of `comment_handling_result`, with any `| Not replied: ...` suffix, or `comments: none` when Phase 2 returned `NOOP`. If Phase 2 returned `BLOCKED: code-implement-loop failed`, append `| Comment implementation failed: <error>`. Never convert either into `BLOCKED`.

### Blocked
- `BLOCKED: merge conflict check failed | PR: <url> | Error: <summary>`
- `BLOCKED: automatic comment plan review failed | PR: <url> | Error: <summary>`
- `BLOCKED: failed to build actionable comment implementation plan | PR: <url>`
- `BLOCKED: rollup-only dd-gitlab failure without fetchable jobs | PR: <url>`
- `BLOCKED: external-looking dd-gitlab failure but branch already includes latest base | PR: <url>`
- `BLOCKED: CI code-implement-loop failed | PR: <url> | Error: <summary>`
- `BLOCKED: <reason> | PR: <url>`
