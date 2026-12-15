# DDS calibration with Ostrich (in preparation)

This folder will hold the scripts of the calibration with DDS (Dynamically Dimensioned Search, Tolson and Shoemaker
2007) as implemented in Ostrich (v17.12.19, whose source will be added with them): the experiment folder of a basin,
the job that runs and resumes Ostrich on the cluster, its submission and its monitor.

DDS will calibrate the same experiments as the genetic algorithm (`Scripts/hpc/ga/`, `docs/calibration_ga.md`), with
the same trial, objectives, parameters, bounds, log10 search, seed and record of evaluations
(`docs/calibration.md`). Its results will go to `08_Calibration/DDS/<EXP>/<basin>/`; the final run and the export
already accept them (`OPT_ALGORITHM=DDS`, `Scripts/hpc/common/export_results.sh <EXP> DDS`).
