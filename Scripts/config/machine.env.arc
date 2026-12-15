# ============================================================
# machine.env -- ARC (U. Calgary). On ARC:
#   cp Scripts/config/machine.env.arc Scripts/config/machine.env
#
# The only place with the paths and modules of the machine. Loaded by the
# entry scripts (SLURM jobs, tests, final run) with:
#   source "${ROOT_DIR}/Scripts/config/machine.env"
# The scripts that run inside a trial (run_one_trial.sh and the R scripts)
# inherit these variables; they do not load it again.
# ============================================================

export MACHINE=arc
export ROOT_DIR="${ROOT_DIR:-${HOME}/Tesis}"

module purge >/dev/null 2>&1
module load gcc/13.3.0 lib/netcdf/4.9.2 R/4.4.1 gnu-parallel/20181122

export R_LIBS_USER="${HOME}/R/library"
# en_US.UTF-8 does not exist on ARC, and a locale with a decimal comma breaks
# the numbers written as text (bug "999,000000" of the test PC).
export LC_ALL=C

# VIC 4.1.2.g.mod and mizuRoute, built from the sources of the repository
# (docs/calibration.md, "Building the models").
export VIC_EXE="${ROOT_DIR}/VIC_4.1.2.g.mod/vicNl"
export ROUTE_EXE="${ROOT_DIR}/mR/mizuRoute-develop_reachflux/route/bin/mizuRoute.exe"

# Local disk of the node for the copied inputs and the scratch of the trials.
export NODE_TMP_BASE="/tmp"

# Partitions where the jobs can run (submit_ga.sh / submit_dds.sh): SLURM
# starts each job in the first one with room. Without this list, sbatch uses only
# the default partition of the cluster (on ARC, cpu2019) and does not spread over
# the others (2026-10-15). The 5 CPU partitions with 7 days of walltime; see `sinfo -s`.
export SLURM_PARTITIONS="cpu2019,cpu2021,cpu2022,cpu2023,cpu2025"
