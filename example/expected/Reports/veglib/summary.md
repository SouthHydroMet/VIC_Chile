# Default rarc and rmin in the VegLib files (fix_veglib.R)

- Date: 2026-12-15 19:25:54.755117. Machine: Ruis-MacBook-Air.local. Command: `BASINS=4703002 Rscript Scripts/fix_veglib.R`.
- Scripts: `Scripts/fix_veglib.R` (md5 3bc11e70173e3826c8e768eebea387c0), `Scripts/veglib_defaults.R` (md5 fb960feea34a8bfb6c7e3c9d4accb6a6).
- Criterion: rarc/rmin of the UW-Hydro NLDAS library (VIC_sample_data, classic/Stehekin/parameters/Stehekin_veglib.txt) in the equivalent IGBP class; table in `values.csv` and in `Scripts/veglib_defaults.R`. Only columns 3 and 4 change.
- VegLib: 1 basins; the group's 0, missing 1, already corrected 0, other 0. Written: 1.
- Backup: none (nothing to replace).
- Values that change: 7 of 15 (class x basin). Before, in the canopy classes (1-5 and 8): rarc 182.3685-182.3685, rmin 11.29295-11.29295; grasslands (10): rarc 25-25, rmin 110-110.
- Classes that change in some basin: 1, 2, 3, 4, 5, 8, 10.
- Verification (structure, default rarc/rmin and file identical to the expected one): OK in the 1 VegLib files.
- Detail: `changes.csv` (every class of every basin, before and after), `files.csv` (status and md5 of every VegLib).
- Independent test: `Rscript Scripts/tests/test_fix_veglib.R`.
