# Did datacenters hurt incumbents? Reproduction

Code and data behind the Substack post "Did datacenters hurt incumbents? Preliminary evidence says no" (November 2026).
The post compares the change in the incumbent's vote share in seats that got a new large datacenter with matched
seats that did not, in the election of 3 November 2026. The design was pre-registered before that election
(`substack/analysis/specification.md`).

## Run

Clone the repository (the steps use git, so a ZIP download will not work) and run these commands from this folder, in
this order. In RStudio, open `Did-datacenters-hurt-incumbents.Rproj` (it sets the working directory to this folder) and
run them from the Terminal tab.

```
R14_REREAD=NONE TEST_2026=0 R12=0 R6_STEPS=none R5_STEPS=none Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1
git checkout -- substack
git clean -fd substack/analysis substack/data/open substack/data/uploads substack/data/operator_drop
git clean -fdX substack/data/cache/feeds_2026
Rscript -e 'x <- strsplit(grep("^[|] substack/data/cache/", readLines("substack/data/SNAPSHOT.md"), value = TRUE), " *[|] *"); for (r in x) Sys.setFileTime(r[2], as.POSIXct(r[9], tz = "UTC"))'
STAGE=2026 Rscript substack/analysis/analysis.R > substack/analysis/run_log.txt 2>&1
```

- The first line downloads the stable archives into `substack/data/cache/`: Census TIGER boundaries and ACS tables,
  about 0.75 GB. Its five settings stop it from reading the 2026 results sources again; the 2026 files the post used
  are in this repository instead (see Snapshot below).
- The git lines put back the committed files that the download run changed and remove the files it added. The
  `Rscript -e` line gives the snapshot files the modification times the final run saw, which `analysis.R` reads.
  `substack/data/SNAPSHOT.md` explains each line.
- `analysis.R` with `STAGE=2026` writes `substack/analysis/output/numbers.csv` and the charts. The final run wrote
  2,643 numbers in 6.2 minutes; in a fresh clone the run took about 12 minutes. Without `STAGE=2026` it runs only the
  pre-registered dry run on the 2022 and 2024 elections, and it rewrites the frozen lists in `substack/data/open/`.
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
| `substack/data/cache/`, `substack/data/SNAPSHOT.md` | The snapshot: 151 files the final run read that a new download cannot give back unchanged, and a list of them with source, time, size and SHA-256 |

## Snapshot

The 2026 results feeds and pages were read between 4 and 28 November 2026, and states have since updated or certified
their counts. So that the post's numbers reproduce exactly, the cache files the final run read that a new download
cannot give back unchanged are in this repository, at the paths the scripts expect (151 files, 179 MB). Most are 2026
results feeds, county files and Wikipedia pages. Two groups are of another kind:

- 43 tables built from the MEDSL and VEST precinct files on Harvard Dataverse (MEDSL CC0 1.0, VEST CC BY 4.0).
  Dataverse answered the download script with a challenge on 12 November 2026, and the script does not ask it again,
  so it no longer downloads those files (4.5 GB).
- `derived/district_county.rds`, built by an earlier version of `analysis.R` on 2 November 2026. Built again today it
  differs for Minnesota's lower-house districts, and 170 of the 2,643 numbers change, none of them in a chart. The
  stored copy is kept so the post's numbers reproduce.

Checked on 1 December 2026 in a fresh clone, with the Census archives in place of the first command: the run gave the
same 2,643 numbers and byte-identical charts and tables. One description in `numbers.csv` differs, because it names a
commit of the original project that is not in this repository.

## Not included

- The rest of `substack/data/cache/`: the Census archives, which the first command downloads; the Dataverse precinct
  files; and files that `analysis.R` rebuilds or does not read. `substack/analysis/download_logs/` and
  `substack/analysis/output/feeds_2026_log.csv` record each download.
- Gated datasets: never downloaded; `substack/data/MANIFEST.md` gives the request path for each.
