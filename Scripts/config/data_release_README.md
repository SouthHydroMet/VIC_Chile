# VIC_Chile — input data of the calibration pipeline (120 basins)

Data used to calibrate VIC 4.1.2.g.mod + mizuRoute in 120 Chilean basins (phase 2 of the thesis: genetic algorithm,
21 parameters, four objective functions). The code is the VIC_Chile repository; these archives hold the data it reads.
Each archive contains its folders with the layout the pipeline expects, so it is extracted into the root of the
repository (or any folder used as `ROOT_DIR`):

```bash
tar xzf inputs_vic.tar.gz -C <repository root>
shasum -a 1 -c MANIFEST_inputs_vic.sha1          # from the repository root (sha1sum -c on Linux)
```

Check the archives themselves after downloading them: `shasum -a 256 -c SHA256SUMS` (`sha256sum -c SHA256SUMS` on
Linux). The forcings come one archive per basin, each holding the folder `<basin>/`:

```bash
mkdir -p <repository root>/01_Forcings_VIC
tar xzf forcings/4703002.tar.gz -C <repository root>/01_Forcings_VIC
cd <repository root>/01_Forcings_VIC && grep ' 4703002/' <download folder>/forcings/MD5SUMS | md5sum -c --quiet
```

## Contents

| Archive | Folders | What it is |
|---|---|---|
| `forcings/<basin>.tar.gz` (120) | `01_Forcings_VIC/<basin>/` once extracted into `01_Forcings_VIC/` | VIC forcings, one ASCII file per cell, 3-h records 1981-01-01 01:00 to 2021-12-30 22:00 (UTC−4), 7 columns: PREC, AIR_TEMP, QAIR, PRESSURE, SHORTWAVE, LONGWAVE, WIND. Built from the hourly product of CR2MET v2.5 and ERA5 at 0.05° (`forcings/README.txt`). Check with `md5sum -c MD5SUMS` from `01_Forcings_VIC/` |
| `inputs_vic.tar.gz` | `02_SoilFiles/`, `03_VegParams/`, `Snowbands_CL_5bands_v2.txt`, `Basin_dates_to_run_v1.xlsx`, `Basin_dates_to_run_v2.xlsx` | Soil file of each cell, vegetation parameters and the vegetation library of each basin, elevation bands, and the simulation, calibration and evaluation periods of each basin (v2 is the one of phase 2) |
| `inputs_mizuroute.tar.gz` | `07_mizuRoute/mR_nc_inputs/<basin>/` | mizuRoute control file, parameters (`distr_param.default`), river network (`ntopo_<basin>.nc`), corrected runoff mapping (`mapping_<basin>.nc`) and grid (`<basin>_grid.gpkg`), and the GIS layers of sub-basins and streams |
| `observations_basin.tar.gz` | `08_Calibration/common/<basin>/`, `Q_disponibilidad_WY_120cuencas.csv` | Per basin: daily observed streamflow (`obs_basin_daily_<basin>.csv`, m³/s), MOD16 ET by pixel in 8-day windows (`et_pixel_8day_<basin>.csv`), daily satellite observations by pixel (`rs_pixel_daily_<basin>.csv.gz`: fSCA, ET, SM, LST_MOD, LST_MYD, LST, ET_GLEAM), the pixel list with its fraction of the basin, PC1 (spatial map of INFILT) and depth to bedrock (spatial map of DEPTH_3). Plus the share of days with observed Q in each water year |
| `observations_raw.tar.gz` | `08_Calibration/data/`, `fracs_as_dataframes/<basin>.RData` | The sources of the files above: CAMELS-CL daily streamflow of all basins (`q_m3s_day.csv`), the satellite series of every pixel (`RS_pixel_ID_<id>.RData`) and the pixel fractions of each basin. `Scripts/RS_Obs.R` rebuilds `08_Calibration/common/` from them |

`release_report.txt` records when and how the archives were built (file counts, sizes, the md5 of the script).

## Corrections already applied to these data

The original inputs of the research group were audited and corrected by versioned scripts of the repository (each
one documents its criterion and leaves a report):

- **mizuRoute** (`Scripts/fix_mizuroute.R`): the mapping files of `poly2poly.py` left out the first sub-basin of every
  basin, left some sub-basins empty and carried padding rows that mizuRoute removes wrongly; the grid did not cover 20
  cells. All 120 mappings and grids were rebuilt (weights validated against the originals, |difference| < 1e-7), so
  every VIC cell is routed. Control files: diffusive-wave routing (`route_opt 5`), 3-h runoff (`dt_qsim 10800`).
  The pipeline builds the runoff grid from the mapping itself (mizuRoute reads cells by position, not by coordinates).
- **Vegetation library** (`Scripts/fix_veglib.R`): `rarc`/`rmin` of the IGBP classes set to the NLDAS defaults of the
  UW-Hydro library; the group's values underestimated forest ET. Only those two columns changed.
- **Soil files**: elevation of the 20 aggregated cells (GRID 38477–38516) in 7 basins.
- **Forcings**: new forcings for the 120 basins built from CR2MET v2.5 and ERA5 (the group's forcings are not used).

## Known limitations (not corrected)

- mizuRoute hillslope routing keeps its defaults (gamma, `fshape` 2.5, `tscale` 1 day): the simulated hydrograph
  lags the observed one by 1–3 days in most basins.
- 66 basins have river reaches with slope 0 (mizuRoute raises them to 1e-6).
- 2410 of the 7035 basin cells have no elevation bands; `avg_T` is 10 °C in every soil file.
- The 11 aggregated cells (GRID 38477–38516) copy the soil and vegetation of a neighbouring cell.
- MOD16 ET in `RS_pixel_ID_*` and `et_pixel_8day_*` is the total of the 8-day window divided by 8.
- Observed Q is missing in water year 2018 (second evaluation period) in 16 basins, and MOD16 ET covers only part of
  25 basins.
