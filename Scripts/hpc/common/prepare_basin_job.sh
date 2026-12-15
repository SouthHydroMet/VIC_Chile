# ============================================================
# prepare_basin_job.sh -- common preparation of a calibration job (GA or
# DDS) of ONE basin. Loaded with `source` from run_ga_job.sh and
# run_dds_job.sh, after machine.env and the .env of the experiment, with
# JOB_TMP already defined (local disk of the node).
#
# prepare_basin_job <BASIN>:
#   1. Copies the static inputs of the basin to ${JOB_TMP}/inputs
#      (forcings, soil, vegetation, VegLib, snow bands and the 4
#      mizuRoute files): in each trial several VICs read them at once,
#      better from local disk than from /home. Exports INPUT_ROOT.
#   2. Generates the Globals of the basin (make_vic_globals.R) with paths of this
#      node, the simulation period of the Excel file and the OUTVARS of the experiment.
#      Exports GLOBALS_DIR.
#   3. Computes once the fixed config of the basin (outlet segment of
#      mizuRoute and calibration period) and exports MR_SEG_ID,
#      STAT_START_DATE and STAT_END_DATE, so that each trial does not recompute it.
# ============================================================

prepare_basin_job() {
  local basin="$1"
  local mr_src="${ROOT_DIR}/07_mizuRoute/mR_nc_inputs/${basin}"

  export INPUT_ROOT="${JOB_TMP}/inputs"
  local mr_dst="${INPUT_ROOT}/07_mizuRoute/mR_nc_inputs/${basin}"

  # Folder of the forcing set (VIC_FORCINGS, Scripts/vic_forcings.R; 2026-12-06: by default
  # 01_Forcings_VIC, on ARC a link to /work/comphyd_lab/users/rui.wang5/Forcings_VIC)
  local forc
  forc="$(Rscript "${ROOT_DIR}/Scripts/vic_forcings.R" dirname)" || return 1
  mkdir -p "${INPUT_ROOT}/${forc}" "${INPUT_ROOT}/02_SoilFiles" "${INPUT_ROOT}/03_VegParams" "${mr_dst}"
  cp -r "${ROOT_DIR}/${forc}/${basin}"  "${INPUT_ROOT}/${forc}/"
  cp -r "${ROOT_DIR}/02_SoilFiles/${basin}" "${INPUT_ROOT}/02_SoilFiles/"
  cp -r "${ROOT_DIR}/03_VegParams/${basin}" "${INPUT_ROOT}/03_VegParams/"
  cp "${ROOT_DIR}/Snowbands_CL_5bands_v2.txt" "${INPUT_ROOT}/"   # the VegLib of the basin goes in 03_VegParams/<b> (2026-10-28)
  cp "${mr_src}/${basin}_distr.control" "${mr_src}/distr_param.default" \
     "${mr_src}/mapping_${basin}.nc" "${mr_src}/ntopo_${basin}.nc" "${mr_dst}/"
  echo "Inputs copied: $(du -sh "${INPUT_ROOT}" | cut -f1)"

  export GLOBALS_DIR="${JOB_TMP}/globals/${basin}"
  Rscript "${ROOT_DIR}/Scripts/make_vic_globals.R" "${basin}" "${GLOBALS_DIR}"

  local cfg_dir="${JOB_TMP}/runtime_config"
  mkdir -p "${cfg_dir}/log"
  Rscript "${ROOT_DIR}/Scripts/get_runtime_mR_config.R" "${basin}" "${cfg_dir}" "${PERIODS_FILE}" > /dev/null
  set -a
  source "${cfg_dir}/log/runtime_config.env"
  set +a
  echo "MR_SEG_ID=${MR_SEG_ID} | calib ${STAT_START_DATE} to ${STAT_END_DATE}"
}
