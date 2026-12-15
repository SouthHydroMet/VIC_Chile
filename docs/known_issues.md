# Known issues

## Bugs found and fixed (do not reintroduce)

Found while running and auditing the calibration of the thesis (2026). The numbers are those of the thesis log.

### Models

- **#4 VIC 4.2.d did not read the snow albedo parameters.** They are `#define` in `snow.h`, and the Globals options
  only print "Unrecognized option" in `vic.stderr`. VIC 4.1.2.g.mod reads them; the Globals files carry the VIC
  defaults (0.85/0.94/0.58/0.82/0.46) for those that are not calibrated.
- **#12 VIC 4.2.d and 4.1.2.g.mod do not give the same results** with the same inputs and parameters. From largest to
  smallest effect: `LAI_WATER_FACTOR` (0.1 in 4.2, 0.2 in 4.1.2; canopy interception), `RARC_SOIL` (100 s/m in 4.2,
  0 in 4.1.2; bare-soil evaporation), `CLOSE_ENERGY` (a Globals option, FALSE by default, in 4.2; always TRUE in
  4.1.2), and a bug of 4.2.d: with `STARTHOUR`/`FORCEHOUR` 01, `make_dmy.c` skips one record too many and every
  forcing is used 3 h early. A smaller difference remains from the vegetation cover scheme of 4.2. Everything here
  uses 4.1.2.g.mod.
- **#13 `compute_pot_evap.c` uses `net_short` before computing it** (4.2.d and 4.1.2.g). `calc_rc` uses it only for
  `PET_NATVEG` (Jarvis light factor), which gets the net radiation of the tall reference surface (albedo 0.23)
  instead of that of its vegetation; for the first vegetation type it is an uninitialized read, and a clang -O3 build aborts (SIGTRAP), so VIC is
  built with gcc. It affects only `OUT_PET_NATVEG` (−0.05 to −0.38 % of the annual PET), not the water balance or the
  metrics.
- **#14 `out_data_struct.varname[20]` overflows** with `OUT_SNOW_CANOPY_BAND`, `OUT_MELT_ENERGY_BAND` and
  `OUT_RFRZ_ENERGY_BAND` (20 characters + '\0'): VIC is built with `-D_FORTIFY_SOURCE=0`, or a fortified build stops
  at the start. No value changes.
- **#18 `STARTHOUR 0` with `off_gmt` −4 shifts the forcings by one day** (4.1.2.g and 4.2.d). `initialize_atmos.c`
  adds 24 h when reading if `starthour < hour_offset_int`, but not when filling the records: every step uses the
  record of the next day, without warning. `STARTHOUR 1` with `off_gmt` −4 (what the pipeline uses) is right.
- **#11 mizuRoute ends cleanly only if `<sim_end>` is exactly a step of the runoff** (`model_setup.f90::update_time`);
  otherwise it runs one more step, fails reading (`FATAL ERROR: .../get_dscalar/`) and exits without closing its
  outputs. `03_prepare_mizuroute_inputs.R` uses the last step of the runoff.

### Pipeline

- **#15 Runoff grid misaligned with the mizuRoute mapping.** mizuRoute takes the cell of each intersection by
  position, `RUNOFF[i_index, j_index]`, without looking at coordinates. The grid was built from the VIC cells; in 10
  basins the mapping had one more row to the north or column to the west, and **all** the runoff was read from the
  neighbouring cell. `02_TotalRunoffNC.R` builds the grid from `mapping_<basin>.nc` and stops if its coordinates do not
  form a regular grid with its indices.
- **#16 Incomplete mizuRoute mappings** (`poly2poly.py`). The first polygon of `<basin>_catchments.gpkg` was skipped
  (one sub-basin with zero runoff in all 120 basins, median 1.6 % of the area, up to 31 %); the grid did not cover
  the 20 aggregated cells with corrected positions; 10 sub-basins of 5 basins came empty; and their padding rows
  (weight 0, indices 0) are removed by `check_remap_data` (`read_remap.f90`) with an index that does not count earlier
  padding rows, so with two or more apart a real row is deleted. `Scripts/fix_mizuroute.R` rebuilds the 120 mappings
  and grids (weights validated against the originals, |difference| < 1e-7); `verify_phase2_setup.R` checks them.
- **#17 Cache key of the GA with 12 digits.** An individual equal to another up to the 12th digit got its fitness from
  the cache of a FORK worker, and which worker gets which individual depends on timing: two runs without stops did
  not follow the same trajectory. The key is exact (`%.17g`) in the GA.
- **#19 The final run did not reproduce the calibration in the 6th decimal** (found with `example_calibration/`).
  `results/best_params.csv` kept 15 digits (`write.csv`), but the GA evaluated the full doubles, and VIC responds to
  the 16th digit (basin 12586001: fitness 0.0710719634 against 0.0710713757). Writing the exact values with `%.17g` did
  not help either: R read 3 of the 21 back 1 ulp off (0.0710736383). Only the same text gives the same doubles. Now
  `06_run_optimization_pkg.R` writes `best_params.csv` with `write_params_csv()`, the writer of the `params.csv` of every
  trial, and `final/run_final_best.sh` takes the exact best from the GA checkpoint (checked against `best_params.csv`
  within 1e-12) and writes it to `final/best_params_exact.csv`. Never write parameters that will be run again with
  `%.17g` or `write.csv`.
- **#5 mizuRoute control with a fixed `<sim_end>`**: the end is taken from the runoff.
- **#6 GA and DE maximize `objective.txt`**: a minimized objective goes there with its sign changed
  (`metrics_lib.R::compute_objective()`); never write the raw objective there.
- **#7 GA 3.2.5 uses a FORK cluster made once**: the workers do not see later changes in the memory of the master.
  Pass anything that changes during the run through files (as the current generation).

### Phase 1 only (old cluster scripts, not in this repository)

- **#1** Parameter names `INFILT_DX`/`DEPTH_3_DX` of an older scheme; the current ones are `INFILT_DXFRAC`/`DEPTH_3_DXFRAC`
  (fraction of the physical range, never beyond the bound).
- **#2** Static Globals files with absolute paths of another machine. The Globals files are now written by every
  job (`make_vic_globals.R`) with the paths of the machine where VIC runs.
- **#3** `combine_objective_QET.R` did not update `metrics.csv`. Replaced by `05_Metrics.R`.

## The research group's inputs: corrected

Each by a versioned script with a backup of the originals and a report:

- `rarc`/`rmin` of the forests with the ranges swapped: `Scripts/fix_veglib.R` (NLDAS defaults). VIC adds `rarc` to
  the canopy resistance (rc + rarc, `penman.c`), so the group's values underestimated forest ET.
- The Globals files of the group say `LAI_SRC FROM_VEGPARAM` (4.2 spelling), which 4.1.2.g ignores, reading the
  generic LAI of the vegetation library (~1.6 times that of MODIS on average): `make_vic_globals.R` writes
  `LAI_SRC LAI_FROM_VEGPARAM`.
- mizuRoute mappings and grids (#16 above).

The calibration does not use the group's forcings but those of
[docs/vic_forcings.md](https://github.com/SouthHydroMet/Build_Forcings/blob/main/docs/vic_forcings.md) in Build_Forcings.

## The inputs: open issues (not corrected)

- mizuRoute hillslope routing keeps its defaults (gamma, `fshape` 2.5, `tscale` 1 day): the simulated hydrograph
  lags the observed one by 1-3 days in most basins.
- 66 basins have river reaches with slope 0 (mizuRoute raises them to 1e-6).
- 2410 cells have no elevation bands; `avg_T` is 10 °C in every soil file.
- The 11 aggregated cells (GRID 38477-38516) copy the soil and vegetation of a neighbouring cell.
- MOD16 ET in `RS_pixel_ID_*` and `et_pixel_8day_*` is the total of the 8-day window divided by 8 (Esp does not
  change).
