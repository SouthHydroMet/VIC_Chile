#!/bin/bash
# ============================================================
# check_inputs.sh -- checks that all the inputs a GA job
# (run_ga_job.sh) needs are there for each basin of a list, on the current machine.
#
# Usage:
#   bash Scripts/hpc/common/check_inputs.sh [basin_list]   (default: basin_list_120.txt)
#
# Per basin it checks: forcings, soil and vegetation (one per HRU, same
# coordinates), the 4 mizuRoute files and, in 08_Calibration/common/,
# observed streamflow, PC1, bedrock and MOD16 ET. Also the common files of
# the root and the executables of machine.env. It prints only what is missing.
# ============================================================

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "${SCRIPTS_DIR}/config/machine.env"
LIST="${1:-${SCRIPTS_DIR}/hpc/basin_list_120.txt}"
cd "${ROOT_DIR}" || exit 1

missing=0
note() { echo "MISSING  $*"; missing=$((missing + 1)); }
# Forcing set (VIC_FORCINGS, Scripts/vic_forcings.R; 01_Forcings_VIC by default since 2026-12-06)
FORC="$(Rscript "${SCRIPTS_DIR}/vic_forcings.R" dirname)" || exit 1

for f in Snowbands_CL_5bands_v2.txt Basin_dates_to_run_v2.xlsx \
         08_Calibration/config/param_bounds_phase2_dist.csv; do
  [[ -f "${f}" ]] || note "${f}"
done
for exe in "${VIC_EXE}" "${ROUTE_EXE}"; do
  [[ -x "${exe}" ]] || note "executable ${exe}"
done

n_ok=0; n_total=0
while read -r b; do
  [[ -z "${b}" || "${b}" == \#* ]] && continue
  n_total=$((n_total + 1)); before=${missing}

  soil=( 02_SoilFiles/${b}/SoilFile_*.txt )
  if [[ ! -e "${soil[0]}" ]]; then
    note "${b}: 02_SoilFiles/${b}"
  else
    nf=0; nv=0
    for s in "${soil[@]}"; do
      xy="$(basename "${s}" .txt)"; xy="${xy#SoilFile_}"
      [[ -f "${FORC}/${b}/data_${xy}" ]] || nf=$((nf + 1))
      [[ -f "03_VegParams/${b}/VegParam_${xy}.txt" ]] || nv=$((nv + 1))
    done
    (( nf > 0 )) && note "${b}: ${nf} of ${#soil[@]} forcings in ${FORC}/${b}"
    (( nv > 0 )) && note "${b}: ${nv} of ${#soil[@]} VegParam in 03_VegParams/${b}"
  fi
  [[ -f "03_VegParams/${b}/VegLib_${b}.txt" ]] || note "${b}: 03_VegParams/${b}/VegLib_${b}.txt (VegLib of the basin, 2026-10-28)"

  for f in "${b}_distr.control" distr_param.default "mapping_${b}.nc" "ntopo_${b}.nc"; do
    [[ -f "07_mizuRoute/mR_nc_inputs/${b}/${f}" ]] || note "${b}: 07_mizuRoute/mR_nc_inputs/${b}/${f}"
  done
  for f in "obs_basin_daily_${b}.csv" PC1.csv "bedrock_${b}.csv" "et_pixel_8day_${b}.csv"; do
    [[ -f "08_Calibration/common/${b}/${f}" ]] || note "${b}: 08_Calibration/common/${b}/${f}"
  done

  (( missing == before )) && n_ok=$((n_ok + 1))
done < "${LIST}"

echo "== ${n_ok} of ${n_total} basins complete; ${missing} missing in total."
