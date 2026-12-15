# Runnable example: a short calibration of one basin

The full data of the 120 basins take ~2 GB plus ~15 GB of forcings, and a calibration takes days on a cluster. This
folder holds the inputs of **one small basin for 2001-2006** (1.6 MB), so that anyone can run the whole pipeline on a
laptop in a few minutes, with the same scripts and settings as the thesis, and check that they get the same result.

| | |
|---|---|
| Basin | 12586001 (Magallanes): 6 VIC cells (2 of them without elevation bands), a mizuRoute network of 7 reaches |
| Forcings | 2001-01-01 01:00 to 2006-12-31 22:00, 3-hourly, local time UTC−4: the lines of those years of the full files ([Build_Forcings](https://github.com/SouthHydroMet/Build_Forcings)) |
| Periods (`periods_example.csv`) | warm-up 2001-04 to 2002-03, eval1 2002-04 to 2003-03, calibration 2003-04 to 2005-03, eval2 2005-04 to 2006-03 |
| Observations | daily streamflow (CAMELS-CL) and 8-day MOD16 ET of the 6 pixels, 2001-2006 |
| Calibration | experiment E1_Q_dist by default (objective (KGE(Q) + KGE(1/Q)) / 2, 21 parameters), genetic algorithm with 10 individuals and 4 generations (the thesis uses 100 and 100) |

## How to run it

1. Copy the settings of your machine and build VIC and mizuRoute
   ([docs/calibration.md](../docs/calibration.md#building-the-models)):

   ```bash
   cp Scripts/config/machine.env.workstation Scripts/config/machine.env     # or .mac / .arc; check the paths
   bash Scripts/config/build_mac_binaries.sh                                # only on a Mac
   ```

2. From the repository root:

   ```bash
   Rscript example_calibration/run_example.R
   ```

It ends with `RESULT: PASS` if the result matches `expected/GA/<EXPERIMENT>/`. Other experiments:
`EXPERIMENT=E4_GQET_dist Rscript example_calibration/run_example.R` (expected results only exist for the experiments
in `expected/`; `UPDATE_EXPECTED=1` writes them from a run). `CORES` sets the number of parallel trials (default 4);
the result does not depend on it.

## What it does

1. Builds `example_calibration/output/` as a miniature repository root: a copy of `Scripts/` and
   `08_Calibration/config/`, the data of `data/` (the forcings are decompressed and checked against
   `data/forcings_md5.txt`) and links to the model builds of the repository. Two settings make the pipeline use the
   short data, without changing any script:
   - `VIC_FORCINGS_FIRST` and `VIC_FORCINGS_LAST` declare forcings that start in 2001 (`Scripts/vic_forcings.R`);
   - the experiment files of the copy read their periods from `periods_example.csv` (`PERIODS_FILE`).
2. Runs the genetic algorithm as a job on the cluster does (`Scripts/hpc/ga/run_ga_job.sh`): inputs to a local
   folder, a Globals file per cell, the mizuRoute configuration, and the GA with its checkpoints. Each trial runs VIC in
   every cell, aggregates the runoff, routes it with mizuRoute and computes the metrics at the outlet.
3. Runs the best parameter set again with every output (`Scripts/final/run_final_best.sh`) and computes the metrics in
   each period.
4. Compares with `expected/GA/<EXPERIMENT>/`, within `TOL` (default 1e-6):
   - every parameter set of the expected run was evaluated, with the same objective;
   - the best parameters;
   - the final metrics in each period and the daily simulated streamflow;
   - the final run gives the same fitness as the calibration.

The results stay in `output/08_Calibration/GA/<EXP_FOLDER>/12586001/` (`results/` of the GA, `final/` of the final
run), the logs in `output/logs/` and the comparison in `output/verification.md`.

## The data

`Scripts/make_calibration_example.R` builds `data/` from the data release (Dropbox) extracted in the repository root,
and records in `data/SOURCES.txt` the md5 of every source file. The forcing files keep the lines of 2001-2006 of the
full files unchanged (xz-compressed); the streamflow and ET files are cut to those years; the rest are copies.

The expected results were made on a Mac (Apple M-series, macOS, R 4.6), with VIC and mizuRoute built by
`Scripts/config/build_mac_binaries.sh`: gcc without fused multiply-add, which computes as a Linux x86-64 build. Another
compiler, processor or math library can change the last digits; the comparison allows `TOL`. A build with fused
multiply-add (the default of compilers on ARM processors) changes the objectives in the 5th or 6th digit, beyond `TOL`.
