#!/bin/bash
# ============================================================
# verify_phase2_setup.sh -- check of the periods, bounds, mapping of the
# parameters to the VIC files, snow albedo and spatial regularization,
# with real trials (see verify_phase2_setup.R).
#
# Usage (from ~/Tesis, with Scripts/config/machine.env of that machine):
#   bash Scripts/tests/verify_phase2_setup.sh [BASIN] [HRU_JOBS] 2>&1 | tee verify_phase2.log
# Default: BASIN=4703002, HRU_JOBS=8. Runs 8 trials (8 HRU in parallel:
# ~3 min on the Mac). On ARC, inside a salloc with HRU_JOBS cores.
# Leaves the trials in 08_Calibration/GA/TEST_verify (they can be deleted).
# ============================================================

set -eo pipefail

SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "${SCRIPTS_DIR}/config/machine.env"
source "${SCRIPTS_DIR}/experiments/E2_QET_dist.env"
export ROOT_DIR
cd "${ROOT_DIR}"

Rscript "${SCRIPTS_DIR}/tests/verify_phase2_setup.R" "${1:-4703002}" "${2:-8}"
