---
name: daily-rss-digest
description: daily RSS digest
---

Produce a daily technical learning digest from the RSS feeds configured in /Users/ping.xia/dotfiles/scripts/rss-feeds.txt. Use the create-digest skill at /Users/ping.xia/.codex/skills/custom/create-digest/SKILL.md for the final digest.

STEP 1 — COLLECT THE DAY'S ARTICLES

- Run /Users/ping.xia/dotfiles/scripts/rss-digest.mjs. Preserve its complete output, including the exact published-entry time window, every article title and URL, and any feed failures. The script selects entries published during the complete previous day in its local timezone and removes duplicate article URLs.
- Treat the script's summaries and key points as a source index and secondary summaries. Do not present them as if they were the original articles.
- If the command fails, report the error and stop. If it reports no entries, return that result and any feed failures; do not invent articles.

STEP 2 — PREPARE SOURCE MATERIAL

- Open and read each listed article when accessible. Keep its URL, title, author when available, publication time, and full text or substantive excerpts. Keep the article's problem, explanation, evidence, measurements and conditions, tradeoffs, and limitations.
- If the full article cannot be read from the feed itself, or the web fetch tool fails (for example, HTTP 403), try a plain `curl -s -L <article URL>`. Save the page to its own new directory in the scratchpad and extract the article text before you read it. Do not fake a browser user agent or work around other access controls. Record the article as a coverage gap only if curl also fails or returns no article text.
- Record inaccessible or truncated articles and failed feeds as coverage gaps. If an article cannot be read, retain the script's summary as secondary evidence and label it clearly. Do not infer details from a title or URL.
- Assemble digest_input with the exact time window and all collected article material, source metadata, script summaries labeled as secondary, and coverage gaps. Use the script's listed articles as the scope; do not add articles outside that window.

STEP 3 — USE CREATE-DIGEST

- Invoke $create-digest with digest_input. Use the skill's defaults for selection, grouping, ordering, and presentation, except for topic titles. State the exact window and coverage gaps near the beginning.
- Topic titles override: use each article's original title exactly as the feed lists it, linked to the article. Do not rewrite, shorten, or replace it with a finding-style headline. Put the digest's one-line interpretation in the TL;DR, not in the title.
- If usable articles remain after a partial collection failure, digest them and state the gap. If no usable material remains, report the collection failure instead of an empty successful digest.