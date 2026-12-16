#!/bin/bash
# ============================================================
# test_ga_resume.sh -- a GA calibration cut and resumed (RESUME=1,
# checkpoint per generation) must follow exactly the same trajectory as
# one without cuts (2026-10-27).
#
# Runs the real 06_run_optimization_pkg.R and compares each scenario with a
# reference run without cuts (test_ga_resume.R compare): summary per
# generation, individuals and fitness of each generation in the record,
# final checkpoint (population, fitness and RNG state) and best_params.csv.
# The cuts are a SIGTERM to the whole process group (master, workers and
# trials), like the SLURM TIMEOUT, and SIGKILL 1 s later.
#
#   MODE=sim  (default) simulated trial (see test_ga_resume.R), 30 generations
#             x 20 individuals, 4 workers. Every individual with the 3rd
#             normalized parameter > SIM_FAIL_U3 fails (default 0.85, ~15 % at random;
#             since 2026-12-05, to test the failures with the default selection
#             of the GA; Inf = as before). Scenarios (SCENARIOS):
#               nocut     another run without cuts (reproducibility)
#               boundary  clean cut after generation 5 (as T3)
#               kill1     cut in the middle of generation 5; resumes with a
#                         new scratch, like a new link on ARC
#               kill2     cuts in the middle of generations 3 and 8
#               cores     cut in the middle of the 6th with 4 workers; resumes with 2
#               scratch   cut in the middle of the 6th; resumes with the SAME scratch
#                         (as on the workstation)
#               random    cuts 2-6 s into each link until it finishes
#                         (tests every moment of the cycle, including the
#                         startup and the saving of the checkpoint)
#               deadline  clean stop (2026-12-06): each link with
#                         GA_DEADLINE at DEADLINE_S (8) s; the GA has to exit
#                         by itself with 99 when closing a generation, without the
#                         files of the best, and the last one has to finish
#   MODE=real real VIC and mizuRoute in 12930001 (5 HRUs), 6 generations x 10
#             individuals: reference and cut in the middle of generation 3.
#
# Usage (from the project root, with the machine.env of the machine):
#   bash Scripts/tests/test_ga_resume.sh 2>&1 | tee test_ga_resume.log
#   MODE=real bash Scripts/tests/test_ga_resume.sh 2>&1 | tee test_ga_resume_real.log
# Variables: N_GEN, N_POP, N_CORES, SCENARIOS, BASIN, OUT. Leaves everything in
# 08_Calibration/GA/TEST_resume_<MODE> (and, in MODE=real, the folders
# 08_Calibration/GA/TR_real_*); they can be deleted.
# ============================================================

set -uo pipefail
set -m   # each run in its own process group, to cut it whole

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${SCRIPTS_DIR}/config/machine.env"
source "${SCRIPTS_DIR}/experiments/E1_Q_dist.env"
export ROOT_DIR LC_ALL=C

MODE="${MODE:-sim}"
SEED="${SEED:-981983103}"
RANDOM=981983103   # "random" cuts: $RANDOM with the seed of the project
BASIN="${BASIN:-12930001}"
OUT="${OUT:-${ROOT_DIR}/08_Calibration/GA/TEST_resume_${MODE}}"
TESTER="${SCRIPTS_DIR}/tests/test_ga_resume.R"
GA_SCRIPT="${GA_SCRIPT:-${SCRIPTS_DIR}/06_run_optimization_pkg.R}"   # another one, to test a change

if [[ "${MODE}" == "sim" ]]; then
  # 30 generations: the population converges and almost identical individuals
  # appear (with the 12-digit cache key, from ~22 on the runs
  # diverged, see 06_run_optimization_pkg.R)
  N_GEN="${N_GEN:-30}"; N_POP="${N_POP:-20}"; N_CORES="${N_CORES:-4}"
  export SIM_FAIL_U3="${SIM_FAIL_U3:-0.85}"
  SCENARIOS="${SCENARIOS:-nocut boundary kill1 kill2 cores scratch random deadline}"
  DEADLINE_S="${DEADLINE_S:-8}"
  LINK_TIMEOUT="${LINK_TIMEOUT:-600}"
  # random: each link is cut at RANDOM_MIN..RANDOM_MIN+RANDOM_RANGE-1 s (the
  # startup takes ~2 s and a generation ~2-3 s), up to RANDOM_MAX links
  RANDOM_MIN="${RANDOM_MIN:-2}"; RANDOM_RANGE="${RANDOM_RANGE:-5}"; RANDOM_MAX="${RANDOM_MAX:-60}"
  RUN_ROOT="${OUT}/root"   # ROOT_DIR of the GA: same scripts, simulated run_one_trial.sh
  rm -rf "${OUT}"
  mkdir -p "${RUN_ROOT}/Scripts" "${OUT}/globals" "${OUT}/logs"
  ln -s "${SCRIPTS_DIR}"/*.R "${RUN_ROOT}/Scripts/"
  cat > "${RUN_ROOT}/Scripts/run_one_trial.sh" <<EOF
#!/bin/bash
# Simulated trial of test_ga_resume.sh (same arguments as run_one_trial.sh).
run_dir="\${SCRATCH_ROOT}/Tesis/08_Calibration/\$1/\$2/\$4/work/gen_0000/\$(printf 'ind_%04d' "\$6")"
mkdir -p "\${run_dir}/metrics"
exec Rscript "${TESTER}" trial "\$7" "\${run_dir}"
EOF
  export GLOBALS_DIR="${OUT}/globals"   # not used; keeps the GA from generating Globals
elif [[ "${MODE}" == "real" ]]; then
  N_GEN="${N_GEN:-6}"; N_POP="${N_POP:-10}"; N_CORES="${N_CORES:-4}"
  SCENARIOS="${SCENARIOS:-kill1}"
  LINK_TIMEOUT="${LINK_TIMEOUT:-7200}"
  RUN_ROOT="${ROOT_DIR}"
  rm -rf "${OUT}"
  for s in ref ${SCENARIOS}; do rm -rf "${ROOT_DIR}/08_Calibration/GA/TR_real_${s}"; done
  mkdir -p "${OUT}/logs"
  export GLOBALS_DIR="${OUT}/globals" VIC_HRU_PARALLEL_JOBS=1
  Rscript "${SCRIPTS_DIR}/make_vic_globals.R" "${BASIN}" "${GLOBALS_DIR}" > /dev/null || { echo "make_vic_globals.R failed"; exit 1; }
else
  echo "MODE must be sim or real"; exit 1
fi
GA_DIR="${RUN_ROOT}/08_Calibration/GA"

echo "== test_ga_resume (${MODE}): ${N_GEN} generations x ${N_POP} individuals, ${N_CORES} workers, seed ${SEED}${SIM_FAIL_U3:+, SIM_FAIL_U3 ${SIM_FAIL_U3}} | $(hostname -s) $(date '+%F %T')"
Rscript -e 'cat(R.version.string, "| GA", format(packageVersion("GA")), "| foreach", format(packageVersion("foreach")),
                "| doParallel", format(packageVersion("doParallel")), "| doRNG:", requireNamespace("doRNG", quietly = TRUE), "\n")'

n_gens() { [[ -f "$1/results/generations.csv" ]] && echo $(( $(wc -l < "$1/results/generations.csv") - 1 )) || echo 0; }
n_evals() { awk -F, -v g="$2" 'NR > 1 && $2 == g' "$1" 2> /dev/null | wc -l; }
kill_group() { kill -TERM -- "-$1" 2> /dev/null; sleep 1; kill -KILL -- "-$1" 2> /dev/null; wait "$1" 2> /dev/null; }

# run_link <exp> <workers> <scratch> [cut] [n_gen]
#   cut gen:G:M       SIGTERM when there are G closed generations and M evaluations
#                     of G+1 in the record of the scratch (in the middle of G+1)
#   cut sec:S         SIGTERM after S seconds
#   cut deadline:S    no SIGTERM: GA_DEADLINE at S seconds (clean stop of the GA)
# Returns 0 if the GA finished, 1 if it was cut, 2 if it failed or hung and 3 if
# the GA exited paused (code 99).
run_link() {
  local exp="$1" cores="$2" scratch="$3" cut_spec="${4:-}" ngen="${5:-${N_GEN}}"
  local bd="${GA_DIR}/${exp}/${BASIN}" t0=${SECONDS} G M deadline=""
  local hist="${scratch}/evals/GA/${exp}/${BASIN}/registry/eval_history.csv"
  [[ "${cut_spec}" == deadline:* ]] && deadline=$(( $(date +%s) + ${cut_spec#deadline:} ))
  ( export SCRATCH_ROOT="${scratch}" RESUME=1 ROOT_DIR="${RUN_ROOT}" GA_DEADLINE="${deadline}" GA_STOP_MARGIN_S=0
    exec Rscript "${GA_SCRIPT}" GA "${exp}" VIC "${BASIN}" "${ngen}" "${cores}" "${N_POP}" "${SEED}" ) >> "${OUT}/logs/${exp}.log" 2>&1 &
  local pid=$!
  while kill -0 "${pid}" 2> /dev/null; do
    if (( SECONDS - t0 > LINK_TIMEOUT )); then
      kill_group "${pid}"; echo "  ${exp}: HUNG (more than ${LINK_TIMEOUT} s); see ${OUT}/logs/${exp}.log"; return 2
    fi
    local cut=0
    case "${cut_spec}" in
      gen:*) IFS=: read -r _ G M <<< "${cut_spec}"
             (( $(n_gens "${bd}") >= G && $(n_evals "${hist}" $((G + 1))) >= M )) && cut=1 ;;
      sec:*) (( SECONDS - t0 >= ${cut_spec#sec:} )) && cut=1 ;;
    esac
    if (( cut )); then
      kill_group "${pid}"
      echo "  ${exp}: cut with $(n_gens "${bd}") closed generations"
      return 1
    fi
    sleep 0.2
  done
  wait "${pid}"; local st=$?
  if (( st == 99 )); then echo "  ${exp}: pause with $(n_gens "${bd}") closed generations ($(( SECONDS - t0 )) s)"; return 3; fi
  if (( st != 0 )); then echo "  ${exp}: the GA exited with code ${st}; see ${OUT}/logs/${exp}.log"; return 2; fi
  return 0
}

FAILED=0
compare() {
  Rscript "${TESTER}" compare "${GA_DIR}/${EXP_PREFIX}ref/${BASIN}" "${GA_DIR}/${EXP_PREFIX}$1/${BASIN}" "$1" || FAILED=$((FAILED + 1))
}
EXP_PREFIX="TR_${MODE}_"

echo "-- reference (no cuts)"
run_link "${EXP_PREFIX}ref" "${N_CORES}" "${OUT}/scratch/ref" || { echo "The reference did not finish: nothing to compare with."; exit 1; }

for s in ${SCENARIOS}; do
  e="${EXP_PREFIX}${s}"; sc="${OUT}/scratch/${s}"
  echo "-- ${s}"
  case "${s}" in
    nocut*)   # another run without cuts: the trajectory must be reproducible
      run_link "${e}" "${N_CORES}" "${sc}" ;;
    boundary)
      run_link "${e}" "${N_CORES}" "${sc}_1" "" 5 && run_link "${e}" "${N_CORES}" "${sc}_2" ;;
    kill1)
      if [[ "${MODE}" == "real" ]]; then c="gen:2:2"; else c="gen:4:5"; fi
      run_link "${e}" "${N_CORES}" "${sc}_1" "${c}"; run_link "${e}" "${N_CORES}" "${sc}_2" ;;
    kill2)
      run_link "${e}" "${N_CORES}" "${sc}_1" "gen:2:3"; run_link "${e}" "${N_CORES}" "${sc}_2" "gen:7:5"
      run_link "${e}" "${N_CORES}" "${sc}_3" ;;
    cores)
      run_link "${e}" "${N_CORES}" "${sc}_1" "gen:5:5"; run_link "${e}" 2 "${sc}_2" ;;
    scratch)
      run_link "${e}" "${N_CORES}" "${sc}" "gen:5:5"; run_link "${e}" "${N_CORES}" "${sc}" ;;
    random*)   # random, random2, random3...: independent repetitions
      i=0; st=1
      while (( st == 1 && i < RANDOM_MAX )); do
        i=$((i + 1)); run_link "${e}" "${N_CORES}" "${sc}_${i}" "sec:$(( RANDOM_MIN + RANDOM % RANDOM_RANGE ))"; st=$?
      done
      (( st == 1 )) && { run_link "${e}" "${N_CORES}" "${sc}_end"; st=$?; }
      echo "  ${s}: ${i} links" ;;
    deadline)
      # Each pause has to come after closing a generation (one more than
      # before), without TIMEOUT and without best_params.csv; the last link finishes.
      i=0; st=3; prev=0; bad=0
      while (( st == 3 && i < RANDOM_MAX )); do
        i=$((i + 1)); run_link "${e}" "${N_CORES}" "${sc}_${i}" "deadline:${DEADLINE_S}"; st=$?
        ng=$(n_gens "${GA_DIR}/${e}/${BASIN}")
        if (( st == 3 )); then
          (( ng > prev )) || { echo "  deadline: the pause of link ${i} closed no generation"; bad=1; }
          [[ -f "${GA_DIR}/${e}/${BASIN}/results/best_params.csv" ]] && { echo "  deadline: best_params.csv written in a pause"; bad=1; }
        fi
        prev=${ng}
      done
      pauses=$(grep -c "GA paused after generation" "${OUT}/logs/${e}.log")
      echo "  ${s}: ${i} links, ${pauses} pauses"
      (( st == 0 && pauses >= 2 && pauses == i - 1 && bad == 0 )) || { echo "  deadline: FAIL (status ${st}, ${pauses} pauses, ${i} links)"; FAILED=$((FAILED + 1)); } ;;
    *) echo "  unknown scenario: ${s}"; FAILED=$((FAILED + 1)); continue ;;
  esac
  if [[ -f "${GA_DIR}/${e}/${BASIN}/results/best_params.csv" && $(n_gens "${GA_DIR}/${e}/${BASIN}") -ge 1 ]]; then
    compare "${s}"
  else
    echo "  ${s}: FAIL (did not finish)"; FAILED=$((FAILED + 1))
  fi
done

echo "== End: ${FAILED} scenario(s) with FAIL. Folder: ${OUT}"
exit $(( FAILED > 0 ))
