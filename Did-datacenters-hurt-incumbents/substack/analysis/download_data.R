#!/usr/bin/env Rscript
# substack/analysis/download_data.R
# Fetches every OPEN row of substack/data/MANIFEST.md into substack/data/open/ (small,
# redistributable, committed) or substack/data/cache/ (gitignored). OPEN_REGISTRATION rows
# (D17) are fetched only when CENSUS_API_KEY is set. GATED rows (D03, D14) are never
# fetched. Run from the repository root:
#   Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1
# Idempotent: a file already present is skipped unless FORCE=1.
# DRYRUN_TEST=1 (default) also tests a plain download of each treated state's official
# 2024 results file (review_research_v1.md finding 13); results go to
# substack/analysis/output/download_tests.csv and the log.
# Stage 2 (2026-11-03): D11 is re-fetched while it is the pre-election placeholder; the 2026 MN and AL files are
# fetched only from a URL in substack/data/uploads/D19/README.txt or D20/README.txt; D23 (SC 2024 Clarity export)
# is a converter test fixture. Stage 2b (2026-11-04, operator override of the import step): D24 fetches the Minnesota
# SOS 2026 election results media files (documented downloads); TEST_2026 (default on) re-tests the official 2026
# results pages of the other treated states and writes substack/analysis/output/download_tests_2026.csv (pages only,
# nothing stored as data). Stage 2c (dispatch 17, 2026-11-04 about 17:00 UTC): D25 to D29 read the public data feeds of
# the official results applications of Georgia, Indiana, Virginia, South Carolina and Iowa (operator authorisation of
# 2026-11-04, substack/BRIEF.md section 8; raw responses in substack/data/cache/feeds_2026/, request log in
# substack/analysis/output/feeds_2026_log.csv), and D11 and D24 are re-fetched when the server's copy is newer.
# Revise round 1 (2026-11-06, substack/post/analysis_requests.md R1 and R2): D38 (the Texas ENR data file, operator
# authorisation of 2026-11-06), D39 (the Arizona Media Export download) and D40 (the New Mexico CSV export at the SOS site's
# current address) are added; the Enhanced Voting data feeds (D25, D27) are re-fetched when the election feed's lastUpdated
# moved; the 2026 download tests re-test MI, NM, OK, PA, WI, NJ, OH, TN, NY and AL at their official pages.
# Revise round 2 (2026-11-06, analysis requests R6 to R10): every reachable source is re-fetched under the same rules (R6);
# the Arizona election status feed is no longer requested (R9, STATUS.md W32: the 2026-11-04 authorisation does not name
# Arizona's application; the Media Export is a plain download link and stays, and its own fields give the status); the
# operator's New Jersey county files (uploads/N09/NJ/, D41 to D55) and the round 2 Ohio re-download (byte-identical to the
# 4 November file, uploads/N06/README.txt) are logged as operator files and never fetched (the county sites are in no
# authorisation).
# Revise round 3 (2026-11-07, analysis requests R11 and R12): every reachable source is re-fetched under the same rules (R11);
# D56 fetches the ACS 2020-2024 5-year table-based summary files (six tables and the geography file, keyless official
# downloads, cache only) for the exploratory covariate-adjusted analysis (R12). No other source is added.
# Nothing outside the MANIFEST is fetched as data.

suppressPackageStartupMessages({
  library(httr2); library(curl); library(jsonlite); library(data.table)
})
options(timeout = 1800)
# Revise round 4 (2026-11-10, analysis requests R13 and R14): every reachable source is re-fetched under the same rules
# (R13 a); the fresh search for official routes (R13 b) adds nine plain page or file tests (Oklahoma State Election Board's
# results pages, Pennsylvania's Current Elections Data and results pages, New Jersey's 2026 page and its prepared official
# U.S. House PDF link, Michigan's two other official hosts, New York's results page) and a link watch that writes
# output/route_watch_2026.csv; no new feed is called and no new results source was reachable, so no D57 row is fetched.
# The User-Agent is a generic client name (no project name, no path).
t_start <- Sys.time()
FORCE <- identical(Sys.getenv("FORCE"), "1")
# Round 7 (D19): the dry-run test block asks for 2024 files, which cannot change; it no longer runs by default. Its record
# (output/download_tests.csv, last written 2026-11-10) is kept. DRYRUN_TEST=1 runs it again.
DRYRUN_TEST <- identical(Sys.getenv("DRYRUN_TEST"), "1")
OPEN  <- "substack/data/open"
CACHE <- "substack/data/cache"
OUT   <- "substack/analysis/output"
dir.create(OPEN, showWarnings = FALSE, recursive = TRUE)
dir.create(CACHE, showWarnings = FALSE, recursive = TRUE)
dir.create(OUT, showWarnings = FALSE, recursive = TRUE)
# Revise round 4 (2026-11-10): the User-Agent names no project and no repository path any more (a generic client name; requests
# to outside services carry no project detail). It is still a plain non-browser client string: hosts that refuse such a
# client (results.okelections.gov, sos.tn.gov; HTTP 403 to this string) are recorded as refused and are not asked again
# under a browser-style string, because that would be getting past a robot check. The string keeps the form the earlier
# rounds sent ("name/1.0 (R; open-data research ...)") without the project name: a first run of this round at 10:01 UTC sent
# "open-data-research/1.0 (R libcurl)" and the two Clarity hosts (enr-scvotes.org, electionresults.iowa.gov) answered it
# HTTP 403 (the word "curl" in the string), so that run was stopped and the string corrected; nothing was lost (a failed
# fetch keeps the cached copy).
UA <- "open-data-research/1.0 (R; open-data research)"
# Revise round 5 (2026-11-10, analysis requests R15 to R18; BRIEF section 8 as changed on 2026-11-10). The client string
# above is unchanged and stays fixed (ruling W40): it is never altered after a refusal, and no header is added.
# - R15: New Jersey's 15 county exports (D41 to D55) are fetched by the code (block "ROUND 5" below).
# - R16: official results hosts behind a bot-protection service are called with this plain client string; what a host
#   serves to it may be used; the code never gets past a check (no browser-style string, no challenge or CAPTCHA handling,
#   no cookie kept between requests, no proxy, no login). A host that refuses or challenges is not called again in the
#   run; one later attempt, in a later run at least ten minutes after the refusal, is allowed, and no third.
# - D4 (review_analysis_v9.md section 8): every run keeps its own log copy under substack/analysis/download_logs/ (the
#   shell redirect overwrites download_log.txt), every request of this round's block is appended to
#   output/requests_round5_log.csv, and refetch_if_newer waits one second between its HEAD and its GET.
# - R5_ONLY=1 runs only the round 5 block (R5_STEPS=nj,pa,hosts selects its steps), so that a step can be repeated
#   without re-fetching every other source; the request log and the host rule above hold across such runs.
# Revise round 6 (2026-11-10, analysis requests R19 to R21 and R23; BRIEF section 8, county sources added 2026-11-10).
# - R19 (D9, D12): EVERY request of this script now goes through the guarded requester r5_get (one try; a refusal stops the
#   host for the run; the refusals of earlier runs of the day count); the retired Georgia test makes no request.
# - R19 (D10): the terms or policy page of each New Jersey county site is read before the New Jersey block runs again.
# - R20, R21: the county map of Pennsylvania, Wisconsin, Michigan, Oklahoma and New York and Pennsylvania's county
#   results files (block "ROUND 6" below). R6_ONLY=1 runs only that block (R6_STEPS selects its steps).
# Revise round 8 (2026-11-16, analysis requests R32 to R34; BRIEF section 8, the bullet of 2026-11-16).
# - R32: D24 (the closed list of training-list headings) and D25 (at most five robots.txt requests per host per run) are in
#   the guard; the requests of this round are logged in output/requests_round8_log.csv; the body and the Retry-After
#   header of a refusal are kept.
# - R33: the re-read is the full run with R6_REFRESH=1 R6_STEPS=follow,pa,files,ev,asset R5_STEPS=nj, as in round 7.
# - R33, R34: the block "ROUND 8" (R8_ONLY=1; R8_STEPS=official,members,wikiterms,wiki): the route watch, the search for
#   lists of members-elect, Wikimedia's terms, and the Wikipedia election pages (D89, D90). The MediaWiki interface is
#   not asked, because the robots.txt of en.wikipedia.org disallows its paths to every client; the article pages are read.
# Revise round 9 (2026-11-21, analysis requests R37 and R38; the operator's rerun). Written and committed before its first
# request (D33, ruling W76 point 4).
# - R37 (D32): no request to a Wikimedia host. r5_allowed withholds every address on wikipedia.org, wikimedia.org,
#   mediawiki.org and their sister hosts, on every path (robots.txt included), until the operator supplies a contact
#   (ruling W71). The block ROUND 8 stays in the file as the record of how the pages of 16 November were read.
# - R37 (D30): the table that gives a client with "no identifying characteristics" ten requests a minute is on the page
#   https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits, not in the Robot policy (the comment at R8_WIKI_DELAY).
# - R38 (a): the re-read is the full run with R6_REFRESH=1 R6_STEPS=follow,pa,files,ev,asset R5_STEPS=nj, as in rounds 7
#   and 8. Every request of this round is appended to output/requests_round9_log.csv; the round 8 log is a closed record.
# - R38 (b), (c) and D28: the block "ROUND 9" (R9_STEPS=guardcheck,watch,named,d28), which the full run calls after the page tests.
#   R9_ONLY=1 runs only that block; R9=0 leaves it out of a full run.
#   The run of record of round 9:
#   R6_REFRESH=1 R6_STEPS=follow,pa,files,ev,asset R5_STEPS=nj Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1
R6_ONLY  <- identical(Sys.getenv("R6_ONLY"), "1")
R6_STEPS <- trimws(strsplit(Sys.getenv("R6_STEPS", "njterms,lists,map,pa,follow,files,ev,asset"), ",")[[1]])
R6_FILE_STATES <- trimws(strsplit(Sys.getenv("R6_FILE_STATES", "PA,MI,WI"), ",")[[1]])   # dispatch 2: the states of the steps follow and files
R5_ONLY  <- identical(Sys.getenv("R5_ONLY"), "1")
R5_STEPS <- trimws(strsplit(Sys.getenv("R5_STEPS", "nj,pa,hosts"), ",")[[1]])
# ---- Revise round 14 (2026-11-28; substack/post/analysis_requests.md R49 to R52; BRIEF section 8, last bullet) ----------------
# - R49: the operator's browser downloads of 27 and 28 November (substack/data/operator_drop/, three notes files) are COPIED
#   by the block "ROUND 14" below into substack/data/uploads/<MANIFEST id>/ (gitignored), each with its SHA-256, and a
#   README.txt is written beside them from the operator's notes. No request is made for any of them. No request goes to a
#   Wikimedia host or to github.com: the pages and the OpenElections files are the operator's.
# - The dispatch limits the re-read to the states whose status could have changed since 24 November, Indiana first.
#   R14_REREAD (default ALL, the standing behaviour) names the states whose standing feed or file is asked again; Indiana's
#   feed is always asked. The run of record of round 14 (no county re-read, no page tests, no round 12 watch):
#   R14_REREAD=IN TEST_2026=0 R12=0 R6_STEPS=none R5_STEPS=none Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1
# - D43 (review_analysis_v15.md section 7): no address is requested twice inside one run. The guard's cap per address is now
#   one (it was three), and the two paths that sent a HEAD request and then a GET to one address (refetch_if_newer and
#   Arizona's export) now send the GET alone.
# - R14_ONLY=1 runs only the block ROUND 14 (no request at all).
# - Every request of this round is appended to output/requests_round14_log.csv; the round 12 log is a closed record.
R14_ONLY <- identical(Sys.getenv("R14_ONLY"), "1")
R14_REREAD <- toupper(trimws(strsplit(Sys.getenv("R14_REREAD", "ALL"), ",")[[1]]))
r14_reread <- function(st) "ALL" %in% R14_REREAD || st %in% R14_REREAD
R14_URL_CAP <- 1L   # D43
RUN_ID   <- format(t_start, "%Y%m%dT%H%M%SZ", tz = "UTC")
LOGDIR   <- "substack/analysis/download_logs"; dir.create(LOGDIR, showWarnings = FALSE, recursive = TRUE)
sink(file.path(LOGDIR, sprintf("download_log_%s%s.txt", RUN_ID, if (identical(Sys.getenv("R12_ONLY"), "1")) paste0("_round12_", gsub("[^a-z0-9_-]", "", gsub(",", "-", Sys.getenv("R12_STEPS", "guardcheck,watch,named")))) else if (identical(Sys.getenv("R9_ONLY"), "1")) paste0("_round9_", gsub("[^a-z0-9_-]", "", gsub(",", "-", Sys.getenv("R9_STEPS", "guardcheck,watch,named,d28")))) else if (identical(Sys.getenv("R8_ONLY"), "1")) paste0("_round8_", gsub("[^a-z_-]", "", gsub(",", "-", Sys.getenv("R8_STEPS", "official,members,wikiterms,wiki")))) else if (identical(Sys.getenv("R7_RESUME"), "1")) "_resume" else if (identical(Sys.getenv("R7_ONLY"), "1")) paste0("_round7_", gsub("[^a-z_,]", "", gsub(",", "-", Sys.getenv("R7_STEPS", "manifest,archive")))) else if (R6_ONLY) paste0("_round6_", paste(R6_STEPS, collapse = "-")) else if (R5_ONLY) paste0("_round5_", paste(R5_STEPS, collapse = "-")) else "")), split = TRUE)
cat("run", RUN_ID, "| started", format(t_start, "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"), "| client string:", UA, if (R5_ONLY) paste("| R5_ONLY steps:", paste(R5_STEPS, collapse = ",")) else if (R6_ONLY) paste("| R6_ONLY steps:", paste(R6_STEPS, collapse = ",")) else "| full run", "\n")

log_line <- function(...) cat(format(Sys.time(), "%H:%M:%S"), "|", ..., "\n")

# ---- generic fetch with status code; returns list(status, bytes, ok) -------------------------
# is_html_body: the first 300 bytes of a fetched body start with "<!DOCTYPE" or "<html" (case-insensitive),
# so the URL returned a web page and not a data file (review_analysis_v1.md finding 5)
is_html_body <- function(path) {
  if (!file.exists(path) || file.size(path) == 0) return(FALSE)
  head <- tryCatch(readChar(path, min(300, file.size(path)), useBytes = TRUE), error = function(e) "")
  head <- iconv(head, "UTF-8", "ASCII", sub = ""); head <- sub("^﻿", "", head)
  grepl("^\\s*<(!DOCTYPE|html)", head, ignore.case = TRUE)
}
# Revise round 6 (2026-11-10, analysis request R19; deferred fix D12 of review_analysis_v10.md section 8): fetch() makes its
# request through the guarded requester r5_get (defined below), as every other path of this script now does. One try only
# (max_tries is kept in the signature for the older calls and is ignored); a refusal (HTTP 401, 403, 406, 429, 503, a
# connection error, a challenge or CAPTCHA page) stops every further request to that host in the run, and the refusals of
# earlier runs of the day count as they do for r5_get (ten minutes; no third run). A failed fetch keeps the cached copy.
fetch <- function(url, dest, min_bytes = 1, id = "", label = basename(dest), max_tries = 1, force = FALSE) {
  if (file.exists(dest) && file.size(dest) >= min_bytes && !FORCE && !force) {
    html <- is_html_body(dest)
    log_line(id, label, "present, skipped", file.size(dest), "bytes", if (html) "| HTML page, not a data file" else "")
    return(list(status = 200L, bytes = file.size(dest), ok = !html, skipped = TRUE, html = html))
  }
  r <- r5_get(url, dest, id, "", label, min_bytes, feedlog = FALSE, long = TRUE)
  html <- isTRUE(r$ok) && isTRUE(r$html); ok <- isTRUE(r$ok) && !html
  err <- if (!isTRUE(r$requested)) paste("not requested:", r$why) else if (isTRUE(r$refused)) r$why else if (html) "HTML page, no file" else if (!ok) paste0("HTTP ", r$status) else ""
  if (ok && !is.na(r$lm)) log_line(id, label, "Last-Modified:", r$lm)
  log_line(id, label, if (ok) "OK" else "FAILED", "status", r$status, "bytes", r$bytes, if (!ok) paste0("| ", substr(err, 1, 200)) else "")
  list(status = r$status, bytes = r$bytes, ok = ok, skipped = FALSE, err = err, html = html, lm = r$lm, refused = isTRUE(r$refused), requested = isTRUE(r$requested))
}
# Last-Modified of a remote file from a HEAD request (NA when the server gives none); used to re-fetch the NC and MN
# 2026 files only when the server's copy is newer than the one on disk (stage 2c)
remote_last_modified <- function(url) {
  # round 6 (D12): the HEAD request goes through the guarded requester too (logged, one try, stops at a refusal)
  r <- r5_get(url, tempfile(fileext = ".head"), "HEAD", "", "HEAD request (Last-Modified of the remote file)", 0, feedlog = FALSE, head_only = TRUE)
  if (!isTRUE(r$requested) || isTRUE(r$refused)) return(NA_character_)
  r$lm
}
parse_http_date <- function(x) if (is.na(x)) as.POSIXct(NA) else as.POSIXct(x, format = "%a, %d %b %Y %H:%M:%S", tz = "GMT")
refetch_if_newer <- function(url, dest, id, label) {
  # D43 (round 14): one GET and no HEAD request before it, so the address is asked once in a run. The file on disk is
  # replaced only when the GET succeeds (fetch keeps the cached copy on a failure); the answer's Last-Modified is logged.
  if (R14_URL_CAP <= 1L) { r <- fetch(url, dest, 1000, id, label, force = TRUE); return(r) }
  # (the path below, a HEAD request and then a GET, is the one used until round 12; it is kept as the record)
  # re-fetches dest when the server's Last-Modified is later than the file's modification time (or when REFRESH_2026=1)
  lm <- remote_last_modified(url); lm_t <- parse_http_date(lm); Sys.sleep(1)   # round 5 (D4): one second between the HEAD and a GET to the same host
  have <- file.exists(dest); local_t <- if (have) file.mtime(dest) else as.POSIXct(NA)
  newer <- have && !is.na(lm_t) && lm_t > local_t
  log_line(id, label, "server Last-Modified:", lm, "| local file:", if (have) format(local_t, "%Y-%m-%d %H:%M:%S UTC", tz = "UTC") else "absent", "|", if (newer) "server copy is newer: re-fetching" else if (!have) "fetching" else "unchanged since the local fetch: kept")
  # round 6 (D12): the GET goes through fetch(), which is guarded; a host that refused the HEAD is not asked for the file
  if (!have || newer || identical(Sys.getenv("REFRESH_2026"), "1")) fetch(url, dest, 1000, id, label, force = TRUE) else list(status = 200L, bytes = file.size(dest), ok = TRUE, skipped = TRUE, html = FALSE, lm = lm)
}

tests <- list()
record_test <- function(id, state, what, url, r, note = "", answer = "") {
  tests[[length(tests) + 1]] <<- data.table(id = id, state = state, what = what, url = url,
    status = r$status, bytes = r$bytes, ok = r$ok, html = isTRUE(r$html), note = note, answer_this_run = answer, checked_utc = format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"))
}

# =================================================================================================================
# ROUND 5 (2026-11-10; analysis requests R15 and R16): the guarded requester, the terms check, New Jersey's county
# exports, Pennsylvania's Report Center and one logged test of every other official results host behind a
# bot-protection service. Everything here goes through r5_get, which
#   - sends the fixed client string UA on a fresh handle (no cookie survives a request, no header is added);
#   - waits so that one host sees at most one request per second (the eleven New Jersey Clarity counties share one host);
#   - classifies the answer: a refusal is HTTP 401, 403, 406, 429 or 503, a connection error, an Imperva incident or
#     script-only page, a Cloudflare challenge page (or the header cf-mitigated: challenge) or a CAPTCHA page;
#   - on a refusal stops every further request to that host in this run, and allows one later attempt only in a later
#     run at least ten minutes after it; after two refused runs on one UTC day the host is not requested again;
#   - obeys the host's robots.txt once r5_terms has read it (a disallowed path is not requested);
#   - appends one row per request, or per request withheld, to output/requests_round5_log.csv.
# Raw responses stay in substack/data/cache/feeds_2026/ (gitignored).
# =================================================================================================================
FEEDS <- file.path(CACHE, "feeds_2026"); dir.create(FEEDS, showWarnings = FALSE, recursive = TRUE)
TERMS <- file.path(FEEDS, "terms_2026"); dir.create(TERMS, showWarnings = FALSE)
feed_log <- list(); last_req <- list()
# Round 6: the round 5 log (output/requests_round5_log.csv) is a closed record and is not written any more; the guard reads
# every log, so the refusals of earlier runs still count (ruling W45, correction 4; ruling W50: no log is edited).
# Round 7 (2026-11-12; D17): the round 6 log is a closed record too. Every request of every path is appended to
# output/requests_round7_log.csv, which carries four more columns: asked_url (the address the script asked for), hop (0 for
# that address, 1 and up for an address a redirect named), redirect_to (the Location a redirect answered) and answered_url
# (the address that gave the final answer). Each hop of a redirect is its own request and its own row.
# Round 8 (2026-11-16): the round 7 log is a closed record too; every request of this round is appended to
# output/requests_round8_log.csv (the same columns). The guard reads every log, so the refusals of earlier days still count.
# Round 9 (2026-11-21): the round 8 log is a closed record too; every request of this round is appended to
# output/requests_round9_log.csv (the same columns).
# Round 12 (2026-11-24): the round 9 log is a closed record too; every request of this round is appended to
# output/requests_round12_log.csv (the same columns). The guard reads every log, so the refusals of 21 November still count.
R5_LOG_OLD <- c(file.path(OUT, "requests_round5_log.csv"), file.path(OUT, "requests_round6_log.csv"), file.path(OUT, "requests_round7_log.csv"), file.path(OUT, "requests_round8_log.csv"), file.path(OUT, "requests_round9_log.csv"), file.path(OUT, "requests_round12_log.csv"))
# Round 14 (2026-11-28): the round 12 log is a closed record too; every request of this round is appended to
# output/requests_round14_log.csv (the same columns). The guard reads every log, so the refusals of 24 November still count.
R5_LOG <- file.path(OUT, "requests_round14_log.csv")
r5_prev <- rbindlist(lapply(c(R5_LOG_OLD, R5_LOG), function(f) if (file.exists(f)) fread(f, colClasses = "character", sep = ",") else NULL), fill = TRUE)
if (!nrow(r5_prev)) r5_prev <- NULL
r5_blocked <- character(); r5_robots <- list(); r5_delay <- list(); r5_last <- list()
r5_terms_busy <- character(); r5_url_count <- list()   # round 7: hosts whose robots.txt is being read; requests per address in this run
# THE SECOND LIMIT AS THE OPERATOR SETTLED IT ON 2026-11-12 (BRIEF section 8; analysis request R27; ruling W61). The code
# obeys a robots.txt group that names Claude-User, and a group that names anthropic-ai or Claude-Web OUTSIDE a list the file
# presents as training crawlers, for the paths that group disallows. A group that names only training or search-index
# crawlers closes nothing. The group for every client (`*`) is obeyed for every path, as before.
# How "a list the file presents as training crawlers" is read here, mechanically: the heading in force for a group is the
# last unbroken run of comment lines before it (a heading stays in force for the groups that follow until the next comment);
# the list is a training list when that heading contains "train" (Cloudflare's managed block: "# Training crawlers"; the
# Washtenaw County archive: "... AI model-training crawlers may not"). The heading read for every host is written to
# output/second_limit_2026.csv, so each reading can be checked. The guard (a) reads the robots.txt of every host before the
# first other request to it (once per UTC day), (b) obeys the `*` group for the path, and (c) withholds a request whose
# path a closing group disallows. A host is closed altogether only when a closing group disallows every path.
# The round 6 reading (any Disallow in a group naming one of the three agents closed the whole host: R24_CAUTIOUS, the
# record of closed hosts R24_ON_RECORD, the switch R6_RETRY) is retired with this round.
R5_AI_AGENTS <- c("claude-user", "claude-web", "anthropic-ai")
R7_RULE <- "second limit as settled 2026-11-12; training lists by the closed list of D24 (2026-11-16)"
R7_TRAINING_RE <- "train"
# D24 (review_analysis_v12.md section 8, finding 9; ruling W63; in before any request of round 8 leaves the script). The
# mechanical rule above (a heading that contains "train") no longer opens a host. A list is read as a training list ONLY
# when the heading in force for its group is exactly Cloudflare's managed heading, R8_CLOUDFLARE_HEADING, or when the host
# is named in R8_NAMED_TRAINING with the heading the reviewer read, quoted in full (one entry: Washtenaw County's archive).
# Any other heading that contains "train" is NOT a training list: its group closes the paths it disallows, and the reading
# is reported in the log and in output/second_limit_2026.csv (column d24_note). Hosts are keyed as r5_robots_file names them.
R8_CLOUDFLARE_HEADING <- "Training crawlers"
R8_NAMED_TRAINING <- list("electionarchive.washtenaw.org" = "Robots.txt Instructions to crawlers Production (customer domains): search engines and AI search/answer bots may crawl; AI model-training crawlers may not (DEV-2035).")
r8_training_list <- function(heading, host_key) { h <- trimws(gsub("\\s+", " ", heading))
  identical(h, R8_CLOUDFLARE_HEADING) || (!is.null(R8_NAMED_TRAINING[[host_key]]) && identical(h, trimws(R8_NAMED_TRAINING[[host_key]]))) }
# D25 (review_analysis_v12.md section 8, finding 13; ruling W65): at most five robots.txt requests per host per run,
# redirects included. Every request of a chain that began at a robots.txt address counts for the host asked and for the
# host a hop names; at the ceiling the request is withheld and logged.
R8_ROBOTS_MAX <- 5L; r8_robots_count <- list()
# A new UTC day does not reopen a host: a host whose last answer on an earlier UTC day was a refusal or a challenge is not
# asked on a later day unless a ruling or the dispatch names it. Named: the Clarity host (dispatch of 2026-11-11, R26) and
# s3.amazonaws.com (ruling W58: its HTTP 403 of 2026-11-10 16:50:19 UTC answered a robots.txt request with the object
# store's error document for a key that does not exist; that log row is not edited, the host is reopened by name here).
R7_REOPENED <- c("results.enr.clarityelections.com", "s3.amazonaws.com")
# Ruling W58: object stores whose answer to a robots.txt request may be read as "no robots.txt" (one entry, for D11)
R7_OBJECT_STORES <- c("s3.amazonaws.com")
r5_days_reused <- function() format(Sys.time() - c(0, 86400), "%Y-%m-%d", tz = "UTC")
# One address on a host that refused once on 2026-11-10 and then served the script at the one later attempt (16:42 UTC):
# York County's copyright page (R26). r6_page asks no other address of a host that ever refused.
R26_PAGE_REASK <- c("https://yorkcountypa.gov/copyright")
r5_ai_closes <- function(ai, path) { if (is.null(ai) || !length(ai$disallow)) return("")
  d <- r5_rule_hit(ai$disallow, path); a <- r5_rule_hit(ai$allow, path)
  if (d > 0 && d > a) "disallows this path" else "" }
# the groups of a robots.txt, each with the heading in force for it (the last unbroken run of comment lines before it)
r5_robots_groups <- function(dest) {
  raw <- iconv(readLines(dest, warn = FALSE, encoding = "UTF-8"), "UTF-8", "UTF-8", sub = ""); raw <- raw[!is.na(raw)]
  grp <- list(); in_rules <- FALSE; heading <- ""; cblock <- character(); in_comment <- FALSE
  host_key <- sub("_robots\\.txt$", "", basename(dest))   # D24: the host as r5_robots_file names it
  for (z0 in raw) { zt <- trimws(sub("^\xef\xbb\xbf", "", z0, useBytes = TRUE))
    if (grepl("^#", zt)) { if (!in_comment) cblock <- character(); cblock <- c(cblock, trimws(sub("^#+", "", zt))); in_comment <- TRUE; heading <- paste(cblock[nzchar(cblock)], collapse = " "); next }
    in_comment <- FALSE; z <- trimws(sub("#.*$", "", zt)); if (!nzchar(z)) next
    k <- tolower(trimws(sub(":.*$", "", z))); v <- trimws(sub("^[^:]*:", "", z))
    if (k == "user-agent") { if (in_rules || !length(grp)) { grp[[length(grp) + 1]] <- list(agents = character(), disallow = character(), allow = character(), delay = NA_real_, heading = heading, training = r8_training_list(heading, host_key), train_word = grepl(R7_TRAINING_RE, heading, ignore.case = TRUE)); in_rules <- FALSE }
      grp[[length(grp)]]$agents <- c(grp[[length(grp)]]$agents, tolower(v)) }
    else if (length(grp)) { in_rules <- TRUE
      if (k == "disallow") grp[[length(grp)]]$disallow <- c(grp[[length(grp)]]$disallow, v)
      if (k == "allow") grp[[length(grp)]]$allow <- c(grp[[length(grp)]]$allow, v)
      if (k == "crawl-delay") grp[[length(grp)]]$delay <- suppressWarnings(as.numeric(v)) } }
  grp }
# the CLOSING groups of a parsed robots.txt under the settled limit: a group naming Claude-User, or a group naming
# anthropic-ai or Claude-Web outside a list the file presents as training crawlers. Also returned, for the record: the
# agents named only inside a training list, and the headings read.
r5_ai_rules <- function(grp) { nm <- function(g) intersect(g$agents, R5_AI_AGENTS); chr <- function(x) if (is.null(x)) character() else x
  closing <- Filter(function(g) "claude-user" %in% g$agents || (length(intersect(g$agents, c("claude-web", "anthropic-ai"))) > 0 && !isTRUE(g$training)), grp)
  tr <- Filter(function(g) length(nm(g)) > 0 && !("claude-user" %in% g$agents) && isTRUE(g$training), grp)
  d <- chr(unlist(lapply(closing, `[[`, "disallow"))); a <- chr(unlist(lapply(closing, `[[`, "allow")))
  list(agents = sort(unique(chr(unlist(lapply(closing, nm))))), disallow = d[nzchar(d)], allow = a[nzchar(a)], heading = paste(unique(chr(unlist(lapply(closing, `[[`, "heading")))), collapse = " | "),
       d24_note = { dn <- Filter(function(g) isTRUE(g$train_word) && !isTRUE(g$training) && length(nm(g)) > 0, grp); if (length(dn)) paste0("D24: the heading \"", substr(dn[[1]]$heading, 1, 120), "\" contains 'train' but is neither Cloudflare's \"Training crawlers\" nor a heading named in the script: its group is read as a closing group") else "" },
       training_agents = sort(unique(chr(unlist(lapply(tr, nm))))), training_heading = paste(unique(chr(unlist(lapply(tr, `[[`, "heading")))), collapse = " | "), training_disallow = { td <- chr(unlist(lapply(tr, `[[`, "disallow"))); unique(td[nzchar(td)]) }) }
r5_rule_hit <- function(rules, path) { if (!length(rules)) return(0L); m <- vapply(rules, function(z) nzchar(z) && grepl(r5_rule_re(z), path, perl = TRUE), logical(1)); if (any(m)) max(nchar(rules[m])) else 0L }
r5_url_path <- function(url) { path <- sub("^https?://[^/?#]+", "", url); if (!nzchar(path)) "/" else path }
r5_robots_file <- function(host) file.path(TERMS, paste0(gsub("[^A-Za-z0-9.]+", "_", host), "_robots.txt"))
# the second limit read from a robots.txt already on disk (any day), at no request: used before a cached page is read
r5_second_limit_on_disk <- function(url) { host <- r5_host(url); f <- r5_robots_file(host); if (!file.exists(f)) return("")
  ai <- tryCatch(r5_ai_rules(r5_robots_groups(f)), error = function(e) NULL); if (is.null(ai) || !length(ai$disallow)) return("")
  b <- r5_ai_closes(ai, r5_url_path(url))
  if (nzchar(b)) sprintf("the second limit: robots.txt of %s has a group naming %s, outside a list the file presents as training crawlers, that %s", host, paste(ai$agents, collapse = ", "), b) else "" }
r5_host <- function(url) sub("^https?://([^/?#]+).*$", "\\1", url)
r5_now <- function() format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC")
# D32 (review_analysis_v13.md section 8; ruling W71 point 3): NO request to a Wikimedia host. Wikimedia's User-Agent policy
# asks for contact information in the client string; the operator has supplied none, and the string is fixed. Every
# address on these domains is withheld on every path, robots.txt included, and the withholding is logged.
R9_WIKIMEDIA_RE <- "(^|\\.)(wikipedia|wikimedia|mediawiki|wikidata|wiktionary|wikisource|wikibooks|wikiquote|wikinews|wikiversity|wikivoyage)\\.org$"
# R38 (c) (dispatch of 2026-11-21): the official results hosts whose last answer was a refusal or a challenge and whose
# content has since changed. The dispatch names them, so the hold on a host whose last answer was a refusal is lifted for
# ONE request per host after its robots.txt, in the step `named` of the block ROUND 9 and nowhere else:
#   - outside that step the hosts stay withheld, whatever the day (no page test and no other block asks them);
#   - inside it, the host's robots.txt is read first under the guard's standing rules, and then exactly one address is
#     asked. A redirect that names the same host again is NOT followed (it would be a second request); it is logged;
#   - a refusal or a challenge, to the robots.txt request or to the one request, ends the host for the round: the guard's
#     "one later attempt after ten minutes" does not apply to these hosts.
# ROUND 12 (2026-11-24; analysis requests R45 and R46; deferred fixes D34 and D37), in before any request of the round:
#   - the hosts the dispatch names for this round are Pennsylvania's Report Center (D34: the one carried request of ruling
#     W78 point 5), Virginia's feed host and Minnesota's file host (D37: one request each after their robots.txt request).
#     The variable keeps its name; the rule is the one above (asked only in the step `named`, robots.txt first, a refusal
#     or a challenge ends the host for the round);
#   - the six official hosts of round 9 that refused on 21 November (Oklahoma's two, Michigan's two, Wisconsin's, New
#     York's) are NOT named this time: R12_NOT_NAMED withholds every address on them, on every path and in every step;
#   - Pennsylvania's Report Center may get ONE further request, and only for an address its own page links as a results
#     export (W78 point 5): the step `named` writes that address to R12_SECOND, and the guard asks nothing else.
R9_NAMED_HOSTS <- c("www.electionreturns.pa.gov", "enr.elections.virginia.gov", "electionresultsfiles.sos.mn.gov")
R12_NOT_NAMED <- c("results.okelections.us", "results.okelections.gov", "mielections.us", "mvic.sos.state.mi.us", "elections.wi.gov", "nyenr.elections.ny.gov")
R12_SECOND <- character()
r9_active <- FALSE
r9_log_now <- function() if (file.exists(R5_LOG)) fread(R5_LOG, colClasses = "character", sep = ",") else NULL
r9_named_state <- function(host) { x <- r9_log_now(); if (is.null(x) || !nrow(x)) return(list(pages = 0L, refused = FALSE)); x <- x[r5_host(url) == host & requested == "TRUE"]
  list(pages = nrow(x[!grepl("^https?://[^/?#]+/robots\\.txt$", url)]), refused = any(x$refused == "TRUE")) }
r5_allowed <- function(host) {
  if (grepl(R9_WIKIMEDIA_RE, tolower(host), perl = TRUE)) return("D32 (ruling W71): no request to a Wikimedia host until the operator supplies a contact for the client string")
  if (host %in% R12_NOT_NAMED) return("round 12: this official host refused or challenged on 2026-11-21 and the dispatch of 2026-11-24 does not name it; it is not asked")
  if (host %in% R9_NAMED_HOSTS) { if (!isTRUE(r9_active)) return("round 12: the dispatch names this host for one request in the step `named` of the block ROUND 12; no other step asks it")
    ns_ <- r9_named_state(host); if (isTRUE(ns_$refused)) return("round 12: the host refused or challenged the request this round; it is not called again") }
  if (host %in% r5_blocked) return("the host refused or challenged an earlier request of this run")
  if (!is.null(r5_prev) && nrow(r5_prev)) {
    # a new UTC day does not reopen a host whose last answer was a refusal, unless a ruling or the dispatch names it
    ph <- r5_prev[r5_host(url) == host & requested == "TRUE"]; td_ <- format(Sys.time(), "%Y-%m-%d", tz = "UTC")
    if (nrow(ph) && !(host %in% R7_REOPENED) && !(host %in% R9_NAMED_HOSTS && isTRUE(r9_active)) && !any(substr(ph$requested_utc, 1, 10) == td_)) { l_ <- ph[which.max(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"))]
      if (l_$refused == "TRUE") return(sprintf("the host's last answer (%s) was a refusal or a challenge; a new UTC day does not reopen it and neither a ruling nor the dispatch names it", l_$requested_utc)) }
    p <- r5_prev[r5_host(url) == host & refused == "TRUE" & substr(requested_utc, 1, 10) == format(Sys.time(), "%Y-%m-%d", tz = "UTC")]
    if (nrow(p)) { last <- max(as.POSIXct(p$requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"))
      if (uniqueN(p$run_id) >= 2) return(sprintf("the host refused in two runs today (last %s); the one later attempt is used", format(last, "%H:%M:%S UTC", tz = "UTC")))
      if (as.numeric(difftime(Sys.time(), last, units = "mins")) < 10) return(sprintf("the host refused at %s, less than ten minutes ago", format(last, "%H:%M:%S UTC", tz = "UTC"))) }
  }
  ""
}
r5_rule_re <- function(rule) { end <- grepl("\\$$", rule); z <- sub("\\$$", "", rule); z <- gsub("([.?+^(){}|\\[\\]\\\\$])", "\\\\\\1", z, perl = TRUE); z <- gsub("*", ".*", z, fixed = TRUE); paste0("^", z, if (end) "$" else "") }
r5_robots_block <- function(url) {
  host <- r5_host(url); rb <- r5_robots[[host]]; if (is.null(rb)) return("")
  path <- r5_url_path(url); hit <- function(rules) r5_rule_hit(rules, path)
  if (grepl("^/robots\\.txt$", path)) return("")   # the robots.txt file itself is how a host states its rules
  # the second limit as settled: a closing group (Claude-User; anthropic-ai or Claude-Web outside a training list), by path
  if (length(rb$ai_disallow)) { b <- r5_ai_closes(list(disallow = rb$ai_disallow, allow = rb$ai_allow), path)
    if (nzchar(b)) return(sprintf("the second limit: robots.txt of %s has a group naming %s, outside a list the file presents as training crawlers, that %s", host, paste(rb$ai_agents, collapse = ", "), b)) }
  if (!length(rb$disallow)) return("")
  d <- hit(rb$disallow); a <- hit(rb$allow)
  if (d > 0 && d > a) sprintf("robots.txt of %s disallows this path for every client", host) else ""
}
r12_page_text <- function(b) { b <- gsub("(?is)<script\\b.*?</script>|<style\\b.*?</style>|<!--.*?-->", " ", b, perl = TRUE); b <- gsub("(?s)<[^>]*>", " ", b, perl = TRUE); b <- gsub("&nbsp;|&#160;", " ", b); trimws(gsub("\\s+", " ", b)) }
r12_imperva <- function(head, path = NULL) {
  b <- head
  if (!is.null(path) && file.exists(path) && file.size(path) > 0 && file.size(path) <= 5e6) { x <- readBin(path, "raw", file.size(path)); x <- x[x != as.raw(0)]; y <- rawToChar(x); Encoding(y) <- "bytes"; y <- iconv(y, "UTF-8", "ASCII", sub = ""); if (!is.na(y)) b <- y }
  if (!grepl("_Incapsula_Resource", b, fixed = TRUE)) return("")
  if (grepl("request unsuccessful|incapsula incident", b, ignore.case = TRUE)) return("Imperva incident page (the page carries Imperva's marker and the words 'Request unsuccessful' or 'Incapsula incident'; D34)")
  tx <- r12_page_text(b)
  if (nchar(tx) < 20) return(sprintf("Imperva challenge page (Imperva's marker and %d characters of text; D34)", nchar(tx)))
  "" }
r5_classify <- function(status, bytes, head, hdrs, path = NULL) {
  h <- tolower(paste(hdrs, collapse = "\n"))
  if (is.na(status)) return("no response (connection error)")
  if (grepl("cf-mitigated:\\s*challenge", h)) return("Cloudflare challenge (header cf-mitigated: challenge)")
  if (grepl("incapsula incident id|request unsuccessful\\. incapsula|blocked by our security service", head, ignore.case = TRUE)) return("Imperva incident page")
  # D34 (ruling W78 point 4; revise round 12, in before any request of the round). The round 5 rule read every page under
  # 6,000 bytes that carries Imperva's script as a challenge; Imperva adds that script to pages it passes through, so the
  # rule was false of the origin's own not-found page (Pennsylvania's robots.txt answer of 2026-11-21, 1,458 bytes).
  # The rule now: a page with Imperva's marker is a challenge only when its text, scripts and markup removed, is under 20
  # characters, or holds "Request unsuccessful" or "Incapsula incident". The whole body is read (not its first 8,000
  # bytes) when the file is at hand. An HTTP 404 or 410 with the origin's not-found text is therefore no challenge, and
  # r5_terms reads it as "no robots.txt", with or without the marker. The header cf-mitigated: challenge (above) stays a
  # challenge at any status.
  d34 <- r12_imperva(head, path); if (nzchar(d34)) return(d34)
  if (bytes < 30000 && grepl("just a moment\\.\\.\\.|challenge-platform|cf-chl|attention required! \\| cloudflare", head, ignore.case = TRUE)) return("Cloudflare challenge page")
  if (bytes < 30000 && grepl("captcha", head, ignore.case = TRUE)) return("CAPTCHA page")
  if (status %in% c(401L, 403L, 406L, 429L, 503L)) return(paste0("HTTP ", status, " refusal"))
  # round 6 (found at the Monmouth County Clerk's site, 2026-11-10 15:30 UTC): an AWS load balancer or firewall that
  # answers HTTP 202 with an empty or script-only body is asking the client to pass a check; it counts as a challenge.
  # (An addition to the list of refusals; nothing is removed from it.)
  if (grepl("x-amzn-waf-action:\\s*(challenge|captcha)", h)) return("AWS WAF challenge (header x-amzn-waf-action)")
  if (identical(status, 202L) && bytes < 3000) return("HTTP 202 with an empty or script-only body (a challenge)")
  ""
}
# Ruling W58 (D19): the answer to a robots.txt request. r5_classify keeps its order and is not changed; this wrapper adds
# the one narrow case and the 5xx rule. (1) Any recognised challenge marker stops the host. (2) HTTP 404, 410 or 400 means
# no robots.txt (decided in r5_terms). (3) HTTP 401, 403, 406, 429 and every 5xx stop the host, EXCEPT where all of these
# hold: the host is in R7_OBJECT_STORES, the Server header is AmazonS3, the body is the store's XML error document with
# code AccessDenied, NoSuchKey or NoSuchBucket, and no challenge marker is present. That answer is an object store saying
# the key does not exist: it is logged as "no robots.txt (object-store error document)" and the data request follows.
# A 403 to the data request itself still stops the host.
r7_classify_robots <- function(cls, host, status, head, server) {
  marker <- nzchar(cls) && !grepl("^HTTP [0-9]+ refusal$", cls)   # a challenge marker or a connection error: never relaxed
  if (!marker && host %in% R7_OBJECT_STORES && !is.na(status) && status %in% c(401L, 403L, 404L) && identical(server, "AmazonS3") &&
      grepl("<Error>.*<Code>(AccessDenied|NoSuchKey|NoSuchBucket)</Code>", head)) return(list(cls = "", objstore = TRUE))
  if (!nzchar(cls) && !is.na(status) && status >= 500L) return(list(cls = paste0("HTTP ", status, " refusal (a robots.txt request; ruling W58)"), objstore = FALSE))
  list(cls = cls, objstore = FALSE)
}
r7_abs <- function(loc, base) { loc <- trimws(loc); if (grepl("^https?://", loc)) return(loc); if (grepl("^//", loc)) return(paste0(sub("^(https?:).*$", "\\1", base), loc))
  o <- sub("^(https?://[^/?#]+).*$", "\\1", base); if (grepl("^/", loc)) return(paste0(o, loc)); b <- sub("[?#].*$", "", base); if (!grepl("^https?://[^/]+/", b)) b <- paste0(b, "/"); paste0(sub("[^/]*$", "", b), loc) }
R7_MAX_HOPS <- 5L
# D17 (review_analysis_v11.md section 8): r5_get no longer lets libcurl follow a redirect. It reads the Location itself and
# runs the WHOLE guard on the address named (the robots.txt of a new host first, the second limit, the refusal record, the
# rate limit), then asks; every hop is logged with the address asked and the address that answered. At most five hops.
r5_get <- function(url, dest, id, state, what, min_bytes = 1, feedlog = TRUE, long = FALSE, head_only = FALSE) {
  asked <- url; cur <- url; hop <- 0L
  repeat {
    host <- r5_host(cur); is_robots <- grepl("^https?://[^/?#]+/robots\\.txt$", cur)
    # a robots.txt request that a redirect sends to ANOTHER host is answered from that host's own reading (made through the
    # guard, one request), so that host's robots.txt is not asked for twice
    if (hop > 0L && is_robots && host != r5_host(asked)) { tm_ <- r5_terms(id, state, sub("^(https?://[^/?#]+).*$", "\\1", cur)); rf_ <- r5_robots_file(host)
      log_line(id, state, what, "| the robots.txt request was redirected to", cur, ": that host's own reading is used |", tm_$text)
      if (grepl("^robots.txt read", tm_$text) && file.exists(rf_)) { file.copy(rf_, dest, overwrite = TRUE); return(list(status = 200L, bytes = file.size(dest), ok = TRUE, refused = FALSE, requested = TRUE, html = FALSE, why = "", lm = NA_character_, ctype = NA_character_, answered_url = cur)) }
      if (!isTRUE(tm_$proceed) && !grepl("EVERY path", tm_$text)) return(list(status = NA_integer_, bytes = 0, ok = FALSE, refused = TRUE, requested = TRUE, html = FALSE, why = paste("the robots.txt request was redirected to", host, "|", tm_$text), lm = NA_character_, answered_url = cur))
      return(list(status = 404L, bytes = 0, ok = FALSE, refused = FALSE, requested = TRUE, html = FALSE, why = "", lm = NA_character_, answered_url = cur)) }
    # R24: the robots.txt of a host is read before the first other request to it (once per UTC day), on every path.
    # Round 7, a defect of the first D17 code, found and fixed on 2026-11-12 at 16:01 UTC: www.washcowisco.gov answers its
    # robots.txt address with a redirect to "/robots.txt/", which is not a robots.txt address, so the guard started a new
    # reading of the same host's robots.txt inside the first one, without end (50 requests in 50 seconds before the run was
    # stopped by hand). Three rules now make that impossible: (i) while a host's robots.txt is being read, a hop of THAT
    # reading on the same host is part of it and starts no second reading, and any other chain that leads to the host is
    # withheld; (ii) no address is asked more than three times in one run (a HEAD, a GET and one test are the most any
    # path makes); (iii) an address asked twice or more on this UTC day without an HTTP 200 answer is not asked again today.
    busy <- host %in% r5_terms_busy; own_reading <- busy && grepl("^https?://[^/?#]+/robots\\.txt$", asked) && r5_host(asked) == host
    if (is.null(r5_robots[[host]]) && !is_robots && !busy && !nzchar(r5_allowed(host))) r5_terms(id, state, sub("^(https?://[^/?#]+).*$", "\\1", cur))
    why <- r5_allowed(host)
    if (!nzchar(why) && busy && !own_reading && !is_robots) why <- "the host's robots.txt is being read and a redirect leads back to the host: not requested before the reading ends"
    # R38 (c): a named host gets ONE request after its robots.txt in the whole round (the round 9 log is the count)
    if (!nzchar(why) && host %in% R9_NAMED_HOSTS && !is_robots) { np_ <- r9_named_state(host)$pages
      # round 12: a second request only to Pennsylvania's Report Center, only for the export address its own page links (R12_SECOND), and only once
      if (np_ >= 2L || (np_ == 1L && !(host == "www.electionreturns.pa.gov" && length(R12_SECOND) == 1L && identical(cur, R12_SECOND)))) why <- "round 12: the one request the dispatch allows to this host after its robots.txt was made" }
    n_run <- if (is.null(r5_url_count[[cur]])) 0L else r5_url_count[[cur]]
    if (!nzchar(why) && n_run >= R14_URL_CAP) why <- "D43: this address was already asked in this run; no address is requested twice inside one run"
    # D25: the ceiling of five robots.txt requests per host per run, redirects included
    robots_chain <- grepl("^https?://[^/?#]+/robots\\.txt$", asked); rc_hosts <- unique(c(r5_host(asked), host))
    if (!nzchar(why) && (robots_chain || is_robots)) { n_rb <- max(vapply(rc_hosts, function(h_) if (is.null(r8_robots_count[[h_]])) 0L else r8_robots_count[[h_]], 0L))
      if (n_rb >= R8_ROBOTS_MAX) why <- sprintf("D25: %d robots.txt requests (redirects included) were already made to this host in this run; the ceiling is %d", n_rb, R8_ROBOTS_MAX) }
    if (!nzchar(why) && !is.null(r5_prev)) { pd_ <- r5_prev[url == cur & requested == "TRUE" & substr(requested_utc, 1, 10) == format(Sys.time(), "%Y-%m-%d", tz = "UTC")]
      if (nrow(pd_) >= 2L && !any(pd_$status == "200")) why <- sprintf("this address was asked %d times today without an HTTP 200 answer; it is not asked again today", nrow(pd_)) }
    if (!nzchar(why) && !is_robots && !is.null(r5_robots[[host]]) && !isTRUE(r5_robots[[host]]$proceed)) why <- paste("the reading of the host's robots.txt says stop:", substr(r5_robots[[host]]$text, 1, 300))
    if (!nzchar(why)) why <- r5_robots_block(cur)
    if (nzchar(why) && hop > 0L) why <- sprintf("the address asked redirects to %s, which is not requested: %s", cur, why)
    row <- data.table(run_id = RUN_ID, requested_utc = r5_now(), id = id, state = state, what = what, url = cur, requested = FALSE, status = NA_integer_, bytes = 0, content_type = NA_character_,
                      server = NA_character_, last_modified = NA_character_, refused = FALSE, answer = "", excerpt = "", file = "", asked_url = asked, hop = hop, redirect_to = "", answered_url = "")
    if (nzchar(why)) { row[, answer := paste("not requested:", why)]; fwrite(row, R5_LOG, append = file.exists(R5_LOG)); log_line(id, state, what, "| NOT REQUESTED:", why, "|", cur)
      prev_status <- if (!is.null(r5_last[[host]])) r5_last[[host]] else if (!is.null(r5_prev) && nrow(r5_prev[r5_host(url) == host & refused == "TRUE"])) suppressWarnings(as.integer(utils::tail(r5_prev[r5_host(url) == host & refused == "TRUE"]$status, 1))) else NA_integer_   # the status of the refusal, for the test tables
      return(list(status = prev_status, bytes = 0, ok = FALSE, refused = FALSE, requested = FALSE, html = FALSE, why = why, lm = NA_character_)) }
    gap <- max(1, if (is.null(r5_delay[[host]])) 1 else r5_delay[[host]])
    if (!is.null(last_req[[host]])) { w <- gap - as.numeric(difftime(Sys.time(), last_req[[host]], units = "secs")); if (w > 0) Sys.sleep(w) }
    last_req[[host]] <<- Sys.time(); row[, `:=`(requested = TRUE, requested_utc = r5_now())]; r5_url_count[[cur]] <<- n_run + 1L
    if (robots_chain || is_robots) for (h_ in rc_hosts) r8_robots_count[[h_]] <<- (if (is.null(r8_robots_count[[h_]])) 0L else r8_robots_count[[h_]]) + 1L   # D25
    tmp <- paste0(dest, ".part"); if (file.exists(tmp)) unlink(tmp); err <- ""
    # `long` is the generic fetch() path (large files: no total timeout, a low-speed limit instead); `head_only` is the HEAD
    # request of remote_last_modified. The client string, the fresh handle (no cookie survives a request or a hop) and the
    # absence of any added header are the same on every path. followlocation is FALSE on every path (D17).
    res <- tryCatch({ h <- if (head_only) curl::new_handle(useragent = UA, nobody = TRUE, followlocation = FALSE, connecttimeout = 60L, timeout = 120L) else if (long) curl::new_handle(useragent = UA, followlocation = FALSE, failonerror = FALSE, connecttimeout = 60L, low_speed_limit = 1000L, low_speed_time = 120L) else curl::new_handle(useragent = UA, followlocation = FALSE, failonerror = FALSE, connecttimeout = 30L, timeout = 180L)
      if (head_only) { m_ <- curl::curl_fetch_memory(cur, handle = h); m_ } else curl::curl_fetch_disk(cur, tmp, handle = h) }, error = function(e) { err <<- conditionMessage(e); NULL })
    status <- NA_integer_; bytes <- 0; hdrs <- character(); head <- ""
    if (!is.null(res)) { status <- as.integer(res$status_code); bytes <- if (file.exists(tmp)) file.size(tmp) else 0; hdrs <- tryCatch(curl::parse_headers(res$headers), error = function(e) character())
      head <- if (bytes > 0) tryCatch(iconv(readChar(tmp, min(8000, bytes), useBytes = TRUE), "UTF-8", "ASCII", sub = ""), error = function(e) "") else ""; if (is.na(head)) head <- "" }
    hv <- function(k) { v <- grep(paste0("^", k, ":"), hdrs, ignore.case = TRUE, value = TRUE); if (length(v)) trimws(sub("^[^:]+:", "", v[length(v)])) else NA_character_ }
    cls <- r5_classify(status, bytes, head, hdrs, path = tmp); objstore <- FALSE
    if (is_robots) { w58 <- r7_classify_robots(cls, host, status, head, hv("server")); cls <- w58$cls; objstore <- w58$objstore }
    refused <- nzchar(cls)
    loc <- if (!refused && !is.na(status) && status %in% c(301L, 302L, 303L, 307L, 308L)) hv("location") else NA_character_
    ok <- !refused && identical(status, 200L) && (head_only || bytes >= min_bytes)
    html <- ok && is_html_body(tmp)
    if (refused) { r5_blocked <<- union(r5_blocked, host) }
    r5_last[[host]] <<- status
    excerpt <- if (!ok) substr(gsub("\\s+", " ", gsub("<[^>]*>", " ", paste(err, head))), 1, 240) else ""
    redirect <- !is.na(loc) && nzchar(loc); nxt <- if (redirect) r7_abs(loc, cur) else ""
    # Round 8: what a refusing host served is kept (the body in the cache, the Retry-After header in the log). A record only.
    retry_after <- if (refused) hv("retry-after") else NA_character_
    if (refused && file.exists(tmp) && bytes > 0) { rd_ <- file.path(TERMS, "refusals"); dir.create(rd_, showWarnings = FALSE); file.copy(tmp, file.path(rd_, paste0(gsub("[^A-Za-z0-9.]+", "_", host), "_", format(Sys.time(), "%Y%m%dT%H%M%SZ", tz = "UTC"), ".body")), overwrite = TRUE) }
    if (ok && !head_only) file.rename(tmp, dest) else if (file.exists(tmp)) unlink(tmp)
    # (set() with values computed outside the table: inside `:=` a name such as status or refused would be read as the column)
    ans_ <- if (refused) paste0(cls, if (!is.na(retry_after)) paste0(" | Retry-After: ", retry_after) else "") else if (objstore) "no robots.txt (object-store error document; ruling W58)" else if (redirect) paste0("redirect (HTTP ", status, ") to ", nxt, if (r5_host(nxt) != host) " | ANOTHER HOST: the whole guard runs on it before it is asked" else "") else if (ok) paste0("answered", if (html) " (an HTML page)" else "") else paste0("HTTP ", status, if (bytes < min_bytes && identical(status, 200L)) " (body under the minimum size)" else "")
    vals_ <- list(status = status, bytes = bytes, content_type = hv("content-type"), server = hv("server"), last_modified = hv("last-modified"), refused = refused, answer = ans_, excerpt = excerpt, file = if (ok) dest else "", redirect_to = nxt, answered_url = if (redirect) "" else cur)
    for (nm_ in names(vals_)) set(row, 1L, nm_, vals_[[nm_]])
    fwrite(row, R5_LOG, append = file.exists(R5_LOG))
    if (redirect && hop < R7_MAX_HOPS) { log_line(id, state, what, "| REDIRECT: HTTP", status, "|", cur, "->", nxt, if (r5_host(nxt) != host) "| another host: guarded before it is asked" else ""); hop <- hop + 1L; cur <- nxt; next }
    if (feedlog) feed_log[[length(feed_log) + 1]] <<- data.table(id = id, state = state, what = what, url = asked, status = status, bytes = bytes, ok = ok, skipped = FALSE, fetched_utc = row$requested_utc, last_modified = row$last_modified, file = dest)
    log_line(id, state, what, "|", if (ok) "OK" else if (refused) paste("REFUSED:", cls, if (!is.na(retry_after)) paste("| Retry-After:", retry_after) else "", "(no further request to", host, "in this run)") else if (objstore) "no robots.txt (object-store error document)" else "FAILED", "| status", status, "| bytes", bytes, "| type", row$content_type, "| server", row$server,
             if (!is.na(row$last_modified)) paste("| Last-Modified", row$last_modified) else "", if (!ok && nzchar(excerpt)) paste("|", substr(excerpt, 1, 160)) else "", "|", cur, if (hop > 0L) paste("| asked as", asked) else "")
    return(list(status = status, bytes = bytes, ok = ok, refused = refused, requested = TRUE, html = html, why = if (objstore) "object-store error document" else cls, lm = row$last_modified, ctype = row$content_type, answered_url = cur, objstore = objstore))
  }
}
# the terms check: the host's robots.txt, read once per UTC day and obeyed by r5_get from then on. Returns proceed = FALSE
# when the host refused the request, the answer was unreadable, the file disallows every path to every client, or a
# closing group of the second limit disallows every path.
r5_terms <- function(id, state, base) {
  host <- r5_host(base); if (!is.null(r5_robots[[host]])) return(r5_robots[[host]])
  rc_f <- file.path(TERMS, "robots_readings.rds"); rc <- if (file.exists(rc_f)) readRDS(rc_f) else list(); today_ <- format(Sys.time(), "%Y-%m-%d", tz = "UTC")
  dest <- r5_robots_file(host)
  ai_fill <- function(out) { ai <- if (file.exists(dest) && grepl("^robots.txt read", out$text)) tryCatch(r5_ai_rules(r5_robots_groups(dest)), error = function(e) NULL) else NULL
    out$ai_agents <- if (is.null(ai)) character() else ai$agents; out$ai_disallow <- if (is.null(ai)) character() else ai$disallow; out$ai_allow <- if (is.null(ai)) character() else ai$allow; out$ai_parsed <- R7_RULE
    out$text <- sub(" \\| (SECOND LIMIT|a group names|the second limit).*$", "", out$text)
    if (grepl("^robots.txt read", out$text)) out$proceed <- !(any(out$disallow == "/") && !length(out$allow))
    if (!is.null(ai) && length(ai$training_agents)) out$text <- paste0(out$text, " | ", paste(ai$training_agents, collapse = ", "), " named only in a list the file presents as training crawlers (heading: \"", substr(ai$training_heading, 1, 90), "\"): closes nothing")
    if (!is.null(ai) && nzchar(ai$d24_note)) log_line(id, state, "TERMS", host, "|", ai$d24_note)
    if (!is.null(ai) && length(ai$agents)) { every <- any(ai$disallow == "/") && !length(ai$allow)
      out$text <- paste0(out$text, " | the second limit: a group names ", paste(ai$agents, collapse = ", "), " outside a training list (heading: \"", substr(ai$heading, 1, 60), "\"): ", if (!length(ai$disallow)) "nothing disallowed" else paste0("Disallow ", paste(utils::head(ai$disallow, 8), collapse = " , ")), if (every) " | EVERY path is closed to the code" else if (length(ai$disallow)) " | closed for those paths only" else "")
      if (every) out$proceed <- FALSE }
    out }
  # a reading of today or yesterday is reused. A reading that ended in a refusal, or that was not made, is not a reading of
  # the file and is never reused: whether the host may be asked again is decided by r5_allowed alone (one later attempt in a
  # later run at least ten minutes after a refusal, none after two refused runs in a day; a new day does not reopen a host)
  if (!is.null(rc[[host]]) && isTRUE(rc[[host]]$day %in% r5_days_reused()) && !grepl("^the host answered the robots.txt request with a refusal|^robots.txt not requested|^the robots.txt request was answered", rc[[host]]$out$text)) { out <- rc[[host]]$out
    if (!identical(out$ai_parsed, R7_RULE)) { out <- ai_fill(out); rc[[host]]$out <- out; saveRDS(rc, rc_f) }   # a reading made under the round 6 wording is parsed again from the file on disk, at no request
    r5_robots[[host]] <<- out; if (!is.null(rc[[host]]$delay)) r5_delay[[host]] <<- rc[[host]]$delay
    log_line(id, state, "TERMS", host, if (identical(rc[[host]]$day, today_)) "| (read earlier today)" else "| (read yesterday, reused)", out$text, "|", if (out$proceed) "proceed" else "STOP"); return(out) }
  r5_terms_busy <<- union(r5_terms_busy, host); r <- r5_get(paste0(sub("/+$", "", base), "/robots.txt"), dest, id, state, "terms: robots.txt"); r5_terms_busy <<- setdiff(r5_terms_busy, host)
  out <- list(proceed = TRUE, text = "", disallow = character(), allow = character(), ai_agents = character(), ai_disallow = character(), ai_allow = character(), ai_parsed = R7_RULE)
  if (!isTRUE(r$requested)) { out$proceed <- FALSE; out$text <- paste("robots.txt not requested:", r$why) }
  else if (isTRUE(r$refused)) { out$proceed <- FALSE; out$text <- paste("the host answered the robots.txt request with a refusal:", r$why) }
  else if (isTRUE(r$objstore)) out$text <- sprintf("no robots.txt (object-store error document, HTTP %s; ruling W58)", r$status)
  else if (!isTRUE(r$ok) && identical(r$status, 200L)) out$text <- "no robots.txt (HTTP 200 with an empty body)"
  else if (!isTRUE(r$ok) && isTRUE(r$status %in% c(400L, 404L, 410L))) out$text <- sprintf("no robots.txt (HTTP %s)", r$status)
  else if (!isTRUE(r$ok)) { out$proceed <- FALSE; out$text <- sprintf("the robots.txt request was answered HTTP %s, which is neither a file nor a plain absence (ruling W58 names 404, 410 and 400): the host is not asked in this run", r$status) }
  else if (isTRUE(r$html)) out$text <- "no robots.txt (the address answers an HTML page)"
  else {
    grp <- r5_robots_groups(dest)
    mine <- Filter(function(g) any(g$agents == "*") || any(vapply(g$agents, function(a) nzchar(a) && a != "*" && grepl(a, tolower(UA), fixed = TRUE), logical(1))), grp)
    out$disallow <- unlist(lapply(mine, `[[`, "disallow")); out$allow <- unlist(lapply(mine, `[[`, "allow")); out$disallow <- out$disallow[nzchar(out$disallow)]
    dl <- suppressWarnings(max(unlist(lapply(mine, `[[`, "delay")), na.rm = TRUE)); if (is.finite(dl) && dl > 1) r5_delay[[host]] <<- min(dl, 30)
    all_off <- any(out$disallow == "/") && !length(out$allow)
    out$text <- sprintf("robots.txt read (%d bytes, %d groups): for every client %s%s%s", r$bytes, length(grp),
      if (!length(out$disallow)) "nothing is disallowed" else paste0("Disallow ", paste(utils::head(out$disallow, 12), collapse = " , "), if (length(out$disallow) > 12) sprintf(" (and %d more)", length(out$disallow) - 12) else ""),
      if (length(out$allow)) paste0("; Allow ", paste(utils::head(out$allow, 6), collapse = " , ")) else "", if (is.finite(dl)) sprintf("; Crawl-delay %s (kept%s)", dl, if (dl > 30) " as 30 seconds" else "") else "")
    out <- ai_fill(out)
    if (all_off) { out$proceed <- FALSE; out$text <- paste(out$text, "| EVERY path is disallowed for every client: the site is skipped") }
  }
  r5_robots[[host]] <<- out
  if (isTRUE(r$requested)) { rc <- if (file.exists(rc_f)) readRDS(rc_f) else list(); rc[[host]] <- list(day = today_, out = out, delay = r5_delay[[host]]); saveRDS(rc, rc_f) }
  log_line(id, state, "TERMS", host, "|", out$text, "|", if (out$proceed) "proceed" else "STOP")
  out
}
# anchors of a cached HTML page: href (made absolute) and the link text
r5_anchors <- function(path, page_url) {
  body <- tryCatch(paste(readLines(path, warn = FALSE, encoding = "UTF-8"), collapse = " "), error = function(e) ""); body <- iconv(body, "UTF-8", "UTF-8", sub = "")
  m <- regmatches(body, gregexpr("(?is)<a\\b[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>", body, perl = TRUE))[[1]]
  # dispatch 2: minified pages write the attribute without quotes (<a href=/election-results class=...>); read as well
  m2 <- regmatches(body, gregexpr("(?is)<a\\b[^>]*?href\\s*=\\s*[^\"'\\s>][^\\s>]*[^>]*>(.*?)</a>", body, perl = TRUE))[[1]]
  if (!length(m) && !length(m2)) return(data.table(href = character(), text = character()))
  href <- c(sub("(?is)^<a\\b[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'].*$", "\\1", m, perl = TRUE), sub("(?is)^<a\\b[^>]*?href\\s*=\\s*([^\"'\\s>][^\\s>]*).*$", "\\1", m2, perl = TRUE)); m <- c(m, m2)
  text <- trimws(gsub("\\s+", " ", gsub("&nbsp;|&#160;", " ", gsub("<[^>]*>", " ", sub("(?is)^<a\\b[^>]*>(.*)</a>$", "\\1", m, perl = TRUE)))))
  href <- gsub("&amp;", "&", href); origin <- sub("^(https?://[^/]+).*$", "\\1", page_url)
  href <- ifelse(grepl("^https?://", href), href, ifelse(grepl("^//", href), paste0("https:", href), ifelse(grepl("^/", href), paste0(origin, href), paste0(sub("[^/]*$", "", sub("[?#].*$", "", page_url)), href))))
  unique(data.table(href = href, text = text))
}
r5_sha <- function(f) if (requireNamespace("digest", quietly = TRUE)) digest::digest(file = f, algo = "sha256") else NA_character_
r5_magic <- function(f, n = 5) tryCatch(rawToChar(readBin(f, "raw", n)), error = function(e) "")

# ---- R15: New Jersey, the 15 county exports of D41 to D55 (BRIEF section 8, New Jersey added on 2026-11-10) --------------
# The pages are those of substack/data/operator_drop/DOWNLOAD_LOG_ROUND2.md. A file that is fetched and passes its format
# test replaces the code's earlier copy in substack/data/cache/feeds_2026/nj_counties/ under the operator's file name, and
# its version, time, size and hash go to nj_code_fetch_meta.csv there; analysis.R prefers a code fetch that it can read
# and falls back, county by county, to the operator's file of 6 November in substack/data/uploads/N09/NJ/.
NJD <- file.path(FEEDS, "nj_counties"); dir.create(NJD, showWarnings = FALSE)
nj_meta_put <- function(row) { mf <- file.path(NJD, "nj_code_fetch_meta.csv"); old <- if (file.exists(mf)) fread(mf, colClasses = "character") else NULL
  new <- rbind(if (!is.null(old)) old[county != row$county], row[, lapply(.SD, as.character)], fill = TRUE); setorder(new, county); fwrite(new, mf) }
r5_nj <- function() {
  log_line("R15", "NJ: the county exports by code (the eleven Clarity sites share one host: one request per second across them)")
  base <- "https://results.enr.clarityelections.com"
  tm <- r5_terms("D41-D54", "NJ", base)
  cl <- data.table(id = c("D41", "D42", "D43", "D44", "D45", "D47", "D48", "D49", "D50", "D52", "D54"),
                   county = c("Atlantic", "Burlington", "Cape_May", "Cumberland", "Gloucester", "Mercer", "Monmouth", "Morris", "Ocean", "Somerset", "Union"),
                   eid = c("127487", "127582", "127585", "127562", "127298", "127554", "127586", "127576", "127556", "127569", "127567"))
  # round 6 (D10, W47): a county whose County Clerk's site refused or challenged the script (its terms could not be read) or
  # whose terms forbid automated access is not fetched by the code; analysis.R reads the operator's file for it
  # R24: also a county whose terms could only be read on a host closed under the second limit (column second_limit)
  ts_f <- file.path(OUT, "terms_scan_2026.csv"); nj_skip <- if (file.exists(ts_f)) { t_ <- fread(ts_f, colClasses = "character", sep = ","); t_ <- t_[state == "NJ" & (forbids_automated == "TRUE" | is.na(page_status) | page_status != "200" | (if ("second_limit" %in% names(t_)) !is.na(second_limit) & nzchar(second_limit) else FALSE))]; gsub(" ", "_", sub(" County Clerk$", "", t_$site)) } else cl$county
  if (!file.exists(ts_f)) log_line("R15", "NJ: no terms scan on disk (D10): no county export is requested")
  if (tm$proceed) for (i in seq_len(nrow(cl))) { z <- cl[i]; vf <- file.path(NJD, sprintf("NJ_%s_current_ver.txt", z$county))
    if (z$county %in% nj_skip) { log_line(z$id, "NJ", z$county, "not requested (D10, W47): the County Clerk's site refused or challenged the script, or its terms forbid automated access; the operator's file is read"); next }
    r <- r5_get(sprintf("%s/NJ/%s/%s/current_ver.txt", base, z$county, z$eid), vf, z$id, "NJ", paste(z$county, "current_ver.txt (export version)"))
    if (!isTRUE(r$ok)) next
    ver <- tryCatch(trimws(readLines(vf, warn = FALSE)[1]), error = function(e) NA_character_)
    if (is.na(ver) || !grepl("^[0-9]+$", ver)) { log_line(z$id, "NJ", z$county, "current_ver.txt unreadable; summary.zip not requested"); next }
    tmp <- file.path(NJD, sprintf("NJ_%s_new.zip", z$county)); if (file.exists(tmp)) unlink(tmp)
    u <- sprintf("%s/NJ/%s/%s/%s/reports/summary.zip", base, z$county, z$eid, ver)
    r <- r5_get(u, tmp, z$id, "NJ", sprintf("%s Summary CSV export reports/summary.zip (election %s, version %s)", z$county, z$eid, ver), 500)
    if (!isTRUE(r$ok)) next
    inside <- tryCatch(utils::unzip(tmp, list = TRUE)$Name, error = function(e) character())
    if (!identical(r5_magic(tmp, 2), "PK") || !any(grepl("summary\\.csv$", inside))) { log_line(z$id, "NJ", z$county, "the response is not a zip holding summary.csv; discarded"); unlink(tmp); next }
    dest <- file.path(NJD, sprintf("NJ_%s_summary.zip", z$county)); file.rename(tmp, dest)
    nj_meta_put(data.table(county = gsub("_", " ", z$county), id = z$id, kind = "Clarity summary.zip", url = u, version = ver, fetched_utc = r5_now(), last_modified = r$lm, bytes = file.size(dest), sha256 = r5_sha(dest), file = basename(dest), note = ""))
    log_line(z$id, "NJ", z$county, "stored", basename(dest), file.size(dest), "bytes | version", ver, "| sha256", r5_sha(dest))
  }
  r5_nj_pages()
}
r5_nj_pages <- function() {
  # Salem (D51): the LiveVoterTurnout page's "Download summary CSV" link; Hunterdon (D46), Sussex (D53), Warren (D55): the
  # newest 2026 general election results PDF the clerk's page lists. The page is read only to find the file link.
  pg <- list(
    list(id = "D51", county = "Salem", page = "https://www.livevoterturnout.com/ENR/salemnjenr/13/en/Index_13.html", dest = "NJ_Salem_summary.csv", kind = "LiveVoterTurnout summary CSV"),
    list(id = "D46", county = "Hunterdon", page = "https://www.co.hunterdon.nj.us/236/County-Clerk", dest = "NJ_Hunterdon_unofficial_results.pdf", kind = "county PDF"),
    list(id = "D53", county = "Sussex", page = "https://www.sussexcountyclerk.org/939/General-Election", dest = "NJ_Sussex_countywide_summary.pdf", kind = "county PDF"),
    list(id = "D55", county = "Warren", page = "https://www.warrencountyvotes.com/elections/past-election-results", dest = "NJ_Warren_unofficial_summary.pdf", kind = "county PDF"))
  only <- trimws(strsplit(Sys.getenv("R5_NJ_COUNTIES", ""), ",")[[1]])   # R5_ONLY runs: repeat one county's step without asking the others again
  ts2_ <- file.path(OUT, "terms_scan_2026.csv"); sl_c <- if (file.exists(ts2_)) { t2_ <- fread(ts2_, colClasses = "character", sep = ","); if ("second_limit" %in% names(t2_)) sub(" County Clerk$", "", t2_[state == "NJ" & !is.na(second_limit) & nzchar(second_limit)]$site) else character() } else character()
  for (z in pg) { if (length(only) && !(z$county %in% only)) next
    if (z$county %in% sl_c) { log_line(z$id, "NJ", z$county, "not requested (R24): the county's terms could only be read on a host closed under the second limit; the operator's file of 6 November is read"); next }
    tm <- r5_terms(z$id, "NJ", sub("^(https?://[^/]+).*$", "\\1", z$page)); if (!tm$proceed) next
    pf <- file.path(NJD, sprintf("page_%s.html", z$county))
    r <- r5_get(z$page, pf, z$id, "NJ", paste(z$county, "results page (read for its file link)")); if (!isTRUE(r$ok)) next
    a <- r5_anchors(pf, z$page)
    link <- nj_pick_link(z$county, a, pf, z$page)
    if (is.null(link)) { log_line(z$id, "NJ", z$county, "no 2026 general results file link recognised on the page;", nrow(a), "anchors"); next }
    log_line(z$id, "NJ", z$county, "file link chosen:", link$href, "| link text:", link$text, "| rule:", link$rule)
    if (r5_host(link$href) != r5_host(z$page)) { tm2 <- r5_terms(z$id, "NJ", sub("^(https?://[^/]+).*$", "\\1", link$href)); if (!tm2$proceed) next }
    tmp <- file.path(NJD, paste0("new_", z$dest)); if (file.exists(tmp)) unlink(tmp)
    r <- r5_get(link$href, tmp, z$id, "NJ", paste(z$county, z$kind, "(the page's file link)"), 1000); if (!isTRUE(r$ok)) next
    good <- if (grepl("\\.pdf$", z$dest)) identical(r5_magic(tmp, 4), "%PDF") else any(grepl("Contest Name", readLines(tmp, n = 12, warn = FALSE), fixed = TRUE))
    if (!good) { log_line(z$id, "NJ", z$county, "the response is not the expected", z$kind, "; discarded"); unlink(tmp); next }
    dest <- file.path(NJD, z$dest); file.rename(tmp, dest)
    nj_meta_put(data.table(county = z$county, id = z$id, kind = z$kind, url = link$href, version = link$text, fetched_utc = r5_now(), last_modified = r$lm, bytes = file.size(dest), sha256 = r5_sha(dest), file = basename(dest), note = paste0("link text: ", link$text, "; page: ", z$page)))
    log_line(z$id, "NJ", z$county, "stored", basename(dest), file.size(dest), "bytes | sha256", r5_sha(dest))
  }
  mf <- file.path(NJD, "nj_code_fetch_meta.csv"); if (file.exists(mf)) { m <- fread(mf, colClasses = "character"); log_line("R15", "NJ code fetches on disk:", nrow(m), "of 15 counties"); print(m[, .(county, id, version = substr(version, 1, 40), fetched_utc, last_modified, bytes)]) }
}
# the file link of a county page (rules written after reading the cached pages on 2026-11-10; NULL when none matches)
nj_pick_link <- function(county, a, pf, page_url) {
  docno <- function(h) suppressWarnings(as.numeric(str_first(h, "(?i)(?:DocumentCenter/View|showpublisheddocument)/([0-9]+)")))
  if (county == "Salem") {
    # the page's "Download summary CSV" button calls DownloadReport('summary', 'csv'), defined in the page's own script
    # LiveResultsScripts_v*.js; that script is read once for the address the button requests
    body <- paste(readLines(pf, warn = FALSE, encoding = "UTF-8"), collapse = " ")
    if (!grepl("DownloadReport\\((&#39;|')summary(&#39;|'), ?(&#39;|')csv", body)) return(NULL)
    js <- str_first(body, "src=['\"]([^'\"]*LiveResultsScripts[^'\"]*)['\"]"); if (is.na(js)) return(NULL)
    js_url <- nj_abs(js, page_url); jf <- file.path(NJD, "page_Salem_LiveResultsScripts.js")
    r <- r5_get(js_url, jf, "D51", "NJ", "Salem page script (read for the address of the summary CSV button)"); if (!isTRUE(r$ok)) return(NULL)
    jt <- paste(readLines(jf, warn = FALSE, encoding = "UTF-8"), collapse = "\n"); fn <- str_first(jt, "(?s)(function DownloadReport\\s*\\(.{0,1200})")
    log_line("D51", "NJ Salem DownloadReport as the page's script defines it:", gsub("\\s+", " ", substr(fn, 1, 900)))
    eid <- str_first(page_url, "/([0-9]+)/en/")
    rel <- NJ_SALEM_REPORT_RULE(fn, eid); if (is.null(rel)) return(NULL)
    return(list(href = nj_abs(rel, page_url), text = "Download summary CSV (button; DownloadReport('summary', 'csv'))", rule = "the address the page's own DownloadReport function builds for the summary CSV"))
  }
  if (!nrow(a)) return(NULL)
  cand <- a[grepl("2026|general|result|summary", paste(href, text), ignore.case = TRUE)]
  log_line("R15", "NJ", county, "page anchors:", nrow(a), "| candidates naming 2026, general, result or summary:", nrow(cand))
  if (nrow(cand)) print(utils::head(cand[, .(text = substr(text, 1, 70), href = substr(href, 1, 110))], 40))
  pick <- NULL; rule <- ""
  if (county == "Hunterdon") { rule <- "link text '2026 ... GENERAL ELECTION RESULTS' that is not the by-municipality report; the official one when both are listed, else the highest document number"
    pick <- a[grepl("2026", text) & grepl("GENERAL ELECTION RESULTS", text, ignore.case = TRUE) & !grepl("MUNICIPAL|PERIODIC|WRITE", text, ignore.case = TRUE) & grepl("DocumentCenter/View/", href)] }
  if (county == "Sussex") { rule <- "link text 'UNOFFICIAL Results' or 'OFFICIAL Results' (the countywide summary report, not the district, write-in or periodic reports); the official one when both are listed, else the highest document number"
    pick <- a[grepl("^(UN)?OFFICIAL Results$", trimws(text), ignore.case = TRUE) & grepl("DocumentCenter/View/", href)] }
  if (county == "Warren") { rule <- "link naming the 2026 general election summary or results (not a district, municipal or write-in report); the official one when both are listed, else the highest document number"
    pick <- a[grepl("2026", paste(text, href)) & grepl("general", paste(text, href), ignore.case = TRUE) & grepl("summary|result", paste(text, href), ignore.case = TRUE) & !grepl("district|municipal|write|primary|precinct|township", text, ignore.case = TRUE) & grepl("showpublisheddocument|\\.pdf", href, ignore.case = TRUE)] }
  if (is.null(pick) || !nrow(pick)) return(NULL)
  pick[, `:=`(official = grepl("OFFICIAL", text, ignore.case = TRUE) & !grepl("UNOFF", text, ignore.case = TRUE), no = docno(href))]
  setorder(pick, -official, -no, na.last = TRUE)
  list(href = pick$href[1], text = pick$text[1], rule = rule)
}
str_first <- function(x, re) { m <- regmatches(x, regexec(re, x, perl = TRUE)); vapply(m, function(z) if (length(z) >= 2) z[2] else NA_character_, character(1)) }
nj_abs <- function(rel, page_url) { if (grepl("^https?://", rel)) return(rel); origin <- sub("^(https?://[^/]+).*$", "\\1", page_url); if (grepl("^/", rel)) return(paste0(origin, rel))
  parts <- strsplit(sub("^https?://[^/]+", "", sub("[^/]*$", "", sub("[?#].*$", "", page_url))), "/")[[1]]; parts <- parts[nzchar(parts)]
  for (seg in strsplit(rel, "/")[[1]]) { if (seg == "..") parts <- utils::head(parts, -1) else if (seg != "." && nzchar(seg)) parts <- c(parts, seg) }
  paste0(origin, "/", paste(parts, collapse = "/")) }
# the address DownloadReport('summary', 'csv') requests; filled in after the page's script was read (NULL until then)
# (read 2026-11-10 13:12 UTC: case 'summary': url = '../summary_' + electionID + '.' + format; the browser adds a ?v=<time>
# cache-buster, which is left out). The rule reads the prefix from the function text, so a changed script is followed.
NJ_SALEM_REPORT_RULE <- function(fn, eid) { pre <- str_first(fn, "case 'summary':\\s*url = '([^']+)' \\+ electionID \\+ '\\.' \\+ format"); if (is.na(pre) || is.na(eid)) NULL else paste0(pre, eid, ".csv") }

# ---- R16: Pennsylvania's Report Center (electionreturns.pa.gov, Imperva in front; BRIEF section 8 names it) ---------------
PAD <- file.path(FEEDS, "pa_reportcenter"); dir.create(PAD, showWarnings = FALSE)
r5_pa <- function() {
  log_line("R16", "PA: the Report Center with the plain client string; an incident page or a refusal ends the attempt for the run")
  base <- "https://www.electionreturns.pa.gov"
  r5_delay[[r5_host(base)]] <<- 3   # slower than the limit asks: one request every three seconds to this host
  tm <- r5_terms("R16", "PA", base); if (!tm$proceed) return(invisible(NULL))
  pf <- file.path(PAD, "pa_reportcenter_page.html")
  r <- r5_get(paste0(base, "/ReportCenter/Reports"), pf, "R16", "PA", "Report Center page (read for the application's data calls and its terms links)"); if (!isTRUE(r$ok)) return(invisible(NULL))
  body <- paste(readLines(pf, warn = FALSE, encoding = "UTF-8"), collapse = " ")
  src <- unique(sub("(?is)^<script\\b[^>]*?src\\s*=\\s*[\"']([^\"']+)[\"'].*$", "\\1", unlist(regmatches(body, gregexpr("(?is)<script\\b[^>]*?src\\s*=\\s*[\"'][^\"']+[\"']", body, perl = TRUE))), perl = TRUE))
  log_line("R16", "PA Report Center page:", file.size(pf), "bytes | scripts it loads:", length(src)); print(src)
  a <- r5_anchors(pf, paste0(base, "/ReportCenter/Reports")); ta <- a[grepl("polic|terms|privacy|security|disclaim", paste(href, text), ignore.case = TRUE)]; print(a[grepl("polic|terms|privacy|security|disclaim|feed|export|download", paste(href, text), ignore.case = TRUE)])
  # the terms pages the application's own footer links (Commonwealth policies), read before any data call
  for (i in seq_len(min(nrow(ta), 4))) { h <- ta$href[i]; if (!grepl("^https://", h)) next
    if (r5_host(h) != r5_host(base)) { t2 <- r5_terms("R16", "PA", sub("^(https?://[^/]+).*$", "\\1", h)); if (!t2$proceed) next }
    r5_get(h, file.path(PAD, sprintf("pa_terms_%d.html", i)), "R16", "PA", paste0("terms page the Report Center links: ", ta$text[i])) }
  # the application's own scripts (same host, not the vendor libraries), read for the addresses of its data calls
  app <- src[!grepl("jquery|angular(\\.min)?\\.js|angular-|bootstrap|modernizr|respond|kendo|highcharts|d3\\.|moment|polyfill|gtag|google|analytics", src, ignore.case = TRUE)]
  app <- vapply(app, function(z) nj_abs(z, paste0(base, "/ReportCenter/Reports")), character(1)); app <- app[r5_host(app) == r5_host(base)]
  for (i in seq_len(min(length(app), 14))) { jf <- file.path(PAD, sprintf("pa_app_%02d.js", i))
    r <- r5_get(app[i], jf, "R16", "PA", paste0("application script ", basename(sub("[?#].*$", "", app[i])))); if (isTRUE(r$refused)) return(invisible(NULL))
    if (isTRUE(r$ok)) { jt <- paste(readLines(jf, warn = FALSE, encoding = "UTF-8"), collapse = "\n"); jt <- iconv(jt, "UTF-8", "UTF-8", sub = "")
      calls <- unique(unlist(regmatches(jt, gregexpr("api/[A-Za-z]+/[A-Za-z]+[^\"' )]{0,160}", jt)))); if (length(calls)) { log_line("R16", "PA data-call addresses in", basename(jf), ":", length(calls)); print(utils::head(calls, 60)) } } }
  pa_data_calls(base)
  invisible(NULL)
}
# the Report Center's data calls for the 2026 general election; filled in after the application's scripts were read
pa_data_calls <- function(base) invisible(NULL)

# ---- R16: one logged test of every other official results host that was excluded only for its bot protection -----------
R16D <- file.path(FEEDS, "r16_tests"); dir.create(R16D, showWarnings = FALSE)
r5_hosts <- function() {
  log_line("R16", "one logged test of each other host: robots.txt first (the terms), then the results address, with the plain client string")
  tests16 <- list(
    list(state = "OK", what = "State Election Board results application, .gov host", url = "https://results.okelections.gov/OKER/?elecDate=20261103"),
    list(state = "OK", what = "State Election Board results application, .us host (the address the Board's page links)", url = "https://results.okelections.us/OKER/?elecDate=20261103"),
    list(state = "MI", what = "SOS vote history site, 11-3-2026 general", url = "https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026"),
    list(state = "MI", what = "mielections.us 2026 general results page", url = "https://mielections.us/election/results/2026GEN_CENR.html"),
    list(state = "NY", what = "State BOE election night reporting application", url = "https://nyenr.elections.ny.gov/"),
    list(state = "OH", what = "liveresults All Results download", url = "https://liveresults.ohiosos.gov/Api/v1/download?filename=GeneralElectionXlsFile"),
    list(state = "WI", what = "WEC election results page", url = "https://elections.wi.gov/elections/election-results"),
    list(state = "TN", what = "SOS election results page", url = "https://sos.tn.gov/elections/results"))
  for (z in tests16) {
    tm <- r5_terms("R16", z$state, sub("^(https?://[^/]+).*$", "\\1", z$url)); if (!tm$proceed) next
    dest <- file.path(R16D, paste0(tolower(z$state), "_", gsub("[^a-z0-9]+", "_", tolower(r5_host(z$url))), ".bin"))
    r <- r5_get(z$url, dest, "R16", z$state, z$what)
    if (isTRUE(r$ok)) log_line("R16", z$state, "the host ANSWERED the plain client:", r$bytes, "bytes,", r$ctype, "| kept in the cache for the converter:", dest)
  }
  invisible(NULL)
}
run_round5 <- function() {
  if ("nj" %in% R5_STEPS) r5_nj() else if ("njpages" %in% R5_STEPS) r5_nj_pages()
  if ("pa" %in% R5_STEPS) r5_pa()
  if ("hosts" %in% R5_STEPS) r5_hosts()
  if (file.exists(R5_LOG)) { x <- fread(R5_LOG, colClasses = "character", sep = ","); x <- x[run_id == RUN_ID]; log_line("ROUND5", "requests of this run:", nrow(x), "| made", sum(x$requested == "TRUE"), "| refused", sum(x$refused == "TRUE"), "| withheld", sum(x$requested != "TRUE"), "| hosts stopped:", paste(r5_blocked, collapse = ", ")) }
}
# =================================================================================================================
# ROUND 6 (2026-11-10; analysis requests R19 (D10), R20 and R21): the terms pages of the New Jersey county sites, the
# county map of Pennsylvania, Wisconsin, Michigan, Oklahoma and New York, and Pennsylvania's county results files.
# Every request goes through r5_get (the fixed client string, a fresh handle, no added header, one request per second per
# host or the robots.txt crawl delay, one try, a refusal stops the host). Only official sources are requested: the
# state's own list of county election offices, the county sites that list names, and the results platform a county
# site itself links. Raw responses stay in substack/data/cache/feeds_2026/round6/ (gitignored).
# =================================================================================================================
R6D <- file.path(FEEDS, "round6"); dir.create(R6D, showWarnings = FALSE)
R6_REFRESH <- identical(Sys.getenv("R6_REFRESH"), "1")
r6_origin <- function(u) sub("^(https?://[^/?#]+).*$", "\\1", u)
r6_slug <- function(x) gsub("^_|_$", "", gsub("[^A-Za-z0-9]+", "_", x))
# one cached page: requested once (kept on disk; R6_REFRESH=1 asks again), robots.txt of the host read first
r6_page <- function(url, file, id, state, what, min_bytes = 1) {
  dest <- file.path(R6D, file); dest_url_ <- url
  sl_ <- r5_second_limit_on_disk(url); if (nzchar(sl_)) return(list(ok = FALSE, cached = FALSE, file = dest, status = NA_integer_, why = sl_, refused = FALSE, closed = TRUE))   # R24: not requested, and a cached copy is not read
  if (file.exists(dest) && file.size(dest) >= min_bytes && !R6_REFRESH) return(list(ok = TRUE, cached = TRUE, file = dest, status = 200L, html = is_html_body(dest)))
  # a host that refused the script in any earlier run is not asked again by this block (the switch R6_RETRY is retired, D17)
  if (!(url %in% R26_PAGE_REASK) && !is.null(r5_prev) && nrow(r5_prev[r5_host(url) == r5_host(dest_url_) & refused == "TRUE"])) return(list(ok = FALSE, cached = FALSE, file = dest, status = NA_integer_, why = "the host refused the script in an earlier run; not asked again", refused = TRUE))
  # an address that answered an earlier run with an error status (a dead link, HTTP 404 or 5xx) is not asked again either
  if (!R6_REFRESH && !is.null(r5_prev)) { pe <- r5_prev[url == dest_url_ & requested == "TRUE" & !(status %in% c("200")) & !is.na(status) & nzchar(status)]; if (nrow(pe)) return(list(ok = FALSE, cached = FALSE, file = dest, status = suppressWarnings(as.integer(utils::tail(pe$status, 1))), why = paste0("HTTP ", utils::tail(pe$status, 1), " in an earlier run; not asked again"))) }
  tm <- r5_terms(id, state, r6_origin(url)); if (!tm$proceed) return(list(ok = FALSE, cached = FALSE, file = dest, status = NA_integer_, why = tm$text, refused = TRUE))
  r <- r5_get(url, dest, id, state, what, min_bytes); r$file <- dest; r$cached <- FALSE; r
}
r6_raw <- function(path) { n <- file.size(path); if (is.na(n) || n == 0) return(""); x <- readBin(path, "raw", n); x <- x[x != as.raw(0)]; b <- rawToChar(x); Encoding(b) <- "bytes"; b <- iconv(b, "UTF-8", "UTF-8", sub = ""); if (is.na(b)) "" else b }
r6_text <- function(path) { if (identical(r5_magic(path, 4), "%PDF")) return(tryCatch(gsub("\\s+", " ", paste(pdftools::pdf_text(path), collapse = " ")), error = function(e) ""))
  b <- r6_raw(path); b <- gsub("(?is)<(script|style)\\b.*?</\\1>", " ", b, perl = TRUE); b <- gsub("<[^>]*>", " ", b); b <- gsub("&nbsp;|&#160;", " ", b); b <- gsub("&amp;", "&", b); gsub("\\s+", " ", b) }
# the clauses on automated access (the dispatcher's list of 2026-11-10): the passages are written out and read by the
# analysis agent; a site whose terms forbid automated access is entered in R6_TERMS_FORBID below and is then skipped
R6_TERMS_RE <- "robot|automat|scrap|crawl|spider|\\bbots?\\b|harvest|data[- ]mining"
r6_passages <- function(txt) { m <- gregexpr(R6_TERMS_RE, txt, ignore.case = TRUE, perl = TRUE)[[1]]; if (m[1] < 0) return(character())
  st <- pmax(1, m - 220); en <- pmin(nchar(txt), m + 260); keep <- c(TRUE, diff(m) > 300); unique(trimws(substring(txt, st[keep], en[keep]))) }
# policy links of a page: terms or conditions first, then disclaimer or legal notice, then a site policy, then privacy
r6_policy_links <- function(path, page_url) { a <- r5_anchors(path, page_url); if (!nrow(a)) return(a[, rank := integer()])
  t <- trimws(gsub("&amp;", "&", a$text))
  a[, rank := fifelse(grepl("^(website |site |web )?terms\\b|terms (of|and|&) (use|service|conditions)|conditions of use|user agreement", t, ignore.case = TRUE), 1L,
              fifelse(grepl("disclaimer|legal notice|^legal$|copyright notice|(web ?site|site|web|internet|online|linking|use) polic|^polic(y|ies)$|policies (and|&) |^notices$", t, ignore.case = TRUE), 2L,
              fifelse(grepl("privacy", t, ignore.case = TRUE), 3L, 9L)))]
  a <- a[rank < 9L & nchar(t[seq_len(.N)]) <= 70 & grepl("^https?://", href) & !grepl("\\.(docx?|xlsx?)([?#].*)?$|mailto:|facebook|twitter|google|adobe|youtube|instagram|linkedin|civicplus\\.com|granicus\\.com|revize\\.com", href, ignore.case = TRUE)]
  setorder(a, rank); unique(a, by = "href") }
r6_scan_rows <- list()
# the terms scan of one site: robots.txt, the page that names the results source (or the site's front page), one terms or
# policy page that page links; returns the row written to output/terms_scan_2026.csv
r6_site_terms <- function(id, state, site, page_url, key = r6_slug(paste(state, site)), page_file = NULL) {
  o <- r6_origin(page_url); host <- r5_host(page_url)
  row <- data.table(state = state, site = site, host = host, page = page_url, robots = "", page_status = NA_integer_, policy_links = 0L, policy_text = "", policy_url = "", policy_status = NA_integer_, policy_bytes = NA_real_, hits = NA_integer_, passages = "", forbids_automated = NA, note = "")
  pg <- if (!is.null(page_file) && file.exists(page_file)) list(ok = TRUE, file = page_file, status = 200L) else r6_page(page_url, paste0("page_", key, ".html"), id, state, paste(site, "site page (read for its results link and its terms or policy link)"))
  row$robots <- if (!is.null(r5_robots[[host]])) r5_robots[[host]]$text else "robots.txt read in an earlier run (page in the cache)"
  if (!isTRUE(pg$ok)) { row$page_status <- pg$status; row$note <- paste("page not served:", if (!is.null(pg$why)) pg$why else paste("HTTP", pg$status)); r6_scan_rows[[length(r6_scan_rows) + 1]] <<- row; return(row) }
  row$page_status <- 200L
  pl <- r6_policy_links(pg$file, page_url); row$policy_links <- nrow(pl)
  if (!nrow(pl)) { ptxt <- r6_text(pg$file); ps <- r6_passages(ptxt); row$note <- "the page links no terms, disclaimer, policy or privacy page; the page's own text was searched instead"; row$hits <- length(ps); row$passages <- substr(paste(ps, collapse = " || "), 1, 1800); r6_scan_rows[[length(r6_scan_rows) + 1]] <<- row; return(row) }
  row$policy_text <- pl$text[1]; row$policy_url <- pl$href[1]
  pp <- r6_page(pl$href[1], paste0("terms_", key, ".html"), id, state, paste0(site, " terms or policy page: ", substr(pl$text[1], 1, 60)))
  row$policy_status <- pp$status
  if (isTRUE(pp$ok)) { row$policy_bytes <- file.size(pp$file); ptxt <- r6_text(pp$file); ps <- r6_passages(ptxt); row$hits <- length(ps); row$passages <- substr(paste(ps, collapse = " || "), 1, 1800) } else row$note <- paste("terms page not served:", if (!is.null(pp$why)) pp$why else paste("HTTP", pp$status))
  r6_scan_rows[[length(r6_scan_rows) + 1]] <<- row; row
}
r6_scan_write <- function() { f <- file.path(OUT, "terms_scan_2026.csv"); new <- if (length(r6_scan_rows)) rbindlist(r6_scan_rows, fill = TRUE) else NULL; old <- if (file.exists(f)) fread(f, colClasses = "character", sep = ",") else NULL
  if (is.null(new)) return(invisible(NULL)); new <- new[, lapply(.SD, as.character)]; if (!is.null(old)) old <- old[!paste(state, site) %in% paste(new$state, new$site)]
  x <- rbind(old, new, fill = TRUE); x[, forbids_automated := toupper(host) %in% toupper(R6_TERMS_FORBID)]
  cl_ <- function(u) vapply(u, function(z) !is.na(z) && nzchar(z) && nzchar(r5_second_limit_on_disk(z)), logical(1), USE.NAMES = FALSE); x[, second_limit := fifelse(cl_(page), r5_host(page), fifelse(cl_(policy_url), r5_host(policy_url), ""))]   # R27: by path, under the settled limit
  setorder(x, state, site); fwrite(x, f); log_line("ROUND6", "terms scan written:", f, "|", nrow(x), "sites |", sum(as.integer(x$hits) > 0, na.rm = TRUE), "with a passage that matches the search") }
# Sites whose terms forbid automated access (entered after the passages of output/terms_scan_2026.csv were read; such a
# host is never requested for a results file, and a cached code fetch from it is deleted):
R6_TERMS_FORBID <- c(
  # Susquehanna County, PA (terms of use read 2026-11-10: "You agree not to access our web site by any means other than
  # through the interface provided by us ... the robots.txt file is the only means by which robots are authorized to access
  # our web site"): the cautious reading is that the terms forbid a script; no results file is requested from the site
  "www.susqco.com")
# ---- R27 (round 7, 2026-11-12): the second limit as settled, what it reopens, and what stays closed ------------------------
# Every robots.txt in the cache is parsed again under the settled wording (no request). The record of round 6 (nine hosts
# closed on 2026-11-10) is frozen once as output/second_limit_round6_record.csv and never rewritten; the ids r24_ describe it.
# output/second_limit_2026.csv is rewritten: one row per host whose robots.txt names Claude-User, Claude-Web or
# anthropic-ai, with the heading read for the naming group, the list's Disallow rules and the status under the settled
# limit. What follows from the status, all at no request:
# (1) a cached page whose own address a closing group disallows is set aside in round6/closed_second_limit/ (kept, never
#     read); a page set aside in round 6 whose address is no longer closed is moved back;
# (2) a county reconnaissance row closed in round 6 whose county site is no longer closed is rebuilt from the pages moved
#     back (the map step, cache first);
# (3) a county results file set aside in round 6 is moved back when the file's OWN address is not closed (BRIEF section 8:
#     "a file on a host with no such group is read wherever its address was found"); a file whose own address is closed is
#     set aside;
# (4) the terms scan's column second_limit is recomputed by path.
r6_second_limit_hosts <- function() { fs <- list.files(TERMS, pattern = "_robots\\.txt$", full.names = TRUE); out <- list()
  for (f in fs) { ai <- tryCatch(r5_ai_rules(r5_robots_groups(f)), error = function(e) NULL); if (is.null(ai) || (!length(ai$agents) && !length(ai$training_agents))) next
    every <- any(ai$disallow == "/") && !length(ai$allow)
    out[[length(out) + 1]] <- data.table(host = sub("_robots\\.txt$", "", basename(f)), agents_named = paste(ai$agents, collapse = ", "), heading = substr(ai$heading, 1, 200), disallow = paste(utils::head(unique(ai$disallow), 12), collapse = " , "),
      agents_in_training_list = paste(ai$training_agents, collapse = ", "), training_heading = substr(ai$training_heading, 1, 200), training_list_disallow = paste(utils::head(ai$training_disallow, 4), collapse = " , "),
      status = if (every) "closed for every path" else if (length(ai$disallow)) "closed for the paths its list disallows" else if (length(ai$agents)) "open: the naming group disallows nothing" else "open: named only in a list the file presents as training crawlers",
      basis = if (length(ai$agents)) sprintf("a group names %s outside a list the file presents as training crawlers (heading in force: \"%s\")", paste(ai$agents, collapse = ", "), substr(ai$heading, 1, 80)) else sprintf("%s named only under the heading \"%s\"; no group names Claude-User", paste(ai$training_agents, collapse = ", "), substr(ai$training_heading, 1, 120)),
      training_list_basis = if (!length(ai$training_agents)) "" else if (identical(trimws(ai$training_heading), R8_CLOUDFLARE_HEADING)) "D24: Cloudflare's managed heading, exact" else "D24: host named in the script with its heading quoted (R8_NAMED_TRAINING)", d24_note = ai$d24_note) }
  if (length(out)) rbindlist(out) else data.table(host = character(), agents_named = character(), heading = character(), disallow = character(), agents_in_training_list = character(), training_heading = character(), training_list_disallow = character(), status = character(), basis = character(), training_list_basis = character(), d24_note = character()) }
r6_second_limit <- function() { slf <- file.path(OUT, "second_limit_2026.csv"); f6 <- file.path(OUT, "second_limit_round6_record.csv")
  if (!file.exists(f6) && file.exists(slf) && !("status" %in% names(fread(slf, colClasses = "character", sep = ",", nrows = 1)))) { file.copy(slf, f6); log_line("R27", "the round 6 record of the second limit is frozen as", f6) }
  H <- r6_second_limit_hosts(); old6 <- if (file.exists(f6)) fread(f6, colClasses = "character", sep = ",")[, .(host, closed_round6_utc = closed_utc)] else data.table(host = character(), closed_round6_utc = character())
  H <- merge(H, old6, by = "host", all.x = TRUE); H[is.na(closed_round6_utc), closed_round6_utc := ""]
  prev <- if (file.exists(slf)) fread(slf, colClasses = "character", sep = ",") else NULL; H[, reopened_utc := ""]
  if (!is.null(prev) && "reopened_utc" %in% names(prev)) H[, reopened_utc := { v <- prev$reopened_utc[match(host, prev$host)]; fifelse(is.na(v), "", v) }]
  H[nzchar(closed_round6_utc) & status != "closed for every path" & !nzchar(reopened_utc), reopened_utc := r5_now()]
  log_line("R27", "hosts whose robots.txt names Claude-User, Claude-Web or anthropic-ai:", nrow(H), "| closed for every path:", paste(H[status == "closed for every path"]$host, collapse = ", "), "| closed for some paths:", paste(H[status == "closed for the paths its list disallows"]$host, collapse = ", "), "| open (training list only):", paste(H[grepl("^open", status)]$host, collapse = ", "))
  cl <- function(u) vapply(u, function(z) !is.na(z) && nzchar(z) && nzchar(r5_second_limit_on_disk(z)), logical(1), USE.NAMES = FALSE)
  lg <- r6_all_log(); lg <- lg[r5_host(url) %in% H$host]; lg[, host := r5_host(url)]; lg[, robots := grepl("/robots\\.txt$", url)]
  cnt <- lg[, .(robots_requests_sent = sum(robots & requested == "TRUE"), page_requests_sent = sum(!robots & requested == "TRUE"), requests_withheld = sum(requested != "TRUE"), first_request_utc = min(requested_utc), last_page_request_utc = if (any(!robots & requested == "TRUE")) max(requested_utc[!robots & requested == "TRUE"]) else ""), by = host]
  H <- merge(H, cnt, by = "host", all.x = TRUE)
  # (1) cached pages
  cd <- file.path(R6D, "closed_second_limit"); dir.create(cd, showWarnings = FALSE); moved <- 0L; back <- 0L
  pg_ <- unique(lg[!robots & requested == "TRUE" & nzchar(file) & dirname(file) == R6D, .(url, file)])
  for (i in seq_len(nrow(pg_))) { f <- pg_$file[i]; fc <- file.path(cd, basename(f)); closed <- cl(pg_$url[i])
    if (closed && file.exists(f)) { file.rename(f, fc); moved <- moved + 1L }
    if (!closed && file.exists(fc) && !file.exists(f)) { file.rename(fc, f); back <- back + 1L; log_line("R27", "cached page moved back (its address is not closed under the settled limit):", basename(f), "|", pg_$url[i]) } }
  # (2) the county reconnaissance
  rf <- file.path(R6D, "county_recon.csv")
  if (file.exists(rf)) { rc <- fread(rf, colClasses = "character", sep = ","); k <- rc$kind == "closed under the second limit" & !vapply(rc$list_site, function(u) cl(u), logical(1))
    if (any(k)) { log_line("R27", "county reconnaissance rows rebuilt from the cached pages (the county site is not closed under the settled limit):", paste(rc$state[k], rc$county[k], collapse = "; "))
      for (s in unique(rc$state[k])) { old_env <- Sys.getenv("R6_COUNTIES"); Sys.setenv(R6_COUNTIES = paste(rc$county[k & rc$state == s], collapse = ",")); r6_map_state(s, rc$county[k & rc$state == s], id = "R27"); Sys.setenv(R6_COUNTIES = old_env) }
      r6_map_write() } }
  # (3) county results files
  wd_n <- 0L; wb_n <- 0L
  for (d in list.dirs(FEEDS, recursive = FALSE)) { mf <- list.files(d, pattern = "_code_fetch_meta\\.csv$", full.names = TRUE); if (!length(mf)) next
    m <- fread(mf[1], colClasses = "character"); if (!all(c("note", "file", "url") %in% names(m))) next
    wd <- file.path(d, "withdrawn_second_limit"); wf <- file.path(wd, "withdrawn_meta.csv")
    if (file.exists(wf)) { w <- fread(wf, colClasses = "character"); kb <- !cl(w$url)
      for (i in which(kb)) { f <- file.path(wd, w$file[i]); if (file.exists(f) && !file.exists(file.path(d, w$file[i]))) { file.rename(f, file.path(d, w$file[i])); wb_n <- wb_n + 1L
          r_ <- w[i][, withdrawn_utc := NULL]; r_[, note := paste0(note, "; round 7 (R27): set aside on 2026-11-10 under the round 6 wording, returned on ", r5_now(), ": the file's own host has no closing group")]
          m <- rbind(m[county != r_$county], r_, fill = TRUE); log_line("R27", w$county[i], "county file", w$file[i], "returned to the code's sources: its own address", w$url[i], "is not closed under the settled limit") } }
      fwrite(w[!kb], wf) }
    k <- cl(m$url)
    if (any(k)) { dir.create(wd, showWarnings = FALSE); for (i in which(k)) { f <- file.path(d, m$file[i]); if (file.exists(f)) file.rename(f, file.path(wd, m$file[i])); wd_n <- wd_n + 1L; log_line("R27", m$county[i], "county file", m$file[i], "set aside: its own address is closed under the settled limit") }
      fwrite(rbind(if (file.exists(wf)) fread(wf, colClasses = "character") else NULL, m[k][, withdrawn_utc := r5_now()], fill = TRUE), wf) }
    if ("county" %in% names(m)) setorder(m, county); fwrite(m[!k], mf[1]) }
  # (4) the terms scan
  tf <- file.path(OUT, "terms_scan_2026.csv")
  if (file.exists(tf)) { x <- fread(tf, colClasses = "character", sep = ","); x[, second_limit := fifelse(cl(page), r5_host(page), fifelse(cl(policy_url), r5_host(policy_url), ""))]; fwrite(x, tf); log_line("R27", "terms scan rows resting on an address closed under the settled limit:", sum(nzchar(x$second_limit)), "|", paste(x[nzchar(second_limit), paste(state, site)], collapse = "; ")) }
  fwrite(H[order(status, host)], slf)
  log_line("R27", "record written: output/second_limit_2026.csv |", nrow(H), "hosts | cached pages set aside:", moved, "| moved back:", back, "| county files set aside:", wd_n, "| returned:", wb_n); print(H[, .(host, agents_named, agents_in_training_list, status)]) }
# ---- the state lists of county election offices (the official source of every county site address) ----------------------
R6_LISTS <- list(NJ = "https://www.nj.gov/state/elections/vote-county-election-officials.shtml",
                 PA = "https://www.pa.gov/agencies/vote/contact-us/contact-your-election-officials",
                 OK = "https://oklahoma.gov/elections/about-us/county-election-boards.html")   # the link the State Election Board's own page carries (read 2026-11-10)
# Wisconsin, Michigan, New York, Oklahoma: the page of the state election authority from which its list of county
# election offices is reached. The Wisconsin, Michigan (MVIC) and New York hosts refused the script twice on 2026-11-10
# (round 5), so r6_page does not ask them again; the Michigan SOS page on www.michigan.gov and the Oklahoma State
# Election Board page on oklahoma.gov are read for the link to their county lists.
# (For the three closed hosts only the host's front page is named: no address on them was requested, so none is asserted.)
R6_LIST_FINDERS <- list(WI = "https://elections.wi.gov/", MI = "https://www.michigan.gov/sos/elections/election-results-and-data", MI2 = "https://mvic.sos.state.mi.us/",
                        NY = "https://elections.ny.gov/", OK = "https://oklahoma.gov/elections/support.html")
r6_lists <- function() { for (s in names(R6_LISTS)) { r <- r6_page(R6_LISTS[[s]], paste0("list_", s, ".html"), "R20", s, "the state's list of county election offices")
    if (isTRUE(r$ok)) { a <- r5_anchors(r$file, R6_LISTS[[s]]); log_line("R20", s, "list page:", file.size(r$file), "bytes |", nrow(a), "anchors"); fwrite(a, file.path(R6D, paste0("list_", s, "_anchors.csv"))) } }
  fr <- list()
  for (s in names(R6_LIST_FINDERS)) { u <- R6_LIST_FINDERS[[s]]; r <- r6_page(u, paste0("listfinder_", s, ".html"), "R20", substr(s, 1, 2), "the state election authority's page (read for its list of county election offices)")
    a <- if (isTRUE(r$ok)) r5_anchors(r$file, u) else NULL; ca <- if (!is.null(a)) a[grepl("county (clerk|election|board)|clerks?\\b|county-election|county-boards|local.*election official", paste(text, href), ignore.case = TRUE)] else NULL
    log_line("R20", s, "list finder", u, "|", if (isTRUE(r$ok)) paste("served,", nrow(a), "anchors,", nrow(ca), "naming county clerks or county election boards") else paste("not served:", if (!is.null(r$why)) r$why else paste("HTTP", r$status)))
    if (!is.null(ca) && nrow(ca)) print(utils::head(ca[, .(text = substr(text, 1, 60), href = substr(href, 1, 120))], 12))
    fr[[s]] <- data.table(state = substr(s, 1, 2), page = u, served = isTRUE(r$ok), answer = if (isTRUE(r$ok)) "served" else if (!is.null(r$why)) r$why else paste("HTTP", r$status), county_list_links = if (!is.null(ca) && nrow(ca)) paste(utils::head(unique(ca$href), 6), collapse = " ; ") else "") }
  fwrite(rbindlist(fr), file.path(R6D, "list_finders.csv")) }
# the county entries of a state list: county name and the county election office's (NJ: the county clerk's) site address
# Round 6, dispatch 2 (R22): Michigan and Wisconsin. The state lists of county clerks sit on hosts that refused the script
# twice on 2026-11-10 (mvic.sos.state.mi.us, elections.wi.gov), so each county election office is found from the county
# government's own site: the address below was found by a web search on 2026-11-10 (no request to the county host) and is
# confirmed on the site itself, because the map step reads it through the guarded requester and keeps the county only
# when the page served names the county (r6_map_state: "site confirmed"). Counties in the order of R22: the counties
# of the treated seats and of their first controls first.
R6_COUNTY_SITES <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|county|site
MI|Washtenaw|https://www.washtenaw.org/304/Elections
MI|Kalamazoo|https://www.kalcounty.gov/1186/Election-Results
WI|Ozaukee|https://www.co.ozaukee.wi.us/162/Election-Information
WI|Washington|https://www.washcowisco.gov/
WI|Dodge|https://co.dodge.wi.gov/
WI|Fond du Lac|https://www.fdlco.wi.gov/departments/departments-a-e/county-clerk/election-results
WI|Kenosha|https://www.kenoshacountywi.gov/electionresults
WI|Racine|https://www.racinecounty.gov/
WI|Manitowoc|https://www.manitowoccountywi.gov/
WI|Sheboygan|https://www.sheboygancounty.com/
WI|Calumet|https://www.calumetcounty.org/
WI|Pierce|https://www.co.pierce.wi.us/
WI|St. Croix|https://www.sccwi.gov/
)")
r6_list_counties <- function(s) { if (s %in% R6_COUNTY_SITES$state) return(R6_COUNTY_SITES[state == s][, list_text := "the county government's own site (address found by web search, confirmed on the site)"])
  f <- file.path(R6D, paste0("list_", s, ".html")); if (!file.exists(f)) return(NULL)
  b <- paste(readLines(f, warn = FALSE, encoding = "UTF-8"), collapse = " "); b <- iconv(b, "UTF-8", "UTF-8", sub = "")
  hrefs <- function(z) { m <- regmatches(z, gregexpr("<a\\b[^>]*?href\\s*=\\s*\"((?:https?:)?//[^\"]+)\"[^>]*>(.*?)</a>", z, perl = TRUE))[[1]]; data.table(href = sub("^//", "https://", gsub("&amp;", "&", sub("^<a\\b[^>]*?href\\s*=\\s*\"([^\"]+)\".*$", "\\1", m, perl = TRUE))), text = trimws(gsub("<[^>]*>", " ", sub("^<a\\b[^>]*>(.*)</a>$", "\\1", m, perl = TRUE)))) }
  if (s == "PA") { ch <- strsplit(b, "class=\"cmp-accordion__item\"", fixed = FALSE)[[1]][-1]
    return(rbindlist(lapply(ch, function(z) { nm <- str_first(z, "cmp-accordion__title\">\\s*([^<]+?)\\s+County\\s*<"); a <- hrefs(z); a <- a[!grepl("mailto:", href)]; w <- a[grepl("website", text, ignore.case = TRUE)]; if (!nrow(w)) w <- a
      data.table(state = "PA", county = nm, site = if (nrow(w)) w$href[1] else NA_character_, list_text = if (nrow(w)) w$text[1] else NA_character_) }))[!is.na(county)]) }
  if (s == "NJ") { ch <- strsplit(b, "<div class=\"card\">", fixed = TRUE)[[1]][-1]
    return(rbindlist(lapply(ch, function(z) { nm <- str_first(z, "card-link[^>]*>\\s*([A-Za-z .]+?)\\s+County\\s*<"); z <- gsub("<!--.*?-->", " ", z, perl = TRUE); k <- regexpr("<strong>\\s*County Clerk", z); if (k < 0) return(NULL); zz <- substr(z, k, nchar(z)); e <- regexpr("col-sm-4", zz); if (e > 0) zz <- substr(zz, 1, e); a <- hrefs(zz)
      data.table(state = "NJ", county = nm, site = if (nrow(a)) a$href[1] else NA_character_, list_text = "County Clerk: Website") }))[!is.na(county)]) }
  NULL }
# ---- D10 (ruling W47): the terms or policy page of each New Jersey county site, before the New Jersey block runs again ----
# The Clarity counties' and Salem's results applications carry no terms link of their own (the cached Salem page links
# none; no Clarity application page is in the cache, and the Clarity host is closed to the script on 2026-11-10 by the
# guard, so none is requested), so the county site is the County Clerk's site as the Division of Elections lists it.
R6_NJ_COUNTIES <- c("Atlantic", "Burlington", "Cape May", "Cumberland", "Gloucester", "Mercer", "Monmouth", "Morris", "Ocean", "Somerset", "Union", "Salem")
r6_njterms <- function() { L <- r6_list_counties("NJ"); if (is.null(L)) { log_line("D10", "NJ list of county election officials not in the cache; run the step lists first"); return(invisible(NULL)) }
  L <- L[county %in% R6_NJ_COUNTIES]; log_line("D10", "NJ county clerk sites from the Division of Elections list:", nrow(L), "of", length(R6_NJ_COUNTIES)); print(L[, .(county, site)])
  for (i in seq_len(nrow(L))) if (!is.na(L$site[i])) r6_site_terms("D10", "NJ", paste(L$county[i], "County Clerk"), L$site[i]) }
# ---- R20: the county map ---------------------------------------------------------------------------------------------------
# For every county of a needed district: the county election office's page (from the state list), the results page it
# links (followed up to two links deep on the county's own site), and the results source that page names: a results
# application (Clarity, LiveVoterTurnout or another host), a results file (PDF or other) or only a page.
R6_PLATFORM_RE <- "clarityelections\\.com|livevoterturnout\\.com|electionresults|election-results|electionreturns|pollresults\\.net|electionreporting\\.com|enr\\.|results\\.|electionstats|scytl|civicplus.*result|elections?[a-z]*\\.[a-z]+/.*result"
r6_link_table <- function(path, page_url) { a <- r5_anchors(path, page_url); b <- tryCatch(paste(readLines(path, warn = FALSE, encoding = "UTF-8"), collapse = " "), error = function(e) ""); b <- iconv(b, "UTF-8", "UTF-8", sub = "")
  fr <- unique(unlist(regmatches(b, gregexpr("https?:(//|\\\\/\\\\/)[^\"' <>\\\\)]*(clarityelections\\.com|livevoterturnout\\.com|pollresults\\.net|electionreporting\\.com)[^\"' <>\\\\)]*", b, perl = TRUE))))
  if (length(fr)) a <- rbind(a, data.table(href = gsub("&amp;", "&", fr), text = "(address in the page source: frame or script)"))
  a <- a[grepl("^https?://", href)]; z <- gsub("[-_]+|%20", " ", iconv(paste(a$text, sub("^https?://[^/]+", "", a$href)), "UTF-8", "ASCII", sub = " "))
  a[, `:=`(platform = grepl("clarityelections\\.com|livevoterturnout\\.com|pollresults\\.net|electionreporting\\.com", href, ignore.case = TRUE),
           file = grepl("\\.(pdf|csv|xlsx?|zip|txt)([?#].*)?$|DocumentCenter/View|showpublisheddocument|showdocument|/ArchiveCenter/ViewFile|/files/|/Documents/", href, ignore.case = TRUE),
           res = grepl("result|returns|election night|tabulat|canvass|summary|grand totals|vote totals|unofficial", z, ignore.case = TRUE) & !grepl("/events?/|deadline|calendar|/news/|drop box|return(ing)? your|agenda|minutes", z, ignore.case = TRUE),
           cur = grepl("2026|general|november|nov\\b|unofficial|current|live|election night", z, ignore.case = TRUE),
           old = grepl("archiv|past|previous|prior|histor|primary|special|20(0[0-9]|1[0-9]|2[0-5])", z, ignore.case = TRUE))]
  a[, score := 4L * platform + 2L * (res & cur) + 1L * res + 1L * cur - 2L * old + 2L * grepl("^(current |unofficial |live )?election (night )?(results|returns)$|^results$", trimws(text), ignore.case = TRUE)]; unique(a, by = "href") }
r6_map_rows <- list()
# breadth-first over the counties (depth 0 for every county, then depth 1, then depth 2), so that a site's crawl delay
# (ten seconds on many county sites) is spent on the other counties' requests and never shortened
r6_map_state <- function(s, counties, id = "R20") { L <- r6_list_counties(s); if (is.null(L)) return(invisible(NULL)); L <- L[county %in% counties & !is.na(site)]
  only_ <- trimws(strsplit(Sys.getenv("R6_COUNTIES", ""), ",")[[1]]); if (length(only_)) L <- L[county %in% only_]   # dispatch 2: a named subset (the pages in the cache are reused; only links not yet followed are requested)
  log_line("R20", s, "counties needed:", length(counties), "| in the state list with a site:", nrow(L), "| not in the list:", paste(setdiff(counties, L$county), collapse = ", "))
  S <- lapply(seq_len(nrow(L)), function(i) list(out = data.table(state = s, county = L$county[i], list_site = L$site[i], site_host = r5_host(L$site[i]), robots = "", pages_read = 0L, results_page = "", kind = "", source_links = "", file_links = "", note = ""), cur = L$site[i], seen = character(), done = FALSE, key = r6_slug(paste(s, L$county[i]))))
  for (depth in 0:2) for (i in seq_along(S)) { z <- S[[i]]; if (z$done) next
    pg <- r6_page(z$cur, if (depth == 0) sprintf("map_%s_0.html", z$key) else sprintf("map_%s_%d_%s.html", z$key, depth, substr(digest::digest(z$cur), 1, 8)), id, s, sprintf("%s County election office page (depth %d; read for its results source)", z$out$county, depth))
    if (depth == 0) z$out$robots <- if (!is.null(r5_robots[[z$out$site_host]])) r5_robots[[z$out$site_host]]$text else "read in an earlier run"
    if (!isTRUE(pg$ok)) { z$out$note <- paste0(z$out$note, sprintf("depth %d not served (%s); ", depth, if (!is.null(pg$why) && nzchar(pg$why)) pg$why else paste("HTTP", pg$status))); z$done <- TRUE; S[[i]] <- z; next }
    if (!is_html_body(pg$file) && !grepl("<html|<!DOCTYPE", substr(r6_raw(pg$file), 1, 3000), ignore.case = TRUE)) { z$out$note <- paste0(z$out$note, sprintf("depth %d is a file, not a page; ", depth)); z$out$file_links <- z$cur; z$done <- TRUE; S[[i]] <- z; next }
    # R22: a county site whose address did not come from a state list is kept only when the page served names the county
    if (depth == 0 && s %in% R6_COUNTY_SITES$state) { named <- grepl(paste0(z$out$county, "\\s+County"), r6_text(pg$file), ignore.case = TRUE)
      z$out$note <- paste0(z$out$note, if (named) "site confirmed: the page served names the county; " else "SITE NOT CONFIRMED: the page served does not name the county; "); if (!named) { z$done <- TRUE; S[[i]] <- z; next } }
    z$out$pages_read <- depth + 1L; z$seen <- c(z$seen, z$cur); lt <- r6_link_table(pg$file, z$cur)
    plat <- lt[platform == TRUE]; files <- lt[file == TRUE & res & cur & !old]
    if (nrow(plat) || nrow(files)) { z$out$results_page <- z$cur; z$out$source_links <- paste(utils::head(unique(plat$href), 6), collapse = " ; "); z$out$file_links <- paste(utils::head(unique(c(if (nzchar(z$out$file_links)) strsplit(z$out$file_links, " ; ", fixed = TRUE)[[1]], paste0(files$href, " [", substr(files$text, 1, 60), "]"))), 12), collapse = " ; "); if (nrow(plat)) { z$done <- TRUE; S[[i]] <- z; next } }
    nx <- lt[!platform & !file & res & score >= 1 & !(href %in% z$seen) & !grepl("\\.(pdf|csv|xlsx?|zip)([?#].*)?$", href, ignore.case = TRUE)]; setorder(nx, -score)
    nx_same <- nx[r5_host(href) == z$out$site_host]; nx_other <- nx[r5_host(href) != z$out$site_host & grepl(R6_PLATFORM_RE, href, ignore.case = TRUE)]
    if (nrow(nx_other) && !nzchar(z$out$source_links)) { z$out$results_page <- z$cur; z$out$source_links <- paste(utils::head(nx_other$href, 4), collapse = " ; "); z$done <- TRUE; S[[i]] <- z; next }
    if (!nrow(nx_same)) { z$done <- TRUE; S[[i]] <- z; next }
    z$cur <- nx_same$href[1]; S[[i]] <- z }
  for (z in S) { o <- z$out
    o$kind <- if (grepl("clarityelections", o$source_links)) "Clarity results application" else if (grepl("livevoterturnout", o$source_links)) "LiveVoterTurnout results application" else if (nzchar(o$source_links)) "another results application or page" else if (nzchar(o$file_links)) "results file linked on the county page" else if (o$pages_read == 0L) "county site not served to the script" else "no results source recognised on the pages read"
    r6_map_rows[[length(r6_map_rows) + 1]] <<- o
    if (o$pages_read > 0L) r6_site_terms("R20", s, paste(o$county, "County"), o$list_site, key = r6_slug(paste("map", s, o$county)), page_file = file.path(R6D, sprintf("map_%s_0.html", z$key))) }
  invisible(NULL) }
r6_map_write <- function() { if (!length(r6_map_rows)) return(invisible(NULL)); f <- file.path(R6D, "county_recon.csv"); new <- rbindlist(r6_map_rows, fill = TRUE)[, lapply(.SD, as.character)]; old <- if (file.exists(f)) fread(f, colClasses = "character", sep = ",") else NULL
  if (!is.null(old)) old <- old[!paste(state, county) %in% paste(new$state, new$county)]; x <- rbind(old, new, fill = TRUE); setorder(x, state, county); fwrite(x, f); log_line("R20", "county reconnaissance written:", f, nrow(x), "counties"); print(x[, .N, by = .(state, kind)]) }
# ---- R21: Pennsylvania by county -------------------------------------------------------------------------------------------
# The export kinds the code already converts come first: the LiveVoterTurnout summary CSV (as Salem, D51) and the Clarity
# summary.zip (as the eleven New Jersey counties). The addresses come from the county reconnaissance (the results
# application each county's own election page links), never from a guess. A file that passes its format test is stored in
# substack/data/cache/feeds_2026/pa_counties/ and described in pa_code_fetch_meta.csv there.
PAC <- file.path(FEEDS, "pa_counties"); dir.create(PAC, showWarnings = FALSE)
pa_meta_put <- function(row) { mf <- file.path(PAC, "pa_code_fetch_meta.csv"); old <- if (file.exists(mf)) fread(mf, colClasses = "character") else NULL
  new <- rbind(if (!is.null(old)) old[county != row$county], row[, lapply(.SD, as.character)], fill = TRUE); setorder(new, county); fwrite(new, mf) }
# LiveVoterTurnout: the page's "Download summary CSV" button calls DownloadReport('summary', 'csv'), defined in the page's
# own script LiveResultsScripts_v*.js; that script is read once for the address the button requests (as for Salem, D51)
r6_lvt <- function(id, state, county, page_url, dir, dest_name) { key <- r6_slug(paste(state, county))
  tm <- r5_terms(id, state, r6_origin(page_url)); if (!tm$proceed) return(NULL)
  pf <- file.path(dir, sprintf("page_%s.html", key))
  if (!R6_REFRESH && file.exists(pf) && as.numeric(difftime(Sys.time(), file.mtime(pf), units = "hours")) < 6) log_line(id, state, county, "LiveVoterTurnout page in the cache (read less than six hours ago): no request") else { r <- r5_get(page_url, pf, id, state, paste(county, "LiveVoterTurnout results page (read for its summary CSV button)")); if (!isTRUE(r$ok)) return(NULL) }
  body <- r6_raw(pf); pl <- r6_policy_links(pf, page_url); log_line(id, state, county, "LiveVoterTurnout page:", file.size(pf), "bytes | terms or policy links on the page:", nrow(pl), if (nrow(pl)) paste(pl$href, collapse = " ; ") else "")
  if (!grepl("DownloadReport\\((&#39;|')summary(&#39;|'), ?(&#39;|')csv", body)) { log_line(id, state, county, "no summary CSV button on the page"); return(NULL) }
  js <- str_first(body, "src=['\"]([^'\"]*LiveResultsScripts[^'\"]*)['\"]"); if (is.na(js)) return(NULL)
  jf <- file.path(dir, sprintf("page_%s_LiveResultsScripts.js", key)); r <- r5_get(nj_abs(js, page_url), jf, id, state, paste(county, "page script (read for the address of the summary CSV button)")); if (!isTRUE(r$ok)) return(NULL)
  fn <- str_first(r6_raw(jf), "(?s)(function DownloadReport\\s*\\(.{0,1200})"); eid <- str_first(page_url, "/([0-9]+)/en/")
  rel <- NJ_SALEM_REPORT_RULE(fn, eid); if (is.null(rel)) { log_line(id, state, county, "the page script's DownloadReport does not have the form read for Salem; nothing requested. Function text:", gsub("\\s+", " ", substr(fn, 1, 600))); return(NULL) }
  u <- nj_abs(rel, page_url); tmp <- file.path(dir, paste0("new_", dest_name)); if (file.exists(tmp)) unlink(tmp)
  r <- r5_get(u, tmp, id, state, paste(county, "LiveVoterTurnout summary CSV (the address the page's own DownloadReport function builds)"), 500); if (!isTRUE(r$ok)) return(NULL)
  if (!any(grepl("Contest Name", readLines(tmp, n = 12, warn = FALSE), fixed = TRUE))) { log_line(id, state, county, "the response is not a LiveVoterTurnout summary CSV; discarded"); unlink(tmp); return(NULL) }
  dest <- file.path(dir, dest_name); file.rename(tmp, dest); list(url = u, file = dest, lm = r$lm) }
r6_clarity <- function(id, state, county, link, dir, dest_name) { m <- regmatches(link, regexec("^(https://results\\.enr\\.clarityelections\\.com)/([A-Z]{2})/([A-Za-z_]+)/([0-9]+)", link))[[1]]; if (length(m) < 5) return(NULL)
  base <- m[2]; tm <- r5_terms(id, state, base); if (!tm$proceed) return(NULL)
  vf <- file.path(dir, sprintf("%s_%s_current_ver.txt", state, m[4])); r <- r5_get(sprintf("%s/%s/%s/%s/current_ver.txt", base, m[3], m[4], m[5]), vf, id, state, paste(county, "current_ver.txt (export version)")); if (!isTRUE(r$ok)) return(NULL)
  ver <- tryCatch(trimws(readLines(vf, warn = FALSE)[1]), error = function(e) NA_character_); if (is.na(ver) || !grepl("^[0-9]+$", ver)) return(NULL)
  tmp <- file.path(dir, paste0("new_", dest_name)); if (file.exists(tmp)) unlink(tmp); u <- sprintf("%s/%s/%s/%s/%s/reports/summary.zip", base, m[3], m[4], m[5], ver)
  r <- r5_get(u, tmp, id, state, sprintf("%s Summary CSV export reports/summary.zip (election %s, version %s)", county, m[5], ver), 500); if (!isTRUE(r$ok)) return(NULL)
  inside <- tryCatch(utils::unzip(tmp, list = TRUE)$Name, error = function(e) character()); if (!identical(r5_magic(tmp, 2), "PK") || !any(grepl("summary\\.csv$", inside))) { unlink(tmp); return(NULL) }
  dest <- file.path(dir, dest_name); file.rename(tmp, dest); list(url = u, file = dest, lm = r$lm, version = ver) }
r6_pa <- function() { f <- file.path(R6D, "county_recon.csv"); if (!file.exists(f)) { log_line("R21", "no county reconnaissance in the cache; run the step map first"); return(invisible(NULL)) }
  rc <- fread(f, colClasses = "character", sep = ",")[state == "PA"]; ids <- PA_COUNTY_IDS
  pm <- if (file.exists(file.path(PAC, "pa_code_fetch_meta.csv"))) fread(file.path(PAC, "pa_code_fetch_meta.csv"), colClasses = "character") else data.table(county = character(), fetched_utc = character())
  for (i in seq_len(nrow(rc))) { z <- rc[i]; id <- if (z$county %in% names(ids)) ids[[z$county]] else "R21"
    if (toupper(z$site_host) %in% toupper(R6_TERMS_FORBID)) { log_line(id, "PA", z$county, "skipped: the county site's terms forbid automated access (output/terms_scan_2026.csv)"); next }
    if (!R6_REFRESH && nrow(pm[county == z$county]) && as.numeric(difftime(Sys.time(), as.POSIXct(pm[county == z$county]$fetched_utc[1], format = "%Y-%m-%d %H:%M:%S", tz = "UTC"), units = "hours")) < 6) { log_line(id, "PA", z$county, "county file fetched", pm[county == z$county]$fetched_utc[1], "(less than six hours ago): kept, no request"); next }
    links <- trimws(strsplit(z$source_links, " ; ", fixed = TRUE)[[1]])
    # round 7 (D19): Northampton County's LiveVoterTurnout page offers no summary CSV (read 2026-11-10 and 2026-11-11); it is not asked again
    if (z$county %in% c("Northampton")) { log_line(id, "PA", z$county, "not requested (D19): the county's results page is known to offer no summary CSV"); next }
    if (grepl("^LiveVoterTurnout", z$kind)) { l <- grep("livevoterturnout\\.com/ENR/[a-z]+/[0-9]+/en/[A-Za-z0-9_]*Index_[0-9]+\\.html", links, value = TRUE)[1]; if (is.na(l)) { log_line(id, "PA", z$county, "no LiveVoterTurnout index page among the county page's links:", z$source_links); next }
      g <- r6_lvt(id, "PA", z$county, l, PAC, sprintf("PA_%s_summary.csv", gsub(" ", "_", z$county)))
      if (!is.null(g)) { pa_meta_put(data.table(county = z$county, id = id, kind = "LiveVoterTurnout summary CSV", url = g$url, version = "", fetched_utc = r5_now(), last_modified = g$lm, bytes = file.size(g$file), sha256 = r5_sha(g$file), file = basename(g$file), note = paste0("results page: ", l, "; linked from ", z$results_page))); log_line(id, "PA", z$county, "stored", basename(g$file), file.size(g$file), "bytes | sha256", r5_sha(g$file)) } }
    if (grepl("^Clarity", z$kind)) { l <- grep("results\\.enr\\.clarityelections\\.com/PA/", links, value = TRUE)[1]; if (is.na(l)) next
      # dispatch 3 (R26): the county site's terms position is checked before the export is requested (York's copyright page first)
      tp <- r6_terms_position("PA", z$county); if (nzchar(tp)) { log_line(id, "PA", z$county, "Clarity export not requested:", tp); next }
      g <- r6_clarity(id, "PA", z$county, l, PAC, sprintf("PA_%s_summary.zip", gsub(" ", "_", z$county)))
      if (!is.null(g)) { pa_meta_put(data.table(county = z$county, id = id, kind = "Clarity summary.zip", url = g$url, version = g$version, fetched_utc = r5_now(), last_modified = g$lm, bytes = file.size(g$file), sha256 = r5_sha(g$file), file = basename(g$file), note = paste0("results application: ", l, "; linked from ", z$results_page))); log_line(id, "PA", z$county, "stored", basename(g$file), file.size(g$file), "bytes | version", g$version) } }
    # a countywide summary PDF of the 2026 general election that the county's own results page links (the layout family
    # read for Hunterdon and Sussex); only the counties named in PA_PDF_COUNTIES, each of which completes a district
    if (z$county %in% PA_PDF_COUNTIES && nzchar(z$file_links)) { fl <- trimws(strsplit(z$file_links, " ; ", fixed = TRUE)[[1]]); fl <- data.table(href = sub(" \\[.*$", "", fl), text = sub("^.* \\[(.*)\\]$", "\\1", fl))
      k <- gsub("[-_]+|%20", " ", paste(fl$href, fl$text)); pick <- fl[grepl("\\.pdf$", href, ignore.case = TRUE) & grepl("GE ?2026|2026.{0,40}general|general.{0,40}2026", k, ignore.case = TRUE) & grepl("summary", k, ignore.case = TRUE) & !grepl("precinct|write|mail|primary", k, ignore.case = TRUE)]
      if (!nrow(pick)) { log_line(id, "PA", z$county, "no 2026 general summary PDF among the county page's file links"); next }
      u <- utils::URLencode(pick$href[1]); tm <- r5_terms(id, "PA", r6_origin(u)); if (!tm$proceed) next
      dn <- sprintf("PA_%s_summary.pdf", gsub(" ", "_", z$county)); tmp <- file.path(PAC, paste0("new_", dn)); if (file.exists(tmp)) unlink(tmp)
      r <- r5_get(u, tmp, id, "PA", paste0(z$county, " county summary PDF (the results page's file link: ", pick$text[1], ")"), 1000); if (!isTRUE(r$ok)) next
      if (!identical(r5_magic(tmp, 4), "%PDF")) { log_line(id, "PA", z$county, "the response is not a PDF; discarded"); unlink(tmp); next }
      dest <- file.path(PAC, dn); file.rename(tmp, dest)
      pa_meta_put(data.table(county = z$county, id = id, kind = "county PDF", url = u, version = pick$text[1], fetched_utc = r5_now(), last_modified = r$lm, bytes = file.size(dest), sha256 = r5_sha(dest), file = basename(dest), note = paste0("link text: ", pick$text[1], "; page: ", z$results_page))); log_line(id, "PA", z$county, "stored", basename(dest), file.size(dest), "bytes | sha256", r5_sha(dest)) }
    # a county whose own results page is an HTML page of its own making: the page is cached for the converter
    if (z$county %in% names(PA_PAGE_COUNTIES)) { l <- grep(PA_PAGE_COUNTIES[[z$county]], c(links, z$results_page), value = TRUE)[1]; if (is.na(l)) { log_line(id, "PA", z$county, "the results page address is not among the county page's links"); next }
      dn <- sprintf("PA_%s_results_page.html", gsub(" ", "_", z$county)); tm <- r5_terms(id, "PA", r6_origin(l)); if (!tm$proceed) next
      tmp <- file.path(PAC, paste0("new_", dn)); r <- r5_get(l, tmp, id, "PA", paste(z$county, "county results page (the county election page's own link)"), 1000); if (!isTRUE(r$ok)) next
      dest <- file.path(PAC, dn); file.rename(tmp, dest); log_line(id, "PA", z$county, "results page cached:", basename(dest), file.size(dest), "bytes") } }
  mf <- file.path(PAC, "pa_code_fetch_meta.csv"); if (file.exists(mf)) { m <- fread(mf, colClasses = "character"); log_line("R21", "PA county files on disk:", nrow(m)); print(m[, .(county, id, kind, fetched_utc, last_modified, bytes)]) } }
PA_COUNTY_IDS <- list(Bucks = "D57", Chester = "D58", Berks = "D59", Montgomery = "D60", Lancaster = "D78",   # (dispatch 3: Lancaster is D78; D61 and D62 are Adams and Armstrong)
                      Delaware = "D82", Erie = "D83", Fayette = "D84", Luzerne = "D85", Pike = "D86", York = "D87", Washington = "D88")   # dispatch 3 (R26): the Clarity counties
PA_PDF_COUNTIES <- c("Berks", "Montgomery")
PA_PAGE_COUNTIES <- list()   # (Lancaster's own results pages are not converted in round 6; Delaware's page names a Clarity application)
# ---- Round 6, dispatch 2 (R25, R22): county results files by a table ------------------------------------------------------
# One row per county file: the link is taken from the county's own cached pages (the anchors of map_<ST>_<County>_*.html,
# which the map step or r6_follow read through the guarded requester), never from a guess; `link_re` only says which of
# the page's links is the countywide summary of the 3 November 2026 general election. A county is fetched only when its
# site is not closed (the second limit, a refusal, robots.txt) and its terms position in output/terms_scan_2026.csv is
# readable and does not forbid automated access. The file goes to substack/data/cache/feeds_2026/<st>_counties/ and is
# described in <st>_code_fetch_meta.csv there. Nothing is asked twice: a file fetched earlier today is kept.
R6_FOLLOWS <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|county|link_re|tag|min_bytes
PA|Lancaster|vr\.lancastercountypa\.gov/ElectionReturns/current\.html|x1|1
PA|York|/963/Election-Results|x1|1000
PA|Lancaster|www\.lancastercountypa\.gov/1022/Current-Election-Results|x2|1000
MI|Washtenaw|^https://electionarchive\.washtenaw\.org/eng/$|x1|1000
)")
R6_COUNTY_FILES <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|county|id|link_re|not_re
PA|Adams|D61|ElectionSummary2026General\.pdf|
PA|Armstrong|D62|electionresults/unofficial/totals\.pdf|
PA|Butler|D63|DocumentCenter/View/14552/Election-Summary-PDF|
PA|Cameron|D64|CAMERON_ENR REPORT\.pdf|
PA|Carbon|D65|ElectionSummaryReportRPT\.pdf\?t=202611032219|
PA|Columbia|D66|voter/2026/1132026\.pdf|
PA|Elk|D67|2026M_Media\.pdf|
PA|Forest|D68|NEW DOS SUMMARY\.pdf|
PA|Lawrence|D69|2026-General-Election-Unofficial-First-Drop\.pdf|
PA|Lebanon|D70|/SUMMARY-WITH-WRITE-INS\.pdf|PRECINCT
PA|Mercer|D71|/election/Election\.Results/2026/GENERAL/SUMMARY\.pdf|
PA|Montour|D72|/Unofficial-Election-Summary\.pdf|May
PA|Potter|D73|/Summary_Results7_11032026\.pdf|Precinct
PA|Snyder|D74|Elections/Election-Summary\.pdf|
PA|Tioga|D75|Unofficial-General-Nov-3-2026\.pdf|
PA|Warren|D76|UNOFFICIAL-RESULTS-2026-GENERAL-ELECTION-Post-Adjudication|
PA|Wyoming|D77|Unofficial-General-Election-Results-November-3-2026\.pdf|
WI|Ozaukee|D80|DocumentCenter/View/27768/November-3-2026---Summary|
WI|Washington|D81|7-11326ElectionSummaryReportRPT\.pdf|
)")
r6_all_log <- function() rbindlist(lapply(c(R5_LOG_OLD, R5_LOG), function(f) if (file.exists(f)) fread(f, colClasses = "character", sep = ",") else NULL), fill = TRUE)
# the anchors of every cached page of a county (page address from the request log), plus the links the map step recorded
r6_county_anchors <- function(st, county) { lg <- r6_all_log(); fs <- list.files(R6D, pattern = sprintf("^map_%s_[0-9x]", r6_slug(paste(st, county))), full.names = TRUE); out <- list()
  for (f in fs) { u <- utils::tail(lg[basename(file) == basename(f) & requested == "TRUE"]$url, 1); if (!length(u)) next; if (nzchar(r5_second_limit_on_disk(u))) next
    a <- tryCatch(r5_anchors(f, u), error = function(e) NULL); if (!is.null(a) && nrow(a)) out[[length(out) + 1]] <- a[, page := u] }
  rf <- file.path(R6D, "county_recon.csv"); if (file.exists(rf)) { cty_ <- county; rc <- fread(rf, colClasses = "character", sep = ","); rc <- rc[rc$state == st & rc$county == cty_]
    if (nrow(rc) && nzchar(rc$source_links[1])) out[[length(out) + 1]] <- data.table(href = trimws(strsplit(rc$source_links[1], " ; ", fixed = TRUE)[[1]]), text = "(a results link the map step recorded)", page = rc$results_page[1]) }
  if (length(out)) unique(rbindlist(out, fill = TRUE), by = "href") else data.table(href = character(), text = character(), page = character()) }
# the terms position of a county site as output/terms_scan_2026.csv records it: "" when the county may be read by code
r6_terms_position <- function(st, county) { f <- file.path(OUT, "terms_scan_2026.csv"); if (!file.exists(f)) return("no terms scan on disk")
  x <- fread(f, colClasses = "character", sep = ",", na.strings = "NA")[state == st & site == paste(county, "County")]; if (!nrow(x)) return("the county site's terms were not scanned"); x <- x[1]
  if (x$forbids_automated %in% "TRUE") return("the county site's terms forbid automated access")
  if ("second_limit" %in% names(x) && !is.na(x$second_limit) && nzchar(x$second_limit)) return(paste("closed under the second limit:", x$second_limit))
  if (is.na(x$page_status) || x$page_status != "200") return("the county site did not serve the script, so its terms could not be read")
  if (!is.na(x$policy_url) && nzchar(x$policy_url) && (is.na(x$policy_status) || x$policy_status != "200")) return(paste0("the terms or policy page the site links was not served (", fcoalesce(x$note, ""), "), so the terms could not be read"))
  "" }
r6_follow <- function(states) { F <- R6_FOLLOWS[state %in% states]
  for (i in seq_len(nrow(F))) { z <- F[i]; a <- r6_county_anchors(z$state, z$county); k <- a[grepl(z$link_re, href, perl = TRUE)]
    if (!nrow(k)) { log_line("R25", z$state, z$county, "follow: no link matching", z$link_re, "on the county's cached pages"); next }
    r <- r6_page(k$href[1], sprintf("map_%s_%s.html", r6_slug(paste(z$state, z$county)), z$tag), "R25", z$state, sprintf("%s County results page (the county page's own link: %s)", z$county, substr(k$text[1], 1, 50)), as.numeric(z$min_bytes))
    log_line("R25", z$state, z$county, "follow", k$href[1], "|", if (isTRUE(r$ok)) paste(if (isTRUE(r$cached)) "in the cache" else "served", file.size(r$file), "bytes") else paste("not served:", if (!is.null(r$why)) r$why else paste("HTTP", r$status)))
    # a results application the followed page links is entered in the county reconnaissance (the map's own classification)
    rf <- file.path(R6D, "county_recon.csv")
    if (isTRUE(r$ok) && file.exists(rf)) { lt <- r6_link_table(r$file, k$href[1]); plat <- lt[platform == TRUE]; rc <- fread(rf, colClasses = "character", sep = ","); w <- which(rc$state == z$state & rc$county == z$county)
      if (nrow(plat) && length(w) == 1 && !grepl("results application$", rc$kind[w])) { rc$results_page[w] <- k$href[1]; rc$source_links[w] <- paste(utils::head(unique(plat$href), 6), collapse = " ; "); rc$kind[w] <- if (any(grepl("clarityelections", plat$href))) "Clarity results application" else if (any(grepl("livevoterturnout", plat$href))) "LiveVoterTurnout results application" else "another results application or page"
        rc$note[w] <- paste0(rc$note[w], "dispatch 2: the results page ", k$href[1], " was read and names the application; "); fwrite(rc, rf); log_line("R25", z$state, z$county, "reconnaissance updated:", rc$kind[w], "|", rc$source_links[w]) } } } }
r6_county_files <- function(states) { T <- R6_COUNTY_FILES[state %in% states]; rf <- file.path(R6D, "county_recon.csv"); rc <- if (file.exists(rf)) fread(rf, colClasses = "character", sep = ",") else NULL
  for (i in seq_len(nrow(T))) { z <- T[i]; st <- z$state; cty <- z$county; dir <- file.path(FEEDS, paste0(tolower(st), "_counties")); dir.create(dir, showWarnings = FALSE); mf <- file.path(dir, paste0(tolower(st), "_code_fetch_meta.csv"))
    m <- if (file.exists(mf)) fread(mf, colClasses = "character") else data.table(county = character(), fetched_utc = character())
    if (!R6_REFRESH && nrow(m[county == cty])) { log_line(z$id, st, cty, "county file fetched", m[county == cty]$fetched_utc[1], ": kept, no request"); next }
    r0 <- if (!is.null(rc)) rc[state == st & county == cty] else NULL
    if (!is.null(r0) && nrow(r0) && r0$kind[1] == "closed under the second limit") { log_line(z$id, st, cty, "skipped: the county site is closed under the second limit"); next }
    tp <- r6_terms_position(st, cty); if (nzchar(tp)) { log_line(z$id, st, cty, "skipped:", tp); next }
    a <- r6_county_anchors(st, cty); k <- a[grepl(z$link_re, href, perl = TRUE) | grepl(z$link_re, utils::URLdecode(href), perl = TRUE)]; if (nzchar(z$not_re)) k <- k[!grepl(z$not_re, href, perl = TRUE)]
    if (!nrow(k)) { log_line(z$id, st, cty, "no link matching", z$link_re, "on the county's cached pages; nothing requested"); next }
    u <- gsub(" ", "%20", k$href[1], fixed = TRUE); tmp <- file.path(dir, sprintf("new_%s_%s", st, gsub(" ", "_", cty))); if (file.exists(tmp)) unlink(tmp)
    # an address that failed earlier today is not asked again
    lg <- r6_all_log(); pe <- lg[url == u & requested == "TRUE" & substr(requested_utc, 1, 10) == format(Sys.time(), "%Y-%m-%d", tz = "UTC")]; if (nrow(pe)) { log_line(z$id, st, cty, "already requested today (", utils::tail(pe$answer, 1), "): not asked again |", u); next }
    r <- r5_get(u, tmp, z$id, st, sprintf("%s County results file (the county page's own link: %s)", cty, substr(k$text[1], 1, 60)), 500); if (!isTRUE(r$ok)) next
    mg <- r5_magic(tmp, 4); ext <- if (identical(mg, "%PDF")) "pdf" else if (identical(substr(mg, 1, 2), "PK")) (if (grepl("xlsx", u, ignore.case = TRUE)) "xlsx" else "zip") else if (isTRUE(r$html)) "html" else "txt"
    dest <- file.path(dir, sprintf("%s_%s_summary.%s", st, gsub(" ", "_", cty), ext)); file.rename(tmp, dest)
    row <- data.table(county = cty, id = z$id, kind = if (ext == "pdf") "county PDF" else paste("county", ext, "file"), url = u, version = k$text[1], fetched_utc = r5_now(), last_modified = r$lm, bytes = file.size(dest), sha256 = r5_sha(dest), file = basename(dest), note = paste0("link text: ", k$text[1], "; page: ", k$page[1]))
    new <- rbind(if (nrow(m)) m[county != cty], row[, lapply(.SD, as.character)], fill = TRUE); setorder(new, county); fwrite(new, mf)
    log_line(z$id, st, cty, "stored", basename(dest), file.size(dest), "bytes | sha256", r5_sha(dest)) } }
# A county whose own results page links an Enhanced Voting results application (the platform of Georgia D25 and Virginia
# D27, whose data feed the code already converts): the jurisdiction feed (election list), the election feed and the data
# feed of the election dated 2026-11-03, as the application's own page loads them. The host and the jurisdiction name are
# read from the county page's links, never guessed. Lancaster County (PA) completes the treated seat PA:lower:96.
R6_EV_COUNTIES <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|county|id|link_re
PA|Lancaster|D78|^https://electionresults\.lancastercountypa\.gov/results/public/([a-z0-9-]+)/
)")
r6_ev_counties <- function(states) { T <- R6_EV_COUNTIES[state %in% states]
  for (i in seq_len(nrow(T))) { z <- T[i]; st <- z$state; cty <- z$county; dir <- file.path(FEEDS, paste0(tolower(st), "_counties")); dir.create(dir, showWarnings = FALSE); mf <- file.path(dir, paste0(tolower(st), "_code_fetch_meta.csv"))
    m <- if (file.exists(mf)) fread(mf, colClasses = "character") else data.table(county = character(), fetched_utc = character())
    if (!R6_REFRESH && nrow(m[county == cty])) { log_line(z$id, st, cty, "county feed fetched", m[county == cty]$fetched_utc[1], ": kept, no request"); next }
    tp <- r6_terms_position(st, cty); if (nzchar(tp)) { log_line(z$id, st, cty, "skipped:", tp); next }
    a <- r6_county_anchors(st, cty); k <- a[grepl(z$link_re, href, perl = TRUE)]; if (!nrow(k)) { log_line(z$id, st, cty, "no Enhanced Voting application link on the county's cached pages"); next }
    host <- r6_origin(k$href[1]); jn <- unique(str_first(k$href, z$link_re)); jn <- jn[!is.na(jn)][1]; key <- r6_slug(paste(st, cty)); g <- function(f) file.path(dir, sprintf("%s_%s_%s", st, gsub(" ", "_", cty), f))
    tm <- r5_terms(z$id, st, host); if (!tm$proceed) { log_line(z$id, st, cty, "skipped:", tm$text); next }
    # the application's own page, read once for a terms or policy link (the terms check of the results platform)
    ap <- r6_page(paste0(host, "/"), sprintf("app_%s.html", key), z$id, st, paste(cty, "County results application page (read for a terms or policy link)")); if (isTRUE(ap$ok)) { pl <- r6_policy_links(ap$file, paste0(host, "/")); ps <- r6_passages(r6_text(ap$file))
      log_line(z$id, st, cty, "application page:", file.size(ap$file), "bytes | terms or policy links:", nrow(pl), if (nrow(pl)) paste(pl$href, collapse = " ; ") else "", "| passages on automated access in the page text:", length(ps)) } else { log_line(z$id, st, cty, "the application page was not served; nothing more requested"); next }
    r <- r5_get(sprintf("%s/results/public/api/jurisdictions/%s", host, jn), g("jurisdiction.json"), z$id, st, paste(cty, "County jurisdiction feed (election list)")); if (!isTRUE(r$ok)) next
    j <- tryCatch(jsonlite::fromJSON(g("jurisdiction.json"), simplifyVector = FALSE), error = function(e) NULL); els <- if (is.null(j)) list() else Filter(function(e) identical(e$electionDate, "2026-11-03"), j$elections)
    if (!length(els)) { log_line(z$id, st, cty, "no election dated 2026-11-03 in the jurisdiction feed (", length(j$elections), "elections listed ); nothing read"); next }
    eid <- els[[1]]$publicElectionId; log_line(z$id, st, cty, "election of 2026-11-03 in the jurisdiction feed:", eid)
    r <- r5_get(sprintf("%s/results/public/api/elections/%s/%s", host, jn, eid), g("election.json"), z$id, st, paste(cty, "County election feed (status)")); if (!isTRUE(r$ok)) next
    tmp <- g("new_data.json"); r <- r5_get(sprintf("%s/results/public/api/elections/%s/%s/data", host, jn, eid), tmp, z$id, st, paste(cty, "County data feed (ballot items with summary results)"), 1000); if (!isTRUE(r$ok)) next
    d <- tryCatch(jsonlite::fromJSON(tmp, simplifyVector = FALSE), error = function(e) NULL); if (is.null(d) || !length(d$ballotItems)) { log_line(z$id, st, cty, "the data feed holds no ballot items; discarded"); unlink(tmp); next }
    dest <- file.path(dir, sprintf("%s_%s_summary.json", st, gsub(" ", "_", cty))); file.rename(tmp, dest); e <- tryCatch(jsonlite::fromJSON(g("election.json"), simplifyVector = FALSE), error = function(e) NULL)
    row <- data.table(county = cty, id = z$id, kind = "Enhanced Voting data feed", url = sprintf("%s/results/public/api/elections/%s/%s/data", host, jn, eid), version = paste0("lastUpdated ", if (is.null(e$lastUpdated)) NA else e$lastUpdated, "; isOfficialResults ", if (is.null(e$isOfficialResults)) NA else e$isOfficialResults), fetched_utc = r5_now(), last_modified = r$lm, bytes = file.size(dest), sha256 = r5_sha(dest), file = basename(dest), note = paste0("results application: ", k$href[1], "; linked from ", k$page[1]))
    new <- rbind(if (nrow(m)) m[county != cty], row[, lapply(.SD, as.character)], fill = TRUE); setorder(new, county); fwrite(new, mf); log_line(z$id, st, cty, "stored", basename(dest), file.size(dest), "bytes |", length(d$ballotItems), "ballot items |", row$version) } }
# A county page (CivicPlus) whose results tab is drawn by the page's own script from a content item: the tab named 2026 on
# Washtenaw County's "Election Results" page names one PDF content item (manualContentItemIds), and the same page links
# its other documents as https://<asset host>/asset/<content item id>. The address requested is built the way the page's
# own links are built (the asset host of the page's own asset links, the content item id the 2026 tab names): the same
# kind of step as Salem's DownloadReport rule (D51). Nothing else about the address is assumed.
r6_cp_asset <- function(id, st, cty) { dir <- file.path(FEEDS, paste0(tolower(st), "_counties")); dir.create(dir, showWarnings = FALSE); mf <- file.path(dir, paste0(tolower(st), "_code_fetch_meta.csv"))
  m <- if (file.exists(mf)) fread(mf, colClasses = "character") else data.table(county = character(), fetched_utc = character())
  if (!R6_REFRESH && nrow(m[county == cty])) { log_line(id, st, cty, "county file fetched", m[county == cty]$fetched_utc[1], ": kept, no request"); return(invisible(NULL)) }
  tp <- r6_terms_position(st, cty); if (nzchar(tp)) { log_line(id, st, cty, "skipped:", tp); return(invisible(NULL)) }
  lg <- r6_all_log(); fs <- list.files(R6D, pattern = sprintf("^map_%s_[0-9x]", r6_slug(paste(st, cty))), full.names = TRUE)
  for (f in fs) { b <- r6_raw(f); if (!grepl("data-tabname=2026", b, fixed = TRUE)) next; k_ <- regexpr("id=tab[0-9a-f-]{36}_0>", b, perl = TRUE); if (k_ < 0) next; tab <- substr(b, k_, k_ + 3000)   # the first tab is the one named 2026
    cid <- str_first(tab, "manualContentItemIds:\\[\"([0-9a-f-]{36})\"\\]"); ctype <- str_first(tab, "contentType:\"([a-z]+)\""); base <- str_first(b, "href=[\"']?((?:https:)?//[a-z0-9-]+\\.civicplus\\.pro/asset/)[0-9a-f-]{36}"); if (!is.na(base) && grepl("^//", base)) base <- paste0("https:", base); pu <- utils::tail(lg[basename(file) == basename(f) & requested == "TRUE"]$url, 1)
    if (is.na(cid) || is.na(base)) next
    u <- paste0(base, cid); log_line(id, st, cty, "the 2026 tab of", pu, "names one content item (", ctype, "):", cid, "| asset address as the page's own asset links are built:", u)
    pe <- lg[url == u & requested == "TRUE" & substr(requested_utc, 1, 10) == format(Sys.time(), "%Y-%m-%d", tz = "UTC")]; if (nrow(pe)) { log_line(id, st, cty, "already requested today: not asked again"); return(invisible(NULL)) }
    tmp <- file.path(dir, sprintf("new_%s_%s", st, cty)); r <- r5_get(u, tmp, id, st, paste(cty, "County: the document of the 2026 tab of the county's Election Results page"), 500); if (!isTRUE(r$ok)) return(invisible(NULL))
    ext <- if (identical(r5_magic(tmp, 4), "%PDF")) "pdf" else "bin"; dest <- file.path(dir, sprintf("%s_%s_summary.%s", st, gsub(" ", "_", cty), ext)); file.rename(tmp, dest)
    row <- data.table(county = cty, id = id, kind = if (ext == "pdf") "county PDF" else "county file", url = u, version = "the document of the 2026 tab", fetched_utc = r5_now(), last_modified = r$lm, bytes = file.size(dest), sha256 = r5_sha(dest), file = basename(dest), note = paste0("content item ", cid, " of the 2026 tab; page: ", pu))
    new <- rbind(if (nrow(m)) m[county != cty], row[, lapply(.SD, as.character)], fill = TRUE); setorder(new, county); fwrite(new, mf); log_line(id, st, cty, "stored", basename(dest), file.size(dest), "bytes | type", r$ctype); return(invisible(NULL)) }
  log_line(id, st, cty, "no 2026 tab with a content item on the county's cached pages") }
# the counties each needed district covers (analysis.R writes the list from the TIGER overlaps; download_data.R only reads it)
r6_needed <- function() { f <- file.path(OUT, "county_needed_2026.csv"); if (!file.exists(f)) { log_line("R20", "output/county_needed_2026.csv is absent: run analysis.R with STAGE=countymap first"); return(NULL) }; fread(f, colClasses = "character") }
# dispatch 3 (R26): the terms or policy page of a county site whose page is in the cache but whose terms page was not
# served on 2026-11-10 (York: the host had reset the connection once; R26_PAGE_REASK names the one address). The row of
# output/terms_scan_2026.csv is rewritten by r6_scan_write; the passages are read by the analysis agent before the full run.
r6_d3_terms <- function() { rf <- file.path(R6D, "county_recon.csv"); if (!file.exists(rf)) return(invisible(NULL)); rc <- fread(rf, colClasses = "character", sep = ",")
  for (cty in "York") { z <- rc[rc$state == "PA" & rc$county == cty]; pf <- file.path(R6D, sprintf("map_%s_0.html", r6_slug(paste("PA", cty)))); if (!nrow(z) || !file.exists(pf)) { log_line("R26", "PA", cty, "no cached county page; terms not read"); next }
    row <- r6_site_terms("R26", "PA", paste(cty, "County"), z$list_site[1], key = r6_slug(paste("map", "PA", cty)), page_file = pf)
    log_line("R26", "PA", cty, "terms or policy page:", row$policy_url, "| status", row$policy_status, "| bytes", row$policy_bytes, "| passages matching the search:", row$hits, "|", row$note); if (!is.na(row$hits) && row$hits > 0) cat(strwrap(row$passages, 200), sep = "\n") } }
run_round6 <- function() {
  r6_second_limit()   # R27: the second limit as settled, first, before any request of the block leaves the script
  if ("lists" %in% R6_STEPS) r6_lists()
  if ("njterms" %in% R6_STEPS) r6_njterms()
  if ("map" %in% R6_STEPS) { nd <- r6_needed(); if (!is.null(nd)) for (s in intersect(trimws(strsplit(Sys.getenv("R6_STATES", "PA,MI,WI"), ",")[[1]]), c(names(R6_LISTS), unique(R6_COUNTY_SITES$state)))) r6_map_state(s, unique(nd[state == s]$county)); r6_map_write() }
  if ("d3terms" %in% R6_STEPS) r6_d3_terms()   # dispatch 3 (R26): York County's copyright page, before its export is requested
  if ("follow" %in% R6_STEPS) r6_follow(R6_FILE_STATES)   # dispatch 3: before the step pa, because the map step rewrites York's row and r6_follow restores the application its results page names
  if ("pa" %in% R6_STEPS) r6_pa()
  if ("pa" %in% R6_STEPS) r7_by_address()   # round 7 (R27): Montgomery County's file, by its recorded address
  if ("files" %in% R6_STEPS) r6_county_files(R6_FILE_STATES)
  if ("ev" %in% R6_STEPS) r6_ev_counties(R6_FILE_STATES)
  if ("asset" %in% R6_STEPS && "MI" %in% R6_FILE_STATES) r6_cp_asset("D79", "MI", "Washtenaw")
  r6_scan_write()
  if (file.exists(R5_LOG)) { x <- fread(R5_LOG, colClasses = "character", sep = ","); x <- x[run_id == RUN_ID]; log_line("ROUND6", "requests of this run:", nrow(x), "| made", sum(x$requested == "TRUE"), "| refused", sum(x$refused == "TRUE"), "| withheld", sum(x$requested != "TRUE"), "| hosts stopped:", paste(r5_blocked, collapse = ", ")) }
}
# =================================================================================================================
# ROUND 7 (2026-11-12; analysis requests R27 to R30; BRIEF section 8 as settled on 2026-11-12). Every request below goes
# through r5_get (the fixed client string, a fresh handle, no added header, one request per second per host or the
# robots.txt crawl delay, one try, no redirect followed outside the guard, a refusal stops the host).
# R7_ONLY=1 runs only this block (R7_STEPS=manifest,archive selects its steps).
# =================================================================================================================
R7_ONLY  <- identical(Sys.getenv("R7_ONLY"), "1")
R7_STEPS <- trimws(strsplit(Sys.getenv("R7_STEPS", "manifest,archive"), ",")[[1]])
R7D <- file.path(FEEDS, "round7"); dir.create(R7D, showWarnings = FALSE)
# ---- R27: a county results file read again by its recorded address (the file's own host is open; the county site that
#      linked it is closed for every path, so no page of that site is asked for or read) -----------------------------------
R7_BY_ADDRESS <- data.table(state = "PA", county = "Montgomery", id = "D60")
r7_by_address <- function() for (i in seq_len(nrow(R7_BY_ADDRESS))) { z <- R7_BY_ADDRESS[i]; dir <- file.path(FEEDS, paste0(tolower(z$state), "_counties")); mf <- file.path(dir, paste0(tolower(z$state), "_code_fetch_meta.csv"))
  m <- if (file.exists(mf)) fread(mf, colClasses = "character") else NULL; cty_ <- z$county; r0 <- if (!is.null(m)) m[county == cty_] else NULL
  if (is.null(r0) || !nrow(r0)) { log_line(z$id, z$state, z$county, "no recorded address in the cache (the file was never fetched): nothing requested"); next }
  u <- r0$url[1]; sl <- r5_second_limit_on_disk(u); if (nzchar(sl)) { log_line(z$id, z$state, z$county, "not requested:", sl); next }
  tmp <- file.path(dir, paste0("new_", r0$file[1])); if (file.exists(tmp)) unlink(tmp)
  r <- r5_get(u, tmp, z$id, z$state, paste(z$county, "County results file, read again by its recorded address (MANIFEST", z$id, ")"), 1000); if (!isTRUE(r$ok)) next
  if (grepl("\\.pdf$", r0$file[1]) && !identical(r5_magic(tmp, 4), "%PDF")) { log_line(z$id, z$state, z$county, "the response is not a PDF; discarded"); unlink(tmp); next }
  dest <- file.path(dir, r0$file[1]); same <- file.exists(dest) && identical(r5_sha(dest), r5_sha(tmp)); file.rename(tmp, dest)
  m[county == cty_, `:=`(fetched_utc = r5_now(), last_modified = as.character(r$lm), bytes = as.character(file.size(dest)), sha256 = r5_sha(dest))]; fwrite(m, mf)
  log_line(z$id, z$state, z$county, "stored", basename(dest), file.size(dest), "bytes | sha256", r5_sha(dest), "|", if (same) "byte-identical with the copy of 2026-11-10" else "CHANGED since the copy of 2026-11-10", "| Last-Modified", r$lm) }
# ---- D18: the robots.txt of every MANIFEST host not yet read, one request each ---------------------------------------------
r7_manifest_hosts <- function() { L <- readLines("substack/data/MANIFEST.md", warn = FALSE); L <- L[grepl("^\\| D[0-9]+", L)]; out <- list()
  for (z in L) { id <- trimws(strsplit(z, "|", fixed = TRUE)[[1]][2]); u <- unlist(regmatches(z, gregexpr("https?://[A-Za-z0-9.-]+\\.[A-Za-z]{2,}", z))); if (length(u)) out[[length(out) + 1]] <- data.table(id = id, host = tolower(sub("^https?://", "", u))) }
  x <- unique(rbindlist(out)); x[, .(ids = paste(unique(id), collapse = " "), n_rows = uniqueN(id)), by = host] }
r7_manifest_robots <- function() { H <- r7_manifest_hosts(); lg <- r6_all_log(); asked <- unique(tolower(r5_host(lg[grepl("/robots\\.txt$", url) & requested == "TRUE"]$url)))
  H[, read_before := host %in% asked | file.exists(vapply(host, r5_robots_file, ""))]
  log_line("D18", "hosts named in the MANIFEST:", nrow(H), "| robots.txt asked for in an earlier run:", sum(H$read_before), "| not yet read:", sum(!H$read_before))
  H[, `:=`(answer = "", read_utc = "", proceed = NA)]
  for (i in which(!H$read_before)) { tm <- r5_terms("D18", "", paste0("https://", H$host[i])); set(H, i, "answer", substr(tm$text, 1, 600)); set(H, i, "read_utc", r5_now()); set(H, i, "proceed", isTRUE(tm$proceed)) }
  for (i in which(H$read_before)) { f <- r5_robots_file(H$host[i]); l_ <- utils::tail(lg[tolower(r5_host(url)) == H$host[i] & grepl("/robots\\.txt$", url) & requested == "TRUE"], 1)
    set(H, i, "answer", if (nrow(l_)) paste0("read in an earlier run (HTTP ", l_$status, "; ", l_$answer, ")") else "a robots.txt of an earlier round is on disk"); set(H, i, "read_utc", if (nrow(l_)) l_$requested_utc else "") }
  sl <- vapply(H$host, function(h) { f <- r5_robots_file(h); if (!file.exists(f)) return(""); ai <- tryCatch(r5_ai_rules(r5_robots_groups(f)), error = function(e) NULL); if (is.null(ai)) return("")
    if (length(ai$agents)) paste0("a group names ", paste(ai$agents, collapse = ", "), " outside a training list: Disallow ", paste(utils::head(ai$disallow, 6), collapse = " , ")) else if (length(ai$training_agents)) paste0(paste(ai$training_agents, collapse = ", "), " named in a training list only") else "" }, "")
  H[, second_limit := sl]; fwrite(H[order(read_before, host)], file.path(OUT, "manifest_hosts_robots_2026.csv"))
  log_line("D18", "written: output/manifest_hosts_robots_2026.csv | read in this run:", sum(!H$read_before), "| of those, stop:", sum(H$proceed %in% FALSE)); print(H[read_before == FALSE, .(host, ids = substr(ids, 1, 30), proceed, answer = substr(answer, 1, 110))]) }
# ---- R29 (b): what the Internet Archive holds of the official pages and files that refuse the script ---------------------
# BRIEF section 8 (other sources, 2026-11-12): an official page or file may be read from a public archive's copy of it,
# with the original address and the snapshot time recorded. The archive is asked through its documented interfaces only:
# the availability interface (https://archive.org/wayback/available) and the CDX server (https://web.archive.org/cdx/search/cdx).
# Its robots.txt is read first (the guard), then its Terms of Use page, whose text is searched for a passage on automated
# access; the queries follow only when the terms hold no such bar. A capture is fetched (step archive_get, a named list)
# only as the unaltered original (the "id_" form of the Wayback address) and only after the analysis agent has read the
# holdings. Nothing a news site or an aggregator compiled is asked for.
R7_ARCHIVE_TARGETS <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|original|match
MI|Department of State results directory, every capture since the election|mielections.us/election/results/|prefix
OK|State Election Board results application, every capture since the election|results.okelections.gov/|prefix
PA|Election Returns site (Report Center, exports, data calls), every capture since the election|electionreturns.pa.gov/|prefix
WI|Elections Commission files, every capture since the election|elections.wi.gov/sites/default/files/|prefix
NY|State Board of Elections election night results application, every capture since the election|nyenr.elections.ny.gov/|prefix
NY|State Board of Elections 2026 results page|elections.ny.gov/2026ElectionResults.html|exact
)")
R7_ARCHIVE_EXACT <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|original
MI|Department of State results page (2026 general)|https://mielections.us/election/results/2026GEN_CENR.html
MI|Department of State county data file (2026 general, results by county)|https://mielections.us/election/results/DATA/2026GEN_MI_CENR_BY_COUNTY.xls
MI|vote history site, 11-3-2026 general|https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026
OK|State Election Board results application (2026 general)|https://results.okelections.gov/OKER/?elecDate=20261103
OK|State Election Board results application, older host|https://results.okelections.us/OKER/?elec_dt=20261103
PA|Election Returns Report Center|https://www.electionreturns.pa.gov/ReportCenter/Reports
PA|Election Returns site, front page|https://www.electionreturns.pa.gov/
WI|Elections Commission results page|https://elections.wi.gov/elections/election-results
WI|Elections Commission results page, 2026|https://elections.wi.gov/elections/election-results/2026
NY|State Board of Elections results page|https://elections.ny.gov/election-results
NY|State Board of Elections 2026 results page|https://elections.ny.gov/2026ElectionResults.html
NY|State Board of Elections election night results application|https://nyenr.elections.ny.gov/
)")
r7_archive <- function() { hold <- list(); af <- file.path(OUT, "archive_holdings_2026.csv")
  t2 <- r5_terms("R29", "", "https://archive.org"); t1 <- r5_terms("R29", "", "https://web.archive.org")
  if (!t2$proceed) { log_line("R29", "the reading of archive.org's robots.txt says stop; no query is sent"); return(invisible(NULL)) }
  tp <- r6_page("https://archive.org/about/terms.php", "archive_org_terms.html", "R29", "", "Internet Archive Terms of Use (read before any query)", 1000)
  if (!isTRUE(tp$ok)) { log_line("R29", "the archive's Terms of Use page was not served (", if (!is.null(tp$why)) tp$why else tp$status, "): its terms cannot be read, so no query is sent"); return(invisible(NULL)) }
  ps <- r6_passages(r6_text(tp$file)); log_line("R29", "Internet Archive Terms of Use:", file.size(tp$file), "bytes | passages matching the search for automated access (", R6_TERMS_RE, "):", length(ps)); if (length(ps)) cat(strwrap(paste(ps, collapse = " || "), 200), sep = "\n")
  writeLines(c(sprintf("read_utc: %s", r5_now()), sprintf("passages: %d", length(ps)), ps), file.path(R7D, "archive_terms_passages.txt"))
  # The Terms of Use page is served to a non-browser client as a JavaScript application shell (2,046 bytes, read 2026-11-12
  # 16:06:51 UTC: "Javascript is required for this site"), so its text CANNOT be read by the code and the count of passages
  # above is not a reading of the terms. What the code can read is the archive's own documentation of the two interfaces
  # (https://archive.org/help/wayback_api.php, step archive_doc): it offers the availability interface and the CDX server
  # "to make it easier for developers to retrieve information about Wayback capture data". On that statement the two
  # interfaces are queried for what the archive holds. Whether a capture may enter a number is left to the reviewer,
  # who can read the Terms of Use; the notes say so.
  tx_ <- r6_text(tp$file); log_line("R29", "Terms of Use page: text characters", nchar(tx_), "|", if (grepl("Javascript is required", tx_, ignore.case = TRUE)) "a JavaScript application shell: the terms' text is NOT readable by the code" else "text present")
  if (identical(Sys.getenv("R7_ARCHIVE_TERMS_ONLY"), "1")) return(invisible(NULL))
  # the availability interface (archive.org/wayback/available): the capture closest to 2026-11-12 of each exact address
  # after the HTTP 429 of 16:08:21 UTC: at most one request every five seconds to either archive host
  r5_delay[["archive.org"]] <<- 5; r5_delay[["web.archive.org"]] <<- 5
  av <- list(); avf <- file.path(OUT, "archive_availability_2026.csv"); av_old <- if (file.exists(avf)) fread(avf, colClasses = "character", sep = ",")[query_status == "200"] else NULL
  if (!is.null(av_old)) log_line("R29", "availability queries answered earlier today, not asked again:", nrow(av_old))
  for (i in seq_len(nrow(R7_ARCHIVE_EXACT))) { if (!is.null(av_old) && R7_ARCHIVE_EXACT$original[i] %in% av_old$original) next
 z <- R7_ARCHIVE_EXACT[i]; dest <- file.path(R7D, sprintf("avail_%02d_%s.json", i, r6_slug(substr(z$original, 1, 60))))
    r <- r5_get(paste0("https://archive.org/wayback/available?url=", utils::URLencode(z$original, reserved = TRUE), "&timestamp=20261112"), dest, "R29", z$state, paste("Wayback availability query:", z$what))
    cl_ <- if (isTRUE(r$ok)) tryCatch(fromJSON(dest)$archived_snapshots$closest, error = function(e) NULL) else NULL
    av[[length(av) + 1]] <- data.table(state = z$state, what = z$what, original = z$original, query_status = r$status, available = isTRUE(cl_$available), snapshot_timestamp = if (is.null(cl_$timestamp)) "" else cl_$timestamp, snapshot_status = if (is.null(cl_$status)) "" else cl_$status, snapshot_url = if (is.null(cl_$url)) "" else cl_$url, queried_utc = r5_now())
    log_line("R29", z$state, z$what, "| availability query status", r$status, "| closest capture:", if (is.null(cl_$timestamp)) "none" else paste(cl_$timestamp, "HTTP", cl_$status))
    if (!isTRUE(r$requested) || isTRUE(r$refused)) { log_line("R29", "archive.org did not serve the query: no further query in this run"); break } }
  if (length(av)) { A_ <- rbind(av_old, rbindlist(av)[, lapply(.SD, as.character)], fill = TRUE); fwrite(A_, avf); log_line("R29", "written: output/archive_availability_2026.csv |", nrow(A_), "addresses") }
  if (!t1$proceed) { log_line("R29", "web.archive.org (the CDX interface and the captures themselves) is not asked in this run:", t1$text); return(invisible(NULL)) }
  for (i in seq_len(nrow(R7_ARCHIVE_TARGETS))) { z <- R7_ARCHIVE_TARGETS[i]; key <- sprintf("cdx_%02d_%s", i, r6_slug(substr(z$original, 1, 60))); dest <- file.path(R7D, paste0(key, ".json"))
    q <- paste0("https://web.archive.org/cdx/search/cdx?url=", utils::URLencode(z$original, reserved = TRUE), if (z$match == "prefix") "&matchType=prefix" else "", "&from=20261103&output=json&fl=timestamp,original,mimetype,statuscode,digest,length&limit=", if (z$match == "prefix") "-400" else "-40")
    r <- r5_get(q, dest, "R29", z$state, paste("Wayback CDX query:", z$what))
    n <- NA_integer_; x <- NULL
    if (isTRUE(r$ok)) { j <- tryCatch(fromJSON(dest), error = function(e) NULL); if (is.matrix(j) && nrow(j) > 1) { x <- as.data.table(j[-1, , drop = FALSE]); setnames(x, j[1, ]); n <- nrow(x) } else n <- 0L }
    log_line("R29", z$state, z$what, "| CDX status", r$status, "| captures since 2026-11-03:", n, if (!is.null(x)) paste("| HTTP 200 captures:", sum(x$statuscode == "200"), "| distinct addresses:", uniqueN(x$original), "| latest:", max(x$timestamp)) else "")
    hold[[length(hold) + 1]] <- if (!is.null(x)) x[, .(state = z$state, what = z$what, query = z$original, match = z$match, cdx_status = r$status, timestamp, original, mimetype, statuscode, digest, length)] else data.table(state = z$state, what = z$what, query = z$original, match = z$match, cdx_status = r$status, timestamp = "", original = "", mimetype = "", statuscode = "", digest = "", length = "")
    if (!isTRUE(r$requested) || isTRUE(r$refused)) { log_line("R29", "the archive did not serve the query (", r$why, "): no further query in this run"); break } }
  H <- rbindlist(hold, fill = TRUE); H[, queried_utc := r5_now()]; fwrite(H, af); log_line("R29", "written: output/archive_holdings_2026.csv |", nrow(H), "rows |", uniqueN(H$query), "queries") }
# a named capture, fetched as the unaltered original (the id_ form): R7_ARCHIVE_GET="<timestamp>|<original>|<file name>;..."
r7_archive_get <- function() { g <- trimws(strsplit(Sys.getenv("R7_ARCHIVE_GET", ""), ";", fixed = TRUE)[[1]]); g <- g[nzchar(g)]
  for (z in g) { p <- strsplit(z, "|", fixed = TRUE)[[1]]; if (length(p) < 3) next; u <- sprintf("https://web.archive.org/web/%sid_/%s", p[1], p[2]); dest <- file.path(R7D, p[3])
    r <- r5_get(u, dest, "R29", "", paste("Wayback capture", p[1], "of", p[2], "(unaltered original, id_ form)"), 200)
    if (isTRUE(r$ok)) log_line("R29", "capture stored:", dest, file.size(dest), "bytes | sha256", r5_sha(dest), "| snapshot", p[1], "| original", p[2], "| answered by", r$answered_url) } }
# the archive's own documentation of its Wayback interfaces (read through the guard; the page says what the interfaces are for)
r7_archive_doc <- function() { tp <- r6_page("https://archive.org/help/wayback_api.php", "archive_org_wayback_api.html", "R29", "", "Internet Archive, Wayback Machine APIs documentation page", 500)
  if (!isTRUE(tp$ok)) { log_line("R29", "the documentation page was not served:", if (!is.null(tp$why)) tp$why else tp$status); return(invisible(NULL)) }
  tx <- r6_text(tp$file); ps <- r6_passages(tx); log_line("R29", "Wayback API documentation page:", file.size(tp$file), "bytes | text characters:", nchar(tx), "| passages matching the search for automated access:", length(ps), "| names the availability interface:", grepl("wayback/available", tx, fixed = TRUE), "| names the CDX server:", grepl("cdx", tx, ignore.case = TRUE)); if (length(ps)) cat(strwrap(paste(ps, collapse = " || "), 200), sep = "\n")
  cat(strwrap(substr(tx, 1, 1500), 200), sep = "\n") }
# ---- R29 (a): the official pages, looked at again for files posted since 10 November -------------------------------------
# Each page is on a host that served the script today. The page is kept in the cache (round7/) and its links are listed
# when the link text or address speaks of results, a canvass, a certification or an official count of the 2026 general
# election. Nothing a link names is fetched here: a new file gets its MANIFEST row and its converter first.
R7_OFFICIAL_PAGES <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|url
OK|State Election Board, election results index|https://oklahoma.gov/elections/elections-results/election-results.html
OK|State Election Board, November 3 2026 general election page|https://oklahoma.gov/elections/elections-results/election-results/2026-election-results/november-general-election.html
PA|Department of State, elections data page|https://www.pa.gov/agencies/vote/elections/elections-data
PA|Department of State, election results page|https://www.pa.gov/agencies/vote/elections/election-results
MI|Department of State, election results and data page|https://www.michigan.gov/sos/elections/election-results-and-data
)")
r7_official_pages <- function() { out <- list(); t26f <- file.path(OUT, "download_tests_2026.csv"); t26 <- if (file.exists(t26f)) fread(t26f, colClasses = "character", sep = ",") else NULL
  for (i in seq_len(nrow(R7_OFFICIAL_PAGES))) { z <- R7_OFFICIAL_PAGES[i]; u <- z$url
    if (z$state == "OK" && i == 2 && !is.null(t26)) { u2 <- t26[state == "OK" & grepl("november-general", url)]$url; if (length(u2)) u <- u2[1] }   # the address the standing test reads, never a guess
    dest <- file.path(R7D, sprintf("official_%s_%d.html", z$state, i)); r <- r5_get(u, dest, "R29", z$state, paste("official page, looked at again:", z$what), 1000)
    if (!isTRUE(r$ok)) { out[[length(out) + 1]] <- data.table(state = z$state, what = z$what, page = u, page_status = r$status, text = "", href = "", read_utc = r5_now()); next }
    a <- r5_anchors(dest, u); k <- paste(a$text, utils::URLdecode(a$href))
    hit <- a[(grepl("2026|nov(ember)?[ ._-]*0?3|11[-_/]0?3|certif|canvass", k, ignore.case = TRUE) & grepl("result|canvass|certif|official|statewide|precinct|returns", k, ignore.case = TRUE)) | grepl("\\.(csv|zip|xlsx?|txt)([?#]|$)", a$href, ignore.case = TRUE)]
    tx <- r6_text(dest); log_line("R29", z$state, z$what, "| anchors", nrow(a), "| links that speak of 2026 results, a canvass or a certification, or name a data file:", nrow(hit), "| the page text says 'certif':", grepl("certif", tx, ignore.case = TRUE), "| 'official results':", grepl("official results", tx, ignore.case = TRUE))
    if (nrow(hit)) { print(utils::head(hit[, .(text = substr(text, 1, 70), href = substr(href, 1, 130))], 30)); out[[length(out) + 1]] <- hit[, .(state = z$state, what = z$what, page = u, page_status = r$status, text = substr(text, 1, 200), href, read_utc = r5_now())] }
    else out[[length(out) + 1]] <- data.table(state = z$state, what = z$what, page = u, page_status = r$status, text = "", href = "", read_utc = r5_now()) }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "official_pages_2026.csv")); log_line("R29", "written: output/official_pages_2026.csv") }
run_round7 <- function() {
  if ("manifest" %in% R7_STEPS) r7_manifest_robots()
  if ("official" %in% R7_STEPS) r7_official_pages()
  if ("archive_doc" %in% R7_STEPS) r7_archive_doc()
  if ("archive" %in% R7_STEPS) r7_archive()
  if ("archive_get" %in% R7_STEPS) r7_archive_get()
  r6_scan_write()
  if (file.exists(R5_LOG)) { x <- fread(R5_LOG, colClasses = "character", sep = ","); x <- x[run_id == RUN_ID]; log_line("ROUND7", "requests of this run:", nrow(x), "| made", sum(x$requested == "TRUE"), "| refused", sum(x$refused == "TRUE"), "| withheld", sum(x$requested != "TRUE"), "| hosts stopped:", paste(r5_blocked, collapse = ", ")) }
}
if (R7_ONLY) { run_round7(); log_line("done (R7_ONLY) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }
# =================================================================================================================
# ROUND 8 (2026-11-16; analysis requests R33 and R34; BRIEF section 8, the bullet of 2026-11-16: a different source where
# a bot check blocks the official one). Every request below goes through r5_get (the fixed client string, a fresh handle,
# no added header, one request per second per host or the robots.txt crawl delay, one try, no redirect followed outside
# the guard, a refusal stops the host; D24 and D25 are in). R8_ONLY=1 runs only this block; R8_STEPS selects its steps:
#   official   R33, the route watch: the official pages of round 7 and two pages those pages link, looked at again
#   members    R34 (a): the pages of the Clerk of the U.S. House and of the five legislatures, searched for a list of
#              members-elect (who won; never a vote count)
#   wikiterms  R34 (b): the robots.txt of each Wikimedia host and its terms and access-policy pages, before any page read
#   wiki       R34 (b): the election pages of Wikipedia, each page's wikitext with its revision id and time
# Raw responses stay in substack/data/cache/feeds_2026/round8/ (gitignored). Nothing from a news site or a commercial
# results service is asked for. No number from these sources enters the pre-registered comparison (analysis.R, ext_ ids).
# =================================================================================================================
R8_ONLY  <- identical(Sys.getenv("R8_ONLY"), "1")
R8_STEPS <- trimws(strsplit(Sys.getenv("R8_STEPS", "official,members,wikiterms,wiki"), ",")[[1]])
R8_REFRESH <- identical(Sys.getenv("R8_REFRESH"), "1")
R8D <- file.path(FEEDS, "round8"); dir.create(R8D, showWarnings = FALSE)
# one page of the round, kept in the cache: the second limit from disk, the refusal record, the host's robots.txt, then one request
r8_page <- function(url, file, id, state, what, min_bytes = 1) { dest <- file.path(R8D, file)
  sl_ <- r5_second_limit_on_disk(url); if (nzchar(sl_)) return(list(ok = FALSE, cached = FALSE, file = dest, status = NA_integer_, why = sl_, refused = FALSE, requested = FALSE))
  if (file.exists(dest) && file.size(dest) >= min_bytes && !R8_REFRESH) return(list(ok = TRUE, cached = TRUE, file = dest, status = 200L, requested = FALSE, why = "in the cache (read earlier in this round)"))
  tm <- r5_terms(id, state, r6_origin(url)); if (!tm$proceed) return(list(ok = FALSE, cached = FALSE, file = dest, status = NA_integer_, why = tm$text, refused = TRUE, requested = FALSE))
  r <- r5_get(url, dest, id, state, what, min_bytes); r$file <- dest; r$cached <- FALSE; r }
# ---- R33: the route watch ------------------------------------------------------------------------------------------------
# The five official pages of round 7 and two pages they link themselves (the addresses are those links, never a guess):
# Oklahoma's results page for the year (the Election Board's results archive) and Michigan's Board of State Canvassers page.
# A link is listed when it speaks of 2026 results, a canvass or a certification, or names a data file; `new_since_20261112`
# marks a link the record of 12 November (output/official_pages_2026.csv) does not hold. Nothing a link names is fetched here.
R8_OFFICIAL_EXTRA <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|url
OK|State Election Board, 2026 election results (the results archive page of the year; the index page's own link)|https://oklahoma.gov/elections/elections-results/election-results/2026-election-results.html
MI|Board of State Canvassers page (the results and data page's own link)|https://www.michigan.gov/sos/elections/bsc
)")
r8_official_pages <- function() { P <- rbind(R7_OFFICIAL_PAGES, R8_OFFICIAL_EXTRA); out <- list()
  oldf <- file.path(OUT, "official_pages_2026.csv"); old <- if (file.exists(oldf)) fread(oldf, colClasses = "character", sep = ",") else NULL
  t26f <- file.path(OUT, "download_tests_2026.csv"); t26 <- if (file.exists(t26f)) fread(t26f, colClasses = "character", sep = ",") else NULL
  for (i in seq_len(nrow(P))) { z <- P[i]; u <- z$url
    if (z$state == "OK" && i == 2 && !is.null(t26)) { u2 <- t26[state == "OK" & grepl("november-general", url)]$url; if (length(u2)) u <- u2[1] }   # the address the standing test reads
    dest <- file.path(R8D, sprintf("official_%s_%d.html", z$state, i)); r <- r5_get(u, dest, "R33", z$state, paste("official page, looked at again:", z$what), 1000)
    if (!isTRUE(r$ok)) { out[[length(out) + 1]] <- data.table(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = 0, text = "", href = "", new_since_20261112 = NA, note = if (!isTRUE(r$requested)) paste("not requested:", r$why) else as.character(r$why), read_utc = r5_now()); next }
    a <- r5_anchors(dest, u); k <- paste(a$text, utils::URLdecode(a$href))
    hit <- a[(grepl("2026|nov(ember)?[ ._-]*0?3|11[-_/]0?3|certif|canvass", k, ignore.case = TRUE) & grepl("result|canvass|certif|official|statewide|precinct|returns", k, ignore.case = TRUE)) | grepl("\\.(csv|zip|xlsx?|txt)([?#]|$)", a$href, ignore.case = TRUE)]
    tx <- r6_text(dest); isnew <- if (is.null(old)) rep(NA, nrow(hit)) else !(hit$href %in% old$href)
    log_line("R33", z$state, z$what, "| bytes", file.size(dest), "| anchors", nrow(a), "| links that speak of 2026 results, a canvass or a certification, or name a data file:", nrow(hit), "| of those, not in the record of 12 November:", sum(isnew %in% TRUE), "| the page text says 'certif':", grepl("certif", tx, ignore.case = TRUE), "| 'official results':", grepl("official results", tx, ignore.case = TRUE))
    if (nrow(hit) && any(isnew %in% TRUE)) print(utils::head(hit[isnew %in% TRUE, .(text = substr(text, 1, 70), href = substr(href, 1, 150))], 40))
    out[[length(out) + 1]] <- if (nrow(hit)) hit[, .(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = file.size(dest), text = substr(text, 1, 200), href, new_since_20261112 = isnew, note = "", read_utc = r5_now())] else data.table(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = file.size(dest), text = "", href = "", new_since_20261112 = NA, note = "no such link", read_utc = r5_now()) }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "official_pages_round8_2026.csv")); log_line("R33", "written: output/official_pages_round8_2026.csv") }
# ---- R34 (a): the official lists of members-elect -------------------------------------------------------------------------
# Step 1 (members): the front or members page of each body's own site is read and its links are searched for a list of
# members-elect. Step 2 (members_get): a list that step 1 found is fetched by the address that page links, named in
# R8_MEMBER_LISTS with the page that links it. A list gives who won and nothing else.
R8_MEMBER_PAGES <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|body|what|url
US|US House|Clerk of the U.S. House, front page|https://clerk.house.gov/
US|US House|Clerk of the U.S. House, Members page|https://clerk.house.gov/Members
PA|House and Senate|Pennsylvania General Assembly, front page|https://www.palegis.us/
WI|Assembly and Senate|Wisconsin State Legislature, front page|https://legis.wisconsin.gov/
MI|House|Michigan House of Representatives, front page|https://www.house.mi.gov/
MI|Senate|Michigan Senate, front page|https://senate.michigan.gov/
OK|House|Oklahoma House of Representatives, front page|https://www.okhouse.gov/
NY|Assembly|New York State Assembly, front page|https://nyassembly.gov/
NY|Senate|New York State Senate, front page|https://www.nysenate.gov/
)")
R8_MEMBER_RE <- "members?[ -]*elect|\\belect\\b|newly[ -]elected|new members|incoming|120th|freshm"
r8_members <- function() { out <- list()
  for (i in seq_len(nrow(R8_MEMBER_PAGES))) { z <- R8_MEMBER_PAGES[i]
    r <- r8_page(z$url, sprintf("members_%02d_%s.html", i, r6_slug(paste(z$state, z$body))), "R34", z$state, paste("members-elect search:", z$what), 500)
    if (!isTRUE(r$ok)) { log_line("R34", z$state, z$what, "| not read:", if (!is.null(r$why) && nzchar(r$why)) r$why else paste("HTTP", r$status)); out[[length(out) + 1]] <- data.table(state = z$state, body = z$body, what = z$what, page = z$url, page_status = r$status, page_bytes = 0, anchors = NA_integer_, text = "", href = "", page_text_says = "", note = if (!is.null(r$why) && nzchar(r$why)) substr(r$why, 1, 300) else paste("HTTP", r$status), read_utc = r5_now()); next }
    a <- r5_anchors(r$file, z$url); k <- paste(a$text, utils::URLdecode(a$href)); hit <- a[grepl(R8_MEMBER_RE, k, ignore.case = TRUE, perl = TRUE)]
    tx <- r6_text(r$file); says <- regmatches(tx, gregexpr("(?i).{0,60}(members?[ -]*elect|representatives?[ -]elect|senators?[ -]elect|newly elected).{0,60}", tx, perl = TRUE))[[1]]
    log_line("R34", z$state, z$what, "| bytes", file.size(r$file), "| anchors", nrow(a), "| links that speak of members-elect:", nrow(hit), "| passages in the page text:", length(says)); if (nrow(hit)) print(utils::head(hit[, .(text = substr(text, 1, 70), href = substr(href, 1, 140))], 20)); if (length(says)) cat(strwrap(paste(utils::head(says, 4), collapse = " || "), 200), sep = "\n")
    out[[length(out) + 1]] <- if (nrow(hit)) hit[, .(state = z$state, body = z$body, what = z$what, page = z$url, page_status = r$status, page_bytes = file.size(r$file), anchors = nrow(a), text = substr(text, 1, 200), href, page_text_says = substr(paste(utils::head(says, 3), collapse = " || "), 1, 400), note = "", read_utc = r5_now())] else data.table(state = z$state, body = z$body, what = z$what, page = z$url, page_status = r$status, page_bytes = file.size(r$file), anchors = nrow(a), text = "", href = "", page_text_says = substr(paste(utils::head(says, 3), collapse = " || "), 1, 400), note = "no link that speaks of members-elect", read_utc = r5_now()) }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "members_elect_search_2026.csv")); log_line("R34", "written: output/members_elect_search_2026.csv") }
# the lists step 1 found (state|body|what|url|file|linked_from). Empty until a list is found; each row is one request.
R8_MEMBER_LISTS <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|body|what|url|file|linked_from
)")
r8_members_get <- function() { if (!nrow(R8_MEMBER_LISTS)) { log_line("R34", "no list of members-elect is named in R8_MEMBER_LISTS: nothing requested"); return(invisible(NULL)) }
  out <- list(); for (i in seq_len(nrow(R8_MEMBER_LISTS))) { z <- R8_MEMBER_LISTS[i]; r <- r8_page(z$url, z$file, "R34", z$state, paste("list of members-elect:", z$what), 500)
    log_line("R34", z$state, z$what, "|", if (isTRUE(r$ok)) paste("stored", z$file, file.size(r$file), "bytes | sha256", r5_sha(r$file)) else paste("not read:", if (!is.null(r$why) && nzchar(r$why)) r$why else paste("HTTP", r$status)))
    out[[length(out) + 1]] <- data.table(state = z$state, body = z$body, what = z$what, url = z$url, linked_from = z$linked_from, file = if (isTRUE(r$ok)) r$file else "", status = r$status, bytes = if (isTRUE(r$ok)) file.size(r$file) else 0, sha256 = if (isTRUE(r$ok)) r5_sha(r$file) else "", last_modified = if (is.null(r$lm)) NA_character_ else as.character(r$lm), read_utc = r5_now()) }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "members_elect_lists_2026.csv")); log_line("R34", "written: output/members_elect_lists_2026.csv") }
# ---- R34 (b): Wikipedia --------------------------------------------------------------------------------------------------
# The terms first: the robots.txt of each Wikimedia host (the guard), then the pages that state the terms of automated
# reading. Each page's text is searched for passages on automated access and on the client string (User-Agent); the
# passages are written to output/wiki_terms_2026.csv so that the reading can be checked.
R8_WIKI_TERMS <- fread(sep = "|", quote = "", colClasses = "character", text = r"(what|url|file
Wikimedia Foundation Terms of Use|https://foundation.wikimedia.org/wiki/Policy:Terms_of_Use|wikiterms_terms_of_use.html
Wikimedia Foundation User-Agent policy|https://foundation.wikimedia.org/wiki/Policy:User-Agent_policy|wikiterms_user_agent_policy.html
MediaWiki API etiquette|https://www.mediawiki.org/wiki/API:Etiquette|wikiterms_api_etiquette.html
Wikimedia APIs access policy|https://www.mediawiki.org/wiki/Wikimedia_APIs/Access_policy|wikiterms_api_access_policy.html
Wikimedia policy for crawlers and bots (Robot policy; the User-Agent policy page's own link)|https://wikitech.wikimedia.org/wiki/Robot_policy|wikiterms_robot_policy.html
Wikimedia APIs rate limits (the access policy page's own link)|https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits|wikiterms_rate_limits.html
)")
R8_WIKI_TERMS_RE <- "robot|automat|scrap|crawl|spider|\\bbots?\\b|harvest|data[- ]mining|user[- ]agent|contact information|rate limit|requests? per"
r8_wiki_terms <- function() { out <- list()
  for (h in c("https://en.wikipedia.org", "https://api.wikimedia.org")) { tm <- r5_terms("D89", "", h); out[[length(out) + 1]] <- data.table(what = paste("robots.txt of", r5_host(h)), url = paste0(h, "/robots.txt"), status = NA_integer_, bytes = if (file.exists(r5_robots_file(r5_host(h)))) file.size(r5_robots_file(r5_host(h))) else 0, proceed = isTRUE(tm$proceed), passages = 0L, text = substr(tm$text, 1, 1500), read_utc = r5_now()) }
  for (i in seq_len(nrow(R8_WIKI_TERMS))) { z <- R8_WIKI_TERMS[i]; r <- r8_page(z$url, z$file, "D89", "", paste("Wikimedia terms:", z$what), 1000)
    if (!isTRUE(r$ok)) { log_line("D89", z$what, "| not read:", if (!is.null(r$why) && nzchar(r$why)) r$why else paste("HTTP", r$status)); out[[length(out) + 1]] <- data.table(what = z$what, url = z$url, status = r$status, bytes = 0, proceed = NA, passages = 0L, text = if (!is.null(r$why)) substr(r$why, 1, 300) else "", read_utc = r5_now()); next }
    tx <- r6_text(r$file); m <- gregexpr(paste0("(?i)[^.]{0,220}(", R8_WIKI_TERMS_RE, ")[^.]{0,220}\\."), tx, perl = TRUE)[[1]]; ps <- if (m[1] < 0) character() else unique(trimws(regmatches(tx, list(m))[[1]]))
    log_line("D89", z$what, "| bytes", file.size(r$file), "| text characters", nchar(tx), "| passages on automated access or the client string:", length(ps))
    out[[length(out) + 1]] <- data.table(what = z$what, url = z$url, status = r$status, bytes = file.size(r$file), proceed = NA, passages = length(ps), text = substr(paste(utils::head(ps, 40), collapse = " || "), 1, 12000), read_utc = r5_now()) }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "wiki_terms_2026.csv")); log_line("D89", "written: output/wiki_terms_2026.csv") }
# The pages. role = blocked: a state whose official results site refuses the script (the extended line's seats);
# role = check: a state with a complete official file (the check of the compilation, R34 c). A title is asked as written;
# the interface resolves a redirect and says when a title does not exist (then the page is unread; no second title is tried).
R8_WIKI_PAGES <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|office|role|title
MI|US HOUSE|blocked|2026 United States House of Representatives elections in Michigan
MI|STATE HOUSE|blocked|2026 Michigan House of Representatives election
MI|STATE SENATE|blocked|2026 Michigan Senate election
OK|US HOUSE|blocked|2026 United States House of Representatives elections in Oklahoma
OK|STATE HOUSE|blocked|2026 Oklahoma House of Representatives election
PA|US HOUSE|blocked|2026 United States House of Representatives elections in Pennsylvania
PA|STATE HOUSE|blocked|2026 Pennsylvania House of Representatives election
PA|STATE SENATE|blocked|2026 Pennsylvania Senate election
WI|US HOUSE|blocked|2026 United States House of Representatives elections in Wisconsin
WI|STATE HOUSE|blocked|2026 Wisconsin State Assembly election
WI|STATE SENATE|blocked|2026 Wisconsin Senate election
NY|US HOUSE|blocked|2026 United States House of Representatives elections in New York
NY|STATE HOUSE|blocked|2026 New York State Assembly election
NY|STATE SENATE|blocked|2026 New York State Senate election
GA|US HOUSE|check|2026 United States House of Representatives elections in Georgia
VA|US HOUSE|check|2026 United States House of Representatives elections in Virginia
SC|US HOUSE|check|2026 United States House of Representatives elections in South Carolina
IA|US HOUSE|check|2026 United States House of Representatives elections in Iowa
NM|US HOUSE|check|2026 United States House of Representatives elections in New Mexico
MN|US HOUSE|check|2026 United States House of Representatives elections in Minnesota
TX|STATE HOUSE|check|2026 Texas House of Representatives election
TX|STATE SENATE|check|2026 Texas Senate election
NC|STATE HOUSE|check|2026 North Carolina House of Representatives election
NC|STATE SENATE|check|2026 North Carolina Senate election
GA|STATE HOUSE|check|2026 Georgia House of Representatives election
GA|STATE SENATE|check|2026 Georgia State Senate election
OH|STATE HOUSE|check|2026 Ohio House of Representatives election
OH|STATE SENATE|check|2026 Ohio Senate election
TN|STATE HOUSE|check|2026 Tennessee House of Representatives election
TN|STATE SENATE|check|2026 Tennessee Senate election
AL|STATE HOUSE|check|2026 Alabama House of Representatives election
AL|STATE SENATE|check|2026 Alabama Senate election
MN|STATE HOUSE|check|2026 Minnesota House of Representatives election
MN|STATE SENATE|check|2026 Minnesota Senate election
IA|STATE HOUSE|check|2026 Iowa House of Representatives election
IA|STATE SENATE|check|2026 Iowa Senate election
SC|STATE HOUSE|check|2026 South Carolina House of Representatives election
NM|STATE HOUSE|check|2026 New Mexico House of Representatives election
)")
# The route (decided by the guard, 2026-11-16 14:52 UTC; NOTES.md, revise round 8, E3). The documented interface is the
# MediaWiki Action API at /w/api.php. The robots.txt of en.wikipedia.org disallows /w/ and /api/ to every client (it allows
# only /w/api.php?action=mobileview&, /w/load.php?, /api/rest_v1/?doc and one sitemap path), and the guard obeys the group
# for every client on every path, as it did for the /api/ path of data.capitol.texas.gov (ruling W53). So the interface is
# NOT asked: r8_wiki sends its one Action API address through the guard first, which withholds it, and the row is logged.
# The same file says: "Friendly, low-speed bots are welcome viewing article pages, but not dynamically-generated pages
# please." The route used is therefore the article page itself, /wiki/<Title>, one request per page, at most one request
# every two seconds: the rendered page, which states its own revision id (wgRevisionId) and the time of its last edit.
# No address with a query string is asked (no action=raw, no index.php, no Special: page). api.wikimedia.org answers its
# robots.txt address with a redirect to a documentation page; it is not used.
# The client string is unchanged. Wikimedia's User-Agent policy asks for contact information in the string; this string
# carries none (the dispatch forbids changing it). What the host serves to the string as it is, is logged.
# Pace. The first reading (14:54:43 to 14:55:15 UTC) asked one page every two seconds and the third page was answered
# HTTP 429. Wikimedia's policy for crawlers and bots (read 14:55:54 UTC) lets a client without contact information in its
# string be rate-limited. The table that gives 10 requests per minute to a client with "no identifying
# characteristics" is on the page https://www.mediawiki.org/wiki/Wikimedia_APIs/Rate_limits (D30, corrected 2026-11-21:
# this comment placed it in the Robot policy). The one later attempt the guard allows (a later run, at least ten minutes on) asks one page every 20
# seconds (three a minute). A second HTTP 429 ends Wikipedia for the day: the guard asks no third time.
R8_WIKI_DELAY <- suppressWarnings(as.numeric(Sys.getenv("R8_WIKI_DELAY", "20"))); if (!is.finite(R8_WIKI_DELAY) || R8_WIKI_DELAY < 2) R8_WIKI_DELAY <- 20
r8_wiki_api_url <- function(title) paste0("https://en.wikipedia.org/w/api.php?action=query&prop=revisions&rvprop=ids%7Ctimestamp%7Ccontent&rvslots=main&redirects=1&format=json&formatversion=2&titles=", utils::URLencode(title, reserved = TRUE))
r8_wiki_url <- function(title) paste0("https://en.wikipedia.org/wiki/", utils::URLencode(gsub(" ", "_", title), reserved = FALSE))
r8_wiki_meta <- function(dest) { b <- r6_raw(dest); g <- function(re) { m <- regmatches(b, regexec(re, b, perl = TRUE))[[1]]; if (length(m) >= 2L) m[2L] else "" }
  list(page = gsub("_", " ", g("\"wgPageName\":\"([^\"]*)\"")), article_id = g("\"wgArticleId\":([0-9]+)"), revid = g("\"wgRevisionId\":([0-9]+)"), cur_revid = g("\"wgCurRevisionId\":([0-9]+)"), redirected_from = gsub("_", " ", g("\"wgRedirectedFrom\":\"([^\"]*)\"")),
       last_edited = trimws(gsub("<[^>]*>|&#160;|&nbsp;", " ", g("(?i)This page was last edited on ([^<]{5,80}?)\\s*(?:<|\\.)"))), n_vcard_rows = lengths(regmatches(b, gregexpr("<tr class=\"vcard\"", b, fixed = TRUE))), bytes = file.size(dest)) }
r8_wiki <- function() { only <- trimws(strsplit(Sys.getenv("R8_WIKI_ONLY", ""), ";", fixed = TRUE)[[1]]); only <- only[nzchar(only)]; P <- if (length(only)) R8_WIKI_PAGES[title %in% only] else R8_WIKI_PAGES
  mf <- file.path(OUT, "wikipedia_pages_2026.csv"); old <- if (file.exists(mf)) fread(mf, colClasses = "character", sep = ",") else NULL; out <- list()
  tm <- r5_terms("D89", "", "https://en.wikipedia.org"); if (!isTRUE(tm$proceed)) { log_line("D89", "the reading of en.wikipedia.org's robots.txt says stop: no page is asked"); return(invisible(NULL)) }
  r5_delay[["en.wikipedia.org"]] <<- max(R8_WIKI_DELAY, if (is.null(r5_delay[["en.wikipedia.org"]])) 0 else r5_delay[["en.wikipedia.org"]])
  # the documented interface, put to the guard once: withheld (robots.txt), logged, never sent
  ra <- r5_get(r8_wiki_api_url(P$title[1]), file.path(R8D, "wiki_action_api_probe.json"), "D89", P$state[1], "Wikipedia, the documented interface (MediaWiki Action API), put to the guard", 50)
  log_line("D89", "the MediaWiki Action API address:", if (!isTRUE(ra$requested)) paste("NOT REQUESTED by the guard:", ra$why) else paste("requested; HTTP", ra$status))
  if (isTRUE(ra$requested)) { log_line("D89", "the guard let the interface address through: this run stops here so that the route can be set by hand"); return(invisible(NULL)) }
  for (i in seq_len(nrow(P))) { z <- P[i]; dest <- file.path(R8D, paste0("wiki_", r6_slug(z$title), ".html")); u <- r8_wiki_url(z$title)
    if (file.exists(dest) && !R8_REFRESH && !is.null(old) && nrow(old[title == z$title & nzchar(revision_id)])) { out[[length(out) + 1]] <- old[title == z$title]; log_line("D89", z$state, z$title, "| in the cache (read earlier in this round): no request"); next }
    r <- r5_get(u, dest, "D89", z$state, paste("Wikipedia article page:", z$title), 2000)
    row <- data.table(state = z$state, office = z$office, role = z$role, title = z$title, route = "article page (/wiki/<Title>)", url = u, status = as.character(r$status), resolved_title = "", redirected_from = "", revision_id = "", current_revision_id = "", last_edited = "", page_bytes = "0", election_box_rows = "0", sha256 = "", file = "", note = "", fetched_utc = r5_now())
    if (!isTRUE(r$requested)) { row[, note := paste("not requested:", substr(r$why, 1, 400))]; out[[length(out) + 1]] <- row; log_line("D89", "the guard withheld the request; no further page is asked in this run"); break }
    if (isTRUE(r$refused)) { row[, note := paste("refused:", r$why)]; out[[length(out) + 1]] <- row; log_line("D89", "the host refused or challenged the script; no further page is asked in this run"); break }
    if (!isTRUE(r$ok)) { row[, note := if (identical(r$status, 404L)) "HTTP 404: no article of this title (the page is unread; no second title is tried)" else paste("HTTP", r$status)]; out[[length(out) + 1]] <- row; log_line("D89", z$state, z$office, "|", z$title, "|", row$note); next }
    m <- r8_wiki_meta(dest)
    row[, `:=`(resolved_title = m$page, redirected_from = m$redirected_from, revision_id = m$revid, current_revision_id = m$cur_revid, last_edited = m$last_edited, page_bytes = as.character(m$bytes), election_box_rows = as.character(m$n_vcard_rows), sha256 = r5_sha(dest), file = dest)]
    log_line("D89", z$state, z$office, "|", z$title, "| page", m$page, "| revision", m$revid, "| last edited", m$last_edited, "| bytes", m$bytes, "| Election box candidate rows", m$n_vcard_rows, if (nzchar(m$redirected_from)) paste("| redirected from", m$redirected_from) else "")
    out[[length(out) + 1]] <- row }
  if (!length(out)) return(invisible(NULL))
  N <- rbindlist(lapply(out, function(x) x[, lapply(.SD, as.character)]), fill = TRUE); if (!is.null(old)) N <- rbind(N, old[!(title %in% N$title)], fill = TRUE)
  fwrite(N[order(match(title, R8_WIKI_PAGES$title))], mf); log_line("D89", "written: output/wikipedia_pages_2026.csv |", nrow(N), "pages |", sum(nzchar(N$revision_id)), "with a revision read") }
run_round8 <- function() {
  if ("official" %in% R8_STEPS) r8_official_pages()
  if ("members" %in% R8_STEPS) r8_members()
  if ("members_get" %in% R8_STEPS) r8_members_get()
  if ("wikiterms" %in% R8_STEPS) r8_wiki_terms()
  if ("wiki" %in% R8_STEPS) r8_wiki()
  if (file.exists(R5_LOG)) { x <- fread(R5_LOG, colClasses = "character", sep = ","); x <- x[run_id == RUN_ID]; log_line("ROUND8", "requests of this run:", nrow(x), "| made", sum(x$requested == "TRUE"), "| refused", sum(x$refused == "TRUE"), "| withheld", sum(x$requested != "TRUE"), "| hosts stopped:", paste(r5_blocked, collapse = ", ")) }
}
if (R8_ONLY) { run_round8(); log_line("done (R8_ONLY) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }
# =================================================================================================================
# ROUND 9 (2026-11-21; analysis requests R37 and R38; the operator's rerun: "Rerun also means gather the last data").
# Written and committed before its first request (D33). Every request below goes through r5_get (the fixed client string,
# a fresh handle, no added header, one request per second per host or the robots.txt crawl delay, one try, no redirect
# followed outside the guard, a refusal stops the host; D24, D25 and D32 are in). The full run calls this block after the
# page tests; R9_ONLY=1 runs only this block; R9=0 leaves it out. R9_STEPS selects its steps:
#   guardcheck  D32 and R38 (c), at no request: a Wikimedia address and the named hosts' addresses are put to the guard
#          outside the step `named`; each must be withheld, or the run stops.
#   watch  R38 (b): the official pages of rounds 7 and 8 and Arizona's 2026 election information page, looked at again
#          for certified or canvass files posted since 16 November. Nothing a link names is fetched here.
#   named  R38 (c): ONE request, after its robots.txt, to each official results host the dispatch names (R9_NAMED_HOSTS).
#          A refusal or a challenge ends the host for the round. What a host serves is kept in the cache and described.
#   va     (not a default step) Virginia's feed host, the one later attempt the guard's standing rule allows after its
#          refusal in the full run; see r9_va.
#   d28    D28: Washtenaw County's archive page (the cached copy, searched at no request); the results page of every
#          county whose file the code reads, and of Sullivan County (PA), read again and compared with the cached copy
#          for links posted since; Sullivan's PDF and Montour's new address, fetched by the link the page itself gives.
# Raw responses stay in substack/data/cache/feeds_2026/round9/ (gitignored). No news site, no aggregator, no Wikimedia host.
# =================================================================================================================
R9_ONLY  <- identical(Sys.getenv("R9_ONLY"), "1")
R9_STEPS <- trimws(strsplit(Sys.getenv("R9_STEPS", "guardcheck,watch,named,d28"), ",")[[1]])
R9D <- file.path(FEEDS, "round9"); dir.create(R9D, showWarnings = FALSE)
# ---- R38 (b): the route watch ------------------------------------------------------------------------------------------
# The seven pages of round 8, and one more: Arizona's "2026 Election Info" page (the Secretary of State's own site; address
# found by a web search restricted to azsos.gov on 2026-11-21, read here for the first time and only through the guard).
# No state page was found for Indiana by the same kind of search: its feed (D26) states its own certification flag.
# New Jersey's two pages are in the page tests above (route_watch_2026.csv). Wisconsin's and New York's pages are on hosts
# of the step `named`. `new_since_20261116` marks a link the record of 16 November does not hold.
R9_OFFICIAL_EXTRA <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|url
AZ|Secretary of State, 2026 Election Info page (canvass and results documents of the year)|https://azsos.gov/elections/election-information/2026-election-info
)")
R9_WATCH_RE1 <- "2026|nov(ember)?[ ._-]*0?3|11[-_/]0?3|certif|canvass"
R9_WATCH_RE2 <- "result|canvass|certif|official|statewide|precinct|returns"
r9_watch <- function() { P <- rbind(R7_OFFICIAL_PAGES, R8_OFFICIAL_EXTRA, R9_OFFICIAL_EXTRA); out <- list()
  oldf <- file.path(OUT, "official_pages_round8_2026.csv"); old <- if (file.exists(oldf)) fread(oldf, colClasses = "character", sep = ",") else NULL
  t26f <- file.path(OUT, "download_tests_2026.csv"); t26 <- if (file.exists(t26f)) fread(t26f, colClasses = "character", sep = ",") else NULL
  for (i in seq_len(nrow(P))) { z <- P[i]; u <- z$url
    if (z$state == "OK" && i == 2 && !is.null(t26)) { u2 <- t26[state == "OK" & grepl("november-general", url)]$url; if (length(u2)) u <- u2[1] }   # the address the standing test reads
    dest <- file.path(R9D, sprintf("official_%s_%d.html", z$state, i)); r <- r5_get(u, dest, "R38", z$state, paste("official page, looked at again:", z$what), 1000)
    if (!isTRUE(r$ok)) { out[[length(out) + 1]] <- data.table(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = 0, page_last_modified = NA_character_, text = "", href = "", new_since_20261116 = NA, says_certif = NA, says_official_results = NA, says_canvass = NA, note = if (!isTRUE(r$requested)) paste("not requested:", r$why) else paste0("not served: ", r$why, " (HTTP ", r$status, ")"), read_utc = r5_now()); next }
    a <- r5_anchors(dest, u); k <- paste(a$text, utils::URLdecode(a$href))
    hit <- a[(grepl(R9_WATCH_RE1, k, ignore.case = TRUE) & grepl(R9_WATCH_RE2, k, ignore.case = TRUE)) | grepl("\\.(csv|zip|xlsx?|txt)([?#]|$)", a$href, ignore.case = TRUE)]
    tx <- r6_text(dest); known <- !is.null(old) && nrow(old[page == u]) > 0; isnew <- if (!known) rep(NA, nrow(hit)) else !(hit$href %in% old$href)
    sc <- grepl("certif", tx, ignore.case = TRUE); so <- grepl("official results", tx, ignore.case = TRUE); sv <- grepl("canvass", tx, ignore.case = TRUE)
    log_line("R38", z$state, z$what, "| bytes", file.size(dest), "| Last-Modified", r$lm, "| anchors", nrow(a), "| links that speak of 2026 results, a canvass or a certification, or name a data file:", nrow(hit), "| of those, not in the record of 16 November:", if (known) sum(isnew %in% TRUE) else "(page not read on 16 November)", "| the page text says 'certif':", sc, "| 'official results':", so, "| 'canvass':", sv)
    if (nrow(hit) && (!known || any(isnew %in% TRUE))) print(utils::head(hit[if (known) isnew %in% TRUE else TRUE, .(text = substr(text, 1, 70), href = substr(href, 1, 150))], 60))
    if (so) { m_ <- regmatches(tx, gregexpr(".{0,160}official results.{0,200}", tx, ignore.case = TRUE, perl = TRUE))[[1]]; cat("  passages with 'official results':\n"); cat(paste0("   ", utils::head(unique(m_), 4)), sep = "\n") }
    out[[length(out) + 1]] <- if (nrow(hit)) hit[, .(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = file.size(dest), page_last_modified = r$lm, text = substr(text, 1, 200), href, new_since_20261116 = isnew, says_certif = sc, says_official_results = so, says_canvass = sv, note = if (known) "" else "page not read on 16 November: every link is listed", read_utc = r5_now())] else data.table(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = file.size(dest), page_last_modified = r$lm, text = "", href = "", new_since_20261116 = NA, says_certif = sc, says_official_results = so, says_canvass = sv, note = "no such link", read_utc = r5_now()) }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "official_pages_round9_2026.csv")); log_line("R38", "written: output/official_pages_round9_2026.csv") }
# ---- R38 (c): one request to each named host ----------------------------------------------------------------------------
# The addresses are the ones the official pages link or the earlier tests read (never a guess): Oklahoma's application as
# the State Election Board's November page links it; Michigan's county data file (the address of the page tests since 6
# November) and the vote history page the Department of State's results page links; Pennsylvania's Report Center page;
# Wisconsin's election results page; New York's election night reporting application.
R9_NAMED <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|url
OK|State Election Board results application, .us host (the address the Board's November page links)|https://results.okelections.us/OKER/?elecDate=20261103
OK|State Election Board results application, .gov host|https://results.okelections.gov/OKER/?elecDate=20261103
MI|mielections.us, 2026 general county data file|https://mielections.us/election/results/DATA/2026GEN_MI_CENR_BY_COUNTY.xls
MI|Department of State vote history page, 11-3-2026 general|https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026
PA|Election Returns Report Center page|https://www.electionreturns.pa.gov/ReportCenter/Reports
WI|Elections Commission, election results page|https://elections.wi.gov/elections/election-results
NY|State Board of Elections, election night reporting application|https://nyenr.elections.ny.gov/
)")
r9_named <- function() { stopifnot(all(r5_host(R9_NAMED$url) %in% R9_NAMED_HOSTS), !anyDuplicated(r5_host(R9_NAMED$url))); out <- list(); r9_active <<- TRUE; on.exit(r9_active <<- FALSE)
  for (i in seq_len(nrow(R9_NAMED))) { z <- R9_NAMED[i]; host <- r5_host(z$url); dest <- file.path(R9D, paste0("named_", gsub("[^a-z0-9]+", "_", tolower(host)), ".bin")); if (file.exists(dest)) unlink(dest)
    row <- data.table(state = z$state, host = host, what = z$what, url = z$url, robots = "", requested = FALSE, status = NA_integer_, bytes = 0, content_type = NA_character_, last_modified = NA_character_, answer = "", body_is = "", links_of_interest = "", scripts = "", read_utc = "")
    st_ <- r9_named_state(host); if (st_$pages >= 1L || isTRUE(st_$refused)) { row$answer <- "not requested: this round's one request to the host was already made, or the host refused this round"; log_line("R38", z$state, host, "|", row$answer); out[[length(out) + 1]] <- row; next }
    tm <- r5_terms("R38", z$state, r6_origin(z$url)); row$robots <- tm$text
    if (!isTRUE(tm$proceed)) { row$answer <- paste("stopped at the robots.txt:", tm$text); row$read_utc <- r5_now(); log_line("R38", z$state, host, "| the one request is NOT made:", tm$text); out[[length(out) + 1]] <- row; next }
    r <- r5_get(z$url, dest, "R38", z$state, paste("the one request the dispatch names:", z$what)); row$read_utc <- r5_now()
    row$requested <- isTRUE(r$requested); row$status <- r$status; row$bytes <- r$bytes; row$content_type <- if (is.null(r$ctype)) NA_character_ else r$ctype; row$last_modified <- if (is.null(r$lm)) NA_character_ else r$lm
    row$answer <- if (!isTRUE(r$requested)) paste("not requested:", r$why) else if (isTRUE(r$refused)) paste0("REFUSED or challenged: ", r$why, " (HTTP ", r$status, ")") else if (isTRUE(r$ok)) "served" else paste0("not served: HTTP ", r$status)
    if (isTRUE(r$ok) && file.exists(dest)) { rb <- readBin(dest, "raw", 8); hx <- paste(sprintf("%02x", as.integer(rb)), collapse = " "); html <- isTRUE(r$html) || grepl("<html|<!DOCTYPE", substr(r6_raw(dest), 1, 3000), ignore.case = TRUE)
      row$body_is <- if (html) "an HTML page" else if (startsWith(hx, "25 50 44 46")) "a PDF" else if (startsWith(hx, "50 4b")) "a zip container (xlsx or zip)" else if (startsWith(hx, "d0 cf 11 e0")) "an OLE2 file (xls)" else paste0("a file starting ", hx)
      if (html) { a <- r5_anchors(dest, z$url); k <- paste(a$text, utils::URLdecode(a$href)); hit <- a[grepl("2026|result|canvass|certif|export|download|\\.(csv|zip|xlsx?|txt|json|xml)([?#]|$)", k, ignore.case = TRUE)]
        b <- r6_raw(dest); src <- unique(sub("(?is)^<script\\b[^>]*?src\\s*=\\s*[\"']?([^\"' >]+).*$", "\\1", unlist(regmatches(b, gregexpr("(?is)<script\\b[^>]*?src\\s*=\\s*[\"']?[^\"' >]+", b, perl = TRUE))), perl = TRUE))
        row$links_of_interest <- paste(utils::head(paste0(hit$href, " [", substr(hit$text, 1, 50), "]"), 40), collapse = " ; "); row$scripts <- paste(utils::head(src, 30), collapse = " ; ")
        tx <- r6_text(dest); log_line("R38", z$state, host, "| SERVED an HTML page:", r$bytes, "bytes | title:", substr(str_first(b, "(?is)<title[^>]*>(.*?)</title>"), 1, 120), "| anchors", nrow(a), "| links of interest", nrow(hit), "| scripts", length(src), "| text length", nchar(tx), "| says 'official':", grepl("official", tx, ignore.case = TRUE), "| 'certif':", grepl("certif", tx, ignore.case = TRUE))
        if (nrow(hit)) print(utils::head(hit[, .(text = substr(text, 1, 60), href = substr(href, 1, 150))], 40)); if (length(src)) print(utils::head(src, 30)); cat("  text, first 600 characters:", substr(tx, 1, 600), "\n")
      } else log_line("R38", z$state, host, "| SERVED", row$body_is, "|", r$bytes, "bytes | type", r$ctype, "| Last-Modified", r$lm, "| sha256", r5_sha(dest), "| kept in the cache:", dest) }
    else log_line("R38", z$state, host, "|", row$answer)
    out[[length(out) + 1]] <- row }
  N <- rbindlist(out, fill = TRUE); fwrite(N, file.path(OUT, "named_hosts_round9_2026.csv")); log_line("R38", "written: output/named_hosts_round9_2026.csv"); print(N[, .(state, host, status, bytes, answer = substr(answer, 1, 90), body_is)]) }
# ---- D28 and the county watch ---------------------------------------------------------------------------------------------
# (i) Washtenaw County's archive page: the copy read on 2026-11-12 (530,943 bytes, round6/map_MI_Washtenaw_x1.html) is
#     searched for links that speak of the 3 November 2026 general election. No request.
# (ii) The page on which each county file's link was found is read again (one request per county; the terms position and
#     the second limit as for the file itself), and its anchors are compared with those of the cached copy: a link the
#     cached copy does not hold, that names a file or speaks of results, is listed in output/county_watch_round9_2026.csv.
#     Nothing a new link names is fetched, with the two exceptions D28 names:
# (iii) Sullivan County's results PDF and Montour County's summary at its new address, each by the link its page gives
#     today. They go to the cache of this round (round9/), NOT to the county files analysis.R reads: a file enters the
#     run only with a MANIFEST row and a converter that was tested on it.
# Fix of 2026-11-21 10:0x UTC, committed before the completion run. The first run of this step stopped at Snyder County's
# page with an R error: one of its links carries bytes that are not valid in this session's locale, and gsub() refused the
# string. Link texts and addresses are now reduced to ASCII before any pattern is applied to them (r9_ascii; the same
# reduction r6_link_table has always made). A county page this round already read today is taken from the cache of the
# round and NOT asked again, so the completion run asks only the counties the first run did not reach. For a county in
# R9_D28_FETCH that has a row in R6_COUNTY_FILES, the file fetched is the link on today's page that matches that row's
# own link_re (Montour: the address of its summary changed; the page still links it under the same file name).
r9_ascii <- function(x) { y <- suppressWarnings(iconv(x, "UTF-8", "ASCII", sub = " ")); y[is.na(y)] <- ""; y }
r9_dec <- function(h) vapply(h, function(z) tryCatch(utils::URLdecode(z), error = function(e) z), character(1), USE.NAMES = FALSE)
R9_D28_FETCH <- c("PA Sullivan", "PA Montour")
R9_FILE_RE <- "\\.(pdf|csv|xlsx?|zip|txt)([?#].*)?$|DocumentCenter/View|showpublisheddocument|showdocument|/ArchiveCenter/ViewFile|/getmedia/|/files/|/Documents/|/uploads/"
r9_d28 <- function() { out <- list(); lg <- r6_all_log()
  wf <- file.path(R6D, "map_MI_Washtenaw_x1.html")
  if (file.exists(wf)) { a <- r5_anchors(wf, "https://electionarchive.washtenaw.org/eng/"); k <- r9_ascii(paste(a$text, r9_dec(a$href))); hit <- a[grepl("2026|nov(ember)?[ ._-]*0?3\\b|11[-_/]0?3[-_/](20)?26", k, ignore.case = TRUE)]
    log_line("D28", "MI", "Washtenaw County's archive page (the cached copy,", file.size(wf), "bytes; no request): anchors", nrow(a), "| links that speak of 2026 or of 3 November:", nrow(hit)); if (nrow(hit)) print(utils::head(hit[, .(text = substr(text, 1, 70), href = substr(href, 1, 150))], 40))
    b <- r6_raw(wf); yrs <- sort(unique(unlist(regmatches(b, gregexpr("20[0-9]{2}", b))))); log_line("D28", "MI", "Washtenaw archive page: years the page source names:", paste(utils::tail(yrs, 12), collapse = " "), "| '2026' occurs", lengths(regmatches(b, gregexpr("2026", b, fixed = TRUE))), "times")
    out[[length(out) + 1]] <- if (nrow(hit)) hit[, .(state = "MI", county = "Washtenaw", page = "https://electionarchive.washtenaw.org/eng/ (cached copy of 2026-11-12; no request)", page_status = NA_integer_, text = substr(text, 1, 200), href, is_file = grepl(R9_FILE_RE, href, ignore.case = TRUE), new_since_cached_copy = NA, fetched = "", note = "D28 (i): a link of the archive page that speaks of 2026 or 3 November", read_utc = r5_now())] else data.table(state = "MI", county = "Washtenaw", page = "https://electionarchive.washtenaw.org/eng/ (cached copy of 2026-11-12; no request)", page_status = NA_integer_, text = "", href = "", is_file = NA, new_since_cached_copy = NA, fetched = "", note = "D28 (i): no link of the archive page speaks of 2026 or 3 November", read_utc = r5_now())
  } else log_line("D28", "MI", "Washtenaw County's archive page is not in the cache")
  C <- unique(rbind(R6_COUNTY_FILES[, .(state, county)], data.table(state = "PA", county = "Sullivan")))
  for (i in seq_len(nrow(C))) { st <- C$state[i]; cty <- C$county[i]; key <- paste(st, cty)
    a0 <- r6_county_anchors(st, cty); z <- R6_COUNTY_FILES[state == st & county == cty]
    pg <- if (nrow(z) && nrow(a0)) { k0 <- a0[grepl(z$link_re[1], href, perl = TRUE) | grepl(z$link_re[1], utils::URLdecode(href), perl = TRUE)]; if (nrow(k0)) k0$page[1] else NA_character_ } else NA_character_
    if (is.na(pg)) { fs <- list.files(R6D, pattern = sprintf("^map_%s_[0-9x]", r6_slug(key)), full.names = TRUE); us <- unlist(lapply(fs, function(f) utils::tail(lg[basename(file) == basename(f) & requested == "TRUE"]$url, 1))); pg <- if (length(us)) utils::tail(us, 1) else NA_character_ }   # the deepest page read for the county
    if (is.na(pg) || !grepl("^https?://", pg)) { log_line("D28", st, cty, "county watch: no page address on record; nothing requested"); next }
    tp <- r6_terms_position(st, cty); sl <- r5_second_limit_on_disk(pg)
    if (nzchar(tp) || nzchar(sl)) { why <- if (nzchar(tp)) tp else sl; log_line("D28", st, cty, "county watch: page not requested:", why); out[[length(out) + 1]] <- data.table(state = st, county = cty, page = pg, page_status = NA_integer_, text = "", href = "", is_file = NA, new_since_cached_copy = NA, fetched = "", note = paste("not requested:", why), read_utc = r5_now()); next }
    dest <- file.path(R9D, sprintf("county_%s.html", r6_slug(key)))
    r <- if (file.exists(dest) && file.size(dest) >= 500 && identical(format(file.mtime(dest), "%Y-%m-%d", tz = "UTC"), format(Sys.time(), "%Y-%m-%d", tz = "UTC"))) { log_line("D28", st, cty, "county page read earlier today (", format(file.mtime(dest), "%H:%M:%S UTC", tz = "UTC"), "): taken from the cache of the round, no request"); list(ok = TRUE, status = 200L, requested = FALSE) } else r5_get(pg, dest, "D28", st, sprintf("%s County results page, read again for links posted since the cached copy", cty), 500)
    if (!isTRUE(r$ok)) { out[[length(out) + 1]] <- data.table(state = st, county = cty, page = pg, page_status = r$status, text = "", href = "", is_file = NA, new_since_cached_copy = NA, fetched = "", note = if (!isTRUE(r$requested)) paste("not requested:", r$why) else paste0("not served: ", r$why, " (HTTP ", r$status, ")"), read_utc = r5_now()); next }
    a <- r5_anchors(dest, pg); a <- a[grepl("^https?://[A-Za-z0-9.-]+(/|$)", href)]; k <- gsub("[-_]+|%20", " ", r9_ascii(paste(a$text, r9_dec(a$href))))
    a[, `:=`(is_file = grepl(R9_FILE_RE, href, ignore.case = TRUE), new_since_cached_copy = !(href %in% a0$href), this_election = grepl("2026|general|nov", k, ignore.case = TRUE),
             speaks = grepl("result|canvass|certif|official|summary|returns|tabulat", k, ignore.case = TRUE) & !grepl("primary|\\bmay\\b|20(0[0-9]|1[0-9]|2[0-5])|sample|application|calendar|notice|polling place|committee|finance", k, ignore.case = TRUE))]
    hit <- a[speaks == TRUE & ((is_file & this_election) | (is_file & new_since_cached_copy))]
    log_line("D28", st, cty, "county watch |", pg, "| bytes", file.size(dest), "| anchors", nrow(a), "(cached copies:", nrow(a0), ") | links that speak of the 2026 general results:", nrow(hit), "| of those, not on the cached copies:", sum(hit$new_since_cached_copy))
    if (nrow(hit[new_since_cached_copy == TRUE])) print(utils::head(hit[new_since_cached_copy == TRUE, .(text = substr(r9_ascii(text), 1, 70), href = substr(r9_ascii(href), 1, 150))], 20))
    fetched <- rep("", nrow(hit))
    if (key %in% R9_D28_FETCH && nrow(hit)) { pick <- hit[is_file == TRUE & grepl("\\.pdf([?#].*)?$|DocumentCenter/View|/getmedia/", href, ignore.case = TRUE) & !grepl("precinct|write|mail|sample|ballot|notice|proof", gsub("[-_]+|%20", " ", r9_ascii(paste(text, r9_dec(href)))), ignore.case = TRUE)]
      if (nrow(z)) { pick <- pick[grepl(z$link_re[1], href, perl = TRUE) | grepl(z$link_re[1], r9_dec(href), perl = TRUE)]; if (nzchar(z$not_re[1])) pick <- pick[!grepl(z$not_re[1], href, perl = TRUE)] }
      if (nrow(pick)) { o_ <- order(-pick$new_since_cached_copy, -grepl("summary", r9_ascii(paste(pick$text, pick$href)), ignore.case = TRUE)); pick <- pick[o_]; u <- gsub(" ", "%20", pick$href[1], fixed = TRUE); df <- file.path(R9D, sprintf("d28_%s.pdf", r6_slug(key)))
        r2 <- r5_get(u, df, "D28", st, sprintf("%s County results file (the page's own link today: %s)", cty, substr(pick$text[1], 1, 60)), 500)
        if (isTRUE(r2$ok) && identical(r5_magic(df, 4), "%PDF")) { fetched[hit$href == pick$href[1]] <- paste0("fetched to the cache of round 9 (", basename(df), ", ", file.size(df), " bytes, sha256 ", r5_sha(df), ", Last-Modified ", r2$lm, "); not among the files analysis.R reads"); log_line("D28", st, cty, "stored", df, file.size(df), "bytes | Last-Modified", r2$lm, "|", u) }
        else { if (file.exists(df) && !identical(r5_magic(df, 4), "%PDF")) unlink(df); fetched[hit$href == pick$href[1]] <- paste0("asked, not stored: ", if (!isTRUE(r2$requested)) r2$why else paste("HTTP", r2$status, r2$why)); log_line("D28", st, cty, "the file was not stored:", u) } }
      else log_line("D28", st, cty, "no summary file link on the page read today; nothing fetched") }
    out[[length(out) + 1]] <- if (nrow(hit)) hit[, .(state = st, county = cty, page = pg, page_status = r$status, text = substr(r9_ascii(text), 1, 200), href, is_file, new_since_cached_copy, fetched = fetched, note = "", read_utc = r5_now())] else data.table(state = st, county = cty, page = pg, page_status = r$status, text = "", href = "", is_file = NA, new_since_cached_copy = NA, fetched = "", note = "no link speaks of the 2026 general results", read_utc = r5_now()) }
  if (length(out)) { fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "county_watch_round9_2026.csv")); log_line("D28", "written: output/county_watch_round9_2026.csv") } }
# the guard's own record for D32 and R38 (c), at no request: a Wikimedia address and each named host's address are put to
# the guard OUTSIDE the step `named`; each must come back withheld (one "not requested" row each in the log)
r9_guardcheck <- function() { us <- c("https://en.wikipedia.org/wiki/Main_Page", "https://en.wikipedia.org/robots.txt", R9_NAMED$url); n_ <- 0L
  for (u in us) { r <- r5_get(u, file.path(R9D, "guardcheck.bin"), "R37", "", "guard check (D32, R38 c): this address must be withheld outside the step `named`"); if (isTRUE(r$requested)) stop("ROUND 9 guard check FAILED: a request left the script for ", u) else n_ <- n_ + 1L }
  log_line("R37", "guard check:", n_, "of", length(us), "addresses withheld (Wikimedia hosts under D32; the named hosts outside the step `named`); no request left the script") }
# ---- Virginia (D27): the one later attempt the guard's standing rule allows ----------------------------------------------
# In the full run of 2026-11-21 the three Virginia hosts answered HTTP 403 ("Access Denied") at 09:59:06, 10:03:17 and
# 10:03:18 UTC; the feed's copy of 16 November was kept. The guard's rule since round 5: a host that refused is not called
# again in the run; ONE later attempt is allowed, in a later run at least ten minutes after the refusal, and no third.
# The step `va` (not in the default steps) makes that one attempt for the feed host only: the same function and the same
# addresses as the full run (the block D25 to D27 below, evaluated from this file), nothing new. r5_allowed enforces the
# ten minutes and the count of refused runs; a second refusal ends Virginia for the round.
r9_va <- function() { src_ <- readLines("substack/analysis/download_data.R", warn = FALSE); a_ <- grep("^FEED_FORCE <- ", src_)[1]; b_ <- grep("^enhanced_voting_feeds\\(\"D25\"", src_)[1]; stopifnot(!is.na(a_), !is.na(b_), b_ > a_)
  eval(parse(text = src_[a_:(b_ - 1)]), envir = globalenv()); log_line("D27", "VA", "the one later attempt for the feed host (the guard's standing rule), at", r5_now())
  enhanced_voting_feeds("D27", "VA", "https://enr.elections.virginia.gov", "virginia", "va") }
run_round9 <- function() {
  if ("guardcheck" %in% R9_STEPS) r9_guardcheck()
  if ("watch" %in% R9_STEPS) r9_watch()
  if ("named" %in% R9_STEPS) r9_named()
  if ("d28" %in% R9_STEPS) r9_d28()
  if ("va" %in% R9_STEPS) r9_va()
  if (file.exists(R5_LOG)) { x <- fread(R5_LOG, colClasses = "character", sep = ","); x <- x[run_id == RUN_ID]; log_line("ROUND9", "requests of this run:", nrow(x), "| made", sum(x$requested == "TRUE"), "| refused", sum(x$refused == "TRUE"), "| withheld", sum(x$requested != "TRUE"), "| to a Wikimedia host:", sum(x$requested == "TRUE" & grepl(R9_WIKIMEDIA_RE, tolower(r5_host(x$url)), perl = TRUE)), "| hosts stopped:", paste(r5_blocked, collapse = ", ")) }
}
if (R9_ONLY) stop("R9_ONLY: the block ROUND 9 is a closed record (its named hosts are not named in round 12); use R12_ONLY=1")
# =================================================================================================================
# ROUND 12 (2026-11-24; analysis requests R45 and R46; the operator's scheduled rerun). Written and committed before its
# first request (D33). Every request below goes through r5_get (the fixed client string, a fresh handle, no added header,
# one request per second per host or the robots.txt crawl delay, one try, no redirect followed outside the guard, a
# refusal stops the host; D24, D25, D32 and D34 are in). The full run calls this block after the page tests; R12_ONLY=1
# runs only this block; R12=0 leaves it out. R12_STEPS selects its steps:
#   guardcheck  at no request: (i) D34, the classifier put to the answer Pennsylvania's host gave on 21 November (the
#          cached body: it must NOT read as a challenge) and to two fixed strings of code, a marker-only page and an
#          incident page (each must read as a challenge); (ii) D32 and the named hosts: a Wikimedia address, the three
#          named addresses and the six addresses of the hosts NOT named are put to the guard outside the step `named`;
#          each must be withheld, or the run stops.
#   watch  R46: the official pages of rounds 7 to 9, looked at again for certified or canvass files posted since
#          21 November (the record compared is output/official_pages_round9_2026.csv). A page the page tests of the same
#          run already read is taken from their copy and NOT asked again (D38). Nothing a link names is fetched here.
#   named  D34: Pennsylvania's Report Center page, once, after its robots.txt; if the page is served and itself links a
#          results export, that one export, once (W78 point 5). D37: Virginia's election feed (status, lastUpdated) and
#          Minnesota's media file stsenate.txt, one request each after the host's robots.txt. A refusal or a challenge
#          ends the host for the round. Raw responses stay in substack/data/cache/feeds_2026/round12/ (gitignored).
# The official hosts that refused on 21 November (Oklahoma, Michigan, Wisconsin, New York) are not asked (R12_NOT_NAMED).
# The county watch of round 9 (D28) and the six county files of D36 are not part of this block.
# The run of record of round 12:
#   R6_REFRESH=1 R6_STEPS=follow,pa,files,ev,asset R5_STEPS=nj Rscript substack/analysis/download_data.R > substack/analysis/download_log.txt 2>&1
# =================================================================================================================
R12_ONLY  <- identical(Sys.getenv("R12_ONLY"), "1")
R12_STEPS <- trimws(strsplit(Sys.getenv("R12_STEPS", "guardcheck,watch,named"), ",")[[1]])
R12D <- file.path(FEEDS, "round12"); dir.create(R12D, showWarnings = FALSE)
r12_reuse_file <- function(u) file.path(R12D, paste0("page_", substr(gsub("[^A-Za-z0-9]+", "_", sub("^https?://", "", u)), 1, 150), ".html"))
R12_NAMED <- fread(sep = "|", quote = "", colClasses = "character", text = r"(state|what|url
PA|Election Returns Report Center page (D34; ruling W78 point 5)|https://www.electionreturns.pa.gov/ReportCenter/Reports
VA|Department of Elections results application, election feed (D37; the address is built below from the cached election list)|https://enr.elections.virginia.gov/results/public/api/elections/virginia/
MN|Secretary of State media file stsenate.txt (D37; MANIFEST D24)|https://electionresultsfiles.sos.mn.gov/20261103/stsenate.txt
)")
R12_NOT_NAMED_URLS <- c("https://results.okelections.us/OKER/?elecDate=20261103", "https://results.okelections.gov/OKER/?elecDate=20261103", "https://mielections.us/election/results/DATA/2026GEN_MI_CENR_BY_COUNTY.xls",
                        "https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026", "https://elections.wi.gov/elections/election-results", "https://nyenr.elections.ny.gov/")
r12_guardcheck <- function() {
  # (i) D34 on the cached answer of 2026-11-21 and on two fixed strings of code (no request; the strings are test input of the classifier, not data)
  pb <- list.files(file.path(TERMS, "refusals"), pattern = "^www\\.electionreturns\\.pa\\.gov_20261121.*\\.body$", full.names = TRUE)
  if (length(pb)) { hd <- iconv(readChar(pb[1], min(8000, file.size(pb[1])), useBytes = TRUE), "UTF-8", "ASCII", sub = ""); c1 <- r5_classify(404L, file.size(pb[1]), hd, character(), path = pb[1])
    log_line("R45", "D34 classifier check | Pennsylvania's robots.txt answer of 2026-11-21 (", file.size(pb[1]), "bytes, HTTP 404 ) | text with scripts and markup removed:", nchar(r12_page_text(hd)), "characters:", substr(r12_page_text(hd), 1, 120), "| classified:", if (nzchar(c1)) c1 else "not a challenge (HTTP 404: no robots.txt)")
    if (nzchar(c1)) stop("ROUND 12 guard check FAILED: the D34 rule still reads the origin's not-found page as a challenge")
  } else log_line("R45", "D34 classifier check: the cached answer of 2026-11-21 is not in the cache; the rule is checked on the two fixed strings only")
  s1 <- "<html><head><META NAME=\"robots\" CONTENT=\"noindex,nofollow\"><script src=\"/_Incapsula_Resource?SWJIYLWA=x\"></script></head><body></body></html>"
  s2 <- "<html><head><script src=\"/_Incapsula_Resource?SWJIYLWA=x\"></script></head><body><iframe src=\"/_Incapsula_Resource?SWUDNSAI=31\">Request unsuccessful. Incapsula incident ID: 0-0</iframe></body></html>"
  c2 <- r5_classify(200L, nchar(s1), s1, character()); c3 <- r5_classify(200L, nchar(s2), s2, character()); c4 <- r5_classify(404L, 600L, "<html><body>challenge</body></html>", "cf-mitigated: challenge")
  log_line("R45", "D34 classifier check | marker-only page:", c2, "| incident page:", c3, "| header cf-mitigated at HTTP 404:", c4)
  if (!nzchar(c2) || !nzchar(c3) || !grepl("cf-mitigated", c4)) stop("ROUND 12 guard check FAILED: a challenge page is not read as a challenge")
  # (ii) the guard's own record, at no request
  us <- c("https://en.wikipedia.org/wiki/Main_Page", "https://en.wikipedia.org/robots.txt", R12_NAMED$url, R12_NOT_NAMED_URLS, paste0("https://", R12_NOT_NAMED, "/robots.txt")); n_ <- 0L
  for (u in us) { r <- r5_get(u, file.path(R12D, "guardcheck.bin"), "R45", "", "guard check (D32, D37, round 12): this address must be withheld outside the step `named`"); if (isTRUE(r$requested)) stop("ROUND 12 guard check FAILED: a request left the script for ", u) else n_ <- n_ + 1L }
  log_line("R45", "guard check:", n_, "of", length(us), "addresses withheld (Wikimedia hosts under D32; the three named hosts outside the step `named`; the six hosts not named, their robots.txt included); no request left the script") }
# ---- R46: the route watch -------------------------------------------------------------------------------------------------
r12_watch <- function() { P <- rbind(R7_OFFICIAL_PAGES, R8_OFFICIAL_EXTRA, R9_OFFICIAL_EXTRA); out <- list()
  oldf <- file.path(OUT, "official_pages_round9_2026.csv"); old <- if (file.exists(oldf)) fread(oldf, colClasses = "character", sep = ",") else NULL
  t26f <- file.path(OUT, "download_tests_2026.csv"); t26 <- if (file.exists(t26f)) fread(t26f, colClasses = "character", sep = ",") else NULL
  blank <- function(z, u, r, note) data.table(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = 0, page_last_modified = NA_character_, text = "", href = "", new_since_20261121 = NA, says_certif = NA, says_official_results = NA, says_canvass = NA, reused_page_of_this_run = FALSE, note = note, read_utc = r5_now())
  for (i in seq_len(nrow(P))) { z <- P[i]; u <- z$url
    if (z$state == "OK" && i == 2 && !is.null(t26)) { u2 <- t26[state == "OK" & grepl("november-general", url)]$url; if (length(u2)) u <- u2[1] }   # the address the standing test reads
    dest <- file.path(R12D, sprintf("official_%s_%d.html", z$state, i)); rf <- r12_reuse_file(u)
    reuse <- file.exists(rf) && file.size(rf) >= 1000 && file.mtime(rf) >= t_start
    r <- if (reuse) { file.copy(rf, dest, overwrite = TRUE); log_line("R46", z$state, z$what, "| read by the page tests of this run at", format(file.mtime(rf), "%H:%M:%S UTC", tz = "UTC"), ": that copy is used, no request (D38)"); list(ok = TRUE, status = 200L, requested = FALSE, lm = NA_character_) } else r5_get(u, dest, "R46", z$state, paste("official page, looked at again:", z$what), 1000)
    if (!isTRUE(r$ok)) { out[[length(out) + 1]] <- blank(z, u, r, if (!isTRUE(r$requested)) paste("not requested:", r$why) else paste0("not served: ", r$why, " (HTTP ", r$status, ")")); next }
    a <- r5_anchors(dest, u); k <- r9_ascii(paste(a$text, r9_dec(a$href)))
    hit <- a[(grepl(R9_WATCH_RE1, k, ignore.case = TRUE) & grepl(R9_WATCH_RE2, k, ignore.case = TRUE)) | grepl("\\.(csv|zip|xlsx?|txt)([?#]|$)", a$href, ignore.case = TRUE)]
    tx <- r9_ascii(r6_text(dest)); known <- !is.null(old) && nrow(old[page == u & nzchar(href)]) > 0; served_before <- !is.null(old) && nrow(old[page == u & page_status == "200"]) > 0
    isnew <- if (!served_before) rep(NA, nrow(hit)) else !(hit$href %in% old$href)
    sc <- grepl("certif", tx, ignore.case = TRUE); so <- grepl("official results", tx, ignore.case = TRUE); sv <- grepl("canvass", tx, ignore.case = TRUE)
    log_line("R46", z$state, z$what, "| bytes", file.size(dest), "| Last-Modified", r$lm, "| anchors", nrow(a), "| links that speak of 2026 results, a canvass or a certification, or name a data file:", nrow(hit), "| of those, not in the record of 21 November:", if (served_before) sum(isnew %in% TRUE) else "(page not served on 21 November)", "| the page text says 'certif':", sc, "| 'official results':", so, "| 'canvass':", sv)
    if (nrow(hit) && (!served_before || any(isnew %in% TRUE))) print(utils::head(hit[if (served_before) isnew %in% TRUE else TRUE, .(text = substr(r9_ascii(text), 1, 70), href = substr(r9_ascii(href), 1, 150))], 60))
    if (so) { m_ <- regmatches(tx, gregexpr(".{0,160}official results.{0,200}", tx, ignore.case = TRUE, perl = TRUE))[[1]]; cat("  passages with 'official results':\n"); cat(paste0("   ", utils::head(unique(m_), 4)), sep = "\n") }
    out[[length(out) + 1]] <- if (nrow(hit)) hit[, .(state = z$state, what = z$what, page = u, page_status = r$status, page_bytes = file.size(dest), page_last_modified = r$lm, text = substr(r9_ascii(text), 1, 200), href, new_since_20261121 = isnew, says_certif = sc, says_official_results = so, says_canvass = sv, reused_page_of_this_run = reuse, note = if (served_before) "" else "page not served on 21 November: every link is listed", read_utc = r5_now())] else { b_ <- blank(z, u, r, "no such link"); b_[, `:=`(page_bytes = file.size(dest), says_certif = sc, says_official_results = so, says_canvass = sv, reused_page_of_this_run = reuse)]; b_ } }
  fwrite(rbindlist(out, fill = TRUE), file.path(OUT, "official_pages_round12_2026.csv")); log_line("R46", "written: output/official_pages_round12_2026.csv") }
# ---- D34 and D37: the named hosts -----------------------------------------------------------------------------------------
r12_named <- function() { stopifnot(all(r5_host(R12_NAMED$url) %in% R9_NAMED_HOSTS), !anyDuplicated(r5_host(R12_NAMED$url)), !any(R9_NAMED_HOSTS %in% R12_NOT_NAMED)); out <- list(); r9_active <<- TRUE; on.exit(r9_active <<- FALSE)
  # (the two JSON helpers are defined further down, for the feeds; an R12_ONLY run stops before them, so the step carries its own)
  read_json_file <- function(p) tryCatch(jsonlite::fromJSON(p, simplifyVector = FALSE), error = function(e) NULL)
  en_text <- function(x) { if (is.null(x)) return(NA_character_); if (is.character(x)) return(x[1]); for (t in x) if (identical(t$languageId, "en")) return(t$text); if (length(x)) x[[1]]$text else NA_character_ }
  for (i in seq_len(nrow(R12_NAMED))) { z <- R12_NAMED[i]; host <- r5_host(z$url); u <- z$url; rid <- if (z$state == "PA") "R45" else "R46"
    row <- data.table(state = z$state, host = host, what = z$what, url = u, robots = "", requested = FALSE, status = NA_integer_, bytes = 0, content_type = NA_character_, last_modified = NA_character_, answer = "", body_is = "", finding = "", links_of_interest = "", read_utc = "")
    if (z$state == "VA") {   # the election's public id, from the election list read on 4 November (no request), as enhanced_voting_feeds reads it
      j <- read_json_file(file.path(FEEDS, "va_jurisdiction.json")); els <- if (is.null(j)) list() else Filter(function(e) identical(e$electionDate, "2026-11-03"), j$elections)
      if (length(els) > 1) { g <- Filter(function(e) grepl("General", en_text(e$name), ignore.case = TRUE), els); if (length(g)) els <- g }
      if (!length(els)) { row$answer <- "not requested: the cached election list names no election of 2026-11-03"; log_line(rid, "VA", row$answer); out[[length(out) + 1]] <- row; next }
      u <- paste0(u, els[[1]]$publicElectionId); row$url <- u }
    dest <- file.path(R12D, paste0("named_", gsub("[^a-z0-9]+", "_", tolower(host)), ".bin")); if (file.exists(dest)) unlink(dest)
    st_ <- r9_named_state(host); if (st_$pages >= 1L || isTRUE(st_$refused)) { row$answer <- "not requested: this round's one request to the host was already made, or the host refused this round"; log_line(rid, z$state, host, "|", row$answer); out[[length(out) + 1]] <- row; next }
    tm <- r5_terms(rid, z$state, r6_origin(u)); row$robots <- tm$text
    if (!isTRUE(tm$proceed)) { row$answer <- paste("stopped at the robots.txt:", tm$text); row$read_utc <- r5_now(); log_line(rid, z$state, host, "| the one request is NOT made:", tm$text); out[[length(out) + 1]] <- row; next }
    r <- r5_get(u, dest, rid, z$state, paste("the one request the dispatch names:", z$what)); row$read_utc <- r5_now()
    row$requested <- isTRUE(r$requested); row$status <- r$status; row$bytes <- r$bytes; row$content_type <- if (is.null(r$ctype)) NA_character_ else r$ctype; row$last_modified <- if (is.null(r$lm)) NA_character_ else r$lm
    row$answer <- if (!isTRUE(r$requested)) paste("not requested:", r$why) else if (isTRUE(r$refused)) paste0("REFUSED or challenged: ", r$why, " (HTTP ", r$status, ")") else if (isTRUE(r$ok)) "served" else paste0("not served: HTTP ", r$status)
    if (!(isTRUE(r$ok) && file.exists(dest))) { log_line(rid, z$state, host, "|", row$answer); out[[length(out) + 1]] <- row; next }
    rb <- readBin(dest, "raw", 8); hx <- paste(sprintf("%02x", as.integer(rb)), collapse = " "); html <- isTRUE(r$html) || grepl("<html|<!DOCTYPE", substr(r6_raw(dest), 1, 3000), ignore.case = TRUE)
    row$body_is <- if (html) "an HTML page" else if (startsWith(hx, "25 50 44 46")) "a PDF" else if (startsWith(hx, "50 4b")) "a zip container (xlsx or zip)" else if (startsWith(hx, "7b") || startsWith(hx, "5b")) "JSON" else paste0("a file starting ", hx)
    if (z$state == "PA") {
      if (!html) { row$finding <- "served, not an HTML page; nothing followed"; log_line(rid, "PA", host, "| SERVED", row$body_is, "|", r$bytes, "bytes | sha256", r5_sha(dest)) }
      else { a <- r5_anchors(dest, u); k <- r9_ascii(paste(a$text, r9_dec(a$href))); b <- r6_raw(dest); tx <- r9_ascii(r6_text(dest))
        src <- unique(sub("(?is)^<script\\b[^>]*?src\\s*=\\s*[\"']?([^\"' >]+).*$", "\\1", unlist(regmatches(b, gregexpr("(?is)<script\\b[^>]*?src\\s*=\\s*[\"']?[^\"' >]+", b, perl = TRUE))), perl = TRUE))
        hit <- a[grepl("2026|result|canvass|certif|export|download|\\.(csv|zip|xlsx?|txt|json|xml)([?#]|$)", k, ignore.case = TRUE)]; row$links_of_interest <- paste(utils::head(paste0(hit$href, " [", substr(r9_ascii(hit$text), 1, 50), "]"), 40), collapse = " ; ")
        log_line(rid, "PA", host, "| SERVED an HTML page:", r$bytes, "bytes | title:", substr(r9_ascii(str_first(b, "(?is)<title[^>]*>(.*?)</title>")), 1, 120), "| anchors", nrow(a), "| links of interest", nrow(hit), "| scripts", length(src), "| text length", nchar(tx), "| says 'official':", grepl("official", tx, ignore.case = TRUE), "| 'certif':", grepl("certif", tx, ignore.case = TRUE))
        if (nrow(hit)) print(utils::head(hit[, .(text = substr(r9_ascii(text), 1, 60), href = substr(r9_ascii(href), 1, 150))], 40)); if (length(src)) print(utils::head(r9_ascii(src), 30)); cat("  text, first 600 characters:", substr(tx, 1, 600), "\n")
        # W78 point 5: at most ONE results export the page itself links (a file address on the same host that speaks of results; never an address the page does not link)
        ex <- a[r5_host(href) == host & grepl("\\.(csv|zip|xlsx?|txt|json|xml)([?#]|$)|export|download", r9_dec(href), ignore.case = TRUE) & grepl("result|return|export|2026|general", r9_ascii(paste(text, r9_dec(href))), ignore.case = TRUE) & !grepl("primary|special|20(0[0-9]|1[0-9]|2[0-5])", r9_ascii(paste(text, r9_dec(href))), ignore.case = TRUE)]
        if (!nrow(ex)) { row$finding <- sprintf("the page is served (%d anchors, %d scripts, %d characters of text) and links no results export; nothing further asked", nrow(a), length(src), nchar(tx)); log_line(rid, "PA", host, "|", row$finding) }
        else { o_ <- order(-grepl("2026", r9_ascii(paste(ex$text, ex$href))), -grepl("\\.(csv|zip|xlsx?)([?#]|$)", ex$href, ignore.case = TRUE)); e1 <- ex[o_][1]; R12_SECOND <<- gsub(" ", "%20", e1$href, fixed = TRUE); df <- file.path(R12D, "pa_report_center_export.bin"); if (file.exists(df)) unlink(df)
          log_line(rid, "PA", host, "| the page links", nrow(ex), "export address(es); the one asked:", R12_SECOND, "[", substr(r9_ascii(e1$text), 1, 60), "]")
          r2 <- r5_get(R12_SECOND, df, rid, "PA", paste("the one results export the Report Center page itself links (W78 point 5):", substr(r9_ascii(e1$text), 1, 60)), 100, long = TRUE)
          row$finding <- if (isTRUE(r2$ok) && file.exists(df)) sprintf("export served: %s, %s bytes, type %s, Last-Modified %s, sha256 %s; kept in the cache as %s; it enters the run only with a MANIFEST row, a converter and the keyed import check", R12_SECOND, file.size(df), r2$ctype, r2$lm, r5_sha(df), df) else paste0("export asked, not served: ", R12_SECOND, " | ", if (!isTRUE(r2$requested)) r2$why else paste("HTTP", r2$status, r2$why))
          log_line(rid, "PA", host, "|", row$finding); if (isTRUE(r2$ok) && file.exists(df)) cat("  first 500 bytes:", substr(r9_ascii(r6_raw(df)), 1, 500), "\n") } } }
    if (z$state == "VA") { e <- read_json_file(dest); o <- read_json_file(file.path(FEEDS, "va_election.json")); g_ <- function(x, k) if (is.null(x) || is.null(x[[k]])) NA_character_ else as.character(x[[k]])
      if (is.null(e)) { row$finding <- "served, not readable as the election feed"; log_line(rid, "VA", host, "|", row$finding) }
      else { same <- identical(g_(e, "lastUpdated"), g_(o, "lastUpdated")); file.copy(dest, file.path(R12D, "va_election_r12.json"), overwrite = TRUE)
        row$finding <- sprintf("election feed today: isOfficialResults %s, asOf %s, lastUpdated %s | the copy the run reads (16 November): isOfficialResults %s, lastUpdated %s | %s", g_(e, "isOfficialResults"), g_(e, "asOf"), g_(e, "lastUpdated"), g_(o, "isOfficialResults"), g_(o, "lastUpdated"),
          if (same) "lastUpdated is the same: the data feed on disk is the count the host serves today" else "lastUpdated moved: the data feed on disk is older than the host's; reading it needs a second request, which the grant of this round does not hold. The feeds on disk are NOT replaced (the status and the counts the run reads stay of one time)")
        log_line(rid, "VA", host, "|", row$finding) } }
    if (z$state == "MN") { cur_f <- file.path(OPEN, "mn_2026_stsenate.txt"); l_new <- tryCatch(readLines(dest, warn = FALSE), error = function(e) character()); l_old <- tryCatch(readLines(cur_f, warn = FALSE), error = function(e) character())
      nf <- function(l) if (length(l)) unique(lengths(strsplit(l[nzchar(l)], ";", fixed = TRUE))) else integer(); same <- identical(r5_sha(dest), r5_sha(cur_f)); file.copy(dest, file.path(R12D, "mn_stsenate_r12.txt"), overwrite = TRUE)
      okfmt <- !html && length(l_new) >= length(l_old) && length(l_new) > 0 && identical(sort(nf(l_new)), sort(nf(l_old)))
      if (same) row$finding <- sprintf("stsenate.txt served (%s bytes, Last-Modified %s): byte-identical to the copy the run reads (sha256 %s); nothing replaced", r$bytes, r$lm, r5_sha(dest))
      else if (okfmt) { file.copy(dest, cur_f, overwrite = TRUE); row$finding <- sprintf("stsenate.txt served (%s bytes, %d rows, Last-Modified %s) and differs from the copy of 16 November (%d rows): the same layout, so it replaces substack/data/open/mn_2026_stsenate.txt. LegislativeByDistrict.txt and ushouse.txt were NOT asked (one request) and stay of 13 November", r$bytes, length(l_new), r$lm, length(l_old)) }
      else row$finding <- sprintf("stsenate.txt served (%s bytes, %d rows, Last-Modified %s) in a layout that differs from the copy on disk; NOT swapped in", r$bytes, length(l_new), r$lm)
      log_line(rid, "MN", host, "|", row$finding) }
    out[[length(out) + 1]] <- row }
  N <- rbindlist(out, fill = TRUE); fwrite(N, file.path(OUT, "named_hosts_round12_2026.csv")); log_line("R46", "written: output/named_hosts_round12_2026.csv"); print(N[, .(state, host, status, bytes, answer = substr(answer, 1, 90), body_is)]) }
run_round12 <- function() {
  # each step is closed by its own handler: an error in a step of this round is logged and the run goes on to its end (the run of record of round 9 stopped in its last step and had to be completed by a second run)
  step <- function(nm, f) if (nm %in% R12_STEPS) tryCatch(f(), error = function(e) { if (grepl("guard check FAILED", conditionMessage(e))) stop(e); log_line("ROUND12", "STEP", nm, "ENDED WITH AN ERROR (logged; the run continues):", conditionMessage(e)) })
  step("guardcheck", r12_guardcheck); step("watch", r12_watch); step("named", r12_named)
  if (file.exists(R5_LOG)) { x <- fread(R5_LOG, colClasses = "character", sep = ","); x <- x[run_id == RUN_ID]; log_line("ROUND12", "requests of this run:", nrow(x), "| made", sum(x$requested == "TRUE"), "| refused", sum(x$refused == "TRUE"), "| withheld", sum(x$requested != "TRUE"), "| to a Wikimedia host:", sum(x$requested == "TRUE" & grepl(R9_WIKIMEDIA_RE, tolower(r5_host(x$url)), perl = TRUE)), "| to a host not named this round:", sum(x$requested == "TRUE" & r5_host(x$url) %in% R12_NOT_NAMED), "| hosts stopped:", paste(r5_blocked, collapse = ", ")) }
}
# =================================================================================================================
# ROUND 14 (2026-11-28; analysis request R49): the operator's browser downloads of 27 and 28 November are copied from
# substack/data/operator_drop/ into substack/data/uploads/<MANIFEST id>/ (gitignored, never committed), unchanged, each with
# its SHA-256. The operator's own record of each file (the three notes files: page address, time, what the page says about
# official or unofficial) is parsed and written beside the copy as README.txt, and the whole record goes to
# output/operator_files_round14.csv. NO REQUEST is made here: nothing is fetched, no Wikimedia host and no github.com
# address is called. Files the notes list and the drop does not hold are recorded as not received.
# =================================================================================================================
R14_DROP <- "substack/data/operator_drop"; R14_UPL <- "substack/data/uploads"
R14_FILES <- rbindlist(list(
  data.table(file = "MI_votehistory_election_data_2026-11-27.txt", id = "D93", state = "MI", kind = "official state file", note_key = "MI_votehistory_election_data_2026-11-27.txt"),
  data.table(file = "MN_ushouse_2026-11-27.txt", id = "D94", state = "MN", kind = "official state file", note_key = "MN_ushouse_2026-11-27.txt"),
  data.table(file = "OH_11032026GenUnTotCanSumm11272026-2122.xlsx", id = "D95", state = "OH", kind = "official state file", note_key = "OH: file saved under the site's own file name (not renamed)"),
  data.table(file = c("NY_state_senate_2026-11-27.html", "NY_assembly_2026-11-27.html", "NY_congress_2026-11-27.html"), id = "D96", state = "NY", kind = "official results page as displayed", note_key = c("NY_state_senate_2026-11-27.html", "NY_assembly_2026-11-27.html", "NY_congress_2026-11-27.html")),
  data.table(file = c("VA_election_2026-11-27.json", "VA_data_2026-11-27.json"), id = "D97", state = "VA", kind = "official feed file", note_key = c("VA_election_2026-11-27.json", "VA_data_2026-11-27.json")),
  data.table(file = "PA_Monroe_official_results_2026-11-28.xlsx", id = "D98", state = "PA", kind = "official county file", note_key = "PA_Monroe_official_results_2026-11-28.xlsx"),
  data.table(file = "PA_Northumberland_unofficial_overall_2026-11-28.pdf", id = "D99", state = "PA", kind = "official county file", note_key = "PA_Northumberland_unofficial_overall_2026-11-28.pdf"),
  data.table(file = c("PA_wikipedia_ushouse_2026-11-27.html", "PA_wikipedia_stsenate_2026-11-27.html", "PA_wikipedia_sthouse_2026-11-27.html", "OK_wikipedia_ushouse_2026-11-27.html"), id = "D100", state = c("PA", "PA", "PA", "OK"), kind = "compilation: Wikipedia page as saved",
             note_key = c("PA_wikipedia_ushouse_2026-11-27.html", "PA_wikipedia_stsenate_2026-11-27.html", "PA_wikipedia_sthouse_2026-11-27.html", "OK_wikipedia_ushouse_2026-11-27.html")),
  data.table(file = c("OK_openelections_20261103_general_county_2026-11-28.csv", "OK_openelections_20261103_general_precinct_2026-11-28.csv.zip"), id = "D101", state = "OK", kind = "compilation: OpenElections file",
             note_key = c("OK_openelections_20261103_general_county_2026-11-28.csv", "OK_openelections_20261103_general_precinct_2026-11-28.csv"))))
R14_NOT_RECEIVED <- c("NJ_Burlington_summary_2026-11-27.zip", "NJ_Morris_summary_2026-11-27.zip", "NJ_Warren_official_summary_2026-11-27.pdf", "MN_stsenate_2026-11-27.txt", "MN_LegislativeByDistrict_2026-11-27.txt")
run_round14 <- function() {
  notes_f <- file.path(R14_DROP, c("NOTES_2026-11-27.txt", "NOTES_2026-11-27_addendum.txt", "NOTES_2026-11-28_addendum.txt")); notes_f <- notes_f[file.exists(notes_f)]
  N <- rbindlist(lapply(notes_f, function(f) { L <- readLines(f, warn = FALSE, encoding = "UTF-8"); L <- L[grepl(" | ", L, fixed = TRUE)]; cells <- lapply(strsplit(L, " | ", fixed = TRUE), trimws); cells <- cells[lengths(cells) >= 4]
    if (!length(cells)) return(NULL); data.table(notes_file = basename(f), nkey = vapply(cells, `[`, "", 1), page_address = vapply(cells, `[`, "", 2), downloaded_utc = vapply(cells, `[`, "", 3), operator_note = vapply(cells, function(z) paste(z[4:length(z)], collapse = " | "), "")) }))
  sha <- function(f) if (requireNamespace("digest", quietly = TRUE)) digest::digest(file = f, algo = "sha256") else NA_character_
  out <- list()
  for (i in seq_len(nrow(R14_FILES))) { z <- R14_FILES[i]; src <- file.path(R14_DROP, z$file); dd <- file.path(R14_UPL, z$id); n <- N[nkey == z$note_key]
    row <- data.table(file = z$file, manifest_id = z$id, state = z$state, kind = z$kind, received = file.exists(src), bytes = if (file.exists(src)) file.size(src) else NA_real_, sha256 = if (file.exists(src)) sha(src) else NA_character_, copied_to = NA_character_, copy_identical = NA,
                      notes_file = if (nrow(n)) n$notes_file[1] else NA_character_, page_address = if (nrow(n)) n$page_address[1] else NA_character_, downloaded_utc = if (nrow(n)) n$downloaded_utc[1] else NA_character_, operator_note = if (nrow(n)) n$operator_note[1] else "no row for this file in the operator's notes files; the date in its name is the operator's")
    if (file.exists(src)) { dir.create(dd, showWarnings = FALSE, recursive = TRUE); dest <- file.path(dd, z$file)
      if (!file.exists(dest) || !identical(sha(dest), row$sha256) || FORCE) file.copy(src, dest, overwrite = TRUE)
      row[, `:=`(copied_to = dest, copy_identical = identical(sha(dest), sha256))]
      log_line(z$id, z$state, "operator file copied (no request):", z$file, "|", row$bytes, "bytes | sha256", row$sha256, "| copy identical:", row$copy_identical, "| page:", row$page_address, "| downloaded:", row$downloaded_utc)
    } else log_line(z$id, z$state, "operator file NOT in the drop:", z$file)
    out[[i]] <- row }
  for (f in R14_NOT_RECEIVED) { n <- N[nkey == f]; out[[length(out) + 1]] <- data.table(file = f, manifest_id = NA_character_, state = substr(f, 1, 2), kind = "listed in the operator's notes, not in the drop", received = file.exists(file.path(R14_DROP, f)), bytes = NA_real_, sha256 = NA_character_, copied_to = NA_character_, copy_identical = NA,
    notes_file = if (nrow(n)) n$notes_file[1] else NA_character_, page_address = if (nrow(n)) n$page_address[1] else NA_character_, downloaded_utc = if (nrow(n)) n$downloaded_utc[1] else NA_character_, operator_note = if (nrow(n)) n$operator_note[1] else NA_character_)
    log_line("R49", "listed in the operator's notes and NOT received:", f) }
  O <- rbindlist(out, fill = TRUE); fwrite(O, file.path(OUT, "operator_files_round14.csv"))
  # the README.txt beside each copy: the operator's own record, verbatim. Ohio's and New York's also carry one table row per
  # file in the layout analysis.R's read_upload_readme reads (state | file | address | time | status | notes).
  iso <- function(x) { m <- regmatches(x, regexpr("[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}(:[0-9]{2})?Z", x)); if (!length(m)) return(NA_character_); m <- sub("Z$", "", m); if (nchar(m) == 16) m <- paste0(m, ":00"); sub("T", " ", m) }
  for (id_ in unique(R14_FILES$id)) { o <- O[manifest_id %in% id_ & received == TRUE]; if (!nrow(o)) next
    txt <- c(sprintf("Operator-supplied file(s), copied by substack/analysis/download_data.R (block ROUND 14, run %s) from substack/data/operator_drop/, unchanged. No request was made for them.", RUN_ID),
             "The operator's own record of each file (the notes files in substack/data/operator_drop/), verbatim:", "")
    for (j in seq_len(nrow(o))) txt <- c(txt, sprintf("%s (%s bytes; sha256 %s)", o$file[j], format(o$bytes[j], big.mark = ","), o$sha256[j]), sprintf("  page: %s", o$page_address[j]), sprintf("  downloaded: %s", o$downloaded_utc[j]), sprintf("  the operator's note (%s): %s", o$notes_file[j], o$operator_note[j]), "")
    if (id_ %in% c("D95", "D96")) for (j in seq_len(nrow(o))) { t_ <- iso(o$downloaded_utc[j]); hm <- if (is.na(t_)) "" else substr(t_, 12, 19)
      status <- if (id_ == "D95") "Unofficial (the page: Results are unofficial until the Secretary of State certifies the results of the election); official canvass results expected about three weeks after the election; Election Day precincts reporting 8,834 of 8,834 (100%)" else gsub("\\|", "/", o$operator_note[j])
      txt <- c(txt, sprintf("| %s | %s | %s | %s UTC / %s UTC | %s | %s bytes; sha256 %s; the time is the operator's (%s) |", o$state[j], o$file[j], gsub("\\|", "/", o$page_address[j]), substr(t_, 1, 19), hm, status, format(o$bytes[j], big.mark = ","), o$sha256[j], o$downloaded_utc[j])) }
    writeLines(txt, file.path(R14_UPL, id_, "README.txt")) }
  log_line("ROUND14", "operator files received and copied:", nrow(O[received == TRUE & !is.na(copied_to)]), "| all copies identical to the drop:", all(O[received == TRUE & !is.na(copied_to)]$copy_identical), "| listed and not received:", nrow(O[received == FALSE]), "| record:", file.path(OUT, "operator_files_round14.csv"), "| requests made by this block: 0")
  invisible(O)
}
if (R14_ONLY) { run_round14(); log_line("done (R14_ONLY) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }
if (R12_ONLY) { run_round12(); log_line("done (R12_ONLY) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }
# Round 7: R7_RESUME=1 runs the remainder of a full run that was stopped: the blocks ROUND 6 and ROUND 5 (their steps as
# R6_STEPS and R5_STEPS name them), the 2026 page tests and link watch (the block TEST2026 below, evaluated from this file),
# then the block ROUND 7. The sources the stopped run had already read are not asked again.
r7_tests_2026 <- function() { src_ <- readLines("substack/analysis/download_data.R", warn = FALSE); a_ <- grep("^TEST_2026 <- ", src_)[1]; b_ <- grep("^# ---- inventory ---", src_)[1]; eval(parse(text = src_[a_:(b_ - 1)]), envir = globalenv()) }
if (identical(Sys.getenv("R7_RESUME"), "1")) { log_line("R7_RESUME: the remainder of the full run | ROUND 6 steps:", paste(R6_STEPS, collapse = ","), "| ROUND 5 steps:", paste(R5_STEPS, collapse = ","), "| ROUND 7 steps:", paste(R7_STEPS, collapse = ","))
  run_round6(); run_round5(); r7_tests_2026(); run_round7(); log_line("done (R7_RESUME) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }
if (R6_ONLY) { run_round6(); log_line("done (R6_ONLY) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }
if (R5_ONLY) { run_round5(); log_line("done (R5_ONLY) in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes"); sink(); quit(save = "no", status = 0) }


# ---- state tables ---------------------------------------------------------------------------
states <- data.table(
  st   = c("TX","GA","AZ","OH","PA","IN","WI","NC","MI","NY","OK","IA","NM","TN","MN","AL","SC","VA","NJ"),
  fips = c("48","13","04","39","42","18","55","37","26","36","40","19","35","47","27","01","45","51","34"),
  medsl24 = c(13731167,13731164,13731136,13731161,13731153,13731143,13731159,13731149,13731148,13731135,
              13731165,13731166,13731177,13731160,13731176,13731172,13731158,13731156,13731174),
  medsl22 = c(10855154,10855164,14249794,10855174,10855169,10855180,10855181,10855142,14248930,10855145,
              10855147,10855151,10855137,10855152,10855150,10855153,10855139,NA,NA),
  medsl22_csv = c(FALSE,FALSE,FALSE,FALSE,FALSE,FALSE,FALSE,FALSE,TRUE,FALSE,FALSE,FALSE,FALSE,FALSE,FALSE,FALSE,FALSE,NA,NA),
  medsl18 = c(6692616,6692609,NA,6692599,6692580,6692610,6692589,6692617,6692593,6692578,
              6692585,6692582,6692595,6692576,6692608,6692618,NA,NA,NA),
  vest20  = c(12070365,11070054,4864722,14304791,14304796,5143396,14304795,11595848,9865421,5259468,
              5790364,14304797,5425599,11070058,11595851,4751074,11070057,11070061,12070367)
)
# MEDSL 2024 files: .csv for AZ, NC, NY, OH; .tab otherwise (Dataverse listing, 2026-11-02)
states[, medsl24_ext := ifelse(st %in% c("AZ","NC","NY","OH"), "csv", "tab")]
# counties only (treatment-list geocoding of Epoch sites outside the 19 election states)
extra_fips <- c(MO = "29", WY = "56", UT = "49", NV = "32", ND = "38", OR = "41", NE = "31",
                MS = "28", ID = "16", LA = "22")

dv <- function(id) sprintf("https://dataverse.harvard.edu/api/access/datafile/%s?gbrecs=true", id)

# ---- D01, D02 Epoch AI (CC BY) ------------------------------------------------------------
fetch("https://epoch.ai/data/data_centers/data_centers.csv", file.path(OPEN, "epoch_data_centers.csv"), 10000, "D01")
fetch("https://epoch.ai/data/data_centers/data_center_timelines.csv", file.path(OPEN, "epoch_data_center_timelines.csv"), 10000, "D02")

# ---- D05 IM3 Open Source Data Center Atlas: official MSD-LIVE record first, mirror second ---
# round 6 (D12): the record's file list is requested through the guarded requester as well (no httr2 call is left)
msd_f <- file.path(CACHE, "msdlive_p147s-4h760_files.json")
# dispatch 3: the list is asked for once; a copy in the cache makes no request (FORCE=1 asks again)
msd_r <- if (file.exists(msd_f) && file.size(msd_f) > 0 && !FORCE) { log_line("D05", "MSD-LIVE record file list in the cache; no request"); list(status = 200L, ok = TRUE) } else r5_get("https://data.msdlive.org/api/records/p147s-4h760/files", msd_f, "D05", "", "MSD-LIVE record file list", 1, feedlog = FALSE)
msd <- list(status = msd_r$status, body = if (isTRUE(msd_r$ok)) paste(readLines(msd_f, warn = FALSE), collapse = "\n") else "")
msd_files <- tryCatch(fromJSON(msd$body)$entries, error = function(e) NULL)
log_line("D05", "MSD-LIVE record p147s-4h760 files endpoint status", msd$status,
         "| files:", paste(msd_files$key, msd_files$size, collapse = "; "))
msd_data <- if (!is.null(msd_files)) msd_files[grepl("\\.(csv|zip|gpkg|geojson)$", msd_files$key), ] else NULL
if (!is.null(msd_data) && nrow(msd_data) > 0) {
  fetch(msd_data$links$content[1], file.path(CACHE, msd_data$key[1]), 1000, "D05", "official MSD-LIVE file")
} else {
  log_line("D05", "official MSD-LIVE record offers no data file (only dummy.txt); using the mirror (control variable only)")
}
fetch("https://huggingface.co/datasets/sarkarghya/im3_open_source_data_center_atlas_v2026.02.09/resolve/main/im3_open_source_data_center_atlas_v2026.02.09.csv",
      file.path(OPEN, "im3_data_center_atlas_mirror.csv"), 10000, "D05", "mirror CSV")

# ---- D06 MEDSL U.S. House 1976-2024 (Dataverse guestbook refuses the API download; manual) --------
# The API returns HTTP 400 "guestbook response required" (2026-11-02); the browser download works after the
# guestbook form. Not fetched here (NEEDED_DATASETS N10): analysis.R reads the file when the operator places it
# at substack/data/uploads/D06/1976-2024-house.tab (or .csv) or substack/data/open/medsl_house_1976_2024.tab.
d06_paths <- c("substack/data/uploads/D06/1976-2024-house.tab", "substack/data/uploads/D06/1976-2024-house.csv",
               file.path(OPEN, "medsl_house_1976_2024.tab"))
d06_here <- d06_paths[file.exists(d06_paths)]
if (length(d06_here)) {
  log_line("D06", "operator file present:", d06_here[1], file.size(d06_here[1]), "bytes (read by analysis.R)")
} else {
  log_line("D06", "MANUAL STEP (NEEDED_DATASETS N10): not fetched; the Dataverse guestbook refuses the API download",
           "(HTTP 400, 2026-11-02). US House 2024 baselines come from D21 (House Clerk statistics) until the file is placed.")
}

# ---- D21 House Clerk, Statistics of the Presidential and Congressional Election of November 5, 2024 (PDF) ----
# US government work; official US House 2024 totals by district (the US House baseline source when D06 is absent)
fetch("https://clerk.house.gov/member_info/electionInfo/2024/statistics2024.pdf", file.path(OPEN, "house_clerk_statistics2024.pdf"), 100000, "D21", "House Clerk 2024 statistics PDF")
# ---- D22 House Clerk member list (XML; statedistrict, party, lastname): US House incumbent roster -------------
fetch("https://clerk.house.gov/xml/lists/MemberData.xml", file.path(OPEN, "house_clerk_MemberData.xml"), 100000, "D22", "House Clerk MemberData.xml")

# ---- D07 MEDSL 2024 precinct files by state (CC0) --------------------------------------------
for (i in seq_len(nrow(states))) {
  s <- states[i]
  fetch(dv(s$medsl24), file.path(CACHE, sprintf("medsl_2024_%s.%s", tolower(s$st), s$medsl24_ext)), 100000,
        "D07", sprintf("2024 %s", s$st))
}
# ---- D08 and D08a MEDSL 2022 precinct files by state (CC0) -----------------------------------
for (i in seq_len(nrow(states))) {
  s <- states[i]; if (is.na(s$medsl22)) next
  ext <- if (isTRUE(s$medsl22_csv)) "zip" else "tab"
  fetch(dv(s$medsl22), file.path(CACHE, sprintf("medsl_2022_%s.%s", tolower(s$st), ext)), 50000,
        if (s$st %in% c("AZ","SC")) "D08a" else "D08", sprintf("2022 %s", s$st))
}
# ---- D08b, D08c: MEDSL 2022 national state-office and US House precinct files (CC0): the per-state 2022
# files for AZ, MI and IN hold local offices only, so their state legislative and US House returns come from here
fetch(dv(14249788), file.path(CACHE, "medsl_2022_state_offices_national.csv"), 1e6, "D08b", "2022 STATE_precinct_general.csv (863 MB)")
fetch(dv(13996912), file.path(CACHE, "medsl_2022_us_house_national.tab"), 1e6, "D08c", "2022 HOUSE_precinct_general.tab (159 MB)")
# ---- D09 MEDSL 2018 and D10 MEDSL county presidential 2000-2024: not fetched -------------------------------
# Both are refused by the Dataverse guestbook over the API (HTTP 400 "guestbook response required", 2026-11-02;
# the browser download works after the guestbook form). D09 is not needed by the frozen specification; D10 is
# replaced by D07 (2024), D10b (2020) and D10a (2016). The MANIFEST rows say the same.
log_line("D09", "not fetched: Dataverse guestbook refuses the API download (HTTP 400, 2026-11-02); not needed by the frozen specification")
log_line("D10", "not fetched: Dataverse guestbook refuses the API download (HTTP 400, 2026-11-02); replaced by D07 (2024), D10b (2020) and D10a (2016)")
fetch(dv(3345331), file.path(CACHE, "medsl_2016_precinct_president.tab"), 1e6, "D10a", "2016 president precinct (497 MB)")
for (i in seq_len(nrow(states))) {
  s <- states[i]
  fetch(dv(s$vest20), file.path(CACHE, sprintf("vest_2020_%s.zip", tolower(s$st))), 10000, "D10b", sprintf("VEST 2020 %s", s$st))
}

# ---- D11, D12 North Carolina precinct zips -----------------------------------------------------
# D11: the NCSBE posts the 2026 zip before polls open as a placeholder with every vote at zero (636,927 bytes on
# 2026-10-05). A present file under 1 MB is taken as that placeholder and re-fetched on every run until the real
# file (about 3 to 4 MB, as the 2024 zip) replaces it; REFRESH_2026=1 re-fetches it in any case.
d11 <- file.path(CACHE, "nc_results_pct_20261103.zip")
d11_url <- "https://s3.amazonaws.com/dl.ncsbe.gov/ENRS/2026_11_03/results_pct_20261103.zip"
# stage 2c (dispatch 17): a full-size file is re-fetched only when the S3 object's Last-Modified is newer than the local copy
r11 <- if (file.exists(d11) && file.size(d11) >= 1e6 && !r14_reread("NC")) { log_line("D11", "NC 2026 precinct zip: not asked again in this run (R14_REREAD); the copy on disk is kept"); list(status = 200L, bytes = file.size(d11), ok = TRUE, skipped = TRUE, html = FALSE) } else if (file.exists(d11) && file.size(d11) >= 1e6) refetch_if_newer(d11_url, d11, "D11", "NC 2026 precinct zip") else fetch(d11_url, d11, 1000, "D11", force = identical(Sys.getenv("REFRESH_2026"), "1") || (file.exists(d11) && file.size(d11) < 1e6))
if (file.exists(d11)) log_line("D11", "NC 2026 zip now", file.size(d11), "bytes;", if (file.size(d11) < 1e6) "placeholder size (pre-election); analysis.R scores it only when its state contests carry votes" else "full-size file")
fetch("https://s3.amazonaws.com/dl.ncsbe.gov/ENRS/2024_11_05/results_pct_20241105.zip", file.path(OPEN, "nc_results_pct_20241105.zip"), 100000, "D12")
fetch("https://s3.amazonaws.com/dl.ncsbe.gov/ENRS/2022_11_08/results_pct_20221108.zip", file.path(OPEN, "nc_results_pct_20221108.zip"), 100000, "D12")

# ---- D19, D20: the 2026 Minnesota and Alabama files, fetched only from a URL the operator wrote in
# substack/data/uploads/D19/README.txt or substack/data/uploads/D20/README.txt (a line holding https://...; the
# STAGE 2 START BLOCK allows the URL only from the README.txt or the MANIFEST). The file lands in the cache under the
# name analysis.R expects; the MANIFEST row is then added with that URL as the fetch.
readme_url <- function(id) { f <- file.path("substack/data/uploads", id, "README.txt"); if (!file.exists(f)) return(NA_character_); u <- regmatches(readLines(f, warn = FALSE), regexpr("https?://[^ \t\"'<>]+", readLines(f, warn = FALSE))); if (length(u)) u[1] else NA_character_ }
for (x in list(list(id = "D19", dest = file.path(CACHE, "mn_2026_general_results_by_precinct.xlsx"), what = "MN 2026 precinct xlsx"), list(id = "D20", dest = file.path(CACHE, "al_2026_general_precinct_results.zip"), what = "AL 2026 precinct zip"))) {
  u <- readme_url(x$id)
  # stage 2d: the import rule puts the operator's own file first. When a results file already sits in uploads/<id>/, the
  # README.txt's URL is the file's source page, not a download to make (the D20 README of 2026-11-04 names the ENR
  # page, which is not a file); a URL is fetched only when no operator file is present and it names a data file.
  upl_files <- list.files(file.path("substack/data/uploads", x$id), pattern = "\\.(zip|xlsx?|csv|txt)$", ignore.case = TRUE); upl_files <- upl_files[!grepl("^README", upl_files, ignore.case = TRUE)]
  if (length(upl_files)) log_line(x$id, "operator file present in substack/data/uploads/", x$id, "/ (", paste(upl_files, collapse = ", "), "); read by analysis.R; the README.txt URL is its source page and is not fetched")
  else if (!is.na(u) && grepl("\\.(zip|xlsx?|csv|txt)(\\?.*)?$", u, ignore.case = TRUE)) fetch(u, x$dest, 100000, x$id, x$what)
  else if (!is.na(u)) log_line(x$id, "README.txt URL is a page, not a data file; not fetched:", u)
  else log_line(x$id, "no 2026 URL in substack/data/uploads/", x$id, "/README.txt; analysis.R reads the operator's file under uploads/", x$id, "/ if present (NEEDED_DATASETS N09a)")
}

# ---- D24 Minnesota Secretary of State, 2026 general election results media files (stage 2b, 2026-11-04) --------
# The SOS results site lists these as downloads (Election Results Media Files,
# https://electionresults.sos.mn.gov/Select/MediaFiles/Index?ersElectionId=201): semicolon-delimited text, no header,
# one row per candidate and office (LegislativeByDistrict.txt: state representative by district; stsenate.txt: state
# senator by district; ushouse.txt: U.S. representative by district), with precincts reporting and total precincts on
# every row. Small public-record files, kept in substack/data/open/. REFRESH_2026=1 re-fetches them.
for (f in c("LegislativeByDistrict", "stsenate", "ushouse")) {
  # stage 2c (dispatch 17): re-fetched when the server's Last-Modified is newer than the local file (the SOS updates the
  # media files as counting goes on; the dispatch 16 copies carried Last-Modified 08:48 GMT)
  if (!r14_reread("MN") && file.exists(file.path(OPEN, sprintf("mn_2026_%s.txt", f)))) { log_line("D24", "MN 2026 media file", f, ": not asked again in this run (R14_REREAD); the copy on disk is kept"); next }
  refetch_if_newer(sprintf("https://electionresultsfiles.sos.mn.gov/20261103/%s.txt", f), file.path(OPEN, sprintf("mn_2026_%s.txt", f)), "D24", paste("MN 2026 media file", f))
  Sys.sleep(1)
}

# ---- D25 to D29: the public data feeds of official results applications (stage 2c, dispatch 17, 2026-11-04) -----------
# Operator authorisation given in chat on 2026-11-04 (substack/BRIEF.md section 8): the code may read the public JSON feeds
# that the official election authorities' results applications' own pages load, for Georgia, Indiana, Virginia, South
# Carolina, Iowa and Shelby County (TN). Conditions applied here: terms of use checked first and recorded in NOTES.md
# (no site's terms forbid automated access; none has a robots.txt); the browser's own request sequence, inferred from
# each application's public JavaScript (results.sos.ga.gov main-*.js and chunk-HS4D2KZZ.js: /results/public/api/
# jurisdictions/<name>, /elections/<name>/<id>, /elections/<name>/<id>/data and the report files under
# /cdn/results/<jurisdiction id>/<blob>; enr.indianavoters.in.gov jsonDataFetcher.js and enrMainController.js:
# data/settings.json, data/statewideElectionsC_<version>.json, data/OffCatC_<category>_<version>.json; the Clarity
# "List Elections" application main.*.js: elections.json, then current_ver.txt and reports/summary.zip of the election);
# at most one request per second per host; raw responses stored only in substack/data/cache/feeds_2026/ (gitignored);
# nothing behind a challenge, CAPTCHA, robot check or login. Shelby County's application is not read: the two treated
# Tennessee seats lie in Shelby County but their matched controls lie in Hamilton, Knox, Anderson and Wilson counties,
# so the county-coverage test fails (analysis.R NOT_OBTAINED_2026, NOTES.md). Feeds already on disk are kept unless
# REFRESH_2026=1 (idempotent, as every other fetch here).
FEEDS <- file.path(CACHE, "feeds_2026"); dir.create(FEEDS, showWarnings = FALSE)
FEED_FORCE <- identical(Sys.getenv("REFRESH_2026"), "1")
# (round 6, D12: feed_log and last_req are created once, with the guard above, and are not reset here any more)
feed_get <- function(url, dest, id, state, label, min_bytes = 1, force = FEED_FORCE) {
  # round 6 (D12): fetch() is guarded (r5_get: one request per second per host, one try, a refusal stops the host for the run)
  r <- fetch(url, dest, min_bytes, id, paste(state, label), max_tries = 1, force = force)
  feed_log[[length(feed_log) + 1]] <<- data.table(id = id, state = state, what = label, url = url, status = r$status, bytes = r$bytes, ok = r$ok, skipped = isTRUE(r$skipped),
    fetched_utc = if (isTRUE(r$skipped)) format(file.mtime(dest), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC") else format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"), last_modified = if (is.null(r$lm)) NA_character_ else r$lm, file = dest)
  r
}
read_json_file <- function(p) tryCatch(fromJSON(p, simplifyVector = FALSE), error = function(e) NULL)
en_text <- function(x) { if (is.null(x)) return(NA_character_); if (is.character(x)) return(x[1]); for (t in x) if (identical(t$languageId, "en")) return(t$text); if (length(x)) x[[1]]$text else NA_character_ }
# -- Enhanced Voting applications (Georgia D25, Virginia D27): jurisdiction feed (election list), election feed, data
#    feed (ballot items with summary results), then the report files the election feed lists (xlsx or csv) ----------
enhanced_voting_feeds <- function(id, state, host, jname, prefix) {
  jf <- file.path(FEEDS, paste0(prefix, "_jurisdiction.json"))
  feed_get(sprintf("%s/results/public/api/jurisdictions/%s", host, jname), jf, id, state, "jurisdiction feed (election list)")
  j <- read_json_file(jf); if (is.null(j)) { log_line(id, state, "jurisdiction feed unreadable; no feed read"); return(invisible(NULL)) }
  els <- Filter(function(e) identical(e$electionDate, "2026-11-03"), j$elections)
  if (length(els) > 1) { g <- Filter(function(e) grepl("General", en_text(e$name), ignore.case = TRUE), els); if (length(g)) els <- g }
  if (!length(els)) { log_line(id, state, "no election dated 2026-11-03 in the jurisdiction feed; nothing read"); return(invisible(NULL)) }
  eid <- els[[1]]$publicElectionId
  log_line(id, state, "election of 2026-11-03 in the jurisdiction feed:", eid, "|", en_text(els[[1]]$name), "| elections listed:", length(j$elections))
  ef <- file.path(FEEDS, paste0(prefix, "_election.json")); df <- file.path(FEEDS, paste0(prefix, "_data.json"))
  # revise round 1 (2026-11-06, analysis request R1): the election feed (small) is requested on every run; the data feed
  # and the report files are requested again only when its lastUpdated differs from the one of the cached election feed
  # (the count moved), so a state whose count has not moved costs one request
  old_lu <- if (file.exists(ef)) { o <- read_json_file(ef); if (is.null(o) || is.null(o$lastUpdated)) NA_character_ else as.character(o$lastUpdated) } else NA_character_
  feed_get(sprintf("%s/results/public/api/elections/%s/%s", host, jname, eid), ef, id, state, "election feed (status, report list)", force = TRUE)
  e <- read_json_file(ef)
  new_lu <- if (is.null(e) || is.null(e$lastUpdated)) NA_character_ else as.character(e$lastUpdated)
  ev_force <- FEED_FORCE || is.na(old_lu) || is.na(new_lu) || !identical(old_lu, new_lu) || !file.exists(df)
  log_line(id, state, "election feed lastUpdated of the cached copy:", old_lu, "| now:", new_lu, "|", if (ev_force) "count moved (or no cached copy): data feed and report files RE-FETCHED" else "unchanged: data feed and report files kept")
  feed_get(sprintf("%s/results/public/api/elections/%s/%s/data", host, jname, eid), df, id, state, "data feed (ballot items with summary results)", 1000, force = ev_force)
  if (!is.null(e)) {
    log_line(id, state, "election feed: isOfficialResults", e$isOfficialResults, "| asOf", e$asOf, "| lastUpdated", e$lastUpdated, "| ballotItemCount", e$ballotItemCount)
    for (cat_ in e$publicReportCategories) for (rp in cat_$reports) {
      bn <- rp$blobName; ext <- tolower(tools::file_ext(bn))
      if (ext %in% c("xlsx","xls","csv") && grepl("total votes|results|summary", rp$reportName, ignore.case = TRUE)) {
        feed_get(sprintf("%s/cdn/results/%s/%s", host, j$id, utils::URLencode(bn, reserved = TRUE)), file.path(FEEDS, paste0(prefix, "_report_", gsub("[^A-Za-z0-9._-]+", "_", bn))), id, state, paste("report file listed by the election feed:", rp$reportName, "| uploadedAt", if (is.null(rp$uploadedAt)) "NA" else rp$uploadedAt), 1000, force = ev_force)
      } else log_line(id, state, "report listed but not a results file, not fetched:", rp$reportName, bn)
    }
  }
  invisible(eid)
}
if (r14_reread("GA")) enhanced_voting_feeds("D25", "GA", "https://results.sos.ga.gov", "Georgia", "ga") else log_line("D25", "GA feeds: not asked again in this run (R14_REREAD); the copies on disk are kept")
if (r14_reread("VA")) enhanced_voting_feeds("D27", "VA", "https://enr.elections.virginia.gov", "virginia", "va") else log_line("D27", "VA feeds: not asked again in this run (R14_REREAD); the copies on disk and the operator's files of 27 November (uploads/D97) are read by analysis.R")
# -- Indiana Election Division ENR (D26): settings (version), the office-category list, then one feed per office category
#    of interest (US Representative, State Senator, State Representative) -----------------------------------------------
#    Stage 2d (dispatch 19; W20, review_analysis_v4.md finding 1(b)): D26 is re-fetched on EVERY run while the settings
#    feed's Certified is F and the precincts reporting are below the total: the settings feed and the office-category
#    list are always requested (one request per second per host), and the three office-category feeds are requested
#    again whenever that rule holds or the feed's VersionCode differs from the one of the last fetch (recorded in
#    substack/data/cache/feeds_2026/in_fetched_version.txt); each request is logged in output/feeds_2026_log.csv. Once the
#    count is complete, or certified, the feeds on disk are kept (REFRESH_2026=1 still forces them). analysis.R reads
#    the precinct count from the cached office-category list feed (in_precincts_reporting, in_precincts_total).
in_host <- "https://enr.indianavoters.in.gov/site"
feed_get(file.path(in_host, "data/settings.json"), file.path(FEEDS, "in_settings.json"), "D26", "IN", "settings feed (version, election, certified flag)", force = TRUE)
in_s <- read_json_file(file.path(FEEDS, "in_settings.json"))
if (!is.null(in_s)) {
  v <- in_s$Root$VersionType; in_cert <- as.character(in_s$Root$Certified); in_ver <- as.character(in_s$Root$VersionCode)
  log_line("D26", "IN settings: VersionType", v, "| VersionCode", in_ver, "| WriteTime", in_s$Root$WriteTime, "| Certified", in_cert)
  feed_get(file.path(in_host, sprintf("data/statewideElectionsC_%s.json", v)), file.path(FEEDS, sprintf("in_statewideElectionsC_%s.json", v)), "D26", "IN", "office-category list feed (precincts reporting)", force = TRUE)
  in_c <- read_json_file(file.path(FEEDS, sprintf("in_statewideElectionsC_%s.json", v)))
  if (!is.null(in_c)) {
    in_pr <- suppressWarnings(as.numeric(in_c$Root$JurisdictionsReporting$TOTAL_ALLPRECINCTSREPORTING)); in_pt <- suppressWarnings(as.numeric(in_c$Root$JurisdictionsReporting$TOTAL_ALLPRECINCTS))
    log_line("D26", "IN precincts reporting:", in_pr, "of", in_pt, "| WriteTime", in_c$Root$WriteTime)
    vf <- file.path(FEEDS, "in_fetched_version.txt"); last_ver <- if (file.exists(vf)) trimws(readLines(vf, warn = FALSE)[1]) else NA_character_
    in_short <- !identical(toupper(in_cert), "T") && is.finite(in_pr) && is.finite(in_pt) && in_pr < in_pt
    in_force <- FEED_FORCE || in_short || !identical(last_ver, in_ver)
    log_line("D26", "IN re-fetch rule (W20): Certified", in_cert, "| count short:", in_short, "| VersionCode of the last fetch:", last_ver, "| office feeds", if (in_force) "RE-FETCHED" else "kept (count complete or certified, same version)")
    for (grp in in_c$Root$List) { items <- grp$Items$Item; if (!is.null(items$OFFICECATEGORYID)) items <- list(items)
      for (it in items) if (it$OFFICE_CATEGORY_NAME %in% c("US Representative", "State Senator", "State Representative")) {
        feed_get(file.path(in_host, sprintf("data/OffCatC_%s_%s.json", it$OFFICECATEGORYID, v)), file.path(FEEDS, sprintf("in_OffCatC_%s_%s.json", it$OFFICECATEGORYID, v)), "D26", "IN", paste("office-category feed:", it$OFFICE_CATEGORY_NAME), 1000, force = in_force)
      } }
    writeLines(in_ver, vf)
  }
}
# -- Clarity "List Elections" sites (South Carolina D28, Iowa D29): elections.json, then current_ver.txt and the
#    reports/summary.zip export of the 2026 general election (the D23 layout; read_clarity_summary) ----------------------
clarity_feeds <- function(id, state, host, fixed_id = NA_character_, fixed_note = "") {
  lf <- file.path(FEEDS, paste0(tolower(state), "_elections.json"))
  feed_get(sprintf("%s/elections.json", host), lf, id, state, "election list feed (elections.json)")
  L <- read_json_file(lf); eid <- NA_character_
  if (!is.null(L) && length(L)) { m <- Filter(function(e) grepl("^11/0?3/2026", e$Date) && grepl("General", e$ElectionName, ignore.case = TRUE), L); if (length(m)) { eid <- m[[1]]$EID; log_line(id, state, "election list feed:", length(L), "elections; 2026 general:", eid, m[[1]]$ElectionName) } else log_line(id, state, "election list feed:", length(L), "elections, none a 2026-11-03 general") }
  else log_line(id, state, "election list feed empty or unreadable")
  if (is.na(eid) && !is.na(fixed_id)) { eid <- fixed_id; log_line(id, state, "election id taken from the official results page link:", fixed_id, fixed_note) }
  if (is.na(eid)) return(invisible(NULL))
  vf <- file.path(FEEDS, paste0(tolower(state), "_", eid, "_current_ver.txt"))
  feed_get(sprintf("%s/%s/current_ver.txt", host, eid), vf, id, state, "current_ver.txt (export version)", force = TRUE)
  ver <- tryCatch(trimws(readLines(vf, warn = FALSE)[1]), error = function(e) NA_character_)
  if (is.na(ver) || !grepl("^[0-9]+$", ver)) { log_line(id, state, "current_ver.txt unreadable; summary.zip not fetched"); return(invisible(NULL)) }
  log_line(id, state, "election", eid, "current_ver.txt =", ver)
  feed_get(sprintf("%s/%s/%s/reports/summary.zip", host, eid, ver), file.path(FEEDS, paste0(tolower(state), "_2026_summary.zip")), id, state, paste0("Summary CSV export reports/summary.zip (election ", eid, ", version ", ver, ")"), 1000, force = TRUE)
  invisible(eid)
}
# South Carolina: elections.json listed no election on 2026-11-04; the SEC's results page https://scvotes.gov/2026-general-election-results/
# (read 2026-11-04 about 17:12 UTC) links the November 3, 2026 Statewide General Election to https://www.enr-scvotes.org/SC/127300/web.345435/#/summary
if (r14_reread("SC")) clarity_feeds("D28", "SC", "https://www.enr-scvotes.org/SC", fixed_id = "127300", fixed_note = "(https://scvotes.gov/2026-general-election-results/ links election 127300)") else log_line("D28", "SC export: not asked again in this run (R14_REREAD); the copy on disk is kept")
if (r14_reread("IA")) clarity_feeds("D29", "IA", "https://electionresults.iowa.gov/IA") else log_line("D29", "IA export: not asked again in this run (R14_REREAD); the copy on disk is kept")

# ---- D38 to D40 (revise round 1, 2026-11-06; substack/post/analysis_requests.md R1 and R2) --------------------------------
# D38 Texas: the data file the official Election Night Returns application (Civix, goelect.txelections.civixapps.com)
#   loads for the 2026 November general election (election 53815). Operator authorisation of 2026-11-06 (BRIEF section 8,
#   Texas added): the same file the operator saved in the browser on 2026-11-04 (data version enr/53815/113, uploads/N02).
#   Terms checked 2026-11-06: the host's robots.txt (Cloudflare managed content signals) reads "User-agent: * ... Allow: /"
#   with named AI training crawlers disallowed; this fetcher is none of them and the file is read as a reference, not for
#   training. Requested on every run (1.6 MB; the file's Version field names the data version; analysis.R reads this
#   copy when present and falls back to the operator's file of version 113). Raw response cache-only (feeds_2026/).
tx_url <- "https://goelect.txelections.civixapps.com/api-ivis-system/api/s3/enr/election/53815"
tx_f <- file.path(FEEDS, "tx_enr_53815.json")
tx_tmp <- file.path(FEEDS, "tx_enr_53815_new.json"); if (file.exists(tx_tmp)) unlink(tx_tmp)
r <- if (r14_reread("TX")) feed_get(tx_url, tx_tmp, "D38", "TX", "ENR data file of election 53815 (the file the results page loads)", 100000, force = TRUE) else { log_line("D38", "TX data file: not asked again in this run (R14_REREAD); the copy on disk is kept"); list(ok = FALSE) }
if (isTRUE(r$ok) && file.exists(tx_tmp) && !is.null(read_json_file(tx_tmp)$Version)) { file.rename(tx_tmp, tx_f); log_line("D38", "TX ENR data file stored as", tx_f) } else if (file.exists(tx_tmp)) { unlink(tx_tmp); log_line("D38", "TX fetch failed or unreadable; the cached copy (if any) is kept:", if (file.exists(tx_f)) tx_f else "none") }
if (file.exists(tx_f)) { j <- read_json_file(tx_f); H <- tryCatch(fromJSON(rawToChar(jsonlite::base64_dec(j$Home)), simplifyVector = FALSE), error = function(e) NULL)
  log_line("D38", "TX ENR data version", j$Version, "| counties reporting", H$CountiesReporting$CR, "of", H$CountiesReporting$CT, "| polling locations reporting", H$PollingReporting$PLR, "of", H$PollingReporting$PLT, "| last updated (file)", H$LastUpdatedTime)
  writeLines(as.character(j$Version), file.path(FEEDS, "tx_fetched_version.txt")) }
# D39 Arizona: the "Media Export" JSON that the official results page (Enhanced Voting, linked from results.arizona.vote)
#   offers as a download link (the file the operator saved on 2026-11-04, uploads/N05). The export (72 MB) is re-fetched
#   only when its Last-Modified is later than the cached copy's. app.enhancedvoting.com has no robots.txt (HTTP 404,
#   2026-11-06) and no terms page; one request per second per host. analysis.R reads this copy when present and falls back
#   to the operator's zip.
#   Revise round 2 (2026-11-06, analysis request R9; STATUS.md W32): the election status feed
#   (/results/public/api/elections/Arizona/110326GeneralElection) is NOT requested any more, because the operator's
#   authorisation of 2026-11-04 names Georgia, Indiana, Virginia, South Carolina, Iowa and Shelby County and was not
#   extended to Arizona's application. The status is logged from the export's Last-Modified header and its own createdAt
#   field; the completeness comes from the export's own reporting fields (per-county precinctsParticipating and
#   precinctsReporting per contest, and the reportingStatuses per ballot group), read by analysis.R. The cached copy of the
#   status feed from revise round 1 is removed so that nothing outside the authorisation is held or read.
az_host <- "https://app.enhancedvoting.com"
az_el_old <- file.path(FEEDS, "az_election.json")
if (file.exists(az_el_old)) { unlink(az_el_old); log_line("D39", "AZ election status feed: request withdrawn (W32; outside the 2026-11-04 authorisation); the cached copy of revise round 1 removed:", az_el_old) } else log_line("D39", "AZ election status feed: not requested (W32; outside the 2026-11-04 authorisation)")
az_url <- paste0(az_host, "/cdn/results/Arizona/export-110326GeneralElection.json"); az_x <- file.path(FEEDS, "az_export-110326GeneralElection.json")
# D43 (round 14): no HEAD request before the GET; when Arizona is re-read the export is asked for once, by the GET
az_lm <- NA_character_; az_lm_t <- parse_http_date(az_lm)
az_newer <- !file.exists(az_x) || r14_reread("AZ")
log_line("D39", "AZ Media Export Last-Modified:", az_lm, "| cached copy:", if (file.exists(az_x)) format(file.mtime(az_x), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC") else "absent", "|", if (az_newer) "fetching" else "unchanged: kept")
Sys.sleep(1)
feed_get(az_url, az_x, "D39", "AZ", "Media Export JSON (the page's download link)", 1e6, force = az_newer || FEED_FORCE)
if (file.exists(az_x)) { az_head <- tryCatch(readChar(az_x, 4000, useBytes = TRUE), error = function(e) ""); az_created <- regmatches(az_head, regexpr("\"createdAt\"\\s*:\\s*\"[^\"]+\"", az_head))
  log_line("D39", "AZ Media Export on disk:", file.size(az_x), "bytes |", if (length(az_created)) az_created else "createdAt not in the first 4000 bytes", "| the status and completeness are read from the export's own fields by analysis.R (no feed)") }
# D40 New Mexico: the Secretary of State's results site at its current address (https://electionresults.sos.nm.gov/; the
#   retired electionresults.sos.state.nm.us was what the 4 November attempts used) offers, on its "Media/Results Exports"
#   page (ResultsMedia.aspx), plain CSV download links ("Download Election Results in a format suitable for reading in a
#   Spreadsheet Program (CSV)"); "All Results" is /resultsCSV.aspx?text=All&type=STATE&map=CTY (served as Media.csv, with
#   RaceName, PartyCode, AreaNum, CandidateName, CandidateVotes and PrecinctsReporting "x/y" per row). A download link,
#   not a feed; no robots.txt (HTTP 404); the SOS disclaimer page warns of inadvertent errors and bars nothing. Fetched on
#   every run (130 kB, public record) to a temporary name and moved to substack/data/open/ only when it parses.
nm_url <- "https://electionresults.sos.nm.gov/resultsCSV.aspx?text=All&type=STATE&map=CTY"
nm_tmp <- file.path(FEEDS, "nm_Media_new.csv"); nm_f <- file.path(OPEN, "nm_2026_media_all_results.csv"); if (file.exists(nm_tmp)) unlink(nm_tmp)
r <- if (r14_reread("NM")) feed_get(nm_url, nm_tmp, "D40", "NM", "All Results CSV export (ResultsMedia.aspx link; Media.csv)", 10000, force = TRUE) else { log_line("D40", "NM export: not asked again in this run (R14_REREAD)"); list(ok = FALSE) }
if (isTRUE(r$ok) && file.exists(nm_tmp) && grepl("^\\W*RaceID,RaceName", readLines(nm_tmp, n = 1, warn = FALSE))) {
  file.copy(nm_tmp, nm_f, overwrite = TRUE); unlink(nm_tmp)
  nm1 <- fread(nm_f, colClasses = "character", fill = TRUE)
  log_line("D40", "NM All Results CSV stored as", nm_f, "|", nrow(nm1), "rows,", uniqueN(nm1$RaceID), "races | statewide PrecinctsReporting (first row):", nm1$PrecinctsReporting[1], "| fetched", format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"))
  writeLines(format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"), file.path(FEEDS, "nm_fetched_time.txt"))
} else { if (file.exists(nm_tmp)) unlink(nm_tmp); log_line("D40", "NM export not fetched or not a CSV; the copy on disk (if any) is kept:", if (file.exists(nm_f)) nm_f else "none") }

# ---- Revise round 5 (2026-11-10; R15 and R16): New Jersey's county exports, Pennsylvania's Report Center and one logged
#      test of each other host behind a bot-protection service (the block "ROUND 5" above) ---------------------------------
# Round 6: the block "ROUND 6" runs first, because the terms pages of the New Jersey county sites (D10, ruling W47) come
# before any further New Jersey fetch; then round 5's block, whose New Jersey step skips the counties D10 sends back to
# the operator's file.
run_round6()
run_round5()

# ---- Revise round 2 (2026-11-06; analysis requests R7 and R8): the operator's round 2 files are read, never fetched ------
# Round 5: since 2026-11-10 the county exports ARE fetched by the code (above); the operator's files stay the fallback.
# D41 to D55 New Jersey: the Division of Elections posts no results before December, so the operator downloaded, in the
#   browser, each county's own export (Clarity summary.zip for eleven counties, a LiveVoterTurnout summary CSV for Salem,
#   the county PDF for Hunterdon, Sussex and Warren; DOWNLOAD_LOG_ROUND2.md, SHA-256 checked by the dispatcher) into
#   substack/data/uploads/N09/NJ/. The county sites are in no authorisation and are not requested here; analysis.R reads
#   the files (read_nj_2026_county_files, section 8d).
nj_dir <- "substack/data/uploads/N09/NJ"
nj_files <- if (dir.exists(nj_dir)) list.files(nj_dir, pattern = "\\.(zip|csv|pdf)$", ignore.case = TRUE) else character()
if (length(nj_files)) log_line("D41-D55", "NJ operator county files present in", nj_dir, "(", length(nj_files), "files:", paste(nj_files, collapse = ", "), "); read by analysis.R as the fallback for a county whose code fetch of round 5 is absent or unreadable") else log_line("D41-D55", "no NJ operator county files under", nj_dir)
# N06 Ohio (R8): the operator re-downloaded the liveresults All Results workbook on 2026-11-06 20:13:02 UTC
#   (substack/data/operator_drop/OH2_all_results.xlsx). It is byte-identical to the 4 November file in uploads/N06 (the
#   dispatcher's note in uploads/N06/README.txt); the hash is checked here and in analysis.R (oh_round2_refetch_identical).
oh_a <- "substack/data/uploads/N06/OH_all_results.xlsx"; oh_b <- "substack/data/operator_drop/OH2_all_results.xlsx"
if (file.exists(oh_a) && file.exists(oh_b) && requireNamespace("digest", quietly = TRUE)) {
  ha <- digest::digest(file = oh_a, algo = "sha256"); hb <- digest::digest(file = oh_b, algo = "sha256")
  log_line("N06", "OH round 2 re-download (operator_drop/OH2_all_results.xlsx, 2026-11-06 20:13:02 UTC) against uploads/N06/OH_all_results.xlsx (2026-11-04 22:26:06 UTC): SHA-256", if (identical(ha, hb)) "IDENTICAL" else "DIFFER", ha, hb, "| the download URL itself still answers the Cloudflare maintenance page (TEST2026 row)")
} else log_line("N06", "OH round 2 hash check skipped (a file is absent or the digest package is missing)")

# ---- Revise round 14 (2026-11-28; R49): the operator's files of 27 and 28 November are copied to uploads/ (no request) ----
run_round14()

if (length(feed_log)) { fl <- rbindlist(feed_log); fwrite(fl, file.path(OUT, "feeds_2026_log.csv")); log_line("FEEDS", "request log written to", file.path(OUT, "feeds_2026_log.csv"), "|", nrow(fl), "requests,", sum(fl$ok), "ok"); print(fl[, .(id, state, status, bytes, skipped, fetched_utc, last_modified)]) }

# ---- D23 South Carolina 2024 general, Clarity "Summary CSV" export (converter test fixture only) ---------------
# The SC Election Commission's results site (enr-scvotes.org, Clarity) offers the Summary CSV and Detail XML as
# downloads under Reports; the version number comes from current_ver.txt. Used only to write and test the Clarity
# converter (read_clarity_summary) before the 2026 file exists; the 2026 export has the same layout.
# round 6 (D12): requested only when the fixture is absent (it never changes), and through the guarded requester
scv_fix <- file.path(OPEN, "sc_2024_clarity_summary.zip"); scv_f <- file.path(CACHE, "sc_2024_current_ver.txt")
scv <- if (file.exists(scv_fix) && file.size(scv_fix) >= 5000 && !FORCE) { log_line("D23", "SC 2024 Clarity fixture present; current_ver.txt not requested"); NA_character_ } else { r_ <- fetch("https://www.enr-scvotes.org/SC/122436/current_ver.txt", scv_f, 1, "D23", "SC 2024 current_ver.txt", force = TRUE); if (isTRUE(r_$ok)) trimws(readLines(scv_f, warn = FALSE)[1]) else NA_character_ }
if (!is.na(scv) && grepl("^[0-9]+$", scv)) {
  log_line("D23", "SC 2024 general (election 122436) current_ver.txt =", scv)
  fetch(sprintf("https://www.enr-scvotes.org/SC/122436/%s/reports/summary.zip", scv), file.path(OPEN, "sc_2024_clarity_summary.zip"), 5000, "D23", "SC 2024 Clarity summary.zip (converter test fixture)")
} else if (!file.exists(scv_fix)) log_line("D23", "current_ver.txt not readable; SC fixture not fetched")

# ---- D13 Pennsylvania precinct returns -------------------------------------------------------
fetch("https://www.pa.gov/content/dam/copapwp-pagov/en/dos/resources/voting-and-elections/bulk-data/2024-general-election/er/erstat_2024_g_268768_20250129.txt",
      file.path(CACHE, "pa_erstat_2024_g.txt"), 1e6, "D13", "PA 2024")
fetch("https://www.pa.gov/content/dam/copapwp-pagov/en/dos/resources/voting-and-elections/bulk-data/ElectionReturns_2022_General_PrecinctReturns.txt",
      file.path(CACHE, "pa_erstat_2022_g.txt"), 1e6, "D13", "PA 2022")
fetch("https://www.pa.gov/content/dam/copapwp-pagov/en/dos/resources/voting-and-elections/bulk-data/ElectionReturns_2018_General_PrecinctReturns.txt",
      file.path(CACHE, "pa_erstat_2018_g.txt"), 1e6, "D13", "PA 2018")

# ---- D15 Texas Capitol Data Portal 2024 general VTD returns (CC BY) --------------------------
pk <- file.path(CACHE, "tx_2024_general_package.json")
# Round 7 (D20; ruling W53): the package list is NEVER requested any more. The robots.txt of data.capitol.texas.gov (read
# 2026-11-10) disallows /api/ for every client and asks a 10 second delay; the list in the cache was fetched on 2026-11-02
# and names the per-office files, which came from ted.capitol.texas.gov (no robots.txt). The cached copy is read; when it
# is absent the D15 files are not fetched and the run says so.
log_line("D15", "package_show is not requested (D20: /api/ is disallowed for every client by the host's robots.txt); cached list:", if (file.exists(pk)) paste(file.size(pk), "bytes, fetched", format(file.mtime(pk), "%Y-%m-%d", tz = "UTC")) else "absent")
if (file.exists(pk)) {
  res <- fromJSON(pk)$result$resources
  keep <- res[grepl("^(State Representative|State Senator|U\\.S\\. Representative) District|^President", res$name), ]
  dir.create(file.path(CACHE, "tx_vtd_2024"), showWarnings = FALSE)
  nok <- 0
  for (j in seq_len(nrow(keep))) {
    fn <- file.path(CACHE, "tx_vtd_2024", paste0(gsub("[^A-Za-z0-9]+", "_", keep$name[j]), ".csv"))
    if (file.exists(fn) && !FORCE) { nok <- nok + 1; next }
    rr <- fetch(keep$url[j], fn, 1, "D15", basename(fn), force = TRUE)   # round 6 (D12): through the guarded requester (one request per second per host)
    if (isTRUE(rr$ok)) nok <- nok + 1 else if (file.exists(fn)) unlink(fn)
  }
  log_line("D15", "Texas VTD per-office CSVs fetched:", nok, "of", nrow(keep))
}

# ---- D16 Census TIGER/Line 2024 ---------------------------------------------------------------
tig <- "https://www2.census.gov/geo/tiger/TIGER2024"
fetch(file.path(tig, "COUNTY/tl_2024_us_county.zip"), file.path(CACHE, "tl_2024_us_county.zip"), 1e6, "D16", "counties")
for (i in seq_len(nrow(states))) {
  f <- states$fips[i]
  fetch(sprintf("%s/CD/tl_2024_%s_cd119.zip", tig, f), file.path(CACHE, sprintf("tl_2024_%s_cd119.zip", f)), 1000, "D16", paste("CD119", states$st[i]))
  fetch(sprintf("%s/SLDU/tl_2024_%s_sldu.zip", tig, f), file.path(CACHE, sprintf("tl_2024_%s_sldu.zip", f)), 1000, "D16", paste("SLDU", states$st[i]))
  fetch(sprintf("%s/SLDL/tl_2024_%s_sldl.zip", tig, f), file.path(CACHE, sprintf("tl_2024_%s_sldl.zip", f)), 1000, "D16", paste("SLDL", states$st[i]))
}
# D16b TIGER 2022 state senate districts: the lines on which four-year senators were elected in 2022
for (st in c("TX","OH","PA","IN","WI","MI","OK","IA","TN","MN","AL")) {
  f <- states[st == st]$fips[match(st, states$st)]
  fetch(sprintf("https://www2.census.gov/geo/tiger/TIGER2022/SLDU/tl_2022_%s_sldu.zip", f), file.path(CACHE, sprintf("tl_2022_%s_sldu.zip", f)), 1000, "D16b", paste("SLDU 2022", st))
}
# D16a TIGER PLACE (place-centroid fallback for sites the geocoders cannot place)
for (f in unique(c(states$fips, extra_fips))) {
  fetch(sprintf("%s/PLACE/tl_2024_%s_place.zip", tig, f), file.path(CACHE, sprintf("tl_2024_%s_place.zip", f)), 1000, "D16a", paste("PLACE", f))
}

# ---- D17 ACS (OPEN_REGISTRATION: CENSUS_API_KEY) -------------------------------------------
key <- Sys.getenv("CENSUS_API_KEY")
if (nzchar(key)) {
  for (i in seq_len(nrow(states))) {
    f <- states$fips[i]
    for (geo in c("state legislative district (upper chamber)", "state legislative district (lower chamber)",
                  "congressional district", "county")) {
      u <- sprintf("https://api.census.gov/data/2023/acs/acs5?get=NAME,B01003_001E,B19013_001E&for=%s:*&in=state:%s&key=%s",
                   utils::URLencode(geo, reserved = TRUE), f, key)
      fetch(u, file.path(CACHE, sprintf("acs_2023_%s_%s.json", f, gsub("[^a-z]+", "_", geo))), 100, "D17", paste(geo, f))
    }
  }
} else {
  log_line("D17", "MANUAL STEP: CENSUS_API_KEY is not set; ACS covariates not fetched. The matching uses the",
           "baseline contest's total votes (size) and votes per square km from TIGER land area (density) as proxies.")
}

# ---- D56 ACS 2020-2024 5-year table-based summary files (revise round 3, 2026-11-07; analysis request R12) ---------------
# Keyless official downloads from www2.census.gov (US government work, public domain), posted 2026-01-29: the six tables the
# exploratory covariate-adjusted analysis uses (B15003 education, B19013 median household income, B03002 Hispanic origin by
# race, B01002 median age, B23025 employment status, B01003 total population) and the 5-year geography file
# (Geos20245YR.txt, which maps GEO_ID to summary level, state and district codes). 17 to 92 MB each, so cache only
# (substack/data/cache/acs2024_5yr/, gitignored). analysis.R reads them column-selected and keeps only the summary levels
# 040 (state), 050 (county), 500 (congressional district), 610 (state senate) and 620 (state house). Files present are
# kept (FORCE=1 re-fetches). The keyless API (D17) answers HTTP 302 without a key, so these files replace it for R12.
acs_dir <- file.path(CACHE, "acs2024_5yr"); dir.create(acs_dir, showWarnings = FALSE)
acs_base <- "https://www2.census.gov/programs-surveys/acs/summary_file/2024/table-based-SF"
acs_tables <- c("b15003", "b19013", "b03002", "b01002", "b23025", "b01003")
for (tb in acs_tables) fetch(sprintf("%s/data/5YRData/acsdt5y2024-%s.dat", acs_base, tb), file.path(acs_dir, sprintf("acsdt5y2024-%s.dat", tb)), 1e6, "D56", paste("ACS 2020-2024 5-year table", toupper(tb)))
fetch(sprintf("%s/documentation/Geos20245YR.txt", acs_base), file.path(acs_dir, "Geos20245YR.txt"), 1e6, "D56", "ACS 2020-2024 5-year geography file")
acs_here <- list.files(acs_dir, pattern = "\\.(dat|txt)$", full.names = TRUE)
log_line("D56", "ACS 2020-2024 5-year table-based summary files on disk:", length(acs_here), "of 7;", round(sum(file.size(acs_here)) / 1e6), "MB in", acs_dir)

# ---- D18 Open States current people (CC0 1.0) ------------------------------------------------
for (st in states$st) {
  fetch(sprintf("https://data.openstates.org/people/current/%s.csv", tolower(st)),
        file.path(OPEN, sprintf("openstates_people_%s.csv", tolower(st))), 1000, "D18", paste("Open States", st))
}

# ---- Official 2024 results files: dry-run download tests (finding 13) ----------------------
if (DRYRUN_TEST) {
  log_line("TEST", "Plain R download tests of official 2024 general results files (and Indiana 2022)")
  tst <- function(id, state, what, url, dest, min_bytes = 1000, note = "") {
    # round 5 (R16, D4): a test that makes a request goes through the guarded requester, so a host that refused or challenged
    # earlier in the run is not asked again here (the first full run of round 5, 13:21 UTC, still used fetch() in this block
    # and so asked four such hosts again; NOTES.md, revise round 5, section A). A file already on disk makes no request.
    if (file.exists(dest) && file.size(dest) >= min_bytes && !FORCE) { r <- fetch(url, dest, min_bytes, id, paste(state, what)); ans <- "file on disk, no request" }
    else { r <- r5_get(url, dest, id, state, what, min_bytes)
      ans <- if (!isTRUE(r$requested)) paste("not requested:", r$why) else if (isTRUE(r$refused)) paste0(r$why, " (HTTP ", r$status, ")") else if (isTRUE(r$ok)) sprintf("HTTP 200, %s bytes, %s", r$bytes, if (isTRUE(r$html)) "an HTML page" else "a file") else sprintf("HTTP %s", r$status)
      r$ok <- isTRUE(r$ok) && !isTRUE(r$html) }
    record_test(id, state, what, url, r, note, ans)
    if (!r$ok && file.exists(dest)) unlink(dest)
    invisible(r)
  }
  tst("D19", "MN", "2024 general, federal and state results by precinct (xlsx, official as of 2 Dec 2024)",
      "https://www.sos.mn.gov/media/yt3llxwd/2024-general-federal-state-results-by-precinct-official.xlsx",
      file.path(OPEN, "mn_2024_general_results_by_precinct.xlsx"), 100000)
  tst("TEST", "MN", "election results media files (2024 general, Results/MediaResult)",
      "https://electionresults.sos.mn.gov/Results/MediaResult/171?mediafileid=22",
      file.path(CACHE, "test_mn_media_171_22.txt"), 1000, "HTML page returned, not a results text file; see log")
  tst("D20", "AL", "2024 general, precinct-level results (zip of per-county xls)",
      "https://www.sos.alabama.gov/sites/default/files/election-data/2024-12/2024-General%20Precinct%20Level%20Results.zip",
      file.path(CACHE, "al_2024_general_precinct_results.zip"), 100000)
  tst("TEST", "OK", "results.okelections.us 2024 general",
      "https://results.okelections.us/OKER/?elec_dt=20241105", file.path(CACHE, "test_ok_2024.html"))
  tst("TEST", "IA", "electionresults.iowa.gov",
      "https://electionresults.iowa.gov/", file.path(CACHE, "test_ia_2024.html"))
  tst("TEST", "MI", "mielections.us 2024 general county results xls",
      "https://mielections.us/election/results/DATA/2024GEN_MI_CENR_BY_COUNTY.xls", file.path(CACHE, "test_mi_2024.xls"))
  tst("TEST", "MI", "mielections.us 2024 general results page",
      "https://mielections.us/election/results/2024GEN_CENR.html", file.path(CACHE, "test_mi_2024.html"))
  tst("TEST", "NM", "electionresults.sos.state.nm.us",
      "https://electionresults.sos.state.nm.us/", file.path(CACHE, "test_nm_2024.html"))
  tst("TEST", "TN", "sos.tn.gov election results page",
      "https://sos.tn.gov/elections/results", file.path(CACHE, "test_tn_2024.html"))
  tst("TEST", "SC", "scvotes ENR 2024 general summary export",
      "https://www.enr-scvotes.org/SC/122436/345435/reports/summary.zip", file.path(CACHE, "test_sc_2024.zip"))
  tst("TEST", "AZ", "apps.azsos.gov 2024 general canvass PDF",
      "https://apps.azsos.gov/election/2024/ge/canvass/20241105_GeneralCanvass_Signed.pdf", file.path(CACHE, "test_az_2024.pdf"))
  tst("TEST", "WI", "elections.wi.gov election results page",
      "https://elections.wi.gov/elections/election-results", file.path(CACHE, "test_wi_2024.html"))
  tst("TEST", "IN", "Indiana ENR historical results 2022 (page; CSV export is client-side JavaScript)",
      "https://indianavoters.in.gov/ENRHistorical/ElectionResults?year=2022", file.path(CACHE, "test_in_2022.html"),
      1000, "page fetched but offers no file URL; the CSV export runs in the browser")
  tst("TEST", "IN", "Indiana ENR 2024",
      "https://enr.indianavoters.in.gov/", file.path(CACHE, "test_in_2024.html"), 1000, "JavaScript page, no file URL")
  tst("TEST", "GA", "results.sos.ga.gov 2024 general (Enhanced Voting; per-county xlsx offered inside the app)",
      "https://results.sos.ga.gov/results/public/Georgia/elections/2024NovGen", file.path(CACHE, "test_ga_2024.html"),
      1000, "JavaScript shell only; no file URL")
  # Round 6 (R19; deferred fix D9, ruling W50): this test is RETIRED and makes no request. The 2024 Georgia export was
  # removed from the Clarity host, which answers the dead path HTTP 403 (146 bytes, nginx); the guard counts a 403 as a
  # refusal of the host, and the host is the one that serves the New Jersey (and Pennsylvania) county exports. The row
  # below is static and records the test's last answer (run 20261110T133520Z, 13:37:07 UTC).
  tests[[length(tests) + 1]] <- data.table(id = "TEST", state = "GA", what = "Clarity 2024 general summary export (RETIRED in round 6, D9: no request)",
    url = "https://results.enr.clarityelections.com/GA/122655/345435/reports/summary.zip", status = 403L, bytes = 146, ok = FALSE, html = FALSE,
    note = "retired test: the 2024 export was removed from the host (a dead path)", answer_this_run = "not requested: test retired (last answer HTTP 403, 146 bytes, nginx, 2026-11-10 13:37:07 UTC)",
    checked_utc = "2026-11-10 13:37:07 UTC")
  tst("TEST", "TX", "sos.state.tx.us 2024 general historical results page",
      "https://elections.sos.state.tx.us/elchist331_state.htm", file.path(CACHE, "test_tx_2024.html"), 100,
      "HTML table page, not a results file; D15 (Capitol Data Portal) is the certified file source")
  tst("TEST", "TX", "results.texas-election.com election night portal",
      "https://results.texas-election.com/", file.path(CACHE, "test_tx_enr.html"))
  tst("TEST", "OH", "ohiosos.gov 2024 official results page",
      "https://www.ohiosos.gov/elections/election-results-and-data/2024-official-elections-results/", file.path(CACHE, "test_oh_2024.html"))
  tst("TEST", "PA", "electionreturns.pa.gov Report Center",
      "https://www.electionreturns.pa.gov/ReportCenter/Reports", file.path(CACHE, "test_pa_reports.html"))
  tst("TEST", "NC", "NCSBE 2026 precinct zip (placeholder before polls open)",
      "https://s3.amazonaws.com/dl.ncsbe.gov/ENRS/2026_11_03/results_pct_20261103.zip", file.path(CACHE, "nc_results_pct_20261103.zip"), 1000)
  # html "successes" are not results files: the body sniff in fetch() sets ok FALSE and html TRUE
  td <- rbindlist(tests)
  td[grepl("\\.html$", basename(sub("\\?.*", "", url))) | grepl("\\.html$", basename(url)) | what %like% "page", ok := FALSE]
  td[, verdict := fifelse(ok, "file fetched: parser in analysis.R, MANIFEST row",
                  fifelse(html, "manual (NEEDED_DATASETS): HTML page, no file", "manual (NEEDED_DATASETS)"))]
  fwrite(td, file.path(OUT, "download_tests.csv"))
  log_line("TEST", "summary written to", file.path(OUT, "download_tests.csv"))
  print(td[, .(id, state, status, bytes, verdict)])
}

# ---- Official 2026 results pages of the treated states: plain download tests (stage 2b, 2026-11-04) ----------
# One GET per official landing page or documented file, one request per second per host, no challenge solved, no
# API call, nothing kept as data (the bodies are deleted). The verdicts go to output/download_tests_2026.csv and NOTES.md.
TEST_2026 <- !identical(Sys.getenv("TEST_2026"), "0")
if (TEST_2026) {
  tests <- list()
  log_line("TEST2026", "Plain download tests of the official 2026 general election results pages and files")
  # Revise round 4 (2026-11-10, analysis request R13 b): `watch` is a regular expression for the file links a page is
  # expected to carry once the authority posts its 2026 general results file (canvass, certified or bulk file). The page
  # body (HTML comments included, because New Jersey prepares its links inside one) is searched for href values that
  # match; every match is logged and written to output/route_watch_2026.csv, so each run says whether a new official
  # download has appeared. Nothing is fetched from a matched link here: a new file gets its MANIFEST row and converter first.
  watch_rows <- list()
  t26 <- function(state, what, url, note = "", watch = NULL) {
    dest <- file.path(CACHE, paste0("test2026_", tolower(state), "_", gsub("[^a-z0-9]+", "_", tolower(what)), ".bin"))
    # round 5 (R16, D3, D4): every page test goes through the guarded requester (one answer classified and logged per
    # request; a host that refused earlier in the run is not asked again), and the answer of THIS run is written beside the
    # note, which records what earlier rounds found and may carry their dates
    r <- r5_get(url, dest, "TEST2026", state, what)
    ans <- if (!isTRUE(r$requested)) paste("not requested:", r$why) else if (isTRUE(r$refused)) paste0(r$why, " (HTTP ", r$status, ")") else if (isTRUE(r$ok)) sprintf("HTTP 200, %s bytes, %s", r$bytes, if (isTRUE(r$html)) "an HTML page" else "a file") else sprintf("HTTP %s", r$status)
    r$ok <- isTRUE(r$ok) && !isTRUE(r$html)
    record_test("TEST2026", state, what, url, r, note, ans)
    if (!is.null(watch)) {
      links <- character()
      if (file.exists(dest) && isTRUE(r$status == 200L)) {
        body <- tryCatch(paste(readLines(dest, warn = FALSE, encoding = "UTF-8"), collapse = " "), error = function(e) "")
        body <- iconv(body, "UTF-8", "UTF-8", sub = "")
        hrefs <- unique(gsub("^href=\"|\"$", "", unlist(regmatches(body, gregexpr("href=\"[^\"]+\"", body)))))
        links <- hrefs[grepl(watch, hrefs, ignore.case = TRUE, perl = TRUE)]
      }
      log_line("WATCH2026", state, what, "| page status", r$status, "| links matching", watch, ":", length(links), if (length(links)) paste("|", paste(utils::head(links, 6), collapse = " ; ")) else "")
      watch_rows[[length(watch_rows) + 1]] <<- data.table(state = state, page = url, page_status = r$status, pattern = watch, links_found = length(links),
        links = paste(utils::head(links, 40), collapse = " ; "), checked_utc = format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"))
    }
    if (file.exists(dest) && isTRUE(r$status == 200L) && exists("r12_reuse_file")) file.copy(dest, r12_reuse_file(url), overwrite = TRUE)   # round 12 (D38): the route watch of the same run reads this copy and asks nothing
    if (file.exists(dest)) unlink(dest)
    Sys.sleep(1)
    invisible(r)
  }
  t26("NC", "NCSBE 2026 precinct zip (D11)", "https://s3.amazonaws.com/dl.ncsbe.gov/ENRS/2026_11_03/results_pct_20261103.zip", "file: fetched as D11")
  t26("MN", "SOS results site, media files page (election 201)", "https://electionresults.sos.mn.gov/Select/MediaFiles/Index?ersElectionId=201", "page lists the media files fetched as D24")
  t26("MN", "SOS media file stsenate.txt", "https://electionresultsfiles.sos.mn.gov/20261103/stsenate.txt", "file: fetched as D24")
  t26("TX", "SOS Election Night Returns portal", "https://results.texas-election.com/", "Cloudflare challenge (HTTP 403)")
  # Round 7 (D20): a static row, no request. The address is under /api/, which the host's robots.txt disallows for every client.
  record_test("TEST2026", "TX", "Capitol Data Portal package 2026_general (CKAN)", "https://data.capitol.texas.gov/api/3/action/package_show?id=2026_general", list(status = NA_integer_, bytes = 0, ok = FALSE, html = FALSE), "HTTP 404 on 2026-11-10 (13:25:19, 13:37:13 and 16:03:40 UTC): no 2026 general package", "not requested (D20, ruling W53): the path /api/ is disallowed for every client by the host's robots.txt; static row")
  t26("GA", "SOS results site (Enhanced Voting)", "https://results.sos.ga.gov/results/public/Georgia", "JavaScript application; its public data feed and the Total Votes report it lists are read as D25 (operator authorisation 2026-11-04)")
  t26("PA", "Election Returns Report Center", "https://www.electionreturns.pa.gov/ReportCenter/Reports", "Imperva in front: rounds 1 to 4 met an incident page (HTTP 403) or an HTML page without a file link, intermittently; round 5 reads the application's data calls through its logged test (R16; no MANIFEST row, because nothing was fetched)")
  t26("PA", "DOS election data page (bulk files)", "https://www.pa.gov/agencies/dos/resources/voting-and-elections-resources/voting-and-election-statistics/election-data", "page reachable; 2026 general bulk file not posted (primary only)", watch = "electionreturns_2026_general|erstat_2026_g|/2026-general-election/")   # round 4: the 2026 primary folder is named 2026-general-primary, so the pattern names the general election files only
  t26("WI", "WEC election results page", "https://elections.wi.gov/elections/election-results", "Cloudflare challenge (HTTP 403)")
  t26("IA", "SOS election night results (Clarity List Elections application)", "https://electionresults.iowa.gov/", "JavaScript application; its elections.json feed and the 2026 general's reports/summary.zip export are read as D29 (operator authorisation 2026-11-04)")
  t26("IA", "SOS results page", "https://sos.iowa.gov/elections/results/index.html", "HTTP 403")
  t26("IN", "Election Night Reporting (Angular application)", "https://enr.indianavoters.in.gov/", "JavaScript application; its settings, office-category and office feeds are read as D26 (operator authorisation 2026-11-04)")
  t26("AZ", "SOS results site", "https://results.arizona.vote/", "Cloudflare challenge (HTTP 403)")
  t26("MI", "mielections.us 2026 general results page", "https://mielections.us/election/results/2026GEN_CENR.html", "connection reset by peer (again 2026-11-06)")
  t26("MI", "mielections.us 2026 general county data file", "https://mielections.us/election/results/DATA/2026GEN_MI_CENR_BY_COUNTY.xls", "connection reset by peer (2026-11-06)")
  t26("MI", "michigan.gov SOS election results page", "https://www.michigan.gov/sos/elections/results", "HTTP 404 (2026-11-06)")
  t26("NM", "SOS results site, retired address", "https://electionresults.sos.state.nm.us/", "connection reset by peer (the address the 4 November attempts used)")
  t26("NM", "SOS results site, current address (W30)", "https://electionresults.sos.nm.gov/", "page reachable 2026-11-06; its Media/Results Exports page lists plain CSV links, fetched as D40")
  t26("NM", "SOS results site, Media/Results Exports page", "https://electionresults.sos.nm.gov/ResultsMedia.aspx", "page reachable; All Results CSV link /resultsCSV.aspx?text=All&type=STATE&map=CTY fetched as D40")
  t26("NY", "State BOE election night reporting", "https://nyenr.elections.ny.gov/", "Cloudflare challenge (HTTP 403, again 2026-11-06); the operator's pages of 4 November are read")
  t26("NY", "State BOE 2026 election results page", "https://elections.ny.gov/2026ElectionResults.html", "Cloudflare challenge (HTTP 403)")
  t26("OK", "State Election Board results, .us host", "https://results.okelections.us/OKER/?elec_dt=20261103", "HTTP 403 (again 2026-11-06)")
  t26("OK", "State Election Board results, .gov host (W30)", "https://results.okelections.gov/OKER/?elecDate=20261103", "HTTP 403 Forbidden (awselb; 2026-11-06)")
  t26("OK", "oklahoma.gov elections results page", "https://oklahoma.gov/elections/results.html", "HTTP 404 (2026-11-06)")
  t26("AL", "SOS election data page", "https://www.sos.alabama.gov/alabama-votes/voter/election-data", "page reachable; 2026 general precinct file not posted", watch = "2026[^/]*general[^/]*\\.(zip|xlsx?|csv)")
  t26("AL", "Election night results by contest", "https://www2.alabamavotes.gov/electionnight/statewideresultsbycontest.aspx", "page shows Results Coming Soon; export is a form postback")
  t26("AL", "Election night results by contest, ecode 1001305 (the 2026 general)", "https://www2.alabamavotes.gov/electionNight/statewideResultsByContest.aspx?ecode=1001305", "page reachable 2026-11-06; its Export Data link is still javascript:__doPostBack (a form postback, not a file link), so the operator's export of 4 November is read")
  t26("OH", "SOS election results and data", "https://www.ohiosos.gov/elections/election-results-and-data/", "maintenance page (HTTP 403)")
  t26("OH", "liveresults All Results download (the file the operator saved)", "https://liveresults.ohiosos.gov/Api/v1/download?filename=GeneralElectionXlsFile", "Cloudflare maintenance page, HTTP 403 (2026-11-06); the operator's workbook of 4 November is read")
  t26("WI", "WEC 2026 election results page", "https://elections.wi.gov/elections/election-results/2026", "Cloudflare challenge (HTTP 403, 2026-11-06)")
  t26("SC", "SCEC results page", "https://scvotes.gov/elections-statistics/election-results/", "page reachable; its 2026 section links https://scvotes.gov/2026-general-election-results/")
  t26("SC", "SCEC 2026 general election results page", "https://scvotes.gov/2026-general-election-results/", "page links the Clarity election 127300 (read as D28) and election-night xlsx snapshots of 3 Nov (9:30 PM to 12 AM), older than the Clarity export")
  t26("TN", "SOS election results", "https://sos.tn.gov/elections/results", "HTTP 403")
  t26("TN", "Shelby County Election Commission results (Enhanced Voting)", "https://app.enhancedvoting.com/results/public/shelby-county-tn", "allowed feed, not used: the treated seats' matched controls lie outside Shelby County (county-coverage test fails)")
  t26("VA", "ELECT results page", "https://www.elections.virginia.gov/results/", "page reachable; the 2026 ENR (Enhanced Voting) data feed is read as D27 (operator authorisation 2026-11-04)")
  t26("VA", "ELECT CSV results folder", "https://apps.elections.virginia.gov/SBE_CSV/ELECTIONS/ELECTIONRESULTS/", "folder reachable; years to 2023 only")
  t26("NJ", "Division of Elections results page", "https://www.nj.gov/state/elections/election-information-results.shtml", "page reachable; no 2026 general results posted")
  # ---- Revise round 4 (2026-11-10, analysis request R13 b): routes found by the fresh search, each an official page or file
  #      requested once with a plain GET; none is a feed. NOTES.md (revise round 4, section B) gives the verdict per route.
  t26("OK", "State Election Board, election results index (round 4)", "https://oklahoma.gov/elections/elections-results/election-results.html", "page reachable 2026-11-10 (the address tested at rounds 1 to 3, /elections/results.html, does not exist); lists the yearly results pages")
  t26("OK", "State Election Board, November 3 2026 general election page (round 4)", "https://oklahoma.gov/elections/elections-results/election-results/2026-election-results/november-general-election.html", "page reachable 2026-11-10; it carries the Board's notices and one link, to the results application (HTTP 403 to this client); no results file", watch = "\\.(csv|zip|xlsx?|pdf|txt)([?#]|$)")
  t26("PA", "DOS Current Elections Data page (round 4)", "https://www.pa.gov/agencies/vote/elections/elections-data", "page reachable 2026-11-10; lists the 2026 general ballot-counting status report (PDF; precincts reported and mail ballots, no contest results) and no returns file", watch = "2026[-_ %0-9a-z]*general|general[-_ %0-9a-z]*2026")
  t26("PA", "DOS election results page (round 4)", "https://www.pa.gov/agencies/vote/elections/election-results", "page reachable 2026-11-10; its only results link is the Report Center (electionreturns.pa.gov, Imperva)", watch = "2026[^\"]*\\.(csv|zip|xlsx?|txt)")
  t26("NJ", "Division of Elections, 2026 election information page (round 4)", "https://www.nj.gov/state/elections/election-information-2026.shtml", "page reachable 2026-11-10; the official general election results links (U.S. House by district, PDF) are prepared inside an HTML comment and are not posted yet", watch = "official-general-results-us-house")
  t26("NJ", "Division of Elections, official general results PDF of U.S. House district 2 (round 4)", "https://www.nj.gov/state/elections/assets/pdf/election-results/2026/2026-official-general-results-us-house-district2.pdf", "HTTP 404 on 2026-11-10: the link the 2026 page prepares for the treated seat NJ-2 does not exist yet (official results in December)")
  t26("MI", "Michigan SOS election results and data page (round 4)", "https://www.michigan.gov/sos/elections/election-results-and-data", "page reachable 2026-11-10 (the address tested at rounds 1 to 3, /sos/elections/results, does not exist); its link for the 11-3-2026 general election goes to the vote history site (next row); no results file on the page", watch = "electionDate=11-3-2026|2026[^\"]*general[^\"]*\\.(xlsx?|csv|zip|txt)")
  t26("MI", "Michigan SOS vote history site, 11-3-2026 general (round 4)", "https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026", "Cloudflare challenge (HTTP 403) on 2026-11-10: the link the SOS page gives for the 2026 general; not passed")
  t26("NY", "State BOE election results page (round 4)", "https://elections.ny.gov/election-results", "Cloudflare challenge (HTTP 403) on 2026-11-10")
  if (length(watch_rows)) { wr <- rbindlist(watch_rows); fwrite(wr, file.path(OUT, "route_watch_2026.csv")); log_line("WATCH2026", "written to", file.path(OUT, "route_watch_2026.csv")); print(wr[, .(state, page_status, links_found, pattern)]) }
  td26 <- rbindlist(tests)
  td26[, verdict := fifelse(ok & !html & grepl("^file", note), "file fetched", fifelse(html | !ok, "no file (see answer_this_run)", "page only"))]
  setnames(td26, "note", "earlier_note")   # round 5 (D3): the note is what earlier rounds found (with their dates); answer_this_run is this run's answer
  fwrite(td26, file.path(OUT, "download_tests_2026.csv"))
  log_line("TEST2026", "summary written to", file.path(OUT, "download_tests_2026.csv"))
  print(td26[, .(state, status, bytes, verdict, answer_this_run = substr(answer_this_run, 1, 70))])
}

# ---- Revise round 9 (2026-11-21; R38 b and c, D28): the block "ROUND 9" above, after every other request of the full run ----
# Revise round 12 (2026-11-24): the block ROUND 9 is a closed record and is not called; the block ROUND 12 takes its place.
if (!identical(Sys.getenv("R12"), "0")) run_round12()

# ---- inventory ----------------------------------------------------------------------------------
inv <- rbindlist(lapply(c(OPEN, CACHE), function(d) {
  f <- list.files(d, recursive = FALSE, full.names = TRUE)
  f <- f[!grepl("\\.gitkeep$|\\.part$", f)]
  data.table(dir = d, file = basename(f), bytes = file.size(f))
}))
log_line("inventory:", nrow(inv), "files;", round(sum(inv$bytes, na.rm = TRUE) / 1e6), "MB total")
print(inv[dir == OPEN])
log_line("done in", round(as.numeric(difftime(Sys.time(), t_start, units = "mins")), 1), "minutes")
sink()
