#!/bin/bash
# ============================================================
# export_results.sh (ARC) -- packs the results of an experiment
# (GA by default, or DDS) to take them to the workstation (final run) and to the Mac.
#
# Usage:
#   bash Scripts/hpc/common/export_results.sh <EXP_FOLDER> [GA|DDS]
#   -> ~/Tesis/exports/<GA|DDS>_<EXP_FOLDER>_<date>.tar.gz
# With DDS it also includes ostIn.txt, dds_settings.env and OstModel0.txt.
#
# Per basin it includes results/ (best_params, best_eval, best_overall,
# generations, optimization_summary, final checkpoint and the full record
# of evaluations eval_history.csv, compressed) and best/. It does not include scratch
# nor model outputs (they are not kept on ARC). It is extracted at the root of the
# destination project: it leaves 08_Calibration/<GA|DDS>/<EXP_FOLDER>/<BASIN>/...
# ============================================================

set -euo pipefail

EXP_FOLDER="${1:?Usage: export_results.sh <EXP_FOLDER> [GA|DDS]}"
OPT="${2:-GA}"
ROOT_DIR="${ROOT_DIR:-${HOME}/Tesis}"
SRC="08_Calibration/${OPT}/${EXP_FOLDER}"
OUT_DIR="${ROOT_DIR}/exports"
STAMP="$(date +%Y%m%d_%H%M)"
STAGE="$(mktemp -d)"
trap 'rm -rf "${STAGE}"' EXIT

cd "${ROOT_DIR}"
[[ -d "${SRC}" ]] || { echo "ERROR: ${ROOT_DIR}/${SRC} does not exist" >&2; exit 1; }

n_done=0; n_total=0
for b in "${SRC}"/*/; do
  b="${b%/}"; basin="$(basename "${b}")"
  [[ -d "${b}/results" ]] || continue
  n_total=$((n_total + 1))
  [[ -f "${b}/results/DONE" ]] && n_done=$((n_done + 1))
  mkdir -p "${STAGE}/${b}/results/checkpoints" "${STAGE}/${b}/best"
  find "${b}/results" -maxdepth 1 -type f ! -name 'eval_history.csv*' -exec cp {} "${STAGE}/${b}/results/" \;
  [[ -f "${b}/results/eval_history.csv" ]] && gzip -c "${b}/results/eval_history.csv" > "${STAGE}/${b}/results/eval_history.csv.gz"
  [[ -f "${b}/results/checkpoints/checkpoint_latest.rds" ]] && cp "${b}/results/checkpoints/checkpoint_latest.rds" "${STAGE}/${b}/results/checkpoints/"
  cp -r "${b}/best/." "${STAGE}/${b}/best/" 2>/dev/null || true
  if [[ "${OPT}" == "DDS" ]]; then
    for f in ostIn.txt dds_settings.env nc_multiplier.tpl OstModel0.txt; do
      [[ -f "${b}/${f}" ]] && cp "${b}/${f}" "${STAGE}/${b}/"
    done
  fi
done

mkdir -p "${OUT_DIR}"
OUT="${OUT_DIR}/${OPT}_${EXP_FOLDER}_${STAMP}.tar.gz"
tar -C "${STAGE}" -czf "${OUT}" 08_Calibration
echo "${OUT} ($(du -h "${OUT}" | cut -f1)): ${n_total} basins, ${n_done} with ${OPT} finished."
echo "At the destination: tar -xzf $(basename "${OUT}") -C <ROOT_DIR> && gunzip <ROOT_DIR>/${SRC}/*/results/eval_history.csv.gz"
