#!/bin/bash
# ============================================================
# run_final_all.sh -- final run of several basins on the workstation, with N
# basins at a time and HRU_JOBS VIC HRUs in parallel within each one
# (N x HRU_JOBS ~ available cores; the workstation has 32).
#
# Usage:
#   bash Scripts/final/run_final_all.sh <EXPERIMENT> <basin_list.txt> [N_BASINS] [HRU_JOBS]
#   bash Scripts/final/run_final_all.sh E1_Q_dist Scripts/hpc/basin_list_120.txt 4 8
#
# OPT_ALGORITHM=DDS for DDS results (default GA). At the end it runs
# collect_final_results.R, which gathers all the basins and experiments with a final
# run into 08_Calibration/<OPT_ALGORITHM>/final_summary/ (summary like
# plot_data.xlsx, metrics per period and series of Q and ET) and checks that each
# final run reproduces the calibration. Log per basin in
# 08_Calibration/<OPT_ALGORITHM>/<EXP_FOLDER>/<BASIN>/final.log.
# ============================================================

set -euo pipefail

EXPERIMENT="${1:?Usage: run_final_all.sh <EXPERIMENT> <list> [N_BASINS] [HRU_JOBS]}"
LIST="${2:?Usage: run_final_all.sh <EXPERIMENT> <list> [N_BASINS] [HRU_JOBS]}"
N_BASINS="${3:-4}"
HRU_JOBS="${4:-8}"

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${SCRIPTS_DIR}/config/machine.env"
source "${SCRIPTS_DIR}/experiments/${EXPERIMENT}.env"
export OPT_ALGORITHM="${OPT_ALGORITHM:-GA}"
EXP_DIR="${ROOT_DIR}/08_Calibration/${OPT_ALGORITHM}/${EXP_FOLDER}"

# One basin per call (exported function instead of a command built with
# xargs -I, which on macOS cannot exceed 255 characters).
run_one() {
  local b="$1"
  mkdir -p "${EXP_DIR}/${b}"
  if bash "${SCRIPTS_DIR}/final/run_final_best.sh" "${EXPERIMENT}" "${b}" "${HRU_JOBS}" > "${EXP_DIR}/${b}/final.log" 2>&1; then
    echo "OK ${b}"
  else
    echo "FAILED ${b} (see ${EXP_DIR}/${b}/final.log)"
  fi
}
export -f run_one
export EXP_DIR SCRIPTS_DIR EXPERIMENT HRU_JOBS
grep -vE '^\s*(#|$)' "${LIST}" | xargs -P "${N_BASINS}" -n 1 bash -c 'run_one "$1"' _

Rscript "${SCRIPTS_DIR}/final/collect_final_results.R"
