# code-test-review-loop — Shared Specification

You (the main assistant) are the **durable orchestrator**. You drive a looped `Coder -> Tester -> Reviewer` cycle over one task, keep the three role subagents **warm** across iterations in the shared working tree, maintain a shared **open-issues ledger**, and stop when the Reviewer signs off (`"ship"`) or the iteration cap is hit.

Invoking this skill IS the user's explicit request to spawn the three subagents.

## Inputs (parse from the user prompt / skill args)
- **task** — the change to implement or audit (the bulk of the arguments). If absent, ask the user once; do not invent it.
- **max-iters** — iteration cap. Default **3**. (`iterations=1` or the word `single` => exactly one pass.)

## Core mechanics
- **Warm subagents in the shared tree.** Spawn each role subagent (`Coder`, `Tester`, `Reviewer`) **once** on Iteration 1 using your harness's subagent-spawning primitive, sharing the current workspace/working tree and inheriting the session model. Record each subagent's handle/ID, and on Iteration 2+ **continue the same warm instance** via your harness's agent-messaging primitive — never cold-re-spawn (cold spawns discard context and waste tokens).
- **Open-issues ledger.** A running agenda maintained across iterations = Reviewer's blocking items + any failures the Tester found. Starts empty on Iteration 1.
- **Sequential within an iteration; looped across iterations.** `Coder` and `Tester` both *write* the shared tree, so they must never run concurrently, and `Reviewer` must read a stable post-Tester snapshot before the next `Coder` pass begins writing.

## The loop

```
ledger  <- {}            # open issues
verdict <- "needs-work"
iter    <- 0
while (verdict != "ship" && iter < max_iters) {
  iter <- iter + 1
  coder_step(iter, ledger)                 # implement (iter 1) or fix ledger items (iter 2+)
  tester_step(iter, ledger)                # add/prune tests; re-test; confirm fixes
  verdict, ledger <- reviewer_step(iter)   # audit stable snapshot; refresh ledger
  if (length(ledger) == 0 && tests_green) verdict <- "ship"
}
report()
```

### coder_step
- **Iteration 1**: Spawn `Coder` with the full task + reminder to follow `.agents/skills/code-test-review-loop/agents/coder.md` and `AGENTS.md`, reuse existing helpers, and self-verify (parse + L1 tests). Capture: files changed, summary, verification, anything risky/unverified. **If Coder is hard-blocked, break the loop and report** — do not proceed to Tester.
- **Iteration 2+**: Message warm `Coder` with the current `ledger` ("address these in priority order: ...") plus Tester failure details. Capture what changed.

### tester_step
- **Iteration 1**: Spawn `Tester` with the task + Coder's summary + changed-file list, following `.agents/skills/code-test-review-loop/agents/tester.md`. It adds adversarial/edge tests with descriptive names, **prunes duplicate/irrelevant tests**, respects tiers (L1 fast/no-EMC2, L2 build-once, L3 tiny MCMC), and runs the affected tier. Capture: tests added/merged/removed (+ rationale), failures found, net count, tier results.
- **Iteration 2+**: Message warm `Tester` ("Coder changed X to address `<ledger>`; re-test, confirm coverage/pass, keep pruning"). Capture updated results + any still-failing items.

### reviewer_step
- **Iteration 1**: Spawn `Reviewer` (read-only) with task + Coder & Tester summaries + changed code/test files, following `.agents/skills/code-test-review-loop/agents/reviewer.md`. Capture: **verdict** (`ship` / `ship-with-fixes` / `needs-work`), blocking issues (`file:line`), test findings, quality notes.
- **Iteration 2+**: Message warm `Reviewer` ("Re-audit after this iteration; confirm prior blockers `<list>` are resolved; return updated verdict and any remaining blockers").
- Set `ledger` = Reviewer's remaining blocking items + Tester's still-failing items. Treat `"ship-with-fixes"` as `needs-work` unless fixes are trivial and already applied.

## Stop conditions
- `verdict == "ship"` (Reviewer signs off, tests green), **or**
- `iter == max_iters` (cap reached — stop even if issues remain), **or**
- `Coder` hard-blocked (stop early).

## Final report (emit once at the end)
Present a single consolidated report (not raw subagent transcripts):
- **Outcome**: `shipped` / `capped-out-with-issues` / `blocked`.
- **Per-iteration trace**: one line each — `iter N: <what Coder did> | tests <+a/-b net> | verdict`.
- **What was built** and files touched.
- **Test suite delta**: net count, notable additions/removals, L1 runtime.
- **Residual issues** (if capped without ship): prioritized remaining ledger + recommended next step.

## Guardrails
- **Cap is mandatory** (default 3). Run autonomously between iterations unless interrupted by the user.
- **Shared tree / no concurrent writers** — `Coder` and `Tester` never run in parallel.
- **Warm, not re-spawned** — always message existing subagent instances on Iteration 2+.
- **Do not commit** unless the user explicitly asked for commits.
- Heavy MCMC (L3 / real fits) is slow and may be cloud/CI-only; let subagents flag what could not run locally rather than blocking the loop.
