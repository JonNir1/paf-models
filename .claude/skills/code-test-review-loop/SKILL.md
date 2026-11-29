---
name: code-test-review-loop
description: Run a looped Coder->Tester->Reviewer cycle on a coding task for this PAF/EMC2 repo until the Reviewer signs off ("ship") or a max-iteration cap is reached. The main session is the durable orchestrator: it keeps the three subagents warm (continued via SendMessage), carries a persistent open-issues ledger across iterations, runs autonomously, and reports once at the end. Use for "/code-test-review-loop <task>", "code/test/review until clean", "iterate on X with the agent loop". Pass iterations=1 (or single) for a single pass.
---

# code-test-review-loop (Claude Code Adapter)

1. **Read the shared specification first:** Read `.agents/skills/code-test-review-loop/SPEC.md` for the authoritative goal, inputs, loop pseudocode, open-issues ledger, stop conditions, guardrails, and consolidated final report schema.
2. **Claude Code harness bindings:**
   - **Spawning (Iteration 1):** Spawn each role once via the `Agent` tool (`subagent_type: Coder`, `Tester`, or `Reviewer`, defined in `.claude/agents/`), **without worktree isolation** so all three share the current working tree, inheriting the active session model.
   - **Sequential within an iteration:** `Coder` -> `Tester` -> `Reviewer` run sequentially so writers never race and `Reviewer` audits a stable post-Tester snapshot.
   - **Warm continuation (Iteration 2+):** Record each agent's ID/name from Iteration 1 and continue the same warm instance via `SendMessage` — never cold-re-spawn.
   - **Shell reminder for subagents:** `Bash` tool `Rscript` calls must set `R_LIBS_USER="$HOME/R_library/4.5"` (see `CLAUDE.md`).
