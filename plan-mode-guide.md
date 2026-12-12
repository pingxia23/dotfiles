# Plan Mode Guide

Use for non-trivial final proposed plans. Apply `## Writing Style` from `$HOME/dotfiles/claude-global.md` throughout.

## Core Rules
- **Separate changes from existing behavior:** Implementation steps must list *only* work to change. Never include "keep unchanged" steps. When surrounding behavior is needed for context, explicitly mark it **(unchanged)**.
- **Ground claims in evidence:** Back claims about existing behavior, caching, performance, or safety with an exact symbol, file path, test, command output, or doc link. Label anything unverified as an **Assumption**.
- **Be scannable:** Short bullets, no repetition across sections, no filler prose.

## Structure

Use these five sections:

1. **Problem** (1–2 bullets): What is wrong or missing, and the visible outcome after fixing it.
2. **Approach** (1–3 bullets): Chosen design and why it fits the codebase. Mention an alternative only if it has a real tradeoff. Call out migration, rollback, or backward-compatibility risks when relevant.
3. **Implementation** (numbered steps in execution/dependency order, grouped by behavior/subsystem rather than file):
   - Give each step a short action title plus the clearest compact representation:
     - `text` pseudocode block for branching, state transitions, control flow, or error paths (mark unchanged branches `(unchanged)`).
     - Short field list, schema, or table for config, docs, or mechanical wiring—do not invent fake control flow.
   - Put supporting code references and brief non-obvious reasons right under the step; do not restate the block in prose.
4. **Validation**:
   - Exact unit/integration test commands or targets and the behavior they prove.
   - Staging verification when applicable (for Datadog repos: exact `rapid td` test-drive steps and expected telemetry/behavior).
5. **Assumptions / Agreements** (omit if empty):
   - **Agreement:** explicit user decision or constraint.
   - **Assumption:** unconfirmed fact that could change the plan.
   - **Non-goal:** explicit scope boundary.
