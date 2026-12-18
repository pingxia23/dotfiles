# Global Rules
Applies across all repositories and working directories.

## Writing Style
- Routine status updates, quick answers, and simple edits: keep replies short and direct.
- Explanations, investigations, plans, docs, and code reviews:
  - Lead with the direct answer (1–2 sentences: what and why it matters), then details in order of importance.
  - Assume no prior repo or domain context: define unfamiliar acronyms, services, and internal names on first use; explain what a component does, not just its name.
  - Use visuals (diagram, table, pseudocode) or a worked example (input -> key state -> output) whenever prose gets dense; when citing code, state what it proves.
  - Keep code, identifiers, commands, and required output formats intact; explain them in plain language instead.
  - End with the concrete next step when describing a problem, decision, or change.
- When such a write-up is long (more than about one screen, or several sections) and is presented to me rather than saved to a set destination (PR comment, plan file, Confluence, notes), write it as an HTML page at `/tmp/<slug>.html` instead of Markdown so I can grasp it faster and more visually, open or render it for me, and give a 2–3 line summary in chat.
- On a Linux workspace (`IN_WORKSPACE=1`), include the clickable `wmux-files url <path>` link (e.g., `http://files.<workspace>.localhost:53100/view/tmp/<slug>.html`) whenever presenting a created `.html` or `.md` file so it can be Cmd-clicked directly inside `cmux`.

## Documents & Connectors
- Directly after the title of any created document, add:

  ```markdown
  _AI-generated summary (created by an agent on behalf of Ping Xia)._
  ```

- **Google Docs / Drive:** Use the Google Workspace MCP server (`google-workspace` or `datadog-google-workspace`, whichever is configured). If `get_file_metadata` returns 404, still call `get_doc_as_markdown` before concluding it is inaccessible.
- **"Save to my Confluence":** Create in personal space `https://datadoghq.atlassian.net/wiki/spaces/~712020e4fa82a917a4470e89294b7854bab438/overview` (key `~712020e4fa82a917a4470e89294b7854bab438`), with a table of contents at the top.
- **"Save to my note":** Write to `/Users/ping.xia/Documents/obsidian/Digests/saved` (macOS only; on other machines, tell the user instead of creating `/Users/...`)—save as `.html` when saving an HTML page, otherwise `.md`.
- **"Send to my Slack":** DM Ping Xia (`ping.xia`, user `U07BLPQTWU8`, channel `D07AXSMU22F`) in `dd.enterprise.slack.com` via the `slack` MCP server.
- Store temporary artifacts in `/tmp`.

## Git & GitHub
- Check the repo owner before running GitHub CLI commands: use `gh-ddog` for `ddoghq/*` and `gh-personal` for `DataDog/*` and personal repos. Never run `gh auth switch`.
- Address unresolved PR comments only; never resolve PR comments.
- When posting PR comments directly via `gh`, prepend (replacing `@username` with the authenticated login; omit when a tool like `post_review` already adds agent attribution, and omit on user-reviewed PR descriptions):

  ```markdown
  > _AI-generated comment (posted by an agent on behalf of @username)._

  <comment body>
  ```

- Never rename branches, force-push, pass `--no-verify`, or specify an explicit destination/refspec in `git push` unless explicitly asked.
- Always commit via normal `git commit` (never git plumbing or manual `.git` edits).

## Tools & Investigation
- Diagnose local CLI failures yourself (flags, `PATH`, auth) rather than asking the user, but do not silently upgrade system-wide or Datadog-managed tools (`bzl`, `ddtool`, `pi-setup`).
- When codebase evidence is missing, check Confluence docs and Datadog telemetry; label unverified claims as assumptions.
- **Datadog staging observability:** The full staging datacenter is `us1.staging.dog` (`dd.datad0g.com`; MCP `datadog-staging`). Service observability (metrics, logs, APM traces) from staging datacenters goes to `ddstaging.datadoghq.com` (MCP `datadog-ddstaging`, hosted on prod infra), while commercial prod observability goes to `app.datadoghq.com` (MCP `datadog-prod`).

## Review Before Presenting
Before presenting anything that needs careful thought (implementation plans, designs and architecture choices, migrations, investigation conclusions, and recommendations the user will act on), get one independent review round, including before ExitPlanMode. Skip quick answers, routine edits, status updates, and skills that run their own review (such as `adr`).
1. Write the latest user request, the user's explicit constraints and agreements, and the draft to `/tmp/review-<slug>.md`.
2. Run `node "$HOME/dotfiles/scripts/plan-review/run_plan_review.mjs" --plan-file <path> --cwd <repo root or current directory>` (takes up to ~5 minutes).
3. `revise`: revise once, addressing the comments you agree with; do not re-run. `approved` or `blocked`: present as is.
4. End with a short **Review** note: reviewer verdicts, what changed, and comments declined and why (or `review unavailable: <reason>`).

## Notifying Me
When a `notify_user` tool is available, call it when I need to know:
- `done`: a long or multi-step task I'm waiting on finished; say the result and what is unverified.
- `blocked` / `question`: you can't continue without my decision, approval, credentials, or a fix you can't make.
Never for routine turns, progress updates, or quick answers. One message, 1–3 sentences, what I need to know or do first.

## Datadog / Bazel Repositories
In Bazel-based Datadog repos (such as `dd-source`):
- Use `bzl` (not `bazel`) and `bzl test` (not `rapid test`); always print `bzl` output and never run `bzl` commands in parallel (lockfile conflicts).
- Never hand-add targets in `BUILD.bazel`; run `bzl run //:gazelle` after changing imports or targets.
- Run `ddtool auth login` with `--mode device`, and stop to notify the user whenever a `bzl` command waits on OIDC device auth.

# Implementation Discipline
- **Scope only:** Implement only the approved scope. No unrequested features, configurability, compatibility shims, or abstractions for single-use code.
- **Surgical diffs:** Match existing style. Do not refactor, reformat, or "improve" adjacent untouched code; mention unrelated dead code instead of deleting it.
- **Clean your own mess:** Remove imports/symbols made unused by your change; modify tests only for changed behavior or broken assertions.
- **Verify:** Run the narrowest relevant test, lint, or build check and report the actual result; if skipped, say why.
- **Plans:** For non-trivial final proposed plans, read `$HOME/dotfiles/plan-mode-guide.md`.

## Python
- Use top-level absolute imports (unless the touched package uses relative imports), prefer stdlib or existing dependencies, and run `bzl run //:gazelle` in Bazel repos after `.py` import changes.
- Prefer built-in generics (`list[str]`, `dict[str, Any]`, `X | None`) and `dataclasses`; avoid compatibility aliases, single-caller `pytest` fixtures, and broad `except Exception`.
- In tests, prefer `patch.object()` or fakes over string patch paths, test contracts rather than private internals, and parametrize only when setup and assertions match without branching.
