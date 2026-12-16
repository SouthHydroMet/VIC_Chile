# Calibration pipeline

VIC 4.1.2.g.mod + mizuRoute, calibrated with a genetic algorithm (R package `GA`) in 120 Chilean basins (DDS with
Ostrich is in preparation): 21 parameters, two of them distributed in space, and four objective functions (phase 2 of the thesis). Every
command is run from the repository root (`ROOT_DIR`), which holds the scripts and the data (see
[Data](#data)).

## One trial

A trial is one run of `Scripts/run_one_trial.sh`, the engine of the GA (`Scripts/06_run_optimization_pkg.R`), which DDS
will share (`Scripts/hpc/dds/`, in preparation):

1. `00_prepare_vic_inputs.R`: copies the soil files and the Globals files of the basin, writes one `runVIC_*.sh` per
   cell (HRU).
2. `01_Update_VIC_Parameters.R`: applies `params.csv` to the soil files and the Globals files. It is the only place
   that tells homogeneous from distributed parameters.
3. VIC, one run per cell, in parallel with GNU `parallel` (`VIC_HRU_PARALLEL_JOBS`).
4. `02_TotalRunoffNC.R`: runoff + baseflow of every cell into the runoff grid of mizuRoute.
5. `03_prepare_mizuroute_inputs.R`: the control file of the trial, with `<sim_start>`/`<sim_end>` taken from the
   runoff.
6. mizuRoute (diffusive wave, `DWroutedRunoff`).
7. `04_OutletStreamflow.R`: streamflow at the outlet.
8. `05_Metrics.R`: every metric and the objective in one call.

`05_Metrics.R` writes `metrics/objective.txt`, the **fitness** (always "higher is better", what the GA maximizes), and
`metrics/trial_stats.txt`, whose first line is the objective as it is (what Ostrich reads; `ostIn.txt` sets the
sign).

## Objectives

`Scripts/metrics_lib.R` is the single source of the metrics and objectives; `CALIB_OBJECTIVE` picks one:

| Objective | Formula | Direction |
|---|---|---|
| `E1_Q` | (KGE12(Q) + KGE12(1/Q)) / 2 (García et al. 2017) | max |
| `E2_QET` | sqrt(0.8 (1 − KGE12(Q))² + 0.2 (1 − Esp(ET))²) | min |
| `E3_KGE` | KGE12(Q) | max |
| `E4_GQET` | sqrt(0.8 (1 − E1)² + 0.2 (1 − Esp(ET))²), with E1 = (KGE12(Q) + KGE12(1/Q)) / 2 | min |

- KGE12 is the KGE of Kling et al. (2012). For 1/Q, ε = mean(Q_obs) / 100 is added to both series first
  (Pushpalatha et al. 2012, as `hydroGOF`).
- Esp (Dembélé et al. 2020) compares the simulated ET with MOD16, cell by cell, over the series of 8-day windows; the
  basin value is the mean weighted by the fraction of each cell (a cell needs at least `MIN_N_ET_WINDOWS` = 3 windows).
- `Q` (KGE 2009) and `Q_ET` are the objectives of phase 1.
- A minimized objective enters `objective.txt` with its sign changed (`compute_objective()`).

Adding an objective means one entry in `OBJECTIVES` and `compute_objective()` of `metrics_lib.R`, plus an experiment
file; the GA, DDS, the monitor, the manifests, the final run and the summaries take it from there.

## Experiments

Each experiment is a file `Scripts/experiments/<EXP>.env` (objective, weights, VIC outputs, parameter bounds, periods)
and a folder `08_Calibration/GA/<EXP>/<basin>/`:

| Experiment | Objective | VIC outputs |
|---|---|---|
| `E1_Q_dist` | `E1_Q` | `OUT_RUNOFF`, `OUT_BASEFLOW` |
| `E2_QET_dist` | `E2_QET` | + `OUT_EVAP` |
| `E3_KGE_dist` | `E3_KGE` | `OUT_RUNOFF`, `OUT_BASEFLOW` |
| `E4_GQET_dist` | `E4_GQET` | + `OUT_EVAP` |

The simulation, calibration and evaluation periods of each basin come from `Basin_dates_to_run_v2.xlsx`.

## Parameters

21 parameters, bounds in `08_Calibration/config/param_bounds_phase2_dist.csv`; those with `transform=log10` are
searched in log10. The md5 of that file is part of the configuration signature (below).

- Soil: `Ds`, `Ds_MAX`, `Ws`, `Ksat`, `EXPT`, `DEPTH_1`, `DEPTH_2_DELTA` (DEPTH_2 = DEPTH_1 + delta), and the
  distributed `INFILT` and `DEPTH_3`.
- Snow: `SNOW_ROUGHNESS`, `MIN_RAIN_TEMP`, `TEMP_RANGE`, and the albedo parameters `NEW_SNOW_ALB`,
  `SNOW_ALB_ACCUM_A/B`, `SNOW_ALB_THAW_A/B` (read from the Globals file by VIC 4.1.2.g.mod).
- The initial soil moisture is recomputed from the calibrated thicknesses (`INIT_MOIST_FROM_DEPTH=1`).

**Distributed parameters.** `INFILT` and `DEPTH_3` vary by cell through three parameters each (`_BASE`, `_DXFRAC`,
`_EXP`) and a spatial map in [0, 1], min-max normalized in the basin: the first principal component of the satellite
observations (PC1) for `INFILT`, and the depth to bedrock for `DEPTH_3` (`shape_map()` in
`01_Update_VIC_Parameters.R`):

```r
dx <- DXFRAC * (upper - BASE)                       # never beyond the physical bound
x_adj <- if (EXP < 0) (1 - x_map)^abs(EXP) else x_map^EXP
value_of_cell <- BASE + dx * x_adj
```

The formula is continuous at EXP = 0, and EXP = −k mirrors +k. A homogeneous experiment gives one `INFILT` and one
`DEPTH_3` per basin instead (17 parameters); `validate_regularized_triplet()` stops if both forms are mixed.

## Model set-up

- **VIC 4.1.2.g.mod**, the version of the research group (`VIC_4.1.2.g.mod/`), which reads the snow albedo
  parameters from the Globals file.
- **Globals files** are written at the start of every job by `Scripts/make_vic_globals.R`, with the paths of the
  machine where VIC runs: 3-h step, `STARTHOUR 1`, `LAI_SRC LAI_FROM_VEGPARAM` (MODIS LAI of the VegParam file; the
  4.2 spelling `FROM_VEGPARAM` makes 4.1.2.g read the generic LAI of the vegetation library without warning),
  `WIND_H 10`, the VIC defaults of the snow albedo and interception parameters that are not calibrated, and the
  `FORCE_TYPE` lines of the forcings.
- **Forcings**: folder `01_Forcings_VIC` (see [docs/vic_forcings.md](https://github.com/SouthHydroMet/Build_Forcings/blob/main/docs/vic_forcings.md) of Build_Forcings).
  `Scripts/vic_forcings.R` is the single source of the folder, the columns and the period.
- **Vegetation library**: one per basin (`03_VegParams/<basin>/VegLib_<basin>.txt`), with the `rarc`/`rmin` of the
  NLDAS library of UW-Hydro (`Scripts/fix_veglib.R`).
- **Time axis of the outputs.** VIC 4.1.2.g prints the records of the first day with their own hour (01, 04, …, 22)
  and those of the following days 1 h earlier (00, 03, …, 21). `02_TotalRunoffNC.R` builds the time axis from the
  first record plus 3 h per record; mizuRoute and `05_Metrics.R` inherit it. A daily sum covers
  [d 01 h, d+1 01 h), UTC−4.
- **mizuRoute**: the hillslope routing keeps its defaults (gamma, `fshape` 2.5, `tscale` 1 day). During the
  calibration only `DWroutedRunoff` is written (`64bit_offset`); the final run writes the 4 variables in netCDF-4
  (`MR_FULL_OUTPUT=1`). Output paths may not exceed 256 characters (`strLen`).

## Optimizers

The genetic algorithm (R package `GA`) is documented in [calibration_ga.md](calibration_ga.md): its cluster scripts
are in `Scripts/hpc/ga/` and its results in `08_Calibration/GA/<EXP>/<basin>/`. A calibration with DDS (Ostrich) is in
preparation (`Scripts/hpc/dds/`): it will use the same trial, experiments, parameters, seed and record of evaluations,
with its results in `08_Calibration/DDS/<EXP>/<basin>/`.

Every random draw of the repository uses the seed 981983103: the optimizers in every basin and the random data of the
tests. Nothing else draws random numbers (the waits between processes are derived from the process id or the
parameters), so the generator belongs to the optimizer.

`Scripts/hpc/common/` holds what any optimizer uses on a cluster: `prepare_basin_job.sh` (inputs of a basin to the local disk
of the node, Globals files, configuration of mizuRoute), `check_inputs.sh` (checks of the inputs on a new machine) and
`export_results.sh` (packs the results of an experiment).

## Building the models

Each machine copies its settings once: `cp Scripts/config/machine.env.<arc|workstation|mac> Scripts/config/machine.env`
(paths, modules, `SLURM_PARTITIONS`; `VIC_EXE` and `ROUTE_EXE` point to the binaries built below). On Linux, from the
repository root:

```bash
make -C VIC_4.1.2.g.mod clean
make -C VIC_4.1.2.g.mod model CC=gcc CFLAGS="-I. -O3 -std=gnu17 -Wall -Wno-unused -D_FORTIFY_SOURCE=0"
make -C mR/mizuRoute-develop_reachflux/route/build FC=gnu FC_EXE=gfortran MODE=fast \
  F_MASTER="$PWD/mR/mizuRoute-develop_reachflux/route/" NCDF_PATH="$(nf-config --prefix)"
```

- VIC: `-std=gnu17` because gcc 15 and later use C23, where VIC does not compile; `-D_FORTIFY_SOURCE=0` because VIC
  copies three output names of 20 characters, plus the final null, into a 20-byte field, which a fortified build (the
  default of Ubuntu) stops at the start. The binary is `VIC_4.1.2.g.mod/vicNl`.
- mizuRoute: `F_MASTER` and `NCDF_PATH` (the prefix of netCDF-Fortran) on the command line, because the Makefile holds
  the paths of another machine; `MODE=fast` is `-O3` (the default of the Makefile, `debug`, adds run-time checks). The
  binary is `mR/mizuRoute-develop_reachflux/route/bin/mizuRoute.exe`.
- On a Mac, `bash Scripts/config/build_mac_binaries.sh` builds both in `bin_mac/` with the gcc and gfortran of
  Homebrew, outside the source trees (clang turns a read of an uninitialized variable of VIC into an abort; see
  [known_issues.md](known_issues.md), #13).

## Final run and summaries

```bash
bash Scripts/final/run_final_all.sh E1_Q_dist Scripts/hpc/basin_list_120.txt 4 8   # 4 basins x 8 cores
Rscript Scripts/final/collect_final_results.R
source Scripts/config/machine.env && Rscript Scripts/final/summarize_calibration.R
```

The final run repeats the best trial of each basin with every output variable (`Scripts/config/outvars_full.txt`)
over the whole simulation period, checks that it reproduces the calibration, and collects metrics by period and the
series of Q and ET in `08_Calibration/GA/final_summary/`. It runs the exact best parameters of the GA checkpoint
(`results/checkpoints/checkpoint_latest.rds`, written to `final/best_params_exact.csv`): VIC responds to the 16th digit,
so the 15 digits of an older `best_params.csv` could change the fitness in the 6th decimal (`docs/known_issues.md`, #19).

## Data

The scripts expect the data under `ROOT_DIR` with these names (shared as archives, see
`Scripts/config/data_release_README.md`):

| Path | What it is |
|---|---|
| `01_Forcings_VIC/<basin>/data_<lat>_<lon>` | VIC forcings ([Build_Forcings, docs/vic_forcings.md](https://github.com/SouthHydroMet/Build_Forcings/blob/main/docs/vic_forcings.md)) |
| `02_SoilFiles/<basin>/` | Soil file of each cell |
| `03_VegParams/<basin>/` | VegParam of each cell and `VegLib_<basin>.txt` |
| `Snowbands_CL_5bands_v2.txt` | Elevation bands |
| `Basin_dates_to_run_v2.xlsx` | Periods of each basin (v1: phase 1) |
| `07_mizuRoute/mR_nc_inputs/<basin>/` | Control file, parameters, river network, mapping and grid of mizuRoute |
| `08_Calibration/common/<basin>/` | Observed daily Q, MOD16 ET by pixel, daily satellite observations, PC1, bedrock |
| `08_Calibration/data/`, `fracs_as_dataframes/` | Raw observations (sources of `common/`, rebuilt by `Scripts/RS_Obs.R`) |
| `08_Calibration/config/param_bounds_phase2_dist.csv` | Parameter bounds (versioned) |

Input corrections are made by versioned scripts that leave a report in `Reports/`: `fix_mizuroute.R` (mappings and
grids) and `fix_veglib.R` (`rarc`/`rmin`). `example/` holds the originals of one basin: `Rscript example/run_example.R`
runs the corrections and compares them with `example/expected/` (`RESULT: PASS`).

## Tests

| Command | What it checks |
|---|---|
| `bash Scripts/tests/test_experiments_phase2.sh 4703002 10 10 8` | The 4 experiments end to end in one basin: preflight of the 120 basins (experiment files, formulas against `hydroGOF`, periods, observations, manifests), a short `run_ga_job.sh` with resume and signature, final run, summaries, export and `submit_ga.sh` with a simulated `sbatch` (~40 min on a laptop). `PREFLIGHT_ONLY=1`: only the preflight |
| `bash Scripts/tests/test_submit_ga.sh` | `submit_ga.sh` with simulated `sbatch` and `squeue`: basins with jobs in the queue are skipped, and `AFTER_RUNNING=1` chains behind a RUNNING job (seconds) |
| `bash Scripts/tests/test_ga_resume.sh` | Exact resume of the GA, cut at random points like a SLURM `TIMEOUT` (`MODE=real` uses VIC and mizuRoute) |
| `Rscript example_calibration/run_example.R` | A short GA of one small basin (2001-2006), with the final run, against `example_calibration/expected/GA/` (~1 min) |
| `bash Scripts/tests/verify_phase2_setup.sh 4703002 8` | Periods, bounds, mizuRoute mappings and real trials of a basin |
| `Rscript Scripts/tests/test_routing_balance.R 4703002` | Routing of synthetic runoff (sub-basins and outlet) |
| `Rscript Scripts/tests/test_routing_tracer.R 11317001 19 14` | Routing of a tracer released in one cell (i, j) |
| `Rscript Scripts/tests/test_fix_veglib.R` | The correction of the vegetation library |

See [known_issues.md](known_issues.md) for the bugs found and fixed (not to be reintroduced) and the open issues of
the inputs.
