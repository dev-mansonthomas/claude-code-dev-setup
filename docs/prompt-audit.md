# Prompt audit log

One row per run of `/claude-api prompt-audit` on this repository's instruction files (see the global
`CLAUDE.md` → *Prompt audit*). A session whose model no row covers proposes a new run.

| Date | Models | Scope | Outcome |
|---|---|---|---|
| 2026-12-24 | claude-opus-5-6, claude-sonnet-5-6 | `claude-config/CLAUDE.md`, `project-template/CLAUDE.md`, `claude-commands/*.md` | 5 findings, all applied: template `git-pr-merge` inline body (contradicted the global rule), bare "concise" in the global register, `caveman` only on request, Node and Python versions no longer pinned in prose |
