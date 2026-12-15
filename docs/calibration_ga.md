# Calibration with the genetic algorithm

The genetic algorithm (R package `GA`) is the optimizer of phase 2 of the thesis: 100 individuals and 100 generations
per basin and experiment, on ARC (University of Calgary). The trial, the objectives, the experiments and the parameters
are in [calibration.md](calibration.md). A calibration with DDS (Ostrich) is in preparation (`Scripts/hpc/dds/`).

| Script | What it does |
|---|---|
| `Scripts/06_run_optimization_pkg.R` | The GA (or DE with `DEoptim`) over the trials, with checkpoints and the configuration signature |
| `Scripts/hpc/ga/make_ga_manifest.R` | Cores, partitions, time and links of every basin (`ga_manifest_<EXP>.csv`, `lists/`) |
| `Scripts/hpc/ga/submit_ga.sh` | Submits one chain of jobs per basin |
| `Scripts/hpc/ga/run_ga_job.sh` | One link: inputs to the node (`hpc/common/prepare_basin_job.sh`) and the GA from its checkpoint |
| `Scripts/hpc/ga/monitor_ga.sh` | Progress of an experiment (generation, best objective, state in the queue) |
| `Scripts/hpc/common/export_results.sh <EXP>` | Packs the results of an experiment for the final run |
| `Scripts/hpc/ga/timing/` | Measured minutes per generation (VIC 4.1.2.g, E1), the costs of the manifest |

## The algorithm

`Scripts/06_run_optimization_pkg.R` runs `GA::ga()` (or DE with `DEoptim`) over the trials:

- The default configuration of the package except `popSize` 100 and `maxiter` 100 (linear-scaling selection).
- Failed trials enter the GA as `NA`.
- Seed 981983103 in every basin. The GA stops if `doRNG` is installed and it runs in parallel
  (`%dorng%` would change the trajectory with the machine; `GA_ALLOW_DORNG=1` forces it).
- The GA runs on a FORK cluster made once: the workers do not see later changes in the memory of the master, so the
  current generation is passed to them through a file. The fitness cache key is exact (`%.17g`).
- **Checkpoint and exact resume.** The state is saved after every generation; a resumed run follows the same
  trajectory as one without stops (`Scripts/tests/test_ga_resume.sh`).
- **Clean stop.** With `GA_DEADLINE` (the end of the SLURM job, from `squeue`), the GA saves the checkpoint and exits
  with code 99 when the next generation would not fit (margin: 1.1 × the slowest generation + 300 s);
  `run_ga_job.sh` takes it as a pause and the next link of the chain resumes.
- **Configuration signature** (`results/config.txt`): objective, weights, forcings, LAI source, initial moisture,
  routing, periods of the basin, md5 of the bounds, population and seed. It is written when a calibration starts and
  must match when it resumes; otherwise the script stops without evaluating anything. A folder with a checkpoint, a
  record or `DONE` but no `config.txt` belongs to an older calibration: it is not resumed, and `submit_ga.sh` submits
  nothing for it.

Outputs per basin (`08_Calibration/GA/<EXP>/<basin>/results/`): `eval_history.csv` (every trial), `generations.csv`,
`best_params.csv`, `best_eval.csv`, `best_overall.csv`, `best_history.csv`, `optimization_summary.txt`,
`checkpoints/`, `config.txt` and `DONE`.

## Running on ARC (SLURM)

Machine settings and builds: [calibration.md](calibration.md#optimizers).

```bash
Rscript Scripts/hpc/ga/make_ga_manifest.R                  # manifest of every experiment
EXPERIMENT=E1_Q_dist MANIFEST=Scripts/hpc/ga/ga_manifest_E1_Q_dist.csv bash Scripts/hpc/ga/submit_ga.sh
bash Scripts/hpc/ga/monitor_ga.sh E1_Q_dist
bash Scripts/hpc/common/export_results.sh E1_Q_dist
```

- **Manifest** (`make_ga_manifest.R`): cores, partitions, time and number of links per basin from the VIC load of the
  basin, VB = Σ over its cells of (vegetation tiles + 1) × elevation bands. Tiers since 2026-12-14: VB ≥ 2000: 96
  cores on `cpu2025` (a whole generation in one round of trials) with links of 24 h; 900-1999: 48 cores on
  `cpu2021`, `cpu2022`, `cpu2023` and the `*-bf24` partitions, 24 h; 600-899: 40 cores, 5 h; < 600: 30 cores, 5 h
  (5 h is the limit of the `*-bf05` backfill partitions; `MAX_LINK_HOURS` caps all tiers). With 5-h links the
  heaviest basins fit only 1 to 3 generations per link, and each one waited in the queue. Links = 100 generations /
  generations that fit in one link on the slowest partition (× `SAFETY` 1.25), plus 1 spare. Rebuild it if the
  bands or the VegParam files change.
- **Submission** (`submit_ga.sh`): one chain of jobs per basin (`--dependency=afterany`); it skips finished basins
  (`results/DONE`) and those with a job in the queue, and submits nothing if the queue would pass `MAX_SUBMIT`
  (ARC: 4000 jobs per user). With `AFTER_RUNNING=1`, a basin whose only job in the queue is RUNNING gets its new chain
  behind that job (`afterany`): a running chain can be resubmitted with other cores or links without cancelling it.
- **Each job** (`run_ga_job.sh` → `prepare_basin_job.sh`) copies the inputs of the basin to the node, writes the
  Globals files and resumes the GA from its checkpoint. The job that finishes the GA cancels the links of its chain
  that are still pending.
- Without a manifest, the jobs use `SLURM_PARTITIONS` of `machine.env` and `CPUS`.

### Other clusters

Another cluster needs its `machine.env` and a profile in `make_ga_manifest.R` (`COST`, `TIERS`, link length).
