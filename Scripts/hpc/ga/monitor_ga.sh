#!/bin/bash
# ============================================================
# monitor_ga.sh (ARC) -- progress of the GAs of an experiment, read from
# results/generations.csv (one row per closed generation) of each basin.
#
# Usage:
#   bash Scripts/hpc/ga/monitor_ga.sh <EXP_FOLDER> [N_GEN]
#
# Columns: closed generations, best global OF (with its real sign;
# see SIGN below), mean minutes
# per generation (last 5), estimated hours to finish, whether there is a live job
# of that basin in squeue, and the partition of the last generation
# (column added to generations.csv on 2026-10-14; "-" in earlier files).
# ============================================================

EXP_FOLDER="${1:?Usage: monitor_ga.sh <EXP_FOLDER> [N_GEN]}"
N_GEN="${2:-100}"
ROOT_DIR="${ROOT_DIR:-${HOME}/Tesis}"
# R (to read the direction of the OF) comes from the modules of machine.env.
source "${ROOT_DIR}/Scripts/config/machine.env" > /dev/null 2>&1 || true

# The GA maximizes fitness = -OF in the objectives that are minimized; for those
# the OF is shown with its real sign. The direction comes from metrics_lib.R
# (OBJECTIVES), the same source the calibration uses (2026-10-17).
OBJ="$(sed -nE 's/^export CALIB_OBJECTIVE="?([^"]*)"?.*/\1/p' "${ROOT_DIR}/Scripts/experiments/${EXP_FOLDER}.env" 2>/dev/null)"
DIR=""
[[ -n "${OBJ}" ]] && DIR="$(Rscript -e 'source(commandArgs(TRUE)[1]); cat(get_objective_spec(commandArgs(TRUE)[2])$direction)' \
  "${ROOT_DIR}/Scripts/metrics_lib.R" "${OBJ}" 2>/dev/null)"
case "${DIR}" in
  min) SIGN=-1; echo "Objective ${OBJ}: minimized; best_OF = OF (the GA maximizes -OF)" ;;
  max) SIGN=1;  echo "Objective ${OBJ}: maximized; best_OF = OF" ;;
  *)   SIGN=1;  echo "Unknown objective (${OBJ:-no experiments/${EXP_FOLDER}.env}): best_OF = fitness of the GA" ;;
esac

RUNNING="$(squeue -u "${USER}" -h -o '%j %T' 2>/dev/null)"

printf '%-10s %6s %12s %9s %8s %-9s %s\n' basin gen best_OF min/gen eta_h state partition
for d in "${ROOT_DIR}/08_Calibration/GA/${EXP_FOLDER}"/*/; do
  b="$(basename "${d}")"; g="${d}results/generations.csv"
  # With chains there are several jobs of the same basin (the running one and the
  # waiting links): RUNNING has priority (2026-10-17).
  st="$(echo "${RUNNING}" | awk -v j="^GA_${EXP_FOLDER}_${b}$" '$1 ~ j {s[$2] = 1} END {if ("RUNNING" in s) print "RUNNING"; else for (k in s) {print k; exit}}')"
  [[ -f "${d}results/DONE" ]] && st="DONE"
  if [[ -f "${g}" ]]; then
    tail -n +2 "${g}" | awk -F, -v b="${b}" -v n="${N_GEN}" -v st="${st:--}" -v sg="${SIGN}" '
      { gen=$1; best=sg*$8; t[NR]=$3; p=(NF >= 10) ? $10 : "-"; gsub(/"/, "", p) }
      END {
        k=0; s=0; for (i=NR; i>0 && k<5; i--) { s+=t[i]; k++ }
        m = (k>0) ? s/k/60 : 0
        printf "%-10s %6d %12.5f %9.1f %8.1f %-9s %s\n", b, gen, best, m, (n-gen)*m/60, st, p
      }'
  else
    printf '%-10s %6s %12s %9s %8s %-9s %s\n' "${b}" 0 - - - "${st:--}" -
  fi
done
