#!/bin/bash
# ============================================================
# submit_ga.sh (ARC) -- submits the GA jobs of a list of basins for an
# experiment, each one as a chain of N_CHAIN links chained with
# --dependency=afterany (a link that reaches the time limit ends in
# TIMEOUT, not COMPLETED: hence afterany and not afterok). Each link resumes
# from the per-generation checkpoint; if the GA already finished, it exits at once.
#
# Usage:
#   EXPERIMENT=E1_Q_dist MANIFEST=Scripts/hpc/ga/ga_manifest_E1_Q_dist.csv \
#     bash Scripts/hpc/ga/submit_ga.sh
#   EXPERIMENT=E1_Q_dist TIME=3-00:00:00 bash Scripts/hpc/ga/submit_ga.sh <list>
#
# The list has one BNA per line ('#' = comment). The CSV manifest
# (basin,partition,time,n_chain[,cpus]; make_ga_manifest.R) sets partitions,
# time, links (with one spare) and cores per basin: the large ones go
# with more cores and on the fastest nodes (tiers, see make_ga_manifest.R).
#
# Partitions: those of SLURM_PARTITIONS in the machine.env of the machine (on ARC,
# the 5 CPU ones of 7 days); SLURM starts the job in the first one with room. The
# scripts carry no partition names, so they work on another HPC. Without
# SLURM_PARTITIONS no --partition is passed and sbatch uses only the default
# partition of the cluster (2026-10-15: on ARC it is cpu2019, the slowest).
# PARTITION=<a,b,...> (or the partition column of the manifest, with '|' because
# the CSV uses commas) changes them for one submission.
# Links: with a list, N_CHAIN=2 by default (1 + 1 spare). If a
# link reaches TIME, the next one resumes from the checkpoint; if the GA already
# finished, the spare one exits in seconds.
#
# Cores (2026-10-17): CPUS=<n> changes --cpus-per-task (default 30, that of
# run_ga_job.sh) and with it the number of workers of the GA. A generation evaluates
# ~82 individuals: with 90 workers it is ~1 round of trials instead of ~3 with 30 (they only
# fit on nodes of >= 90 cores; on ARC, cpu2025). The result does not depend on the
# number of workers: on resume, the GA continues the same from its checkpoint.
#
# Protection (2026-10-15): the basin is skipped if its GA already finished
# (results/DONE) or if it already has a job in the queue (running or waiting, with
# the same name GA_<EXP>_<BNA>). Two GAs of the same basin/experiment
# would write the same checkpoint (see the incident of duplicated chains of
# phase 1 in SESSION_LOG.md). So the full manifest can be submitted
# even if some basins are already finished or running. Since 2026-12-06 it
# submits nothing if the experiment has folders with state and without
# results/config.txt (earlier calibrations, see 06_run_optimization_pkg.R).
#
# AFTER_RUNNING=1 (2026-12-14): a basin whose only job in the queue is
# RUNNING is not skipped: the new chain is submitted behind that job
# (--dependency=afterany:<id>), so two GAs of the basin never run at once and
# there is no need to wait for it to end or to cancel it (cancelling it would
# lose the generation in progress). Useful to change the cores or links of a
# chain that is running (heavy tier of 2026-12-14). If the basin also has
# PENDING links, it is skipped as always (cancel them first).
#
# Job limit (2026-12-06): on ARC each user can have at most 4000
# jobs in the queue (MaxSubmitPU of the QoS; the links waiting for their
# dependency count). With links of 5 h an experiment is ~1300 jobs.
# Before submitting, the jobs already in the queue plus those of this
# submission are counted; if they exceed MAX_SUBMIT (4000), nothing is submitted (so no
# half chains are left when sbatch starts to reject). Submit fewer
# experiments at a time, or wait for the queue to go down.
# ============================================================

set -euo pipefail

: "${EXPERIMENT:?Missing EXPERIMENT (name of a Scripts/experiments/<EXP>.env)}"

ROOT_DIR="${ROOT_DIR:-${HOME}/Tesis}"

# The job inherits the environment of this session (sbatch --export=ALL). machine.env
# is loaded here so that the job is born with R in the PATH: on 2026-10-14 the 4 jobs
# of the first pilot died with "Rscript: command not found" (submitted from
# a session without the modules loaded).
set +u   # the "module" functions may use undefined variables
source "${ROOT_DIR}/Scripts/config/machine.env"
set -u
command -v Rscript > /dev/null 2>&1 || { echo "ERROR: Rscript is not available after loading machine.env" >&2; exit 1; }

PARTITION="${PARTITION:-${SLURM_PARTITIONS:-}}"   # empty = default partition of the cluster

LOG_DIR="${ROOT_DIR}/logs/ga/${EXPERIMENT}"
mkdir -p "${LOG_DIR}"

EXP_FOLDER="$(set +u; source "${ROOT_DIR}/Scripts/experiments/${EXPERIMENT}.env"; echo "${EXP_FOLDER}")"

# Calibrations from before 2026-12-06 (state without results/config.txt, see
# 06_run_optimization_pkg.R): with DONE they would be skipped as finished and with a
# checkpoint the job would stop at the start. It stops before submitting anything.
OLD=""
for r in "${ROOT_DIR}/08_Calibration/GA/${EXP_FOLDER}"/*/results; do
  [[ -d "${r}" && ! -f "${r}/config.txt" ]] || continue
  if [[ -f "${r}/DONE" || -f "${r}/eval_history.csv" || -f "${r}/checkpoints/checkpoint_latest.rds" ]]; then
    OLD+=" $(basename "$(dirname "${r}")")"
  fi
done
if [[ -n "${OLD}" ]]; then
  echo "ERROR: 08_Calibration/GA/${EXP_FOLDER} has calibrations from before 2026-12-06 (without results/config.txt):${OLD}" >&2
  echo "  Archive them and delete the folder before submitting (SESSION_LOG.md, section 6)." >&2
  exit 1
fi

QUEUED="$(squeue -u "${USER}" -h -o '%j' 2>/dev/null || true)"
# With AFTER_RUNNING=1, also the id and state of each job
QUEUED_JOBS=""
[[ "${AFTER_RUNNING:-0}" == 1 ]] && QUEUED_JOBS="$(squeue -u "${USER}" -h -o '%i %j %T' 2>/dev/null || true)"

# Id of the basin's job if it is the only one it has in the queue and it is RUNNING
# (AFTER_RUNNING=1); empty otherwise
running_link() {
  local jobs
  jobs="$(awk -v n="GA_${EXPERIMENT}_$1" 'NF == 3 && $2 == n' <<< "${QUEUED_JOBS}")"
  if [[ -n "${jobs}" && "$(grep -c . <<< "${jobs}")" == 1 && "$(awk '{print $3}' <<< "${jobs}")" == RUNNING ]]; then
    awk '{print $1}' <<< "${jobs}"
  fi
  return 0
}
MAX_SUBMIT="${MAX_SUBMIT:-4000}"

# Reason to skip a basin (empty = it is submitted)
skip_reason() {
  if [[ -f "${ROOT_DIR}/08_Calibration/GA/${EXP_FOLDER}/$1/results/DONE" ]]; then
    echo "GA already finished (results/DONE)"
  elif grep -qx "GA_${EXPERIMENT}_$1" <<< "${QUEUED}" && [[ -z "$(running_link "$1")" ]]; then
    echo "it already has a job in the queue (squeue)"
  fi
}

submit_chain() {
  local basin="$1" partition="${2:-${PARTITION//,/|}}" time="$3" n_chain="$4" cpus="${5:-${CPUS:-}}"
  local dep="" part_opt="" jid i why
  why="$(skip_reason "${basin}")"
  if [[ -n "${why}" ]]; then echo "skipped ${basin}: ${why}"; return 0; fi
  jid="$(running_link "${basin}")"
  if [[ -n "${jid}" ]]; then
    dep="--dependency=afterany:${jid}"
    echo "chained ${basin}: behind job ${jid} (RUNNING)"
  fi
  [[ -n "${partition}" ]] && part_opt="--partition=${partition//|/,}"

  for i in $(seq 1 "${n_chain}"); do
    jid=$(sbatch --parsable ${dep} ${part_opt} ${cpus:+--cpus-per-task=${cpus}} \
      --time="${time}" \
      --job-name="GA_${EXPERIMENT}_${basin}" \
      --chdir="${LOG_DIR}" --output="%x_%j.out" \
      --export=ALL,ROOT_DIR="${ROOT_DIR}",BASIN="${basin}",EXPERIMENT="${EXPERIMENT}" \
      "${ROOT_DIR}/Scripts/hpc/ga/run_ga_job.sh")
    dep="--dependency=afterany:${jid}"
    echo "${EXPERIMENT},${basin},${partition:-default},${time},${i},${jid},${cpus:-30}" | tee -a "${LOG_DIR}/submitted_jobs.csv"
  done
}

# Rows to submit: basin,partition,time,n_chain,cpus
ROWS=()
if [[ -n "${MANIFEST:-}" ]]; then
  while IFS=, read -r basin partition time n_chain cpus; do
    [[ -z "${basin}" ]] && continue
    ROWS+=("${basin},${partition},${time},${n_chain},${cpus}")
  done < <(tail -n +2 "${MANIFEST}")
else
  : "${1:?Missing the list of basins (or MANIFEST=<csv>)}"
  : "${TIME:?Missing TIME (e.g. 3-00:00:00)}"
  while read -r basin; do
    ROWS+=("${basin},${PARTITION//,/|},${TIME},${N_CHAIN:-2},")
  done < <(grep -vE '^\s*(#|$)' "$1")
fi

# Limit of jobs in the queue (see the header)
N_QUEUED=$(grep -c . <<< "${QUEUED}" || true)
N_NEW=0
for row in ${ROWS[@]+"${ROWS[@]}"}; do
  IFS=, read -r basin _ _ n_chain _ <<< "${row}"
  [[ -z "$(skip_reason "${basin}")" ]] && N_NEW=$((N_NEW + n_chain))
done
echo "Jobs: ${N_QUEUED} in the queue + ${N_NEW} in this submission = $((N_QUEUED + N_NEW)) (limit MAX_SUBMIT ${MAX_SUBMIT})"
if (( N_QUEUED + N_NEW > MAX_SUBMIT )); then
  echo "ERROR: would exceed the limit of jobs in the queue (${MAX_SUBMIT}); nothing is submitted. Submit fewer experiments at a time or wait for the queue to go down." >&2
  exit 1
fi

for row in ${ROWS[@]+"${ROWS[@]}"}; do
  IFS=, read -r basin partition time n_chain cpus <<< "${row}"
  submit_chain "${basin}" "${partition}" "${time}" "${n_chain}" "${cpus}"
done
