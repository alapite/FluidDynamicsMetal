# FluidDynamicsMetal

[![CI](https://github.com/alapite/FluidDynamicsMetal/actions/workflows/ci.yml/badge.svg?branch=master)](https://github.com/alapite/FluidDynamicsMetal/actions/workflows/ci.yml)

Interactive Metal fluid simulation for **macOS 26 on Apple Silicon** and **iOS/iPadOS 26**. The Xcode project requires Swift 6.2 or later, uses Swift 6 language mode with complete concurrency checking, and has separate Mac and iOS app schemes.

![fluiddynamics](https://github.com/andreipitis/FluidDynamicsMetal/blob/master/FluidDynamicsMetal.gif?raw=true)

## Project layout

```text
Sources/
  Shared/       Simulation state, renderer, Metal helpers and shaders
  macOS/        Mac app code, storyboards, assets and configuration
  iOS/          iPhone/iPad app code, storyboards, assets and configuration
Tests/
  Unit/         Simulation state and renderer contact tests
  UI/macOS/     Mac HUD tests
  UI/iOS/       iPhone/iPad HUD tests
  Integration/  Python build/bundle checks and Swift GPU harnesses
```

The Xcode project and `build-macos.sh` remain at the repository root. Shared sources compile directly into both app targets. Existing scheme and target names are unchanged.

## Build and run

Open `FluidDynamicsMetal.xcodeproj` with Xcode 26 or later (Swift 6.2+). Install Xcode's Metal Toolchain if the build reports it missing: `xcodebuild -downloadComponent MetalToolchain`. From the project root, build both existing schemes without Swift-version or deployment-target overrides:

```bash
xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

All app and test targets use `SWIFT_VERSION = 6.0`, the Xcode setting for Swift 6 language mode; the compiler version comes from the selected Xcode toolchain. Rendering resources are explicitly isolated to `MainActor`, including the MetalKit delegate conformance. The Mac event monitor uses Swift 6.2 isolated teardown, and GPU completion captures only its thread-safe semaphore.

For a reusable Mac app at the project root, run `./build-macos.sh`, then `open -a "$(pwd)/FluidDynamicsMetalOSX.app"`. The script builds into ignored `.build/` and copies the app to `FluidDynamicsMetalOSX.app`.

Run `./build-macos.sh clean` to remove `.build/` and the copied app, or `./build-macos.sh rebuild` to clean and then build again. Cleanup is limited to those two paths in this checkout; Xcode's global DerivedData is preserved. Use `./build-macos.sh --help` for usage.

For iPhone or iPad, select the **`FluidDynamicsMetaliOS`** scheme in Xcode and choose an available **iOS 26** iPhone or iPad simulator as the run destination. Discover current destinations with `xcrun simctl list devices available`; avoid copying a device ID from a prior machine. For command-line UI tests, substitute that device's ID:

```bash
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetaliOS -configuration Debug -destination 'platform=iOS Simulator,id=<chosen-id>' CODE_SIGNING_ALLOWED=NO
```

Mac state and HUD tests run with:

```bash
xcodebuild test -project FluidDynamicsMetal.xcodeproj -scheme FluidDynamicsMetalOSX -configuration Debug -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO
python3 -m unittest discover -s Tests/Integration -p 'test_*metal.py'
python3 -m unittest -v Tests.Integration.test_renderer_correctness
```

Run the Metal regression check after a fresh Mac Debug build. An arm64 build on a newer Mac does **not** establish that the app launches on macOS 26; see the pending [macOS 26 runtime check](.planning/phases/01-modern-mac-baseline/01-HUMAN-UAT.md).

Run build-setting checks with `python3 -m unittest Tests.Integration.test_phase02_settings`. To include bundle installation and launch checks on iPhone and iPad simulators, build both Debug schemes first, then run `python3 -m unittest discover -s Tests/Integration`. Integration checks locate the project and Swift harnesses relative to their own files; they can also be run directly from another working directory.

## Find your way around

| To… | Go to |
|---|---|
| Stir freely | **Free Play**, the launch screen |
| Follow a guided question | The **Experiments** menu, or **Learn** in Free Play |
| Measure what is on screen | **Investigate** ([views](#explore-learn-and-investigate)) |
| Compare two runs, prescribe a velocity or use a real viscosity | The matching switches in Free Play. The fluid you stirred waits, paused, and comes back when you close them |
| See only the fluid | **Hide panels** |

**Pause**, **Step** and **Restart** always act on the experiment on screen. While a physical or prescribed experiment covers Free Play, they never advance the fluid underneath. If you resize the window or rotate the device meanwhile, the fluid moves to the new grid, with a notice, when you return.

### Experiment catalogue

| Experiment | Ends at | Question to test |
|---|---|---|
| Free Play | — | What happens to a parcel inside a vortex you made? |
| Dye carried by a flow | 600 steps | Do a path, a streamline and a streakline agree? |
| Two interacting vortices | 600 steps | Is fast motion the same as spin? |
| Stretching dye by stirring | 600 steps | Can a patch lengthen without growing? |
| Prescribed: rotation, saddle, steady and oscillating double gyre, your own formula | 2π P or 20 P | Can stirring be undone? |
| Physical: decaying swirl | 1 T | How fast does viscosity remove energy? |
| Physical: channel flow | 8 T | When does the profile stop changing? |
| Physical: cylinder, Re 20 or 100 | 6 or 12 T | When does a wake start to swing? |
| Physical: Kelvin–Helmholtz shear | 1 T | Does sideways motion grow? |
| Physical: Couette flow | 8 T | How does a moving wall drag fluid along? |
| Physical: Lamb–Oseen vortex | 1 T | Where does the fastest ring go? |
| Physical: lid-driven cavity (128² only) | 22 T | Which way does the box turn? |
| 3D Dye Advection (Mac) | 1,200 steps | When dye leaves the slice, has it disappeared? |
| 3D Vortex Ring (Mac) | 120 steps | Which way does a ring move? |

### Units

| Where | Length | Time | Notes |
|---|---|---|---|
| Free Play, lessons, two-run comparison | cells | steps | A step is not a second. Swirl enhancement and motion damping are numerical controls, not viscosity |
| Prescribed velocity | formula units | P | No pressure solve |
| Physical experiments | L | T | Viscosity ν in L²/T; only benchmarked settings are offered |
| Mac 3D | cube widths or cells | steps | Curl levels are in inverse simulation-time units |

These systems cannot be converted into one another.

## Learning with the simulation

Launch opens a running **Free Play** canvas with Tuning collapsed. A short demonstration shows two dye strokes curling into a vortex, then holds the final image. With Reduce Motion enabled, the final image appears immediately. Touch or click the canvas to dismiss the demonstration and start with fresh fluid, or choose a simulation control. Drag to add dye and motion. Choose a lesson from the illustrated **Experiments** menu:

- **Dye carried by a flow:** predict where a patch travels, then compare the three initial speeds after the same number of steps.
- **Two interacting vortices:** compare same and opposite rotation.
- **Stretching dye by stirring:** compare gentle, normal, and strong stirring of a narrow stripe.

Advection opens with sparse particles and trails, the vortex lesson opens with sparse arrows, and stretching opens with the field alone. The dye view uses a square-root brightness scale to reveal faint dye. Each of the three 2D lessons opens paused at **Step 0**, with its question and explanation visible. **Run**, **Pause/Resume**, and **Step** let you inspect its progress. These 2D lessons stop at 600 steps. **Restart experiment** (**Restart** on iPhone and iPad) preserves the adjustment and display choices, resets everything, and pauses. Changing the adjustment also restarts. Freehand injection is disabled in lessons; canvas pause and field-cycle gestures remain available. In advection and stretching, pause after at least one step and turn on **Show starting outline** in the **Dye concentration** view to compare the dye with its original shape.

**Reset fluid** clears Free Play fluid, particles, trails, and pending input while preserving tuning, views, and the pause choice. Returning from a lesson creates an empty running Free Play canvas and restores this session's Free Play preferences. Settings reset at launch; the Mac panel position remains persistent.

| View | Reading the image |
|---|---|
| Dye concentration | Black → blue → pale cyan means less → more dye. |
| Velocity | Dark purple → teal → yellow means slower → faster; arrows show direction. |
| Vorticity | Orange means clockwise; grey zero; blue anticlockwise. |
| Pressure | Blue is below the spatial mean; grey average; orange above it, in simulation units. |

Speed, curl, and pressure colour scales adjust to each frame unless you lock them with the speed-and-spin inspector (below). They are qualitative views, not calibrated measurements. Optional **Velocity arrows** can appear on every field. **Particles** are passive markers; **Trails** show their recent paths. Hiding particles also hides trails, but markers and history continue evolving.

Free Play tuning defaults are **Force 50%, Dye 40%, Swirl enhancement 20%, Dye fading 17%, Motion damping 17%**. The last two controls are independent: 0% retains 1.0 per step, 17% retains 0.998, and 100% retains 0.9905. Zero disables explicit decay, though numerical advection still smooths details.

### Speed and spin inspector

**Is fast motion the same as spin?** Open **Two interacting vortices** and turn on **Inspect speed and spin** (also available in Free Play). While Inspect is on, clicking or tapping the canvas chooses a cell instead of adding dye, pausing or cycling fields; turn it off to restore those gestures. On Mac, the arrow keys move the cell when the canvas has focus; with VoiceOver on iPhone and iPad, use the canvas's **Move probe** actions.

Exact reproduction from launch, on any platform:

1. Choose **Two interacting vortices**. It opens paused at **Step 0** with **Same rotation**.
2. Turn on **Inspect speed and spin**. Answer the prediction (**At the centre** or **Where it moves fastest**).
3. Press **Core**: the left vortex core, cell (89, 127), reads speed 0.0683 cells/step and curl ω = −0.122 per step (clockwise).
4. Press **Pin as A**, then **Rim**: cell (63, 127) reads speed 0.990 and ω = −0.0361. The comparison line reports that B moves faster while A spins faster, both at step 0.
5. Press **Why?**, then turn on **Show calculation** to see the four neighbours of the current cell, the substitution into ω ≈ [v(right) − v(left)]/2 − [u(top) − u(bottom)]/2, and the solver value. For the core: [(+0.00249) − (+0.118)]/2 − [(+0.0964) − (−0.0322)]/2 ≈ −0.122.
6. Choose **Opposite rotation**, **Right vortex** and **Core**: cell (166, 127) now spins anticlockwise (ω = +0.0832).

The arrow at the selected cell shows velocity; its length is relative to the speed colour scale. The wheel stays fixed at the cell and turns at the local spin ω/2 radians per step while the simulation runs. When paused, or with Reduce Motion on, it stops turning and shows a static arc: blue for anticlockwise, orange for clockwise. Pinned reading A is drawn with a double ring. **Pin as A** pauses and saves the reading once it represents the current step. **Step**, **Resume**, **Restart** and adjustment changes clear A, so A and B are always compared at the same step. **Lock speed/curl colour scale** fixes the current range, so a given value keeps its colour as the field changes; values outside the range are striped. Turning Inspect off or changing lesson restores Auto scaling.

Units are solver units: velocity in cells per step, curl and spin per step, cell spacing 1. Positive curl is anticlockwise with y up. Edge cells have no centred stencil, so their curl is shown as unavailable. Inspecting never advances or perturbs the solver: with Inspect on and off, velocity, dye, curl, pressure and particle history are bitwise identical at steps 0, 1, 100 and 600. See `docs/visual-fluid-lab-verification.md`.

These are two-dimensional qualitative demonstrations. Each step solves for pressure with 20 red-black over-relaxation sweeps (40 passes), and passive markers move with the pressure-corrected velocity. The counter measures steps, not physical time. Repeatability means matching settings and step counts on the same implementation and device; playback duration depends on render callbacks and GPU load. For a viscosity with units, walls and an obstacle, use the separate [physical experiments](#physical-experiments-how-does-viscosity-change-a-flow); to run a motion backwards, use [prescribed velocity](#prescribed-velocity-can-you-undo-stirring).

### Quantitative fields and vortex anatomy

1. Pause **Two interacting vortices** at step 0. In **Investigate**, turn on **Quantitative colour**, select **Speed** and choose **Lock**. Predict which speeds will be clipped if the range halves. Press **Range ÷ 2**. Stripes identify values above the new maximum; the probe still reads the original speed. Turn on arrows to compare direction and speed. Use **Auto** to follow the field again.
2. Where will a material square stretch? Select **Okubo–Weiss W**, predict a location, then show the material grid and step. Orange means strain dominates locally, blue means rotation dominates. A particle can leave that region, so W alone cannot predict its whole trajectory. Contours are solid for positive levels and dashed for negative ones. Pause to see labels where space permits.
3. In **Free Play**, open the physical **Decaying swirl** and stay paused at time zero. Will velocity cross the ψ contours? Enable **Paused streamfunction ψ**. The reconstructed velocity lies along the contours. Check the reported relative error, then step and enable it again. Nonperiodic experiments do not offer this reconstruction.

See the [quantitative field contract](docs/field-contract.md). After building the Mac app run `python3 -m unittest discover -s Tests/Integration -p test_vision_fields.py -v`.

### Three experiments in Investigate

Use **Pause** and **Step** for a static comparison. These instruments use cells and steps.

1. In **Dye carried by a flow**, enable the dashed streamline and solid trail. Will continuous releases follow the same curve? Enable **Dotted streakline**, make a prediction and step 30 times. Move the seed one notch. The release count returns to one without rewinding the fluid. The dots represent different particles now; the solid line records one particle at different times.
2. In **Two interacting vortices**, choose **Opposite rotation**. Will the spins cancel? Enable **Show circulation loop → Edit polygon → Rectangle**. Compare the boundary and curl sums, then move one vertex right. The centred rectangle encloses opposite spins symmetrically; nudging a vertex changes their balance. Compare absolute errors near zero.
3. In **Stretching dye by stirring**, turn on **Record flow histories**. Step once, choose **Uniformity**, and set the dye baseline. Will the score rise? Step again and use **Previous** to compare without rewinding. A score of 0.5 means variance halved; dye loss alone can also do that.

See the [instrument contract](docs/instrument-contract.md) for sampling limits and checks.

### Material grid, streamlines and circulation loop

These lesson tools sit below the speed-and-spin inspector. Each tool asks for a prediction before it shows a number. **Why?** explains the result, and **Show calculation** shows the arithmetic. While a canvas tool is on (**Select cell**, **Place seed**, or the circulation loop), clicking or tapping the canvas works the tool instead of adding dye, pausing or cycling fields. Every canvas action also has a button (◀ ▶ ▲ ▼, − +), so you can use keyboard, Full Keyboard Access or VoiceOver without drawing. Restart and adjustment changes keep the tools but clear old readings. Changing lesson resets the tools.

**Can a patch get much longer without getting bigger?** (Stretching dye by stirring)

1. Choose **Stretching dye by stirring**, then **Strong**. Turn on **Show material grid**: an 8×8-cell lattice of material lines, with its faint dashed starting outline.
2. Choose a prediction. The readout appears: **Cell (4, 4) · step 0 · Area A/A₀ = 1.000 · outline length ×1.00 · Reliable**.
3. Press **Step** 100 times (or run and pause). With Strong stirring the default cell has become a long crescent: its outline is ×1.39 longer while A/A₀ ≈ 1.04. With Gentle at step 100 it reads 1.006 and ×1.04; by step 180 Gentle reaches ×1.30 at 1.002.
4. Use ◀ ▶ ▲ ▼, or turn on **Select cell by clicking or tapping** and click a cell. Keep running: outlines that fold, leave the domain or are too coarse to measure are labelled **Unreliable** with the reason, instead of a number you should trust.

The grid moves exactly like the passive markers. In an ideal incompressible fluid a cell's area would stay fixed while its outline grew. The solver removes divergence closely but not exactly, so a reliable reading stays within a few percent of 1 (at most 4% for the default cell under Strong stirring). Exact sheared, rotated and stretched lattices keep their area within 0.0002%, so that small drift is the solver's, not the measurement's. Dye brightness cannot measure area.

**Does a marker follow the line the flow points along right now?** (any lesson)

1. Choose **Dye carried by a flow**. Turn on **Dashed streamline (velocity now)** and **Solid trail (one marker's history)**, then choose a prediction.
2. Press **Step** 30 times. The readout gives the step, the seed (179.2, 128.0) and how far the trail has strayed from the dashed line.
3. Move the seed with ◀ ▶ ▲ ▼, or turn on **Place seed by clicking or tapping**. The trail restarts at the current step and the step does not change.
4. Repeat in **Two interacting vortices**, where the cores orbit and the flow changes. By step 100 the trail has strayed up to about 10 cells from the streamline, against about half a cell in the steady single vortex.

**Field style** (any 2D mode):

- **Plain** is the default.
- **Ink** recolours the dye view only.
- **Engraved** stretches noise along the flow. Compare the grain with the arrows: the lines reveal orientation but cannot tell you which way the fluid travels. Running uses half resolution on every accepted step; pause for a cached, longer trace. Reduce Motion or a failed moving allocation keeps this effect paused-only.

**Do brighter ribbons mean more mixing?** Reset Free Play, pause, turn on **Two inks** and choose **Paired ribbons**. Predict the overlap, then compare **A only** and **B only**. Initially the ribbons are separate (overlap 0). Return to **Together**, double exposure and enable **Half** bloom. The light spreads but the measured overlap stays fixed. Choose **¼×**, resume and stir across both ribbons. Pause and use **Step** to compare one advance at a time. Unequal amounts can keep the score below 1 even where the colours coincide. **Clear inks** leaves the original dye and its history intact.

### Compare a cause, a grid and a scale

1. In Free Play with Two inks off, stir once. Predict whether turning off swirl enhancement will change the next velocity field. Choose **Compare A and B**. The current state pauses. Choose **Velocity**, resume and drag, then pause and switch between **A**, **B** and **A − B**. Only A applies the current swirl setting. **Reset** restores the starting state of the pair. Try setting swirl to zero and stepping: the difference stays zero. Closing comparison keeps A; resizing the grid ends the comparison.
2. Open the physical **Decaying swirl** at 64², ν = 0.1 L²/T. Which grid will be closer to the exact energy? Choose **Compare every 0.1 T → Resolution** and press **Step**. Both runs reach 0.1 T, using different numbers of native steps. At 1 T compare both reported errors against exp(−0.4) ≈ 0.67032. The canvas and original trace show A.
3. While paused, predict where a wave with one oscillation along each axis will appear. Turn on **Paused energy spectrum (A)**. Its diagonal modes have radius √2, which rounds to shell 1. The graph reports mean fluctuation energy, not domain-integrated energy. Resume or step to clear it.

### Prescribed velocity: can you undo stirring?

1. In Free Play choose **Prescribed velocity**. The original fluid waits, paused. **P** measures the time in the velocity formula. There is no pressure solve or brush force.
2. Start with **Rotation**. Predict the result, then run to 2π P. Try **Ride parcel** and compare the acceleration traces. A steady field can accelerate a moving parcel. Enable **Material grid, three lines and loop** to compare a frozen streamline with the path.
3. Choose **Steady double gyre**. Will the green stripe at x = 1 bend? Run to 20 P. Repeat with **Oscillating double gyre**. Compare the maximum departure from x = 1.
4. Choose **Dye** and **Reverse saved motion** after a run or a pause. Compare the returning markers with the patch’s white outline. Halve the time interval and repeat, then restore the interval and double only the dye resolution. Interpolation can blur dye even without physical diffusion.
5. In the playground try `-y` and `x`, then `x` and `-y`. **Apply expressions** and compare the pink centre and saddle. Try `1/0` to see the validation message. **Back to Free Play** returns to the original step.

See the [prescribed-flow contract](docs/prescribed-contract.md) for units, accepted expressions and numerical limits.

**Can a loop contain two strong vortices and have almost no net circulation?** (Two interacting vortices)

1. Choose **Two interacting vortices**, then **Opposite rotation**. Turn on **Show circulation loop**, which takes over canvas clicks and taps from Inspect (a pinned reading stays visible), and press **Both cores**.
2. Choose a prediction. The readout shows **∮ u·dl = 0.00 · ∬ ω dA = 0.00 cells²/step** and **One core alone: −125.06**, so both cores ÷ one core is 0.000.
3. Choose **Same rotation**. The loop stays; press **Both cores** again. The ratio is 1.27: the cores reinforce, but not to double, because each vortex's circulation falls off at large radius.
4. Drag inside the loop to move it and drag its ring to resize it, or use the buttons. A loop that leaves the valid region (at least 2 cells inside the edge, radius at least 4) shows **No reading** instead of a number.
5. **Show calculation** compares the two independent routes: 512 midpoint samples around the loop, and curl × cell coverage inside it. It gives their absolute difference and lets you choose the resolution. **Curl contours (locked range)** draws ±25/50/75% of the curl range fixed when you turn it on: solid blue anticlockwise, dashed orange clockwise.

The two routes agree because of Green's theorem. The near-cancellation is a property of this symmetric pair and loop, not of every flow. Units are solver units: velocity in cells/step and lengths in cells. Turning on any of these tools never changes the simulation: velocity, dye, pressure, curl, particles, seed trail and grid are bitwise identical with all tools on or off at steps 0, 1, 100 and 600. See `docs/visual-fluid-lab-verification.md`.

### Explore, Learn and Investigate

Three views sit under the transport controls, on Mac and on iPhone and iPad. Each view changes only the panels. The fluid, the step, the field and any pinned reading stay the same, and **Hide panels** leaves only the toolbar over the canvas.

- **Explore** (Free Play default): brush and playback.
- **Learn**: one guided question. In Free Play it asks where a stirred vortex spins fastest. You answer first, then it compares the core and rim at the same step.
- **Investigate**: every instrument the current experiment supports, with its equations. Lessons open in Investigate.

Free Play and all three 2D lessons support the probe, material grid, streamlines and trails, and the circulation loop. Physical, comparison and 3D sessions show only the tools validated for them.

One input owner at a time receives canvas clicks and taps: brush, probe, grid cell, seed or loop. The **Canvas input** row names it, and **Return to brush** gives the canvas back. Choosing a new owner ends the current gesture. Visibility does not change: the other tools stay on screen.

**Does a spinning parcel also stretch?** Restart Two interacting vortices, choose Investigate, turn on Inspect speed and spin and select the left core. Turn on **Magnify 3×3** and predict which rate is largest: Spin, Area or Shape. The nine arrows share a speed scale; the rows below list their right/up components. Switch Area to Shape without advancing. A rotating wheel alone does not imply stretching: for rigid rotation with vₓ = 1/64 and uᵧ = −1/64, curl is 1/32 per step, wheel spin is 1/64 and the strain is zero. The outlined shapes exaggerate a local rate, not the future position of dye.

Press **Step** once with the magnifier open. Compare **Material acceleration** and **Pressure correction**, then move one cell: the new location needs another step for stage differences. Pressure is relative to the displayed field mean, not absolute pressure. See the [operator contract](docs/operator-contract.md). After a Mac Debug build run `python3 -m unittest discover -s Tests/Integration -p test_vision_operators.py -v`.

A tool too large for the grid (the grid needs 32 cells, the loop 12) is unavailable and says why. If its resources cannot be allocated it says so, and the fluid and step stay unchanged. Turning it on again retries.

**What happens to a square of fluid inside a vortex you made?** (Free Play)

1. Drag across the canvas to stir a vortex, then **Pause**. Choose **Investigate**.
2. Turn on **Inspect speed and spin** and click or tap the vortex centre, then a point a few cells out. The core spins faster than the rim at the same step.
3. Turn on **Show circulation loop**, then **Show material grid**. The grid appears at the current step, not step 0. Its readout starts at **A/A₀ = 1.000**. **Released at step N** gives the starting cell area: the lattice spans half the canvas's shorter side, in 8 cells. A 320×180-cell canvas gives 11.25-cell squares of 126.6 cells².
4. Press **Release grid here** to restart the lattice at the current step without touching the fluid. Then press **Step**: the fluid, grid, seed and loop each advance exactly once.

Free Play has no 600-step limit. The grid, seed and loop keep advancing for as long as it runs; after 1,000 steps an outline that has left the domain is labelled **Unreliable**.

A real grid-size change resamples the fluid without resetting it. On Mac this is a window resize; on iPhone and iPad it is rotation. It restarts the tools on the new grid with a **Grid resized to W×H cells at step N** notice. A display-only resize changes nothing.

With every tool on or off, velocity, dye, pressure, curl and particles are bitwise identical. The Free Play grid is measured in cells of the view, with x normalised by width and y by height. See `docs/verification/vision/V1.md`.

### Physical experiments: how does viscosity change a flow?

Four more experiments are available in Free Play. Make a prediction, then run each to its endpoint:

- **Kelvin–Helmholtz shear:** watch the two bands of opposite curl roll up. Does the energy of sideways motion increase? The late pattern is qualitative.
- **Couette flow:** follow the momentum of a moving lid into fluid initially at rest. Compare the speed profile with the dashed steady line at 8 T.
- **Lamb–Oseen vortex:** compare the radius of the fastest ring at the start and after 1 T. The plot averages tangential speed over concentric rings.
- **Lid-driven cavity:** predict which way the fluid turns as the lid slides right. At 22 T, look for a clockwise vortex near (0.616, 0.737) L. The solid line shows horizontal velocity from bottom to top; the dashed line shows vertical velocity from left to right. Both pass through the middle of the box.

See [V7 qualification](docs/verification/vision/V7.md) for the supported grids and measured results.

The lessons above use solver units (cells, steps), and their swirl enhancement and motion damping are numerical choices: they **cannot be converted** to a viscosity. To experiment with a real viscosity, turn on **Open physical experiments** in Free Play. Free Play pauses and stays untouched. A separate solver then runs in units: lengths in L, times in T, ν in L²/T. Each experiment offers only settings that the benchmarks verified (`docs/physical-2d-contract.md`, `docs/verification/fluid-lab/F1.md`–`F5.md`). Changing an experiment, ν or the grid restarts at t = 0. Run and Step stop at the verified end time, and **Restart** starts again.

**Decaying swirl** (Taylor–Green; defaults ν = 0.1, 64²):
1. Predict, then **Run**.
2. At t = 1 T the readout shows E/E₀ = 0.6705 against exp(−4νt) = 0.6703.
3. Choose ν = 0.01 and run again: 0.9608. Ten times the viscosity removes energy much faster.

**Channel flow** (ν = 0.1, g = 0.8, 32 across):
1. Run to t = 8 T.
2. The centre speed levels off at 0.9996 L/T against the steady gH²/(8ν) = 1. The plot overlays the measured and exact profiles.

**Flow past a cylinder** (Re = UD/ν; defaults Re 100, 10 per D):
1. Run. The wake starts to swing from side to side. The wake-v plot oscillates at about 3.1 cycles per T: St ≈ 0.31, close to the published 0.30 for this channel.
2. Choose **Re 20** (only ν changes) and run to t = 6 T. The wake stays steady.

20 per D is the finer benchmark grid. It is about ten times slower: roughly 4 minutes of GPU time to t = 12 T on an M3 Pro.

**Why?**, **Show calculation** and **Why the other modes have no viscosity** explain each result. Claims are limited to these regimes and grids: the cylinder is a staircase of cells, and nothing here is turbulence.

### Mac 3D dye-advection preview

On Mac, choose **3D Dye Advection** or **3D Vortex Ring** from the Experiments selector or Simulation menu. Both open seeded and paused at **Step 0**. Use **Run**, **Pause/Resume**, **Step**, and **Restart experiment** to inspect the flow. The ⌘1–4 shortcuts retain their 2D meanings. Dye Advection stops at 1,200 steps, Vortex Ring at 120 and the 2D lessons at 600.

**Which way will a vortex ring move?** Choose **3D Vortex Ring**. The initial XZ slice cuts the same ring twice. Predict the direction along Z, then run for 40 steps or advance with **Step**. The two cores travel together toward increasing Z. The ring's own circulation drives the motion. It is qualitative: by step 120 the dye centroid travels about 7.7 cells, while numerical smoothing widens the core and loses about 16% of the dye.

**Where is the flow rotating?** Restart the ring, choose **Combined**, then enable **Curl surface**. The blue surface marks the first crossing of a fixed curl magnitude, in inverse simulation-time units. Try raising the level from 1 to 2 or clipping one half of the cube. A missing surface can mean the field never crosses that level. Switch the surface off and choose **Light dye** to shade the dye without changing opacity. Dragging temporarily skips dye lighting. **Slice** always shows the original unlit local concentration.

The initial Dye Advection view shows an **XY cross-section at Z depth 50%** inside a subdued wireframe cube, with a corner X/Y/Z orientation guide. The genuine 64³ simulation keeps its fixed grid when the window changes size. Black means no dye; amber through pale cream means increasing local dye concentration. This is a cut through the fluid, not a projection of the whole volume. There is no explicit dye fading or per-frame brightness adjustment: dye may move out of the plane, and numerical advection can smooth it. A step is one solver advance, not a second or display frame.

The separate **Simulation Controls** panel provides native inspection controls:

| Control | Effect |
|---|---|
| **Plane: XY / XZ / YZ** | Select one two-sided sheet fixed in world space. The depth label becomes Z / Y / X respectively. Changing plane preserves the camera and the one shared depth percentage. |
| **Depth** | Move continuously from 0% to 100% along that plane's depth axis. At 50%, cell planes 31 and 32 contribute equally. Display rounding does not snap the sample. |
| **Centre Slice** | Set only depth to 50%; retain plane, camera, visibility and experiment progress. |
| **Show Tracers** | Show/hide 512 sparse pale-cyan passive dots. They follow the three-component flow on every logical step, even while hidden or without a drawable; re-showing never reseeds or catches up. |
| **Horizontal Orbit / Elevation / Zoom** | Inspect from different directions without changing the simulation, including while paused. The upright camera has no pan/roll; a sheet can legitimately become thin edge-on. |
| **Reset Camera** | Restore the initial 25° horizontal orbit, 18° elevation and fitted 100% zoom only; retain slice, visibility, progress and pending steps. |

Plain primary **canvas drag orbits**; **mouse wheel/two-finger scroll zooms**. These are additional routes, not requirements: use Tab/Shift-Tab (with Full Keyboard Access as needed), segment arrow selection and the labelled sliders. Focused slider arrows adjust depth by 1 percentage point, horizontal orbit by 5°, elevation by 3°, and zoom by 5 percentage points. Orbit is bounded to −180°…180° in the slider (canvas dragging wraps), elevation to ±75°, and zoom to 50%…150%. Plane changes never auto-face the camera.

Dots do not deposit dye or exert force and have no trails/speed colours. The slice is **opaque even where black**: markers behind its footprint are hidden, not visible as X-ray dots. Orbiting to the opposite side changes which dots are hidden. Cube edges are orientation overlays, not opaque container walls.

**Restart experiment** resets complete fluid/tracer evolution, clears pending work/input and returns paused to Step 0 while retaining camera, plane, shared depth and tracer visibility. Selecting/reselecting the 3D lesson instead restores initial inspection defaults. Inspection edits and resize do not advance or reset the experiment.

In 3D, 2D-only field views, overlays, and tuning controls are hidden and restored on return to 2D. **S** does nothing and canvas-focused **Space** toggles Run/Pause; focused native controls keep their normal keyboard actions. Space on a focused checkbox/button operates that control once, not transport as well. Panel-originated drag/scroll never orbits/zooms the canvas; camera gestures never activate transport or inject dye/force. The corner guide is noninteractive and passes pointer input through to the canvas. If preparation or an active 3D resource update fails, a native message offers **Continue in 2D** and retry after safe recovery. Returning to 2D restores the existing controls; returning to Free Play creates a fresh running canvas with this session's Free Play preferences.

#### Volume, clip plane and streamtubes

Below the camera controls, the **View** section offers three ways to look at the same dye:

| Control | Effect |
|---|---|
| **View: Slice / Volume / Combined** | **Slice** (the default) shows concentration on one plane only. **Volume** adds dye up along every line of sight: brightness is accumulated opacity, not the concentration at one point. **Combined** draws the opaque slice inside the volume: dye behind the slice is hidden; dye in front of it glows over it. |
| **Clip** | In Volume and Combined, hide the half of the cube on one side of the selected plane at its current depth (for example **Keep Z ≥ 50%**). It follows plane and depth changes and is disabled in Slice. |
| **Show Streamtubes** | Draw 32 green tubes traced through the current velocity from a lattice on the selected sheet. They are recomputed on every displayed frame and never change the simulation. |

Opacity follows Beer–Lambert absorption: a stretch of length Δs (in cube widths) at concentration c blocks 1 − e^(−κcΔs) of what lies behind it, with κ = 10. For example, c = 0.2 across a quarter of the cube blocks 1 − e^(−0.5) ≈ 39%. While you drag the canvas in Volume or Combined, the view casts one ray per 2×2 pixel block and returns to full quality when you release.

To reproduce the teaching question: choose **3D Dye Advection**, press **Step** a few times, and answer the question **"Dye can drift out of the slice. When it does, has it disappeared?"**. Then press **Compare with Volume**. The view switches to Volume without stepping, and the explanation shows that the dye only left the plane. Restart keeps the view, clip and streamtube choices; re-selecting the 3D lesson resets them to Slice, no clip and no tubes. The full contract is [docs/3d-volume-contract.md](docs/3d-volume-contract.md); run its checks after a Mac Debug build with `python3 -m unittest discover -s Tests/Integration -p test_lab_volume.py`.

This is the scoped spatial-inspection preview. **3D speed comparison, the complete teaching/completion contract (including reconciling the 3D lesson length with LES-05's 600 steps) and all-speed repeatability qualification remain Phase 9 work.** Transparent volume rendering was added in Fluid Lab H1–H3, and its integrated performance measurements are in [docs/verification/fluid-lab/G7.md](docs/verification/fluid-lab/G7.md). iPhone and iPad remain 2D-only with their established controls/input. Human review is not implied by tests or screenshots: the [Phase 8 verification report](docs/3d-phase8-verification.md) retains the mandatory unchecked visual/accessibility/input checklist. The historical [Phase 7 verification report](docs/3d-phase7-verification.md) and its six pending user-facing requirements are unchanged.

After a fresh Mac Debug build, run the 3D reference/production checks and baseline with:

```bash
python3 -m unittest Tests.Integration.test_fluid3d_reference Tests.Integration.test_fluid3d
python3 -m unittest Tests.Integration.test_inspection3d_reference Tests.Integration.test_inspection3d_state
python3 Tests/Integration/test_fluid3d.py --verify-inspection-evidence .build/inspection3d-evidence
```

The Phase 8 checker requires current source/metallib/contracts/oracle identities, complete spatial/state/failure evidence, and passing builds/full Mac/full integration/iPhone+iPad HUD results with real logs/result bundles. Missing evidence is an error, not a skip. Schema unit tests use explicitly synthetic in-memory fixtures; those are not acceptance runs. The evidence index documents exact commands, durations, inventories and real captures.

The separate historical solver/fixed-slice baseline can still be run with:

```bash
python3 Tests/Integration/test_fluid3d.py --benchmark
python3 Tests/Integration/test_fluid3d.py --check-evidence
```

That legacy checker/benchmark retains its own namespace and workload labels; historical passing evidence is not a fresh Phase 8 result. Add `--quick` to the legacy check to inspect required files, schema, and hashes only, not assert a new numerical PASS. Both fixed-slice baseline timings and new offscreen spatial images are **not displayed FPS**. Displayed frame pacing remains **NOT MEASURED**; the later 30 fps qualification is not part of this preview. Actual macOS 26 runtime and physical iPhone/iPad multitouch remain **NOT TESTED**.

## Controls and manual checks

On Mac, the floating **Simulation Controls** panel can move, close, and reopen with **⌥⌘K** or the View menu. The **Simulation** menu exposes **⌘P** pause/resume, **⌘→** single-step, **⌘R** reset/restart, and **⌘1–4** for the same 2D modes as before. With the canvas focused, **Space** toggles pause; **S** cycles fields in 2D and is a no-op in 3D. Focused controls consume their own keys normally.

On iPhone/iPad, Free Play keeps an overlay HUD. Lessons reserve controls below the square canvas in portrait and beside it in landscape. The selector and transport stay pinned; scroll the body for explanations, views, overlays, and tuning. One-finger double tap outside the HUD pauses; two-finger double tap cycles fields. Single taps and drags add dye only in Free Play.

For each platform:

1. Launch and watch the Free Play preview play once and hold the final image. With Reduce Motion enabled, check that the final image appears immediately. Use the first tap or drag to dismiss the preview and deposit dye at the contact. Pause, change all four views and overlays, and confirm the step counter remains unchanged. Step once, then reset and confirm that Free Play is empty, the preview stays dismissed, and tuning and presentation choices remain.
2. Open **Experiments** and check that the thumbnails and titles are legible. Select each lesson. Predict its behaviour, run, pause, step, change an adjustment, and restart. Verify step zero, the 600-step completion message, and disabled Run/Step at completion. Return to Free Play and check restored preferences.
3. Confirm scrolling the HUD or moving the Mac controls panel leaves the preview visible and does not inject fluid. On Mac, test all menu shortcuts, focused-control Space handling, panel movement/closing/reopening, and a paused window resize.
4. On **both iPhone and iPad**, repeat in portrait and landscape, including accessibility text sizes, VoiceOver, increased contrast, and reduced transparency. Controls must not cover the square; all body controls must be scroll-reachable.
5. On physical iPhone/iPad hardware, check concurrent touches and the two-finger shortcut. Simulator results alone do not establish physical multitouch behaviour.

See [preview and thumbnail regeneration](Tests/Integration/presentation-assets.md) for the capture recipes. The [visual presentation verification report](docs/visual-presentation-verification.md) records the current release checks and captures. See [educational release verification](docs/educational-release-verification.md) for actual environments, measurements, results, and unavailable coverage. macOS 27 testing does not establish macOS 26 runtime behaviour. Mark unavailable hardware checks **NOT TESTED**.

### Verifying the combined laboratory

Build both Debug schemes first. Mac UI tests need an unlocked desktop that nobody is using, with no other window over the app.

```bash
# Every integration check, including the combined journeys
python3 -m unittest discover -s Tests/Integration
# Only the combined journeys: background, covered sessions, rapid changes, GPU refusals and total cost
python3 -m unittest discover -s Tests/Integration -p test_vision_journeys.py -v
# Slow physical qualification, about 20 minutes, not part of discovery. The cavity check needs the
# reference environment described in docs/verification/vision/V7.md
.build/vision/V7/ref-env/bin/python -m unittest -v Tests.Integration.slow_vision_physical
```

Run the timing checks (`test_vision_workspace`, `test_vision_baseline`, `test_lab_gate`, `test_lab_volume`) on a machine doing nothing else. `test_tool_overlay_costs` usually just misses its 1.25× limit on the smallest grid on the development M3 Pro (1.20–1.30×); see the V10 record. The iOS Reduce Motion journey is skipped unless that setting is on in the simulator. Results and open items are in the [verification ledger](docs/verification/vision/STATUS.md), the [V10 record](docs/verification/vision/V10.md) and the [latest assessment](docs/visual-fluid-dynamics-assessment-2026-12-21.md). Checks that need people or hardware are in the [human protocol](docs/verification/vision/HUMAN.md).

The production GPU harness loads the freshly built Mac Metal library and compares floating-point state with relative `1e-3` plus absolute `1e-4` tolerance. Under `.build/educational-evidence` it saves hardware timings and captures at steps 0/120/240/600. The `lesson-` captures use the opening presentation, `field-` shows the field alone, and `stress-` enables all overlays. The same test writes a step-240 still and short advection animation under `.build/visual-presentation/after`.

```bash
python3 -m unittest Tests.Integration.test_educational_release
python3 -m unittest discover -s Tests/Integration
```

## Understanding the simulation

Read [Equations and real-time approximations](docs/fluid-dynamics.pdf) for a self-contained explanation based on the actual Swift renderer and Metal shaders. It covers the fluid equations, grid and frame sequence, advection, input forces, fading, vorticity confinement, pressure projection, boundary handling, GPU representation, and numerical limitations. It also explains how the controls and displayed fields relate to the equations.

The editable [LaTeX source](docs/fluid-dynamics.tex) is included. Rebuild the PDF from the repository root with a LaTeX distribution and `latexmk`:

```bash
latexmk -pdf -interaction=nonstopmode -halt-on-error -outdir=docs docs/fluid-dynamics.tex
```

Optional background reading: [GPU Gems, Chapter 38, on NVIDIA's current site](https://developer.nvidia.com/gpugems/gpugems/part-vi-beyond-triangles/chapter-38-fast-fluid-dynamics-simulation-gpu). The local document describes this project's implementation where it differs from the general treatment.
