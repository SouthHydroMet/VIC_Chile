#!/bin/bash
# ============================================================
# run_final_best.sh -- final run of ONE basin with the best parameters
# of the calibration (GA by default; OPT_ALGORITHM=DDS for DDS), with ALL
# the VIC output variables (workstation, not ARC).
#
# Usage:
#   bash Scripts/final/run_final_best.sh <EXPERIMENT> <BASIN> [HRU_JOBS]
#   (EXPERIMENT = E1_Q_dist | E2_QET_dist; HRU_JOBS = VIC HRUs in parallel)
#
# Needs results/best_params.csv in
# 08_Calibration/<OPT_ALGORITHM>/<EXP_FOLDER>/<BASIN>/ (brought by
# export_results.sh from ARC). Another parameter file: BEST_PARAMS=<csv>.
#
# Steps:
#   1. Globals with all the OUTVARS (Scripts/config/outvars_full.txt) and
#      the simulation period of the v2 Excel.
#   2. One complete trial (run_one_trial.sh) with those parameters: VIC ->
#      mizuRoute -> calib metrics with the objective of the experiment.
#   3. Reproducibility check: the calib fitness must match the one
#      the calibration found on ARC (final/reproducibility.txt).
#   4. 09_final_metrics.R: metrics of calib, eval1, eval2, eval and
#      calib_eval, and series of Q and ET of the whole period.
#   5. Compresses vic_outputs (gzip; 05_Metrics.R and 02_TotalRunoffNC.R read .gz).
# Everything stays in 08_Calibration/<OPT_ALGORITHM>/<EXP_FOLDER>/<BASIN>/final/.
# ============================================================

set -euo pipefail

EXPERIMENT="${1:?Usage: run_final_best.sh <EXPERIMENT> <BASIN> [HRU_JOBS]}"
BASIN="${2:?Usage: run_final_best.sh <EXPERIMENT> <BASIN> [HRU_JOBS]}"
HRU_JOBS="${3:-8}"

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${SCRIPTS_DIR}/config/machine.env"
source "${SCRIPTS_DIR}/experiments/${EXPERIMENT}.env"

OPT_ALGORITHM="${OPT_ALGORITHM:-GA}"
BASIN_DIR="${ROOT_DIR}/08_Calibration/${OPT_ALGORITHM}/${EXP_FOLDER}/${BASIN}"
BEST="${BEST_PARAMS:-${BASIN_DIR}/results/best_params.csv}"
FINAL="${BASIN_DIR}/final"

[[ -f "${BEST}" ]] || { echo "ERROR: ${BEST} does not exist" >&2; exit 1; }

rm -rf "${FINAL}" "${BASIN_DIR}/work/gen_9999"
mkdir -p "${FINAL}"

# Exact parameters (2026-12-14): results/best_params.csv kept 15 significant digits (write.csv) until 2026-12-14, but
# the GA evaluated the full doubles, and VIC can respond to a change in the 16th digit (example_calibration/, basin
# 12586001: fitness 0.0710719634 from best_params.csv against 0.0710713757 in the GA; with the exact values, identical).
# With a GA checkpoint and no BEST_PARAMS, the final run uses the exact best of the checkpoint (checked against
# best_params.csv within 1e-12) and writes it to final/best_params_exact.csv with the writer of the GA trials
# (readr::write_csv, write_params_csv() of calibration_common.R): the trial reads the file with R, whose parser is
# not correctly rounded for every 17-digit number, so only the same text gives the same doubles (with %.17g, 3 of the
# 21 parameters of that example changed in the last bit and the fitness in the 6th decimal).
CKPT="${BASIN_DIR}/results/checkpoints/checkpoint_latest.rds"
if [[ -z "${BEST_PARAMS:-}" && "${OPT_ALGORITHM}" == "GA" && -f "${CKPT}" ]]; then
  if Rscript -e 'a <- commandArgs(TRUE); x <- readRDS(a[1])$best_params; b <- read.csv(a[2])
      if (is.null(x) || !setequal(names(x), b$parameter)) stop("the checkpoint has no best_params with the same parameters")
      d <- max(abs(x[b$parameter] - b$value) / pmax(abs(b$value), 1e-300))
      if (!(d <= 1e-12)) stop("the best of the checkpoint differs from best_params.csv, relative ", d)
      readr::write_csv(data.frame(parameter = b$parameter, value = as.numeric(x[b$parameter])), a[3])' \
      "${CKPT}" "${BEST}" "${FINAL}/best_params_exact.csv"; then
    BEST="${FINAL}/best_params_exact.csv"
  else
    echo "WARN: exact parameters not taken from the checkpoint; the final run uses best_params.csv (15 digits)" >&2
  fi
fi

echo "[${OPT_ALGORITHM} ${EXPERIMENT}/${BASIN}] final run with ${BEST} ($(date '+%F %T'))"

export OUTVARS="$(grep -vE '^\s*(#|$)' "${SCRIPTS_DIR}/config/outvars_full.txt" | paste -sd, -)"
export GLOBALS_DIR="${FINAL}/globals"
Rscript "${SCRIPTS_DIR}/make_vic_globals.R" "${BASIN}" "${GLOBALS_DIR}"

unset SCRATCH_ROOT MR_SEG_ID STAT_START_DATE STAT_END_DATE
export VIC_HRU_PARALLEL_JOBS="${HRU_JOBS}"
export METRICS_ET=1 SAVE_Q_DAILY=1 SAVE_ET_PIXELS=1
export MR_FULL_OUTPUT=1   # mizuRoute with its 4 variables (03_prepare_mizuroute_inputs.R)

set +e
bash "${SCRIPTS_DIR}/run_one_trial.sh" "${OPT_ALGORITHM}" "${EXP_FOLDER}" VIC "${BASIN}" 9999 1 "${BEST}"
TRIAL_EXIT=$?
set -e

mv "${BASIN_DIR}/work/gen_9999/ind_0001" "${FINAL}/run"
rmdir "${BASIN_DIR}/work/gen_9999" 2>/dev/null || true

if [[ "${TRIAL_EXIT}" -ne 0 ]]; then
  echo "ERROR: the final trial failed (exit ${TRIAL_EXIT}, status $(cat "${FINAL}/run/status.txt")). Logs in ${FINAL}/run/log/" >&2
  exit "${TRIAL_EXIT}"
fi

# Reproducibility: same calib fitness as in the calibration (best_eval.csv).
CAL_FIT="NA"
[[ -f "${BASIN_DIR}/results/best_eval.csv" ]] && \
  CAL_FIT=$(Rscript -e 'x <- read.csv(commandArgs(TRUE)[1]); cat(sprintf("%.10f", x$objective[1]))' "${BASIN_DIR}/results/best_eval.csv")
RUN_FIT=$(cat "${FINAL}/run/metrics/objective.txt")
printf 'fitness_calibration=%s\nfitness_final=%s\n' "${CAL_FIT}" "${RUN_FIT}" > "${FINAL}/reproducibility.txt"
echo "[${OPT_ALGORITHM} ${EXPERIMENT}/${BASIN}] fitness calibration=${CAL_FIT} | final run=${RUN_FIT}"

Rscript "${SCRIPTS_DIR}/final/09_final_metrics.R" "${BASIN}" "${FINAL}/run" "${EXPERIMENT}" "${FINAL}"

find "${FINAL}/run/vic_outputs" -name 'fluxes_*' ! -name '*.gz' -print0 | xargs -0 -P "${HRU_JOBS}" -n 1 gzip -f -9

echo "[${EXPERIMENT}/${BASIN}] done ($(date '+%F %T')): ${FINAL}"
