# ============================================================
# veglib_defaults.R -- default rarc and rmin of the VIC vegetation library
# (2026-12-05). Single source of the table for fix_veglib.R (which applies it to the
# VegLib files of the 120 basins), make_vic_globals.R (which warns if a VegLib does not
# have it) and tests/verify_phase2_setup.R. The test tests/test_fix_veglib.R does NOT use
# this file: it has its own copy of the values, to check them independently.
#
# Why: the VegLib files of the research group (Kathy/VIC/<b>/VegLib.txt) have rarc and
# rmin of the classes with a canopy (OvrStry = 1: 1-5 and 8) calibrated per basin with
# Vasquez's script (00_REF_Set_VIC_params_files_vB02_binfilt_Dsmax.R:528-532), with the
# ranges swapped: rarc in [50, 350] and rmin in [2, 50] instead of rarc 2-50 and Rmin
# 30-300 (Sepulveda et al. 2022, Table 3; thesis log, 2026-10-28). In VIC the surface
# resistance is rc + rarc, with rc = rmin / (LAI x factors) (penman.c:138, calc_rc.c:84):
# with rarc of 50-350 s/m, rarc dominates, and in 111 of the 120 basins the forest
# resistance (rarc + rmin/4, class 2) was larger than with the default values (median 343
# against 97.5 s/m): the ET of the forests was underestimated (in an evergreen forest cell,
# 248 against 738 mm/year).
# Decision of the user (2026-12-05): do not calibrate rarc or rmin and use the default
# values of the vegetation library.
#
# Values: the NLDAS library (UMD classes) that the hydrology group of the University of
# Washington, developer of VIC (UW-Hydro), distributes with its sample data:
#   https://github.com/UW-Hydro/VIC_sample_data, classic/Stehekin/parameters/Stehekin_veglib.txt
#   (docs/Stehekin.md: "NLDAS veglib parameters"; commit 1bd8884, 2016-03-25).
# The group's classes are IGBP (MODIS); each takes the equivalent UMD class. For the
# savannas the tree cover is used: woody savanna (IGBP 8, 30-60 %) ~ woodland (UMD 6,
# 40-60 %); savanna (IGBP 9, 10-30 %) ~ wooded grassland (UMD 7, 10-40 %), which is what
# the group already used. Water, urban, snow and mosaic (11, 13, 14 and 15) have no UMD
# class: they stay as in the group's original (rarc and rmin NA in the table).
# The VIC documentation says "~2 s/m" (rarc) and "~100 s/m" (rmin): those are orders of
# magnitude, not the values of the reference libraries.
# ============================================================

veglib_defaults <- function() {
  data.frame(
    class      = 1:15,
    name       = c("Evergreen Needleleaf", "Evergreen Broadleaf", "Deciduous Needleleaf", "Deciduous Broadleaf",
                   "Mixed Cover", "Closed Shrublands", "Open Shrublands", "Woody Savannas", "Savannas", "Grasslands",
                   "Water Bodies", "Crop land (corn)", "Urban Built-up", "Natural vegetation Mosaic", "Permanent Snow/ice"),
    overstory  = c(1, 1, 1, 1, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0),
    umd_class  = c(1, 2, 3, 4, 5, 8, 9, 6, 7, 10, NA, 11, NA, NA, NA),
    umd_name   = c("Evergreen Needleleaf", "Evergreen Broadleaf", "Deciduous Needleleaf", "Deciduous Broadleaf",
                   "Mixed Cover", "Closed Shrublands", "Open Shrublands", "Woodland", "Wooded Grasslands", "Grasslands",
                   NA, "Crop land (corn)", NA, NA, NA),
    rarc       = c(60, 60, 60, 60, 60, 50, 50, 60, 40, 25, NA, 25, NA, NA, NA),
    rmin       = c(150, 150, 150, 150, 140, 135, 135, 125, 125, 50, NA, 60, NA, NA, NA),
    stringsAsFactors = FALSE
  )
}

# Reads a VegLib (tab-separated, header, 58 columns: Class, OvrStry, Rarc, Rmin, LAI x12,
# ALB x12, rough x12, displ x12, wind_h, RGL, rad_atten, wind_atten, trunk_ratio, COMMENT)
# as lines split into text fields, converting nothing.
read_veglib_fields <- function(f) {
  x <- readLines(f, warn = FALSE)
  list(header = x[1], rows = strsplit(x[-1], "\t", fixed = TRUE))
}

# Checks that a VegLib has the structure of the group's and the default rarc/rmin.
# Returns list(ok, msg).
check_veglib_defaults <- function(f, tab = veglib_defaults()) {
  v <- read_veglib_fields(f)
  if (!startsWith(v$header, "Class\tOvrStry\tRarc\tRmin\t")) return(list(ok = FALSE, msg = "unexpected header"))
  if (length(v$rows) != nrow(tab) || any(lengths(v$rows) != 58)) return(list(ok = FALSE, msg = "not 15 classes of 58 columns"))
  cls <- vapply(v$rows, `[`, "", 1); com <- vapply(v$rows, `[`, "", 58)
  if (!identical(cls, as.character(tab$class)) || !identical(com, tab$name)) return(list(ok = FALSE, msg = "unexpected classes or names"))
  rarc <- as.numeric(vapply(v$rows, `[`, "", 3)); rmin <- as.numeric(vapply(v$rows, `[`, "", 4))
  d <- which(!is.na(tab$rarc))
  bad <- d[rarc[d] != tab$rarc[d] | rmin[d] != tab$rmin[d]]
  if (length(bad)) return(list(ok = FALSE, msg = sprintf("rarc/rmin differ from the defaults in classes %s", paste(tab$class[bad], collapse = ","))))
  list(ok = TRUE, msg = "ok")
}
