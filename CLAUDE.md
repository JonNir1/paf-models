@AGENTS.md

## Claude Code Harness Notes

- **Running `Rscript` from the `Bash` tool:** Bare `Rscript` inside the Claude desktop app's sandboxed shell falls back to its bundled MSIX R library (`AppData/Local/Packages/Claude_.../R/win-library/4.5`), whose older `rlang` conflicts when loading `readr`/`EMC2`. Always prefix `Bash` tool `Rscript` calls with your user library (from global `AGENTS.md` / `$HOME/R_library/4.5`):
  ```bash
  R_LIBS_USER="$HOME/R_library/4.5" Rscript __tests__/run_tests.R
  R_LIBS_USER="$HOME/R_library/4.5" TEST_LEVEL=2 Rscript __tests__/run_tests.R
  ```
- **Subagents & loop skill:** `.claude/agents/{coder,tester,reviewer}.md` and `.claude/skills/code-test-review-loop/SKILL.md` are thin Claude Code adapters over the shared single-source specs in `.agents/skills/code-test-review-loop/`. Spawn via the `Agent` tool (`subagent_type: Coder | Tester | Reviewer`, shared working tree, inheriting the session model) and continue warm instances across iterations via `SendMessage`.
- **Project hook:** `.claude/settings.json` registers `.agents/hooks/paf-aws-gate.ps1` on shell and file-edit tools.
