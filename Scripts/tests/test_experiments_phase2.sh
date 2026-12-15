#!/bin/bash
# ============================================================
# test_experiments_phase2.sh -- end-to-end test of the 4 experiments
# of phase 2 before launching them on ARC (2026-12-06, requested by the user).
#
# Experiments, in the order of the thesis:
#   1 E1_Q_dist     Q:    (KGE(Q) + KGE(1/Q)) / 2 (Garcia et al. 2017)    max
#   2 E3_KGE_dist   Q:    KGE(Q)                                         max
#   3 E4_GQET_dist  Q+ET: sqrt(0.8 (1 - Garcia)^2 + 0.2 (1 - Esp)^2)     min
#   4 E2_QET_dist   Q+ET: sqrt(0.8 (1 - KGE)^2 + 0.2 (1 - Esp)^2)        min
#
# Steps (the checks are in test_experiments_phase2.R):
#   P0 preflight without VIC, 120 basins: .env, formulas of metrics_lib.R against
#      hydroGOF, periods, forcings, observations of Q and ET, and manifests.
#   P1 per experiment, the ARC job as is (hpc/ga/run_ga_job.sh: inputs to the
#      local disk, Globals, mizuRoute config and GA) with N_POP individuals:
#      2 generations, and then one more resuming from the checkpoint. In the first
#      one, also the clean stop (GA_DEADLINE already passed: it closes generation 3,
#      exits with 99 and run_ga_job.sh takes it as a pause without DONE; 2026-12-06)
#      and that it does not resume with another configuration (VIC_FORCINGS=group:
#      results/config.txt). monitor_ga.sh shows the OF with its sign.
#   P2 final run of each experiment (final/run_final_best.sh): same fitness
#      as the GA, and metrics of Q, 1/Q and ET in calib, eval1, eval2, eval and
#      calib_eval.
#   P3 summarize_calibration.R and collect_final_results.R with the 4.
#   P4 export_results.sh: the bundle brings what the final run needs.
#   P5 submit_ga.sh with a simulated sbatch and the 4 manifests: afterany
#      chains, skips the finished basin and the one in the queue; submits
#      nothing if it would exceed the limit of jobs in the queue (MAX_SUBMIT) nor
#      if there is an earlier calibration without results/config.txt (run_ga_job.sh
#      does not take it either).
#
# Usage (from the root, with the machine.env of the machine):
#   bash Scripts/tests/test_experiments_phase2.sh [BASIN] [N_POP] [N_CORES] [HRU_JOBS] 2>&1 | tee test_experiments.log
#   Default 4703002 10 10 8 (on the Mac, ~50 min). PREFLIGHT_ONLY=1: only P0 (seconds; works on ARC and the workstation).
#   TAG=<x>: test folder TEST_experiments_<x> and report <date>_test_experiments_<x> (those of an earlier run
#   with the same name are deleted at the start).
#
# The GA and final runs are done in the real folders 08_Calibration/GA/<EXP>/<BASIN> (run_final_best.sh,
# monitor_ga.sh, the summaries and the export use them); the test stops if any of them already exists and at the end
# moves them to 08_Calibration/GA/TEST_experiments/<EXP>/ (it can be deleted). The report goes to
# Reports/<date>_test_experiments/.
# ============================================================

set -uo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${SCRIPTS_DIR}/config/machine.env"
export ROOT_DIR
cd "${ROOT_DIR}"

BASIN="${1:-4703002}"
N_POP="${2:-10}"
N_CORES="${3:-10}"
HRU_JOBS="${4:-8}"
EXPS=(E1_Q_dist E3_KGE_dist E4_GQET_dist E2_QET_dist)
GA_DIR="${ROOT_DIR}/08_Calibration/GA"
# TAG (2026-12-06): suffix of the test folder and of the report, so as not to delete those of another run of the same day
OUT="${GA_DIR}/TEST_experiments${TAG:+_${TAG}}"
REPORT="${ROOT_DIR}/Reports/$(date +%Y%m%d)_test_experiments${TAG:+_${TAG}}"
TESTER="${SCRIPTS_DIR}/tests/test_experiments_phase2.R"
T_START=${SECONDS}

FAILED=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=$((FAILED + 1)); }
tester() { Rscript "${TESTER}" "$@" || FAILED=$((FAILED + 1)); }
# Variables of the experiment ($1) in a subshell, for the checks in R
with_exp() { local e="$1"; shift; ( source "${SCRIPTS_DIR}/experiments/${e}.env"; "$@" ); }

rm -rf "${REPORT}"; mkdir -p "${REPORT}"
echo "== test_experiments_phase2 | ${BASIN} | N_POP ${N_POP} | ${N_CORES} cores | $(hostname -s) | $(date '+%F %T')"

# ------------------------------------------------------------
echo; echo "== P0 Preflight (120 basins, without VIC)"
# ------------------------------------------------------------
ENV_CSV="${REPORT}/experiments_env.csv"
echo "exp,EXP_FOLDER,CALIB_OBJECTIVE,OUTVARS,PARAM_BOUNDS_FILE,PERIODS_FILE,INIT_MOIST_FROM_DEPTH,OF_W_Q,OF_W_ET,MIN_N_ET_WINDOWS" > "${ENV_CSV}"
for e in "${EXPS[@]}"; do
  ( unset OF_W_Q OF_W_ET MIN_N_ET_WINDOWS; source "${SCRIPTS_DIR}/experiments/${e}.env"
    echo "${e},${EXP_FOLDER},${CALIB_OBJECTIVE},\"${OUTVARS}\",${PARAM_BOUNDS_FILE},${PERIODS_FILE},${INIT_MOIST_FROM_DEPTH:-},${OF_W_Q:-},${OF_W_ET:-},${MIN_N_ET_WINDOWS:-}" ) >> "${ENV_CSV}"
done
tester preflight "${REPORT}" "${ENV_CSV}" "${BASIN}"

if [[ "${PREFLIGHT_ONLY:-0}" == 1 ]]; then
  echo; echo "== End (preflight only). Failures: ${FAILED}"; exit $(( FAILED > 0 ))
fi

for e in "${EXPS[@]}"; do
  if [[ -e "${GA_DIR}/${e}/${BASIN}" ]]; then
    echo "ERROR: ${GA_DIR}/${e}/${BASIN} already exists; this test does not overwrite results. If it is from an earlier test, delete it." >&2
    exit 1
  fi
done
rm -rf "${OUT}"; mkdir -p "${OUT}/logs"

run_ga() {   # $1 experiment, $2 generations, $3 label of the log; then, extra VAR=value
  local e="$1" ng="$2" tag="$3"; shift 3
  env "$@" BASIN="${BASIN}" EXPERIMENT="${e}" N_GEN="${ng}" N_POP="${N_POP}" SLURM_CPUS_PER_TASK="${N_CORES}" \
    bash "${SCRIPTS_DIR}/hpc/ga/run_ga_job.sh" > "${OUT}/logs/${e}_${tag}.log" 2>&1
}

# ------------------------------------------------------------
echo; echo "== P1 Short GA of the 4 experiments (run_ga_job.sh of ARC)"
# ------------------------------------------------------------
for e in "${EXPS[@]}"; do
  BD="${GA_DIR}/${e}/${BASIN}"; RD="${BD}/results"; t0=${SECONDS}
  run_ga "${e}" 2 g2; st=$?
  [[ ${st} -eq 0 && -f "${RD}/DONE" && -f "${RD}/config.txt" ]] && pass "${e}: 2 generations, DONE and config.txt" \
    || { fail "${e}: GA of 2 generations (exit ${st}, see ${OUT}/logs/${e}_g2.log)"; continue; }
  rm -f "${RD}/DONE"
  RESUMED=2
  if [[ "${e}" == "${EXPS[0]}" ]]; then
    # Clean stop (2026-12-06): with the deadline already passed, the GA closes generation 3 of 4, saves the checkpoint
    # and exits with 99; run_ga_job.sh takes it as a pause (code 0, without DONE). Then it is finished with N_GEN=3.
    BP0="$(cat "${RD}/best_params.csv")"   # the one of the 2 generations: the pause does not rewrite it
    run_ga "${e}" 4 pause GA_DEADLINE="$(date +%s)"; st=$?
    LG="${OUT}/logs/${e}_pause.log"
    [[ ${st} -eq 0 && ! -f "${RD}/DONE" && "$(cat "${RD}/best_params.csv")" == "${BP0}" && $(( $(wc -l < "${RD}/generations.csv") - 1 )) -eq 3 ]] \
      && grep -q "GA paused after generation 3/4" "${LG}" && grep -q "== GA paused for time" "${LG}" \
      && pass "${e}: clean stop: closes generation 3, saves the checkpoint and exits without DONE (code 0)" \
      || fail "${e}: clean stop (exit ${st}, see ${LG})"
    RESUMED=3
  fi
  run_ga "${e}" 3 g3; st=$?
  [[ ${st} -eq 0 ]] && grep -q "Resuming GA from checkpoint: ${RESUMED}/3" "${OUT}/logs/${e}_g3.log" && grep -q "Configuration equal" "${OUT}/logs/${e}_g3.log" \
    && pass "${e}: resumes from the checkpoint of generation ${RESUMED} with the same configuration" \
    || fail "${e}: resume (exit ${st}, see ${OUT}/logs/${e}_g3.log)"
  echo "     ${e}: GA in $(( SECONDS - t0 )) s"

  BEST_LINE="$(with_exp "${e}" Rscript "${TESTER}" ga "${BD}" "${e}" 3 "${REPORT}/ga.csv")" || FAILED=$((FAILED + 1))
  echo "${BEST_LINE}" | grep -v "^BEST_OF="
  BEST_OF="$(echo "${BEST_LINE}" | sed -n 's/^BEST_OF=//p')"

  if [[ "${e}" == "${EXPS[0]}" ]]; then
    NH=$(wc -l < "${RD}/eval_history.csv"); NG=$(wc -l < "${RD}/generations.csv")
    cp "${RD}/DONE" "${OUT}/DONE_${e}"; rm -f "${RD}/DONE"
    run_ga "${e}" 4 other_config VIC_FORCINGS=group; st=$?
    [[ ${st} -ne 0 ]] && grep -q "The current configuration is not the one of the calibration saved" "${OUT}/logs/${e}_other_config.log" \
      && [[ $(wc -l < "${RD}/eval_history.csv") -eq ${NH} && $(wc -l < "${RD}/generations.csv") -eq ${NG} ]] \
      && pass "${e}: with VIC_FORCINGS=group it does not resume (config.txt) and evaluates nothing" \
      || fail "${e}: resumed with another configuration (exit ${st}, see ${OUT}/logs/${e}_other_config.log)"
    grep -A2 "saved:" "${OUT}/logs/${e}_other_config.log" | sed 's/^/     /'
    cp "${OUT}/DONE_${e}" "${RD}/DONE"
  fi

  MON="$(bash "${SCRIPTS_DIR}/hpc/ga/monitor_ga.sh" "${e}" 3 2>&1)"
  MON_OF="$(echo "${MON}" | awk -v b="${BASIN}" '$1 == b {print $3}')"
  [[ -n "${BEST_OF}" && "${MON_OF}" == "${BEST_OF}" ]] && pass "${e}: monitor_ga.sh shows the OF with its sign (${MON_OF})" \
    || { fail "${e}: monitor_ga.sh (best OF ${BEST_OF}; monitor:)"; echo "${MON}"; }
done

# ------------------------------------------------------------
echo; echo "== P2 Final run of the 4 (run_final_best.sh, all the OUTVARS)"
# ------------------------------------------------------------
for e in "${EXPS[@]}"; do
  [[ -f "${GA_DIR}/${e}/${BASIN}/results/best_params.csv" ]] || { fail "${e}: no best_params.csv"; continue; }
  t0=${SECONDS}
  bash "${SCRIPTS_DIR}/final/run_final_best.sh" "${e}" "${BASIN}" "${HRU_JOBS}" > "${OUT}/logs/${e}_final.log" 2>&1 \
    || { fail "${e}: final run (see ${OUT}/logs/${e}_final.log)"; continue; }
  echo "     ${e}: final run in $(( SECONDS - t0 )) s"
  with_exp "${e}" Rscript "${TESTER}" final "${GA_DIR}/${e}/${BASIN}" "${e}" "${REPORT}/final.csv" || FAILED=$((FAILED + 1))
done

# ------------------------------------------------------------
echo; echo "== P3 Summaries of the calibration and of the final runs"
# ------------------------------------------------------------
Rscript "${SCRIPTS_DIR}/final/summarize_calibration.R" "${OUT}/calib_summary" "${EXPS[@]}" > "${OUT}/logs/summarize.log" 2>&1
N=$(Rscript -e 'x <- read.csv(commandArgs(TRUE)[1]); cat(sum(x$experiment %in% commandArgs(TRUE)[-1] & is.finite(x$OF)))' \
  "${OUT}/calib_summary/calib_summary.csv" "${EXPS[@]}" 2>/dev/null)
[[ "${N}" == 4 ]] && pass "summarize_calibration.R: the 4 experiments with OF" || fail "summarize_calibration.R (${N:-0} rows; see ${OUT}/logs/summarize.log)"
Rscript "${SCRIPTS_DIR}/final/collect_final_results.R" "${OUT}/final_summary" "${EXPS[@]}" > "${OUT}/logs/collect.log" 2>&1
N=$(Rscript -e 'x <- read.csv(commandArgs(TRUE)[1]); cat(nrow(x))' "${OUT}/final_summary/final_summary.csv" 2>/dev/null)
[[ "${N}" == 4 ]] && pass "collect_final_results.R: final_summary.csv with the 4 experiments" || fail "collect_final_results.R (${N:-0} rows; see ${OUT}/logs/collect.log)"
cp "${OUT}/calib_summary/calib_summary.csv" "${OUT}/final_summary/final_summary.csv" "${REPORT}/" 2>/dev/null

# ------------------------------------------------------------
echo; echo "== P4 Export (export_results.sh)"
# ------------------------------------------------------------
for e in "${EXPS[@]}"; do
  TGZ="$(bash "${SCRIPTS_DIR}/hpc/common/export_results.sh" "${e}" 2>&1 | grep -o '/[^ ]*\.tar\.gz' | head -1)"
  L="$(tar -tzf "${TGZ}" 2>/dev/null)"
  P="08_Calibration/GA/${e}/${BASIN}"
  miss=""
  for f in results/best_params.csv results/best_eval.csv results/config.txt results/DONE results/generations.csv \
           results/eval_history.csv.gz results/checkpoints/checkpoint_latest.rds best/best_params.csv; do
    grep -qx "${P}/${f}" <<< "${L}" || miss+=" ${f}"
  done
  [[ -n "${TGZ}" && -z "${miss}" ]] && pass "${e}: the exported bundle brings results/ (with config.txt) and best/" \
    || fail "${e}: export (${TGZ:-no bundle}; missing:${miss})"
  [[ -n "${TGZ}" ]] && rm -f "${TGZ}"
done

# ------------------------------------------------------------
echo; echo "== P5 Submission (submit_ga.sh with simulated sbatch and squeue)"
# ------------------------------------------------------------
STUB="${OUT}/stub"; mkdir -p "${STUB}"
cat > "${STUB}/sbatch" << 'EOF'
#!/bin/bash
echo "$*" >> "${STUB_LOG}"
n=$(( $(cat "${STUB_COUNTER}") + 1 )); echo "${n}" > "${STUB_COUNTER}"; echo "${n}"
EOF
cat > "${STUB}/squeue" << 'EOF'
#!/bin/bash
cat "${STUB_QUEUE}" 2>/dev/null
EOF
chmod +x "${STUB}/sbatch" "${STUB}/squeue"
export STUB_LOG STUB_COUNTER STUB_QUEUE="${STUB}/queue.txt"
LOGS_EXISTED=0; [[ -d "${ROOT_DIR}/logs" ]] && LOGS_EXISTED=1

for e in "${EXPS[@]}"; do
  MF="${SCRIPTS_DIR}/hpc/ga/ga_manifest_${e}.csv"
  if [[ -d "${ROOT_DIR}/logs/ga/${e}" ]]; then echo "     ${e}: logs/ga/${e} already exists; P5 is skipped so as not to touch it"; continue; fi
  QUEUED_BASIN="$(tail -n +2 "${MF}" | cut -d, -f1 | grep -vx "${BASIN}" | head -1)"
  echo "GA_${e}_${QUEUED_BASIN}" > "${STUB_QUEUE}"
  STUB_LOG="${STUB}/sbatch_${e}.log"; STUB_COUNTER="${STUB}/counter"; echo 1000 > "${STUB_COUNTER}"; rm -f "${STUB_LOG}"
  PATH="${STUB}:${PATH}" EXPERIMENT="${e}" MANIFEST="${MF}" bash "${SCRIPTS_DIR}/hpc/ga/submit_ga.sh" > "${OUT}/logs/${e}_submit.log" 2>&1 \
    || fail "${e}: submit_ga.sh exited with an error (see ${OUT}/logs/${e}_submit.log)"
  grep -q "skipped ${BASIN}: GA already finished" "${OUT}/logs/${e}_submit.log" && grep -q "skipped ${QUEUED_BASIN}: it already has a job in the queue" "${OUT}/logs/${e}_submit.log" \
    && pass "${e}: skips ${BASIN} (finished) and ${QUEUED_BASIN} (in the queue)" || fail "${e}: skipped basins (see ${OUT}/logs/${e}_submit.log)"
  STUB_JID0=1000 Rscript "${TESTER}" submit "${STUB_LOG}" "${MF}" "${e}" "${BASIN},${QUEUED_BASIN}" || FAILED=$((FAILED + 1))
  rm -rf "${ROOT_DIR}/logs/ga/${e}"
done

# Limit of jobs in the queue (MaxSubmitPU of ARC): if the submission exceeds it, nothing is submitted
e="${EXPS[0]}"; STUB_LOG="${STUB}/sbatch_limit.log"; rm -f "${STUB_LOG}"; printf 'other_job\nother_job\n' > "${STUB_QUEUE}"
PATH="${STUB}:${PATH}" EXPERIMENT="${e}" MANIFEST="${SCRIPTS_DIR}/hpc/ga/ga_manifest_${e}.csv" MAX_SUBMIT=100 \
  bash "${SCRIPTS_DIR}/hpc/ga/submit_ga.sh" > "${OUT}/logs/${e}_submit_limit.log" 2>&1; st=$?
[[ ${st} -ne 0 && ! -s "${STUB_LOG}" ]] && grep -q "Jobs: 2 in the queue" "${OUT}/logs/${e}_submit_limit.log" \
  && grep -q "would exceed the limit" "${OUT}/logs/${e}_submit_limit.log" \
  && pass "submit_ga.sh: if it would exceed the limit of jobs in the queue (MAX_SUBMIT) it submits nothing" || fail "submit_ga.sh with MAX_SUBMIT (exit ${st})"
rm -rf "${ROOT_DIR}/logs/ga/${e}"

# Earlier calibration (without results/config.txt): submit_ga.sh submits nothing and run_ga_job.sh does not take it
e="${EXPS[0]}"; OLD_DIR="${GA_DIR}/${e}/0000000"
mkdir -p "${OLD_DIR}/results"; echo "old job" > "${OLD_DIR}/results/DONE"
STUB_LOG="${STUB}/sbatch_old.log"; rm -f "${STUB_LOG}"; : > "${STUB_QUEUE}"
PATH="${STUB}:${PATH}" EXPERIMENT="${e}" MANIFEST="${SCRIPTS_DIR}/hpc/ga/ga_manifest_${e}.csv" \
  bash "${SCRIPTS_DIR}/hpc/ga/submit_ga.sh" > "${OUT}/logs/${e}_submit_old.log" 2>&1; st=$?
[[ ${st} -ne 0 && ! -s "${STUB_LOG}" ]] && grep -q "0000000" "${OUT}/logs/${e}_submit_old.log" \
  && pass "submit_ga.sh: with an earlier calibration without config.txt it submits nothing" || fail "submit_ga.sh with an earlier calibration (exit ${st})"
BASIN=0000000 EXPERIMENT="${e}" bash "${SCRIPTS_DIR}/hpc/ga/run_ga_job.sh" > "${OUT}/logs/${e}_job_old.log" 2>&1; st=$?
[[ ${st} -ne 0 ]] && grep -q "DONE without results/config.txt" "${OUT}/logs/${e}_job_old.log" \
  && pass "run_ga_job.sh: a DONE without config.txt does not count as finished" || fail "run_ga_job.sh with an old DONE (exit ${st})"
rm -rf "${OLD_DIR}" "${ROOT_DIR}/logs/ga/${e}"
rmdir "${ROOT_DIR}/logs/ga" 2>/dev/null; [[ ${LOGS_EXISTED} == 0 ]] && rmdir "${ROOT_DIR}/logs" 2>/dev/null

# ------------------------------------------------------------
# The folders of the test leave those of the experiments
# ------------------------------------------------------------
for e in "${EXPS[@]}"; do
  if [[ -d "${GA_DIR}/${e}/${BASIN}" ]]; then mkdir -p "${OUT}/${e}"; mv "${GA_DIR}/${e}/${BASIN}" "${OUT}/${e}/"; fi
  rmdir "${GA_DIR}/${e}" 2>/dev/null
done
cp "${OUT}"/logs/*.log "${REPORT}/" 2>/dev/null; mkdir -p "${REPORT}/logs"; mv "${REPORT}"/*.log "${REPORT}/logs/" 2>/dev/null

echo; echo "== End in $(( (SECONDS - T_START) / 60 )) min. Failures: ${FAILED}. Folders of the test: ${OUT}. Report: ${REPORT}"
exit $(( FAILED > 0 ))
