---
name: code-test-review-loop
description: Run a looped Coder -> Tester -> Reviewer cycle on a coding task for this PAF/EMC2 repo until the Reviewer signs off ("ship") or a max-iteration cap is reached. Keeps the three subagents warm across iterations, carries a persistent open-issues ledger, and reports once at the end. Use for "/code-test-review-loop <task>", "code/test/review until clean", or "iterate on X with the agent loop" (pass iterations=1 or single for one pass).
---

# code-test-review-loop (Gemini / Antigravity Adapter)

1. **Read the shared specification first:** Read `.agents/skills/code-test-review-loop/SPEC.md` for the authoritative goal, inputs, loop pseudocode, open-issues ledger, stop conditions, guardrails, and final report schema.
2. **Antigravity harness bindings:**
   - **Spawning (Iteration 1):** Launch each role once via `invoke_subagent` with `TypeName` set to `"coder"`, `"tester"`, or `"reviewer"`, `Workspace: "inherit"` (shared working tree), and `Model: "inherit"`.
   - **Sequential async execution:** `invoke_subagent` and `send_message` run asynchronously with reactive wakeup. Within each iteration, launch **only one** active step (`coder`, then `tester`, then `reviewer`), stop calling tools to wait for its completion message, and only then trigger the next step so writers never race and `reviewer` reads a stable snapshot.
   - **Warm continuation (Iteration 2+):** Reuse the recorded `conversationId` from Iteration 1 via `send_message(Recipient: <conversationId>, Message: ...)` — never cold-re-spawn via `invoke_subagent`.
   - **Fallback if plugin subagents are disabled:** Call `define_subagent` using the shared role prompt in `.agents/skills/code-test-review-loop/agents/{coder,tester,reviewer}.md` (`EnableWriteTools: true` for `coder`/`tester`, `false` for `reviewer`, plus `run_command` via `self` if `reviewer` needs to run L1 tests).
   - **Shell reminder for subagents:** `run_command` runs Windows PowerShell (`$env:R_LIBS_USER = "$HOME/R_library/4.5"; Rscript __tests__/run_tests.R`).
