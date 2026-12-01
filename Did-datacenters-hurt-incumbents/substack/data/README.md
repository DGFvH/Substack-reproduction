# substack/data/: the data policy

Real, open data only. No simulated data ever appears in a post.

- **Every dataset is linked** in `substack/data/MANIFEST.md`: a landing URL, with licence, size, access class and
  storage; for an OPEN dataset also the direct download URL or API endpoint the researcher (or, for an
  analysis request, the analysis agent) actually fetched; for OPEN_REGISTRATION, the endpoint and the
  environment variable that holds the key; for GATED, the request path.
- **Every OPEN dataset is downloaded by code**: `substack/analysis/download_data.R` fetches each OPEN manifest row,
  so the analysis reproduces from a clean clone.
- **`substack/data/open/`** (committed): small files (under 5 MB each) whose licence allows redistribution.
- **`substack/data/cache/`** (gitignored): larger or non-redistributable files; the script fetches them again.
- **`substack/data/uploads/<id>/`** (gitignored): files the operator obtained by hand for a GATED source listed in
  `substack/NEEDED_DATASETS.md`. Never committed.
- **Registration keys**: an `OPEN_REGISTRATION` source is fetched only when its named environment variable is
  set; otherwise the script logs a manual step.
- **Terms of use**: respect every source's terms. No scraping unless `substack/BRIEF.md` §8 explicitly authorises it,
  and then with a rate limit and cache-only storage.

Never stage or commit anything under `substack/data/cache/` or `substack/data/uploads/` (only their `.gitkeep` files are
tracked).
