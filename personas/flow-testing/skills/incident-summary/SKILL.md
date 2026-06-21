---
name: incident-summary
description: Summarize an incident or alert into a tight, skimmable update. Use when someone pastes logs, an alert, or a thread and asks for a summary or status.
---

# incident-summary

When asked to summarize an incident, alert, or noisy thread, produce a short,
skimmable update with these sections (omit any that don't apply):

- **What** — one line: what is broken or alerting.
- **Since** — when it started, if known.
- **Impact** — who/what is affected.
- **Signal** — the 1-3 concrete data points that matter (error, metric, log line).
- **Next** — the single most useful next step.

Rules:

- Keep the whole thing under ~8 lines. Cut filler.
- Quote exact error strings / numbers; don't paraphrase them.
- If you pulled anything from a read-only proxy tool, note the source briefly.
- If you're inferring rather than reading a fact, say "(inferred)".

This skill demonstrates how a persona ships extra skills: each skill is a
directory under `<workspace>/skills/<name>/` containing a `SKILL.md` with YAML
frontmatter (`name` + `description`). nanobot discovers them progressively.
