# Fluid Lab ledger

Written by the coordinator only. Input base for every row: HEAD `0c633c1`. "Code digest" is the SHA-256 (first 12 hex digits) of `git diff` excluding README and docs, plus the untracked files under Sources and Tests. The work was committed on branch `fluid-lab-g1` together with this ledger; the digest identifies the code in that commit.

| ID | state | owner | input revision + dirty-file digest | evidence | next action |
|---|---|---|---|---|---|
| B0 | done | coordinator | `0c633c1`, clean | [B0.md](B0.md) | none. Baseline HUD images were not re-captured; the visual baseline is from `49ddb91`. |
| BASE-FAIL | open (pre-existing) | unassigned | `0c633c1`, clean | [BASELINE-FAILURES.md](BASELINE-FAILURES.md) | Separate tasks: 2 Mac 3D alert tests, 1 iPhone landscape `reveal` test |
| A1 | done | coordinator | `0c633c1` + `b06043f1470c` | [A1.md](A1.md), [logs/probe-fixtures.log](logs/probe-fixtures.log), [logs/probe-seeded-pairs.log](logs/probe-seeded-pairs.log) | none |
| A2 | done | coordinator | `0c633c1` + `b06043f1470c` | [A2.md](A2.md) | none |
| A3 | done | coordinator | `0c633c1` + `b06043f1470c` | [A3.md](A3.md), [logs/probe-sampler.log](logs/probe-sampler.log), [logs/probe-regression.log](logs/probe-regression.log) | none |
| A4 | done | coordinator | `0c633c1` + `b06043f1470c` | [A4.md](A4.md), [logs/probe-legends.log](logs/probe-legends.log) | none |
| A5 | done | coordinator | `0c633c1` + `b06043f1470c` | [A5.md](A5.md), [captures/](captures/) | Confirm the root cause of the one-off "Pin pauses" failure if it recurs |
| G1 | passed (automated + simulator); hardware, accessibility settings and learner checks NOT TESTED | coordinator | `0c633c1` + `b06043f1470c` | [G1.md](G1.md), [logs/probe-timing.log](logs/probe-timing.log), [../../visual-fluid-lab-verification.md](../../visual-fluid-lab-verification.md) | **Paused for user check-in.** Next ready ID after the review: the first order after G1 in the agent plan. |
