# Did datacenters hurt incumbents? Reproduction

Code and data behind the Substack post "Did datacenters hurt incumbents? Preliminary evidence says no" (November 2026).
The post compares the change in the incumbent's vote share in seats that got a new large datacenter with matched
seats that did not, in the election of 3 November 2026. The design was pre-registered before that election
(`substack/analysis/specification.md`).

## Run

Run both scripts from this folder, in this order. In RStudio, open `Did-datacenters-hurt-incumbents.Rproj` (it sets the working
directory to this folder) and run them from the Terminal tab.

```
Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1
STAGE=2026 Rscript substack/analysis/analysis.R > substack/analysis/run_log.txt 2>&1
```

- `download_data.R` downloads every open dataset listed in `substack/data/MANIFEST.md` into `substack/data/cache/`
  (about 6.6 GB, not in this repository). It skips files already present (`FORCE=1` downloads them again). Datasets
  that need a free Census key are downloaded only when `CENSUS_API_KEY` is set; otherwise they are skipped and logged.
- `analysis.R` with `STAGE=2026` writes `substack/analysis/output/numbers.csv` and the charts. The last run took 6.2
  minutes and wrote 2,643 numbers. Without `STAGE=2026` it runs only the pre-registered dry run on the 2022 and 2024
  elections, and it rewrites the frozen lists in `substack/data/open/`.
- The scripts keep the paths of the project they were written in (`substack/...`), so run them from this folder.

Packages:

```r
install.packages(c("data.table", "sf", "ggplot2", "jsonlite", "httr2", "curl", "readxl", "stringr",
                   "xml2", "pdftools", "digest", "patchwork", "svglite", "scales", "sandwich"))
```

The last run used R 4.3.3 on Ubuntu 24.04; `substack/analysis/sessionInfo.txt` lists the package versions. On Linux,
`sf` and `pdftools` need the GDAL, GEOS, PROJ and poppler system libraries.

## Contents

| Path | What it is |
|---|---|
| `substack/analysis/analysis.R`, `download_data.R` | The scripts that produced the post, unchanged (the approved versions of 30 November 2026) |
| `substack/analysis/output/` | `numbers.csv` (every number, with the line of `analysis.R` that computes it), the charts `chart_1` to `chart_4` (PNG, SVG and the plotted data as CSV) and side tables |
| `substack/analysis/specification.md` | The pre-registered design (frozen 2 November 2026; section 9 lists the amendments made before any 2026 result was read) |
| `substack/analysis/NOTES.md` | Every analysis choice and change, round by round |
| `substack/analysis/run_log.txt`, `download_log.txt`, `download_logs/`, `sessionInfo.txt` | Console output of the last runs, the download logs, R and package versions |
| `substack/data/MANIFEST.md` | One row per dataset: landing page, download URL, licence, size and where the file is stored |
| `substack/data/open/` | Small open files, among them the frozen treatment list, site register and matched controls |
| `substack/data/operator_drop/`, `substack/data/uploads/` | 2026 results files saved by hand in a browser where the code could not download them (official state and county files, Wikipedia tables, the OpenElections file), with notes on when and where each was saved; `uploads/` holds the copies the code reads |

## Not included

- `substack/data/cache/`: too large for GitHub; `download_data.R` downloads it again. Part of it is live 2026 results
  pages and feeds, read between 4 and 28 November 2026. States have since updated or certified their counts, so a new
  download can give slightly different numbers than the post. `substack/analysis/download_logs/` and
  `substack/analysis/output/feeds_2026_log.csv` record each download.
- Gated datasets: never downloaded; `substack/data/MANIFEST.md` gives the request path for each.
