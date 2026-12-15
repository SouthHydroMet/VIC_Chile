#!/usr/bin/env bash
# ============================================================
# test_submit_ga.sh -- test of submit_ga.sh with simulated sbatch and squeue: it skips the basins with jobs in the
# queue and, with AFTER_RUNNING=1 (2026-12-14), chains the new chain behind the only RUNNING job of a basin.
#
# Why: AFTER_RUNNING=1 lets a running chain be resubmitted with other cores or links without cancelling it
# (cancelling loses the generation in progress) or waiting for it to end. It must never leave two GAs of a basin at once.
#
# Cases (fictitious basins, without a folder in 08_Calibration/GA; EXPERIMENT=E1_Q_dist, manifest of 2 links):
#   1111111 no jobs in the queue          -> submitted, first link without dependency
#   2222222 one RUNNING job (777)         -> skipped without AFTER_RUNNING; with AFTER_RUNNING=1 chained (afterany:777)
#   3333333 one RUNNING and one PENDING   -> always skipped
#   4444444 one PENDING job               -> always skipped
# Nothing reaches SLURM: sbatch and squeue are scripts in a temporary folder ahead in the PATH. It writes to
# logs/ga/E1_Q_dist (submitted_jobs.csv), like P5 of test_experiments_phase2.sh: if that folder already exists (a
# machine with real submissions), it does not run, so as not to touch that record.
#
# Usage: bash Scripts/tests/test_submit_ga.sh   (with the machine's machine.env; seconds)
# Result: "RESULT: PASS" or the list of failures.
# ============================================================
set -euo pipefail
SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
set +u; source "${SCRIPTS_DIR}/config/machine.env"; set -u
E="E1_Q_dist"
LOGS="${ROOT_DIR}/logs/ga/${E}"
if [[ -d "${LOGS}" ]]; then echo "SKIPPED: ${LOGS} already exists (real submissions on this machine); run the test on another one"; exit 0; fi
LOGS_EXISTED=0; [[ -d "${ROOT_DIR}/logs" ]] && LOGS_EXISTED=1

T="$(mktemp -d "${TMPDIR:-/tmp}/test_submit_ga.XXXXXX")"
cleanup() {
  rm -rf "${T}" "${LOGS}"
  rmdir "${ROOT_DIR}/logs/ga" 2> /dev/null || true
  [[ ${LOGS_EXISTED} == 0 ]] && rmdir "${ROOT_DIR}/logs" 2> /dev/null || true
}
trap cleanup EXIT

cat > "${T}/sbatch" << 'EOF'
#!/bin/bash
echo "$*" >> "${STUB_LOG}"
n=$(( $(cat "${STUB_COUNTER}") + 1 )); echo "${n}" > "${STUB_COUNTER}"; echo "${n}"
EOF
# Simulated queue: lines "<id> <name> <state>"; with -o '%j' only the names
cat > "${T}/squeue" << 'EOF'
#!/bin/bash
if [[ "$*" == *"%i %j %T"* ]]; then cat "${STUB_QUEUE}"; else awk '{print $2}' "${STUB_QUEUE}"; fi
EOF
chmod +x "${T}/sbatch" "${T}/squeue"
cat > "${T}/queue.txt" << EOF
777 GA_${E}_2222222 RUNNING
778 GA_${E}_3333333 RUNNING
779 GA_${E}_3333333 PENDING
780 GA_${E}_4444444 PENDING
EOF
{ echo "basin,partition,time,n_chain,cpus"
  for b in 1111111 2222222 3333333 4444444; do echo "${b},cpu2019,05:00:00,2,30"; done; } > "${T}/manifest.csv"
export STUB_QUEUE="${T}/queue.txt" STUB_COUNTER="${T}/counter"

FAILED=0
pass() { echo "PASS  $*"; }
fail() { echo "FAIL  $*"; FAILED=$((FAILED + 1)); }

run_submit() {   # $1 = case name; the rest, extra environment variables
  local name="$1"; shift
  export STUB_LOG="${T}/sbatch_${name}.log"; : > "${STUB_LOG}"; echo 1000 > "${STUB_COUNTER}"
  env PATH="${T}:${PATH}" EXPERIMENT="${E}" MANIFEST="${T}/manifest.csv" "$@" \
    bash "${SCRIPTS_DIR}/hpc/ga/submit_ga.sh" > "${T}/out_${name}.txt" 2>&1 || fail "${name}: submit_ga.sh exited with an error"
}
calls() { grep -c -- "--job-name=GA_${E}_$2 " "${T}/sbatch_$1.log" || true; }
first_call() { grep -- "--job-name=GA_${E}_$2 " "${T}/sbatch_$1.log" | head -1 || true; }

# --- 1. Without AFTER_RUNNING: only the basin without jobs in the queue is submitted
run_submit normal
O="${T}/out_normal.txt"
[[ "$(calls normal 1111111)" == 2 ]] && [[ "$(first_call normal 1111111)" != *--dependency* ]] \
  && pass "without AFTER_RUNNING: 1111111 (no jobs) is submitted with 2 links, the first without dependency" \
  || fail "without AFTER_RUNNING: submission of 1111111"
for b in 2222222 3333333 4444444; do
  [[ "$(calls normal ${b})" == 0 ]] && grep -q "skipped ${b}: it already has a job in the queue" "${O}" \
    && pass "without AFTER_RUNNING: ${b} is skipped" || fail "without AFTER_RUNNING: ${b} was not skipped"
done
grep -q "Jobs: 4 in the queue + 2 in this submission" "${O}" && pass "without AFTER_RUNNING: counts 4 + 2 jobs" || fail "without AFTER_RUNNING: job count"

# --- 2. With AFTER_RUNNING=1: 2222222 is chained behind 777; 3333333 and 4444444 are skipped as before
run_submit after AFTER_RUNNING=1
O="${T}/out_after.txt"
[[ "$(calls after 1111111)" == 2 ]] && [[ "$(first_call after 1111111)" != *--dependency* ]] \
  && pass "AFTER_RUNNING=1: 1111111 is submitted as before" || fail "AFTER_RUNNING=1: submission of 1111111"
J1="$(grep -n -- "--job-name=GA_${E}_2222222 " "${T}/sbatch_after.log" | head -1 | cut -d: -f1 || true)"
[[ "$(calls after 2222222)" == 2 ]] && [[ "$(first_call after 2222222)" == *"--dependency=afterany:777 "* ]] \
  && grep -q "chained 2222222: behind job 777 (RUNNING)" "${O}" \
  && pass "AFTER_RUNNING=1: 2222222 is chained behind the RUNNING job 777" || fail "AFTER_RUNNING=1: chaining of 2222222"
SECOND="$(grep -- "--job-name=GA_${E}_2222222 " "${T}/sbatch_after.log" | sed -n 2p || true)"
[[ -n "${J1}" && "${SECOND}" == *"--dependency=afterany:$((1000 + J1)) "* ]] \
  && pass "AFTER_RUNNING=1: the second link of 2222222 depends on the first" || fail "AFTER_RUNNING=1: second link of 2222222 (${SECOND})"
for b in 3333333 4444444; do
  [[ "$(calls after ${b})" == 0 ]] && grep -q "skipped ${b}: it already has a job in the queue" "${O}" \
    && pass "AFTER_RUNNING=1: ${b} (with a PENDING) is skipped" || fail "AFTER_RUNNING=1: ${b} was not skipped"
done
grep -q "Jobs: 4 in the queue + 4 in this submission" "${O}" && pass "AFTER_RUNNING=1: counts 4 + 4 jobs" || fail "AFTER_RUNNING=1: job count"

echo
if [[ ${FAILED} == 0 ]]; then echo "RESULT: PASS"; else echo "RESULT: FAIL (${FAILED})"; exit 1; fi
