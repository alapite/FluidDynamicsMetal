# Visual Fluid Lab — release verification log

This log covers the plan in `docs/plans/2026-12-15-fluid-lab-agent-plan.md`. The ledger is `docs/verification/fluid-lab/STATUS.md`.

## G1 — Speed-and-spin inspector (2026-12-15)

**Result: passed for the automated and simulator criteria.** Full report: [verification/fluid-lab/G1.md](verification/fluid-lab/G1.md).

- **Question taught:** is fast motion the same as spin? In the Two interacting vortices lesson at step 0, the rim of the left vortex at cell (63,127) moves at 0.990 cells/step with ω = −0.0361 per step. The core at (89,127) moves at only 0.0683 but has ω = −0.122. Opposite rotation reverses the right core to ω = +0.0832.
- **Numerical truth:** the production curl shader matches an independent reference exactly on four fixtures. Probe readings equal independent texture readback, and the hand calculation reproduces the displayed value.
- **Non-interference:** with Inspect on and off, the simulation and tracer state are bitwise identical at steps 0, 1, 100 and 600.
- **Cost:** the probe's GPU p95 is 1.017× baseline, within the 1.10 budget, with no new device memory beyond 168 B of results.
- **Matrix:**
  - builds pass
  - integration suite: 56 OK
  - Mac: 74 pass, plus the 2 pre-existing failures
  - iPhone: 15 pass, plus the 1 pre-existing failure
  - iPad: 16 pass
  - `git diff --check` clean
- **NOT TESTED:**
  - physical iPhone or iPad
  - the macOS 26 runtime (the host runs macOS 27)
  - VoiceOver actions, Reduce Motion, large text and Mac arrow keys with automation or real settings
  - the five-learner protocol

User steps and units: `README.md`, section "Speed and spin inspector".
