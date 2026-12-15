#!/usr/bin/env Rscript
# ============================================================
# fix_mizuroute.R -- builds the mizuRoute inputs of the 120 basins
# (07_mizuRoute/mR_nc_inputs/<b>/) from the research group's originals, with all the
# corrections. It merges two earlier scripts, prep_mizuroute_static_inputs.R and
# fix_mizuroute_mapping.R (2026-11-02; bugs #15 and #16 of CLAUDE.md).
#
# Originals: Kathy/mizuRoute/{mR_GIS_inputs,mR_nc_inputs}/<b>/ and the raw control
# Kathy/VIC/<b>/<b>_distr.control. As everything comes from there, running it again gives the
# same result.
#
# STEPS (variable STEPS, default "static,mapping"):
#
#  static     Copies the sub-basins (<b>_catchments.*), reaches (<b>_streams.*), network (ntopo),
#             grid, mapping and parameters from Kathy, and rewrites the control:
#               - <ancil_dir>/<input_dir>/<output_dir> with MR_CONTROL_ROOT (default
#                 /home/ruiwang/Tesis; 03_prepare_mizuroute_inputs.R rewrites them in
#                 every trial);
#               - <sim_start>/<sim_end> with ti_mod/tf_mod of Basin_dates_to_run_v1.xlsx
#                 (03_prepare_mizuroute_inputs.R rewrites them too);
#               - <route_opt> 5: diffusive wave only (the group used 12 = IRF + KWT);
#                 <doesAccumRunoff> 0 is added;
#               - <restart_write> never; <fname_qsim> totalRunoff_<b>.nc; <dt_qsim> 10800
#                 (3-hourly forcings); <newFileFrequency> annual (this mizuRoute does not
#                 recognise "yearly"); <param_nml> distr_param.default (copy of the
#                 basin's distr<b>_param.default).
#
#  mapping    Rebuilds mapping_<b>.nc and <b>_grid.gpkg. The mappings of poly2poly.py
#             (Nico, 2021) have three errors: (1) the first polygon of <b>_catchments.gpkg
#             is missing (in all 120 basins; mizuRoute leaves that sub-basin with zero
#             runoff); (2) Nico's grid (<b>_grid.gpkg) does not cover everything (20
#             VIC cells with corrected coordinates outside it and 10 "empty" sub-basins,
#             with overlaps = 0); (3) the empty sub-basins carry padding rows that
#             check_remap_data (read_remap.f90) removes wrongly when there are 2 or more.
#             Nico's grid (centres every 0.05 degrees, i from west to east, j from north to
#             south) is extended to cover all the sub-basins and all the VIC cells
#             (02_SoilFiles), and intersected as poly2poly does, in the CRS of the sub-basins (UTM):
#               weight       = area(intersection) / area(sub-basin)   (sums to 1 per sub-basin)
#               regridweight = area(intersection) / area(cell)
#             Before writing, it checks that, on the cells of Nico's grid, the intersection
#             reproduces the original mapping (same pairs and weights, |diff| < 1e-6); if not, the
#             basin is skipped. All the sub-basins are written, in the order of the gpkg, without
#             padding rows, and the extended grid with the fields of Nico's grid plus
#             "origen" (Nico/nueva = new; see write_grid). As the grid changes origin, 02_TotalRunoffNC.R builds the
#             runoff grid from the mapping itself (bug #15).
#
# With EXPORT_DIR set it does not write into 07_mizuRoute: it leaves in EXPORT_DIR/<b>/ the
# original and the new mapping, Nico's grid and the extended one, the intersections and the
# sub-basins with their status, weights before and after and river reach (to check them in QGIS or R).
#
# Backup: the originals are in Kathy/; in addition, the mappings and grids from before the
# correction are in _backup/mizuroute_{mapping,grid}_pre_fix_*.tar.gz.
# Report: Reports/<YYYYMMDD>_mizuroute/{summary.md, basins.csv}
# Verification: tests/test_routing_balance.R and tests/test_routing_tracer.R.
#
# Usage (from the root; needs Kathy/ and sf, on the Mac only):
#   Rscript Scripts/fix_mizuroute.R [BNA ...]              (default: the 120)
#   STEPS=mapping Rscript Scripts/fix_mizuroute.R 4703002
#   EXPORT_DIR=mapping_comparison Rscript Scripts/fix_mizuroute.R
# ============================================================

suppressPackageStartupMessages({ library(sf); library(ncdf4); library(readxl); library(lubridate) })
sf_use_s2(FALSE)

root <- Sys.getenv("ROOT_DIR", unset = normalizePath(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])), "..")))
args <- commandArgs(trailingOnly = TRUE)
basins <- if (length(args)) args else {
  b <- trimws(readLines(file.path(root, "Scripts/hpc/basin_list_120.txt"))); b[nzchar(b) & !startsWith(b, "#")]
}
steps <- strsplit(Sys.getenv("STEPS", "static,mapping"), ",")[[1]]
if (!all(steps %in% c("static", "mapping"))) stop("Valid STEPS: static, mapping")
export_dir <- Sys.getenv("EXPORT_DIR")
if (nzchar(export_dir)) steps <- "mapping"
ctl_root <- Sys.getenv("MR_CONTROL_ROOT", unset = "/home/ruiwang/Tesis")
kathy_vic <- file.path(root, "Kathy/VIC"); kathy_mr <- file.path(root, "Kathy/mizuRoute")
RES <- 0.05
TAG <- "fix_mizuroute.R"

# ------------------------------------------------------------
# Step static
# ------------------------------------------------------------
df_periods <- if ("static" %in% steps) read_excel(file.path(root, "Basin_dates_to_run_v1.xlsx")) else NULL

parse_period_date <- function(x) {
  x <- x[1]
  if (inherits(x, "Date")) return(as.Date(x))
  if (inherits(x, "POSIXct") || inherits(x, "POSIXt")) return(as.Date(x))
  if (is.numeric(x)) {
    if (x > 30000) return(as.Date(x, origin = "1899-12-30"))
    if (x >= 1900 && x <= 2100) return(as.Date(sprintf("%04d-01-01", as.integer(x))))
  }
  x_chr <- trimws(as.character(x))
  if (grepl("^\\d{4}$", x_chr)) return(as.Date(paste0(x_chr, "-01-01")))
  parsed <- suppressWarnings(parse_date_time(x_chr, orders = c("ymd", "dmy", "mdy", "ymd HMS", "dmy HMS", "mdy HMS", "ymd HM", "dmy HM", "mdy HM")))
  if (is.na(parsed)) stop("Could not parse the date: ", x_chr)
  as.Date(parsed)
}

set_tag_value <- function(line, tag, new_value, comment = NULL) {
  if (!startsWith(trimws(line), tag)) return(line)
  if (is.null(comment)) {
    comment <- ""
    if (grepl("!", line, fixed = TRUE)) comment <- paste0("!", paste(strsplit(line, "!", fixed = TRUE)[[1]][-1], collapse = "!"))
  }
  if (nzchar(comment)) paste0(sprintf("%-24s%-45s", tag, new_value), " ", comment) else paste0(tag, new_value)
}

transform_distr_control <- function(lines, b, sim_start, sim_end) {
  dirs <- paste0(file.path(ctl_root, "07_mizuRoute", c("mR_nc_inputs", "VIC_totalRunoff", "mR_routedSF"), b), "/")
  out <- character(0)
  for (ln in lines) {
    is_route_opt <- startsWith(trimws(ln), "<route_opt>")
    ln <- set_tag_value(ln, "<ancil_dir>", dirs[1])
    ln <- set_tag_value(ln, "<input_dir>", dirs[2])
    ln <- set_tag_value(ln, "<output_dir>", dirs[3])
    ln <- set_tag_value(ln, "<sim_start>", sim_start)
    ln <- set_tag_value(ln, "<sim_end>", sim_end)
    ln <- set_tag_value(ln, "<restart_write>", "never")
    ln <- set_tag_value(ln, "<fname_qsim>", paste0("totalRunoff_", b, ".nc"))
    ln <- set_tag_value(ln, "<dt_qsim>", "10800")
    ln <- set_tag_value(ln, "<param_nml>", "distr_param.default")
    ln <- set_tag_value(ln, "<newFileFrequency>", "annual")
    if (is_route_opt) {
      out <- c(out, "! ****************************************************************************************************************************",
               "! ROUTE options", "! -------------------------",
               "<doesAccumRunoff>       0                                          !1 does 0 does not")
      # The comment written into the control stays as it is (Spanish, "channel routing"): the controls of
      # the project and of example/expected carry it, and they are compared by md5.
      ln <- set_tag_value(ln, "<route_opt>", "5", "! ruteo en cauce: 1=IRF 2=KWT 3=KW 4=MC 5=DW (read_control.f90:168)")
    }
    out <- c(out, ln)
  }
  out
}

make_static <- function(b, out_dir) {
  gis_dir <- file.path(kathy_mr, "mR_GIS_inputs", b); nc_dir <- file.path(kathy_mr, "mR_nc_inputs", b)
  raw_control <- file.path(kathy_vic, b, paste0(b, "_distr.control"))
  for (p in c(gis_dir, nc_dir, raw_control)) if (!file.exists(p)) stop("Missing ", p)
  par_src <- file.path(nc_dir, paste0("distr", b, "_param.default"))
  if (!file.exists(par_src)) stop("Missing ", par_src)
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)
  if (!all(file.copy(c(list.files(gis_dir, full.names = TRUE), list.files(nc_dir, full.names = TRUE)), out_dir, overwrite = TRUE, copy.date = TRUE)))
    stop("Could not copy the Kathy inputs of ", b)
  file.copy(par_src, file.path(out_dir, "distr_param.default"), overwrite = TRUE, copy.date = TRUE)
  row_b <- df_periods[as.character(df_periods$BNA) == b, ]
  if (nrow(row_b) != 1) stop("There is no single row in Basin_dates_to_run_v1.xlsx for ", b)
  sim_start <- sprintf("%04d-04-01 01:00:00", year(parse_period_date(row_b$ti_mod)))
  sim_end <- sprintf("%04d-03-31 21:00:00", year(parse_period_date(row_b$tf_mod)))
  ctl <- transform_distr_control(readLines(raw_control, warn = FALSE), b, sim_start, sim_end)
  txt <- paste(ctl, collapse = "\n")
  not_found <- c(paste0("totalRunoff_", b, ".nc"), "distr_param.default", "10800", "never", sim_start, sim_end)
  not_found <- not_found[!vapply(not_found, grepl, TRUE, txt, fixed = TRUE)]
  if (length(not_found)) stop("The control of ", b, " was not transformed correctly, missing: ", paste(not_found, collapse = ", "))
  if (!grepl("^<route_opt>\\s*5\\b", grep("^<route_opt>", trimws(ctl), value = TRUE))) stop("<route_opt> did not end up as 5 in ", b)
  writeLines(ctl, file.path(out_dir, paste0(b, "_distr.control")))
}

# ------------------------------------------------------------
# Step mapping
# ------------------------------------------------------------
read_mapping <- function(f) {
  n <- nc_open(f); on.exit(nc_close(n))
  list(polyid = as.integer(ncvar_get(n, "polyid")), overlaps = as.integer(ncvar_get(n, "overlaps")),
       data = data.frame(intersector = as.integer(ncvar_get(n, "intersector")), weight = as.numeric(ncvar_get(n, "weight")),
                         regridweight = as.numeric(ncvar_get(n, "regridweight")), IDmask = as.integer(ncvar_get(n, "IDmask")),
                         i_index = as.integer(ncvar_get(n, "i_index")), j_index = as.integer(ncvar_get(n, "j_index")),
                         latitude = as.numeric(ncvar_get(n, "latitude")), longitude = as.numeric(ncvar_get(n, "longitude"))),
       history = ncatt_get(n, 0, "history")$value)
}

write_mapping <- function(f, polyid, overlaps, d, history) {
  dp <- ncdim_def("polyid", "", vals = polyid, longname = "ID of polygon")
  dd <- ncdim_def("data", "", vals = seq_len(nrow(d)), create_dimvar = FALSE)
  lab <- c(intersector = "ID of the polygon that intersetcs polyid",
           weight = "fraction of polygon(polyid) intersected by polygon identified by poly2",
           regridweight = "fraction of intersecting polyid(overlapper) intersected by polygon(polyid)",
           IDmask = "Polygon ID (polyid) associated with each record",
           i_index = "Index in the x dimension of the raster grid (west to east, starting with 1)",
           j_index = "Index in the y dimension of the raster grid (north to south, starting with 1)",
           latitude = "Centroid latitude of intersecting polygon in degrees north in WGS84 EPSG:4326",
           longitude = "Centroid longitude of intersecting polygon in degrees east in WGS84 EPSG:4326")
  prec <- c(intersector = "integer", weight = "double", regridweight = "double", IDmask = "integer",
            i_index = "integer", j_index = "integer", latitude = "double", longitude = "double")
  units <- c(latitude = "degrees north", longitude = "degrees east")
  vars <- c(list(ncvar_def("overlaps", "", dp, prec = "integer", longname = "Number of intersecting polygons")),
            lapply(names(lab), function(v) ncvar_def(v, if (v %in% names(units)) units[[v]] else "", dd, prec = prec[[v]], longname = lab[[v]])))
  tmp <- paste0(f, ".tmp")
  n <- nc_create(tmp, vars, force_v4 = TRUE)
  ncvar_put(n, "overlaps", overlaps)
  for (v in names(lab)) ncvar_put(n, v, d[[v]])
  ncatt_put(n, 0, "history", history)
  nc_close(n)
  file.rename(tmp, f)
}

# Extended grid with the fields of Nico's grid (in its CRS, without going through UTM).
# The field "origen" and its values "Nico"/"nueva" (new) stay in Spanish: they are part of the data
# files (07_mizuRoute/mR_nc_inputs/<b>/<b>_grid.gpkg), which make_example.R compares with the example.
write_grid <- function(f, b, cells_ll, ngrid) {
  g <- st_sf(id = as.integer(cells_ll$id), i_index = cells_ll$i_index, j_index = cells_ll$j_index,
             lon_cen = cells_ll$lon, lat_cen = cells_ll$lat, CELLVALUE = ngrid$CELLVALUE[cells_ll$nico],
             origen = ifelse(is.na(cells_ll$nico), "nueva", "Nico"), geom = st_geometry(cells_ll))
  tmp <- sub("[.]gpkg$", "_tmp.gpkg", f); unlink(tmp)
  st_write(g, tmp, layer = paste0(b, "_grid"), quiet = TRUE)
  file.rename(tmp, f)
}

square <- function(lon, lat) st_polygon(list(rbind(c(lon - RES / 2, lat - RES / 2), c(lon + RES / 2, lat - RES / 2),
                                                   c(lon + RES / 2, lat + RES / 2), c(lon - RES / 2, lat + RES / 2),
                                                   c(lon - RES / 2, lat - RES / 2))))

# Files to compare the original and the new mapping by hand
export_mapping <- function(b, d, f_orig, f_new, catch, ngrid, cells_ll, x, old, vic, newd, polyid) {
  o <- file.path(export_dir, b); dir.create(o, recursive = TRUE, showWarnings = FALSE)
  file.copy(f_orig, file.path(o, paste0("mapping_", b, "_original.nc")), overwrite = TRUE)
  file.copy(f_new, file.path(o, paste0("mapping_", b, "_new.nc")), overwrite = TRUE)
  cur <- read_mapping(f_new)$data                                      # the recomputed intersection must be the current mapping
  k_cur <- paste(cur$IDmask, round(cur$longitude, 4), round(cur$latitude, 4)); k_new <- paste(newd$IDmask, newd$longitude, newd$latitude)
  same <- setequal(k_cur, k_new) && max(abs(cur$weight[match(k_new, k_cur)] - newd$weight)) < 1e-12
  vic_key <- paste(round(vic[, 2], 4), round(vic[, 1], 4))
  st_write(ngrid, file.path(o, paste0(b, "_nico_grid.gpkg")), delete_dsn = TRUE, quiet = TRUE)
  g <- st_transform(cells_ll, 4326)
  g$origin <- ifelse(is.na(g$nico), "new", "Nico"); g$has_vic <- paste(g$lon, g$lat) %in% vic_key; g$in_mapping <- g$id %in% x$id
  st_write(g[, c("id", "i_index", "j_index", "lon", "lat", "origin", "has_vic", "in_mapping")],
           file.path(o, paste0(b, "_extended_grid.gpkg")), delete_dsn = TRUE, quiet = TRUE)
  omit <- setdiff(polyid, old$polyid); vac <- old$polyid[old$overlaps == 0]
  x$status <- ifelse(x$HRUid %in% omit, "skipped sub-basin", ifelse(x$HRUid %in% vac, "empty sub-basin",
                     ifelse(is.na(x$nico), "cell outside Nico's grid", "same as original")))
  x$has_vic <- paste(x$lon, x$lat) %in% vic_key
  names(x)[names(x) == "id"] <- "cell_id"; names(x)[names(x) == "a"] <- "area_m2"
  st_write(x[, c("HRUid", "cell_id", "i_index", "j_index", "lon", "lat", "area_m2", "weight", "regridweight", "status", "has_vic")],
           file.path(o, paste0(b, "_intersections.gpkg")), delete_dsn = TRUE, quiet = TRUE)
  od <- old$data[old$data$i_index > 0, ]                               # without padding rows
  s <- catch
  s$status <- ifelse(s$HRUid %in% omit, "skipped", ifelse(s$HRUid %in% vac, "empty", "in mapping"))
  s$cells_before <- as.integer(table(factor(od$IDmask, levels = s$HRUid)))
  s$weight_before <- as.numeric(tapply(c(od$weight, rep(0, nrow(s))), factor(c(od$IDmask, s$HRUid), levels = s$HRUid), sum))
  s$cells_after <- as.integer(table(factor(newd$IDmask, levels = s$HRUid)))
  s$weight_after <- as.numeric(tapply(newd$weight, factor(newd$IDmask, levels = s$HRUid), sum))
  t <- nc_open(file.path(d, paste0("ntopo_", b, ".nc"))); seg_ntopo <- setNames(ncvar_get(t, "hruSegid"), ncvar_get(t, "HRUid")); nc_close(t)
  s$reach_ntopo <- as.integer(seg_ntopo[as.character(s$HRUid)])
  st <- st_read(file.path(d, paste0(b, "_streams.shp")), quiet = TRUE)
  xi <- suppressWarnings(st_intersection(st[, "segId"], s[, "HRUid"]))
  xi <- xi[xi$segId == s$hruSegId[match(xi$HRUid, s$HRUid)], ]          # each reach inside its own sub-basin
  inside <- tapply(as.numeric(st_length(xi)), factor(xi$HRUid, levels = s$HRUid), sum); inside[is.na(inside)] <- 0
  s$reach_inside <- as.numeric(inside) / as.numeric(st_length(st))[match(s$hruSegId, st$segId)]
  st_write(s, file.path(o, paste0(b, "_subbasins.gpkg")), delete_dsn = TRUE, quiet = TRUE)
  cat(sprintf("%-9s EXPORTED | same as the current mapping: %s | skipped %s, empty %s | new intersections %d of %d | gpkg reach = ntopo: %s | reach inside its sub-basin: min %.2f\n",
              b, same, paste(omit, collapse = ","), if (length(vac)) paste(vac, collapse = ",") else "-", sum(x$status != "same as original"), nrow(x),
              all(s$reach_ntopo == s$hruSegId), min(s$reach_inside, na.rm = TRUE)))
}

# Rebuilds the mapping and the grid of basin b in folder d; returns a summary row
rebuild_mapping <- function(b, d) {
  f_orig <- file.path(kathy_mr, "mR_nc_inputs", b, paste0("mapping_", b, ".nc"))
  g_orig <- file.path(kathy_mr, "mR_nc_inputs", b, paste0(b, "_grid.gpkg"))
  old <- read_mapping(f_orig)
  ngrid <- st_zm(st_read(g_orig, quiet = TRUE))                        # POLYGON Z with z = 0
  catch <- st_read(file.path(d, paste0(b, "_catchments.gpkg")), quiet = TRUE)
  summary_row <- function(status, ...) data.frame(basin = b, status = status, ...)

  # Nico's lattice: lon = lon0 + (i - 1) RES, lat = lat0 - (j - 1) RES
  lon0 <- round(ngrid$lon_cen - (ngrid$i_index - 1) * RES, 4); lat0 <- round(ngrid$lat_cen + (ngrid$j_index - 1) * RES, 4)
  if (diff(range(lon0)) > 1e-4 || diff(range(lat0)) > 1e-4) return(summary_row("SKIPPED: Nico's grid is not regular"))
  lon0 <- lon0[1]; lat0 <- lat0[1]

  # Cells: Nico's grid + VIC cells + the whole rectangle of the sub-basins
  vic <- t(vapply(list.files(file.path(root, "02_SoilFiles", b), "^SoilFile_", full.names = TRUE),
                  function(x) scan(x, nmax = 4, quiet = TRUE)[3:4], numeric(2)))
  bb <- st_bbox(st_transform(catch, 4326))
  k_of <- function(x, x0, s) round(s * (x - x0) / RES)                  # k = i - 1 (s = 1) or j - 1 (s = -1)
  ki <- c(k_of(ngrid$lon_cen, lon0, 1), k_of(vic[, 2], lon0, 1), floor((bb$xmin - lon0) / RES + 0.5), ceiling((bb$xmax - lon0) / RES - 0.5))
  kj <- c(k_of(ngrid$lat_cen, lat0, -1), k_of(vic[, 1], lat0, -1), floor((lat0 - bb$ymax) / RES + 0.5), ceiling((lat0 - bb$ymin) / RES - 0.5))
  gi <- seq(min(ki), max(ki)); gj <- seq(min(kj), max(kj))
  cells <- expand.grid(ki = gi, kj = gj)
  cells$lon <- round(lon0 + cells$ki * RES, 4); cells$lat <- round(lat0 - cells$kj * RES, 4)
  cells$i_index <- as.integer(cells$ki - min(gi) + 1); cells$j_index <- as.integer(cells$kj - min(gj) + 1)
  cells$nico <- match(paste(cells$lon, cells$lat), paste(round(ngrid$lon_cen, 4), round(ngrid$lat_cen, 4)))
  cells$id <- ifelse(is.na(cells$nico), NA_integer_, ngrid$id[cells$nico])
  cells$id[is.na(cells$id)] <- max(ngrid$id) + seq_len(sum(is.na(cells$id)))
  geom <- lapply(seq_len(nrow(cells)), function(k) if (!is.na(cells$nico[k])) st_geometry(ngrid)[[cells$nico[k]]] else square(cells$lon[k], cells$lat[k]))
  cells_ll <- st_sf(cells, geometry = st_sfc(geom, crs = st_crs(ngrid)))
  cells <- st_transform(cells_ll, st_crs(catch))

  x <- suppressWarnings(st_intersection(catch[, "HRUid"], cells[, c("id", "i_index", "j_index", "lon", "lat", "nico")]))
  x$a <- as.numeric(st_area(x))
  x <- x[x$a > 0, ]
  x$weight <- x$a / setNames(as.numeric(st_area(catch)), catch$HRUid)[as.character(x$HRUid)]
  x$regridweight <- x$a / setNames(as.numeric(st_area(cells)), cells$id)[as.character(x$id)]

  # Check against the original mapping (without padding rows), on Nico's grid
  od <- old$data[old$data$weight > 0 & old$data$i_index > 0, ]
  od <- od[od$IDmask %in% old$polyid[old$overlaps > 0], ]
  k_old <- paste(od$IDmask, round(od$longitude, 4), round(od$latitude, 4))
  xs <- x[!is.na(x$nico) & x$HRUid %in% od$IDmask, ]
  k_new <- paste(xs$HRUid, xs$lon, xs$lat)
  m <- match(k_old, k_new)
  dw <- if (anyNA(m)) Inf else max(abs(od$weight - xs$weight[m]), abs(od$regridweight - xs$regridweight[m]))
  only_new <- setdiff(k_new, k_old)
  if (anyNA(m) || dw > 1e-6 || length(only_new) > 0 || any(od$intersector != xs$id[m]))
    return(summary_row(sprintf("SKIPPED: the intersection does not reproduce the original mapping (missing pairs %d, new %d, max|weight diff| %.1e)", sum(is.na(m)), length(only_new), dw)))

  # New mapping: sub-basins in the order of the gpkg, without padding rows
  x <- x[order(match(x$HRUid, catch$HRUid), x$j_index, x$i_index), ]
  newd <- data.frame(intersector = as.integer(x$id), weight = x$weight, regridweight = x$regridweight, IDmask = as.integer(x$HRUid),
                     i_index = x$i_index, j_index = x$j_index, latitude = x$lat, longitude = x$lon)
  polyid <- as.integer(catch$HRUid)
  overlaps <- as.integer(table(factor(newd$IDmask, levels = polyid)))
  if (any(overlaps == 0)) return(summary_row(paste("SKIPPED: sub-basins without cells:", paste(polyid[overlaps == 0], collapse = ","))))
  f <- file.path(d, paste0("mapping_", b, ".nc"))
  if (nzchar(export_dir)) { export_mapping(b, d, f_orig, f, catch, ngrid, cells_ll, x, old, vic, newd, polyid); return(summary_row("EXPORTED")) }
  # Mappings written before the translation say "reconstruido por fix_mizuroute.R" (Spanish): checks of this
  # attribute look for "fix_mizuroute" only.
  write_mapping(f, polyid, overlaps, newd,
                paste0(old$history, "; 2026-10-28: rebuilt by ", TAG, " (sub-basin skipped by poly2poly.py, extended grid, no padding rows)"))
  write_grid(file.path(d, paste0(b, "_grid.gpkg")), b, cells_ll, ngrid)

  a <- setNames(as.numeric(catch$area), catch$HRUid)
  vic_key <- paste(round(vic[, 2], 4), round(vic[, 1], 4))
  routed_old <- unique(paste(round(od$longitude, 4), round(od$latitude, 4)))
  routed_new <- unique(paste(newd$longitude, newd$latitude))
  zero_old <- old$polyid[old$overlaps == 0]
  summary_row("OK", subbasins = length(polyid), subbasins_original_mapping = length(old$polyid), skipped = paste(setdiff(polyid, old$polyid), collapse = ","),
       empty = paste(zero_old, collapse = ","), pct_area_no_runoff_before = round(100 * sum(a[as.character(c(setdiff(polyid, old$polyid), zero_old))]) / sum(a), 2),
       vic_cells_unrouted_before = sum(!vic_key %in% routed_old), vic_cells_unrouted_after = sum(!vic_key %in% routed_new),
       mapping_cells_without_vic = sum(!routed_new %in% vic_key), grid_cells = nrow(cells), grid_cells_new = sum(is.na(cells$nico)),
       max_weight_diff = signif(dw, 2))
}

# ------------------------------------------------------------
# Basins
# ------------------------------------------------------------
cat("fix_mizuroute.R | steps:", paste(steps, collapse = ", "), "| basins:", length(basins), if (nzchar(export_dir)) paste("| EXPORT_DIR =", export_dir) else "", "\n")
res <- list()
for (b in basins) {
  d <- file.path(root, "07_mizuRoute/mR_nc_inputs", b)
  r <- tryCatch({
    if ("static" %in% steps) {
      tmp <- paste0(d, ".tmp"); unlink(tmp, recursive = TRUE)
      make_static(b, tmp)
      r <- if ("mapping" %in% steps) rebuild_mapping(b, tmp) else data.frame(basin = b, status = "OK")
      if (!startsWith(r$status, "OK")) stop(r$status)
      old_d <- paste0(d, ".old"); unlink(old_d, recursive = TRUE)
      if (dir.exists(d)) file.rename(d, old_d)
      file.rename(tmp, d); unlink(old_d, recursive = TRUE)
      r
    } else rebuild_mapping(b, d)
  }, error = function(e) data.frame(basin = b, status = paste("FAILED:", conditionMessage(e))))
  cat(sprintf("%-9s %s\n", b, r$status))
  res[[b]] <- r
}
R <- do.call(rbind, lapply(res, function(r) { for (k in setdiff(unique(unlist(lapply(res, names))), names(r))) r[[k]] <- NA; r }))
if (!nzchar(export_dir)) {
  out <- file.path(root, "Reports", paste0(format(Sys.Date(), "%Y%m%d"), "_mizuroute")); dir.create(out, recursive = TRUE, showWarnings = FALSE)
  write.csv(R, file.path(out, "basins.csv"), row.names = FALSE)
  ok <- startsWith(R$status, "OK")
  txt <- c("# mizuRoute inputs", "",
           sprintf("- Date: %s. Script: `Scripts/fix_mizuroute.R` (md5 %s). Steps: %s. From `Kathy/mizuRoute` and `Kathy/VIC/<b>/<b>_distr.control`.",
                   Sys.Date(), unname(tools::md5sum(file.path(root, "Scripts/fix_mizuroute.R"))), paste(steps, collapse = ", ")),
           sprintf("- Basins: %d; OK: %d; with problems: %d%s.", nrow(R), sum(ok), sum(!ok), if (any(!ok)) paste0(" (", paste(R$basin[!ok], collapse = ", "), ")") else ""))
  if ("mapping" %in% steps && "grid_cells" %in% names(R)) {
    txt <- c(txt,
      sprintf("- Area without runoff with the original mapping (skipped sub-basin + empty ones): median %.1f %%, maximum %.1f %%.", median(R$pct_area_no_runoff_before, na.rm = TRUE), max(R$pct_area_no_runoff_before, na.rm = TRUE)),
      sprintf("- VIC cells not routed: %d before, %d after.", sum(R$vic_cells_unrouted_before, na.rm = TRUE), sum(R$vic_cells_unrouted_after, na.rm = TRUE)),
      sprintf("- Grids: %d cells, %d new (in %d basins). Mapping cells without VIC: %d.", sum(R$grid_cells, na.rm = TRUE), sum(R$grid_cells_new, na.rm = TRUE),
              sum(R$grid_cells_new > 0, na.rm = TRUE), sum(R$mapping_cells_without_vic, na.rm = TRUE)),
      sprintf("- Largest weight difference from the original mapping (intersections on Nico's grid): %.1e.", max(R$max_weight_diff, na.rm = TRUE)))
  }
  txt <- c(txt, "", "Detail per basin in `basins.csv`.")
  writeLines(txt, file.path(out, "summary.md")); cat(txt, sep = "\n")
}
