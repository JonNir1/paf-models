@AGENTS.md

## Gemini / Antigravity Harness Notes

- **Running `Rscript` in PowerShell (`run_command`):** Each `run_command` call executes in a fresh Windows PowerShell session (environment variables and `cd` do not persist across calls, and bash inline `VAR=val cmd` syntax is invalid in PowerShell). Set `$env:R_LIBS_USER` (using `$HOME/R_library/4.5` or your global `AGENTS.md` library path) in the same command:
  ```powershell
  $env:R_LIBS_USER = "$HOME/R_library/4.5"; Rscript __tests__/run_tests.R
  $env:R_LIBS_USER = "$HOME/R_library/4.5"; $env:TEST_LEVEL = "2"; Rscript __tests__/run_tests.R
  ```
- **Subagents & loop skill:** `.agents/plugins.json` mounts `.gemini/plugins/paf-dev/`, registering the `coder`, `tester`, and `reviewer` subagents and the `code-test-review-loop` skill (backed by the shared single-source specs in `.agents/skills/code-test-review-loop/`). Spawn subagents in the shared workspace (`Workspace: "inherit"`, `Model: "inherit"`) via `invoke_subagent` and continue warm instances across iterations via `send_message`.
- **Project hook:** `.agents/hooks.json` registers `.agents/hooks/paf-aws-gate.ps1` on `run_command` and file-edit tools.
