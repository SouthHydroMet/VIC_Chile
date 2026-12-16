#!/bin/bash
# ============================================================
# build_mac_binaries.sh -- builds VIC and mizuRoute for the Mac (Apple
# Silicon) in bin_mac/, from the sources of the repository. The cluster and
# workstation binaries are built on each Linux machine (docs/calibration.md,
# "Building the models").
#
# Requirements (Homebrew): brew install gcc netcdf-fortran
#
# Builds in a temporary folder, never inside the source trees of the
# repository, so that no object file or binary of the Mac is left there.
#
# - VIC_4.1.2.g.mod with gcc: with clang -O3 the binary aborts (SIGTRAP), because
#   compute_pot_evap.c reads net_short before computing it (docs/known_issues.md).
#   -D_FORTIFY_SOURCE=0: VIC copies three output names of 20 characters, plus
#   the final null, into a 20-byte field, which a fortified build stops at the start.
# - mizuRoute with gfortran, the "fast" mode of its Makefile (-O3).
# - -ffp-contract=off in both: no fused multiply-add, as in a Linux x86-64
#   build (gcc on ARM fuses by default, which changes the objectives in the 5th
#   or 6th digit). The math library of macOS still differs from that of Linux in
#   the last bit of some results: the calibration example matches the expected
#   results of Linux within its tolerance (example_calibration/README.md).
#
# Usage: bash Scripts/config/build_mac_binaries.sh [vic] [mizuroute]
#        (without arguments: both)
# ============================================================

set -euo pipefail
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BIN="${ROOT_DIR}/bin_mac"
BUILD="$(mktemp -d)"
trap 'rm -rf "${BUILD}"' EXIT
mkdir -p "${BIN}"
command -v brew > /dev/null || { echo "Homebrew is missing (https://brew.sh)" >&2; exit 1; }
HB="$(brew --prefix)"

targets=("$@")
(( ${#targets[@]} == 0 )) && targets=(vic mizuroute)

for t in "${targets[@]}"; do
  case "${t}" in
    vic)
      GCC="$(ls "${HB}"/bin/gcc-[0-9]* 2>/dev/null | sort -V | tail -1)"
      [[ -x "${GCC}" ]] || { echo "gcc of Homebrew is missing: brew install gcc" >&2; exit 1; }
      mkdir -p "${BUILD}/vic"
      cp "${ROOT_DIR}"/VIC_4.1.2.g.mod/*.c "${ROOT_DIR}"/VIC_4.1.2.g.mod/*.h \
         "${ROOT_DIR}"/VIC_4.1.2.g.mod/Makefile "${BUILD}/vic/"
      make -C "${BUILD}/vic" model -j8 CC="${GCC}" \
        CFLAGS="-I. -O3 -ffp-contract=off -std=gnu17 -Wall -Wno-unused -D_FORTIFY_SOURCE=0" > "${BUILD}/vic.log" 2>&1 || {
          tail -30 "${BUILD}/vic.log" >&2; exit 1; }
      cp "${BUILD}/vic/vicNl" "${BIN}/vicNl"
      echo "OK VIC (${GCC##*/}) -> ${BIN}/vicNl"
      ;;

    mizuroute)
      command -v gfortran > /dev/null || { echo "gfortran is missing: brew install gcc" >&2; exit 1; }
      [[ -f "${HB}/lib/libnetcdff.dylib" ]] || { echo "netcdf-fortran is missing in ${HB}: brew install netcdf-fortran" >&2; exit 1; }
      cp -R "${ROOT_DIR}/mR/mizuRoute-develop_reachflux/route" "${BUILD}/route"
      find "${BUILD}/route" \( -name '*.o' -o -name '*.mod' \) -delete
      mkdir -p "${BUILD}/route/bin"
      # F_MASTER and NCDF_PATH on the command line: the Makefile holds the paths of
      # another machine. FLAGS = those of MODE=fast plus -ffp-contract=off.
      make -C "${BUILD}/route/build" FC=gnu FC_EXE=gfortran MODE=fast \
        F_MASTER="${BUILD}/route/" NCDF_PATH="${HB}" \
        FLAGS="-O3 -ffp-contract=off -fmax-errors=0 -ffree-line-length-none" > "${BUILD}/mizuroute.log" 2>&1 || {
          tail -30 "${BUILD}/mizuroute.log" >&2; exit 1; }
      cp "${BUILD}/route/bin/mizuRoute.exe" "${BIN}/mizuRoute.exe"
      echo "OK mizuRoute -> ${BIN}/mizuRoute.exe"
      ;;

    *) echo "Unknown target: ${t} (vic, mizuroute)" >&2; exit 1 ;;
  esac
done
