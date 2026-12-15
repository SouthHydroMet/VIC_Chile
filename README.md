# VIC_Chile

Set-up and calibration of the VIC 4.1.2.g.mod hydrological model, routed with mizuRoute, in 120 Chilean basins.
The forcings (CR2MET v2.5 and ERA5, 0.05°, 1981-2021, local time UTC−4) and the VIC forcing files are built in a
separate repository, [Build_Forcings](https://github.com/SouthHydroMet/Build_Forcings) ([docs/vic_forcings.md](https://github.com/SouthHydroMet/Build_Forcings/blob/main/docs/vic_forcings.md)).
This repository holds:

- the **calibration pipeline**: one trial (VIC by cell, mizuRoute, metrics), the experiments, the final run and the
  summaries ([docs/calibration.md](docs/calibration.md)), and the genetic algorithm with its SLURM scripts (ARC,
  University of Calgary; [docs/calibration_ga.md](docs/calibration_ga.md)). A calibration with DDS (Ostrich) is in
  preparation;
- the scripts that prepared and corrected the inputs (soil, vegetation, mizuRoute, observations) and a small
  reproducible example of the corrections ([example/](example));
- a **runnable calibration example** on one small basin ([example_calibration/](example_calibration)): VIC, mizuRoute,
  the genetic algorithm and the final run, in a few minutes, compared with the expected results;
- the sources of the models, built on each machine: VIC 4.1.2.g.mod (`VIC_4.1.2.g.mod/`) and mizuRoute
  (`mR/mizuRoute-develop_reachflux/`).

The bugs found and fixed, and the open issues of the inputs, are in [docs/known_issues.md](docs/known_issues.md).

## Layout

| Path | What it is |
|---|---|
| `Scripts/` | Pipeline scripts: one trial (`run_one_trial.sh`, `00_`…`05_*.R`, `metrics_lib.R`), the GA (`06_run_optimization_pkg.R`), the Globals files (`make_vic_globals.R`), the input preparation and corrections (`fix_*.R`) |
| `Scripts/experiments/` | The four calibration experiments (`E1_Q_dist.env` … `E4_GQET_dist.env`) |
| `Scripts/hpc/ga/` | Genetic algorithm on the cluster: manifests (cores, partitions and links per basin), submission, monitoring ([docs/calibration_ga.md](docs/calibration_ga.md)) |
| `Scripts/hpc/dds/` | DDS with Ostrich on the cluster: in preparation |
| `Scripts/hpc/common/` | Used by both: inputs of a basin to the node (`prepare_basin_job.sh`), checks of the inputs, export of the results |
| `Scripts/final/` | Final run with every output and the summaries |
| `Scripts/config/` | Machine settings (`machine.env.<machine>`), build of the Mac binaries, description of the data release |
| `Scripts/tests/` | Tests (see the docs) |
| `08_Calibration/config/` | Parameter bounds |
| `example/` | Originals of one basin and the expected results of the corrections |
| `example_calibration/` | Inputs of one basin for 2001-2006 and the expected results of a short calibration |
| `Reports/` | Reports written by the scripts and tests (not versioned) |
| `docs/` | Documentation |

The data are not in the repository (soil files, vegetation, forcings, mizuRoute inputs, observations; ~2 GB plus
~15 GB of forcings). They are shared as archives that are extracted into the repository root
(`Scripts/config/data_release_README.md`); the scripts expect them there, under their original folder names
(`01_Forcings_VIC/`, `02_SoilFiles/`, `03_VegParams/`, `07_mizuRoute/`, `08_Calibration/common/`, …).

## Quick start

```bash
cp Scripts/config/machine.env.workstation Scripts/config/machine.env     # or .arc / .mac; edit the paths
# build VIC and mizuRoute: docs/calibration.md#building-the-models (on a Mac: bash Scripts/config/build_mac_binaries.sh)
Rscript example/run_example.R                                              # corrections of the inputs: RESULT: PASS
Rscript example_calibration/run_example.R                                  # a short calibration of one basin: RESULT: PASS
PREFLIGHT_ONLY=1 bash Scripts/tests/test_experiments_phase2.sh 4703002     # checks of the data of the 120 basins
bash Scripts/tests/test_experiments_phase2.sh 4703002 10 10 8              # the 4 experiments end to end in one basin
```

## Requirements

- R ≥ 4.1 with `GA`, `DEoptim`, `foreach`, `doParallel`, `ncdf4`, `readr`, `dplyr`, `tibble`, `data.table`, `readxl`,
  `lubridate` and `stringr` (the pipeline); `hydroGOF` (tests); `sf` and `terra` (mizuRoute inputs, spatial maps).
  Where the GA runs in parallel, `doRNG` must not be installed (or set `GA_ALLOW_DORNG=1`: the trajectory would then
  depend on the machine).
- gcc and make for VIC; gfortran and netCDF-Fortran for mizuRoute.
- GNU `parallel`; SLURM on the cluster.

## Licence

Not defined yet. The model sources included keep their own licences: mizuRoute (`mR/`, GNU GPL v3) and VIC 4.1.2
(`VIC_4.1.2.g.mod/`, University of Washington Land Surface Hydrology group, released as open source under the GNU
GPL). The example data (`example/`, `example_calibration/`) are small extracts
of the inputs of the research group and of the forcings of Build_Forcings (CR2MET v2.5, CC BY 4.0; ERA5, Copernicus
licence).
