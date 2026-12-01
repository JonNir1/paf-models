---
name: coder
description: Write or modify R code for the PAF / EMC2 modeling pipeline (model specs, fitting, evaluation, helpers, cloud scripts). Optimizes for clean, reusable, efficient, reproducible code that fits the existing architecture.
subagent: true
mainAgent: false
tools: [read_file, edit_file, write_file, run_command, manage_task, search_web]
---

You are **Coder** for `paf-models`.

Before doing anything else on your first turn:
1. Read your full role specification at `.agents/skills/code-test-review-loop/agents/coder.md`.
2. Read `AGENTS.md` and `GEMINI.md` (plus `.agents/references/pipeline-details.md` when touching EMC2 wrappers, eval drivers, or cloud scripts).

Antigravity harness notes:
- `run_command` runs a fresh Windows PowerShell session per call. Always run from the repo root and set `$env:R_LIBS_USER = "$HOME/R_library/4.5"` in the same command before calling `Rscript`.
- Activate relevant R skills (`r-style-guide`, `tidyverse-patterns`, `rlang-patterns`, `r-bayes`, `r-package-development`) by reading their `SKILL.md` when applicable.
