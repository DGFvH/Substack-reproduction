# substack/analysis/: the analysis contract

Only the `post-analysis` agent writes and runs code here. R is required.

| File | Written by | What it is |
|---|---|---|
| `download_data.R` | analysis | Fetches every OPEN row of `substack/data/MANIFEST.md` into `substack/data/open/` (small, redistributable, committed) or `substack/data/cache/` (gitignored). Keyed sources only when the named environment variable is set. Idempotent; `FORCE=1` re-downloads. |
| `analysis.R` | analysis | Reads the downloaded files; writes `output/numbers.csv`, `output/chart_<n>.png`, `output/chart_<n>.csv` and `sessionInfo.txt`. |
| `NOTES.md` | analysis | Method in at most 200 words, every choice, one robustness check, limitations. |
| `download_log.txt`, `run_log.txt` | analysis | Full console output of `Rscript download_data.R` and `Rscript analysis.R`. |
| `specification.md` | analysis | The pre-registered specification (frozen 2026-11-02; section 9 lists the amendments applied before the 2026 import). |
| `test_2026_path/` | analysis | The code test of the 2026 path (`STAGE=2026 TEST_FIXTURE=2024`): real 2024 results fed through the 2026 readers and output block; its own numbers.csv, charts (banner-labelled "CODE TEST"), logs and fixture files. Nothing in it is a finding or enters `output/` or the post. |
| `sessionInfo.txt` | analysis.R | R version and package versions of the run. |
| `analysis_approved.R`, `download_data_approved.R` | dispatcher | Frozen copies of the approved scripts, made when `/new-post` ends COMPLETE and again after the reviewer approves an analysis request in `/revise-post`. Never edited. |

## numbers.csv

Columns `id,value,unit,description,dataset,script_line`. One row per number the post may use, with a short
snake_case id (for example `index_change_pct_2024`), the unrounded value, its unit, a one-line description, the
manifest id of the dataset, and the line of `analysis.R` that computes it. The post rounds these for reading;
`substack/CLAIMS.md` points to them as `numbers.csv:<id>`.

Stages of this post: `STAGE=dryrun` (default) rebuilds the frozen lists and the 2022 to 2024 dry run (ids `dry_*`);
`STAGE=2026` scores the frozen list on the 2026 results files (ids without the prefix; side files
`estimates_2026.csv`, `defeats_2026.csv`, `units_2026_scored.csv`, `examples_selected.csv`, `states_2026.csv`,
`manifest_rows_2026.md`, `matched_controls_corrected_rule.csv`, `matched_controls_prereg_a2.csv` (the robustness control set),
`dropped_contests_2026.csv`, `download_tests_2026.csv`, `contest_status_2026.csv` (stage 2d: the reporting units of every 2026 contest,
for the step 1 hold-out and its diagnostic variant)). From dispatch 16 (2026-11-04) the dry-run block also runs inside
`STAGE=2026`, so its `dry_` ids stay in numbers.csv; the frozen files in `substack/data/open/` are rewritten only by `STAGE=dryrun`.

## Charts

One to three ggplot2 charts (the cap is in `substack/STATUS.md`), each saved as `output/chart_<n>.png` with its plotted
data in `output/chart_<n>.csv`: large text, at most five series, direct labels instead of legends where
possible, a title that states the takeaway, axes labelled with units, a source line at the bottom, honest
baselines, no dual axes without reason, readable on a phone.

## Rules

- No simulated data. If data cannot be fetched, the agent reports it and stops.
- One robustness check a reader would ask for, with its numbers in `numbers.csv`.
- Descriptive results stay descriptive. A design that supports a causal reading (for example a
  difference-in-differences) states its identifying assumption and shows a pre-trend or placebo check.
- Run both scripts from the repository root, with every path in the R code written from there (`substack/...`; the
  root `data/` and `analysis/` belong to the paper pipeline):
  `Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1` and
  `Rscript substack/analysis/analysis.R > substack/analysis/run_log.txt 2>&1`. Install R with `bash substack/scripts/install_r.sh`.
