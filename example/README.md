# Reproducible example: corrections of the mizuRoute and VIC inputs

The originals of the research group (`Kathy/`) are not in the repository. This folder holds those of **one basin**
(4703002), so that anyone can run the corrections of the inputs with the same scripts of the project (`Scripts/`) and
check that they get the same as we did.

## How to run it

Requirements: R ≥ 4.1 with `sf`, `ncdf4`, `readxl` and `lubridate`. From the repository root:

```bash
Rscript example/run_example.R
```

It takes less than a minute. The script:

1. Builds `example/output/` as a miniature project root, with the data of `example/data/` and a copy of the scripts
   of `Scripts/` that are used.
2. Checks that the data are identical to the originals (md5).
3. Runs each correction as it is run in the full project.
4. Compares each result with `example/expected/` and ends with `RESULT: PASS` if everything matches.

It leaves the detail in `example/output/verification.md` and the log of each step in `example/output/logs/`.

## What is corrected

| Step | Script | What it corrects | Example data |
|---|---|---|---|
| 1 | `fix_mizuroute.R` (step `static`) | The mizuRoute control: diffusive wave routing (`<route_opt>` 5), 3-h step, dates of the simulation period, no restart files. | basin 4703002 |
| 1 | `fix_mizuroute.R` (step `mapping`) | The cell → sub-basin mapping of `poly2poly.py`: it lacked the first sub-basin of the gpkg and the grid did not cover all the cells. The intersection is redone with the extended grid. | basin 4703002 (323 sub-basins; sub-basin 1 was missing, 0.28 % of the area; 14 new cells in the grid) |
| 2 | `fix_veglib.R` | `rarc` and `rmin` of the vegetation library: those of the forests came calibrated with swapped bounds (`rarc` 50-350 s/m). The values of the NLDAS library of UW-Hydro (UMD classes) are used in the equivalent IGBP class (table in `veglib_defaults.R`); only those two columns change. | the group's `VegLib.txt` of basin 4703002 (the grassland changes: `rmin` 110 → 50) |

The header of each script explains the root cause, the criterion and the sources.

## Data (`data/`)

`data/FILES.csv` gives, for each file, its path in the project, its md5 and its size. All the files are the group's
originals untouched, except:

- the soil files (`02_SoilFiles/`), which `SoilFiles.R` builds from `Kathy/VIC/<b>/02_SoilFiles/SoilFile.RData`
  (`fix_mizuroute.R` only reads the coordinates of the cells);
- `Basin_dates_to_run_v1.xlsx`, the spreadsheet of periods of the project (the dates of the mizuRoute control come
  from it).

`Scripts/make_example.R` builds this folder from the originals. It also checks that the results of the example are
identical to those of the full project: control, mapping, grid and VegLib (`Reports/<date>_example/`).

## Expected results (`expected/`)

- The mizuRoute control, and the mapping and the grid dumped to CSV (the bytes of a netCDF or a gpkg depend on the
  version of the libraries).
- The corrected VegLib of 4703002 and the md5 of the text files (`MD5SUMS`).
- The tables and summaries of the reports of each script.
- `ENVIRONMENT.txt`: the machine, the versions of R, of the packages and of GEOS/GDAL/netCDF, and the md5 of the
  scripts it was generated with. If a script changed afterwards, `run_example.R` says so.

The text files are compared by md5; the mapping and the grid with a relative tolerance of 1e-9; the tables with a
relative tolerance of 1e-6.

## Limitations

- The expected results were generated on macOS. On Linux they should match. Windows is not tested: the repository must
  be downloaded without converting the line endings (`.gitattributes` asks for it).
- The example does not run VIC or mizuRoute. The routing with the new mapping is tested by
  `Scripts/tests/test_routing_balance.R` and `Scripts/tests/test_routing_tracer.R`, and the whole pipeline by
  `example_calibration/`.
