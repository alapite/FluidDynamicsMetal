# Human evidence protocol (prepared at V1, completed for the combined laboratory at V10, plan order 10.2)

Status: **NOT TESTED.** No participant sessions or physical-device checks have been run. No outcome below may be filled in except from a session that was actually observed. Agents must not invent entries.

## Who to invite (when available)

- A newcomer with no fluids background
- A calculus student
- A physics undergraduate
- An engineering student
- An experienced CFD user

Record each participant's role only, never their name. Get consent before recording the screen or voice.

## Tasks (V10 candidate)

Read each task as written. Do not name a control, demonstrate a tool or say where to look. **Ask for a prediction first** and write it down before the participant touches the app. Start every task from a fresh launch. Note any help and exactly what it was.

| # | Say this | Ask first | Full answer (score 2) |
|---|---|---|---|
| 1 | “Two whirlpools are side by side. Find where the fluid is spinning the most.” | “Where do you expect it?” | Finds a core and backs it with a reading, not only its colour |
| 2 | “Is the fastest place also the place that spins the most? Show me.” | “What do you expect, and why?” | Compares two places at the same step and says that speed and spin are different quantities |
| 3 | “Show me the route one speck of fluid took, and the line the flow points along right now. Are they the same thing?” | “Will they match?” | Tells a history from a frozen instant, and says when the two differ |
| 4 | “Take a small patch of fluid and stretch it. What happened to its area?” | “Will it grow, shrink or stay the same?” | Sees a longer outline with nearly constant area, and attributes the small drift to the computation, not to the fluid |
| 5 | “Two settings make motion die away. Is either one the fluid being thick like honey?” | “Which one?” | Says motion damping is a per-step numerical fade, and that only the physical experiments have a viscosity with units |
| 6 | “The solver reports two leftovers after a step. What does each one tell you?” | “Should both be zero?” | Residual: how well the pressure equation was solved. Divergence: how much the corrected flow still creates or removes fluid |

**Score:** 0 = not completed or a wrong conclusion; 1 = completed with help, or a partly right explanation; 2 = completed unaided with a right explanation.

**Target:** at least 4 of 5 participants complete each of tasks 1–4 unaided. Report tasks 5 and 6 by background, without a pass mark. This is formative: five people can show where the app confuses, not measure how well it teaches.

### Follow-up tasks (from V1, optional)

- **Views:** switch between the three views and hide the panels. Did anything about the fluid change? (Expected: no.)
- **Input owner:** while the loop owns canvas input, try to add dye, then find the way back to the brush.
- **Grid resize:** resize the Mac window or rotate the device, notice the message and say whether the fluid was reset. (Expected: no.)

## Device and accessibility checks

| Check | Device / OS | Result | Notes |
|---|---|---|---|
| Physical iPhone gestures: drag, two-finger, tap probe | | NOT TESTED | |
| Physical iPad gestures, portrait and landscape | | NOT TESTED | |
| Real VoiceOver: view choice, Return to brush, probe Move actions, readouts | | NOT TESTED | |
| macOS 26 runtime (the agent host is macOS 27) | | NOT TESTED | |
| Display contrast of readouts and overlays | | NOT TESTED | |
| Faint ink remains distinguishable from background, and the two inks from each other | | NOT TESTED | |
| Largest accessibility text: everything readable and reachable | | NOT TESTED | Simulator journeys check that the pinned controls and instruments can be reached; comfort still needs a person |
| Full Keyboard Access through every instrument | | NOT TESTED | Automated tests cover menu shortcuts and the narrow Mac panel |

## Results

One row per participant and task. Put the 0/1/2 score and the prediction under “Unaided outcome”.

| Task | Device / OS | Participant role | Unaided outcome | Elapsed time | Misconception observed | Assistance given | Severity | Retest |
|---|---|---|---|---|---|---|---|---|
| | | | | | | | | |

Severity: **blocker** (cannot complete), **major** (completes with a wrong conclusion or substantial help), **minor** (hesitation or wording), **none**.
