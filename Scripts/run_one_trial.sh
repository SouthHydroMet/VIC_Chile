#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# run_one_trial.sh
#
# Runs one calibration trial: VIC inputs -> parameters -> VIC per HRU ->
# runoff netCDF -> mizuRoute -> outlet streamflow -> metrics and objective.
#
# Usage:
#   bash Scripts/run_one_trial.sh \
#     <opt_algorithm> <exp_folder> <hydro_model> \
#     <basin_id> <generation> <individual> <params_file>
#
# Example:
#   bash Scripts/run_one_trial.sh \
#     DE 01_Q VIC 4703002 0 1 params.csv
#
# Legacy usage (OPT_ALGORITHM, EXP_FOLDER and HYDRO_MODEL from the
# environment, default DE, 01_Q and VIC):
#   bash Scripts/run_one_trial.sh \
#     <basin_id> <generation> <individual> <params_file>
#
# The optional STAGE_INPUTS_ROOT step of the original pipeline (a phase-1
# measurement experiment that copied the static inputs to scratch, never set
# in production) is not part of this version.
# ============================================================

# ------------------------------------------------------------
# 0. Arguments
# ------------------------------------------------------------

if [[ "$#" -eq 7 ]]; then

  OPT_ALGORITHM="$1"
  EXP_FOLDER="$2"
  HYDRO_MODEL="$3"
  BASIN_ID="$4"
  GEN_ID="$5"
  IND_ID="$6"
  PARAMS_FILE="$7"

elif [[ "$#" -eq 4 ]]; then

  OPT_ALGORITHM="${OPT_ALGORITHM:-DE}"
  EXP_FOLDER="${EXP_FOLDER:-01_Q}"
  HYDRO_MODEL="${HYDRO_MODEL:-VIC}"
  BASIN_ID="$1"
  GEN_ID="$2"
  IND_ID="$3"
  PARAMS_FILE="$4"

else

  echo "Usage:"
  echo "  bash Scripts/run_one_trial.sh <opt_algorithm> <exp_folder> <hydro_model> <basin_id> <generation> <individual> <params_file>"
  echo ""
  echo "Legacy usage:"
  echo "  bash Scripts/run_one_trial.sh <basin_id> <generation> <individual> <params_file>"
  exit 1

fi

OPT_ALGORITHM=$(echo "${OPT_ALGORITHM}" | tr '[:lower:]' '[:upper:]')
HYDRO_MODEL=$(echo "${HYDRO_MODEL}" | tr '[:lower:]' '[:upper:]')

# ROOT_DIR: inherited from the job (which loads Scripts/config/machine.env).
# If this script runs on its own, it loads machine.env from its own folder,
# and if that does not exist either, it uses the parent folder of Scripts --
# never a fixed default such as ~/Tesis, which does not apply on every machine.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ -z "${ROOT_DIR:-}" && -f "${SCRIPT_DIR}/config/machine.env" ]]; then
  source "${SCRIPT_DIR}/config/machine.env"
fi

ROOT_DIR="${ROOT_DIR:-$(dirname "${SCRIPT_DIR}")}"
INPUT_ROOT="${INPUT_ROOT:-${ROOT_DIR}}"
export INPUT_ROOT

# readr/vroom use one thread per core of the machine by default; in a GA job
# 30 trials run at once, one per core (2026-10-14).
export VROOM_THREADS="${VROOM_THREADS:-1}"

# ------------------------------------------------------------
# 1. Calibration folder layout
# ------------------------------------------------------------

BASIN_DIR="${ROOT_DIR}/08_Calibration/${OPT_ALGORITHM}/${EXP_FOLDER}/${BASIN_ID}"

FINAL_BASIN_DIR="${BASIN_DIR}"

SCRATCH_ROOT="${SCRATCH_ROOT:-}"

if [[ -n "${SCRATCH_ROOT}" ]]; then
  RUN_BASIN_DIR="${SCRATCH_ROOT}/Tesis/08_Calibration/${OPT_ALGORITHM}/${EXP_FOLDER}/${BASIN_ID}"
else
  RUN_BASIN_DIR="${FINAL_BASIN_DIR}"
fi

COMMON_BASIN_DIR="${COMMON_BASIN_DIR:-${ROOT_DIR}/08_Calibration/common/${BASIN_ID}}"

# Old path, kept for files that are still in:
# 08_Calibration/DE/01_Q/<basin_id>
LEGACY_BASIN_DIR="${LEGACY_BASIN_DIR:-${ROOT_DIR}/08_Calibration/DE/01_Q/${BASIN_ID}}"

mkdir -p "${FINAL_BASIN_DIR}/work"

# DDS always reuses work/gen_0001/ind_0001 and keeps all its own files
# (Ost*.txt, best/, iteration_log.csv) at the root of the basin folder -- it
# never writes to results/log/tmp at basin level (unlike DE/GA, which do use
# them). We avoid creating them empty just for DDS.
if [[ "${OPT_ALGORITHM}" != "DDS" ]]; then
  mkdir -p "${FINAL_BASIN_DIR}/results"
  mkdir -p "${FINAL_BASIN_DIR}/log"
  mkdir -p "${FINAL_BASIN_DIR}/tmp"
fi

GEN_PAD=$(printf "%04d" "${GEN_ID}")
IND_PAD=$(printf "%04d" "${IND_ID}")

GEN_LABEL="gen_${GEN_PAD}"
IND_LABEL="ind_${IND_PAD}"

FINAL_RUN_DIR="${FINAL_BASIN_DIR}/work/${GEN_LABEL}/${IND_LABEL}"
RUN_DIR="${RUN_BASIN_DIR}/work/${GEN_LABEL}/${IND_LABEL}"

# ------------------------------------------------------------
# 2. Initial checks
# ------------------------------------------------------------

if [[ ! -f "${PARAMS_FILE}" ]]; then
  echo "ERROR: PARAMS_FILE does not exist: ${PARAMS_FILE}"
  exit 11
fi

PARAMS_FILE=$(readlink -f "${PARAMS_FILE}")

# ------------------------------------------------------------
# 3. Executable of the hydrological model
# ------------------------------------------------------------

case "${HYDRO_MODEL}" in

  VIC)
    MODEL_EXE="${VIC_EXE:-${MODEL_EXE:-${ROOT_DIR}/vicNl}}"
    MODEL_INPUT_DIR="${RUN_DIR}/vic_inputs"
    MODEL_OUTPUT_DIR="${RUN_DIR}/vic_outputs"
    ;;

  *)
    echo "ERROR: unknown HYDRO_MODEL: ${HYDRO_MODEL}"
    echo "Models allowed for now: VIC"
    exit 92
    ;;

esac

if [[ ! -f "${MODEL_EXE}" ]]; then
  echo "ERROR: no executable for HYDRO_MODEL=${HYDRO_MODEL}: ${MODEL_EXE}"
  exit 93
fi

MODEL_EXE=$(readlink -f "${MODEL_EXE}")

export BASIN_DIR="${FINAL_BASIN_DIR}"
export FINAL_BASIN_DIR
export RUN_BASIN_DIR
export RUN_DIR
export FINAL_RUN_DIR
export ROOT_DIR
export OPT_ALGORITHM
export EXP_FOLDER
export HYDRO_MODEL
export MODEL_EXE
export COMMON_BASIN_DIR

if [[ "${HYDRO_MODEL}" == "VIC" ]]; then
  export VIC_EXE="${MODEL_EXE}"
fi

# ------------------------------------------------------------
# 4. Folders of the individual
# ------------------------------------------------------------

mkdir -p "${RUN_BASIN_DIR}/work"

if [[ "${OPT_ALGORITHM}" != "DDS" ]]; then
  mkdir -p "${RUN_BASIN_DIR}/results"
  mkdir -p "${RUN_BASIN_DIR}/log"
  mkdir -p "${RUN_BASIN_DIR}/tmp"
fi

mkdir -p "${RUN_DIR}"
mkdir -p "${RUN_DIR}/params"
mkdir -p "${RUN_DIR}/metrics"
mkdir -p "${RUN_DIR}/log"
mkdir -p "${RUN_DIR}/tmp"

mkdir -p "${RUN_DIR}/mizuroute_inputs"
mkdir -p "${RUN_DIR}/mizuroute_outputs"

mkdir -p "${MODEL_INPUT_DIR}"
mkdir -p "${MODEL_OUTPUT_DIR}"

if [[ "${HYDRO_MODEL}" == "VIC" ]]; then
  mkdir -p "${RUN_DIR}/vic_inputs/soil"
  mkdir -p "${RUN_DIR}/vic_inputs/globals"
  mkdir -p "${RUN_DIR}/vic_inputs/executable"
  mkdir -p "${RUN_DIR}/vic_outputs"
fi

# Time per stage (2026-10-13): stage() writes the state of the trial and
# records the time; on exit (success or error) log/timing.csv is written with
# the seconds of each stage (t_<state>) and the total. The record of
# evaluations reads it (TIMING_COLS in calibration_common.R), to estimate
# walltimes from real VIC, mizuRoute and R times per basin.
now_s() {   # seconds with decimals (bash >= 5: EPOCHREALTIME; otherwise perl)
  if [[ -n "${EPOCHREALTIME:-}" ]]; then echo "${EPOCHREALTIME/,/.}"
  else perl -MTime::HiRes=time -e 'printf "%.3f\n", time' 2>/dev/null || date +%s; fi
}

STAGE_NAMES=()
STAGE_TIMES=()

stage() {
  echo "$1" > "${RUN_DIR}/status.txt"
  STAGE_NAMES+=("$1")
  STAGE_TIMES+=("$(now_s)")
}

write_timing() {
  local t_end header="" values="" i n
  t_end="$(now_s)"
  n=${#STAGE_NAMES[@]}
  (( n == 0 )) && return 0
  for (( i = 0; i < n; i++ )); do
    local t_next="${t_end}"
    (( i + 1 < n )) && t_next="${STAGE_TIMES[$((i + 1))]}"
    header+="t_${STAGE_NAMES[$i]},"
    values+="$(awk -v a="${STAGE_TIMES[$i]}" -v b="${t_next}" 'BEGIN{printf "%.2f", b - a}'),"
  done
  header+="t_total"
  values+="$(awk -v a="${STAGE_TIMES[0]}" -v b="${t_end}" 'BEGIN{printf "%.2f", b - a}')"
  printf '%s\n%s\n' "${header}" "${values}" > "${RUN_DIR}/log/timing.csv" 2>/dev/null || true
}

trap write_timing EXIT

stage started
date "+%Y-%m-%d %H:%M:%S" > "${RUN_DIR}/log/start_time.txt"
hostname > "${RUN_DIR}/log/hostname.txt"
pwd > "${RUN_DIR}/log/launch_directory.txt"

# ------------------------------------------------------------
# 5. Common files of the basin
# ------------------------------------------------------------

resolve_basin_file() {

  local file_name="$1"
  local explicit_file="${2:-}"
  local f

  if [[ -n "${explicit_file}" && -f "${explicit_file}" ]]; then
    readlink -f "${explicit_file}"
    return 0
  fi

  for f in \
    "${BASIN_DIR}/${file_name}" \
    "${COMMON_BASIN_DIR}/${file_name}" \
    "${LEGACY_BASIN_DIR}/${file_name}"
  do
    if [[ -f "${f}" ]]; then
      readlink -f "${f}"
      return 0
    fi
  done

  return 1
}

safe_link_once() {

  local src="$1"
  local dst="$2"

  if [[ ! -e "${dst}" && ! -L "${dst}" ]]; then
    ln -s "${src}" "${dst}" 2>/dev/null || true
  fi
}

cp "${PARAMS_FILE}" "${RUN_DIR}/params/params.csv"

if ! PC1_COMMON_FILE=$(resolve_basin_file "PC1.csv" "${PC1_FILE:-}"); then
  echo "ERROR: PC1.csv not found for BASIN_ID=${BASIN_ID}" \
    >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "Searched in:" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${BASIN_DIR}/PC1.csv" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${COMMON_BASIN_DIR}/PC1.csv" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${LEGACY_BASIN_DIR}/PC1.csv" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "failed_no_pc1" > "${RUN_DIR}/status.txt"
  exit 12
fi

ln -sfn "${PC1_COMMON_FILE}" "${RUN_DIR}/params/PC1.csv"

safe_link_once "${PC1_COMMON_FILE}" "${BASIN_DIR}/PC1.csv"

BEDROCK_NAME="bedrock_${BASIN_ID}.csv"

if ! BEDROCK_COMMON_FILE=$(resolve_basin_file "${BEDROCK_NAME}" "${BEDROCK_FILE:-}"); then
  echo "ERROR: ${BEDROCK_NAME} not found for BASIN_ID=${BASIN_ID}" \
    >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "Searched in:" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${BASIN_DIR}/${BEDROCK_NAME}" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${COMMON_BASIN_DIR}/${BEDROCK_NAME}" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${LEGACY_BASIN_DIR}/${BEDROCK_NAME}" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "failed_no_bedrock" > "${RUN_DIR}/status.txt"
  exit 13
fi

ln -sfn "${BEDROCK_COMMON_FILE}" "${RUN_DIR}/params/${BEDROCK_NAME}"

safe_link_once "${BEDROCK_COMMON_FILE}" "${BASIN_DIR}/${BEDROCK_NAME}"

OBS_NAME="obs_basin_daily_${BASIN_ID}.csv"

if ! OBS_COMMON_FILE=$(resolve_basin_file "${OBS_NAME}" "${OBS_FILE:-}"); then
  echo "ERROR: ${OBS_NAME} not found for BASIN_ID=${BASIN_ID}" \
    >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "Searched in:" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${BASIN_DIR}/${OBS_NAME}" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${COMMON_BASIN_DIR}/${OBS_NAME}" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "  ${LEGACY_BASIN_DIR}/${OBS_NAME}" >> "${RUN_DIR}/log/prepare_inputs.stderr"
  echo "failed_no_obs" > "${RUN_DIR}/status.txt"
  exit 14
fi

safe_link_once "${OBS_COMMON_FILE}" "${BASIN_DIR}/${OBS_NAME}"
safe_link_once "${OBS_COMMON_FILE}" "${RUN_BASIN_DIR}/${OBS_NAME}"

# ------------------------------------------------------------
# 6. Metadata
# ------------------------------------------------------------

cat > "${RUN_DIR}/metadata.txt" <<META
final_basin_dir=${FINAL_BASIN_DIR}
run_basin_dir=${RUN_BASIN_DIR}
final_run_dir=${FINAL_RUN_DIR}
scratch_root=${SCRATCH_ROOT}
opt_algorithm=${OPT_ALGORITHM}
exp_folder=${EXP_FOLDER}
hydro_model=${HYDRO_MODEL}
model_exe=${MODEL_EXE}
basin_id=${BASIN_ID}
generation=${GEN_ID}
individual=${IND_ID}
generation_padded=${GEN_LABEL}
individual_padded=${IND_LABEL}
root_dir=${ROOT_DIR}
basin_dir=${BASIN_DIR}
common_basin_dir=${COMMON_BASIN_DIR}
legacy_basin_dir=${LEGACY_BASIN_DIR}
run_dir=${RUN_DIR}
params_file_original=${PARAMS_FILE}
pc1_file=${PC1_COMMON_FILE}
bedrock_file=${BEDROCK_COMMON_FILE}
META

# ------------------------------------------------------------
# 7. Runtime configuration of the basin and mizuRoute
# ------------------------------------------------------------

stage loading_runtime_config

PERIODS_FILE="${PERIODS_FILE:-${ROOT_DIR}/Basin_dates_to_run_v1.xlsx}"

# Phase 2: the job computes MR_SEG_ID/STAT_START_DATE/STAT_END_DATE once
# (they are fixed per basin) and exports them, so each trial saves one call
# to R. If they are not defined, they are computed here as before.
if [[ -n "${MR_SEG_ID:-}" && -n "${STAT_START_DATE:-}" && -n "${STAT_END_DATE:-}" ]]; then

  printf 'MR_SEG_ID=%s\nSTAT_START_DATE=%s\nSTAT_END_DATE=%s\n' \
    "${MR_SEG_ID}" "${STAT_START_DATE}" "${STAT_END_DATE}" > "${RUN_DIR}/log/runtime_config.env"

else

set +e

Rscript "${ROOT_DIR}/Scripts/get_runtime_mR_config.R" \
  "${BASIN_ID}" \
  "${RUN_DIR}" \
  "${PERIODS_FILE}" \
  > "${RUN_DIR}/log/get_runtime_mR_config.stdout" \
  2> "${RUN_DIR}/log/get_runtime_mR_config.stderr"

RUNTIME_CONFIG_EXIT_CODE=$?

set -e

if [[ "${RUNTIME_CONFIG_EXIT_CODE}" -ne 0 ]]; then
  echo "ERROR: get_runtime_mR_config.R failed. Exit code: ${RUNTIME_CONFIG_EXIT_CODE}" \
    >> "${RUN_DIR}/log/get_runtime_mR_config.stderr"
  echo "failed_runtime_config" > "${RUN_DIR}/status.txt"
  exit 9
fi

fi

RUNTIME_CONFIG_ENV="${RUN_DIR}/log/get_runtime_mR_config.env"

if [[ ! -f "${RUNTIME_CONFIG_ENV}" ]]; then
  ALT_RUNTIME_CONFIG_ENV="${RUN_DIR}/log/runtime_config.env"

  if [[ -f "${ALT_RUNTIME_CONFIG_ENV}" ]]; then
    RUNTIME_CONFIG_ENV="${ALT_RUNTIME_CONFIG_ENV}"
  else
    echo "ERROR: the runtime config env was not created" \
      >> "${RUN_DIR}/log/get_runtime_mR_config.stderr"
    echo "failed_runtime_config" > "${RUN_DIR}/status.txt"
    exit 10
  fi
fi

source "${RUNTIME_CONFIG_ENV}"

if [[ -z "${MR_SEG_ID:-}" || -z "${STAT_START_DATE:-}" || -z "${STAT_END_DATE:-}" ]]; then
  echo "ERROR: the runtime config does not define MR_SEG_ID, STAT_START_DATE or STAT_END_DATE" \
    >> "${RUN_DIR}/log/get_runtime_mR_config.stderr"
  echo "failed_runtime_config" > "${RUN_DIR}/status.txt"
  exit 11
fi

# ------------------------------------------------------------
# 8. Prepare, parameterize and run the hydrological model
# ------------------------------------------------------------

case "${HYDRO_MODEL}" in

  VIC)

    stage preparing_vic_inputs

    set +e

    Rscript "${ROOT_DIR}/Scripts/00_prepare_vic_inputs.R" \
      "${BASIN_ID}" \
      "${RUN_DIR}" \
      > "${RUN_DIR}/log/00_prepare_vic_inputs.stdout" \
      2> "${RUN_DIR}/log/00_prepare_vic_inputs.stderr"

    PREPARE_VIC_EXIT_CODE=$?

    set -e

    if [[ "${PREPARE_VIC_EXIT_CODE}" -ne 0 ]]; then
      echo "ERROR: 00_prepare_vic_inputs.R failed. Exit code: ${PREPARE_VIC_EXIT_CODE}" \
        >> "${RUN_DIR}/log/00_prepare_vic_inputs.stderr"
      echo "failed_prepare_vic_inputs" > "${RUN_DIR}/status.txt"
      exit 19
    fi

    stage updating_vic_parameters

    set +e

    Rscript "${ROOT_DIR}/Scripts/01_Update_VIC_Parameters.R" \
      "${BASIN_ID}" \
      "${RUN_DIR}" \
      > "${RUN_DIR}/log/01_update_vic_parameters.stdout" \
      2> "${RUN_DIR}/log/01_update_vic_parameters.stderr"

    UPDATE_EXIT_CODE=$?

    set -e

    if [[ "${UPDATE_EXIT_CODE}" -ne 0 ]]; then
      echo "ERROR: 01_Update_VIC_Parameters.R failed. Exit code: ${UPDATE_EXIT_CODE}" \
        >> "${RUN_DIR}/log/01_update_vic_parameters.stderr"
      echo "failed_01_update_vic_parameters" > "${RUN_DIR}/status.txt"
      exit 15
    fi

    COMMAND_LINES="${RUN_DIR}/vic_inputs/executable/commandLines_${BASIN_ID}.txt"

    if [[ ! -f "${COMMAND_LINES}" ]]; then
      echo "ERROR: the local commandLines file does not exist: ${COMMAND_LINES}" \
        > "${RUN_DIR}/log/vic.stderr"
      echo "failed_no_commandlines" > "${RUN_DIR}/status.txt"
      exit 20
    fi

    stage running_vic

    : > "${RUN_DIR}/log/vic.stdout"
    : > "${RUN_DIR}/log/vic.stderr"

    # VIC_HRU_PARALLEL_JOBS: 1 by default -- the historical DE/GA behaviour,
    # unchanged (serial, one HRU/cell at a time). DDS follows a single
    # trajectory (it never evaluates several candidates in parallel like
    # DE/GA), so its only real speed lever is to run the HRUs WITHIN a trial
    # in parallel, with GNU parallel. Same script for both algorithms; only
    # this variable changes.
    VIC_HRU_PARALLEL_JOBS="${VIC_HRU_PARALLEL_JOBS:-1}"

    if [[ "${VIC_HRU_PARALLEL_JOBS}" -le 1 ]]; then

      while IFS= read -r VIC_CMD; do

        [[ -z "${VIC_CMD}" ]] && continue

        echo "Running: ${VIC_CMD}" >> "${RUN_DIR}/log/vic.stdout"

        set +e

        bash "${VIC_CMD}" \
          >> "${RUN_DIR}/log/vic.stdout" \
          2>> "${RUN_DIR}/log/vic.stderr"

        VIC_EXIT_CODE=$?

        set -e

        if [[ "${VIC_EXIT_CODE}" -ne 0 ]]; then
          echo "ERROR: VIC command failed: ${VIC_CMD}" \
            >> "${RUN_DIR}/log/vic.stderr"
          echo "ERROR: VIC exit code: ${VIC_EXIT_CODE}" \
            >> "${RUN_DIR}/log/vic.stderr"
          echo "failed_vic_command" > "${RUN_DIR}/status.txt"
          exit 22
        fi

      done < "${COMMAND_LINES}"

    else

      set +e

      parallel --jobs "${VIC_HRU_PARALLEL_JOBS}" --halt now,fail=1 \
        'echo "Running: {}" >> '"${RUN_DIR}"'/log/vic.stdout; bash {} >> '"${RUN_DIR}"'/log/vic.stdout 2>> '"${RUN_DIR}"'/log/vic.stderr' \
        :::: "${COMMAND_LINES}"

      VIC_EXIT_CODE=$?

      set -e

      if [[ "${VIC_EXIT_CODE}" -ne 0 ]]; then
        echo "ERROR: at least one VIC command failed (parallel mode, VIC_HRU_PARALLEL_JOBS=${VIC_HRU_PARALLEL_JOBS})" \
          >> "${RUN_DIR}/log/vic.stderr"
        echo "ERROR: parallel exit code: ${VIC_EXIT_CODE}" \
          >> "${RUN_DIR}/log/vic.stderr"
        echo "failed_vic_command" > "${RUN_DIR}/status.txt"
        exit 22
      fi

    fi

    N_MODEL_OUTPUTS=$(find "${RUN_DIR}/vic_outputs" -type f | wc -l)

    echo "n_vic_outputs=${N_MODEL_OUTPUTS}" > "${RUN_DIR}/log/vic_summary.txt"

    if [[ "${N_MODEL_OUTPUTS}" -eq 0 ]]; then
      echo "ERROR: VIC finished without writing files in vic_outputs" \
        >> "${RUN_DIR}/log/vic.stderr"
      echo "failed_no_vic_outputs" > "${RUN_DIR}/status.txt"
      exit 21
    fi

    ;;

  *)
    echo "ERROR: unknown HYDRO_MODEL at the run stage: ${HYDRO_MODEL}"
    echo "failed_model_not_implemented" > "${RUN_DIR}/status.txt"
    exit 90
    ;;

esac

# ------------------------------------------------------------
# 9. totalRunoff netCDF for mizuRoute
# ------------------------------------------------------------

stage creating_totalrunoff

D_TIME="${D_TIME:-10800}"

set +e

Rscript "${ROOT_DIR}/Scripts/02_TotalRunoffNC.R" \
  "${BASIN_ID}" \
  "${RUN_DIR}" \
  "${D_TIME}" \
  > "${RUN_DIR}/log/02_totalrunoff.stdout" \
  2> "${RUN_DIR}/log/02_totalrunoff.stderr"

TOTALRUNOFF_EXIT_CODE=$?

set -e

if [[ "${TOTALRUNOFF_EXIT_CODE}" -ne 0 ]]; then
  echo "ERROR: 02_TotalRunoffNC.R failed. Exit code: ${TOTALRUNOFF_EXIT_CODE}" \
    >> "${RUN_DIR}/log/02_totalrunoff.stderr"
  echo "failed_totalrunoff_nc" > "${RUN_DIR}/status.txt"
  exit 29
fi

TOTAL_RUNOFF_NC="${RUN_DIR}/mizuroute_inputs/totalRunoff_${BASIN_ID}.nc"

if [[ ! -f "${TOTAL_RUNOFF_NC}" ]]; then
  echo "ERROR: ${TOTAL_RUNOFF_NC} was not created" \
    >> "${RUN_DIR}/log/02_totalrunoff.stderr"
  echo "failed_no_totalrunoff_nc" > "${RUN_DIR}/status.txt"
  exit 30
fi

# ------------------------------------------------------------
# 10. mizuRoute inputs
# ------------------------------------------------------------

stage preparing_mizuroute_inputs

set +e

Rscript "${ROOT_DIR}/Scripts/03_prepare_mizuroute_inputs.R" \
  "${BASIN_ID}" \
  "${RUN_DIR}" \
  > "${RUN_DIR}/log/03_prepare_mizuroute_inputs.stdout" \
  2> "${RUN_DIR}/log/03_prepare_mizuroute_inputs.stderr"

PREPARE_MIZU_EXIT_CODE=$?

set -e

if [[ "${PREPARE_MIZU_EXIT_CODE}" -ne 0 ]]; then
  echo "ERROR: 03_prepare_mizuroute_inputs.R failed. Exit code: ${PREPARE_MIZU_EXIT_CODE}" \
    >> "${RUN_DIR}/log/03_prepare_mizuroute_inputs.stderr"
  echo "failed_prepare_mizuroute_inputs" > "${RUN_DIR}/status.txt"
  exit 39
fi

CONTROL_FILE=$(
  find "${RUN_DIR}/mizuroute_inputs" \
    -maxdepth 1 \
    -type f \
    -name "*distr.control" \
    | head -n 1
)

if [[ -z "${CONTROL_FILE}" || ! -f "${CONTROL_FILE}" ]]; then
  echo "ERROR: no local distr.control found in ${RUN_DIR}/mizuroute_inputs" \
    >> "${RUN_DIR}/log/03_prepare_mizuroute_inputs.stderr"
  echo "failed_no_mizuroute_control" > "${RUN_DIR}/status.txt"
  exit 40
fi

# ------------------------------------------------------------
# 11. Run mizuRoute
# ------------------------------------------------------------

stage running_mizuroute

ROUTE_EXE="${ROUTE_EXE:-${MIZUROUTE_EXE:-${ROOT_DIR}/mizuRoute.exe}}"

if [[ ! -f "${ROUTE_EXE}" ]]; then
  echo "ERROR: the mizuRoute executable does not exist: ${ROUTE_EXE}" \
    >> "${RUN_DIR}/log/mizuroute.stderr"
  echo "failed_no_mizuroute_exe" > "${RUN_DIR}/status.txt"
  exit 50
fi

ROUTE_EXE=$(readlink -f "${ROUTE_EXE}")

rm -f "${RUN_DIR}/mizuroute_outputs/${BASIN_ID}".h.*.nc
rm -f "${RUN_DIR}/mizuroute_outputs/"*.nc

set +e

"${ROUTE_EXE}" "${CONTROL_FILE}" \
  > "${RUN_DIR}/log/mizuroute.stdout" \
  2> "${RUN_DIR}/log/mizuroute.stderr"

MIZU_EXIT_CODE=$?

set -e

N_MIZU_OUTPUTS=$(find "${RUN_DIR}/mizuroute_outputs" -name "*.nc" | wc -l)

cat > "${RUN_DIR}/log/mizuroute_summary.txt" <<MIZU_SUMMARY
mizuroute_exit_code=${MIZU_EXIT_CODE}
n_mizuroute_outputs=${N_MIZU_OUTPUTS}
control_file=${CONTROL_FILE}
route_exe=${ROUTE_EXE}
output_dir=${RUN_DIR}/mizuroute_outputs
MIZU_SUMMARY

if [[ "${MIZU_EXIT_CODE}" -ne 0 ]]; then
  echo "ERROR: mizuRoute ended with exit_code=${MIZU_EXIT_CODE}" \
    >> "${RUN_DIR}/log/mizuroute.stderr"
  echo "failed_mizuroute_exit_${MIZU_EXIT_CODE}" > "${RUN_DIR}/status.txt"
  exit 51
fi

if [[ "${N_MIZU_OUTPUTS}" -eq 0 ]]; then
  echo "ERROR: mizuRoute wrote no netCDF files in mizuroute_outputs" \
    >> "${RUN_DIR}/log/mizuroute.stderr"
  echo "failed_no_mizuroute_outputs" > "${RUN_DIR}/status.txt"
  exit 51
fi

# ------------------------------------------------------------
# 12. Outlet streamflow
# ------------------------------------------------------------

stage extracting_outlet_streamflow

set +e

Rscript "${ROOT_DIR}/Scripts/04_OutletStreamflow.R" \
  "${BASIN_ID}" \
  "${RUN_DIR}" \
  "${MR_SEG_ID}" \
  > "${RUN_DIR}/log/04_outlet_streamflow.stdout" \
  2> "${RUN_DIR}/log/04_outlet_streamflow.stderr"

OUTLET_STREAMFLOW_EXIT_CODE=$?

set -e

if [[ "${OUTLET_STREAMFLOW_EXIT_CODE}" -ne 0 ]]; then
  echo "ERROR: 04_OutletStreamflow.R failed. Exit code: ${OUTLET_STREAMFLOW_EXIT_CODE}" \
    >> "${RUN_DIR}/log/04_outlet_streamflow.stderr"
  echo "failed_outlet_streamflow" > "${RUN_DIR}/status.txt"
  exit 59
fi

RUNOFF_OUT="${RUN_DIR}/metrics/runoffOut.csv"

if [[ ! -f "${RUNOFF_OUT}" ]]; then
  echo "ERROR: ${RUNOFF_OUT} was not created" \
    >> "${RUN_DIR}/log/04_outlet_streamflow.stderr"
  echo "failed_no_runoffOut" > "${RUN_DIR}/status.txt"
  exit 60
fi

# ------------------------------------------------------------
# 13. Metrics and objective function (05_Metrics.R, see metrics_lib.R)
# ------------------------------------------------------------
#
# One call to R (2026-10-12) instead of the three metric scripts of phase 1.
# CALIB_OBJECTIVE selects the objective: Q / Q_ET (phase 1, KGE 2009) or
# E1_Q / E2_QET (phase 2, KGE 2012). objective.txt = fitness (higher =
# better, for DE/GA); trial_stats.txt line 1 = OF as is (for Ostrich, whose
# ostIn.txt sets the sign).

stage calculating_metrics

export CALIB_OBJECTIVE="${CALIB_OBJECTIVE:-Q}"

set +e

Rscript "${ROOT_DIR}/Scripts/05_Metrics.R" \
  "${BASIN_ID}" \
  "${RUN_DIR}" \
  "${STAT_START_DATE}" \
  "${STAT_END_DATE}" \
  > "${RUN_DIR}/log/05_metrics.stdout" \
  2> "${RUN_DIR}/log/05_metrics.stderr"

METRICS_EXIT_CODE=$?

set -e

if [[ "${METRICS_EXIT_CODE}" -ne 0 ]]; then
  echo "ERROR: 05_Metrics.R failed (CALIB_OBJECTIVE=${CALIB_OBJECTIVE}). Exit code: ${METRICS_EXIT_CODE}" \
    >> "${RUN_DIR}/log/05_metrics.stderr"
  echo "failed_metrics" > "${RUN_DIR}/status.txt"
  exit 70
fi

OBJECTIVE_FILE="${RUN_DIR}/metrics/objective.txt"

if [[ ! -f "${OBJECTIVE_FILE}" ]]; then
  echo "ERROR: ${OBJECTIVE_FILE} was not created" \
    >> "${RUN_DIR}/log/05_metrics.stderr"
  echo "failed_no_objective" > "${RUN_DIR}/status.txt"
  exit 71
fi

OBJECTIVE_VALUE=$(cat "${OBJECTIVE_FILE}")

if ! [[ "${OBJECTIVE_VALUE}" =~ ^-?[0-9]+([.][0-9]+)?([eE][-+]?[0-9]+)?$ ]]; then
  echo "ERROR: objective.txt does not hold a valid number: ${OBJECTIVE_VALUE}" \
    >> "${RUN_DIR}/log/05_metrics.stderr"
  echo "failed_invalid_objective" > "${RUN_DIR}/status.txt"
  exit 72
fi

stage finished
date "+%Y-%m-%d %H:%M:%S" > "${RUN_DIR}/log/end_time.txt"

SYNC_RUN="${SYNC_RUN:-0}"

if [[ "${SYNC_RUN}" == "1" && "${RUN_DIR}" != "${FINAL_RUN_DIR}" ]]; then
  mkdir -p "${FINAL_RUN_DIR}"

  rsync -a "${RUN_DIR}/status.txt" "${FINAL_RUN_DIR}/" || true
  rsync -a "${RUN_DIR}/metadata.txt" "${FINAL_RUN_DIR}/" || true
  rsync -a "${RUN_DIR}/params/" "${FINAL_RUN_DIR}/params/" || true
  rsync -a "${RUN_DIR}/metrics/" "${FINAL_RUN_DIR}/metrics/" || true
  rsync -a "${RUN_DIR}/log/" "${FINAL_RUN_DIR}/log/" || true

  if [[ "${KEEP_FULL_OUTPUTS:-0}" == "1" ]]; then
    rsync -a "${RUN_DIR}/vic_outputs/" "${FINAL_RUN_DIR}/vic_outputs/" || true
    rsync -a "${RUN_DIR}/mizuroute_outputs/" "${FINAL_RUN_DIR}/mizuroute_outputs/" || true
    rsync -a "${RUN_DIR}/mizuroute_inputs/" "${FINAL_RUN_DIR}/mizuroute_inputs/" || true
  fi
fi
