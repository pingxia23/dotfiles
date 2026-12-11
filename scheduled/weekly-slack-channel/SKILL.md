---
name: weekly-slack-channel
description: weekly AI water-cooler
---

Produce a weekly technical learning digest from Slack channel C08V7DFTUMS. Prepare digest_input using the collection steps below. The create-digest skill is located at /Users/ping.xia/dotfiles/claude-skills/create-digest/SKILL.md.

Before drafting, apply the Writing Style section of $HOME/.codex/AGENTS.md.

TIME WINDOW

- Use America/New_York for every date and time calculation.
- Before any data access, check this task's prior messages and saved run-window record. If this run already has recorded boundaries, reuse them exactly. Do not recalculate the window on a retry or continuation.
- The window covers the one week before this run starts.
- If this run has no saved boundaries, get the current local date and time in America/New_York, truncated to the minute. Set the window end to that time. Treat the end as exclusive.
- Set the start to the same local clock time seven calendar days before the end. Treat the start as inclusive. Preserve the local clock time across daylight-saving changes.
- Before reading Slack, record the exact start and end with UTC offsets, and the corresponding Unix timestamps in this task and in a run-specific file under $HOME/.codex/automations/daily-slack-channel-digest/windows/, named by the window end as YYYY-MM-DDTHHMM.
- Reuse that record on every retry or continuation, even after more time has passed. Do not overwrite another run's record.
- Apply start <= message timestamp < end exactly, including when a search or API uses different boundary rules.
- State the exact local start and end times and timezone near the beginning of the digest.
- Example: if this run starts on October 28, 2026 at 10:14 AM EDT, the window is October 21 at 10:14 AM through October 28 at 10:14 AM.

STEP 1 — PREPARE SLACK MATERIAL

- Read all messages in Slack channel C08V7DFTUMS within the recorded time window. Paginate until every message in the window has been read.
- Identify each original top-level parent message. A reply also broadcast into the channel is not an independent parent; associate it with its original thread.
- Apply start <= parent timestamp < end only to original parents. Do not apply the time-window restriction to replies.
- Filter out an original parent message only if it has <= 5 replies AND <= 10 emoji reactions. Keep it for collection if it has > 5 replies OR > 10 emoji reactions.
- Count emoji reactions on the original parent only, summing the counts across all emoji types; do not count distinct emoji types or reactions on replies.
- Use reported reply and parent-reaction counts as the initial filter. For each candidate, read its complete thread and verify the actual total reply count and the parent's total emoji-reaction count. Apply the same combined filter to those verified counts. A parent with zero replies can qualify through reactions. If counts cannot be read or verified, record a coverage gap rather than treating an unknown count as zero.
- Include every reply in each retained thread, including replies posted after the parent-message window. Preserve their order and attribution.
- Prepare each retained parent with its original text, author, timestamp, Slack permalink, verified total reply count, verified parent emoji-reaction count, and associated reply texts and links. Record when counts were measured. Keep the source material, not just a summary.
- Record the scope, applied filter, and collection status, including any gaps. Do not perform final topic selection or ordering in this step.

STEP 2 — PREPARE LINKED-SOURCE EVIDENCE

- Open and read relevant Confluence pages, blog posts, GitHub pull requests or issues, design documents, benchmark reports, and other readable sources linked from retained discussions.
- Attach each source's URL, title, author when available, and fetched content or substantive excerpts to the relevant discussion.
- Preserve the problem, mechanisms, measurements and test conditions, tradeoffs, decisions, and limitations needed to support a technical digest. Label any summaries separately from original source text.
- Keep multiple linked documents associated with their original discussion. Record inaccessible or truncated sources so their limits remain visible.

PREPARE DIGEST INPUT

After Steps 1 and 2, assemble digest_input in the task context:

- Material: the retained original messages and complete replies, with authors, timestamps, permalinks, verified reply counts, verified parent emoji-reaction counts, and associated linked-source content.
- Scope: Slack channel C08V7DFTUMS and the recorded local start and end times, timezone, and inclusive/exclusive boundaries.
- Coverage: collection status, the applied parent-message and combined reply/reaction filters, and any missing or truncated evidence.
- Preferences: order by original-parent total reply count descending; use "Nothing interesting this week." as the empty-result text; write the page to ~/digests/<window-end-date>-dd-ai-watercooler.html and reply in this task with the skill's chat summary.

Use the skill's defaults for selection, grouping, maximum item count, evidence synthesis, and presentation.

COLLECTION FAILURES AND EMPTY INPUT

Record failed authentication, permissions, pagination, thread reads, or linked-source reads in digest_input's coverage metadata. If some material remains usable, pass it with those gaps so the skill can report partial coverage. If a collection failure leaves no usable material, report the failure and stop before Step 3. If collection succeeded but no parents passed the filters, return exactly "Nothing interesting this week." and stop before Step 3. Never treat a collection failure as an empty successful result.

STEP 3 — USE CREATE-DIGEST

Invoke $create-digest with digest_input.