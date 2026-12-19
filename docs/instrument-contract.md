# Teaching solver instruments

The 2D teaching solver has unit cell spacing and step duration. The following observations never feed the solver.

**Source.** Store one normalized position on release, then move older parcels with the corrected velocity using the seed tracer's midpoint rule. Mark exits beyond the 1.5-cell sampling margin instead of piling up at the wall. Append the fixed source each step. Keep the newest 1,024 releases, including exit slots. Draw dots between chronological neighbours only; dense dots are thinned. A pathline follows one parcel, a streamline freezes the current field. In steady translation at two cells/step all three share a straight line; a three-step-old parcel is six cells downstream.

**Polygon.** Simplify drawn strokes to 0.25 cell and reject crossings, overlaps, degeneracy, more than 256 vertices or violations of the two-cell margin. Normalize to mathematical counterclockwise order. At coarse, medium and fine quality use midpoint panels at most 1, ½ and ¼ cell long, respectively, with bilinear velocity. Independently weight final y-up curl by covered area, testing boundary cells on 4², 8² or 16² subcell centres. Whole interior cells weigh one. Both sums use cells²/step. For a rigid rotation at 1/64 per step on an 80 × 64 rectangle, both predict 2 × 5,120 / 64 = 160. Report absolute disagreement: interpolation and edge coverage differ, and relative error is unstable near cancellation.

**History.** While enabled, reserve one slot per advance and retain the last 2,048. Failed or skipped readbacks are gaps. Energy and enstrophy are half the whole-grid sums of squared speed and full curl, respectively. Total dye sums the first dye channel. Peak speed uses all cells; mean and peak absolute divergence use centred corrected velocities on interior cells only. The selected material cell contributes A/A₀ only while its boundary is reliable. Changing selection or releasing the lattice invalidates that series.

Population variance uses the entire dye field. After explicitly choosing positive reference variance V₀, plot 1 − V/V₀ without clamping; increased contrast can make it negative. Injection invalidates the reference for subsequent samples. Reset, grid replacement and stopping recording clear the history. The score cannot distinguish mixing from numerical smoothing or fading.

After a Mac build: `python3 -m unittest discover -s Tests/Integration -p test_vision_instruments.py -v`.
