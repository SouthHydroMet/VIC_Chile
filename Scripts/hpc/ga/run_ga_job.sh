#!/bin/bash
#SBATCH --job-name=GA
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=30
#SBATCH --mem-per-cpu=2500M
#SBATCH --time=7-00:00:00
#SBATCH --output=%x_%j.out

# ============================================================
# run_ga_job.sh (ARC) -- GA calibration of ONE basin and ONE experiment.
#
# Usage (normally via submit_ga.sh):
#   sbatch --export=ALL,BASIN=4703002,EXPERIMENT=E1_Q_dist \
#     Scripts/hpc/ga/run_ga_job.sh
#
# Steps:
#   1. Loads machine.env (paths and modules of ARC) and the experiment
#      (Scripts/experiments/<EXPERIMENT>.env: objective, OUTVARS, bounds,
#      periods).
#   2. Copies the static inputs of the basin to the local disk of the node
#      (forcings, soil, vegetation, mizuRoute): 30 VICs read them at once in
#      each generation, better from local disk than from /home.
#   3. Generates the Globals of the basin right there (make_vic_globals.R), with
#      paths of this node, simulation period of the v2 Excel file and OUTVARS of the
#      experiment.
#   4. Computes once the fixed config of the basin (outlet segment of
#      mizuRoute and calibration period).
#   5. Runs the GA (06_run_optimization_pkg.R) with RESUME=1: if there is a
#      checkpoint of an earlier job of the same basin/experiment, it continues
#      from the last complete generation.
# The evaluation record, the summary per generation and the checkpoint
# stay in $ROOT_DIR/08_Calibration/GA/<EXP_FOLDER>/<BASIN>/results/ and are
# updated when each generation closes; the local disk of the node is deleted when
# the job ends.
#
# If the GA already finished (results/DONE), the job exits without doing anything: so the
# extra links of a chain (submit_ga.sh) do not spend queue hours. Since 2026-12-10 the
# job that finishes the GA also cancels the links of its chain still pending
# (cancel_spare_links).
#
# Clean stop (2026-12-06, links of 5 h): the GA gets the end time
# of the job (GA_DEADLINE, from squeue). If the next generation does not fit, the
# GA saves the checkpoint and exits with 99; this script takes it as a pause: without
# DONE and with code 0 (COMPLETED in sacct), and the next link resumes.
# GA_DEADLINE can be set by hand (tests); outside SLURM there is no deadline.
# ============================================================

set -euo pipefail

: "${BASIN:?Missing BASIN}"
: "${EXPERIMENT:?Missing EXPERIMENT (name of a Scripts/experiments/<EXP>.env)}"

ROOT_DIR="${ROOT_DIR:-${HOME}/Tesis}"
source "${ROOT_DIR}/Scripts/config/machine.env"

# Without R no trial is possible: stop at once and with data (2026-10-14: the
# first pilot died with "Rscript: command not found" in prepare_basin_job).
if ! command -v Rscript > /dev/null 2>&1; then
  echo "ERROR: Rscript is not available on $(hostname -s) after loading machine.env." >&2
  echo "  module: $(type -t module || echo 'not defined') | PATH=${PATH}" >&2
  echo "  Submit with submit_ga.sh/submit_dds.sh, which load machine.env before sbatch." >&2
  exit 1
fi
source "${ROOT_DIR}/Scripts/experiments/${EXPERIMENT}.env"

N_GEN="${N_GEN:-100}"
N_POP="${N_POP:-100}"
SEED="${SEED:-981983103}"
# 30 workers (2026-10-14, before 25): each generation evaluates ~82 new
# individuals; with 30 that is ~3 rounds of trials instead of ~4 (make_ga_manifest.R).
N_CORES="${SLURM_CPUS_PER_TASK:-30}"

BASIN_DIR="${ROOT_DIR}/08_Calibration/GA/${EXP_FOLDER}/${BASIN}"
mkdir -p "${BASIN_DIR}/results"

# Spare links (2026-12-10): once the GA has finished, the rest of the chain
# (same job name, PENDING behind this job) would only find results/DONE and
# exit in seconds. The Alliance asks for jobs of at least 1 h, and on ARC they
# hold queue slots (MaxSubmitPU), so they are cancelled. Only when this job is
# a link of the chain (name GA_<EXPERIMENT>_<BASIN>, given by submit_ga.sh):
# a test inside salloc or outside SLURM never cancels anything.
cancel_spare_links() {
  local chain="GA_${EXPERIMENT}_${BASIN}"
  [[ -n "${SLURM_JOB_ID:-}" && "${SLURM_JOB_NAME:-}" == "${chain}" ]] || return 0
  command -v scancel > /dev/null 2>&1 || return 0
  scancel --user="${USER}" --state=PENDING --name="${chain}" 2> /dev/null \
    && echo "== Spare links of ${chain} cancelled (PENDING)" || true
}

# A DONE without results/config.txt is from a calibration before 2026-12-06
# (another configuration; see 06_run_optimization_pkg.R): it does not count as finished.
if [[ -f "${BASIN_DIR}/results/DONE" && ! -f "${BASIN_DIR}/results/config.txt" ]]; then
  echo "ERROR: ${BASIN_DIR}/results/DONE without results/config.txt: calibration from before 2026-12-06. Archive and delete the folder." >&2
  exit 1
fi
if [[ -f "${BASIN_DIR}/results/DONE" ]]; then
  echo "GA already finished for ${EXPERIMENT}/${BASIN} ($(cat "${BASIN_DIR}/results/DONE")). Nothing to do."
  cancel_spare_links
  exit 0
fi

JOB_TMP="${NODE_TMP_BASE}/ga_${SLURM_JOB_ID:-$$}"
trap 'rm -rf "${JOB_TMP}"' EXIT
mkdir -p "${JOB_TMP}"

# awk reads all the output (no 'exit'): if it ended before lscpu, lscpu would
# get SIGPIPE (code 141) and, with pipefail + set -e, it would kill the job.
CPU_MODEL="$(lscpu 2>/dev/null | awk -F: '/Model name/ && m == "" {gsub(/^ +/, "", $2); m = $2} END {print m}' || true)"
echo "== ${EXPERIMENT} / ${BASIN} | job ${SLURM_JOB_ID:-local} | partition ${SLURM_JOB_PARTITION:-?} | node $(hostname -s) (${CPU_MODEL:-?}) | ${N_CORES} cores | $(date '+%F %T')"

# ------------------------------------------------------------
# 2-4. Inputs to the local disk, Globals and fixed config of the basin
#      (shared with run_dds_job.sh)
# ------------------------------------------------------------

source "${ROOT_DIR}/Scripts/hpc/common/prepare_basin_job.sh"
prepare_basin_job "${BASIN}"

# ------------------------------------------------------------
# 5. GA
# ------------------------------------------------------------

export SCRATCH_ROOT="${JOB_TMP}/scratch"
export RESUME=1
export VIC_HRU_PARALLEL_JOBS=1   # 1 core per individual: its HRUs run in series

# End time of the job for the clean stop (squeue %e: 2026-12-07T03:00:00)
if [[ -z "${GA_DEADLINE:-}" && -n "${SLURM_JOB_ID:-}" ]]; then
  END_TIME="$(squeue -h -j "${SLURM_JOB_ID}" -o %e 2>/dev/null || true)"
  GA_DEADLINE="$(date -d "${END_TIME}" +%s 2>/dev/null || true)"
  [[ -n "${GA_DEADLINE}" ]] || echo "WARN: could not read the end time of the job (squeue: '${END_TIME}'): no clean stop, the TIMEOUT cuts in the middle of a generation."
fi
export GA_DEADLINE="${GA_DEADLINE:-}"

set +e
Rscript "${ROOT_DIR}/Scripts/06_run_optimization_pkg.R" \
  GA "${EXP_FOLDER}" VIC "${BASIN}" "${N_GEN}" "${N_CORES}" "${N_POP}" "${SEED}"
GA_EXIT=$?
set -e

if [[ "${GA_EXIT}" -eq 0 ]]; then
  echo "job ${SLURM_JOB_ID:-local} $(date '+%F %T')" > "${BASIN_DIR}/results/DONE"
  echo "== GA finished: ${EXPERIMENT} / ${BASIN} ($(date '+%F %T'))"
  cancel_spare_links
elif [[ "${GA_EXIT}" -eq 99 ]]; then
  echo "== GA paused for time: ${EXPERIMENT} / ${BASIN} ($(date '+%F %T')). The next link resumes from the checkpoint."
  exit 0
else
  echo "== GA exited with code ${GA_EXIT}: ${EXPERIMENT} / ${BASIN}. If it was for time, the next link resumes from the checkpoint."
fi

exit "${GA_EXIT}"
