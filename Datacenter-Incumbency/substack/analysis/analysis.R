#!/usr/bin/env Rscript
# substack/analysis/analysis.R  (datacenter-incumbency; stage 1 pre-registration and dry run)
# Run from the repository root:  Rscript substack/analysis/analysis.R > substack/analysis/run_log.txt 2>&1
#
# STAGE switch (the only change stage 2 needs besides placing the 2026 files per the MANIFEST):
#   STAGE=dryrun (default): projects dated 8 Nov 2022 to 5 Nov 2024, two-year seats, 2022 baseline, 2024 outcome.
#   STAGE=2026 : the frozen treatment list (substack/data/open/treatment_list.csv) and matched controls
#                (substack/data/open/matched_controls.csv), 2024 or 2022 baseline, 2026 outcome from the
#                2026 results files (D11 NC zip; D19 MN xlsx; D20 AL zip; canonical CSVs in
#                substack/data/uploads/<id>/results_2026.csv for the manual states, columns
#                state,office,district,candidate,party,votes).
# The frozen specification is substack/analysis/specification.md; nothing in it is changed by STAGE.

suppressPackageStartupMessages({
  library(data.table); library(sf); library(ggplot2); library(jsonlite); library(httr2)
  library(readxl); library(stringr)
})
options(warn = 1, timeout = 600, scipen = 999)
invisible(tryCatch(Sys.setlocale("LC_CTYPE", "C.utf8"), warning = function(w) NULL, error = function(e) NULL))  # UTF-8 names (accents transliterated in norm_name)
sf_use_s2(FALSE)
t0 <- Sys.time()
STAGE <- Sys.getenv("STAGE", "dryrun")
# TEST_FIXTURE=2024 with STAGE=2026: the code test of the 2026 path. Real 2024 official or MEDSL results stand in for
# the 2026 files (NC 2024 zip through read_nc_2026, MN 2024 xlsx through read_mn_xlsx, AL 2024 zip through
# read_al_zip, the SC 2024 Clarity export through read_clarity_summary, canonical results_2026.csv files built from
# MEDSL 2024 and the House Clerk's 2024 statistics for the other states). Every output of that mode goes under
# substack/analysis/test_2026_path/ (its own numbers.csv, charts, logs); nothing of it enters output/ or the post.
TEST_FIXTURE <- Sys.getenv("TEST_FIXTURE", "")
TEST_MODE <- STAGE == "2026" && TEST_FIXTURE != ""
OPEN <- "substack/data/open"; CACHE <- "substack/data/cache"
OUT <- if (TEST_MODE) "substack/analysis/test_2026_path" else "substack/analysis/output"
DERIVED <- file.path(CACHE, "derived"); UPL <- if (TEST_MODE) file.path(OUT, "fixture_uploads") else "substack/data/uploads"
# the frozen lists (treatment_list.csv, matched_controls.csv, site_register.csv) are rewritten in place only by the
# stage 1 dry run; the 2026 run (and the code test) writes its rebuilt copies to OUT and compares them with the files
OPEN_W <- if (STAGE == "2026") OUT else OPEN
dir.create(OUT, showWarnings = FALSE, recursive = TRUE); dir.create(DERIVED, showWarnings = FALSE)
SCRIPT <- "substack/analysis/analysis.R"
script_lines <- readLines(SCRIPT)
cat("STAGE =", STAGE, if (TEST_MODE) paste0("| CODE TEST: TEST_FIXTURE=", TEST_FIXTURE, " (2024 results fed through the 2026 path; outputs under ", OUT, ")") else "", "\n")

# ---- numbers.csv helper -----------------------------------------------------------------------
NUMBERS <- list()
num <- function(id, value, unit, description, dataset, line = NULL) {
  ln <- if (!is.null(line)) line else grep(paste0("num(\"", id, "\""), script_lines, fixed = TRUE)[1]
  NUMBERS[[id]] <<- data.table(id = id, value = value, unit = unit, description = description,
                               dataset = dataset, script_line = ln)
  cat(sprintf("  [num] %s = %s %s\n", id, format(value, digits = 6), unit))
  invisible(value)
}

# ---- constants --------------------------------------------------------------------------------
states <- data.table(
  st   = c("TX","GA","AZ","OH","PA","IN","WI","NC","MI","NY","OK","IA","NM","TN","MN","AL","SC","VA","NJ"),
  fips = c("48","13","04","39","42","18","55","37","26","36","40","19","35","47","27","01","45","51","34"))
fips_of <- setNames(states$fips, states$st)
# term lengths (years) of the state senate; every lower house is two-year except Alabama (four)
senate_term <- c(TX=4, GA=2, AZ=2, OH=4, PA=4, IN=4, WI=4, NC=2, MI=4, NY=2, OK=4, IA=4, NM=4, TN=4, MN=4, AL=4, SC=4, VA=4, NJ=4)
house_term  <- c(TX=2, GA=2, AZ=2, OH=2, PA=2, IN=2, WI=2, NC=2, MI=2, NY=2, OK=2, IA=2, NM=2, TN=2, MN=2, AL=4, SC=2, VA=2, NJ=2)
# chambers with no election on 3 Nov 2026 (Wikipedia, 2026 United States state legislative elections, opened 2026-11-02)
no_2026 <- c("VA:lower","VA:upper","NJ:lower","NJ:upper","NM:upper","SC:upper")
# four-year senate seats up in 2026 (review_research_v1.md finding 7)
tx_senate_up <- c(1,2,3,4,5,9,11,13,18,19,21,22,24,26,28,31)
in_senate_up <- c(1,4,6,11,14,15,17,19,21,22,23,25,26,27,29,31,38,39,41,43,45,46,47,48,49)
# US House: 2026 lines equal 2024 lines (Wikipedia, 2025-2026 United States redistricting, opened 2026-11-02;
# new maps in TX, CA, NC, OH, UT, FL, TN, LA, AL; Missouri and Virginia keep their old lines)
ushouse_lines_ok_2026 <- c("GA","AZ","PA","IN","WI","MI","NY","OK","IA","NM","SC","MN","VA","NJ")
# legislative lines changed between the compared elections (dated sources in specification.md)
lines_changed <- rbindlist(list(
  data.table(st="GA", chamber=c("lower","upper"), period="2022-2024"),   # Dec 2023 remedial maps
  data.table(st="NC", chamber=c("lower","upper"), period="2022-2024"),   # Oct 2023 maps
  data.table(st="OH", chamber=c("lower","upper"), period="2022-2024"),   # Sep 2023 commission maps
  data.table(st="WI", chamber=c("lower","upper"), period="2022-2024"),   # Feb 2024 maps
  data.table(st="MI", chamber="lower", period="2022-2024"),              # 7 Detroit-area House districts, Mar 2024
  data.table(st="NY", chamber="lower", period="2022-2024"),              # Assembly map enacted Apr 2023 for 2024
  data.table(st="SC", chamber="lower", period="2022-2024"),              # House changes effective 2024
  data.table(st="OH", chamber="upper", period="2022-2026"),              # 2022 seats elected on 2022 lines
  data.table(st="WI", chamber="upper", period="2022-2026"),
  data.table(st="MI", chamber="upper", period="2022-2026"),              # 6 Senate districts redrawn for 2026
  data.table(st=c("NC","GA","AL","LA","NY"), chamber="ushouse", period="2022-2024"),
  data.table(st=c("TX","CA","NC","OH","UT","FL","TN","LA","AL"), chamber="ushouse", period="2024-2026")
))
lines_ok <- function(st, chamber, period) !paste(st, chamber, period) %in% lines_changed[, paste(st, chamber, period)]

B_MONTHS <- 6
two_year_start <- as.Date("2024-11-05"); four_year_start <- as.Date("2022-11-08")
dry_start <- as.Date("2022-11-08"); dry_end <- as.Date("2024-11-05")

# W17 (review_analysis_v3.md finding 8): every candidate and incumbent name is normalised once, on read, in every
# reader and roster: backslashes removed, any run of double quotes collapsed to one. data.table 1.14.10's fread leaves
# the doubled quotes of a CSV-escaped field doubled in memory ("VENDEN ""VINCE"" LEACH"), and the MEDSL Alabama file
# carries backslash-escaped quotes, so without this step every write of a frozen file doubled the quotes again.
clean_name <- function(x) { if (!is.character(x)) return(x); bad <- !is.na(x) & !validUTF8(x); if (any(bad)) x[bad] <- iconv(x[bad], "latin1", "UTF-8"); x <- gsub("\\\\", "", x); x <- gsub('"+', '"', x); x }   # a Latin-1 byte (the MN media files) is converted first
clean_names_in <- function(d, cols = NULL) { d <- copy(d); if (is.null(cols)) cols <- names(d)[vapply(d, is.character, logical(1))]; for (cn in intersect(cols, names(d))) set(d, j = cn, value = clean_name(d[[cn]])); d }
norm_name <- function(x) { x <- iconv(x, "UTF-8", "ASCII//TRANSLIT", sub = ""); x <- toupper(x); x <- gsub("[-']", "", x); x <- gsub("[^A-Z ]", " ", x); x <- gsub("\\s+", " ", trimws(x)); x }  # hyphens and apostrophes are joined (MILLER-MEEKS and MILLERMEEKS agree)
last_name <- function(x) { p <- strsplit(norm_name(x), " "); sapply(p, function(w) { w <- w[!w %in% c("JR","SR","II","III","IV")]; if (length(w)) tail(w, 1) else NA_character_ }) }
dist_int <- function(x) {
  # numeric district codes; lettered lower-house districts (Minnesota "58A", "58B") become 581, 582 so the two
  # seats stay distinct (TIGER SLDLST uses the same codes)
  x <- toupper(trimws(as.character(x)))
  lettered <- grepl("^0*[0-9]+[AB]$", x)
  out <- suppressWarnings(as.integer(gsub("[^0-9]", "", x)))
  out[lettered] <- as.integer(gsub("[^0-9]", "", x[lettered])) * 10L + ifelse(substr(x[lettered], nchar(x[lettered]), nchar(x[lettered])) == "A", 1L, 2L)
  out
}

# =================================================================================================
# 1. SITES: Epoch (D01, D02) plus the manual rows (sites_manual.csv), dates computed, sizes
# =================================================================================================
d01 <- fread(file.path(OPEN, "epoch_data_centers.csv"))
d02 <- fread(file.path(OPEN, "epoch_data_center_timelines.csv"))
setnames(d01, c("Name","Current power (MW)","Current total capital cost (2025 USD billions)","Address","Country"),
         c("epoch_name","cur_power_mw","cur_cost_bn","address","country"))
d02[, Date := as.Date(Date)]
tl <- d02[!is.na(Date), .(epoch_date = min(Date), max_power_mw = max(`Power (MW)`, na.rm = TRUE),
                          max_it_mw = max(`IT power (MW)`, na.rm = TRUE),
                          max_cost_bn = max(`Total capital cost (2025 USD billions)`, na.rm = TRUE)), by = .(epoch_name = `Data center`)]
tl[!is.finite(max_power_mw), max_power_mw := NA]; tl[!is.finite(max_it_mw), max_it_mw := NA]; tl[!is.finite(max_cost_bn), max_cost_bn := NA]
us <- merge(d01[country == "United States", .(epoch_name, address, cur_power_mw, cur_cost_bn)], tl, by = "epoch_name", all.x = TRUE)
us[, state := str_extract(address, "\\b[A-Z]{2}\\b(?=\\s*\\d{5})|,\\s*[A-Z]{2}\\s*$")]
us[, state := gsub("[, ]", "", state)]
# state from the address text for the rows without a zip pattern
fix_state <- c("Google Mesa"="AZ","Google Kansas City East"="MO","Google Storey County"="NV","Anthropic Barber Lake"="TX",
  "OpenAI Stargate Michigan"="MI","OpenAI Stargate Milam"="TX","OpenAI Stargate New Mexico"="NM","OpenAI Stargate Wisconsin"="WI",
  "AWS New Albany"="OH","Amazon Madison Mega Site"="MS","Amazon Ridgeland"="MS","Meta Kuna"="ID","Google The Dalles"="OR",
  "Meta Cheyenne"="WY","Google Papillion"="NE","CoreWeave Chester VA"="VA","Microsoft-Nebius New Jersey"="NJ","Stream Phoenix"="AZ",
  "Meta Huntsville"="AL","CoreWeave Lancaster Greenfield site"="PA","OpenAI Stargate Shackelford"="TX","Meta Hyperion"="LA")
us[epoch_name %in% names(fix_state), state := fix_state[epoch_name]]
us[is.na(state) | !state %in% c(state.abb), state := NA]
man <- fread(file.path(OPEN, "sites_manual.csv"), na.strings = c("", "NA"))
man[, date_event := as.Date(date_event)]
sites <- merge(man, us, by = "epoch_name", all = TRUE)
sites[is.na(site_id), site_id := paste0("E", sprintf("%02d", .I))]
sites[is.na(project), project := epoch_name]
sites[is.na(state.x), state.x := state.y][, state := state.x][, c("state.x","state.y") := NULL]
# treatment date = earliest of the Epoch earliest timeline date and the manual dated event (finding 9)
sites[, date := pmin(epoch_date, date_event, na.rm = TRUE)]
sites[, date_basis := fifelse(!is.na(epoch_date) & (is.na(date_event) | epoch_date <= date_event), "D02 earliest timeline row",
                       fifelse(!is.na(date_type), paste0("manual: ", date_type), "none"))]
# size: Epoch planned power (max over the timeline) or current power, else the manual size
sites[, size_mw_use := fcoalesce(as.numeric(size_mw), max_power_mw, max_it_mw, cur_power_mw)]
sites[, size_bn_use := fcoalesce(as.numeric(size_usd_bn), max_cost_bn, cur_cost_bn)]
sites[, size_ok := (!is.na(size_mw_use) & size_mw_use >= 100) | (!is.na(size_bn_use) & size_bn_use >= 1)]
sites[is.na(contested), contested := "unsearched"]
cat("Sites:", nrow(sites), "| US Epoch:", nrow(us), "| manual-only:", sum(is.na(sites$epoch_name)), "\n")

# =================================================================================================
# 2. GEOCODING (cached in substack/data/open/geocoded_sites.csv so the pre-registered coordinates are fixed)
# =================================================================================================
geo_file <- file.path(OPEN, "geocoded_sites.csv")
geo <- if (file.exists(geo_file)) fread(geo_file, na.strings = c("", "NA"), colClasses = list(character = c("site_id","query","method","geocoded_on"))) else data.table(site_id = character(), query = character(), lon = numeric(), lat = numeric(), method = character(), geocoded_on = character())
UA <- "open-data-research/1.0 (R; open-data research)"   # revise round 4 (2026-11-10): generic client name; the earlier string carried a private e-mail address and the project name, which must not be sent to outside services
census_geocode <- function(q) {
  r <- tryCatch(request("https://geocoding.geo.census.gov/geocoder/locations/onelineaddress") |>
    req_url_query(address = q, benchmark = "Public_AR_Current", format = "json") |> req_user_agent(UA) |>
    req_error(is_error = function(resp) FALSE) |> req_perform(), error = function(e) NULL)
  if (is.null(r) || resp_status(r) != 200) return(NULL)
  m <- tryCatch(resp_body_json(r)$result$addressMatches, error = function(e) NULL)
  if (length(m) == 0) return(NULL)
  list(lon = m[[1]]$coordinates$x, lat = m[[1]]$coordinates$y, method = "Census geocoder address match")
}
nominatim <- function(q) {
  Sys.sleep(1.1)  # Nominatim usage policy: at most one request per second
  r <- tryCatch(request("https://nominatim.openstreetmap.org/search") |>
    req_url_query(q = q, format = "json", limit = 1, countrycodes = "us") |> req_user_agent(UA) |>
    req_error(is_error = function(resp) FALSE) |> req_perform(), error = function(e) NULL)
  if (is.null(r) || resp_status(r) != 200) return(NULL)
  j <- tryCatch(resp_body_json(r), error = function(e) NULL)
  if (length(j) == 0) return(NULL)
  list(lon = as.numeric(j[[1]]$lon), lat = as.numeric(j[[1]]$lat),
       method = paste0("Nominatim (OSM) match: ", j[[1]]$addresstype, " / ", j[[1]]$type))
}
# Query rule (review_analysis_v1.md finding 4): the manual geocode_query; else the D01 street address; else the
# place and county hints; else a place-only address ("Mesa, AZ"); else, when the address has no street and both
# hints are empty, the place words of the Epoch name with the state ("Mesa, AZ", "Storey County, NV",
# "Kansas City, MO"). A query is never submitted when it starts with "County" or a comma; a site without a
# usable query, or whose queries all fail, gets lon and lat NA and method "no match".
has_street <- function(a) !is.na(a) & a != "" & grepl("^\\s*\\d|\\b(Rd|Road|St|Street|Ave|Avenue|Hwy|Highway|Dr|Drive|Blvd|Pkwy|Parkway|Ln|Lane|Way|Trail|Ct|Court|Pike|Route|Co Rd|FM|CR|SR)\\b", a)
owner_words <- c("Google","Meta","Microsoft","Amazon","AWS","OpenAI","Stargate","xAI","Oracle","CoreWeave","Anthropic","Crusoe","Nebius","QTS","Stream","Vantage","Cipher","Microsoft-Nebius","Related","Prologis","Atlas")
place_words <- function(nm) {
  w <- strsplit(nm, " ")[[1]]
  while (length(w) && w[1] %in% owner_words) w <- w[-1]
  w <- w[!w %in% c("East","West","North","South","Expansion","Campus","Site","site","Mega","Phase","II","III","2","3","AI","Data","Center")]
  trimws(paste(w, collapse = " "))
}
hint_query <- function(place_hint, county_hint, state) {
  paste0(fcoalesce(place_hint, ""), ifelse(!is.na(place_hint) & !is.na(county_hint), ", ", ""),
         ifelse(!is.na(county_hint), paste0(county_hint, " County"), ""), ", ", state)
}
sites[, query := NA_character_]
sites[!is.na(geocode_query) & geocode_query != "", query := geocode_query]
sites[is.na(query) & has_street(address), query := address]
sites[is.na(query) & (!is.na(place_hint) | !is.na(county_hint)) & !is.na(state), query := hint_query(place_hint, county_hint, state)]
sites[is.na(query) & !is.na(address) & address != "", query := address]
sites[is.na(query) & !is.na(epoch_name) & !is.na(state), query := { pw <- sapply(epoch_name, place_words); fifelse(pw != "", paste0(pw, ", ", state), NA_character_) }]
sites[, query := gsub("\\s+", " ", gsub("\n", " ", query))]
sites[!is.na(query) & grepl("^\\s*(County\\b|,)", query), query := NA_character_]
todo <- sites[!site_id %in% geo$site_id & !is.na(state)]
if (nrow(todo)) {
  cat("Geocoding", nrow(todo), "sites (Census geocoder first, Nominatim second)\n")
  for (i in seq_len(nrow(todo))) {
    q <- todo$query[i]; res <- NULL; used <- q
    if (!is.na(q)) {
      if (has_street(todo$address[i]) && is.na(todo$geocode_query[i])) res <- census_geocode(q)
      if (is.null(res)) res <- nominatim(q)
      if (is.null(res) && !is.na(todo$place_hint[i])) {
        q2 <- hint_query(todo$place_hint[i], todo$county_hint[i], todo$state[i])
        if (q2 != q) { res <- nominatim(q2); if (!is.null(res)) { used <- q2; res$method <- paste0(res$method, " (fallback query: place and county hints)") } }
      }
    }
    if (is.null(res)) res <- list(lon = NA_real_, lat = NA_real_, method = if (!is.na(todo$county_hint[i])) "no match (county centroid used)" else "no match")
    geo <- rbind(geo, data.table(site_id = todo$site_id[i], query = used, lon = res$lon, lat = res$lat, method = res$method, geocoded_on = as.character(Sys.Date())))
    cat(sprintf("  %s: %s -> %s\n", todo$site_id[i], used, res$method))
  }
  fwrite(geo, geo_file)
}
sites <- merge(sites, geo[, .(site_id, lon, lat, geocode_method = method)], by = "site_id", all.x = TRUE)

# =================================================================================================
# 3. TIGER: county, state house, state senate, US House district of every site
# =================================================================================================
read_tiger <- function(zip) { d <- file.path(DERIVED, sub("\\.zip$", "", basename(zip))); if (!dir.exists(d)) unzip(zip, exdir = d); st_read(d, quiet = TRUE) }
counties <- read_tiger(file.path(CACHE, "tl_2024_us_county.zip"))[, c("STATEFP","COUNTYFP","GEOID","NAME","ALAND")]
sites[, county_src := NA_character_]
pts <- st_transform(st_as_sf(sites[!is.na(lon)], coords = c("lon","lat"), crs = 4326), st_crs(counties))
j <- st_join(pts, counties, join = st_within)
sites <- merge(sites, data.table(site_id = j$site_id, county_fips = j$GEOID, county_name = j$NAME, cty_state_fips = j$STATEFP), by = "site_id", all.x = TRUE)
# county-centroid fallback: sites without coordinates get their county from county_hint
no_pt <- sites[is.na(county_fips) & !is.na(county_hint) & !is.na(state)]
for (i in seq_len(nrow(no_pt))) {
  cf <- counties[counties$STATEFP == fips_of[no_pt$state[i]] & toupper(counties$NAME) == toupper(gsub(" County", "", no_pt$county_hint[i])), ]
  if (nrow(cf) == 1) {
    c0 <- st_coordinates(st_centroid(cf))
    sites[site_id == no_pt$site_id[i], `:=`(county_fips = cf$GEOID, county_name = cf$NAME, cty_state_fips = cf$STATEFP, lon = c0[1], lat = c0[2],
                                             geocode_method = "county centroid (no address; district assigned only if the county lies in one district)")]
  }
}
sites[, state_mismatch := !is.na(cty_state_fips) & !is.na(state) & cty_state_fips != fips_of[state]]
if (any(sites$state_mismatch, na.rm = TRUE)) { cat("WARNING: geocode landed in another state for:", sites[state_mismatch == TRUE, site_id], "\n") }
# district join per state (only the 19 election states)
dist_cols <- list(lower = c("SLDL","SLDLST"), upper = c("SLDU","SLDUST"), ushouse = c("CD","CD119FP"))
tiger <- list()
for (st in states$st) {
  f <- fips_of[st]
  for (ch in names(dist_cols)) {
    # four-year senators were elected on the 2022 lines: use TIGER 2022 for those chambers (D16b)
    zipf <- if (ch == "upper" && senate_term[st] == 4 && file.exists(file.path(CACHE, sprintf("tl_2022_%s_sldu.zip", f)))) sprintf("tl_2022_%s_sldu.zip", f) else sprintf("tl_2024_%s_%s.zip", f, c(lower = "sldl", upper = "sldu", ushouse = "cd119")[ch])
    sh <- read_tiger(file.path(CACHE, zipf))
    sh$district <- dist_int(sh[[dist_cols[[ch]][2]]]); sh$st <- st; sh$chamber <- ch
    tiger[[paste(st, ch)]] <- sh[, c("st","chamber","district","ALAND","geometry")]
  }
}
tiger_all <- do.call(rbind, tiger); tiger_all <- tiger_all[!is.na(tiger_all$district) & tiger_all$district > 0, ]
pts <- st_transform(st_as_sf(sites[!is.na(lon) & state %in% states$st], coords = c("lon","lat"), crs = 4326), st_crs(tiger_all))
jd <- st_join(pts, tiger_all[, c("st","chamber","district")], join = st_within)
jd <- as.data.table(st_drop_geometry(jd))[st == state, .(site_id, chamber, district)]
jd <- dcast(jd, site_id ~ chamber, value.var = "district", fun.aggregate = function(x) x[1])
for (ch in c("lower","upper","ushouse")) if (!ch %in% names(jd)) jd[[ch]] <- NA_integer_
sites <- merge(sites, jd[, .(site_id, d_lower = lower, d_upper = upper, d_ushouse = ushouse)], by = "site_id", all.x = TRUE)
# county-centroid sites: keep a district only if the whole county lies in that district (area share >= 0.99)
cc <- sites[grepl("county centroid", geocode_method) & state %in% states$st]
for (i in seq_len(nrow(cc))) {
  cpoly <- counties[counties$GEOID == cc$county_fips[i], ]
  for (ch in c("lower","upper","ushouse")) {
    dnum <- cc[[paste0("d_", ch)]][i]; if (is.na(dnum)) next
    dpoly <- tiger_all[tiger_all$st == cc$state[i] & tiger_all$chamber == ch & tiger_all$district == dnum, ]
    share <- as.numeric(st_area(st_intersection(st_geometry(cpoly), st_union(st_geometry(dpoly)))) / st_area(cpoly))
    if (!length(share) || share < 0.99) sites[site_id == cc$site_id[i], (paste0("d_", ch)) := NA_integer_]
  }
}
cat("Sites with a county:", sum(!is.na(sites$county_fips)), "; with a lower-house district:", sum(!is.na(sites$d_lower)), "\n")

# ---- counties each district intersects (TIGER): the counties a complete precinct file must show for that
# district (review_analysis_v1.md finding 2, county-coverage test). A county counts when its overlap with the
# district is at least 0.1 percent of the district's area and at least 0.05 square km (boundary slivers excluded).
# Areas are computed in the CONUS Albers projection (EPSG 5070). Cached in substack/data/cache/derived/.
dcx_file <- file.path(DERIVED, "district_counties.rds")
if (!file.exists(dcx_file)) {
  cat("Computing district-county overlaps (TIGER)...\n")
  cnt_p <- st_transform(counties, 5070); DCX <- list()
  for (s in states$st) {
    dd <- st_transform(tiger_all[tiger_all$st == s, ], 5070); cc <- cnt_p[cnt_p$STATEFP == fips_of[s], ]
    ix <- st_intersects(dd, cc); darea <- as.numeric(st_area(dd))
    for (i in seq_len(nrow(dd))) {
      js <- ix[[i]]; if (!length(js)) next
      a <- sapply(js, function(j) { g <- suppressWarnings(st_intersection(st_geometry(dd)[i], st_geometry(cc)[j])); if (length(g) == 0) 0 else as.numeric(st_area(g)) })
      keep <- a >= 0.001 * darea[i] & a >= 5e4
      if (any(keep)) DCX[[length(DCX) + 1]] <- data.table(st = s, chamber = dd$chamber[i], dist = dd$district[i], county_fips = cc$GEOID[js][keep], area_share = round(a[keep] / darea[i], 4))
    }
    cat("  ", s, ": ", nrow(dd), " districts\n", sep = "")
  }
  DCX <- rbindlist(DCX); saveRDS(DCX, dcx_file)
}
DCX <- readRDS(dcx_file)
DCX_EXP <- DCX[, .(expected_counties = paste(sort(unique(county_fips)), collapse = ";"), n_expected = uniqueN(county_fips)), by = .(st, chamber, dist)]
cat("District-county pairs:", nrow(DCX), "| districts:", nrow(DCX_EXP), "\n")

# =================================================================================================
# 4. ELECTION RETURNS: MEDSL 2024 (D07) and 2022 (D08, D08a) aggregated to contests; presidential vote
# =================================================================================================
read_medsl <- function(st, year) {
  rds <- file.path(DERIVED, sprintf("medsl_%s_%s.rds", year, tolower(st)))
  if (file.exists(rds)) { d <- readRDS(rds); d[, candidate := clean_name(candidate)]; return(d) }   # W17 also on the cached copy
  base <- file.path(CACHE, sprintf("medsl_%s_%s", year, tolower(st)))
  f <- c(paste0(base, ".tab"), paste0(base, ".csv"), paste0(base, ".zip")); f <- f[file.exists(f)]
  keep <- c("precinct","office","party_simplified","party_detailed","mode","votes","county_name","county_fips","candidate","district","magnitude","stage","special","writein")
  # no usable 2022 baseline for Arizona, Michigan and Indiana (checked 2026-11-02): the per-state 2022 files hold
  # local offices only, the national state-office file has no AZ or MI rows and 36 of 92 Indiana counties, and the
  # national US House file covers only three of Arizona's five AZ-6 counties and the same 36 Indiana counties
  if (year == 2022 && st %in% c("AZ","MI","IN")) return(NULL)
  if (FALSE) {
    # the per-state 2022 files for these states hold local offices only (D08, D08a), and the national state-office
    # file (D08b) has no Arizona or Michigan rows and only 36 of 92 Indiana counties, so these three states have no
    # usable 2022 state legislative baseline; their 2022 US House returns come from the national House file (D08c)
    nat <- list(file.path(CACHE, "medsl_2022_us_house_national.tab"))
    nat <- nat[file.exists(unlist(nat))]
    if (!length(nat)) return(NULL)
    d <- rbindlist(lapply(nat, function(ff) { x <- fread(ff, select = c(keep, "state_po"), sep = if (grepl("\\.tab$", ff)) "\t" else "auto", quote = "\""); x[state_po == st][, state_po := NULL] }), fill = TRUE)
    f <- "national"
  } else if (!length(f)) return(NULL) else f <- f[1]
  if (f == "national") {
  } else if (grepl("\\.zip$", f)) {
    inner <- unzip(f, list = TRUE)$Name; inner <- inner[grepl("\\.(csv|tab|txt)$", inner)][1]
    d <- fread(cmd = sprintf("unzip -p %s '%s'", f, inner), select = keep)
  } else d <- fread(f, select = keep, sep = if (grepl("\\.tab$", f)) "\t" else "auto", quote = "\"")
  d[, office := toupper(office)]
  d <- d[office %in% c("STATE HOUSE","STATE SENATE","US HOUSE","US PRESIDENT")]
  d[, candidate := clean_name(candidate)]   # W17: names normalised once on read
  if ("stage" %in% names(d)) d <- d[toupper(stage) %in% c("GEN", "GENERAL") | is.na(stage)]
  if ("special" %in% names(d)) d <- d[is.na(special) | toupper(as.character(special)) %in% c("FALSE","0","")]
  d[, mode := toupper(mode)]
  if (any(d$mode == "TOTAL")) d <- d[mode == "TOTAL"]
  d[, votes := as.numeric(votes)]
  d[, party := fifelse(party_simplified %in% c("DEMOCRAT","REPUBLICAN"), party_simplified, "OTHER")]
  d[party == "OTHER" & (grepl("FARMER|^DFL", toupper(party_detailed)) | toupper(party_simplified) %in% c("DFL","DEMOCRATIC")), party := "DEMOCRAT"]
  d[, dist := dist_int(district)]
  d[, pkey := paste(county_fips, precinct)]
  d[, st := st]
  saveRDS(d, rds); d
}
contests_from <- function(d, year) {
  if (is.null(d)) return(NULL)
  d <- d[!grepl("^(TOTAL|OVER ?VOTES|UNDER ?VOTES|BLANK|VOID|SCATTER|UNDERVOTE|OVERVOTE|BALLOTS CAST|REGISTERED)|\\b(TOTAL|TOTALS|WRITE-?IN|WRITEIN|SCATTERING|NO CANDIDATE)\\b", toupper(candidate))]
  # some files leave party blank on part of a candidate's rows: take the candidate's non-blank party within the contest
  pf <- d[office != "US PRESIDENT" & !is.na(dist) & party_simplified %in% c("DEMOCRAT","REPUBLICAN"), .(pfill = party_simplified[1]), by = .(st, office, dist, candidate)]
  d <- merge(d, pf, by = c("st","office","dist","candidate"), all.x = TRUE)
  d[!is.na(pfill), party := pfill]
  # A1 (review_analysis_v2.md finding 2): a candidate whose party field is blank on every row (the MEDSL Arizona file)
  x <- d[office != "US PRESIDENT" & !is.na(dist), .(votes = sum(votes, na.rm = TRUE), party_blank = all(is.na(party_simplified) | trimws(as.character(party_simplified)) == "")), by = .(st, office, dist, candidate, party)]
  ctt <- contests_from_long(x, year)
  # counties present in the file for each contest (5-digit FIPS; rows without a FIPS take it from the county name)
  cn <- as.data.table(st_drop_geometry(counties))[STATEFP == fips_of[d$st[1]], .(cname = toupper(NAME), fips_from_name = GEOID)]
  d[, ci := suppressWarnings(as.integer(as.character(county_fips)))]
  d[, cf := fifelse(is.na(ci), NA_character_, sprintf("%05d", ci))]
  d[is.na(cf), cf := cn$fips_from_name[match(toupper(county_name), cn$cname)]]
  cp <- d[office != "US PRESIDENT" & !is.na(dist) & votes > 0 & !is.na(cf), .(counties_present = paste(sort(unique(cf)), collapse = ";"), n_present = uniqueN(cf)), by = .(st, office, dist)]
  ctt <- merge(ctt, cp, by = c("st","office","dist"), all.x = TRUE)
  add_coverage(ctt)
}
# contests from canonical long rows (st, office, dist, candidate, party, votes): winner, share, margin, contested
contests_from_long <- function(x, year) {
  x <- copy(x)[, votes_f := fcoalesce(as.numeric(votes), 0)]
  x[, candidate := clean_name(candidate)]   # W17
  if (!"party_blank" %in% names(x)) x[, party_blank := FALSE]
  x <- x[!grepl("^(TOTAL|OVER ?VOTES|UNDER ?VOTES|BLANK|VOID|SCATTER|UNDERVOTE|OVERVOTE|BALLOTS CAST|REGISTERED)|\\b(TOTAL|TOTALS|WRITE-?IN|WRITEIN|SCATTERING|NO CANDIDATE)\\b", toupper(candidate))]
  x <- x[votes_f > 0 | is.na(votes)]
  x[, total := sum(votes_f), by = .(st, office, dist)]
  x[, share := fifelse(total > 0, votes_f / total, NA_real_)]
  setorder(x, st, office, dist, -votes_f)
  ctt <- x[, .(year = year, winner = candidate[1], winner_party = party[1], winner_share = share[1], total = total[1],
               margin = share[1] - fifelse(.N > 1, share[2], 0), n_cand = .N,
               has_dem = any(party == "DEMOCRAT"), has_rep = any(party == "REPUBLICAN"),
               all_party_blank = all(party_blank), n_cand_ge10 = sum(share >= 0.10, na.rm = TRUE),
               winner_last = last_name(candidate[1])), by = .(st, office, dist)]
  # A1 (review_analysis_v2.md finding 2, applied 2026-11-03 before any 2026 file was read): a contest whose party
  # field is blank on every row counts as contested by a major party when at least two candidates each hold 10
  # percent or more of the votes cast; otherwise uncontested. Every other contest: a Democrat and a Republican.
  ctt[, major_contested := (has_dem & has_rep) | (all_party_blank & n_cand_ge10 >= 2)]
  # A2(a) (finding 3): a contest with a single candidate and no recorded vote (the House Clerk's footnoted
  # unopposed seats, D21) gets share 1 and margin 1, as the precinct files give unopposed winners; contested FALSE
  ctt[n_cand == 1 & (is.na(winner_share) | total == 0), `:=`(winner_share = 1, margin = 1)]
  ctt[, chamber := c("STATE HOUSE"="lower","STATE SENATE"="upper","US HOUSE"="ushouse")[office]]
  ctt
}
# county-coverage test: a contest is complete when every county its district intersects (DCX, TIGER) is present
add_coverage <- function(ctt) {
  if (!"counties_present" %in% names(ctt)) ctt[, counties_present := NA_character_]
  ctt <- merge(ctt, DCX_EXP, by = c("st","chamber","dist"), all.x = TRUE)
  ctt[, missing_counties := mapply(function(e, p) { if (is.na(e)) return(NA_character_); paste(setdiff(strsplit(e, ";")[[1]], strsplit(fcoalesce(p, ""), ";")[[1]]), collapse = ";") }, expected_counties, counties_present)]
  ctt[, complete := !is.na(expected_counties) & !is.na(missing_counties) & missing_counties == ""]
  ctt[, baseline_source := "precinct file aggregation (D07/D08 family)"]
  ctt[]
}
pres_by_district <- function(d) {
  if (is.null(d)) return(NULL)
  p <- d[office == "US PRESIDENT" & party %in% c("DEMOCRAT","REPUBLICAN"), .(v = sum(votes, na.rm = TRUE)), by = .(st, pkey, party)]
  p <- dcast(p, st + pkey ~ party, value.var = "v", fill = 0)
  out <- list()
  for (off in c("STATE HOUSE","STATE SENATE","US HOUSE")) {
    # each precinct's district = the district whose candidates received at least 90% of the precinct's votes
    # (some files list every district's candidates in every precinct with zero votes; split precincts are dropped)
    m <- d[office == off & !is.na(dist) & votes > 0, .(v = sum(votes)), by = .(pkey, dist)]
    m[, sh := v / sum(v), by = pkey]
    m <- m[sh >= 0.9, .(pkey, dist)]
    if (nrow(m) == 0) next
    pm <- merge(p, m, by = "pkey")
    out[[off]] <- pm[, .(office = off, pres_rep = sum(REPUBLICAN), pres_dem = sum(DEMOCRAT)), by = .(st, dist)]
  }
  rbindlist(out)[, pres_r2 := pres_rep / (pres_rep + pres_dem)]
}
pres_by_county <- function(d) {
  if (is.null(d)) return(NULL)
  p <- d[office == "US PRESIDENT" & party %in% c("DEMOCRAT","REPUBLICAN"), .(v = sum(votes, na.rm = TRUE)), by = .(st, county_fips, county_name, party)]
  # rows without a county FIPS take it from the county name (TIGER county names of the state)
  cn <- as.data.table(st_drop_geometry(counties))[STATEFP == fips_of[p$st[1]], .(county_name = toupper(NAME), fips_from_name = GEOID)]
  p[, county_name := toupper(county_name)]
  p <- merge(p, cn, by = "county_name", all.x = TRUE)
  p[, cf := fifelse(!is.na(county_fips) & county_fips != "", sprintf("%05d", as.integer(county_fips)), fips_from_name)]
  p <- p[!is.na(cf), .(v = sum(v)), by = .(st, county_fips = cf, party)]
  p <- dcast(p, st + county_fips ~ party, value.var = "v", fill = 0)
  p[, .(st, county_fips, r2_2024 = REPUBLICAN / (REPUBLICAN + DEMOCRAT))]
}
C24 <- list(); C22 <- list(); PD24 <- list(); PC24 <- list()
for (st in states$st) {
  d24 <- read_medsl(st, 2024); d22 <- read_medsl(st, 2022)
  C24[[st]] <- contests_from(d24, 2024); C22[[st]] <- contests_from(d22, 2022)
  PD24[[st]] <- pres_by_district(d24); PC24[[st]] <- pres_by_county(d24)
  cat(sprintf("  %s: 2024 contests %s | 2022 contests %s\n", st, if (is.null(C24[[st]])) 0 else nrow(C24[[st]]), if (is.null(C22[[st]])) 0 else nrow(C22[[st]])))
  rm(d24, d22); gc(verbose = FALSE)
}
C24 <- rbindlist(C24); C22 <- rbindlist(C22); PD24 <- rbindlist(PD24); PC24 <- rbindlist(PC24)
cat("Precinct-file contests passing the county-coverage test, 2024:\n")
print(C24[, .(contests = .N, complete = sum(complete)), by = .(st, chamber)][order(st, chamber)][complete < contests])
cat("Precinct-file contests passing the county-coverage test, 2022 (baseline for four-year seats and the dry run):\n")
print(C22[, .(contests = .N, complete = sum(complete)), by = .(st, chamber)][order(st, chamber)][complete < contests])

# ---- US House 2024 baselines (review_analysis_v1.md finding 2): in this order, the MEDSL U.S. House 1976-2024
# file (D06) when the operator has placed it; else the House Clerk's Statistics of the Presidential and
# Congressional Election of November 5, 2024 (D21, parsed with pdftools); else the D07 precinct aggregation
# under the coverage test. The D07 aggregate is kept for the comparison log (output/ushouse_baseline_check.csv).
read_medsl_house_file <- function(path) {
  # MEDSL U.S. House 1976-2024 (CC0): year, state_po, office, district, stage, special, candidate, party, writein,
  # candidatevotes, totalvotes, fusion_ticket; general-election 2024 rows; fusion lines summed per candidate
  d <- fread(path, sep = if (grepl("\\.tab$", path)) "\t" else "auto", quote = "\"")
  setnames(d, tolower(names(d)))
  d <- d[year == 2024 & toupper(stage) == "GEN" & state_po %in% states$st]
  if ("special" %in% names(d)) d <- d[is.na(special) | toupper(as.character(special)) %in% c("FALSE","0","")]
  d[, dist := dist_int(district)]; d[toupper(as.character(district)) %in% c("0","00","AT LARGE") | dist == 0, dist := 1L]
  d[, p := fifelse(grepl("^REPUBLICAN", toupper(party)), "REPUBLICAN", fifelse(grepl("^DEMOCRAT", toupper(party)), "DEMOCRAT", "OTHER"))]
  d <- d[!(toupper(as.character(writein)) %in% c("TRUE","1") & toupper(candidate) %in% c("WRITEIN","WRITE-IN","SCATTERING","OTHER","")) & !is.na(candidate) & candidate != ""]
  x <- d[, .(votes = sum(as.numeric(candidatevotes), na.rm = TRUE), party = if (any(p == "REPUBLICAN")) "REPUBLICAN" else if (any(p == "DEMOCRAT")) "DEMOCRAT" else "OTHER"), by = .(st = state_po, office = "US HOUSE", dist, candidate = toupper(candidate))]
  x[, .(st, office, dist, candidate, party, votes)]
}
read_clerk_house_pdf <- function(path) {
  # House Clerk, Statistics of the Presidential and Congressional Election of November 5, 2024 (D21): per state,
  # under "FOR UNITED STATES REPRESENTATIVE", lines "N. Name, Party ...... votes" (first candidate of district N)
  # and "Name, Party ...... votes" (further candidates); New York style fusion lines (a party name alone,
  # indented deeper than the candidate names) add to the preceding candidate; Blank, Void, Scattering and
  # nameless Write-in lines are pseudo-candidates; "(n)" in place of a vote count is a footnote (unopposed, no
  # vote recorded) and gives NA votes. Only the 19 election states are returned.
  txt <- pdftools::pdf_text(path)
  lines <- unlist(strsplit(paste(txt, collapse = "\n"), "\n"))
  lines <- gsub("\xe2\x80\x94", "-", lines, useBytes = TRUE)
  lines <- iconv(lines, "UTF-8", "ASCII//TRANSLIT", sub = "")
  st_names <- setNames(state.abb, toupper(state.name))
  at_large <- c("AK","DE","ND","SD","VT","WY")
  cur_st <- NA_character_; in_rep <- FALSE; cur_dist <- NA_integer_; cand_col <- NA_integer_
  out <- list(); last_idx <- 0L
  for (ln in lines) {
    t <- trimws(ln)
    if (t == "") next
    key <- sub("-Continued$", "", t)
    if (key %in% names(st_names)) { cur_st <- st_names[[key]]; in_rep <- FALSE; cur_dist <- NA_integer_; cand_col <- NA_integer_; last_idx <- 0L; next }
    if (grepl("^FOR UNITED STATES REPRESENTATIVE", t)) { in_rep <- TRUE; last_idx <- 0L; if (cur_st %in% at_large) cur_dist <- 1L; next }
    if (grepl("^(FOR UNITED STATES SENATOR|FOR PRESIDENTIAL ELECTORS|FOR DELEGATE|FOR RESIDENT COMMISSIONER|Recapitulation)", t)) { in_rep <- FALSE; next }
    if (!in_rep || is.na(cur_st)) next
    m <- str_match(ln, "^(\\s*)(?:(\\d+)\\.\\s+|At large\\s*\\.*\\s*)?(.*?)\\s*\\.{3,}\\s*(\\(\\d+\\)|[\\d,]+)\\s*$")
    if (is.na(m[1, 1])) next
    indent <- nchar(m[1, 2]); dnum <- m[1, 3]; body <- trimws(m[1, 4]); vtok <- m[1, 5]
    votes <- if (grepl("^\\(", vtok)) NA_real_ else as.numeric(gsub(",", "", vtok))
    if (!is.na(dnum)) { cur_dist <- as.integer(dnum); cand_col <- indent + nchar(dnum) + 2L }
    if (is.na(cur_dist)) next
    if (is.na(cand_col)) cand_col <- indent   # at-large states: the first candidate line sets the column
    body <- trimws(gsub("\\(\\d+\\)", "", body))
    if (grepl("^(Blank|Void|Scattering|Scattered|Write-in|Write-ins|Total|Over votes|Under votes)\\b", body) && !grepl(",", body)) next
    is_fusion <- is.na(dnum) && !is.na(cand_col) && indent > cand_col + 1
    if (is_fusion && last_idx > 0) { out[[last_idx]]$votes <- out[[last_idx]]$votes + ifelse(is.na(votes), 0, votes); next }
    if (!grepl(",", body)) next
    party_txt <- trimws(sub(".*,", "", body)); cand <- trimws(sub(",[^,]*$", "", body))
    party <- if (grepl("^Republican", party_txt)) "REPUBLICAN" else if (grepl("^Democrat", party_txt)) "DEMOCRAT" else "OTHER"
    out[[length(out) + 1]] <- list(st = cur_st, office = "US HOUSE", dist = cur_dist, candidate = clean_name(toupper(cand)), party = party, votes = votes)
    last_idx <- length(out)
  }
  rbindlist(out)[st %in% states$st]
}
d06_paths <- c("substack/data/uploads/D06/1976-2024-house.tab", "substack/data/uploads/D06/1976-2024-house.csv", file.path(OPEN, "medsl_house_1976_2024.tab"))
d06_here <- d06_paths[file.exists(d06_paths)]
d21_path <- file.path(OPEN, "house_clerk_statistics2024.pdf")
H24 <- NULL
if (length(d06_here)) {
  H24 <- read_medsl_house_file(d06_here[1]); house24_source <- "D06"; house24_source_name <- paste0("MEDSL U.S. House 1976-2024 (", d06_here[1], ")")
} else if (requireNamespace("pdftools", quietly = TRUE) && file.exists(d21_path)) {
  H24 <- read_clerk_house_pdf(d21_path); house24_source <- "D21"; house24_source_name <- "House Clerk, Statistics of the Presidential and Congressional Election of November 5, 2024 (D21, pdftools)"
} else { house24_source <- "D07"; house24_source_name <- "D07 precinct aggregation under the county-coverage test" }
cat("US House 2024 baseline source:", house24_source_name, "\n")
C24_d07_house <- C24[chamber == "ushouse"]
if (!is.null(H24)) {
  C24H <- contests_from_long(H24, 2024)
  # official statewide totals: complete by construction; the expected counties are recorded for the record
  C24H <- merge(C24H, DCX_EXP, by = c("st","chamber","dist"), all.x = TRUE)
  C24H[, `:=`(counties_present = NA_character_, n_present = NA_integer_, missing_counties = "", complete = TRUE, baseline_source = house24_source_name)]
  C24 <- rbind(C24[chamber != "ushouse"], C24H, fill = TRUE)
  cat("US House 2024 contests from", house24_source, ":", nrow(C24H), "in", uniqueN(C24H$st), "states; districts per state:",
      C24H[, .(n = uniqueN(dist)), by = st][order(st), paste0(st, " ", n, collapse = ", ")], "\n")
}

# ---- Incumbent rosters (finding 2, part iii): Open States current people (D18) for legislatures, the House
# Clerk's member list (D22) for the US House; used when a district has no baseline contest or an incomplete one
OS <- rbindlist(lapply(states$st, function(s) fread(file.path(OPEN, sprintf("openstates_people_%s.csv", tolower(s))), select = c("name","current_party","current_district","current_chamber"))[, st := s]))
OS[, name := clean_name(name)]   # W17
OS[, dist := dist_int(current_district)]
OS[, p := fifelse(grepl("^Republican", current_party), "REPUBLICAN", fifelse(grepl("^Democrat", current_party), "DEMOCRAT", "OTHER"))]
OSR <- OS[!is.na(dist) & current_chamber %in% c("lower","upper"),
          .(os_names = paste(name, collapse = " | "), os_party = paste(unique(current_party), collapse = "|"), os_last = paste(last_name(name), collapse = "|"),
            os_n = .N, os_party_simple = if (uniqueN(p) == 1) p[1] else "MIXED"), by = .(st, chamber = current_chamber, dist)]
hc_xml <- paste(readLines(file.path(OPEN, "house_clerk_MemberData.xml"), warn = FALSE, encoding = "UTF-8"), collapse = "")
hc_xml <- iconv(hc_xml, "UTF-8", "ASCII", sub = "")
mem <- str_extract_all(hc_xml, "<member>.*?</member>")[[1]]
sdm <- str_match(mem, "<statedistrict>([A-Z]{2})(\\d{2})</statedistrict>")
HR <- data.table(st = sdm[, 2], dd = sdm[, 3],
                 hr_party_raw = str_match(mem, "<party>([A-Z]+)</party>")[, 2], hr_lastname = str_match(mem, "<lastname>(.*?)</lastname>")[, 2],
                 hr_name = str_match(mem, "<official-name>(.*?)</official-name>")[, 2])
HR[, `:=`(hr_name = clean_name(hr_name), hr_lastname = clean_name(hr_lastname))]   # W17
HR <- HR[st %in% states$st & !is.na(dd), .(st, chamber = "ushouse", dist = pmax(as.integer(dd), 1L), hr_name = toupper(hr_name),
                               hr_party = fifelse(hr_party_raw == "R", "REPUBLICAN", fifelse(hr_party_raw == "D", "DEMOCRAT", "OTHER")), hr_last = last_name(hr_lastname))]
cat("Rosters: Open States districts", nrow(OSR), "| House Clerk members in the 19 states", nrow(HR), "(published", str_match(hc_xml, "publish-date=\"(.*?)\"")[, 2], ")\n")
# North Carolina county commissioners (D12 official zips; Cherokee and Edgecombe)
read_nc_official <- function(zip) {
  d <- fread(cmd = sprintf("unzip -p %s", zip))
  setnames(d, c("Contest Name","Choice","Choice Party","Total Votes","County"), c("contest","candidate","party_raw","votes","county"))
  d[, candidate := clean_name(candidate)]   # W17
  d[, party := fifelse(party_raw == "DEM", "DEMOCRAT", fifelse(party_raw == "REP", "REPUBLICAN", "OTHER"))]
  d
}
nc_cc <- function(zip, year) {
  d <- read_nc_official(zip)
  x <- d[grepl("COUNTY BOARD OF COMMISSIONERS", contest) & !grepl("Write-In", candidate), .(votes = sum(votes)), by = .(contest, county, candidate, party)]
  x[, total := sum(votes), by = contest][, share := votes / total]
  setorder(x, contest, -votes); x[, rank := seq_len(.N), by = contest]
  x[, .(st = "NC", office = "COUNTY COMMISSIONER", chamber = "county", county = county[1], year = year, winner = candidate[1], winner_party = party[1],
        winner_share = share[1], total = total[1], margin = share[1] - fifelse(.N > 1, share[2], 0), n_cand = .N,
        has_dem = any(party == "DEMOCRAT"), has_rep = any(party == "REPUBLICAN"), winner_last = last_name(candidate[1])), by = contest][, major_contested := has_dem & has_rep][]
}
NCC22 <- nc_cc(file.path(OPEN, "nc_results_pct_20221108.zip"), 2022)
NCC24 <- nc_cc(file.path(OPEN, "nc_results_pct_20241105.zip"), 2024)
NCC22[, dist := .GRP, by = contest]  # a numeric key per contest; the contest name is the real id
cat("NC county commissioner contests 2022:", nrow(NCC22), "| 2024:", nrow(NCC24), "\n")
# county presidential 2020 (VEST, D10b) and 2016 (MEDSL, D10a)
vest_file <- file.path(DERIVED, "county_pres_2020.rds")
if (!file.exists(vest_file)) {
  V <- list()
  for (st in states$st) {
    z <- file.path(CACHE, sprintf("vest_2020_%s.zip", tolower(st))); if (!file.exists(z)) next
    d <- file.path(DERIVED, sprintf("vest_%s", tolower(st))); if (!dir.exists(d)) unzip(z, exdir = d)
    shp <- list.files(d, pattern = "\\.shp$", full.names = TRUE, recursive = TRUE)[1]
    v <- st_read(shp, quiet = TRUE)
    rc <- grep("^G20PRER", names(v), value = TRUE)[1]; dc <- grep("^G20PRED", names(v), value = TRUE)[1]
    # the county field is named differently in every VEST file, so each precinct's county comes from a spatial
    # join of its interior point to the TIGER counties
    pt <- st_transform(st_point_on_surface(st_geometry(v)), st_crs(counties))
    cj <- st_join(st_sf(r = v[[rc]], d = v[[dc]], geometry = pt), counties["GEOID"], join = st_within)
    V[[st]] <- as.data.table(st_drop_geometry(cj))[!is.na(GEOID), .(r = sum(r, na.rm = TRUE), d = sum(d, na.rm = TRUE)), by = .(county_fips = GEOID)][, st := st][]
    cat("  VEST", st, nrow(v), "precincts ->", nrow(V[[st]]), "counties\n")
  }
  V <- rbindlist(V)[, r2_2020 := r / (r + d)]; saveRDS(V, vest_file)
}
PC20 <- readRDS(vest_file)
p16_file <- file.path(DERIVED, "county_pres_2016.rds")
if (!file.exists(p16_file)) {
  p16 <- fread(file.path(CACHE, "medsl_2016_precinct_president.tab"), sep = "\t", select = c("state_postal","county_fips","party","mode","votes","office","candidate_normalized"))
  p16 <- p16[state_postal %in% states$st & toupper(office) %like% "PRESIDENT" & !is.na(county_fips)]
  p16[, mode := tolower(mode)]
  # a county that reports a "total" mode uses only it; the others sum their vote modes
  p16 <- p16[, if (any(mode == "total")) .SD[mode == "total"] else .SD, by = .(state_postal, county_fips)]
  p16[, party := fifelse(tolower(candidate_normalized) %like% "trump", "republican", fifelse(tolower(candidate_normalized) %like% "clinton", "democratic", NA_character_))]
  P16 <- p16[party %in% c("republican","democratic"), .(v = sum(votes, na.rm = TRUE)), by = .(st = state_postal, county_fips = sprintf("%05d", as.integer(county_fips)), party)]
  P16 <- dcast(P16, st + county_fips ~ party, value.var = "v", fill = 0)[, r2_2016 := republican / (republican + democratic)]
  saveRDS(P16[, .(st, county_fips, r2_2016)], p16_file); rm(p16)
}
PC16 <- readRDS(p16_file)
PC <- Reduce(function(a, b) merge(a, b, by = c("st","county_fips"), all = TRUE), list(PC24, PC20, PC16))
cat("County presidential rows:", nrow(PC), "| with 2016, 2020 and 2024:", PC[!is.na(r2_2016) & !is.na(r2_2020) & !is.na(r2_2024), .N], "\n")
print(PC[, .(counties = .N, with_2016 = sum(!is.na(r2_2016)), with_2020 = sum(!is.na(r2_2020)), with_2024 = sum(!is.na(r2_2024))), by = st])

# district -> county (largest-area county of each district; for the control rule and the county placebo)
dc_file <- file.path(DERIVED, "district_county.rds")
if (!file.exists(dc_file)) {
  cpts <- st_centroid(st_geometry(tiger_all))
  jj <- st_join(st_sf(st = tiger_all$st, chamber = tiger_all$chamber, district = tiger_all$district, geometry = cpts), counties["GEOID"], join = st_within)
  DC <- as.data.table(st_drop_geometry(jj))[, .(st, chamber, dist = district, county_fips = GEOID, aland = tiger_all$ALAND)]
  saveRDS(DC, dc_file)
}
DC <- readRDS(dc_file)
# older operating data centers (D05 mirror) by county, and by district
d05 <- fread(file.path(OPEN, "im3_data_center_atlas_mirror.csv"))
d05p <- st_transform(st_as_sf(d05[!is.na(lon) & !is.na(lat)], coords = c("lon","lat"), crs = 4326), st_crs(counties))
d05c <- st_join(d05p, counties["GEOID"], join = st_within)
d05_counties <- unique(d05c$GEOID[!is.na(d05c$GEOID)])
cat("D05 sites:", nrow(d05), "in", length(d05_counties), "counties\n")

# =================================================================================================
# 5. UNITS: every seat up on the outcome date, with its baseline incumbent; treated flags from the sites
#    2026 cohort: the universe is every TIGER district of every chamber with a 3 Nov 2026 election (plus the NC
#    county commissioner contests), joined to its baseline contest; a district whose baseline contest is absent
#    or fails the county-coverage test takes its incumbent and party from a roster (review_analysis_v1.md
#    finding 2). Dry-run cohort: the 2022 contests in the files (no roster exists for 2022).
# =================================================================================================
# chambers with no election on 3 Nov 2026 and the four-year senate classes up in 2026 (sources in specification.md
# section 3): Texas and Indiana by list; Wisconsin, Ohio, Tennessee and Iowa the odd-numbered districts;
# Pennsylvania and Oklahoma the even-numbered; Michigan, Minnesota and Alabama every seat
senate_class_2026 <- function(st, dist) {
  fifelse(st == "TX", dist %in% tx_senate_up,
  fifelse(st == "IN", dist %in% in_senate_up,
  fifelse(st %in% c("WI","OH","TN","IA"), dist %% 2 == 1,
  fifelse(st %in% c("PA","OK"), dist %% 2 == 0, TRUE))))
}
build_units <- function(cohort) {
  # cohort = "2026" (frozen list) or "dryrun" (2022 -> 2024 code test)
  if (cohort == "2026") {
    out_year <- 2026; w2_start <- two_year_start; w4_start <- four_year_start; w_end <- as.Date("2026-11-03")
  } else {
    out_year <- 2024; w2_start <- dry_start; w4_start <- as.Date(NA); w_end <- dry_end
  }
  base_cols <- c("st","chamber","dist","office","year","winner","winner_party","winner_share","total","margin","n_cand","n_cand_ge10","has_dem","has_rep","major_contested","all_party_blank","winner_last",
                 "counties_present","n_present","expected_counties","n_expected","missing_counties","complete","baseline_source")
  if (cohort == "2026") {
    TG <- unique(as.data.table(st_drop_geometry(tiger_all))[, .(st, chamber, dist = district, aland = as.numeric(ALAND))], by = c("st","chamber","dist"))
    TG[, office := c(lower = "STATE HOUSE", upper = "STATE SENATE", ushouse = "US HOUSE")[chamber]]
    TG[, term := fifelse(chamber == "ushouse", 2, fifelse(chamber == "lower", house_term[st], senate_term[st]))]
    TG <- TG[!paste0(st, ":", chamber) %in% no_2026]
    TG <- TG[!(chamber == "ushouse" & !st %in% ushouse_lines_ok_2026)]
    TG <- TG[!(chamber == "upper" & term == 4 & !senate_class_2026(st, dist))]
    b2 <- C24[, intersect(base_cols, names(C24)), with = FALSE][, term := 2]
    b4 <- C22[, intersect(base_cols, names(C22)), with = FALSE][, term := 4]
    base <- rbind(b2, b4, fill = TRUE)[, office := NULL]
    units <- merge(TG, base, by = c("st","chamber","dist","term"), all.x = TRUE)
    units[, baseline_year := fifelse(term == 2, 2024, 2022)]
    ncc <- copy(NCC22)[, `:=`(term = 4, baseline_year = 2022, complete = TRUE, baseline_source = "NCSBE 2022 precinct zip (D12)")]
    units <- rbind(units, ncc, fill = TRUE)
  } else {
    two <- C22[(chamber == "lower" & house_term[st] == 2) | (chamber == "upper" & senate_term[st] == 2) | chamber == "ushouse"]
    units <- copy(two)[, term := 2][, baseline_year := 2022]
    units[, aland := NA_real_]
  }
  if (!"contest" %in% names(units)) units[, contest := NA_character_]
  units[, unit_id := paste(st, chamber, fifelse(chamber == "county", contest, as.character(dist)), sep = ":")]
  units[, outcome_year := out_year]
  units[, window_start := fifelse(term == 2, w2_start, w4_start)]
  units[, b_cut := window_start - round(B_MONTHS * 30.44)]
  # lines unchanged between the compared elections?
  units[, lines_same := mapply(lines_ok, st, chamber, paste0(baseline_year, "-", outcome_year))]
  units[chamber == "county", lines_same := TRUE]
  units[, incumbent := winner][, party := winner_party]
  # A1: base_contested is the contest's major_contested flag (a Democrat and a Republican; or, when the party field
  # is blank on every row, two candidates at 10 percent or more); the pre-amendment flag is kept for the change log
  units[, base_share := winner_share][, base_margin := margin][, base_contested_pre_A1 := has_dem & has_rep][, base_contested := major_contested]
  units[is.na(base_contested), base_contested := FALSE]; units[is.na(base_contested_pre_A1), base_contested_pre_A1 := FALSE]
  if (!"all_party_blank" %in% names(units)) units[, all_party_blank := FALSE]
  # county-coverage test: a baseline is complete when its contest exists and every county the district intersects
  # (TIGER) is present in the file; the dry run cannot test contests on lines that changed before 2024 (TIGER 2024)
  units[, baseline_complete := !is.na(winner) & complete == TRUE]
  if (cohort != "2026") units[!is.na(winner) & lines_same == FALSE, baseline_complete := TRUE]
  units[, baseline_present := !is.na(winner)]
  units[, incumbent_source := fifelse(baseline_complete, "baseline file", NA_character_)]
  if (cohort == "2026") {
    units <- merge(units, OSR, by = c("st","chamber","dist"), all.x = TRUE)
    units <- merge(units, HR, by = c("st","chamber","dist"), all.x = TRUE)
    units[baseline_complete == FALSE & chamber %in% c("lower","upper") & !is.na(os_names),
          `:=`(incumbent = os_names, party = os_party_simple, winner_last = os_last, incumbent_source = "roster: Open States current people (D18)")]
    units[baseline_complete == FALSE & chamber == "ushouse" & !is.na(hr_name),
          `:=`(incumbent = hr_name, party = hr_party, winner_last = hr_last, incumbent_source = "roster: House Clerk member list (D22)")]
    units[baseline_complete == FALSE & is.na(incumbent_source) & !is.na(winner),
          `:=`(incumbent_source = "partial baseline file (roster has no member for the district)")]
    units[baseline_complete == FALSE, `:=`(base_share = NA_real_, base_margin = NA_real_)]
    units[baseline_complete == FALSE & is.na(winner), base_contested := FALSE]
  } else {
    units[baseline_complete == FALSE, `:=`(base_share = NA_real_, base_margin = NA_real_)]
    units <- merge(units, OSR, by = c("st","chamber","dist"), all.x = TRUE)
  }
  # treated flags from the sites
  S <- sites[!is.na(date) & size_ok == TRUE & state %in% states$st]
  S <- S[date >= as.Date("2022-05-01") & date < w_end]
  site_units <- rbindlist(list(
    S[!is.na(d_lower), .(site_id, st = state, chamber = "lower", dist = d_lower, date, contested, project, size_mw_use, size_bn_use, max_it_mw)],
    S[!is.na(d_upper), .(site_id, st = state, chamber = "upper", dist = d_upper, date, contested, project, size_mw_use, size_bn_use, max_it_mw)],
    S[!is.na(d_ushouse), .(site_id, st = state, chamber = "ushouse", dist = d_ushouse, date, contested, project, size_mw_use, size_bn_use, max_it_mw)]
  ))
  if (cohort == "2026") {
    cc_sites <- S[state == "NC" & county_name %in% c("Cherokee","Edgecombe")]
    cc_units <- units[chamber == "county"]
    cc_units[, cty := fifelse(grepl("CHEROKEE", contest), "Cherokee", fifelse(grepl("EDGECOMBE", contest), "Edgecombe", NA_character_))]
    ccu <- merge(cc_sites[, .(site_id, cty = county_name, date, contested, project, size_mw_use, size_bn_use, max_it_mw)], cc_units[, .(cty, dist, st, chamber = "county")], by = "cty", allow.cartesian = TRUE)
    site_units <- rbind(site_units, ccu[, .(site_id, st, chamber, dist, date, contested, project, size_mw_use, size_bn_use, max_it_mw)])
  }
  su <- merge(site_units, units[, .(st, chamber, dist, unit_id, window_start, b_cut, outcome_year)], by = c("st","chamber","dist"))
  su <- su[date >= b_cut & date < as.Date(paste0(outcome_year, "-11-03"))]
  su[, in_window := date >= window_start][, is_B := date < window_start]
  agg <- su[, .(n_sites = .N, sites = paste(site_id, collapse = ";"), projects = paste(project, collapse = "; "),
                site_date = min(date), all_B = all(is_B), any_in_window = any(in_window),
                any_contested = any(contested == "contested"), any_quiet = any(contested == "quiet"), any_unsearched = any(contested == "unsearched"),
                max_it_mw = suppressWarnings(max(max_it_mw, na.rm = TRUE)), max_size_mw = suppressWarnings(max(size_mw_use, na.rm = TRUE)), max_size_bn = suppressWarnings(max(size_bn_use, na.rm = TRUE))), by = unit_id]
  agg[, treat_flag := fifelse(all_B, "B", "treated")]
  agg[, contested_unit := fifelse(any_contested, "contested", fifelse(any_quiet, "quiet", "unsearched"))]
  units <- merge(units, agg, by = "unit_id", all.x = TRUE)
  units[, treated := !is.na(treat_flag)]
  # units with no incumbent from any source leave the universe (counted)
  dropped <- units[is.na(incumbent), .(unit_id, treated, treat_flag, baseline_present)]
  units <- units[!is.na(incumbent)]
  # covariates: 2024 presidential Republican two-party share by district (D07), density, county
  units <- merge(units, PD24[, .(st, office, dist, pres_r2)], by = c("st","office","dist"), all.x = TRUE)
  units <- merge(units, DC[, .(st, chamber, dist, county_fips, aland_dc = aland)], by = c("st","chamber","dist"), all.x = TRUE)
  units[is.na(aland) | aland == 0, aland := aland_dc]
  nc_fips <- as.data.table(st_drop_geometry(counties))[STATEFP == "37", setNames(GEOID, toupper(NAME))]
  if ("county" %in% names(units)) units[chamber == "county", county_fips := nc_fips[toupper(county)]]
  cty_aland <- as.data.table(st_drop_geometry(counties))[, .(county_fips = GEOID, cty_aland = as.numeric(ALAND))]
  units <- merge(units, cty_aland, by = "county_fips", all.x = TRUE)
  units[chamber == "county", aland := cty_aland]
  units[, density := log(total / pmax(aland, 1) * 1e6)]   # baseline votes per square km (log); NA without a complete baseline
  units[baseline_complete == FALSE, density := NA_real_]
  units <- merge(units, PC, by = c("st","county_fips"), all.x = TRUE)
  # four-year seats had no 2024 contest, so no precinct-to-district map exists for them: their 2024
  # presidential share is the main county's (recorded in pres_r2_source)
  units[, pres_r2_source := fifelse(!is.na(pres_r2), "district (D07 precinct join)", "county of the district centroid (D07)")]
  units[is.na(pres_r2), pres_r2 := r2_2024]
  # Open States cross-check of the baseline winner's surname (D18, CC0); NA for roster units and non-legislative seats
  units[, os_match := mapply(function(a, b) !is.na(b) && !is.na(a) && grepl(a, b, fixed = TRUE), winner_last, os_last)]
  units[!chamber %in% c("lower","upper") | incumbent_source != "baseline file", os_match := NA]
  # a baseline winner whose party is blank on every row of the file (coded OTHER) takes the party of the Open States
  # member of the same surname when that roster names one major party (extension of the D18 cross-check; flagged)
  units[party == "OTHER" & os_match == TRUE & os_party_simple %in% c("DEMOCRAT","REPUBLICAN"),
        `:=`(party = os_party_simple, incumbent_source = "baseline file; party from Open States (D18)")]
  setattr(units, "dropped_no_incumbent", dropped)
  units[]
}

# =================================================================================================
# 6. MATCHING (frozen rule in specification.md section 5): up to three same-state, same-office, same-party
#    controls nearest on baseline margin, 2024 presidential Republican two-party share and log vote density.
#    Control pool: units that are not treated, have a complete baseline, contain no site of the site register
#    (any date, any size; NC county commissioner units: no register site in the county) and whose district's
#    main county holds no older operating data center in the IM3 atlas (D05).
# =================================================================================================
reg_units <- unique(rbindlist(list(
  sites[!is.na(lon) & !is.na(d_lower) & !is.na(state), .(st = state, chamber = "lower", dist = d_lower)],
  sites[!is.na(lon) & !is.na(d_upper) & !is.na(state), .(st = state, chamber = "upper", dist = d_upper)],
  sites[!is.na(lon) & !is.na(d_ushouse) & !is.na(state), .(st = state, chamber = "ushouse", dist = d_ushouse)])))
reg_counties <- unique(sites[!is.na(lon) & !is.na(county_fips)]$county_fips)
cat("Site register: units holding a site with coordinates:", nrow(reg_units), "| counties:", length(reg_counties), "\n")
match_controls <- function(units) {
  treated <- units[treated == TRUE]
  pool0 <- units[treated == FALSE]
  pool0[, holds_register_site := paste(st, chamber, dist) %in% reg_units[, paste(st, chamber, dist)] | (chamber == "county" & county_fips %in% reg_counties)]
  pool0[, d05_main_county := county_fips %in% d05_counties]
  pool0[, incomplete_baseline := baseline_complete == FALSE]
  pool <- pool0[!holds_register_site & !d05_main_county & !incomplete_baseline]
  # a treated unit without a complete baseline enters the defeat rates only; its controls may also lack a complete
  # baseline (same exclusions otherwise), since only the 2026 outcome and the incumbent party are compared
  pool_any <- pool0[!holds_register_site & !d05_main_county]
  removed <- data.table(rule = c("holds a site of the site register", "main county holds an older operating data center (D05), no register site", "baseline absent or incomplete (and neither rule above)"),
                        n = c(sum(pool0$holds_register_site), sum(pool0$d05_main_county & !pool0$holds_register_site), sum(pool0$incomplete_baseline & !pool0$holds_register_site & !pool0$d05_main_county)))
  res <- list()
  for (i in seq_len(nrow(treated))) {
    t <- treated[i]
    pl <- if (isTRUE(t$baseline_complete)) pool else pool_any
    # A2 (review_analysis_v2.md finding 3, applied 2026-11-03 before any 2026 file was read):
    # (b) a candidate with NA on any covariate used for the match is dropped from the candidate set;
    # (c) when the treated unit's 2024 presidential share is NA, the match uses the main county's 2020 Republican
    #     two-party share (VEST, D10b; column county_pres_r2_2020 of the list) for the treated unit and its candidates.
    # A treated unit without a complete baseline (margin and density NA) is matched on the presidential share alone.
    pres_col <- if (!is.na(t$pres_r2)) "pres_r2" else "r2_2020"
    covs <- if (isTRUE(t$baseline_complete)) c("base_margin", pres_col, "density") else pres_col
    cand_ok <- function(cd) cd[Reduce(`&`, lapply(covs, function(cv) is.finite(cd[[cv]])))]   # NA, NaN or infinite (a zero-vote density) on any covariate drops the candidate
    cand <- cand_ok(pl[st == t$st & chamber == t$chamber & office == t$office & party == t$party])
    if (nrow(cand) < 3) cand <- cand_ok(pl[st == t$st & chamber == t$chamber & office == t$office])   # fallback: any party
    if (nrow(cand) == 0) next
    X <- rbind(t[, covs, with = FALSE], cand[, covs, with = FALSE])
    sds <- sapply(X, sd, na.rm = TRUE); sds[is.na(sds) | sds == 0] <- 1
    # standardised Euclidean distance: each covariate's difference divided by its own standard deviation (sweep by
    # column). The stage 1 code divided the n-by-k difference matrix by the length-k vector of sds, which R recycles
    # down the columns, so the pre-registered distances of three-covariate matches used rotated scale factors; found
    # 2026-11-03 in the A2 work and reported in NOTES.md (the pre-registered rows stand; see corrected_rule below).
    M <- as.matrix(cand[, covs, with = FALSE]); v <- unlist(t[, covs, with = FALSE])
    dd <- sqrt(rowSums(sweep(sweep(M, 2, v, "-"), 2, sds, "/")^2))
    cand[, mdist := dd]
    setorder(cand, mdist)
    k <- head(cand, 3)
    res[[i]] <- data.table(treated_unit = t$unit_id, control_unit = k$unit_id, control_rank = seq_len(nrow(k)), match_distance = round(k$mdist, 3),
                           same_party = k$party == t$party, control_incumbent = k$incumbent, control_party = k$party,
                           control_base_margin = round(k$base_margin, 4), control_pres_r2 = round(k[[pres_col]], 4),
                           control_baseline_complete = k$baseline_complete,
                           matched_on = paste0(fifelse(is.na(t$base_margin), "presidential share only (treated baseline incomplete; defeat rates only)", "margin, presidential share, density"),
                                               fifelse(pres_col == "r2_2020", "; A2(c): main county's 2020 presidential share (treated 2024 share NA)", "")))
  }
  out <- rbindlist(res)
  attr(out, "removed") <- removed; attr(out, "pool_size") <- nrow(pool)
  out
}
# A2 re-match rule: only IN:upper:14, IN:upper:45 and OK:ushouse:2 are re-matched; every other row of the
# pre-registered file (substack/data/open/matched_controls_prereg.csv, the copy of the file committed in ca9e4b1)
# stays as pre-registered. Returns the merged table; attribute "changes" lists old and new rows per re-matched unit.
A2_REMATCH <- c("IN:upper:14", "IN:upper:45", "OK:ushouse:2")
apply_a2_rematch <- function(mc_new, prereg_file) {
  if (!file.exists(prereg_file)) return(mc_new)
  pre <- fread(prereg_file, na.strings = c("", "NA"), colClasses = list(character = c("treated_unit","control_unit","control_incumbent","control_party","matched_on")))
  pre[, match_distance := as.numeric(match_distance)]
  pre[, control_incumbent := clean_name(control_incumbent)]   # W17: the pre-registered copy is normalised in memory, never rewritten
  new3 <- mc_new[treated_unit %in% A2_REMATCH]
  keep <- pre[!treated_unit %in% A2_REMATCH]
  # the rule applied to every unit should reproduce the pre-registered rows for the units outside A2; any difference
  # is logged (the pre-registered row stands)
  cmp <- merge(keep[, .(treated_unit, control_rank, pre_control = control_unit)], mc_new[!treated_unit %in% A2_REMATCH, .(treated_unit, control_rank, new_control = control_unit)], by = c("treated_unit","control_rank"), all = TRUE)
  diff_other <- cmp[is.na(pre_control) | is.na(new_control) | pre_control != new_control]
  out <- rbind(keep, new3, fill = TRUE)
  setorder(out, treated_unit, control_rank)
  attr(out, "changes") <- merge(pre[treated_unit %in% A2_REMATCH, .(treated_unit, control_rank, old_control = control_unit, old_distance = match_distance)],
                                new3[, .(treated_unit, control_rank, new_control = control_unit, new_distance = match_distance)], by = c("treated_unit","control_rank"), all = TRUE)
  attr(out, "diff_other") <- diff_other
  attr(out, "removed") <- attr(mc_new, "removed"); attr(out, "pool_size") <- attr(mc_new, "pool_size")
  out
}

# =================================================================================================
# 7. ESTIMATES: treated minus matched-control change in the incumbent's share; defeats; placebo
# =================================================================================================
pair_estimates <- function(units, mc, outcome, label, min_n = 20) {
  # outcome: column name of the change (e.g. d_share, d_pres); returns one row per cell
  u <- units[!is.na(get(outcome))]
  cells <- list(list("pooled", "all"), list("pooled", "contested"), list("pooled", "quiet"),
                list("DEMOCRAT", "all"), list("DEMOCRAT", "contested"), list("DEMOCRAT", "quiet"),
                list("REPUBLICAN", "all"), list("REPUBLICAN", "contested"), list("REPUBLICAN", "quiet"))
  out <- list()
  for (cl in cells) {
    tr <- u[treated == TRUE & (cl[[1]] == "pooled" | party == cl[[1]]) & (cl[[2]] == "all" | contested_unit == cl[[2]])]
    if (nrow(tr) == 0) { out[[length(out) + 1]] <- data.table(measure = label, party = cl[[1]], split = cl[[2]], n_treated = 0L); next }
    ctrl_mean <- mc[control_unit %in% u$unit_id][, .(ctrl_mean = mean(u[match(control_unit, unit_id)][[outcome]], na.rm = TRUE), n_ctrl = .N), by = treated_unit]
    tr <- merge(tr, ctrl_mean, by.x = "unit_id", by.y = "treated_unit")
    d <- tr[[outcome]] - tr$ctrl_mean
    n <- length(d); est <- mean(d) * 100
    se <- if (n > 1) sd(d) / sqrt(n) * 100 else NA
    ci <- if (n >= min_n) est + c(-1, 1) * qt(0.95, n - 1) * se else c(NA_real_, NA_real_)
    out[[length(out) + 1]] <- data.table(measure = label, party = cl[[1]], split = cl[[2]], n_treated = n, n_controls = sum(tr$n_ctrl),
      treated_mean_pct = mean(tr[[outcome]]) * 100, control_mean_pct = mean(tr$ctrl_mean) * 100, estimate_pct = est, se_pct = se,
      ci90_low = ci[1], ci90_high = ci[2], descriptive_only = n < min_n)
  }
  rbindlist(out, fill = TRUE)
}
defeat_rates <- function(units, mc, samelines = FALSE) {
  # percent and count defeated among treated units and among their matched controls, by party (finding 7).
  # A3 (review_analysis_v2.md finding 4, applied 2026-11-03): samelines = TRUE reports the same rates a second time
  # excluding treated and control units whose lines changed between the compared elections.
  u <- units[!is.na(defeated)]
  if (samelines) u <- u[lines_same == TRUE]
  out <- list()
  for (p in c("pooled","DEMOCRAT","REPUBLICAN")) {
    tr <- u[treated == TRUE & (p == "pooled" | party == p)]
    ct <- u[unit_id %in% mc[treated_unit %in% tr$unit_id]$control_unit]
    out[[p]] <- data.table(party = p, n_treated = nrow(tr), n_treated_defeated = sum(tr$defeated), treated_defeated_pct = mean(tr$defeated) * 100,
                           n_controls = nrow(ct), n_controls_defeated = sum(ct$defeated), control_defeated_pct = if (nrow(ct)) mean(ct$defeated) * 100 else NA_real_)
  }
  rbindlist(out)
}
# ---- numbers.csv emitters for the cell tables (ids: <prefix><measure>_<party>_<split>_est, _n, _ci_low, _ci_high) ----
emit_cells <- function(E, prefix, measure, desc, dataset, ci_at = 20, suffix = "") {
  L <- grep("emit_cells <- function(E, prefix, measure", script_lines, fixed = TRUE)[1]
  for (i in seq_len(nrow(E))) {
    tag <- paste0(prefix, measure, "_", tolower(E$party[i]), "_", E$split[i], suffix)
    if (E$n_treated[i] == 0) { if (prefix == "") num(paste0(tag, "_n"), 0L, "units", paste0("Treated units behind that estimate (", E$party[i], ", ", E$split[i], "): none, so no estimate exists for this cell"), dataset, line = L); next }
    num(paste0(tag, "_est"), E$estimate_pct[i], "percentage points", paste0(desc, ", ", E$party[i], ", ", E$split[i]), dataset, line = L)
    num(paste0(tag, "_n"), E$n_treated[i], "units", paste0("Treated units behind that estimate (", E$party[i], ", ", E$split[i], ")"), dataset, line = L)
    if (!is.na(E$ci90_low[i]) && E$n_treated[i] >= ci_at) {
      num(paste0(tag, "_ci_low"), E$ci90_low[i], "percentage points", paste0(desc, ": 90 percent interval, lower (", E$party[i], ", ", E$split[i], ")"), dataset, line = L)
      num(paste0(tag, "_ci_high"), E$ci90_high[i], "percentage points", paste0(desc, ": 90 percent interval, upper (", E$party[i], ", ", E$split[i], ")"), dataset, line = L)
    }
  }
}
emit_defeats <- function(DR, prefix, desc, year, dataset, samelines = FALSE, suffix = "") {
  L <- grep("emit_defeats <- function(DR, prefix, desc", script_lines, fixed = TRUE)[1]
  sl <- if (samelines) "samelines_" else ""
  for (i in seq_len(nrow(DR))) {
    p <- paste0(tolower(DR$party[i]), suffix)
    num(paste0(prefix, "defeated_treated_", sl, p), DR$treated_defeated_pct[i], "percent", paste0(desc, "share of treated incumbents (or incumbent parties) defeated in ", year, ", ", DR$party[i]), dataset, line = L)
    num(paste0(prefix, "defeated_control_", sl, p), DR$control_defeated_pct[i], "percent", paste0(desc, "share of matched-control incumbents defeated in ", year, ", ", DR$party[i]), dataset, line = L)
    num(paste0(prefix, "defeated_treated_", sl, p, "_n"), DR$n_treated_defeated[i], "units", paste0(desc, "treated incumbents (or incumbent parties) defeated in ", year, ", count, ", DR$party[i]), dataset, line = L)
    num(paste0(prefix, "treated_scored_", sl, p, "_n"), DR$n_treated[i], "units", paste0(desc, "treated units scored for defeat, ", DR$party[i]), dataset, line = L)
    num(paste0(prefix, "defeated_control_", sl, p, "_n"), DR$n_controls_defeated[i], "units", paste0(desc, "matched-control incumbents defeated in ", year, ", count, ", DR$party[i]), dataset, line = L)
    num(paste0(prefix, "controls_scored_", sl, p, "_n"), DR$n_controls[i], "units", paste0(desc, "matched-control units scored for defeat, ", DR$party[i]), dataset, line = L)
  }
}

# ---- charts (shared by the dry run and the 2026 run): large text, direct labels, a source line, phone-readable ----
theme_post <- theme_minimal(base_size = 16) + theme(plot.title.position = "plot", plot.caption.position = "plot", plot.caption = element_text(size = 10, hjust = 0), legend.position = "none", panel.grid.minor = element_blank())
cell_label <- function(party, split) paste0(fifelse(party == "pooled", "Both parties", fifelse(party == "DEMOCRAT", "Democratic incumbents", "Republican incumbents")), ", ", split)
CELL_LEVELS <- c("Both parties, all","Both parties, contested","Both parties, quiet","Democratic incumbents, all","Democratic incumbents, contested","Democratic incumbents, quiet","Republican incumbents, all","Republican incumbents, contested","Republican incumbents, quiet","Both parties, all, without B rows")
plot_cells <- function(E, title, subtitle, file, xlab, src, cells = NULL, banner = NULL) {
  # E: a pair_estimates table (optionally with extra rows, e.g. the run without B rows, cell given in column cell)
  P <- copy(E)
  if (!"cell" %in% names(P)) P[, cell := cell_label(party, split)]
  if (!is.null(cells)) P <- P[cell %in% cells] else P <- P[n_treated > 0 & (split != "all" | party == "pooled")]
  P <- P[n_treated > 0]
  P[, `:=`(ci90_low = as.numeric(ci90_low), ci90_high = as.numeric(ci90_high), estimate_pct = as.numeric(estimate_pct))]
  P[, cell := factor(cell, levels = rev(CELL_LEVELS[CELL_LEVELS %in% cell]))]
  P[, lab := sprintf("%+.1f (n = %d%s)", estimate_pct, n_treated, fifelse(descriptive_only, ", descriptive", ""))]
  # W19 (finding 7): the caption is wrapped at about 95 characters so nothing is cut at the right edge; point labels
  # sit above their markers (nudged by 0.32 of a row, vjust 0) so they never cover a marker or an interval
  title <- paste(strwrap(gsub("\n", " ", title), 62), collapse = "\n"); subtitle <- paste(strwrap(gsub("\n", " ", subtitle), 95), collapse = "\n"); src <- paste(strwrap(gsub("\n", " ", src), 95), collapse = "\n")
  g <- ggplot(P, aes(x = estimate_pct, y = cell)) + geom_vline(xintercept = 0, colour = "grey40") +
    geom_errorbarh(aes(xmin = ci90_low, xmax = ci90_high), height = 0.22, colour = "#1f4e79", na.rm = TRUE) +
    geom_point(size = 4, colour = "#1f4e79") + geom_text(aes(label = lab), nudge_y = 0.32, vjust = 0, size = 4) +
    scale_x_continuous(expand = expansion(mult = 0.35)) + scale_y_discrete(expand = expansion(add = c(0.6, 0.9))) +
    labs(title = title, subtitle = subtitle, x = xlab, y = NULL, caption = src) + theme_post + theme(plot.title = element_text(size = 17), plot.subtitle = element_text(size = 12))
  if (!is.null(banner)) g <- g + labs(tag = banner) + theme(plot.tag = element_text(size = 11, colour = "#b00000", face = "bold"), plot.tag.position = "bottom")
  ggsave(file, g, width = 8, height = 6, dpi = 200, bg = "white"); if (!TEST_MODE) ggsave(sub("\\.png$", ".svg", file), g, device = svglite::svglite, width = 8, height = 6, bg = "white")   # J10: the same plot object as an SVG with editable text
  fwrite(P[, .(cell, party, split, n_treated, estimate_pct, ci90_low, ci90_high, descriptive_only)], sub("\\.png$", ".csv", file))
  invisible(P)
}
plot_defeats <- function(DR, title, subtitle, file, src, banner = NULL) {
  D3 <- rbind(DR[, .(party, group = "Near a new data center", pct = treated_defeated_pct, n_defeated = n_treated_defeated, n = n_treated)],
              DR[, .(party, group = "Matched controls", pct = control_defeated_pct, n_defeated = n_controls_defeated, n = n_controls)])
  D3[, group := factor(group, levels = c("Near a new data center", "Matched controls"))]
  D3[, label := sprintf("%d defeated\nof %d scored\n(%.0f%%)", n_defeated, n, pct)]   # finding 7: the counts behind each bar
  # W19 (finding 7): caption wrapped at about 95 characters; the y-axis title is "Percent defeated" (the subtitle
  # explains "defeated of scored"); the y axis starts at zero and reaches at least 10 percent so the bars have a scale
  title <- paste(strwrap(gsub("\n", " ", title), 62), collapse = "\n"); subtitle <- paste(strwrap(gsub("\n", " ", subtitle), 95), collapse = "\n"); src <- paste(strwrap(gsub("\n", " ", src), 95), collapse = "\n")
  D3[, party_lab := factor(fifelse(party == "pooled", "Both parties", fifelse(party == "DEMOCRAT", "Democratic", "Republican")), levels = c("Both parties","Democratic","Republican"))]
  ymax <- max(10, max(D3$pct, na.rm = TRUE) * 1.35)
  g3 <- ggplot(D3, aes(x = party_lab, y = pct, fill = group)) + geom_col(position = position_dodge(width = 0.8), width = 0.72) +
    geom_text(aes(label = label, group = group), position = position_dodge(width = 0.8), vjust = -0.25, size = 3.2, lineheight = 0.85) +
    scale_y_continuous(limits = c(0, ymax), expand = expansion(mult = c(0, 0.02))) +
    scale_fill_manual(values = c("Near a new data center" = "#1f4e79", "Matched controls" = "grey65")) +
    labs(title = title, subtitle = subtitle, x = NULL, y = "Percent defeated", caption = src, fill = NULL) + theme_post + theme(legend.position = "top", plot.title = element_text(size = 17), plot.subtitle = element_text(size = 12))
  if (!is.null(banner)) g3 <- g3 + labs(tag = banner) + theme(plot.tag = element_text(size = 11, colour = "#b00000", face = "bold"), plot.tag.position = "bottom")
  ggsave(file, g3, width = 8, height = 6, dpi = 200, bg = "white"); if (!TEST_MODE) ggsave(sub("\\.png$", ".svg", file), g3, device = svglite::svglite, width = 8, height = 6, bg = "white")   # J10: the same plot object as an SVG with editable text
  fwrite(D3, sub("\\.png$", ".csv", file))
  invisible(D3)
}
# W22 (review_analysis_v4.md finding 5): chart 3's title. While the run is descriptive (the pooled vote-share cell of
# chart 1 under 20 treated units, the floor of specification section 6, so no pre-registered reading applies) or every
# defeat cell (pooled, Democratic, Republican) is under 20 treated units, the title states the counts only ("too few
# seats to read a difference"); a direction is stated only with 20 or more treated units. The same function serves the
# dry run, the code test and the 2026 run (dshare_n: the pooled vote-share cell's treated count).
defeats_title <- function(DR, yr, prefix = "", fallback = NULL, dshare_n = NA_integer_) {
  dp <- DR[party == "pooled"]
  if (!nrow(dp) || dp$n_treated == 0) return(paste0(prefix, "No treated incumbent could be scored for defeat in ", yr))
  if (all(DR$n_treated < 20) || (is.finite(dshare_n) && dshare_n < 20)) return(sprintf("%sDefeats in %s: %d of %d incumbents near new data centers against %d of %d matched controls (too few seats to read a difference)", prefix, yr, dp$n_treated_defeated, dp$n_treated, dp$n_controls_defeated, dp$n_controls))
  if (!is.null(fallback)) return(fallback)
  if (is.na(dp$control_defeated_pct)) return(sprintf("%s%.0f%% of incumbents near new data centers lost in %s", prefix, dp$treated_defeated_pct, yr))
  if (dp$treated_defeated_pct > dp$control_defeated_pct + 2) return(sprintf("%sIncumbents near new data centers lost more often than\nmatched incumbents in %s (%.0f%% against %.0f%%)", prefix, yr, dp$treated_defeated_pct, dp$control_defeated_pct))
  if (dp$treated_defeated_pct < dp$control_defeated_pct - 2) return(sprintf("%sIncumbents near new data centers lost less often than\nmatched incumbents in %s (%.0f%% against %.0f%%)", prefix, yr, dp$treated_defeated_pct, dp$control_defeated_pct))
  sprintf("%sIncumbents near new data centers lost about as often as\nmatched incumbents in %s (%.0f%% against %.0f%%)", prefix, yr, dp$treated_defeated_pct, dp$control_defeated_pct)
}
# the pre-registered readings (angle_v2.md section 2; specification section 6) as a chart title that states the takeaway
takeaway_title <- function(est, lo, hi, n, what = "Incumbents near new data centers", year = "2026", ci_at = 20) {
  if (is.na(est) || n == 0) return(paste0(what, ": no vote-share comparison could be made in ", year))
  s <- sprintf("%+.1f points", est)
  if (!is.na(lo) && n >= ci_at) {
    if (hi < 0) return(paste0(what, " lost ", sprintf("%.1f", abs(est)), " points more than\nmatched peers in ", year, " (90% interval excludes zero)"))
    if (lo > 0) return(paste0(what, " gained ", sprintf("%.1f", est), " points more than\nmatched peers in ", year, " (90% interval excludes zero)"))
    return(paste0(what, " did about as well as\nmatched peers in ", year, " (", s, ", interval spans zero)"))
  }
  # W27 (review_analysis_v5.md finding 5; analysis request R3, 2026-11-06): while the cell is under the 20-seat floor the
  # title states no direction, the same rule as chart 3's title (W22): the point, its count and "too few seats to read a
  # difference". The three descriptive branches that stated a direction ("did better", "did worse", "about as well") are
  # gone; the same function serves the dry run, the code test and the 2026 run.
  sprintf("%s against matched peers in %s: %+.1f points over %d seats (too few seats to read a difference)", what, year, est, n)
}

# =================================================================================================
# 8. OUTCOME READERS: the 2026 results files (per the MANIFEST and NEEDED_DATASETS N02 to N09a) to the canonical
#    long layout (st, office, dist, candidate, party, votes). Converters change no rule of the frozen
#    specification; each is listed in NOTES.md with the file it read. Readers:
#      read_nc_2026   NCSBE precinct zip (D11; the D12 layout)                       tested on the 2024 zip
#      read_mn_xlsx   MN SOS precinct xlsx (D19 layout; party totals, no candidate)  tested on the 2024 xlsx
#      read_al_zip    AL SOS precinct zip of per-county xls (D20 layout)              tested on the 2024 zip
#      read_clarity_summary   Clarity/Scytl "Summary CSV" export (SC enr-scvotes.org; also NM, GA counties)
#                                                                                   tested on the SC 2024 export (D23)
#      canon_from_table       generic tabular export (csv, txt, xls, xlsx): contest, candidate, party, votes
#                             columns found by name; used for every manual state whose official layout could not
#                             be obtained before the election (TX, PA, GA, AZ, OH, IN, WI, MI, NY, OK, IA, NM,
#                             TN, VA, NJ); their state-specific converters are written at stage 2 from the file
#      results_2026.csv       a canonical file built by the operator (accepted for every state)
#    A4: a contest for an unexpired term or a special election is never taken (TX SD-22 full term only).
# =================================================================================================
# the pseudo-candidate filter of the baseline contests (contests_from_long), used unchanged for every outcome file so
# the vote-share denominator is the same on both sides
PSEUDO_RE <- "^(TOTAL|OVER ?VOTES|UNDER ?VOTES|BLANK|VOID|SCATTER|UNDERVOTE|OVERVOTE|BALLOTS CAST|REGISTERED)|\\b(TOTAL|TOTALS|WRITE-?IN|WRITEIN|SCATTERING|NO CANDIDATE)\\b"
# review_analysis_v3.md finding 4: the generic converter drops unexpired-term and special contests by the same
# "UNEXPIRED|SPECIAL" test the NC and AL readers use (A4), and every contest the rule drops is printed per state
# (DROPPED_CONTESTS, NOTES.md per-state table), so the TX SD-22 special is visibly dropped and the full term kept
NONCAND_CONTEST_RE <- "UNEXPIRED|SPECIAL|RECALL|RETENTION|PROPOSITION|AMENDMENT|QUESTION|REFERENDUM|BOND|JUDGE|JUSTICE|SCHOOL|COUNCIL|MAYOR|CLERK|SHERIFF|TREASURER|ASSESSOR|CORONER|AUDITOR|COMMISSIONER OF|SUPERVISOR|BOARD OF EDUCATION|CONSTABLE"
A4_RE <- "UNEXPIRED|SPECIAL"
DROPPED_CONTESTS <- list()
log_dropped <- function(st, contests, rule) { if (length(contests)) DROPPED_CONTESTS[[length(DROPPED_CONTESTS) + 1]] <<- data.table(st = st, contest = unique(contests), rule = rule); invisible(NULL) }
office_from_contest <- function(x) {
  u <- toupper(x)
  fifelse(grepl("^(US|U\\.? ?S\\.?|UNITED STATES)\\s+(HOUSE|REP)|REPRESENTATIVE IN (THE )?CONGRESS|CONGRESS(IONAL)? DIST|U\\.? ?S\\.? CONGRESS|\\bUSREP|US HOUSE OF REP", u) & !grepl("SENAT", u), "US HOUSE",
  fifelse(grepl("STATE SENAT|SENATOR,? DISTRICT|STATE SEN\\b|SENATE DISTRICT|^SENATOR\\b|\\bSTATE SENATE\\b|MNSEN", u) & !grepl("U\\.? ?S\\.? SENAT|UNITED STATES SENAT|US SENAT", u), "STATE SENATE",
  fifelse(grepl("STATE REP|STATE HOUSE|HOUSE OF REPRESENTATIVES|ASSEMBLY|HOUSE OF DELEGATES|REPRESENTATIVE,? DISTRICT|GENERAL ASSEMBLY|MNLEG|STATE LEGISLAT|^REPRESENTATIVE\\b", u) & !grepl("U\\.? ?S\\.? |UNITED STATES|CONGRESS", u), "STATE HOUSE", NA_character_)))
}
dist_from_contest <- function(x) {
  u <- toupper(x)
  d <- str_match(u, "DIST(?:RICT)?\\.?\\s*(?:NO\\.?\\s*|#\\s*)?0*(\\d+\\s?[AB]?)\\b")[, 2]
  d2 <- str_match(u, "\\b0*(\\d+)(?:ST|ND|RD|TH)\\b")[, 2]
  d3 <- str_match(u, "(\\d+\\s?[AB]?)\\s*$")[, 2]
  dist_int(gsub(" ", "", fcoalesce(d, d2, d3)))
}
party_from_text <- function(p, cand = NULL) {
  u <- toupper(trimws(fcoalesce(as.character(p), "")))
  out <- fifelse(grepl("^(REP|R|GOP|REPUBLICAN)\\b|^REPUBLICAN", u), "REPUBLICAN",
         fifelse(grepl("^(DEM|D|DFL|DEMOCRAT|DEMOCRATIC)\\b|^DEMOCRAT|FARMER", u), "DEMOCRAT", "OTHER"))
  if (!is.null(cand)) {
    cu <- toupper(cand)
    out[out == "OTHER" & grepl("\\((R|REP|GOP)\\)|^(REP|R) |\\b(REP|REPUBLICAN)$", cu)] <- "REPUBLICAN"
    out[out == "OTHER" & grepl("\\((D|DEM|DFL)\\)|^(DEM|D|DFL) |\\b(DEM|DEMOCRAT|DEMOCRATIC|DFL)$", cu)] <- "DEMOCRAT"
  }
  out
}
strip_party_from_name <- function(x) trimws(gsub("^(REP|DEM|DFL|LIB|GRN|IND|CON|UNC|NON|WFP|ALL|NPA|NOP|WOR|GOP|R|D|L|G|I)\\s+|\\s*\\((R|D|L|G|I|REP|DEM|DFL|LIB|GRN|IND|CON|WFP|NP|NPA)\\)\\s*$|\\s*-\\s*(REP|DEM|DFL|LIB|GRN|IND|REPUBLICAN|DEMOCRAT|DEMOCRATIC)\\s*$", "", x, ignore.case = TRUE))
drop_noncandidate_contests <- function(d, st = NA_character_) {
  # legislative or US House contests dropped by the A4 test are logged (the other words drop local offices and measures)
  u <- toupper(d$contest)
  a4 <- grepl(A4_RE, u) & !is.na(office_from_contest(d$contest))
  log_dropped(st, d$contest[a4], "A4: unexpired term or special election")
  d[!grepl(NONCAND_CONTEST_RE, u)]
}
finish_canon <- function(d, st_) {
  # d: office, dist, candidate, party, votes (+ optional contest, county, precincts_total, precincts_reporting); st_ the state
  d <- copy(d)[, st := st_]
  d[, candidate := clean_name(candidate)]   # W17: every 2026 reader passes through here (or score_outcome)
  d <- d[!is.na(office) & !is.na(dist) & !is.na(candidate) & trimws(candidate) != ""]
  d <- d[!grepl(PSEUDO_RE, toupper(candidate))]
  d[, votes := fcoalesce(as.numeric(gsub("[^0-9.]", "", as.character(votes))), 0)]
  d[, party := fifelse(party %in% c("DEMOCRAT","REPUBLICAN"), party, "OTHER")]
  keep <- intersect(c("precincts_total","precincts_reporting"), names(d))
  out <- d[, c(list(votes = sum(votes)), if (length(keep)) lapply(.SD, function(z) suppressWarnings(max(as.numeric(z), na.rm = TRUE))) else NULL), by = .(st, office, dist, candidate, party), .SDcols = keep]
  out[]
}
# -- North Carolina (D11, the D12 layout; county commissioner contests keep their contest name as the key) --
read_nc_2026 <- function(zip = file.path(CACHE, "nc_results_pct_20261103.zip")) {
  d <- read_nc_official(zip)
  d <- d[!grepl("Write-In", candidate)]
  d[, office := fifelse(grepl("^NC HOUSE OF REPRESENTATIVES", contest), "STATE HOUSE",
               fifelse(grepl("^NC STATE SENATE", contest), "STATE SENATE",
               fifelse(grepl("^US HOUSE OF REPRESENTATIVES", contest), "US HOUSE",
               fifelse(grepl("COUNTY BOARD OF COMMISSIONERS", contest), "COUNTY COMMISSIONER", NA_character_))))]
  d <- d[!is.na(office)]
  log_dropped("NC", d[grepl(A4_RE, toupper(contest))]$contest, "A4: unexpired term or special election")
  d <- d[!grepl(A4_RE, toupper(contest))]   # A4 rule, applied to every state
  d[, dist := fifelse(office == "COUNTY COMMISSIONER", NA_integer_, dist_int(str_extract(contest, "DISTRICT \\d+")))]
  d[office != "COUNTY COMMISSIONER", contest := NA_character_]   # the contest name is the key of county commissioner contests only
  d[, st := "NC"]
  d[, .(votes = sum(votes)), by = .(st, office, dist, contest, candidate, party)]
}
nc_zip_is_placeholder <- function(zip) {
  # the NCSBE posts the zip before polls open with every vote at zero (636,927 bytes on 2026-10-05); it is not scored
  if (!file.exists(zip)) return(TRUE)
  d <- tryCatch(read_nc_official(zip), error = function(e) NULL)
  if (is.null(d)) return(TRUE)
  sum(d[grepl("^NC (HOUSE OF REPRESENTATIVES|STATE SENATE)", contest)]$votes, na.rm = TRUE) == 0
}
# -- Minnesota (D19 layout): one row per precinct; columns per office and PARTY (USREPR, USREPDFL, MNSENR, MNSENDFL,
#    MNLEGR, MNLEGDFL; WI write-in and TOTAL columns dropped). The spreadsheet carries no candidate names, so the
#    canonical candidate is the party label: the unit is scored by the incumbent party (open-seat rule) and has no
#    incumbent vote share unless the operator supplies a candidate-level canonical file (uploads/D19/results_2026.csv).
read_mn_xlsx <- function(path) {
  x <- as.data.table(read_excel(path, sheet = "Precinct-Results"))
  cols <- names(x)
  dist_cols <- intersect(c("CONGDIST","MNSENDIST","MNLEGDIST"), cols)
  cand_cols <- cols[grepl("^(USREP|MNSEN|MNLEG)", toupper(cols)) & !toupper(cols) %in% c("CONGDIST","MNSENDIST","MNLEGDIST") & !grepl("TOTAL$|WI$", toupper(cols))]
  long <- melt(x[, c(dist_cols, cand_cols), with = FALSE], id.vars = dist_cols, variable.name = "col", value.name = "votes")
  long[, votes := as.numeric(votes)]
  long[, col := as.character(col)]
  long[, office := fifelse(grepl("^USREP", toupper(col)), "US HOUSE", fifelse(grepl("^MNSEN", toupper(col)), "STATE SENATE", "STATE HOUSE"))]
  long[, dist := fifelse(office == "US HOUSE", dist_int(CONGDIST), fifelse(office == "STATE SENATE", dist_int(MNSENDIST), dist_int(MNLEGDIST)))]
  long[, party := fifelse(grepl("DFL$", toupper(col)), "DEMOCRAT", fifelse(grepl("R$", toupper(col)), "REPUBLICAN", "OTHER"))]
  long[, candidate := paste0(party, " candidate (", col, "; D19 party totals, no candidate name)")]
  long[, st := "MN"]
  long[!is.na(dist), .(votes = sum(votes, na.rm = TRUE)), by = .(st, office, dist, candidate, party)]
}
# -- Minnesota (D24, stage 2b): the SOS election results media files (semicolon-delimited, no header; the layout
#    published with the files: state; county id; precinct id; office id; office name; district; candidate id;
#    candidate name; suffix; incumbent code; party; precincts reporting; total precincts; votes; percent; total votes
#    for the office). Candidate-level, so MN SD-58 gets its incumbent vote share (unlike the D19 precinct spreadsheet).
read_mn_media <- function(files) {
  parts <- lapply(files, function(f) { x <- fread(f, sep = ";", header = FALSE, colClasses = "character", fill = TRUE, encoding = "Latin-1"); x[, src := basename(f)]; x })   # the files carry Latin-1 accents
  x <- rbindlist(parts, fill = TRUE)
  if (ncol(x) < 17) return(NULL)
  setnames(x, 1:16, c("state","county_id","precinct_id","office_id","contest","district","cand_id","candidate","suffix","incumbent_code","party_raw","precincts_reporting","precincts_total","votes","pct","office_total"))
  log_dropped("MN", x[grepl(A4_RE, toupper(contest))]$contest, "A4: unexpired term or special election")
  x <- x[!grepl(A4_RE, toupper(contest))]
  x[, office := office_from_contest(contest)]
  x[, dist := dist_int(district)]
  x[, party := party_from_text(party_raw)]
  finish_canon(x[!is.na(office), .(office, dist, candidate, party, votes, precincts_total, precincts_reporting)], "MN")
}
# -- Alabama (D20 layout): per-county xls, rows contest x candidate, columns precincts; parties DEM, REP --
read_al_zip <- function(zip) {
  d <- file.path(DERIVED, sub("\\.zip$", "", basename(zip))); if (!dir.exists(d)) unzip(zip, exdir = d)
  out <- list()
  for (f in list.files(d, pattern = "\\.xlsx?$", full.names = TRUE, recursive = TRUE)) {
    x <- suppressMessages(as.data.table(read_excel(f, col_names = FALSE)))
    setnames(x, c("contest","party_raw","candidate", paste0("p", seq_len(ncol(x) - 3))))
    x <- x[-1][grepl("^(STATE SENATOR|STATE REPRESENTATIVE|UNITED STATES REPRESENTATIVE|U\\.S\\. REPRESENTATIVE)", toupper(contest))]
    log_dropped("AL", x[grepl(A4_RE, toupper(contest))]$contest, "A4: unexpired term or special election")
    x <- x[!grepl(A4_RE, toupper(contest))]
    if (!nrow(x)) next
    x[, votes := rowSums(sapply(.SD, function(z) suppressWarnings(as.numeric(z))), na.rm = TRUE), .SDcols = patterns("^p")]
    x[, office := fifelse(grepl("STATE SENATOR", toupper(contest)), "STATE SENATE", fifelse(grepl("^STATE REPRESENTATIVE", toupper(contest)), "STATE HOUSE", "US HOUSE"))]
    x[, dist := dist_from_contest(contest)]
    x[, party := party_from_text(party_raw)]
    out[[f]] <- x[, .(st = "AL", office, dist, candidate, party, votes)]
  }
  if (!length(out)) return(NULL)
  finish_canon(rbindlist(out), "AL")
}
# -- Clarity/Scytl "Summary CSV" export (reports/summary.zip -> summary.csv): line number, contest name, choice name,
#    party name, total votes, percent of votes, registered voters, ballots cast, num Precinct total, num Precinct rptg
read_clarity_summary <- function(path, st) {
  f <- path
  if (grepl("\\.zip$", path)) { d <- file.path(DERIVED, paste0("clarity_", st, "_", sub("\\.zip$", "", basename(path)))); unzip(path, exdir = d, overwrite = TRUE); f <- list.files(d, pattern = "summary\\.csv$", full.names = TRUE, recursive = TRUE)[1] }
  x <- fread(f)
  setnames(x, tolower(trimws(names(x))))
  if (!all(c("contest name","choice name","total votes") %in% names(x))) return(NULL)
  x[, contest := `contest name`]
  x <- drop_noncandidate_contests(x, st)
  x[, office := office_from_contest(contest)][, dist := dist_from_contest(sub("\\(Vote For.*", "", contest))]
  x[, party := party_from_text(if ("party name" %in% names(x)) `party name` else NA, `choice name`)]
  x[, candidate := strip_party_from_name(`choice name`)]
  x[, votes := `total votes`]
  # the reporting-unit columns are "num Precinct total/rptg" (SC 2024, D23), "num County total/rptg" (SC 2026) or "num Area total/rptg" (IA 2026)
  pt <- find_col(names(x), c("num precinct total","num county total","num area total")); pr <- find_col(names(x), c("num precinct rptg","num county rptg","num area rptg"))
  if (!is.na(pt) && !is.na(pr)) x[, `:=`(precincts_total = get(pt), precincts_reporting = get(pr))]
  finish_canon(x[!is.na(office)], st)
}
# -- Generic tabular export: finds the contest, candidate, party, votes (and district, county, precinct) columns by
#    name in a csv, txt, xls or xlsx (every sheet; the header row is the first row holding the key words) --
GEN_COLS <- list(
  contest   = c("contest name","contest","contest title","race","race name","office name","office","office/contest","contestname","ballot item","officename","office title"),
  district  = c("district","district name","dist","district number","districtname","contest district"),
  candidate = c("choice name","candidate name","candidate","choice","name","candidatename","candidate/choice","ballot name","full name"),
  party     = c("party name","party","party code","partyname","candidate party","party abbreviation","party abbr"),
  votes     = c("total votes","votes","vote total","votes total","total","vote count","count","total vote","candidate votes","totalvotes","numvotes","election day + early + absentee"),
  county    = c("county name","county","countyname","jurisdiction"),
  prec_tot  = c("num precinct total","precincts total","total precincts","precincts"),
  prec_rpt  = c("num precinct rptg","precincts reporting","precincts reported","reporting precincts"))
find_col <- function(nms, keys) { n <- tolower(trimws(nms)); for (k in keys) { i <- which(n == k); if (length(i)) return(nms[i[1]]) }; NA_character_ }
canon_from_table <- function(x, st, src = "") {
  x <- as.data.table(x)
  # header row detection: the first row that holds a candidate-like and a votes-like key word
  if (!any(!is.na(sapply(GEN_COLS$candidate, function(k) find_col(names(x), k))))) {
    for (r in seq_len(min(nrow(x), 15))) {
      hdr <- tolower(trimws(as.character(unlist(x[r]))))
      if (any(hdr %in% GEN_COLS$candidate) && any(hdr %in% GEN_COLS$votes)) { nm <- as.character(unlist(x[r])); nm[is.na(nm) | nm == ""] <- paste0("col", seq_along(nm))[is.na(nm) | nm == ""]; x <- x[-(1:r)]; setnames(x, make.unique(nm)); break }
    }
  }
  cc <- lapply(GEN_COLS, function(k) find_col(names(x), k))
  if (is.na(cc$candidate) || is.na(cc$votes) || (is.na(cc$contest) && is.na(cc$district))) return(NULL)
  d <- data.table(contest = if (!is.na(cc$contest)) as.character(x[[cc$contest]]) else NA_character_,
                  district_col = if (!is.na(cc$district)) as.character(x[[cc$district]]) else NA_character_,
                  candidate = as.character(x[[cc$candidate]]), party_raw = if (!is.na(cc$party)) as.character(x[[cc$party]]) else NA_character_,
                  votes = x[[cc$votes]])
  if (!is.na(cc$prec_tot)) d[, precincts_total := x[[cc$prec_tot]]]
  if (!is.na(cc$prec_rpt)) d[, precincts_reporting := x[[cc$prec_rpt]]]
  d[is.na(contest), contest := district_col]
  d <- drop_noncandidate_contests(d, st)
  d[, office := office_from_contest(contest)]
  d[is.na(office) & !is.na(district_col), office := office_from_contest(district_col)]
  d[, dist := dist_from_contest(sub("\\(Vote For.*", "", contest))]
  d[is.na(dist) & !is.na(district_col), dist := dist_from_contest(district_col)]
  d[, party := party_from_text(party_raw, candidate)]
  d[, candidate := strip_party_from_name(candidate)]
  if (!nrow(d[!is.na(office)])) return(NULL)
  finish_canon(d[!is.na(office)], st)
}
read_any_table <- function(f) {
  ext <- tolower(tools::file_ext(f))
  if (ext %in% c("csv","txt","tsv")) return(list(fread(f, header = TRUE, fill = TRUE, colClasses = "character", encoding = "UTF-8", strip.white = TRUE)))
  if (ext %in% c("xlsx","xls")) return(lapply(excel_sheets(f), function(s) suppressMessages(read_excel(f, sheet = s, col_names = FALSE, col_types = "text"))))
  NULL
}
# -- per-state converters for the operator's uploads (one function per state; each returns canonical rows or NULL).
#    Every state tries, in order: a canonical results_2026.csv; a Clarity summary export; the generic tabular
#    converter over every csv, txt, xls or xlsx (every sheet) and inside zips. The state wrappers add the rules the
#    reviewer fixed: Texas never takes the SD-22 special election (A4); a surname variant is a NOTES.md item, never
#    a rule. A state whose layout defeats every converter is reported as "file present, not converted" and excluded.
convert_upload_file <- function(f, st) {
  ext <- tolower(tools::file_ext(f))
  if (basename(f) == "results_2026.csv") { d <- fread(f); return(finish_canon(d[, .(st = toupper(state), office = toupper(office), dist = dist_int(district), candidate = as.character(candidate), party = toupper(as.character(party)), votes = as.numeric(votes))], st)) }
  if (ext == "zip") { dd <- file.path(DERIVED, paste0("upload_", st, "_", sub("\\.zip$", "", basename(f)))); unzip(f, exdir = dd, overwrite = TRUE)
    parts <- lapply(list.files(dd, full.names = TRUE, recursive = TRUE), convert_upload_file, st = st); parts <- parts[!sapply(parts, is.null)]; return(if (length(parts)) rbindlist(parts, fill = TRUE) else NULL) }
  if (grepl("summary\\.csv$", basename(f))) { r <- read_clarity_summary(f, st); if (!is.null(r)) return(r) }
  tabs <- read_any_table(f); if (is.null(tabs)) return(NULL)
  parts <- lapply(tabs, canon_from_table, st = st, src = f); parts <- parts[!sapply(parts, is.null)]
  if (length(parts)) rbindlist(parts, fill = TRUE) else NULL
}
# =================================================================================================
# 8c. Stage 2d (dispatch 19, 2026-11-04, path (b)): converters for the operator's browser downloads, one per state, from
#     the official layout to the canonical layout. Each reads the file exactly as the official site served it (the
#     dispatcher copied it from the operator's drop with its SHA-256 checked) and attaches the reporting status the file
#     shows: attr "state_status" (text; reporting and total = the state-level reporting units of step 1, W20), attr
#     "contest_status" (one row per contest: units_reporting, units_total, complete, text; the diagnostic variant) and,
#     where the file gives them, the contest-level precincts columns. Parsing an operator-saved page or data file is
#     reading an operator file: no web request is made here. No rule of the frozen specification changes.
# =================================================================================================
with_status <- function(d, text, reporting = NA_real_, total = NA_real_, contest_status = NULL, files = NULL) {
  attr(d, "state_status") <- list(text = text, reporting = reporting, total = total); attr(d, "contest_status") <- contest_status
  if (!is.null(files)) attr(d, "files") <- files; d
}
html_unescape <- function(x) { x <- gsub("&quot;", "\"", x, fixed = TRUE); x <- gsub("&#39;|&apos;", "'", x); x <- gsub("&lt;", "<", x, fixed = TRUE); x <- gsub("&gt;", ">", x, fixed = TRUE); x <- gsub("&nbsp;", " ", x, fixed = TRUE); x <- gsub("\u00a0", " ", x, fixed = TRUE, useBytes = TRUE); gsub("&amp;", "&", x, fixed = TRUE) }
of_pair <- function(x) { m <- str_match(fcoalesce(x, ""), "([0-9][0-9,]*) of ([0-9][0-9,]*)"); c(as.numeric(gsub(",", "", m[1, 2])), as.numeric(gsub(",", "", m[1, 3]))) }
# -- Texas (N02): the data file the Civix ENR page loads (election 53815, version 113): base64-encoded JSON sections;
#    "Districted" holds every district office race (Races[].N, Candidates[].N with "(I)" for the incumbent, P party code,
#    V votes; T race total), "Home" the reporting widgets (counties CR of CT, precincts PR of PT, polling locations PLR
#    of PLT, LastUpdatedTime). State legislature only (Texas US House seats are on new lines and out of the universe).
#    Party codes: REP, DEM, L, G, I, W (write-in; dropped as in the Indiana feed, so the denominator is the named
#    candidates as in the MEDSL baselines). The SD-22 unexpired-term special is a separate ENR election and is not in the
#    file; the A4 filter would drop it in any case. The file gives no contest-level reporting status.
read_tx_2026_json <- function(f) {
  j <- read_feed_json(f); if (is.null(j)) return(NULL)
  dec <- function(k) if (is.null(j[[k]])) NULL else tryCatch(fromJSON(rawToChar(jsonlite::base64_dec(j[[k]])), simplifyVector = FALSE), error = function(e) NULL)
  D <- dec("Districted"); H <- dec("Home"); if (is.null(D)) return(NULL)
  rows <- rbindlist(lapply(D$Races, function(r) { cs <- r$Candidates; if (!length(cs)) return(NULL)
    data.table(contest = nz(r$N, ""), candidate = vapply(cs, function(z) nz(z$N, ""), ""), party_raw = vapply(cs, function(z) nz(z$P, ""), ""), votes = vapply(cs, function(z) nzn(z$V, 0), 0)) }))
  rows <- rows[grepl("^STATE (REPRESENTATIVE|SENATOR)", toupper(contest))]
  rows <- drop_noncandidate_contests(rows, "TX")
  n_wi <- sum(rows$party_raw == "W"); rows <- rows[party_raw != "W"]
  rows[, office := fifelse(grepl("^STATE SENATOR", toupper(contest)), "STATE SENATE", "STATE HOUSE")]
  rows[, dist := dist_from_contest(contest)]
  rows[, party := party_from_text(party_raw)]
  rows[, candidate := trimws(gsub("\\s*\\(I\\)\\s*$", "", candidate))]
  out <- finish_canon(rows[!is.na(dist), .(office, dist, candidate, party, votes)], "TX")
  cr <- nzn(H$CountiesReporting$CR); ct <- nzn(H$CountiesReporting$CT); pr <- nzn(H$PrecinctsReporting$PR); pt <- nzn(H$PrecinctsReporting$PT); plr <- nzn(H$PollingReporting$PLR); plt <- nzn(H$PollingReporting$PLT)
  txt <- sprintf("UNOFFICIAL RESULTS; counties reporting %s of %s; polling locations reporting %s of %s; precincts widget %s of %s; last updated %s (file Home section; data version %s); %d write-in rows (party code W) dropped", cr, ct, plr, plt, pr, pt, nz(H$LastUpdatedTime), nz(j$Version), n_wi)
  cst <- unique(out[, .(st, office, dist)])[, `:=`(units_reporting = NA_real_, units_total = NA_real_, complete = cr >= ct, text = sprintf("no contest-level status in the file; state: %s of %s counties reporting, %s of %s polling locations", cr, ct, plr, plt))]
  with_status(out, txt, plr, plt, cst, f)
}
# -- Arizona (N05): the Enhanced Voting "Media Export" JSON (results.ballotItems[]: name, voteFor, ballotOptions[] with
#    name, politicalParty, voteCount; localResults[] one per county with the same items and precinctsParticipating /
#    precinctsReporting, and reportingStatuses per ballot group). Statewide totals from results.ballotItems; the
#    contest's precincts from the county items; write-in lines ("Unassigned Write-in", "Unofficial Write-in") are
#    pseudo-candidates. Two-member house districts: voteFor 2 (score_outcome, n_win).
read_az_2026_export <- function(f) {
  d <- read_feed_json(f); if (is.null(d) || is.null(d$results)) return(NULL)
  keep <- function(n) grepl("^(State Senator|State Representative|U\\.S\\. Representative in Congress)", n)
  rows <- rbindlist(lapply(d$results$ballotItems, function(it) { if (!keep(nz(it$name, ""))) return(NULL); ops <- it$ballotOptions; if (!length(ops)) return(NULL)
    data.table(contest = it$name, candidate = vapply(ops, function(o) nz(o$name, ""), ""), party_raw = vapply(ops, function(o) nz(o$politicalParty, ""), ""), votes = vapply(ops, function(o) nzn(o$voteCount, 0), 0)) }))
  if (!nrow(rows)) return(NULL)
  rows <- drop_noncandidate_contests(rows, "AZ")
  rows[, office := fifelse(grepl("^U\\.S\\.", contest), "US HOUSE", fifelse(grepl("^State Senator", contest), "STATE SENATE", "STATE HOUSE"))]
  rows[, dist := dist_from_contest(contest)]
  rows[, party := party_from_text(party_raw)]
  cs <- rbindlist(lapply(d$localResults, function(cy) rbindlist(lapply(cy$ballotItems, function(it) if (keep(nz(it$name, ""))) data.table(county = nz(cy$name), contest = it$name, pp = nzn(it$precinctsParticipating), pr = nzn(it$precinctsReporting)) else NULL))))
  cst <- cs[, .(units_reporting = sum(pr, na.rm = TRUE), units_total = sum(pp, na.rm = TRUE), text = paste0("precincts reporting ", sum(pr, na.rm = TRUE), " of ", sum(pp, na.rm = TRUE), " (", paste0(sub(" County$", "", county), " ", pr, " of ", pp, collapse = "; "), ")")), by = contest]
  cst[, complete := units_reporting >= units_total]
  rows <- merge(rows, cst[, .(contest, precincts_total = units_total, precincts_reporting = units_reporting)], by = "contest", all.x = TRUE)
  out <- finish_canon(rows[!is.na(dist), .(office, dist, candidate, party, votes, precincts_total, precincts_reporting)], "AZ")
  cst <- merge(cst, unique(rows[!is.na(dist), .(contest, st = "AZ", office, dist)]), by = "contest")[, .(st, office, dist, units_reporting, units_total, complete, text)]
  grp <- rbindlist(lapply(d$localResults, function(cy) data.table(county = nz(cy$name), ed = { s <- Filter(function(z) identical(z$groupName, "Election Day"), cy$reportingStatuses); if (length(s)) nz(s[[1]]$status) else NA_character_ })))
  ed_done <- sum(grp$ed %in% c("Election Night Complete", "Fully Reported"))
  txt <- sprintf("UNOFFICIAL; export createdAt %s; precincts reporting %d of %d over the legislative and US House contests (sum of the county items); Election Day group complete in %d of %d counties (%s); early, provisional and late-early groups partly reported in most counties", nz(d$createdAt), as.integer(sum(cst$units_reporting)), as.integer(sum(cst$units_total)), ed_done, nrow(grp), paste0(sub(" County$", "", grp$county), ": ", grp$ed, collapse = "; "))
  # revise round 2 (R9): the export's own reporting fields are the only status source (az_export_reporting_fields in numbers.csv)
  AZ_EXPORT <<- list(createdAt = nz(d$createdAt), has_fields = nrow(cs) > 0 && any(is.finite(cs$pp)) && length(grp$ed) > 0, counties = nrow(grp), ed_done = ed_done, reporting = sum(cst$units_reporting), total = sum(cst$units_total),
                     pima_zero = { p <- cs[grepl("^Pima", county)]; nrow(p) > 0 && all(p$pr == 0, na.rm = TRUE) })
  with_status(out, txt, sum(cst$units_reporting), sum(cst$units_total), cst, f)
}
AZ_EXPORT <- NULL
read_az_2026_upload <- function(files) {
  z <- files[grepl("\\.zip$", files, ignore.case = TRUE)]; js <- files[grepl("\\.json$", files, ignore.case = TRUE)]
  if (length(z)) { dd <- file.path(DERIVED, paste0("upload_AZ_", sub("\\.zip$", "", basename(z[1])))); unzip(z[1], exdir = dd, overwrite = TRUE); js <- c(list.files(dd, pattern = "\\.json$", full.names = TRUE, recursive = TRUE), js) }
  if (!length(js)) return(NULL)
  r <- read_az_2026_export(js[1]); if (!is.null(r)) attr(r, "files") <- files[1]
  r
}
# -- Alabama (D20, the ENR page's Export Data, a different layout from the D20 precinct zip): sheet AllResults with one
#    row per county, contest and candidate (County Code, County Name, Contest Title, Candidate Name, Votes, Party Code);
#    sheet Statistics with Total Precincts and Precincts Reported per county. County rows are summed per contest; a
#    contest's precincts are those of the counties that carry its rows. "Write-In" rows are pseudo-candidates.
read_al_statewide_xlsx <- function(f) {
  sh <- excel_sheets(f); if (!"AllResults" %in% sh) return(NULL)
  x <- suppressMessages(as.data.table(read_excel(f, sheet = "AllResults", col_types = "text"))); setnames(x, tolower(trimws(names(x))))
  need <- c("county code", "county name", "contest title", "candidate name", "votes", "party code"); if (!all(need %in% names(x))) return(NULL)
  x[, contest := `contest title`]
  x <- x[grepl("^STATE (SENATOR|REPRESENTATIVE)", toupper(contest))]
  x <- drop_noncandidate_contests(x, "AL")
  x[, office := fifelse(grepl("^STATE SENATOR", toupper(contest)), "STATE SENATE", "STATE HOUSE")]
  x[, dist := dist_from_contest(contest)][, party := party_from_text(`party code`)][, candidate := `candidate name`][, votes := as.numeric(votes)]
  s <- if ("Statistics" %in% sh) suppressMessages(as.data.table(read_excel(f, sheet = "Statistics", col_types = "text"))) else NULL
  cst <- NULL; txt <- "Unofficial (ENR Export Data); the file's Statistics sheet is absent"; rep_ <- NA_real_; tot_ <- NA_real_
  if (!is.null(s)) { setnames(s, tolower(trimws(names(s))))
    if (all(c("county code", "total precincts", "precincts reported") %in% names(s))) {
      s <- s[, .(`county code`, tot = as.numeric(`total precincts`), rep = as.numeric(`precincts reported`))]
      cc <- merge(unique(x[, .(office, dist, `county code`, `county name`)]), s, by = "county code")
      cst <- cc[, .(units_reporting = sum(rep), units_total = sum(tot), text = paste0("precincts reported ", sum(rep), " of ", sum(tot), " in its counties (", paste0(`county name`, " ", rep, " of ", tot, collapse = "; "), ")")), by = .(office, dist)][, `:=`(st = "AL", complete = units_reporting >= units_total)]
      rep_ <- sum(s$rep); tot_ <- sum(s$tot)
      txt <- sprintf("Unofficial (ENR Export Data); precincts reported %d of %d over %d counties (Statistics sheet)", as.integer(rep_), as.integer(tot_), nrow(s))
      x <- merge(x, cst[, .(office, dist, precincts_total = units_total, precincts_reporting = units_reporting)], by = c("office", "dist"), all.x = TRUE)
    } }
  cols <- intersect(c("office", "dist", "candidate", "party", "votes", "precincts_total", "precincts_reporting"), names(x))
  out <- finish_canon(x[!is.na(dist), cols, with = FALSE], "AL")
  with_status(out, txt, rep_, tot_, if (is.null(cst)) NULL else cst[, .(st, office, dist, units_reporting, units_total, complete, text)], f)
}
# -- Ohio (N06): the liveresults "All Results" workbook; sheet General Assembly has one column per candidate: row 1 the
#    contest ("State Senator - District 01", "State Representative - District 44"; merged across the contest's columns),
#    row 2 the candidate with the party in parentheses ("(R)", "(D)", "(L)"; the "(WI)" write-in columns are dropped, as
#    the specification drops write-ins; comment corrected in revise round 6 (D16, converter finding 2 of round 5): the
#    file does carry votes in such a column, House 89 holds 192), row 3 the statewide Total, rows 5 onward the
#    counties. Sheet Master carries the outstanding UOCAVA absentee and provisional ballots per county; the file has no
#    precinct field, so the state-level precinct count comes from the README.txt (outcomes_2026).
read_oh_xlsx <- function(f) {
  sh <- excel_sheets(f); if (!"General Assembly" %in% sh) return(NULL)
  x <- suppressMessages(as.data.table(read_excel(f, sheet = "General Assembly", col_names = FALSE, col_types = "text")))
  h1 <- as.character(unlist(x[1])); h2 <- as.character(unlist(x[2])); tot <- as.character(unlist(x[3]))
  if (!identical(trimws(x[[1]][3]), "Total")) return(NULL)
  cn <- h1; for (i in seq_along(cn)) if (is.na(cn[i]) && i > 1) cn[i] <- cn[i - 1]
  first <- which(trimws(h2) == "Outstanding Provisionals"); if (!length(first)) return(NULL)
  d <- data.table(col = seq_along(cn), contest = cn, candidate = h2, votes = tot)[col > first & !is.na(candidate)]
  d <- d[grepl("^State (Senator|Representative)", contest)]
  d <- drop_noncandidate_contests(d, "OH")
  n_wi <- sum(grepl("\\(WI\\)", d$candidate)); d <- d[!grepl("\\(WI\\)", candidate)]
  d[, office := fifelse(grepl("^State Senator", contest), "STATE SENATE", "STATE HOUSE")]
  d[, dist := dist_from_contest(contest)]
  d[, party := party_from_text(rep(NA_character_, .N), candidate)]   # the party is the "(R)", "(D)" suffix of the candidate column
  d[, candidate := strip_party_from_name(gsub("\\s+", " ", candidate))]
  cnty <- x[5:nrow(x)]; n_cty <- sum(!is.na(cnty[[1]]) & trimws(cnty[[1]]) != "")
  m <- if ("Master" %in% sh) suppressMessages(as.data.table(read_excel(f, sheet = "Master", col_names = FALSE, col_types = "text"))) else NULL
  out_u <- NA_real_; out_p <- NA_real_
  if (!is.null(m)) { mh <- as.character(unlist(m[2])); iu <- which(trimws(mh) == "Outstanding UOCAVA Absentees"); ip <- which(trimws(mh) == "Outstanding Provisionals"); if (length(iu)) out_u <- as.numeric(m[[iu]][3]); if (length(ip)) out_p <- as.numeric(m[[ip]][3]) }
  out <- finish_canon(d[!is.na(dist), .(office, dist, candidate, party, votes)], "OH")
  txt <- sprintf("Unofficial canvass workbook (%d county rows; no precinct field in the file); outstanding UOCAVA absentees %s and provisionals %s statewide (Master sheet); %d write-in (WI) columns dropped", n_cty, format(out_u, big.mark = ","), format(out_p, big.mark = ","), n_wi)
  cst <- unique(out[, .(st, office, dist)])[, `:=`(units_reporting = NA_real_, units_total = NA_real_, complete = NA, text = sprintf("no contest-level status in the file; state: Election Day precincts per README.txt; outstanding UOCAVA %s and provisional %s ballots statewide", format(out_u, big.mark = ","), format(out_p, big.mark = ",")))]
  with_status(out, txt, NA_real_, NA_real_, cst, f)
}
# -- Tennessee (N09/TN): the elections.tn.gov General Assembly results page as the browser displayed it; each race is a
#    chart block with data-race (the race name), data-candidates (a JSON list of name, party, votes), an indicator text
#    ("Final Unofficial Results") and a counties-completed line ("n of n Counties Completed").
read_tn_html <- function(files) {
  t <- paste(unlist(lapply(files, readLines, warn = FALSE, encoding = "UTF-8")), collapse = "\n")
  blocks <- strsplit(t, 'data-race="', fixed = TRUE)[[1]][-1]
  rows <- list(); cst <- list()
  for (b in blocks) {
    race <- sub('".*$', "", b); contest <- gsub("_", " ", race)
    cj <- str_match(b, 'data-candidates="([^"]*)"')[1, 2]; if (is.na(cj)) next
    cands <- tryCatch(fromJSON(html_unescape(cj), simplifyVector = FALSE), error = function(e) NULL)
    ind <- str_match(b, "unofficial-indicator-text[^>]*>\\s*([^<]+?)\\s*</div>")[1, 2]; cty <- str_match(b, "county-reporting-header-text\">\\s*([^<]+?)\\s*</div>")[1, 2]
    p <- of_pair(cty)
    cst[[race]] <- data.table(contest = contest, units_reporting = p[1], units_total = p[2], indicator = fcoalesce(ind, ""), text = paste0(fcoalesce(cty, "counties completed not shown"), "; ", fcoalesce(ind, "")))
    if (length(cands)) rows[[race]] <- data.table(contest = contest, candidate = vapply(cands, function(z) nz(z$name, ""), ""), party_raw = vapply(cands, function(z) nz(z$party, ""), ""), votes = vapply(cands, function(z) nzn(z$votes, 0), 0))
  }
  if (!length(rows)) return(NULL)
  rows <- rbindlist(rows); cst <- rbindlist(cst)
  rows <- drop_noncandidate_contests(rows, "TN")
  rows[, office := fifelse(grepl("SENATE DISTRICT", toupper(contest)), "STATE SENATE", fifelse(grepl("HOUSE OF REPRESENTATIVES DISTRICT", toupper(contest)), "STATE HOUSE", NA_character_))]
  rows[, dist := dist_from_contest(contest)][, party := party_from_text(party_raw)]
  rows <- merge(rows, cst[, .(contest, precincts_total = units_total, precincts_reporting = units_reporting)], by = "contest", all.x = TRUE)
  out <- finish_canon(rows[!is.na(office) & !is.na(dist), .(office, dist, candidate, party, votes, precincts_total, precincts_reporting)], "TN")
  cst <- merge(cst, unique(rows[!is.na(office) & !is.na(dist), .(contest, st = "TN", office, dist)]), by = "contest")[, complete := units_reporting >= units_total & grepl("Final", indicator)][, .(st, office, dist, units_reporting, units_total, complete, text)]
  n_final <- sum(grepl("Final Unofficial", cst$text))
  txt <- sprintf("page as displayed; %d of %d General Assembly races marked Final Unofficial Results; counties completed %d of %d summed over the races", n_final, nrow(cst), as.integer(sum(cst$units_reporting, na.rm = TRUE)), as.integer(sum(cst$units_total, na.rm = TRUE)))
  with_status(out, txt, sum(cst$units_reporting, na.rm = TRUE), sum(cst$units_total, na.rm = TRUE), cst, files)
}
# -- New York (N09/NY): the nyenr.elections.ny.gov results pages as displayed (one per contest type); each contest is a
#    table whose summary reads "Results for All Counties <n>th <Senate|Assembly|Congressional> District", with the header
#    "Election Districts Reporting: x of y" and one row per candidate (rowspan over the candidate's party lines; the
#    fusion lines sit on continuation rows) whose last cell is Votes (by Candidate). Blank, Void and Write-in rows are
#    pseudo-candidates. The candidate's party is the major party among the lines, else the first line.
read_ny_html <- function(files) {
  rows <- list(); cst <- list(); banner <- NA_character_; stamp <- NA_character_
  for (f in files) {
    h <- xml2::read_html(f)
    raw <- paste(readLines(f, warn = FALSE, encoding = "UTF-8"), collapse = " ")
    if (is.na(banner)) banner <- str_match(raw, "([^.<>]*Westchester County[^<]*)")[1, 2]
    if (is.na(stamp)) stamp <- str_match(raw, "([0-9]{1,2}/[0-9]{1,2}/[0-9]{4}\\s+[0-9]{1,2}:[0-9]{2}:[0-9]{2} [AP]M)")[1, 2]
    tabs <- xml2::xml_find_all(h, "//table[contains(@summary, 'Results for All Counties')]")
    for (tb in tabs) {
      contest <- trimws(sub("^Results for All Counties ", "", xml2::xml_attr(tb, "summary")))
      hd <- xml2::xml_text(xml2::xml_find_first(tb, ".//td[@class='resultsHeaderRight']")); p <- of_pair(hd)
      cst[[paste(f, contest)]] <- data.table(contest = contest, units_reporting = p[1], units_total = p[2], text = paste0("election districts reporting ", p[1], " of ", p[2]))
      cur <- NULL
      for (tr in xml2::xml_find_all(tb, ".//tr")) {
        cells <- xml2::xml_find_all(tr, "./td"); if (!length(cells)) next
        tx <- html_unescape(trimws(xml2::xml_text(cells))); rs <- xml2::xml_attr(cells[[1]], "rowspan")
        if (length(cells) == 8 && !is.na(rs)) { cur <- length(rows) + 1; rows[[cur]] <- data.table(contest = contest, candidate = tx[1], lines = tx[2], votes = tx[8]) }
        else if (length(cells) == 7 && !is.null(cur) && nzchar(tx[1]) && grepl("^[A-Z]{2,4}$", tx[1])) rows[[cur]][, lines := paste(lines, tx[1])]
      }
    }
  }
  if (!length(rows)) return(NULL)
  rows <- rbindlist(rows); cst <- rbindlist(cst)
  rows <- drop_noncandidate_contests(rows, "NY")
  rows[, office := fifelse(grepl("Senate District", contest), "STATE SENATE", fifelse(grepl("Assembly District", contest), "STATE HOUSE", fifelse(grepl("Congressional District", contest), "US HOUSE", NA_character_)))]
  rows[, dist := dist_from_contest(contest)]
  rows[, party := fifelse(grepl("\\bDEM\\b", lines), "DEMOCRAT", fifelse(grepl("\\bREP\\b", lines), "REPUBLICAN", "OTHER"))]
  rows <- merge(rows, cst[, .(contest, precincts_total = units_total, precincts_reporting = units_reporting)], by = "contest", all.x = TRUE)
  out <- finish_canon(rows[!is.na(office) & !is.na(dist), .(office, dist, candidate, party, votes, precincts_total, precincts_reporting)], "NY")
  cst <- merge(cst, unique(rows[!is.na(office) & !is.na(dist), .(contest, st = "NY", office, dist)]), by = "contest")[, complete := units_reporting >= units_total][, .(st, office, dist, units_reporting, units_total, complete, text)]
  txt <- sprintf("pages as displayed (timestamp %s); election districts reporting %d of %d summed over the %d contests (%d contests short); site banner: %s", fcoalesce(stamp, "not found"), as.integer(sum(cst$units_reporting, na.rm = TRUE)), as.integer(sum(cst$units_total, na.rm = TRUE)), nrow(cst), sum(!cst$complete, na.rm = TRUE), trimws(gsub("\\s+", " ", fcoalesce(banner, "none found"))))
  with_status(out, txt, sum(cst$units_reporting, na.rm = TRUE), sum(cst$units_total, na.rm = TRUE), cst, files)
}
# -- New Mexico (D40; revise round 1, 2026-11-06): the SOS results site's "All Results" CSV export (Media.csv): one row per
#    candidate with RaceID, RaceName ("State Representative", "United States Representative", "State Senator"), PartyCode
#    (DEM, REP, IND, ...), AreaNum ("DISTRICT 34"; blank for statewide contests), CandidateName, VoteFor, CandidateVotes and
#    PrecinctsReporting "x/y" (the precincts the site counts as fully reported over the contest's precincts; a partially
#    reported precinct is not counted). The state-level reporting units of step 1 are the statewide contests' pair (the
#    whole state's precincts); the contest-level pairs serve the diagnostic variant. Write-in rows are not present.
read_nm_2026_csv <- function(f) {
  x0 <- fread(f, colClasses = "character", fill = TRUE, encoding = "UTF-8", strip.white = TRUE)
  need <- c("RaceName", "PartyCode", "AreaNum", "CandidateName", "CandidateVotes", "PrecinctsReporting"); if (!all(need %in% names(x0))) return(NULL)
  pr0 <- str_match(x0$PrecinctsReporting, "^\\s*([0-9]+)\\s*/\\s*([0-9]+)"); x0[, `:=`(precincts_reporting = as.numeric(pr0[, 2]), precincts_total = as.numeric(pr0[, 3]))]
  x <- copy(x0)[, contest := trimws(paste(RaceName, AreaNum))]
  x <- x[grepl("^(STATE REPRESENTATIVE|STATE SENATOR|UNITED STATES REPRESENTATIVE)", toupper(RaceName))]
  x <- drop_noncandidate_contests(x, "NM")
  x[, office := fifelse(grepl("^UNITED STATES", toupper(RaceName)), "US HOUSE", fifelse(grepl("^STATE SENATOR", toupper(RaceName)), "STATE SENATE", "STATE HOUSE"))]
  x[, dist := dist_from_contest(AreaNum)][, party := party_from_text(PartyCode)][, candidate := CandidateName][, votes := as.numeric(CandidateVotes)]
  out <- finish_canon(x[!is.na(dist), .(office, dist, candidate, party, votes, precincts_total, precincts_reporting)], "NM")
  cst <- unique(x[!is.na(dist), .(st = "NM", office, dist, units_reporting = precincts_reporting, units_total = precincts_total)])[, `:=`(complete = units_reporting >= units_total, text = paste0("precincts fully reported ", units_reporting, " of ", units_total, " (PrecinctsReporting column of the export)"))]
  sw <- x0[trimws(AreaNum) == "" & is.finite(precincts_total)]; i <- if (nrow(sw)) which.max(sw$precincts_total) else NA_integer_
  rep_ <- if (is.na(i)) NA_real_ else sw$precincts_reporting[i]; tot_ <- if (is.na(i)) NA_real_ else sw$precincts_total[i]
  txt <- sprintf("Unofficial Results (the site's All Results CSV export, Media.csv); precincts fully reported %s of %s statewide (PrecinctsReporting of the statewide contests; partially reported precincts are not counted as reporting); legislative and US House contests with every precinct fully reported: %d of %d", format(rep_), format(tot_), sum(cst$complete, na.rm = TRUE), nrow(cst))
  with_status(out, txt, rep_, tot_, cst, f)
}
# =================================================================================================
# 8d. Revise round 2 (2026-11-06; substack/post/analysis_requests.md R7): New Jersey from the operator's county files in
#     substack/data/uploads/N09/NJ/ (DOWNLOAD_LOG_ROUND2.md; the Division of Elections posts no results before December).
#     Eleven Clarity "summary.zip" exports (Atlantic, Burlington, Cape May, Cumberland, Gloucester, Mercer, Monmouth,
#     Morris, Ocean, Somerset, Union), one LiveVoterTurnout summary CSV (Salem) and three county PDFs (Hunterdon, Sussex,
#     Warren; pdftools). Converters only; no rule of the frozen specification changes.
#     - New Jersey has no state legislative election in 2026, so every "House of Representatives" or "Congress" contest in a
#       county file is the US House; the US Senate rows are parsed for the spot check only and never enter the analysis.
#     - A district is summed over its counties and ENTERS ONLY WHEN EVERY COUNTY IT INTERSECTS IS PRESENT: the expected
#       counties are those of DCX (the TIGER county-coverage test of specification section 3, overlap at least 0.1 percent
#       of the district's area and 0.05 square km), which for NJ-2, NJ-3, NJ-4 and NJ-7 are exactly the operator's table
#       (6, 3, 2 and 6 counties). A district with a county missing (CD1, 5, 6, 8, 10, 11, 12 in these files) is dropped
#       and counted.
#     - A county whose contest name carries no district number (Cape May, Cumberland, Salem: "House of Representatives";
#       Hunterdon: "United States House of Representatives") lies in exactly one district in DCX and takes it.
#     - County rows of one candidate are merged on surname and first initial (Herb CONAWAY and Herbert Conaway, Jr.;
#       Thomas H. KEAN, JR. and Thomas H. Kean Jr; Jeff VAN DREW and JEFF VAN DREW); the party is the major party any
#       county row gives (the rule of specification section 3 for part-blank party fields); a party code prefixed to the
#       name (REP, DEM or the county's slogan code, as in "REP Jeff VAN DREW" or "NPC Ramon MORA, Jr.") is stripped when
#       it equals the row's party code or is one of the codes seen in the files. Write-In and Personal Choice rows are
#       pseudo-candidates and dropped; a named write-in (Burlington lists them with 0 to 2 votes) stays as OTHER.
#     - Reporting units, as each file counts them: the Clarity exports' "num District (or Area) rptg / total" per contest;
#       Salem's file header "Total Districts Reported 43" with no total stated (its per-contest Districts Reported field
#       reads 0 on every contest, Number Of Districts 59); the Hunterdon and Sussex PDFs' "Election Day Precincts
#       Reporting x of y" line (the PDFs' "Precincts Complete 0 of y" line is quoted beside it); the Warren PDF states no
#       reporting line. The state-level pair (step 1, W20 and W25) is the sum over the imported districts' county rows
#       that carry a finite pair; the district-level pair (the diagnostic) likewise per district, complete only when every
#       county is present, every county pair is finite and reporting equals total.
#     - The six-day mail-in window: the Monmouth banner quoted in the operator's log says mail-in ballots are accepted up to
#       six days after the polls close, so ballots may still arrive until 9 November 2026 (nj_mail_in_window_days).
#     - Spot check: for every county two contests (the House contest or contests of the file, else the US Senate), the
#       Republican and Democratic candidates' votes transcribed from the file as served (unzip and pdftotext, 2026-11-06)
#       are compared with the converter's county rows (nj_spotcheck_rows_n, nj_spotcheck_mismatches_n;
#       output/nj_2026_county_rows.csv holds every parsed row for the reviewer).
# =================================================================================================
NJ_COUNTY_FIPS <- c("Atlantic" = "34001", "Burlington" = "34005", "Cape May" = "34009", "Cumberland" = "34011", "Gloucester" = "34015", "Hunterdon" = "34019", "Mercer" = "34021", "Monmouth" = "34025", "Morris" = "34027", "Ocean" = "34029", "Salem" = "34033", "Somerset" = "34035", "Sussex" = "34037", "Union" = "34039", "Warren" = "34041")
NJ_PARTY_CODES <- c("REP", "DEM", "IND", "NON", "NPA", "NPB", "NPC", "NOC", "NM3", "SIG", "HSF", "ETC", "SWP", "GOP", "LIB", "GRN", "CON", "WFP")
NJ_PSEUDO_RE <- paste0(PSEUDO_RE, "|^PERSONAL( CHOICE)?$")
NJ_IMPORT_OPERATOR <- NULL   # revise round 5: the import of the operator's 15 files alone (the spot check's reference)
NJ_IMPORT <- NULL   # set by read_nj_2026_county_files: the county rows, the coverage table and the spot check, for the 2026 path
nj_county_of_file <- function(f) gsub("_", " ", str_match(basename(f), "^NJ_(.+?)_(summary|unofficial|countywide)")[, 2])
nj_office_of <- function(x) { u <- toupper(x)
  fifelse(grepl("SENAT", u) & grepl("\\bU\\.? ?S\\.?\\b|UNITED STATES", u), "US SENATE",
  fifelse(grepl("HOUSE OF REPRESENTATIVES|CONGRESS|\\bU\\.? ?S\\.? REPRESENTATIVE", u) & !grepl("SENAT|ASSEMBLY|FREEHOLDER|COMMISSIONER|COUNCIL", u), "US HOUSE", NA_character_)) }
nj_clean_cand <- function(x, party_raw) {
  x <- trimws(clean_name(x)); tok <- str_match(x, "^([A-Z0-9]{2,4})\\s+(\\S.*)$")
  strip <- !is.na(tok[, 1]) & (tok[, 2] %in% NJ_PARTY_CODES | tok[, 2] == toupper(trimws(fcoalesce(as.character(party_raw), ""))))
  x[strip] <- tok[strip, 3]; x
}
# the raw rows of one county file: county, contest, candidate_raw, party_raw, votes, units_total, units_reporting, status_text
read_nj_clarity_county <- function(zip, county) {
  d <- file.path(DERIVED, paste0("nj_", gsub(" ", "_", county))); unzip(zip, exdir = d, overwrite = TRUE)
  f <- list.files(d, pattern = "summary\\.csv$", full.names = TRUE, recursive = TRUE)[1]; if (is.na(f)) return(NULL)
  x <- fread(f, colClasses = "character", strip.white = TRUE); setnames(x, tolower(trimws(names(x))))
  if (!all(c("contest name", "choice name", "total votes") %in% names(x))) return(NULL)
  pt <- find_col(names(x), c("num district total", "num area total", "num precinct total", "num county total")); pr <- find_col(names(x), c("num district rptg", "num area rptg", "num precinct rptg", "num county rptg"))
  data.table(county = county, file = basename(zip), contest = x$`contest name`, candidate_raw = x$`choice name`, party_raw = if ("party name" %in% names(x)) x$`party name` else NA_character_,
             votes = as.numeric(gsub("[^0-9]", "", x$`total votes`)), units_total = if (is.na(pt)) NA_real_ else as.numeric(x[[pt]]), units_reporting = if (is.na(pr)) NA_real_ else as.numeric(x[[pr]]),
             status_text = sprintf("Clarity summary.csv; reporting units per contest from the columns %s / %s", pr, pt))
}
read_nj_lvt_csv <- function(f, county) {
  L <- readLines(f, warn = FALSE, encoding = "UTF-8"); L <- sub("^﻿", "", L); L[1] <- sub("^﻿", "", L[1])
  h <- grep("^\"?Contest Name", L)[1]; if (is.na(h)) return(NULL)
  tot <- str_match(L, "\"?Total Districts Reported\"?,\"?([0-9]+)")[, 2]; tot <- tot[!is.na(tot)][1]
  body <- L[(h + 1):length(L)]; body <- body[str_count(body, ",") >= 8]
  x <- fread(text = c(L[h], body), colClasses = "character", strip.white = TRUE); setnames(x, tolower(trimws(names(x))))
  if (!all(c("contest name", "candidate name", "total votes") %in% names(x))) return(NULL)
  nd <- suppressWarnings(as.numeric(x[["number of districts"]])); dr <- suppressWarnings(as.numeric(x[["districts reported"]]))
  data.table(county = county, file = basename(f), contest = x$`contest name`, candidate_raw = x$`candidate name`, party_raw = x$party, votes = as.numeric(gsub("[^0-9]", "", x$`total votes`)),
             units_total = NA_real_, units_reporting = as.numeric(tot),
             status_text = sprintf("LiveVoterTurnout summary CSV; file header: Total Districts Reported %s (no total stated in the file); the per-contest fields read Number Of Districts %s and Districts Reported %s on every contest", tot, paste(unique(nd), collapse = "/"), paste(unique(dr), collapse = "/")))
}
read_nj_pdf_county <- function(f, county) {
  txt <- unlist(strsplit(paste(pdftools::pdf_text(f), collapse = "\n"), "\n")); tt <- trimws(txt)
  nxt <- c(tt[-1], ""); nxt2 <- c(tt[-(1:2)], "", "")
  is_hdr <- !is.na(nj_office_of(tt)) & !grepl("^[A-Z]{2,4} ", tt) & (grepl("^Vote For", nxt) | grepl("^Vote For", nxt2))
  hdr <- which(is_hdr); any_hdr <- which((grepl("^Vote For", nxt) | grepl("^Vote For", nxt2)) & nchar(tt) > 3 & !grepl("^Vote For", tt))
  rows <- list()
  for (i in hdr) { end <- min(c(any_hdr[any_hdr > i] - 1, length(tt)))
    seg <- tt[(i + 1):end]; m <- str_match(seg, "^([A-Z]{2,4})\\s+(\\S.*?)\\s{2,}([0-9][0-9,]*)")
    ok <- !is.na(m[, 1]) & !grepl("WRITE-?IN|TOTAL", toupper(m[, 3]))
    if (any(ok)) rows[[length(rows) + 1]] <- data.table(contest = tt[i], candidate_raw = m[ok, 3], party_raw = m[ok, 2], votes = as.numeric(gsub(",", "", m[ok, 4]))) }
  if (!length(rows)) return(NULL)
  r <- rbindlist(rows)
  ed <- grep("^Election Day Precincts Reporting", tt, value = TRUE)[1]; pc <- grep("^Precincts Complete", tt, value = TRUE)[1]
  # W36 (review_analysis_v7.md finding 2 b; revise round 3, 2026-11-07): where the file states a "Precincts Complete" pair,
  # that pair is the reporting pair under step 1 (W20, W25), as at W33 partially reported precincts are not counted as
  # reporting; the "Election Day Precincts Reporting" line is the fallback. Hunterdon reads 0 of 117 and Sussex 0 of 119
  # on the operator's round 2 files, so NJ-7 and the state sum fall (nj_cd7_units_reporting, nj_state_units_reporting);
  # New Jersey was held out either way (Burlington, Ocean and Morris) and no flag changes.
  p <- of_pair(if (!is.na(pc)) pc else if (!is.na(ed)) ed else "")
  r[, `:=`(county = county, file = basename(f), units_total = p[2], units_reporting = p[1],
           status_text = if (!is.na(ed)) sprintf("county PDF (pdftools); %s; %s", gsub("\\s+", " ", ed), if (!is.na(pc)) gsub("\\s+", " ", pc) else "no Precincts Complete line") else "county PDF (pdftools); no precinct-reporting line in the file")]
  r[, .(county, file, contest, candidate_raw, party_raw, votes, units_total, units_reporting, status_text)]
}
# the spot check table: the Republican and Democratic candidates' votes of two contests per county, transcribed from each
# file as served (unzip and pdftotext on 2026-11-06); surname = last_name() of the candidate as printed
NJ_SPOTCHECK <- rbindlist(list(
  data.table(county = "Atlantic", office = "US HOUSE", dist = 2L, surname = c("DREW", "MULLOCK"), votes = c(39902, 51267)), data.table(county = "Atlantic", office = "US SENATE", dist = NA_integer_, surname = c("MURPHY", "BOOKER"), votes = c(38536, 51378)),
  data.table(county = "Burlington", office = "US HOUSE", dist = 3L, surname = c("MCGUIRE", "CONAWAY"), votes = c(51320, 103592)), data.table(county = "Burlington", office = "US HOUSE", dist = 1L, surname = c("GALDO", "NORCROSS"), votes = c(2343, 5732)),
  data.table(county = "Cape May", office = "US HOUSE", dist = 2L, surname = c("DREW", "MULLOCK"), votes = c(21805, 17856)), data.table(county = "Cape May", office = "US SENATE", dist = NA_integer_, surname = c("MURPHY", "BOOKER"), votes = c(20803, 17497)),
  data.table(county = "Cumberland", office = "US HOUSE", dist = 2L, surname = c("MULLOCK", "DREW"), votes = c(21307, 16282)), data.table(county = "Cumberland", office = "US SENATE", dist = NA_integer_, surname = c("BOOKER", "MURPHY"), votes = c(21496, 15671)),
  data.table(county = "Gloucester", office = "US HOUSE", dist = 2L, surname = c("MULLOCK", "DREW"), votes = c(17999, 15028)), data.table(county = "Gloucester", office = "US HOUSE", dist = 1L, surname = c("NORCROSS", "GALDO"), votes = c(49634, 30865)),
  data.table(county = "Hunterdon", office = "US HOUSE", dist = 7L, surname = c("KEAN", "BENNETT"), votes = c(27723, 33552)), data.table(county = "Hunterdon", office = "US SENATE", dist = NA_integer_, surname = c("MURPHY", "BOOKER"), votes = c(27774, 32258)),
  data.table(county = "Mercer", office = "US HOUSE", dist = 3L, surname = c("CONAWAY", "MCGUIRE"), votes = c(39991, 17025)), data.table(county = "Mercer", office = "US HOUSE", dist = 12L, surname = c("HAMAWY", "MELE"), votes = c(43718, 9603)),
  data.table(county = "Monmouth", office = "US HOUSE", dist = 3L, surname = c("CONAWAY", "MCGUIRE"), votes = c(29191, 29149)), data.table(county = "Monmouth", office = "US HOUSE", dist = 4L, surname = c("PEACE", "SMITH"), votes = c(45739, 50288)),
  data.table(county = "Morris", office = "US HOUSE", dist = 7L, surname = c("KEAN", "BENNETT"), votes = c(21780, 26709)), data.table(county = "Morris", office = "US HOUSE", dist = 11L, surname = c("HATHAWAY", "MEJIA"), votes = c(64577, 79926)),
  data.table(county = "Ocean", office = "US HOUSE", dist = 2L, surname = c("DREW", "MULLOCK"), votes = c(26265, 18935)), data.table(county = "Ocean", office = "US HOUSE", dist = 4L, surname = c("SMITH", "PEACE"), votes = c(106246, 62914)),
  data.table(county = "Salem", office = "US HOUSE", dist = 2L, surname = c("DREW", "MULLOCK"), votes = c(10765, 9933)), data.table(county = "Salem", office = "US SENATE", dist = NA_integer_, surname = c("MURPHY", "BOOKER"), votes = c(10661, 9880)),
  data.table(county = "Somerset", office = "US HOUSE", dist = 7L, surname = c("BENNETT", "KEAN"), votes = c(39968, 26802)), data.table(county = "Somerset", office = "US HOUSE", dist = 12L, surname = c("HAMAWY", "MELE"), votes = c(43459, 16307)),
  data.table(county = "Sussex", office = "US HOUSE", dist = 7L, surname = c("KEAN", "BENNETT"), votes = c(12175, 12140)), data.table(county = "Sussex", office = "US HOUSE", dist = 5L, surname = c("KIRRANE", "GOTTHEIMER"), votes = c(15351, 14443)),
  data.table(county = "Union", office = "US HOUSE", dist = 7L, surname = c("BENNETT", "KEAN"), votes = c(55640, 27078)), data.table(county = "Union", office = "US SENATE", dist = NA_integer_, surname = c("BOOKER", "MURPHY"), votes = c(124655, 45100)),
  data.table(county = "Warren", office = "US HOUSE", dist = 7L, surname = c("BENNETT", "KEAN"), votes = c(20339, 20310)), data.table(county = "Warren", office = "US SENATE", dist = NA_integer_, surname = c("MURPHY", "BOOKER"), votes = c(20239, 19624))))
read_nj_2026_county_files <- function(fs, origin = NULL) {
  # revise round 5 (R15): `origin` (county, origin, reason, version, fetched_utc) says, county by county, whether the file is
  # the code's fetch of 2026-11-10 (download_data.R, the block "ROUND 5") or the operator's file of 6 November; NULL when
  # only the operator's files are read (rounds 2 to 4). No rule changes: the same converters, the same coverage test, the
  # same reporting pairs (W20, W25, W36).
  fs <- fs[grepl("^NJ_", basename(fs)) & grepl("\\.(zip|csv|pdf)$", basename(fs), ignore.case = TRUE)]
  if (!length(fs)) return(NULL)
  parts <- list()
  for (f in fs) { cty <- nj_county_of_file(f); if (is.na(cty)) { cat("  NJ: file name without a county, skipped:", basename(f), "\n"); next }
    ext <- tolower(tools::file_ext(f))
    r <- tryCatch(if (ext == "zip") read_nj_clarity_county(f, cty) else if (ext == "pdf") read_nj_pdf_county(f, cty) else read_nj_lvt_csv(f, cty), error = function(e) { cat("  NJ", cty, "reader error:", conditionMessage(e), "\n"); NULL })
    if (is.null(r) || !nrow(r)) { cat("  NJ", cty, ": no rows read from", basename(f), "\n"); next }
    parts[[cty]] <- r }
  if (!length(parts)) return(NULL)
  A <- rbindlist(parts, fill = TRUE)
  A[, office := nj_office_of(contest)]; A <- A[!is.na(office)]
  A[, county_fips := NJ_COUNTY_FIPS[county]]
  A[, dist := fifelse(office == "US HOUSE", dist_from_contest(sub("\\(Vote For.*", "", contest)), NA_integer_)]
  # a House contest without a district number takes the county's only district (DCX)
  cd_by_cty <- DCX[st == "NJ" & chamber == "ushouse", .(dists = list(sort(unique(as.integer(dist))))), by = county_fips]
  one_cd <- cd_by_cty[lengths(dists) == 1, .(county_fips, only_dist = sapply(dists, `[`, 1))]
  A <- merge(A, one_cd, by = "county_fips", all.x = TRUE); A[office == "US HOUSE" & is.na(dist) & !is.na(only_dist), dist := only_dist]
  if (nrow(A[office == "US HOUSE" & is.na(dist)])) { cat("  NJ: House rows whose district cannot be read and whose county spans several districts (dropped):\n"); print(unique(A[office == "US HOUSE" & is.na(dist), .(county, contest)])) }
  A[, candidate := nj_clean_cand(candidate_raw, party_raw)]
  A <- A[!grepl(NJ_PSEUDO_RE, toupper(candidate)) & trimws(candidate) != ""]
  A[, party := party_from_text(party_raw, candidate)]
  A[, `:=`(surname = last_name(candidate), initial = substr(norm_name(candidate), 1, 1))]
  # the spot check against the files as served
  sc <- merge(NJ_SPOTCHECK, A[party %in% c("DEMOCRAT", "REPUBLICAN"), .(votes_read = sum(votes)), by = .(county, office, dist, surname)], by = c("county", "office", "dist", "surname"), all.x = TRUE)   # the major-party rows (a named write-in such as Burlington's "Not A. Norcross" carries no party)
  sc[, match := !is.na(votes_read) & votes_read == votes]
  if (is.null(origin)) { cat("NJ spot check (two contests per county, the operator's file of 6 November as served against the converter):", sum(sc$match), "of", nrow(sc), "match\n"); if (any(!sc$match)) print(sc[match == FALSE]) }   # round 5: the table was transcribed from the operator's files, so it is run on them alone
  # county coverage per House district (DCX): every county the district intersects must be present
  H <- A[office == "US HOUSE" & !is.na(dist)]
  exp_ <- DCX[st == "NJ" & chamber == "ushouse", .(dist = as.integer(dist), county_fips)][, .(expected = list(sort(unique(county_fips)))), by = dist]
  pres <- H[, .(present = list(sort(unique(county_fips)))), by = dist]
  cov <- merge(exp_, pres, by = "dist", all = TRUE)
  cov[, `:=`(n_expected = lengths(expected), n_present = sapply(seq_len(.N), function(i) length(intersect(expected[[i]], present[[i]]))), missing = sapply(seq_len(.N), function(i) { m <- setdiff(expected[[i]], present[[i]]); paste(fcoalesce(names(NJ_COUNTY_FIPS)[match(m, NJ_COUNTY_FIPS)], paste0("FIPS ", m)), collapse = "; ") }))]
  cov <- cov[!is.na(n_present) & n_present > 0]   # districts present in at least one file
  cov[, all_counties_present := n_expected == n_present]
  # reporting units per district (sum over its counties' House rows that carry a finite pair) and the diagnostic completeness
  cu <- unique(H[, .(dist, county, units_reporting, units_total)])
  cu[, finite := is.finite(units_reporting) & is.finite(units_total)]
  cs <- cu[, .(units_reporting = sum(units_reporting[finite]), units_total = sum(units_total[finite]), all_finite = all(finite), all_reporting = all(finite & units_reporting >= units_total),
               detail = paste0(county, " ", fifelse(finite, paste0(units_reporting, " of ", units_total), fifelse(is.finite(units_reporting), paste0(units_reporting, " reported, no total stated"), "no reporting line")), collapse = "; ")), by = dist]
  cov <- merge(cov, cs, by = "dist", all.x = TRUE)
  cov[, complete := all_counties_present & all_finite & all_reporting]
  cov[, text := sprintf("NJ-%d: counties present %d of %d%s; reporting units %s of %s as the county files count them (%s)%s", dist, n_present, n_expected, fifelse(nzchar(missing), paste0(" (missing: ", missing, ")"), ""), format(units_reporting), format(units_total), detail, fifelse(all_finite, "", "; a county without a stated pair cannot be confirmed complete"))]
  setorder(cov, dist)
  keep_d <- cov[all_counties_present == TRUE]$dist; drop_d <- cov[all_counties_present == FALSE]$dist
  cat("NJ House districts with every county present (imported):", paste0("NJ-", keep_d, collapse = " "), "| partial (dropped):", paste0("NJ-", drop_d, collapse = " "), "\n"); print(cov[, .(dist, n_expected, n_present, missing, units_reporting, units_total, complete)])
  # the canonical rows of the imported districts: one row per candidate (merged on surname and first initial), party the major party any county gives
  Hk <- H[dist %in% keep_d]
  out <- Hk[, .(candidate = candidate[which.max(votes)], party = if (any(party == "DEMOCRAT")) "DEMOCRAT" else if (any(party == "REPUBLICAN")) "REPUBLICAN" else "OTHER", votes = sum(votes), n_counties = uniqueN(county)), by = .(dist, surname, initial)]
  out <- merge(out, cov[, .(dist, precincts_total = units_total, precincts_reporting = units_reporting)], by = "dist")
  out <- finish_canon(out[, .(office = "US HOUSE", dist, candidate, party, votes, precincts_total, precincts_reporting)], "NJ")
  cst <- cov[dist %in% keep_d, .(st = "NJ", office = "US HOUSE", dist, units_reporting, units_total, complete, text)]
  st_rep <- sum(cov[dist %in% keep_d]$units_reporting); st_tot <- sum(cov[dist %in% keep_d]$units_total)
  cty_status <- unique(A[, .(county, file, status_text)])[order(county)]
  txt <- sprintf("the operator's county files (%d files, %d of the %d counties of NJ-2, NJ-3, NJ-4 and NJ-7 present; the Division of Elections posts no results before December); reporting units of the four districts' House contests as the county files count them: %s of %s (%s); unofficial; mail-in ballots accepted up to six days after the polls closed (the Monmouth banner quoted in the operator's log), so ballots may still arrive until 9 November 2026",
                 length(parts), uniqueN(Hk$county), uniqueN(unlist(cov[dist %in% keep_d]$expected)), format(st_rep), format(st_tot), paste(cov[dist %in% keep_d, paste0("NJ-", dist, ": ", detail)], collapse = " | "))
  if (!is.null(origin)) txt <- sprintf("the county exports of the 15 counties of NJ-2, NJ-3, NJ-4 and NJ-7 (%d files read: %d fetched by the code between 2026-11-10 and 2026-11-12 from the county sites (BRIEF section 8, New Jersey added 2026-11-10), %d the operator's files of 2026-11-06 where the fresh export could not be fetched or read: %s; the Division of Elections posts no results before December); reporting units of the four districts' House contests as the county files count them: %s of %s (%s); unofficial; the six-day window for mail-in ballots to arrive (the Monmouth banner quoted in the operator's log) ended on 9 November 2026",
                 length(parts), sum(origin$origin == "code"), sum(origin$origin != "code"), if (any(origin$origin != "code")) paste(origin[origin != "code", paste0(county, " (", reason, ")")], collapse = "; ") else "none", format(st_rep), format(st_tot), paste(cov[dist %in% keep_d, paste0("NJ-", dist, ": ", detail)], collapse = " | "))
  NJ_IMPORT <<- list(county_rows = A[, .(county, file, office, dist, contest, candidate_raw, party_raw, candidate, party, votes, units_reporting, units_total)][order(county, office, dist, -votes)], coverage = cov[, .(dist, n_expected, n_present, missing, all_counties_present, units_reporting, units_total, all_finite, all_reporting, complete, detail)],
                     spotcheck = sc, county_status = cty_status, files = length(parts), kept = keep_d, dropped = drop_d, state_reporting = st_rep, state_total = st_tot, origin = origin)
  with_status(out, txt, st_rep, st_tot, cst, fs)
}
# ---- revise round 6 (2026-11-10; analysis requests R20, R21): Pennsylvania by county ------------------------------------
# The county files download_data.R fetched (substack/data/cache/feeds_2026/pa_counties/, D57 onward) are read with the
# converters of the New Jersey route where the layout is the same (the LiveVoterTurnout summary CSV; the ES&S "Summary
# Results Report" PDF read for Hunterdon and Sussex) and with one new converter (the Dominion "Election Summary Report"
# PDF of Montgomery County, which completes PA-1). The rules are New Jersey's (W20, W25, W36): a district is imported only
# when every county it intersects (TIGER, DCX) is present, and it is complete only when every county states a reporting
# pair and every pair is complete. No rule of the frozen specification changes.
PA_IMPORT <- NULL
# Revise round 6, dispatch 2 (R25, R22): the county route reads Pennsylvania's further counties and Wisconsin's with the same
# code. COUNTY_IMPORT holds one import per state (PA_IMPORT stays the Pennsylvania one). Contest names by state:
#   PA "Representative in Congress 9th District", "Senator / Representative in the General Assembly 48th District", with the
#      short forms some county reports print ("REP IN CONGRESS 15TH DISTRICT", "REP. IN CONGRESS", "REP CONGRESS",
#      "... DISTRICT 16"; one county's text layer writes "lN" for "IN");
#   WI "Rep in Congress, District 6", "State Senator, Dist. 33", "Rep to (the) Assembly, Dist. 22".
COUNTY_IMPORT <- list()
cr_office_of <- function(x, S = "PA") { u <- toupper(x)
  if (S == "WI") return(fifelse(grepl("REP(RESENTATIVE)?\\.? IN CONGRESS", u), "US HOUSE", fifelse(grepl("^STATE SENATOR", u), "STATE SENATE", fifelse(grepl("REP(RESENTATIVE)?\\.? TO (THE )?ASSEMBLY", u), "STATE HOUSE", NA_character_))))
  fifelse(grepl("REP(RESENTATIVE)?\\.? ?([IL]N )?CONGRESS", u), "US HOUSE", fifelse(grepl("SENATOR [IL]N THE GENERAL ASSEMBLY", u), "STATE SENATE", fifelse(grepl("REPRESENTATIVE [IL]N THE GENERAL ASSEMBLY", u), "STATE HOUSE", NA_character_))) }
cr_dist_of <- function(x, S = "PA") { u <- toupper(x)
  if (S == "WI") return(suppressWarnings(as.integer(str_match(u, "DIST(?:RICT|\\.)?\\s*0*([0-9]+)")[, 2])))
  d <- suppressWarnings(as.integer(str_match(u, "\\b0*([0-9]+)(?:ST|ND|RD|TH)\\b")[, 2])); d2 <- suppressWarnings(as.integer(str_match(u, "DISTRICT\\s+0*([0-9]+)\\b")[, 2])); fcoalesce(d, d2) }
pa_office_of <- function(x) cr_office_of(x, "PA")
pa_dist_of <- function(x) cr_dist_of(x, "PA")
pa_county_of_file <- function(f) gsub("_", " ", str_match(basename(f), "^[A-Z]{2}_(.+?)_summary\\.(csv|pdf|zip|json)$")[, 2])
# Enhanced Voting data feed of a county results application (Lancaster County, D78; the layout of Georgia's and Virginia's
# feeds): ballotItems[].summaryResults.ballotOptions[] (name, party, voteCount); the reporting pair is the item's own
# reportingStatus (reportingUnits of totalUnits)
read_county_ev_json <- function(f, county) { d <- read_feed_json(f); if (is.null(d) || !length(d$ballotItems)) return(NULL)
  rows <- rbindlist(lapply(d$ballotItems, function(it) { ops <- it$summaryResults$ballotOptions; if (is.null(ops) || !length(ops)) return(NULL)
    data.table(contest = en_text(it$name), candidate_raw = vapply(ops, function(o) nz(en_text(o$name), ""), ""), party_raw = vapply(ops, function(o) if (is.null(o$party)) "" else nz(o$party$abbreviation, nz(en_text(o$party$name), "")), ""), votes = vapply(ops, function(o) nzn(o$voteCount, 0), 0),
               units_total = nzn(it$reportingStatus$totalUnits), units_reporting = nzn(it$reportingStatus$reportingUnits)) }))
  if (!nrow(rows)) return(NULL); ef <- sub("_summary\\.json$", "_election.json", f); e <- if (file.exists(ef)) read_feed_json(ef) else NULL
  rows[, `:=`(county = county, file = basename(f), status_text = sprintf("Enhanced Voting data feed of the county's results application; each ballot item states its own pair (reportingUnits of totalUnits); election feed: isOfficialResults %s, lastUpdated %s", nz(e$isOfficialResults), nz(e$lastUpdated)))]
  rows[, .(county, file, contest, candidate_raw, party_raw, votes, units_total, units_reporting, status_text)] }
# Dominion "Election Summary Report" PDF with one "Total" column (Washington and Ozaukee Counties, Wisconsin): "<contest>
# (Vote for n)", "Precincts Reported: a of b", a table "Candidate [Party] Total" with one line per candidate "name [party]
# votes percent", then "Total Votes". Ozaukee's report prints no party; the party then comes from the other county of the
# district, or stays unknown.
read_dominion_total_pdf <- function(f, county, S) {
  tt <- trimws(unlist(strsplit(paste(pdftools::pdf_text(f), collapse = "\n"), "\n"))); hdr <- which(grepl("\\(Vote for [0-9]+\\)\\s*$", tt, ignore.case = TRUE)); if (!length(hdr)) return(NULL); rows <- list()
  for (k in seq_along(hdr)) { i <- hdr[k]; end <- if (k < length(hdr)) hdr[k + 1] - 1 else length(tt); seg <- tt[i:end]; if (is.na(cr_office_of(seg[1], S))) next
    pr <- of_pair(grep("^Precincts Reported:", seg, value = TRUE)[1]); cl <- grep("^Candidate\\s+(Party\\s+)?Total\\s*$", seg)[1]; tv <- grep("^Total Votes\\b", seg)[1]; if (is.na(cl) || is.na(tv) || tv <= cl + 1) next
    body <- seg[(cl + 1):(tv - 1)]; body <- body[nzchar(body) & !grepl("^Page: [0-9]+ of [0-9]+", body)]
    m <- str_match(body, "^(.*?\\S)\\s{2,}(?:([A-Z]{2,4})\\s+)?([0-9][0-9,]*)\\s+[0-9.]+%$"); ok <- !is.na(m[, 1]); if (!any(ok)) next
    rows[[length(rows) + 1]] <- data.table(contest = seg[1], candidate_raw = m[ok, 2], party_raw = fcoalesce(m[ok, 3], ""), votes = as.numeric(gsub(",", "", m[ok, 4])), units_total = pr[2], units_reporting = pr[1]) }
  if (!length(rows)) return(NULL); r <- rbindlist(rows); top <- grep("^Precincts Reported:", tt, value = TRUE)[1]; stamp <- str_match(paste(tt[1:6], collapse = " "), "([0-9]{1,2}/[0-9]{1,2}/[0-9]{4} [0-9:]+ [AP]M)")[, 2]
  r[, `:=`(county = county, file = basename(f), status_text = sprintf("county PDF (Dominion Election Summary Report with one Total column, pdftools); countywide %s; the pair of each contest is the contest's own 'Precincts Reported' line; report stamp %s", gsub("\\s+", " ", top), stamp))]
  r[, .(county, file, contest, candidate_raw, party_raw, votes, units_total, units_reporting, status_text)] }
# LiveVoterTurnout summary CSV, Pennsylvania layout: Contest Name, Candidate Name, Party, ..., Total Votes, Number Of
# Precincts, Precincts Reported; the header line "Total Precincts Reported". The reporting pair is the contest row's own
# pair (the file states both numbers for each contest: the precincts of that contest in the county and how many of them
# reported); where a row states no usable pair, the header's count alone, without a total, as for Salem (W20).
read_pa_lvt_csv <- function(f, county) {
  L <- readLines(f, warn = FALSE, encoding = "UTF-8"); L[1] <- sub("^\xef\xbb\xbf", "", L[1], useBytes = TRUE)
  h <- grep("^\"?Contest Name", L)[1]; if (is.na(h)) return(NULL)
  tot <- str_match(L, "\"?Total Precincts Reported\"?,\"?([0-9]+)")[, 2]; tot <- as.numeric(tot[!is.na(tot)][1])
  body <- L[(h + 1):length(L)]; body <- body[str_count(body, ",") >= 8]
  x <- fread(text = c(L[h], body), colClasses = "character", strip.white = TRUE); setnames(x, tolower(trimws(names(x))))
  if (!all(c("contest name", "candidate name", "total votes", "number of precincts", "precincts reported") %in% names(x))) return(NULL)
  np <- suppressWarnings(as.numeric(x[["number of precincts"]])); pr <- suppressWarnings(as.numeric(x[["precincts reported"]]))
  ok <- is.finite(np) & is.finite(pr) & np > 0 & pr <= np
  data.table(county = county, file = basename(f), contest = x$`contest name`, candidate_raw = x$`candidate name`, party_raw = x$party, votes = as.numeric(gsub("[^0-9]", "", x$`total votes`)),
             units_total = fifelse(ok, np, NA_real_), units_reporting = fifelse(ok, pr, tot),
             status_text = sprintf("LiveVoterTurnout summary CSV; file header: Total Precincts Reported %s; each contest row states its own pair (Number Of Precincts, Precincts Reported); over the %d contests of the file the pairs sum to %s of %s", tot, uniqueN(x$`contest name`), format(sum(pr[!duplicated(x$`contest name`)])), format(sum(np[!duplicated(x$`contest name`)]))))
}
# ES&S "Summary Results Report" PDF (the layout read for Hunterdon and Sussex): a contest title, "Vote For n", then one
# line per candidate "PARTY Name   TOTAL ..."; the reporting pair is the "Precincts Complete" line, else the "Election Day
# Precincts Reporting" line (W36), else none
read_pa_ess_pdf <- function(f, county, S = "PA") { pa_office_of <- function(x) cr_office_of(x, S)
  tt <- trimws(unlist(strsplit(paste(pdftools::pdf_text(f), collapse = "\n"), "\n"))); nxt <- c(tt[-1], ""); nxt2 <- c(tt[-(1:2)], "", "")
  vf <- grepl("^Vote For", nxt, ignore.case = TRUE) | grepl("^Vote For", nxt2, ignore.case = TRUE)
  hdr <- which(!is.na(pa_office_of(tt)) & vf); any_hdr <- which(vf & nchar(tt) > 3 & !grepl("^Vote For", tt, ignore.case = TRUE)); rows <- list()
  for (i in hdr) { end <- min(c(any_hdr[any_hdr > i] - 1, length(tt))); seg <- tt[(i + 1):end]; m <- str_match(seg, "^([A-Z]{2,4})\\s+(\\S.*?)\\s{2,}([0-9][0-9,]*)")
    ok <- !is.na(m[, 1]) & !grepl("WRITE-?IN|TOTAL", toupper(m[, 3])); if (any(ok)) rows[[length(rows) + 1]] <- data.table(contest = tt[i], candidate_raw = m[ok, 3], party_raw = m[ok, 2], votes = as.numeric(gsub(",", "", m[ok, 4]))) }
  if (!length(rows)) return(NULL); r <- rbindlist(rows)
  ed <- grep("^Election Day Precincts Reporting", tt, value = TRUE)[1]; pc <- grep("^Precincts Complete", tt, value = TRUE)[1]; stamp <- grep("^Election Summary - ", tt, value = TRUE)[1]
  p <- of_pair(if (!is.na(pc)) pc else if (!is.na(ed)) ed else "")
  r[, `:=`(county = county, file = basename(f), units_total = p[2], units_reporting = p[1],
           status_text = paste0("county PDF (ES&S Summary Results Report, pdftools); ", if (!is.na(ed) || !is.na(pc)) gsub("\\s+", " ", paste(na.omit(c(ed, pc)), collapse = "; ")) else "no precinct-reporting line in the file", if (!is.na(stamp)) paste0("; report stamp: ", gsub("\\s+Page.*$", "", stamp)) else ""))]
  r[, .(county, file, contest, candidate_raw, party_raw, votes, units_total, units_reporting, status_text)]
}
# Dominion "Election Summary Report" PDF (Montgomery County): "<contest> (Vote for n)", "Precincts Reported: a of b", a
# table "Candidate  Party  Election Day  Mail-in  Provisional  Total" with one line per candidate (a long name wraps onto
# the lines above and below the line that holds the party and the numbers), then "Total Votes"
read_pa_dominion_pdf <- function(f, county, S = "PA") { pa_office_of <- function(x) cr_office_of(x, S)
  raw <- unlist(strsplit(paste(pdftools::pdf_text(f), collapse = "\n"), "\n")); tt <- trimws(raw)
  # dispatch 2 (Armstrong, Warren): a long contest title wraps inside "(Vote for 1)"; the two lines are joined
  jw <- which(grepl("\\(Vote( for)?$", tt, ignore.case = TRUE)); jw <- jw[jw < length(tt)]; if (length(jw)) { tt[jw] <- paste(tt[jw], tt[jw + 1]); tt <- tt[-(jw + 1)] }
  hdr <- which(grepl("\\(Vote for [0-9]+\\)\\s*$", tt, ignore.case = TRUE)); if (!length(hdr)) return(NULL); rows <- list()
  for (k in seq_along(hdr)) { i <- hdr[k]; end <- if (k < length(hdr)) hdr[k + 1] - 1 else length(tt); seg <- tt[i:end]; if (is.na(pa_office_of(seg[1]))) next
    pr <- of_pair(grep("^Precincts Reported:", seg, value = TRUE)[1]); cl <- grep("^Candidate\\s+Party\\b", seg)[1]; tv <- if (is.na(cl)) NA_integer_ else which(seq_along(seg) > cl & grepl("^Total Votes\\b", seg))[1]
    # dispatch 2 (Carbon): a report without a "Total Votes" line; the candidate table then ends at the next column-header line
    if (!is.na(cl) && is.na(tv)) { e2 <- which(seq_along(seg) > cl & grepl("^(Election Day|Unresolved|Write-?in)\\b", seg, ignore.case = TRUE))[1]; tv <- if (is.na(e2)) length(seg) + 1L else e2 }
    if (is.na(cl) || is.na(tv) || tv <= cl + 1) next
    body <- seg[(cl + 1):(tv - 1)]; body <- body[nzchar(body) & !grepl("^Page: [0-9]+ of [0-9]+", body)]
    m <- str_match(body, "^(.*?)\\s*\\b([A-Z]{2,4})\\s+([0-9][0-9,]*)\\s+([0-9][0-9,]*)\\s+([0-9][0-9,]*)\\s+([0-9][0-9,]*)$"); num_line <- !is.na(m[, 1])
    for (j in which(num_line)) { nm <- trimws(m[j, 2])
      if (!nzchar(nm)) { up <- if (j > 1 && !num_line[j - 1]) body[j - 1] else ""; dn <- if (j < length(body) && !num_line[j + 1]) body[j + 1] else ""; nm <- trimws(paste(up, dn)) }
      rows[[length(rows) + 1]] <- data.table(contest = seg[1], candidate_raw = nm, party_raw = m[j, 3], votes = as.numeric(gsub(",", "", m[j, 7])), units_total = pr[2], units_reporting = pr[1]) } }
  if (!length(rows)) return(NULL); r <- rbindlist(rows); top <- grep("^Precincts Reported:", tt, value = TRUE)[1]; stamp <- str_match(paste(tt[1:3], collapse = " "), "([0-9]{1,2}/[0-9]{1,2}/[0-9]{4} [0-9:]+ [AP]M)")[, 2]
  r[, `:=`(county = county, file = basename(f), status_text = sprintf("county PDF (Dominion Election Summary Report, pdftools); countywide %s; the pair of each contest is the contest's own 'Precincts Reported' line; report stamp %s", gsub("\\s+", " ", top), stamp))]
  r[, .(county, file, contest, candidate_raw, party_raw, votes, units_total, units_reporting, status_text)]
}
# Round 6, dispatch 3 (R26): the Clarity "summary.zip" export of a Pennsylvania county (Delaware, Erie, Fayette, Luzerne,
# Pike, York). The layout is the one read for New Jersey's counties (summary.csv: contest name, choice name, party name,
# total votes, num <unit> total, num <unit> rptg), with four differences found in the six files, none a new rule:
#  - Fayette's header leaves the unit's name blank ("num  total", "num  rptg"): header names are read with single spaces;
#  - Delaware prints double spaces in contest names and the ballot position before each name ("(21) Mary Gay Scanlon"),
#    and Pike abbreviates "DIST 8": contest names are read with single spaces and "DIST n" as "DISTRICT n", and a leading
#    "(nn) " is taken off the name;
#  - Erie and York list every write-in name as its own line. In these exports every ballot candidate carries a party
#    code and every write-in line (named, "Write-in", "SCATTER", "Unassigned write-ins", "Rejected write-ins") carries
#    none, so a line without a party code is dropped, as the "Write-in" total is dropped by every other reader.
read_pa_clarity_county <- function(zip, county) {
  d <- file.path(DERIVED, paste0("pa_clarity_", gsub(" ", "_", county))); unzip(zip, exdir = d, overwrite = TRUE)
  f <- list.files(d, pattern = "summary\\.csv$", full.names = TRUE, recursive = TRUE)[1]; if (is.na(f)) return(NULL)
  x <- fread(f, colClasses = "character", strip.white = TRUE); setnames(x, gsub("\\s+", " ", tolower(trimws(names(x)))))
  # Erie's export is written in Windows-1252 (a dash in each contest name): a field that is not valid UTF-8 is converted
  for (cn_ in names(x)) { v_ <- x[[cn_]]; bad_ <- !is.na(v_) & !validUTF8(v_); if (any(bad_)) { v_[bad_] <- iconv(v_[bad_], "windows-1252", "UTF-8", sub = " "); set(x, j = cn_, value = v_) } }
  if (!all(c("contest name", "choice name", "party name", "total votes") %in% names(x))) return(NULL)
  pt <- find_col(names(x), c("num precinct total", "num district total", "num area total", "num total")); pr <- find_col(names(x), c("num precinct rptg", "num district rptg", "num area rptg", "num rptg"))
  contest <- gsub("\\bDIST\\.? (?=[0-9])", "DISTRICT ", gsub("\\s+", " ", trimws(x$`contest name`)), perl = TRUE, ignore.case = TRUE)
  ut <- if (is.na(pt)) rep(NA_real_, nrow(x)) else as.numeric(x[[pt]]); ur <- if (is.na(pr)) rep(NA_real_, nrow(x)) else as.numeric(x[[pr]]); w <- if (all(is.na(ut))) NA_integer_ else which.max(ut)
  r <- data.table(county = county, file = basename(zip), contest = contest, candidate_raw = sub("^\\([0-9]+\\)\\s*", "", trimws(x$`choice name`)), party_raw = trimws(x$`party name`),
                  votes = as.numeric(gsub("[^0-9]", "", x$`total votes`)), units_total = ut, units_reporting = ur,
                  status_text = sprintf("Clarity summary.csv; reporting units per contest from the columns %s / %s; the contest with the most units (%s) states %s of %s", pr, pt, if (is.na(w)) "none" else sub(" \\(.*$", "", contest[w]), if (is.na(w)) "NA" else format(ur[w]), if (is.na(w)) "NA" else format(ut[w])))
  nop <- is.na(r$party_raw) | r$party_raw == ""; off <- !is.na(cr_office_of(r$contest, "PA"))
  # Revise round 7 (D22; ruling W59): a line is no longer dropped because it has no party code. It is dropped (a) by its
  # NAME (write-in, unassigned, scattered, rejected), or (b) when it has no party code AND stands after its contest's
  # write-in total line in the file's own order: Erie and York itemise every write-in name under that total, and those
  # lines carry neither a party code nor the word (the name rule alone cannot reach them; checked: their votes never sum
  # to more than the contest's write-in line). Any OTHER line without a party code is KEPT and FLAGGED, and the count per
  # file is logged and written to numbers.csv (d22_ ids); it must be 0.
  byname <- grepl("write[- ]?ins?\\b|unassigned|scatter|rejected", r$candidate_raw, ignore.case = TRUE); ord <- seq_len(nrow(r))
  first_w <- ave(ifelse(byname, ord, NA_real_), r$contest, FUN = function(v) if (all(is.na(v))) Inf else min(v, na.rm = TRUE))
  item <- nop & !byname & ord > first_w; kept <- nop & !byname & !item
  chk <- data.table(contest = r$contest, item = item, byname = byname, votes = r$votes)[off, .(items = sum(votes[item], na.rm = TRUE), wmax = suppressWarnings(max(c(0, votes[byname]), na.rm = TRUE))), by = contest]
  PA_CLARITY_D22[[county]] <<- data.table(county = county, office_lines = sum(off), dropped_by_name = sum(off & byname), dropped_itemised_writeins = sum(off & item), kept_without_party = sum(off & kept), party_coded_lines_named_as_writein = sum(off & byname & !nop),
    contests_items_exceed_writein_line = nrow(chk[items > wmax]), largest_dropped = if (any(off & (byname | item))) r$candidate_raw[off & (byname | item)][which.max(r$votes[off & (byname | item)])] else "", largest_dropped_votes = if (any(off & (byname | item))) max(r$votes[off & (byname | item)], na.rm = TRUE) else 0)
  cat(sprintf("  PA %s (Clarity): %d lines, %d of Congress or the legislature; of those dropped by name %d, dropped as itemised write-in names after the contest's write-in line %d (the largest dropped: '%s', %s votes); KEPT AND FLAGGED without a party code: %d (must be 0)%s; contests whose itemised names sum to more than the write-in line: %d\n", county, nrow(r), sum(off), sum(off & byname), sum(off & item),
    PA_CLARITY_D22[[county]]$largest_dropped, format(PA_CLARITY_D22[[county]]$largest_dropped_votes), sum(off & kept), if (any(off & kept)) paste0(" [", paste(utils::head(r$candidate_raw[off & kept], 5), collapse = "; "), "]") else "", nrow(chk[items > wmax])))
  r[!(byname | item)] }
PA_CLARITY_D22 <- list()
# the countywide reporting pair of a Clarity export: the pair of the contest with the most reporting units (the Governor's)
clarity_countywide_pair <- function(zip) { con <- unz(zip, grep("summary\\.csv$", unzip(zip, list = TRUE)$Name, value = TRUE)[1]); x <- tryCatch(read.csv(con, check.names = FALSE, stringsAsFactors = FALSE, colClasses = "character"), error = function(e) NULL); if (is.null(x)) return(c(NA_real_, NA_real_))
  n <- gsub("\\s+", " ", tolower(trimws(names(x)))); it <- which(n %in% c("num precinct total", "num district total", "num area total", "num total"))[1]; ir <- which(n %in% c("num precinct rptg", "num district rptg", "num area rptg", "num rptg"))[1]; if (is.na(it) || is.na(ir)) return(c(NA_real_, NA_real_))
  w <- which.max(as.numeric(x[[it]])); c(as.numeric(x[[ir]][w]), as.numeric(x[[it]][w])) }
read_pa_2026_county_files <- function(fs, needed, meta = NULL, S = "PA") {
  # fs: the county files; needed: the rows of output/county_needed_2026.csv for the state S (unit, treated, chamber, dist, county, county_fips)
  fs <- fs[grepl(sprintf("^%s_.+_summary\\.(csv|pdf|zip|json)$", S), basename(fs)) | grepl(sprintf("^%s_[A-Za-z_]+_official_results_.*\\.xlsx$", S), basename(fs))]; if (!length(fs)) return(NULL)   # round 14: the operator's county workbook (Monroe, D98)
  sfips <- c(PA = "42", WI = "55", MI = "26")[[S]]; sname <- c(PA = "Pennsylvania", WI = "Wisconsin", MI = "Michigan")[[S]]
  cfips <- unique(as.data.table(sf::st_drop_geometry(counties))[STATEFP == sfips, .(county = NAME, county_fips = GEOID)])
  parts <- list(); unread <- list()
  for (f in fs) { cty <- pa_county_of_file(f); ext <- tolower(tools::file_ext(f)); if (ext == "xlsx") cty <- gsub("_", " ", sub(sprintf("^%s_(.+?)_official_results_.*$", S), "\\1", basename(f)))
    scan_ <- ext == "pdf" && sum(nchar(tryCatch(pdftools::pdf_text(f), error = function(e) ""))) < 200   # a scanned PDF without a text layer is recorded as unreadable
    r <- if (scan_) NULL else tryCatch(if (ext == "xlsx") read_pa_county_xlsx(f, cty) else if (ext == "zip") read_pa_clarity_county(f, cty) else if (ext == "csv") read_pa_lvt_csv(f, cty) else if (ext == "json") read_county_ev_json(f, cty) else { r1 <- read_pa_dominion_pdf(f, cty, S); if (is.null(r1)) r1 <- read_dominion_total_pdf(f, cty, S); if (is.null(r1)) read_pa_ess_pdf(f, cty, S) else r1 }, error = function(e) { cat(" ", S, cty, "reader error:", conditionMessage(e), "\n"); NULL })
    if (!is.null(r)) r <- r[!is.na(cr_office_of(contest, S))]
    if (is.null(r) || !nrow(r)) { cat(" ", S, cty, ": no rows read from", basename(f), if (scan_) "(a scan without a text layer)" else "", "\n"); unread[[cty]] <- data.table(county = cty, file = basename(f), why = if (scan_) "a scanned PDF without a text layer: unreadable" else "a layout none of the converters reads (no contest for Congress or the legislature recognised)"); next }
    parts[[cty]] <- r }
  if (!length(parts)) return(NULL)
  A <- rbindlist(parts, fill = TRUE); A[, office := cr_office_of(contest, S)]; A <- A[!is.na(office)]; A[, dist := cr_dist_of(contest, S)]
  A <- merge(A, cfips, by = "county", all.x = TRUE)
  # a county report that prints the contest without its district number (a county lying in one district): the number is
  # filled from the TIGER overlaps when exactly one district of that chamber intersects the county; otherwise the row stays
  # without a district and is not used
  ch0 <- c("US HOUSE" = "ushouse", "STATE SENATE" = "upper", "STATE HOUSE" = "lower"); one <- DCX[DCX$st == S, .(n = uniqueN(dist), d1 = as.integer(dist[1])), by = .(chamber, county_fips)][n == 1]
  A[, nodist := is.na(dist)]; if (any(A$nodist)) { k <- match(paste(ch0[A$office], A$county_fips), paste(one$chamber, one$county_fips)); A[nodist == TRUE, dist := one$d1[k[A$nodist]]] }
  filled <- unique(A[nodist == TRUE & !is.na(dist), .(county, office, dist)]); if (nrow(filled)) cat(" ", S, "contests printed without a district number, filled from TIGER (one district in the county):", paste(filled[, paste0(county, " ", office, " ", dist)], collapse = "; "), "\n")
  A <- A[!is.na(dist)]
  A[, candidate := nj_clean_cand(candidate_raw, party_raw)]   # Chester's export prints the party code before the name ("DEM Katie Muth"), as some New Jersey counties do
  A <- A[!grepl(PSEUDO_RE, toupper(candidate)) & !grepl("WRITE-?IN|TIMES CAST", toupper(candidate)) & candidate != ""]
  A[, party := party_from_text(party_raw, candidate)]; A[, `:=`(surname = last_name(candidate), initial = substr(norm_name(candidate), 1, 1))]
  ch <- c("US HOUSE" = "ushouse", "STATE SENATE" = "upper", "STATE HOUSE" = "lower"); A[, chamber := ch[office]]
  # county coverage per district (DCX): every county the district intersects must be present with that contest
  exp_ <- DCX[DCX$st == S, .(chamber, dist = as.integer(dist), county_fips)][, .(expected = list(sort(unique(county_fips)))), by = .(chamber, dist)]
  pres <- A[, .(present = list(sort(unique(county_fips)))), by = .(chamber, dist)]
  cov <- merge(exp_, pres, by = c("chamber", "dist"), all.y = TRUE)
  cname <- function(m) paste(fcoalesce(cfips$county[match(m, cfips$county_fips)], paste0("FIPS ", m)), collapse = "; ")
  cov[, `:=`(n_expected = lengths(expected), n_present = sapply(seq_len(.N), function(i) length(intersect(expected[[i]], present[[i]]))), missing = sapply(seq_len(.N), function(i) cname(setdiff(expected[[i]], present[[i]]))),
             outside_tiger = sapply(seq_len(.N), function(i) cname(setdiff(present[[i]], expected[[i]]))))]
  cov[, all_counties_present := n_expected > 0 & n_expected == n_present]
  cu <- unique(A[, .(chamber, dist, county, units_reporting, units_total)]); cu[, finite := is.finite(units_reporting) & is.finite(units_total)]
  cs <- cu[, .(units_reporting = sum(units_reporting[finite]), units_total = sum(units_total[finite]), all_finite = all(finite), all_reporting = all(finite & units_reporting >= units_total),
               detail = paste0(county, " ", fifelse(finite, paste0(units_reporting, " of ", units_total), fifelse(is.finite(units_reporting), paste0(units_reporting, " reported, no total stated"), "no reporting line")), collapse = "; ")), by = .(chamber, dist)]
  cov <- merge(cov, cs, by = c("chamber", "dist"), all.x = TRUE); cov[, complete := all_counties_present & all_finite & all_reporting]
  cov[, unit_id := paste0(S, ":", chamber, ":", dist)]; nu <- unique(needed[, .(unit_id = unit, treated = as.logical(treated))]); cov <- merge(cov, nu, by = "unit_id", all.x = TRUE); cov[, needed := !is.na(treated)]
  setorder(cov, -needed, chamber, dist)
  keep <- cov[all_counties_present == TRUE]; Hk <- merge(A, keep[, .(chamber, dist)], by = c("chamber", "dist"))
  out <- Hk[, .(candidate = candidate[which.max(votes)], party = if (any(party == "DEMOCRAT")) "DEMOCRAT" else if (any(party == "REPUBLICAN")) "REPUBLICAN" else "OTHER", votes = sum(votes), n_counties = uniqueN(county)), by = .(office, chamber, dist, surname, initial)]
  out <- merge(out, keep[, .(chamber, dist, precincts_total = units_total, precincts_reporting = units_reporting)], by = c("chamber", "dist"))
  out <- finish_canon(out[, .(office, dist, candidate, party, votes, precincts_total, precincts_reporting)], S)
  offs <- names(ch); names(offs) <- ch
  cst <- keep[, .(st = S, office = offs[chamber], dist, units_reporting, units_total, complete, text = sprintf(paste0(S, " %s %d: counties present %d of %d; reporting units %s of %s as the county files count them (%s)%s"), chamber, dist, n_present, n_expected, format(units_reporting), format(units_total), detail, fifelse(all_finite, "", "; a county without a stated pair cannot be confirmed complete")))]
  # the state-level pair (W20, W25) of a state assembled from county files of which some are missing: counted in counties
  nc <- unique(needed[, .(county, county_fips)]); cty_ok <- A[county_fips %in% nc$county_fips, .(stated = all(is.finite(units_reporting) & is.finite(units_total)), complete = all(is.finite(units_reporting) & is.finite(units_total) & units_reporting >= units_total)), by = county]
  st_rep <- sum(cty_ok$complete); st_tot <- nrow(nc); n_needed <- uniqueN(needed$unit)
  txt <- sprintf("county route (BRIEF section 8, county sources added 2026-11-10): %d county files read of the %d counties the %d needed districts cover (TIGER); counties read and stated complete %d (%s); read without a complete stated reporting pair: %s; %s; the state-level reporting pair is counted in counties (%d of %d) and %s is held out under step 1; unofficial county results",
                 length(parts), st_tot, n_needed, st_rep, paste(cty_ok[complete == TRUE]$county, collapse = ", "), if (any(!cty_ok$complete)) paste(cty_ok[complete == FALSE]$county, collapse = ", ") else "none",
                 c(PA = "the Department of State's Report Center refuses the script, so no statewide file exists", WI = "the Elections Commission publishes no statewide unofficial file and its site refused the script", MI = "the state's results site refused the script")[[S]], st_rep, st_tot, sname)
  imp <- list(county_rows = A[, .(county, file, office, dist, contest, candidate_raw, party_raw, candidate, party, votes, units_reporting, units_total)][order(county, office, dist, -votes)],
                     coverage = cov[, .(unit_id, needed, treated, chamber, dist, n_expected, n_present, missing, outside_tiger, all_counties_present, units_reporting, units_total, all_finite, all_reporting, complete, detail)],
                     county_status = unique(A[, .(county, file, status_text)])[order(county)], files = length(parts), state_reporting = st_rep, state_total = st_tot, counties_read = names(parts), county_ok = cty_ok, meta = meta, unread = if (length(unread)) rbindlist(unread) else data.table(county = character(), file = character(), why = character()), filled = filled)
  COUNTY_IMPORT[[S]] <<- imp; if (S == "PA") PA_IMPORT <<- imp
  with_status(out, txt, st_rep, st_tot, cst, fs)
}
# =================================================================================================
# 8e. Revise round 14 (2026-11-28; analysis requests R49 and R50): readers for the operator's files of 27 and 28 November
#     (substack/data/uploads/D93 to D101, copied there by download_data.R, block ROUND 14, with their hashes). Converters
#     only: each maps a file to the canonical layout and changes no rule of the frozen specification.
# =================================================================================================
R14_UPL <- function(id, pattern) { d <- file.path(UPL, id); if (TEST_MODE || !dir.exists(d)) return(character()); list.files(d, pattern = pattern, full.names = TRUE) }
# -- Michigan (D93): the Department of State's vote history "Election Data" file (tab-delimited; one row per county, office
#    and candidate). Line 1 is a turnout line, line 2 the header; the last line reads "RECORDS: n RESULTS: OFFICIAL".
#    OfficeCode 8 is Representative in Congress, 9 State Senator, 10 Representative in State Legislature; the district is
#    DistrictCode. Declared write-in candidates carry Y in the write-in column and are dropped, as the Texas, Indiana and
#    Ohio converters drop them (the denominator is the named candidates, as in the MEDSL baselines).
mi_votehistory_rows <- function(f) {
  L <- sub("\r$", "", readLines(f, warn = FALSE, encoding = "UTF-8")); L <- L[nzchar(trimws(L))]; h <- grep("^ElectionDate\t", L)[1]; if (is.na(h)) return(NULL)
  x <- fread(text = paste(L[h:length(L)], collapse = "\n"), sep = "\t", header = TRUE, colClasses = "character", quote = "", fill = TRUE)
  if (ncol(x) < 18) return(NULL)
  setnames(x, 1:18, c("date", "office_code", "district_code", "status_code", "county_code", "county", "office_desc", "party_order", "party_raw", "cand_id", "last", "first", "middle", "former", "votes", "writein", "recount", "elected"))
  foot <- trimws(gsub("\t+", " ", L[grepl("^RECORDS:", L)])); x <- x[grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", date)]   # the last line, as the file writes it ("RECORDS: n", a tab, "RESULTS: OFFICIAL")
  x[, votes := suppressWarnings(as.numeric(gsub("[^0-9]", "", votes)))]; x[, candidate := trimws(gsub("\\s+", " ", paste(trimws(first), trimws(last))))]
  attr(x, "first_line") <- trimws(L[1]); attr(x, "footer") <- if (length(foot)) foot[length(foot)] else NA_character_
  x
}
read_mi_votehistory <- function(f) {
  x <- mi_votehistory_rows(f); if (is.null(x)) return(NULL)
  n_cty <- uniqueN(x$county); foot <- attr(x, "footer"); first <- attr(x, "first_line")
  d <- x[office_code %in% c("8", "9", "10")]
  a4 <- grepl("PARTIAL|UNEXPIRED|SPECIAL", toupper(d$office_desc)); log_dropped("MI", d$office_desc[a4], "A4: unexpired term or special election"); d <- d[!a4]
  n_wi <- nrow(d[writein == "Y"]); v_wi <- sum(d[writein == "Y"]$votes, na.rm = TRUE); d <- d[writein != "Y" | is.na(writein)]
  d[, office := c("8" = "US HOUSE", "9" = "STATE SENATE", "10" = "STATE HOUSE")[office_code]]; d[, dist := suppressWarnings(as.integer(district_code))]
  d[, party := party_from_text(party_raw)]
  out <- finish_canon(d[!is.na(dist), .(office, dist, candidate, party, votes)], "MI")
  MI_IMPORT <<- list(counties = n_cty, footer = foot, first_line = first, writein_rows = n_wi, writein_votes = v_wi, county_rows = d[!is.na(dist), .(county, office, dist, candidate, party, votes)])
  txt <- sprintf("the file's own last line: \"%s\"; counties with rows %d of 83; %d rows of declared write-in candidates dropped (%s votes); the file's first line reads \"%s\", a figure larger than the state's population, which is not used", fcoalesce(foot, "none"), n_cty, n_wi, format(v_wi, big.mark = ","), first)
  cst <- unique(out[, .(st, office, dist)])[, `:=`(units_reporting = NA_real_, units_total = NA_real_, complete = n_cty >= 83, text = sprintf("no contest-level status in the file; state: %d of 83 counties with rows; %s", n_cty, fcoalesce(foot, "")))]
  with_status(out, txt, n_cty, 83, cst, f)
}
MI_IMPORT <- NULL
# -- Oklahoma (D101): the OpenElections county file (county, office, district, candidate, party, absentee_mail,
#    early_voting, election_day, votes). A COMPILATION, not an official file: it never enters the state table of official
#    sources; its seats enter the comparison under the sources rule of 28 November (NOTES.md, J0.1). Offices "U.S. House",
#    "State Senate" and "State House"; "State Senate (Unexpired Term)" is dropped by rule A4.
read_ok_openelections <- function(f) {
  x <- fread(f, colClasses = "character", encoding = "UTF-8"); if (!all(c("county", "office", "district", "candidate", "party", "votes") %in% names(x))) return(NULL)
  x[, off := fifelse(office == "U.S. House", "US HOUSE", fifelse(office == "State Senate", "STATE SENATE", fifelse(office == "State House", "STATE HOUSE", NA_character_)))]
  a4 <- grepl("UNEXPIRED|SPECIAL", toupper(x$office)) & grepl("^(U\\.S\\. House|State Senate|State House)", x$office); log_dropped("OK", x$office[a4], "A4: unexpired term or special election (OpenElections file)")
  d <- x[!is.na(off), .(county = toupper(trimws(county)), office = off, dist = suppressWarnings(as.integer(district)), candidate = trimws(candidate), party = party_from_text(party), votes = suppressWarnings(as.numeric(votes)))]
  d[!is.na(dist)]
}
# -- Pennsylvania, Monroe County (D98): the operator's workbook (sheet ElectionData: Contest, Vote For, Total Votes,
#    Precincts Reported, Total Precincts, Party, Candidate "LAST, FIRST", Candidate Votes), in the layout the county route
#    reads (read_pa_2026_county_files)
read_pa_county_xlsx <- function(f, county) {
  x <- as.data.table(suppressMessages(read_excel(f, sheet = 1, col_types = "text"))); nm <- tolower(trimws(names(x)))
  need <- c("contest", "precincts reported", "total precincts", "party", "candidate", "candidate votes"); if (!all(need %in% nm)) return(NULL); setnames(x, nm)
  cand <- trimws(x$candidate); sw <- grepl("^[^,]+,[^,]+$", cand); cand[sw] <- trimws(paste(sub("^[^,]+,\\s*", "", cand[sw]), sub(",.*$", "", cand[sw])))
  ur <- as.numeric(x$`precincts reported`); ut <- as.numeric(x$`total precincts`); w <- which.max(ut)
  data.table(county = county, file = basename(f), contest = gsub("\\s+", " ", trimws(x$contest)), candidate_raw = cand, party_raw = trimws(x$party), votes = as.numeric(gsub("[^0-9]", "", x$`candidate votes`)), units_total = ut, units_reporting = ur,
             status_text = sprintf("county workbook (the operator's file of 28 November, named official results); precincts per contest from the columns Precincts Reported / Total Precincts; the contest with the most precincts (%s) states %s of %s", x$contest[w], format(ur[w]), format(ut[w])))
}
# state-specific converters tried first on the operator's files (by file pattern); the generic converters remain the fallback
SPECIFIC_READERS <- list(TX = list(pattern = "\\.json$", fn = function(fs) read_tx_2026_json(fs[1])),
                         AZ = list(pattern = "\\.(zip|json)$", fn = read_az_2026_upload),
                         OH = list(pattern = "\\.xlsx?$", fn = function(fs) read_oh_xlsx(fs[1])),
                         TN = list(pattern = "\\.html?$", fn = read_tn_html),
                         NY = list(pattern = "\\.html?$", fn = read_ny_html),
                         NJ = list(pattern = "\\.(zip|csv|pdf)$", fn = read_nj_2026_county_files))   # revise round 2 (R7): the county files, section 8d
read_state_upload <- function(st, dir) {
  fs <- list.files(dir, full.names = TRUE, recursive = TRUE)
  fs <- fs[!grepl("README|\\.gitkeep$|\\.md$", basename(fs), ignore.case = TRUE)]
  if (st != "NJ") fs <- fs[!grepl("\\.pdf$", basename(fs), ignore.case = TRUE)]   # revise round 2: the NJ county PDFs are read by the NJ converter (pdftools)
  if (!length(fs)) return(NULL)
  canon <- fs[basename(fs) == "results_2026.csv"]
  if (length(canon)) fs <- canon[1]   # a canonical file replaces every other file
  sp <- SPECIFIC_READERS[[st]]
  if (!length(canon) && !is.null(sp)) { ff <- fs[grepl(sp$pattern, basename(fs), ignore.case = TRUE)]
    if (length(ff)) { r <- tryCatch(sp$fn(ff), error = function(e) { cat("  ", st, "state converter error:", conditionMessage(e), "\n"); NULL })
      if (!is.null(r) && nrow(r)) { if (is.null(attr(r, "files"))) attr(r, "files") <- ff; return(r) } }
    if (st == "NJ") return(NULL) }   # revise round 2: the generic converters never read the NJ county files (their contest names would be read as a state house)
  parts <- list(); read_from <- character()
  for (f in fs) { r <- tryCatch(convert_upload_file(f, st), error = function(e) { cat("  converter error on", f, ":", conditionMessage(e), "\n"); NULL })
    if (!is.null(r) && nrow(r)) { parts[[f]] <- r; read_from <- c(read_from, f) } }
  if (!length(parts)) return(NULL)
  out <- rbindlist(parts, fill = TRUE)
  # A4: no contest for an unexpired term or a special election ever enters (already dropped by the contest filter);
  # a state file holding both the full-term and the special SD-22 contest keeps the full term only
  out <- out[, .(votes = sum(votes), precincts_total = if ("precincts_total" %in% names(out)) suppressWarnings(max(precincts_total, na.rm = TRUE)) else NA_real_,
                 precincts_reporting = if ("precincts_reporting" %in% names(out)) suppressWarnings(max(precincts_reporting, na.rm = TRUE)) else NA_real_), by = .(st, office, dist, candidate, party)]
  attr(out, "files") <- read_from
  out
}
read_tx_2026 <- function(dir) read_state_upload("TX", dir)   # A4: the full-term SD-22 contest only (special and unexpired-term contests are dropped by the contest filter)
read_pa_2026 <- function(dir) read_state_upload("PA", dir)   # Report Center export (county rows summed); PA-4 Dean / Dean Cunnane is a surname-match watch item
read_ga_2026 <- function(dir) read_state_upload("GA", dir)   # Enhanced Voting exports (county xlsx or the statewide Total Votes xlsx)
read_az_2026 <- function(dir) read_state_upload("AZ", dir)   # two-member house districts: the top two win (score_outcome, n_win)
read_oh_2026 <- function(dir) read_state_upload("OH", dir)
read_in_2026 <- function(dir) read_state_upload("IN", dir)
read_wi_2026 <- function(dir) read_state_upload("WI", dir)
read_mi_2026 <- function(dir) read_state_upload("MI", dir)
read_ny_2026 <- function(dir) read_state_upload("NY", dir)   # fusion lines (one candidate on several party rows) are summed per candidate by finish_canon when the party is read as the candidate's major party
read_ok_2026 <- function(dir) read_state_upload("OK", dir)
read_ia_2026 <- function(dir) read_state_upload("IA", dir)
read_nm_2026 <- function(dir) read_state_upload("NM", dir)   # Clarity summary export expected
read_tn_2026 <- function(dir) read_state_upload("TN", dir)
read_sc_2026 <- function(dir) read_state_upload("SC", dir)   # Clarity summary export (enr-scvotes.org), tested on the 2024 export (D23)
read_va_2026 <- function(dir) read_state_upload("VA", dir)
read_nj_2026 <- function(dir) read_state_upload("NJ", dir)
STATE_READERS <- list(TX = read_tx_2026, PA = read_pa_2026, GA = read_ga_2026, AZ = read_az_2026, OH = read_oh_2026, IN = read_in_2026, WI = read_wi_2026, MI = read_mi_2026, NY = read_ny_2026, OK = read_ok_2026, IA = read_ia_2026, NM = read_nm_2026, TN = read_tn_2026, SC = read_sc_2026, VA = read_va_2026, NJ = read_nj_2026)
UPLOAD_DIRS <- c(TX = "N02", PA = "N03", GA = "N04", AZ = "N05", OH = "N06", IN = "N07", WI = "N08", MI = "N09/MI", NY = "N09/NY", OK = "N09/OK", IA = "N09/IA", NM = "N09/NM", TN = "N09/TN", SC = "N09/SC", VA = "N09/VA", NJ = "N09/NJ")
# -- README.txt beside each upload: download date and time, URL, reporting status (free text; the first line that
#    holds a date is the download time; "URL:" lines give the source; "reporting" lines the status) --
read_upload_readme <- function(dir) {
  f <- list.files(dir, pattern = "^README", full.names = TRUE, ignore.case = TRUE)
  if (!length(f)) return(list(present = FALSE, downloaded = NA_character_, url = NA_character_, status = NA_character_, text = NA_character_, rows = NULL))
  txt <- readLines(f[1], warn = FALSE)
  # stage 2d: the dispatcher's README.txt quotes the operator's DOWNLOAD_LOG.md rows verbatim
  # ("| ST | file | source URL | download time local / UTC | reporting status | notes |"); one row per file
  # revise round 2: the DOWNLOAD_LOG_ROUND2.md rows name the state as "NJ (NJ-3, NJ-4)"; the same cells follow
  tr <- grep("^\\| [A-Z]{2}( \\([^)]*\\))? \\|", txt, value = TRUE)
  if (length(tr)) {
    cells <- lapply(strsplit(tr, "|", fixed = TRUE), trimws)
    rows <- rbindlist(lapply(cells, function(z) { z <- c(z, rep("", 8))[1:8]
      utc <- str_match(z[5], "([0-9]{4}-[0-9]{2}-[0-9]{2}) [0-9:]+ [A-Z]+ / ([0-9:]+) UTC"); dl <- if (!is.na(utc[1, 1])) paste(utc[1, 2], utc[1, 3], "UTC") else str_extract(z[5], "[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9:]+")
      data.table(state = z[2], file = z[3], url = str_extract(z[4], "https?://[^ )]+"), downloaded = dl, status = z[6], notes = z[7]) }))
    dls <- sort(unique(rows$downloaded[!is.na(rows$downloaded)]))
    return(list(present = TRUE, downloaded = if (length(dls) > 3) paste(dls[1], "to", dls[length(dls)], paste0("(", length(dls), " files)")) else paste(dls, collapse = "; "), url = rows$url[1], status = paste(rows$status, collapse = " | "), text = paste(txt, collapse = " "), rows = rows))
  }
  dl <- grep("[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{1,2} (Nov|November) 2026", txt, value = TRUE)[1]
  url <- str_extract(grep("https?://", txt, value = TRUE)[1], "https?://\\S+")
  status <- grep("report|unofficial|official|certif|precinct", txt, ignore.case = TRUE, value = TRUE)[1]
  list(present = TRUE, downloaded = dl, url = url, status = status, text = paste(txt, collapse = " "), rows = NULL)
}
# the precinct pair ("x of y") of a README.txt status line, taken from the clause that names precincts (else the first pair)
readme_precincts <- function(status) {
  if (is.na(status)) return(c(NA_real_, NA_real_))
  cl <- trimws(strsplit(status, ";|\\|")[[1]]); pc <- cl[grepl("precinct", cl, ignore.case = TRUE) & grepl("[0-9] of [0-9]", cl)]
  of_pair(if (length(pc)) pc[1] else cl[grepl("[0-9] of [0-9]", cl)][1])
}
file_stamp <- function(fs) if (length(fs)) format(max(file.mtime(fs)), "%Y-%m-%d %H:%M UTC", tz = "UTC") else NA_character_
# =================================================================================================
# 8b. Stage 2c (dispatch 17, 2026-11-04): readers for the public data feeds of official results applications
#     (D25 GA, D26 IN, D27 VA, D28 SC, D29 IA), fetched by download_data.R into substack/data/cache/feeds_2026/ under the
#     operator authorisation of 2026-11-04 (substack/BRIEF.md section 8). Converters only: each maps the feed to the
#     canonical layout (st, office, dist, candidate, party, votes) and changes no rule of the frozen specification.
# =================================================================================================
FEEDS <- file.path(CACHE, "feeds_2026")
MN_R14 <- NULL; VA_R14 <- NULL; VA_DATA_FILE <- file.path(FEEDS, "va_data.json")   # round 14: set by outcomes_2026 when the operator's files of 27 November are read
TX_VERSIONS <- list(feed = NA_real_, operator = NA_real_)   # set by outcomes_2026 (revise round 1): the D38 feed's and the operator's data versions
read_feed_json <- function(p) tryCatch(fromJSON(p, simplifyVector = FALSE), error = function(e) NULL)
nz <- function(x, d = "NA") if (is.null(x) || !length(x) || is.na(x[1])) d else as.character(x[1])   # a JSON field that may be absent
nzn <- function(x, d = NA_real_) { if (is.null(x) || !length(x)) return(d); v <- suppressWarnings(as.numeric(x[1])); if (is.na(v)) d else v }
en_text <- function(x) { if (is.null(x)) return(NA_character_); if (is.character(x)) return(x[1]); for (t in x) if (identical(t$languageId, "en")) return(t$text); if (length(x)) x[[1]]$text else NA_character_ }
# -- Enhanced Voting election feed: the reporting status shown by the application (asOf, isOfficialResults, and how many
#    legislative or US House ballot items have every reporting unit reporting in the data feed) --
ev_status <- function(election_json, data_json) {
  e <- read_feed_json(election_json); d <- read_feed_json(data_json)
  items <- if (!is.null(d)) d$ballotItems else list()
  st_ <- rbindlist(lapply(items, function(it) data.table(contest = en_text(it$name), units = nzn(it$reportingStatus$totalUnits), rptg = nzn(it$reportingStatus$reportingUnits))))
  if (nrow(st_)) st_ <- st_[!is.na(office_from_contest(contest)) | grepl("House of Representatives|House of Delegates", contest)]
  n_full <- if (nrow(st_)) sum(!is.na(st_$units) & !is.na(st_$rptg) & st_$rptg >= st_$units) else NA; n_all <- nrow(st_)
  sprintf("ballot items (legislative and US House) with every reporting unit reporting: %s of %s (data feed reportingStatus); election feed asOf %s, lastUpdated %s, isOfficialResults %s", n_full, n_all, nz(e$asOf), nz(e$lastUpdated), tolower(nz(e$isOfficialResults)))
}
# the same per contest (stage 2d, the diagnostic variant): st, office, dist, units_reporting, units_total, complete, text
ev_contest_status <- function(data_json, st) {
  d <- read_feed_json(data_json); if (is.null(d)) return(NULL)
  x <- rbindlist(lapply(d$ballotItems, function(it) data.table(contest = en_text(it$name), units_total = nzn(it$reportingStatus$totalUnits), units_reporting = nzn(it$reportingStatus$reportingUnits))))
  if (!nrow(x)) return(NULL)
  u <- toupper(x$contest)
  x[, office := fifelse(grepl("HOUSE OF REPRESENTATIVES|CONGRESS", u) & !grepl("STATE HOUSE", u), "US HOUSE", fifelse(grepl("HOUSE OF DELEGATES|STATE HOUSE|STATE REPRESENTATIVE", u), "STATE HOUSE", fifelse(grepl("STATE SENATE|SENATE OF VIRGINIA", u), "STATE SENATE", office_from_contest(contest))))]
  x[, dist := dist_from_contest(contest)]
  x <- x[!is.na(office) & !is.na(dist) & !grepl(A4_RE, u)]
  x[, .(units_reporting = sum(units_reporting, na.rm = TRUE), units_total = sum(units_total, na.rm = TRUE)), by = .(office, dist)][, `:=`(st = st, complete = units_reporting >= units_total, text = paste0("reporting units ", units_reporting, " of ", units_total, " (data feed reportingStatus)"))][, .(st, office, dist, units_reporting, units_total, complete, text)]
}
# -- Georgia (D25): the "Total Votes" sheet of the Total Votes Excel report the election feed lists (Office Name,
#    Contest ID, Ballot Name, Choice ID, Party, Total; a "Total Votes" row per contest). Ballot names carry "(I)" for
#    the incumbent and the party in parentheses, e.g. "Matt Brass (I)(Rep)" --
read_ga_2026_feed <- function(xlsx) {
  x <- as.data.table(read_excel(xlsx, sheet = "Total Votes", col_types = "text"))
  setnames(x, tolower(trimws(names(x))))
  if (!all(c("office name","ballot name","total") %in% names(x))) return(NULL)
  x[, contest := `office name`]
  x <- x[!is.na(`ballot name`) & toupper(trimws(`ballot name`)) != "TOTAL VOTES"]
  x <- drop_noncandidate_contests(x, "GA")
  x[, office := office_from_contest(contest)][, dist := dist_from_contest(contest)]
  x[, candidate := strip_party_from_name(trimws(gsub("\\s*\\(I\\)", "", `ballot name`)))]
  x[, party_raw := if ("party" %in% names(x)) party else NA_character_]
  x[, party := party_from_text(party_raw, `ballot name`)]
  x[, votes := total]
  finish_canon(x[!is.na(office), .(office, dist, candidate, party, votes)], "GA")
}
# -- Indiana (D26): one feed per office category (Root.StatewideSummary.Race[].Candidates.Candidate[]: NAME_ON_BALLOT,
#    PARTY, TOTAL). US House titles use ordinal words ("Sixth District"); write-in candidates are marked "(W/I)"; a race
#    whose candidates all carry zero votes has not reported and is left out (logged) --
IN_ORDINALS <- c(FIRST = 1L, SECOND = 2L, THIRD = 3L, FOURTH = 4L, FIFTH = 5L, SIXTH = 6L, SEVENTH = 7L, EIGHTH = 8L, NINTH = 9L)
read_in_2026_feed <- function(files) {
  out <- list()
  for (f in files) { j <- read_feed_json(f); if (is.null(j)) next
    races <- j$Root$StatewideSummary$Race; if (!is.null(races$OFFICE_TITLE)) races <- list(races)
    for (r in races) { cs <- r$Candidates$Candidate; if (is.null(cs)) next; if (!is.null(cs$NAME_ON_BALLOT)) cs <- list(cs)
      out[[length(out) + 1]] <- data.table(contest = nz(r$OFFICE_TITLE, ""), candidate = vapply(cs, function(z) nz(z$NAME_ON_BALLOT, ""), ""), party_raw = vapply(cs, function(z) if (!is.null(z$PARTY)) nz(z$PARTY, "") else nz(z$PARTY_ABBREV, ""), ""), votes = vapply(cs, function(z) if (!is.null(z$TOTAL)) nzn(z$TOTAL, 0) else nzn(z$TOTAL_VOTES, 0), 0)) } }
  if (!length(out)) return(NULL)
  d <- rbindlist(out)
  d <- d[!grepl("\\(W/I\\)", candidate, ignore.case = TRUE)]   # write-in candidates (the file's own marker)
  zero <- d[, .(tot = sum(votes)), by = contest][tot == 0]$contest
  if (length(zero)) { cat("  IN: races with no votes reported yet (left out, not scored):", paste(zero, collapse = "; "), "\n"); d <- d[!contest %in% zero] }
  d <- drop_noncandidate_contests(d, "IN")
  d[, office := office_from_contest(contest)][, dist := dist_from_contest(contest)]
  d[is.na(dist), dist := IN_ORDINALS[str_match(toupper(contest), "\\b(FIRST|SECOND|THIRD|FOURTH|FIFTH|SIXTH|SEVENTH|EIGHTH|NINTH)\\b")[, 2]]]
  d[, party := party_from_text(party_raw)]
  finish_canon(d[!is.na(office), .(office, dist, candidate, party, votes)], "IN")
}
in_status <- function(settings_json, categories_json) {
  s <- read_feed_json(settings_json); cc <- read_feed_json(categories_json)
  sprintf("precincts reporting %s of %s statewide (office-category list feed, WriteTime %s); settings feed VersionCode %s, Certified %s", nz(cc$Root$JurisdictionsReporting$TOTAL_ALLPRECINCTSREPORTING), nz(cc$Root$JurisdictionsReporting$TOTAL_ALLPRECINCTS), nz(cc$Root$WriteTime), nz(s$Root$VersionCode), nz(s$Root$Certified))
}
# -- Virginia (D27): the Enhanced Voting data feed (ballotItems[].summaryResults.ballotOptions[]: name, party, voteCount;
#    reportingStatus units per item). Contest names: "Member, House of Representatives (10th District)" (US House),
#    "Member, House of Delegates (...)" (state house) --
read_ev_data_feed <- function(path, st) {
  d <- read_feed_json(path); if (is.null(d)) return(NULL)
  rows <- rbindlist(lapply(d$ballotItems, function(it) { ops <- it$summaryResults$ballotOptions; if (is.null(ops) || !length(ops)) return(NULL)
    data.table(contest = en_text(it$name), candidate = vapply(ops, function(o) nz(en_text(o$name), ""), ""), party_raw = vapply(ops, function(o) if (is.null(o$party)) "" else nz(en_text(o$party$name), nz(o$party$abbreviation, "")), ""), votes = vapply(ops, function(o) nzn(o$voteCount, 0), 0),
               precincts_total = nzn(it$reportingStatus$totalUnits), precincts_reporting = nzn(it$reportingStatus$reportingUnits)) }))
  if (!nrow(rows)) return(NULL)
  rows <- drop_noncandidate_contests(rows, st)
  u <- toupper(rows$contest)
  rows[, office := fifelse(grepl("HOUSE OF REPRESENTATIVES|CONGRESS", u), "US HOUSE", fifelse(grepl("HOUSE OF DELEGATES", u), "STATE HOUSE", fifelse(grepl("SENATE OF VIRGINIA|STATE SENATE", u), "STATE SENATE", office_from_contest(contest))))]
  rows[, dist := dist_from_contest(contest)]
  rows[, party := party_from_text(party_raw, candidate)]
  rows[, candidate := strip_party_from_name(candidate)]
  finish_canon(rows[!is.na(office)], st)
}
read_va_2026_feed <- function(path = file.path(FEEDS, "va_data.json")) read_ev_data_feed(path, "VA")
# -- South Carolina (D28) and Iowa (D29): the Clarity Summary CSV export (summary.zip) of the 2026 general, the D23
#    layout read by read_clarity_summary (reporting units are counties in SC and "areas" in IA) --
read_sc_2026_feed <- function(zip = file.path(FEEDS, "sc_2026_summary.zip")) read_clarity_summary(zip, "SC")
read_ia_2026_feed <- function(zip = file.path(FEEDS, "ia_2026_summary.zip")) read_clarity_summary(zip, "IA")
clarity_status <- function(r, extra = "") {
  if (is.null(r) || !"precincts_reporting" %in% names(r) || !any(is.finite(r$precincts_reporting))) return(paste("not stated in the file", extra))
  paste0("reporting units (counties or areas) reporting ", sum(r[, max(precincts_reporting, na.rm = TRUE), by = .(office, dist)]$V1), " of ", sum(r[, max(precincts_total, na.rm = TRUE), by = .(office, dist)]$V1), " over the legislative and US House contests (summary.csv)", extra)
}
clarity_version_note <- function(st) { vf <- list.files(FEEDS, pattern = paste0("^", tolower(st), "_[0-9]+_current_ver\\.txt$"), full.names = TRUE); if (!length(vf)) return(""); paste0("; export version ", trimws(readLines(vf[1], warn = FALSE)[1]), " of election ", sub("_current_ver\\.txt$", "", sub(paste0("^", tolower(st), "_"), "", basename(vf[1])))) }
# -- all 2026 outcomes: one row per state in the per-state table (file, size, rows, download time, reporting status)
# Revise round 6: the terms scan download_data.R wrote (output/terms_scan_2026.csv; one row per county site: robots.txt, the
# page read, the terms or policy page it links, the passages that match the search for clauses on automated access)
terms_scan <- function() { f <- "substack/analysis/output/terms_scan_2026.csv"; if (!file.exists(f)) return(NULL); x <- fread(f, colClasses = "character", sep = ",", na.strings = c("NA")); for (k in c("policy_url", "policy_text", "note", "passages")) x[is.na(get(k)), (k) := ""]; x }
terms_outcome <- function(x) fifelse(x$forbids_automated %in% "TRUE", "terms forbid automated access",
  fifelse(is.na(x$page_status) | x$page_status != "200", "site refused or challenged the script",
  fifelse(!nzchar(x$policy_url), "site read; it links no terms or policy page; no clause on automated access in the page text",
  fifelse(is.na(x$policy_status) | x$policy_status != "200", "site read; the linked terms or policy page was not served",
  fifelse(as.integer(x$hits) > 0, "terms or policy page read; the matching passages were read and none forbids automated access", "terms or policy page read; no passage matches the search")))))
nj_terms_table <- function() { x <- terms_scan(); if (is.null(x)) return(NULL); x <- x[state == "NJ"]; if (!nrow(x)) return(NULL); x[, county := sub(" County Clerk$", "", site)]; x[, outcome := terms_outcome(x)]; x[] }
outcomes_2026 <- function(fixture = NULL) {
  # fixture (code test only): a named list state -> list(kind, path) that stands in for the uploads; nothing of it
  # is written to output/ (OUT is redirected to substack/analysis/test_2026_path/ in that mode)
  parts <- list(); tab <- list(); cstat <- list()
  # stage 2d (W20): every state row carries its state-level reporting units (units_reporting of units_total; the step 1
  # rule holds the state out when the first is below the second) and, where the file gives one, a contest-level status
  # table (the diagnostic variant). A reader's own status (attr "state_status") comes first; else the precincts columns
  # of its rows; else the README.txt's precinct pair; else the status text's first "x of y".
  add <- function(st, source, files, rows, res, readme = NULL, status = NA_character_, reporting = NA_real_, total = NA_real_, contest_status = NULL) {
    if (is.na(reporting) && !is.null(res) && "precincts_reporting" %in% names(res) && any(is.finite(res$precincts_reporting))) { reporting <- sum(res[, max(precincts_reporting, na.rm = TRUE), by = .(office, dist)]$V1); total <- sum(res[, max(precincts_total, na.rm = TRUE), by = .(office, dist)]$V1) }
    if (is.na(reporting) && !is.null(readme) && !is.na(readme$status)) { p <- readme_precincts(readme$status); reporting <- p[1]; total <- p[2] }
    if (is.na(reporting) && !is.na(status)) { p <- of_pair(status); reporting <- p[1]; total <- p[2] }
    tab[[st]] <<- data.table(state = st, source = source, file = paste(basename(files), collapse = "; "), path = paste(files, collapse = "; "),
                             bytes = sum(file.size(files), na.rm = TRUE), rows = rows, contests = if (is.null(res)) 0L else uniqueN(res[, paste(office, dist)]),
                             downloaded = if (!is.null(readme) && !is.na(readme$downloaded)) readme$downloaded else file_stamp(files),
                             download_time_source = if (!is.null(readme) && !is.null(readme$time_source)) readme$time_source else if (!is.null(readme) && !is.na(readme$downloaded)) "README.txt" else "file timestamp",
                             url = if (!is.null(readme)) readme$url else NA_character_, reporting_status = status, units_reporting = reporting, units_total = total,
                             readme_status = if (!is.null(readme)) readme$status else NA_character_)
    if (!is.null(res) && nrow(res)) parts[[st]] <<- res[, intersect(c("st", "office", "dist", "contest", "candidate", "party", "votes", "precincts_total", "precincts_reporting"), names(res)), with = FALSE]
    if (is.null(contest_status) && !is.null(res) && "precincts_reporting" %in% names(res) && any(is.finite(res$precincts_reporting)))
      contest_status <- res[, .(units_reporting = suppressWarnings(max(precincts_reporting, na.rm = TRUE)), units_total = suppressWarnings(max(precincts_total, na.rm = TRUE))), by = .(st, office, dist)][, `:=`(complete = units_reporting >= units_total, text = paste0("reporting units ", units_reporting, " of ", units_total, " (file)"))]
    if (!is.null(contest_status) && nrow(contest_status)) { contest_status <- copy(contest_status)[is.na(complete), complete := is.finite(reporting) & is.finite(total) & reporting >= total]   # no contest-level status: the state-level statement
      cstat[[st]] <<- contest_status[, .(st, office, dist, units_reporting, units_total, complete, text)] }
  }
  # North Carolina (D11): the S3 zip; the pre-election placeholder (all votes zero) is not scored
  nc_zip <- if (!is.null(fixture$NC)) fixture$NC$path else file.path(CACHE, "nc_results_pct_20261103.zip")
  if (file.exists(nc_zip) && !nc_zip_is_placeholder(nc_zip)) { r <- read_nc_2026(nc_zip); nc_cty <- uniqueN(read_nc_official(nc_zip)$county)
    add("NC", if (is.null(fixture$NC)) "download (D11, download_data.R)" else "fixture: NCSBE 2024 zip (D12) through read_nc_2026", nc_zip, nrow(r), r, status = sprintf("precinct file as posted on the NCSBE S3 bucket, unofficial election-night and next-morning results; %d of 100 counties present; the file carries no precincts-reporting field", nc_cty), reporting = nc_cty, total = 100,
        contest_status = unique(r[, .(st, office, dist)])[, `:=`(units_reporting = NA_real_, units_total = NA_real_, complete = nc_cty >= 100, text = sprintf("no reporting field in the file; %d of 100 counties present", nc_cty))]) }
  else if (file.exists(nc_zip)) { cat("NC: the D11 zip is the pre-election placeholder (every vote zero); not scored\n"); add("NC", "download (D11): placeholder, not scored", nc_zip, 0L, NULL, status = "placeholder before polls open") }
  # Minnesota: the SOS 2026 media files (D24, download_data.R; stage 2b) first; else the D19-layout upload or a file
  # download_data.R fetched from a URL in the README.txt. Alabama (D20 layout): uploads or the README URL.
  mn_media <- file.path(OPEN, c("mn_2026_LegislativeByDistrict.txt", "mn_2026_stsenate.txt", "mn_2026_ushouse.txt"))
  # round 14 (R49): the operator's browser copy of ushouse.txt (uploads/D94; the site's file of 24 November) takes the place of the
  # code's copy of 13 November; the two other media files were listed in the operator's notes and not received, so they stay
  mn_op <- R14_UPL("D94", "^MN_ushouse_.*\\.txt$"); MN_R14 <<- NULL
  if (is.null(fixture) && length(mn_op) && all(file.exists(mn_media))) { a_ <- tryCatch(read_mn_media(mn_media[3]), error = function(e) NULL); b_ <- tryCatch(read_mn_media(mn_op[1]), error = function(e) NULL)
    if (!is.null(b_) && nrow(b_)) { cmp <- if (is.null(a_)) NULL else merge(a_[, .(office, dist, candidate, v_code = votes)], b_[, .(office, dist, candidate, v_op = votes)], by = c("office", "dist", "candidate"), all = TRUE)
      MN_R14 <<- list(file = mn_op[1], rows = nrow(b_), rows_differ = if (is.null(cmp)) NA_integer_ else sum(is.na(cmp$v_code) | is.na(cmp$v_op) | cmp$v_code != cmp$v_op), max_abs_diff = if (is.null(cmp)) NA_real_ else max(c(0, abs(cmp$v_code - cmp$v_op)), na.rm = TRUE))
      cat("MN (round 14): the operator's ushouse.txt of 27 November against the code's copy of 13 November: candidate rows", nrow(b_), "| rows that differ", MN_R14$rows_differ, "| largest difference in votes", MN_R14$max_abs_diff, "\n"); mn_media[3] <- mn_op[1] } }
  mn <- if (!is.null(fixture$MN)) fixture$MN$path else { p <- c(file.path(UPL, "D19", "results_2026.csv"), file.path(UPL, "D19", "mn_2026_general_results_by_precinct.xlsx"), file.path(CACHE, "mn_2026_general_results_by_precinct.xlsx")); p[file.exists(p)][1] }
  if (is.null(fixture) && all(file.exists(mn_media))) {
    r <- read_mn_media(mn_media)
    st_status <- if (!is.null(r) && any(is.finite(r$precincts_reporting))) sprintf("precincts reporting %s of %s (file)", sum(r[, max(precincts_reporting, na.rm = TRUE), by = .(office, dist)]$V1), sum(r[, max(precincts_total, na.rm = TRUE), by = .(office, dist)]$V1)) else "not stated in the file"
    add("MN", if (is.null(MN_R14)) "download (D24, download_data.R): MN SOS election results media files" else "download (D24, download_data.R): MN SOS election results media files; ushouse.txt from the operator's browser copy of 27 November (uploads/D94; round 14)", mn_media, if (is.null(r)) 0L else nrow(r), r, if (is.null(MN_R14)) NULL else list(present = TRUE, downloaded = "2026-11-16 14:46 UTC (LegislativeByDistrict.txt and stsenate.txt, the code's copies); 2026-11-27 21:22:41 UTC (ushouse.txt, the operator's copy)", time_source = "download_data.R fetch time; the operator's notes (NOTES_2026-11-27.txt)", url = "https://electionresults.sos.mn.gov/Select/MediaFiles/Index?ersElectionId=201 (files https://electionresultsfiles.sos.mn.gov/20261103/<name>.txt)", status = NA_character_, text = NA_character_), st_status)
  } else if (!is.na(mn) && file.exists(mn)) { rm_ <- read_upload_readme(file.path(UPL, "D19")); r <- if (grepl("\\.csv$", mn)) convert_upload_file(mn, "MN") else read_mn_xlsx(mn); add("MN", if (is.null(fixture$MN)) "upload D19 (or its URL)" else "fixture: MN SOS 2024 precinct xlsx (D19) through read_mn_xlsx", mn, nrow(r), r, rm_, fcoalesce(rm_$status, "precinct spreadsheet as posted (party totals, no candidate names)")) }
  al <- if (!is.null(fixture$AL)) fixture$AL$path else { p <- c(file.path(UPL, "D20", "results_2026.csv"), file.path(UPL, "D20", "al_2026_general_precinct_results.zip"), list.files(file.path(UPL, "D20"), pattern = "\\.xlsx?$", full.names = TRUE), file.path(CACHE, "al_2026_general_precinct_results.zip")); p[file.exists(p)][1] }   # the operator's file before any cached download (import rule)
  if (!is.na(al) && file.exists(al)) { rm_ <- read_upload_readme(file.path(UPL, "D20"))
    r <- if (grepl("\\.csv$", al)) convert_upload_file(al, "AL") else if (grepl("\\.xlsx?$", al)) read_al_statewide_xlsx(al) else read_al_zip(al)   # stage 2d: the ENR Export Data xlsx (a layout of its own, read_al_statewide_xlsx)
    ss <- attr(r, "state_status")
    add("AL", if (is.null(fixture$AL)) paste0("upload D20 (", tolower(tools::file_ext(al)), ")") else "fixture: AL SOS 2024 precinct zip (D20) through read_al_zip", al, if (is.null(r)) 0L else nrow(r), r, rm_, if (!is.null(ss)) paste0(ss$text, "; README.txt: ", fcoalesce(rm_$status, "")) else fcoalesce(rm_$status, "precinct file as posted"), if (!is.null(ss)) ss$reporting else NA_real_, if (!is.null(ss)) ss$total else NA_real_, attr(r, "contest_status")) }
  # stage 2c (dispatch 17): the public data feeds of the official results applications (D25 to D29), read from
  # substack/data/cache/feeds_2026/ as download_data.R left them (operator authorisation 2026-11-04, BRIEF.md section 8)
  if (is.null(fixture) && dir.exists(FEEDS)) {
    feed_url <- function(u) list(present = TRUE, downloaded = NA_character_, url = u, status = NA_character_, text = NA_character_)
    ga_x <- list.files(FEEDS, pattern = "^ga_report_.*\\.xlsx$", full.names = TRUE); ga_x <- ga_x[order(file.mtime(ga_x), decreasing = TRUE)]; ga_f <- file.path(FEEDS, c("ga_jurisdiction.json", "ga_election.json", "ga_data.json"))   # the newest report file (re-fetched when the count moved)
    if (length(ga_x) && all(file.exists(ga_f))) { r <- tryCatch(read_ga_2026_feed(ga_x[1]), error = function(e) { cat("  GA feed reader error:", conditionMessage(e), "\n"); NULL })
      gcs <- ev_contest_status(ga_f[3], "GA")
      add("GA", "feed (D25, download_data.R): Georgia SOS results application (Enhanced Voting), Total Votes Excel report listed by the election feed", c(ga_x[1], ga_f), if (is.null(r)) 0L else nrow(r), r, feed_url("https://results.sos.ga.gov/results/public/api/jurisdictions/Georgia; .../api/elections/Georgia/<id>; .../api/elections/Georgia/<id>/data; https://results.sos.ga.gov/cdn/results/<jurisdiction id>/<Total Votes Results blob>.xlsx"), ev_status(ga_f[2], ga_f[3]),
          if (is.null(gcs)) NA_real_ else sum(gcs$units_reporting, na.rm = TRUE), if (is.null(gcs)) NA_real_ else sum(gcs$units_total, na.rm = TRUE), gcs) }
    # stage 2d (W20): the version letter of the settings feed selects the office feeds (download_data.R re-fetches D26 on
    # every run while Certified is F and the count is short, so files of both version letters may sit in the cache)
    in_set <- file.path(FEEDS, "in_settings.json"); in_v <- if (file.exists(in_set)) nz(read_feed_json(in_set)$Root$VersionType, "") else ""
    in_f <- list.files(FEEDS, pattern = paste0("^in_OffCatC_[0-9]+_", if (nzchar(in_v)) in_v else "[A-Za-z0-9]+", "\\.json$"), full.names = TRUE); in_c <- file.path(FEEDS, paste0("in_statewideElectionsC_", in_v, ".json"))
    if (length(in_f) && file.exists(in_set) && file.exists(in_c)) { r <- tryCatch(read_in_2026_feed(in_f), error = function(e) { cat("  IN feed reader error:", conditionMessage(e), "\n"); NULL })
      jr <- read_feed_json(in_c)$Root$JurisdictionsReporting; in_pr <- nzn(jr$TOTAL_ALLPRECINCTSREPORTING); in_pt <- nzn(jr$TOTAL_ALLPRECINCTS)
      add("IN", "feed (D26, download_data.R): Indiana Election Division ENR application, office-category feeds (US Representative, State Senator, State Representative)", c(in_f, in_set, in_c), if (is.null(r)) 0L else nrow(r), r, feed_url("https://enr.indianavoters.in.gov/site/data/settings.json; .../data/statewideElectionsC_<version>.json; .../data/OffCatC_<category>_<version>.json"), in_status(in_set, in_c), in_pr, in_pt,
          if (is.null(r)) NULL else unique(r[, .(st, office, dist)])[, `:=`(units_reporting = NA_real_, units_total = NA_real_, complete = NA, text = sprintf("no contest-level status in the feed; state: %s of %s precincts reporting", in_pr, in_pt))]) }
    va_f <- file.path(FEEDS, c("va_jurisdiction.json", "va_election.json", "va_data.json"))
    # round 14 (R49): the operator's browser copies of the election feed and the data feed (uploads/D97, saved unchanged on 27 November)
    # are read in place of the code's copies when their lastUpdated is later (the host refused the code on 21 and 24 November)
    va_op <- c(R14_UPL("D97", "^VA_election_.*\\.json$")[1], R14_UPL("D97", "^VA_data_.*\\.json$")[1]); VA_R14 <<- NULL
    if (!anyNA(va_op) && all(file.exists(va_op))) { lu_op <- nz(read_feed_json(va_op[1])$lastUpdated, ""); lu_code <- if (file.exists(va_f[2])) nz(read_feed_json(va_f[2])$lastUpdated, "") else ""
      VA_R14 <<- list(last_updated_operator = lu_op, last_updated_code = lu_code, used = nzchar(lu_op) && lu_op > lu_code)
      cat("VA (round 14): lastUpdated of the operator's feed files", lu_op, "| of the code's copy", lu_code, "|", if (VA_R14$used) "the operator's files are read" else "the code's copy is kept", "\n")
      if (VA_R14$used) { va_f[2] <- va_op[1]; va_f[3] <- va_op[2] } }
    VA_DATA_FILE <<- va_f[3]
    if (all(file.exists(va_f))) { r <- tryCatch(read_va_2026_feed(va_f[3]), error = function(e) { cat("  VA feed reader error:", conditionMessage(e), "\n"); NULL })
      add("VA", paste0("feed (D27, download_data.R): Virginia Department of Elections results application (Enhanced Voting), data feed (ballot items with summary results)", if (!is.null(VA_R14) && VA_R14$used) "; the election feed and the data feed are the operator's browser copies of 27 November (uploads/D97; round 14)" else ""), va_f, if (is.null(r)) 0L else nrow(r), r, if (!is.null(VA_R14) && VA_R14$used) list(present = TRUE, downloaded = "2026-11-27 21:22:55 UTC; 2026-11-27 21:22:56 UTC", time_source = "the operator's notes (NOTES_2026-11-27.txt)", url = "https://enr.elections.virginia.gov/results/public/api/elections/virginia/2026-November-General; .../2026-November-General/data (saved unchanged in the operator's browser)", status = NA_character_, text = NA_character_) else feed_url("https://enr.elections.virginia.gov/results/public/api/jurisdictions/virginia; .../api/elections/virginia/2026-November-General; .../api/elections/virginia/2026-November-General/data"), ev_status(va_f[2], va_f[3])) }
    for (cs in list(list(st = "SC", id = "D28", src = "South Carolina Election Commission results site (enr-scvotes.org, Clarity), Summary CSV export reports/summary.zip of the 2026 general (election 127300)", url = "https://www.enr-scvotes.org/SC/elections.json; https://www.enr-scvotes.org/SC/127300/current_ver.txt; https://www.enr-scvotes.org/SC/127300/<version>/reports/summary.zip", reader = read_sc_2026_feed),
                    list(st = "IA", id = "D29", src = "Iowa Secretary of State results site (electionresults.iowa.gov, Clarity), Summary CSV export reports/summary.zip of the 2026 General Election (election 127077)", url = "https://electionresults.iowa.gov/IA/elections.json; https://electionresults.iowa.gov/IA/127077/current_ver.txt; https://electionresults.iowa.gov/IA/127077/<version>/reports/summary.zip", reader = read_ia_2026_feed))) {
      z <- file.path(FEEDS, paste0(tolower(cs$st), "_2026_summary.zip")); if (!file.exists(z)) next
      r <- tryCatch(cs$reader(z), error = function(e) { cat("  ", cs$st, "feed reader error:", conditionMessage(e), "\n"); NULL })
      add(cs$st, paste0("feed (", cs$id, ", download_data.R): ", cs$src), c(z, list.files(FEEDS, pattern = paste0("^", tolower(cs$st), "_(elections\\.json|[0-9]+_current_ver\\.txt)$"), full.names = TRUE)), if (is.null(r)) 0L else nrow(r), r, feed_url(cs$url), clarity_status(r, clarity_version_note(cs$st)))
    }
    # revise round 1 (2026-11-06; analysis requests R1 and R2): Texas from the official ENR data file fetched by
    # download_data.R (D38; operator authorisation of 2026-11-06) when present and of a data version at least the operator's
    # file's (version 113, uploads/N02), else the operator's file through the manual-state loop below; Arizona from the
    # Media Export fetched by download_data.R (D39) when present, else the operator's zip (uploads/N05); New Mexico from the
    # SOS site's All Results CSV export (D40). The converters are the ones of section 8c (read_tx_2026_json,
    # read_az_2026_export) and read_nm_2026_csv; nothing in the frozen specification changes.
    tx_f <- file.path(FEEDS, "tx_enr_53815.json"); tx_op <- list.files(file.path(UPL, "N02"), pattern = "\\.json$", full.names = TRUE)
    tx_ver <- function(f) { j <- read_feed_json(f); if (is.null(j) || is.null(j$Version)) NA_real_ else suppressWarnings(as.numeric(str_match(as.character(j$Version), "enr/[0-9]+/([0-9]+)")[1, 2])) }
    TX_VERSIONS <<- list(feed = if (file.exists(tx_f)) tx_ver(tx_f) else NA_real_, operator = if (length(tx_op)) tx_ver(tx_op[1]) else NA_real_)
    # Revise round 6, dispatch 2 (R24; BRIEF section 8, the dispatcher's second limit). Built into the guard for every host,
    # the limit also closes goelect.txelections.civixapps.com: its robots.txt (read by the guard on 2026-11-10 at 16:50 UTC)
    # has groups naming anthropic-ai and Claude-Web with "Disallow: /" (the same managed file as the six hosts R24 names).
    # R24 states the consequence for a closed host: nothing that rests on it is used by the code, and the source rests on
    # the operator's own file. The code's copy of the Texas data file (D38, version 117, fetched 16:02 UTC) is therefore set
    # aside, unread, and Texas is read from the operator's browser copy of 4 November (uploads/N02, version 113). R24 names
    # six hosts and not this one, so the reviewer rules; TX_CODE_COPY=1 (environment) restores the approved reading, and
    # the run made with it is kept beside this one (output/numbers_alt_tx_code_copy.csv; ids txalt_).
    # Revise round 7 (R27; BRIEF section 8 as the operator settled it on 2026-11-12): the Texas results host is OPEN. Its
    # robots.txt lists anthropic-ai and Claude-Web only under Cloudflare's heading "Training crawlers", which closes nothing
    # under the settled wording. The code reads its own fetch of the data file again (D38, the current version); the switch
    # TX_CODE_COPY, the alternative run and the ids txalt_ are retired: there is one run of record. The operator's browser
    # copy of 4 November (uploads/N02, version 113) is the fallback only when the code's copy is absent or older.
    TX_R24 <<- FALSE
    if (!TX_R24 && file.exists(tx_f) && is.finite(TX_VERSIONS$feed) && (is.na(TX_VERSIONS$operator) || TX_VERSIONS$feed >= TX_VERSIONS$operator)) {
      r <- tryCatch(read_tx_2026_json(tx_f), error = function(e) { cat("  TX feed reader error:", conditionMessage(e), "\n"); NULL })
      if (!is.null(r) && nrow(r)) { ss <- attr(r, "state_status")
        cat("TX: the ENR data file fetched by download_data.R (D38) is read: data version", TX_VERSIONS$feed, "| the operator's file of 4 November is version", TX_VERSIONS$operator, "\n")
        add("TX", sprintf("feed (D38, download_data.R): Texas SOS Election Night Returns (Civix) data file of election 53815, data version enr/53815/%s (the operator's browser copy of 4 November, uploads/N02, is version %s and is the fallback)", format(TX_VERSIONS$feed), format(TX_VERSIONS$operator)), tx_f, nrow(r), r, feed_url("https://goelect.txelections.civixapps.com/api-ivis-system/api/s3/enr/election/53815"), ss$text, ss$reporting, ss$total, attr(r, "contest_status")) }
      else cat("TX: the D38 feed file could not be read; the operator's file (uploads/N02) is read instead\n")
    } else if (file.exists(tx_f)) cat("TX: the D38 feed file's data version", TX_VERSIONS$feed, "is older than the operator's", TX_VERSIONS$operator, "; the operator's file is read\n")
    # revise round 2 (R9; W32): the election status feed is no longer requested or read; the status, the time (createdAt) and
    # the completeness (per-county precincts reporting of participating per contest; the reporting status per ballot group)
    # all come from the Media Export's own fields (read_az_2026_export). The export carries them (az_export_reporting_fields).
    az_x <- file.path(FEEDS, "az_export-110326GeneralElection.json")
    if (file.exists(az_x)) {
      r <- tryCatch(read_az_2026_export(az_x), error = function(e) { cat("  AZ export reader error:", conditionMessage(e), "\n"); NULL })
      if (!is.null(r) && nrow(r)) { ss <- attr(r, "state_status")
        add("AZ", "download (D39, download_data.R): Arizona SOS results application (Enhanced Voting), the page's Media Export JSON download (the operator's zip of 4 November, uploads/N05, is the fallback); status and completeness from the export's own fields, no feed requested (W32)", az_x, nrow(r), r, feed_url("https://app.enhancedvoting.com/cdn/results/Arizona/export-110326GeneralElection.json"), paste0(ss$text, "; file fetched (local copy time) ", file_stamp(az_x), "; no election feed read (W32)"), ss$reporting, ss$total, attr(r, "contest_status")) }
      else cat("AZ: the D39 export could not be read; the operator's zip (uploads/N05) is read instead\n")
    }
    nm_f <- file.path(OPEN, "nm_2026_media_all_results.csv")
    if (file.exists(nm_f)) {
      r <- tryCatch(read_nm_2026_csv(nm_f), error = function(e) { cat("  NM export reader error:", conditionMessage(e), "\n"); NULL })
      if (!is.null(r) && nrow(r)) { ss <- attr(r, "state_status"); nm_t <- file.path(FEEDS, "nm_fetched_time.txt")
        add("NM", "download (D40, download_data.R): New Mexico Secretary of State results site (electionresults.sos.nm.gov), Media/Results Exports page, All Results CSV", nm_f, nrow(r), r, list(present = TRUE, downloaded = if (file.exists(nm_t)) trimws(readLines(nm_t, warn = FALSE)[1]) else NA_character_, time_source = "download_data.R fetch time (nm_fetched_time.txt)", url = "https://electionresults.sos.nm.gov/resultsCSV.aspx?text=All&type=STATE&map=CTY", status = NA_character_, text = NA_character_), ss$text, ss$reporting, ss$total, attr(r, "contest_status")) }
      else cat("NM: the D40 export could not be read\n")
    }
  }
  # revise round 5 (2026-11-10; analysis request R15; BRIEF section 8, New Jersey added): the 15 county exports fetched by
  # download_data.R (substack/data/cache/feeds_2026/nj_counties/, D41 to D55). County by county the code's fetch is read
  # when it is present and the county converter reads a U.S. House contest from it; otherwise the operator's file of
  # 6 November (uploads/N09/NJ/) stands for that county, with the reason recorded. The operator's 15 files are read once
  # on their own first, because the spot check table (NJ_SPOTCHECK) was transcribed from them.
  nj_code_dir <- file.path(FEEDS, "nj_counties"); nj_op_dir <- file.path(UPL, UPLOAD_DIRS[["NJ"]]); nj_pat <- "^NJ_.*\\.(zip|csv|pdf)$"
  if (is.null(fixture) && dir.exists(nj_code_dir) && length(list.files(nj_code_dir, pattern = nj_pat))) {
    op <- list.files(nj_op_dir, pattern = nj_pat, full.names = TRUE); cf <- list.files(nj_code_dir, pattern = nj_pat, full.names = TRUE); cf <- cf[!grepl("^NJ_.*_new\\.zip$|^new_", basename(cf))]
    meta <- if (file.exists(file.path(nj_code_dir, "nj_code_fetch_meta.csv"))) fread(file.path(nj_code_dir, "nj_code_fetch_meta.csv"), colClasses = "character") else data.table(county = character(), version = character(), fetched_utc = character(), last_modified = character(), url = character(), sha256 = character())
    nj_sc_op <- NULL; if (length(op)) { invisible(tryCatch(read_nj_2026_county_files(op), error = function(e) NULL)); if (!is.null(NJ_IMPORT)) { nj_sc_op <- NJ_IMPORT$spotcheck; NJ_IMPORT_OPERATOR <<- NJ_IMPORT } }
    one <- function(f, cty) { ext <- tolower(tools::file_ext(f)); tryCatch(if (ext == "zip") read_nj_clarity_county(f, cty) else if (ext == "pdf") read_nj_pdf_county(f, cty) else read_nj_lvt_csv(f, cty), error = function(e) NULL) }
    sha <- function(f) if (requireNamespace("digest", quietly = TRUE)) digest::digest(file = f, algo = "sha256") else NA_character_
    # Revise round 6 (2026-11-10; R19, deferred fix D10, ruling W47): the terms or policy page of each county site was read
    # by download_data.R (output/terms_scan_2026.csv). No county's terms forbid automated access. For six counties the County
    # Clerk's own site refused or challenged the script, so their terms could not be read. W47 decides only the case of
    # terms that forbid; of the two readings (keep the code's fetch, or return to the operator's file) the more cautious
    # one is applied here until the reviewer rules: these counties are read from the operator's file of 6 November and the
    # code's fetch of round 5 stays in the cache unread. NJ_TERMS_UNREAD_TO_OPERATOR <- FALSE restores the round 5 choice.
    NJ_TERMS_UNREAD_TO_OPERATOR <- TRUE
    nj_tt <- nj_terms_table(); nj_unread <- if (NJ_TERMS_UNREAD_TO_OPERATOR && !is.null(nj_tt)) nj_tt[outcome %in% c("site refused or challenged the script", "terms forbid automated access")]$county else character()
    # Revise round 6, dispatch 2 (R24; BRIEF section 8, the dispatcher's second limit): a county whose terms could only be
    # read on a host that its robots.txt closes to the code (output/terms_scan_2026.csv, column second_limit; the record is
    # output/second_limit_2026.csv) rests on the operator's file of 6 November: Salem (the County's legal statement sits on
    # www.salemcountynj.gov) and Cumberland (the Clerk's site ccclerknj.com and cumberlandcountyclerknj.gov).
    nj_closed2 <- if (!is.null(nj_tt) && "second_limit" %in% names(nj_tt)) nj_tt[!is.na(second_limit) & nzchar(second_limit)] else NULL
    og <- rbindlist(lapply(names(NJ_COUNTY_FIPS), function(cty) {
      c1 <- cf[nj_county_of_file(cf) == cty]; o1 <- op[nj_county_of_file(op) == cty]; m <- meta[county == cty]
      reason <- ""; use <- NA_character_
      if (length(c1) && !is.null(nj_closed2) && cty %in% nj_closed2$county && length(o1)) reason <- sprintf("R24 (the dispatcher's second limit): the county site's terms could only be read on %s, whose robots.txt closes it to the code; the code's fetch is set aside and the county rests on the operator's file of 6 November", nj_closed2[county == cty]$second_limit[1])
      else if (length(c1) && cty %in% nj_unread && length(o1)) reason <- "D10 (W47): the County Clerk's site refused or challenged the script, so its terms could not be read; the code's fetch of round 5 is set aside (the more cautious reading, for the reviewer's ruling)"
      else if (length(c1)) { r <- one(c1[1], cty); house <- !is.null(r) && nrow(r) && any(nj_office_of(r$contest) == "US HOUSE", na.rm = TRUE)
        if (house) use <- c1[1] else reason <- if (tolower(tools::file_ext(c1[1])) == "pdf" && sum(nchar(tryCatch(pdftools::pdf_text(c1[1]), error = function(e) ""))) == 0) "the PDF the county page lists now is a scan without a text layer, which the converter cannot read" else "the code's fetch holds no U.S. House contest the converter reads" }
      else reason <- "no code fetch on disk (the county site refused the code or the fetch failed)"
      if (is.na(use) && length(o1)) use <- o1[1]
      data.table(county = cty, origin = if (!is.na(use) && length(c1) && use == c1[1]) "code" else if (!is.na(use)) "operator" else "none", reason = reason, file = use, version = if (nrow(m)) m$version[1] else NA_character_, fetched_utc = if (nrow(m)) m$fetched_utc[1] else NA_character_,
                 last_modified = if (nrow(m)) m$last_modified[1] else NA_character_, url = if (nrow(m)) m$url[1] else NA_character_, code_file_sha256 = if (length(c1)) sha(c1[1]) else NA_character_, operator_file_sha256 = if (length(o1)) sha(o1[1]) else NA_character_) }))
    og[, identical_to_operator_file := !is.na(code_file_sha256) & !is.na(operator_file_sha256) & code_file_sha256 == operator_file_sha256]
    cat("NJ (round 5): county files chosen, the code's fetch or the operator's file:\n"); print(og[, .(county, origin, reason = substr(reason, 1, 60), version = substr(version, 1, 30), fetched_utc, identical_to_operator_file)])
    use_f <- og[origin != "none"]$file
    r <- tryCatch(read_nj_2026_county_files(use_f, origin = og[origin != "none"]), error = function(e) { cat("  NJ reader error:", conditionMessage(e), "\n"); NULL })
    if (!is.null(r) && nrow(r)) { if (!is.null(nj_sc_op)) NJ_IMPORT$spotcheck <<- nj_sc_op; NJ_IMPORT$origin <<- og
      ss <- attr(r, "state_status"); rm_op <- read_upload_readme(nj_op_dir); ft <- sort(og[origin == "code" & !is.na(fetched_utc)]$fetched_utc)
      add("NJ", sprintf("download and feed (D41 to D55, download_data.R, revise round 5): the county exports, %d fetched by the code on 2026-11-10 and %d the operator's files of 2026-11-06 (uploads/N09/NJ/: %s)", sum(og$origin == "code"), sum(og$origin == "operator"), paste(og[origin == "operator"]$county, collapse = ", ")),
          use_f, nrow(r), r, list(present = TRUE, downloaded = paste0(if (length(ft)) paste0(ft[1], " to ", ft[length(ft)], " (", length(ft), " code fetches)") else "", if (any(og$origin == "operator")) paste0("; operator's files: ", fcoalesce(rm_op$downloaded, "2026-11-06")) else ""), time_source = "download_data.R fetch times (nj_code_fetch_meta.csv); the operator's log for the operator's files",
                                 url = "https://results.enr.clarityelections.com/NJ/<County>/<election>/current_ver.txt and .../<version>/reports/summary.zip (eleven counties); https://www.livevoterturnout.com/ENR/salemnjenr/13/summary_13.csv; the newest results PDF the Hunterdon, Sussex and Warren clerks' pages list", status = NA_character_, text = NA_character_),
          ss$text, ss$reporting, ss$total, attr(r, "contest_status")) }
  }
  # revise round 6 (2026-11-10; analysis request R21; BRIEF section 8, county sources added): Pennsylvania by county. The
  # county files fetched by download_data.R (substack/data/cache/feeds_2026/pa_counties/, D57 onward) are summed by
  # district; a district is imported only when every county it intersects is present. Pennsylvania stays held out at the
  # state level (step 1) while a county of the needed districts is missing: the state's "file" is the set of county files.
  pa_dir <- file.path(FEEDS, "pa_counties"); pa_pat <- "^PA_.+_summary\\.(csv|pdf|zip|json)$"
  if (is.null(fixture) && dir.exists(pa_dir) && exists("COUNTY_NEEDED") && length(list.files(pa_dir, pattern = pa_pat))) {
    pf <- c(list.files(pa_dir, pattern = pa_pat, full.names = TRUE), R14_UPL("D98", "^PA_.+_official_results_.*\\.xlsx$")); pm <- if (file.exists(file.path(pa_dir, "pa_code_fetch_meta.csv"))) fread(file.path(pa_dir, "pa_code_fetch_meta.csv"), colClasses = "character") else NULL
    r <- tryCatch(read_pa_2026_county_files(pf, COUNTY_NEEDED[state == "PA"], pm), error = function(e) { cat("  PA county reader error:", conditionMessage(e), "\n"); NULL })
    if (!is.null(r) && nrow(r)) { ss <- attr(r, "state_status"); ft <- if (!is.null(pm)) sort(pm$fetched_utc) else character()
      add("PA", sprintf("county route (D57 to D62, D64 to D78 and D82 to D88, download_data.R, revise rounds 6 and 7): %d county results files fetched by the code between 2026-11-10 and 2026-11-12 from the results sources the official county election offices' own pages link (%s)", PA_IMPORT$files, paste(PA_IMPORT$counties_read, collapse = ", ")),
          pf, nrow(r), r, list(present = TRUE, downloaded = if (length(ft)) paste0(ft[1], " to ", ft[length(ft)], " (", length(ft), " code fetches)") else NA_character_, time_source = "download_data.R fetch times (pa_code_fetch_meta.csv)", url = if (!is.null(pm)) paste(pm$url, collapse = "; ") else NA_character_, status = NA_character_, text = NA_character_),
          ss$text, ss$reporting, ss$total, attr(r, "contest_status")) }
  }
  # revise round 6, dispatch 2 (R22): Wisconsin (and Michigan, where no county file could be read) by county, with the same
  # reader and the same rules; the state is held out at the state level while a county of the needed districts is missing
  # round 14 (R49): Michigan from the Department of State's vote history "Election Data" file (uploads/D93; the operator's browser
  # download of 27 November; marked OFFICIAL, 83 of 83 counties). An official state file: Michigan is read like every other state.
  mi_f <- R14_UPL("D93", "^MI_votehistory_.*\\.txt$")
  if (is.null(fixture) && length(mi_f)) { r <- tryCatch(read_mi_votehistory(mi_f[1]), error = function(e) { cat("  MI reader error:", conditionMessage(e), "\n"); NULL })
    if (!is.null(r) && nrow(r)) { ss <- attr(r, "state_status"); rm_ <- read_upload_readme(file.path(UPL, "D93"))
      add("MI", "upload D93 (round 14): Michigan Department of State, vote history Election Data file of the 3 November 2026 general election (the operator's browser download of 27 November; tab-delimited, by county)", mi_f[1], nrow(r), r,
          list(present = TRUE, downloaded = "2026-11-27 21:21:20 UTC", time_source = "the operator's notes (NOTES_2026-11-27.txt)", url = "https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026 (Data tab, Election Data: /VoteHistory/GetElectionResultFile?electionId=707)", status = NA_character_, text = NA_character_),
          ss$text, ss$reporting, ss$total, attr(r, "contest_status")) } }
  for (S_ in c("WI", "MI")) { if (S_ %in% names(tab)) next; cdir <- file.path(FEEDS, paste0(tolower(S_), "_counties")); cpat <- sprintf("^%s_.+_summary\\.(csv|pdf|zip|json)$", S_)
    if (is.null(fixture) && dir.exists(cdir) && exists("COUNTY_NEEDED") && length(list.files(cdir, pattern = cpat))) {
      cf_ <- list.files(cdir, pattern = cpat, full.names = TRUE); cmf <- file.path(cdir, paste0(tolower(S_), "_code_fetch_meta.csv")); cm_ <- if (file.exists(cmf)) fread(cmf, colClasses = "character") else NULL
      r <- tryCatch(read_pa_2026_county_files(cf_, COUNTY_NEEDED[state == S_], cm_, S = S_), error = function(e) { cat(" ", S_, "county reader error:", conditionMessage(e), "\n"); NULL })
      if (!is.null(r) && nrow(r)) { ss <- attr(r, "state_status"); ft <- if (!is.null(cm_)) sort(cm_$fetched_utc) else character(); ci_ <- COUNTY_IMPORT[[S_]]
        add(S_, sprintf("county route (%s, download_data.R, revise round 6, dispatch 2): %d county results files fetched by the code on 2026-11-10 from the results files the county governments' own election pages link (%s)", if (!is.null(cm_)) paste(sort(unique(cm_$id)), collapse = ", ") else "", ci_$files, paste(ci_$counties_read, collapse = ", ")),
            cf_, nrow(r), r, list(present = TRUE, downloaded = if (length(ft)) paste0(ft[1], " to ", ft[length(ft)], " (", length(ft), " code fetches)") else NA_character_, time_source = "download_data.R fetch times (the state's code_fetch_meta.csv)", url = if (!is.null(cm_)) paste(cm_$url, collapse = "; ") else NA_character_, status = NA_character_, text = NA_character_),
            ss$text, ss$reporting, ss$total, attr(r, "contest_status")) } } }
  # the manual states (N02 to N09); a state already read from a feed is not read again from an upload
  for (st in names(STATE_READERS)) {
    if (st %in% names(tab)) next
    dir <- if (!is.null(fixture[[st]])) fixture[[st]]$path else file.path(UPL, UPLOAD_DIRS[[st]])
    # round 14 (R49): Ohio's workbook and New York's three pages as the operator downloaded them on 27 November (uploads/D95, D96)
    r14_dir <- c(OH = "D95", NY = "D96"); if (is.null(fixture[[st]]) && st %in% names(r14_dir) && length(R14_UPL(r14_dir[[st]], "\\.(xlsx|html)$"))) dir <- file.path(UPL, r14_dir[[st]])
    if (!dir.exists(dir)) next
    rm_ <- read_upload_readme(dir)
    r <- tryCatch(STATE_READERS[[st]](dir), error = function(e) { cat("  ", st, "reader error:", conditionMessage(e), "\n"); NULL })
    fs <- list.files(dir, full.names = TRUE, recursive = TRUE); fs <- fs[!grepl("README|\\.gitkeep$", basename(fs), ignore.case = TRUE)]
    if (!length(fs)) next
    if (is.null(r)) { cat("  ", st, ": file present but no converter could read it (", paste(basename(fs), collapse = "; "), "); excluded\n"); add(st, "upload: present, not converted (excluded)", fs, 0L, NULL, rm_, "not converted"); next }
    ss <- attr(r, "state_status")   # stage 2d: the converter's own reading of the file's reporting status, with the README.txt's beside it
    st_status <- if (!is.null(ss)) paste0(ss$text, if (!is.na(rm_$status)) paste0("; README.txt: ", rm_$status) else "") else if (!is.na(rm_$status)) rm_$status else if ("precincts_reporting" %in% names(r) && any(is.finite(r$precincts_reporting))) sprintf("precincts reporting %s of %s (file)", sum(r[, max(precincts_reporting, na.rm = TRUE), by = .(office, dist)]$V1), sum(r[, max(precincts_total, na.rm = TRUE), by = .(office, dist)]$V1)) else "not stated in the file"
    add(st, if (is.null(fixture[[st]])) paste0("upload ", sub(paste0("^", UPL, "/"), "", dir), " (", fixture_label(fs), ")") else fixture[[st]]$kind, if (is.null(attr(r, "files"))) fs else attr(r, "files"), nrow(r), r, rm_, st_status, if (!is.null(ss)) ss$reporting else NA_real_, if (!is.null(ss)) ss$total else NA_real_, attr(r, "contest_status"))
  }
  # stage 2b: every treated state without a file gets a row naming the official page tried and why it failed
  if (is.null(fixture)) for (st in setdiff(names(NOT_OBTAINED_2026), names(tab))) add(st, paste0("not obtained: ", NOT_OBTAINED_2026[[st]]), character(), 0L, NULL, NULL, "no file")
  list(res = if (length(parts)) rbindlist(parts, fill = TRUE) else NULL, states = if (length(tab)) rbindlist(tab, fill = TRUE) else data.table(),
       contests = if (length(cstat)) rbindlist(cstat, fill = TRUE) else data.table(st = character(), office = character(), dist = integer(), units_reporting = numeric(), units_total = numeric(), complete = logical(), text = character()))
}
# Stage 2b (2026-11-04, operator override of the import step: no operator file; the pipeline gathers what official sites
# offer as downloads). What each official site returned to a plain GET on 2026-11-04 (download_data.R TEST_2026 rows,
# output/download_tests_2026.csv); no challenge, CAPTCHA or robot check was worked around, no HTML page was parsed for
# results, no undocumented JSON endpoint was called.
# Stage 2c (dispatch 17, 2026-11-04 about 17:05 to 17:20 UTC): GA, IN, VA, SC and IA now come from the official results
# applications' public data feeds (D25 to D29, section 8b); the plain downloads of MI, NM, AL, OH, NJ, TX and PA were
# retried (download_data.R TEST_2026 rows); Shelby County's feed (TN) fails the county-coverage test for the controls.
# Revise round 1 (2026-11-06, analysis requests R1, R2, R5): every official page was re-tested (download_data.R TEST_2026
# rows, output/download_tests_2026.csv); the texts below record the 2026-11-06 result for the states still not obtained.
NOT_OBTAINED_2026 <- c(
  TX = "https://results.texas-election.com/ (SOS Election Night Returns) answers a Cloudflare challenge, HTTP 403; the Capitol Data Portal still has no 2026_general package (CKAN package_show HTTP 404, re-tested 2026-11-04 about 17:08 UTC); the treated and control districts span 216 counties, so county files were not attempted",
  PA = "https://www.electionreturns.pa.gov/ReportCenter/Reports (the Report Center, behind Imperva) gives the code no file: it answered HTTP 200 with an HTML page that holds no file link the code may follow on 2026-11-07 and again on 2026-11-10 (the operator's browser met the Imperva check on 2026-11-06); the DOS election data page https://www.pa.gov/agencies/dos/resources/voting-and-elections-resources/voting-and-election-statistics/election-data (re-read 2026-11-10) lists the 2026 primary bulk files only; the DOS Current Elections Data page https://www.pa.gov/agencies/vote/elections/elections-data (found 2026-11-10) offers the 2026 general ballot-counting status report (a PDF of 2026-11-06: 9,065 of 9,065 precincts reported; no contest results) and no returns file; the certified 2026 general precinct file comes later (the 2024 file was posted 29 Jan 2025)",
  WI = "https://elections.wi.gov/elections/election-results and .../election-results/2026 answer a Cloudflare challenge, HTTP 403 (again 2026-11-10); the WEC posts its county-by-county workbook after the canvass (certification by 1 December); the treated and control districts span 66 counties",
  AZ = "https://results.arizona.vote/ answers a Cloudflare challenge, HTTP 403; the canvass PDF (apps.azsos.gov) is posted in late November",
  MI = "https://mielections.us/election/results/2026GEN_CENR.html and its county data file DATA/2026GEN_MI_CENR_BY_COUNTY.xls do not answer from this network (the connection is reset after 10 seconds; again 2026-11-10); the SOS page https://www.michigan.gov/sos/elections/election-results-and-data (found 2026-11-10, HTTP 200) links the 11-3-2026 election to https://mvic.sos.state.mi.us/votehistory/Index?type=C&electionDate=11-3-2026, which answers a Cloudflare challenge, HTTP 403",
  NM = "https://electionresults.sos.state.nm.us/ (the retired address) returns connection reset by peer; the current address https://electionresults.sos.nm.gov/ is read as D40 when its All Results CSV export was fetched",
  NY = "https://nyenr.elections.ny.gov/, https://elections.ny.gov/2026ElectionResults.html and https://elections.ny.gov/election-results answer a Cloudflare challenge, HTTP 403 (again 2026-11-10); the State BOE posts certified xlsx in December",
  OK = "https://results.okelections.gov/OKER/?elecDate=20261103 (the current address, W30) and https://results.okelections.us/OKER/?elec_dt=20261103 both answer HTTP 403 Forbidden to the code (again 2026-11-10); the State Election Board's own pages (https://oklahoma.gov/elections/elections-results/election-results/2026-election-results/november-general-election.html, found 2026-11-10, HTTP 200) carry the Board's notices and one link, to that results application, and no results file; the Board certifies state and federal results on 2026-11-10",
  AL = "https://www2.alabamavotes.gov/electionnight/statewideresultsbycontest.aspx still shows 'Results Coming Soon' and its Export Data link is still an ASP.NET form postback (javascript:__doPostBack), not a plain file link (re-read 2026-11-04 about 17:08 UTC); the SOS election data page (https://www.sos.alabama.gov/alabama-votes/voter/election-data) lists the 2026 primary and runoff files only; the general precinct zip (D20 layout) is posted in December",
  OH = "https://www.ohiosos.gov/elections/election-results-and-data/ and https://liveresults.ohiosos.gov/ again return the SOS website maintenance page, HTTP 403 (re-tried 2026-11-04 about 17:08 UTC)",
  TN = "https://sos.tn.gov/elections/results HTTP 403; the Shelby County Election Commission application (app.enhancedvoting.com/results/public/shelby-county-tn, an allowed feed under BRIEF.md section 8) was not used: the treated seats HD-85 and SD-29 lie in Shelby County (47157) but their matched controls HD-28, HD-15, HD-90, SD-11, SD-5 and SD-17 lie in Hamilton (47065), Knox (47093), Anderson (47001) and Wilson (47189) counties, so the county-coverage test fails for the controls",
  NJ = "https://www.nj.gov/state/elections/election-results.shtml re-read 2026-11-06: no 2026 general results file posted (only the writ of election); the page says the Division of Elections does not post running results on election night; official results are posted in December; from revise round 2 (2026-11-06) the operator's county files under uploads/N09/NJ/ are read instead (section 8d), so this text applies only when they are absent")
# Revise round 5 (2026-11-10; analysis request R16; BRIEF section 8 as changed that day): the robot-check clause was lifted,
# so each official results host behind a bot-protection service was called by download_data.R with the plain client
# string (robots.txt first, as the terms check; then the results address when the host answered). What each host
# answered is read from output/requests_round5_log.csv and added to the state's text; a host that refused twice on the
# day is not asked again. Nothing was obtained this way on 2026-11-10 (r16_hosts_answered_n).
R16_LOG <- if (file.exists(file.path("substack/analysis/output", "requests_round5_log.csv"))) fread(file.path("substack/analysis/output", "requests_round5_log.csv"), colClasses = "character", sep = ",") else NULL
r16_text <- function(st_) { if (is.null(R16_LOG)) return(""); x <- R16_LOG[id == "R16" & state == st_ & requested == "TRUE"]; if (!nrow(x)) return("")
  x[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]
  y <- x[, .(txt = paste0(host[1], ": ", paste(unique(paste0(fifelse(grepl("robots", what), "robots.txt", "the results address"), " answered ", fifelse(refused == "TRUE", answer, paste0("HTTP ", status)), fifelse(refused == "TRUE" & !is.na(status) & nzchar(status), paste0(" (HTTP ", status, ")"), ""))), collapse = ", then "), " at ", paste(substr(requested_utc, 12, 19), collapse = " and "), " UTC")), by = host]
  paste0("; revise round 5 (2026-11-10, the robot-check clause lifted; the plain client string, no check passed): ", paste(y$txt, collapse = "; "), "; the host was not asked again") }
for (st_ in intersect(c("PA", "WI", "MI", "NY", "OK", "OH", "TN"), names(NOT_OBTAINED_2026))) NOT_OBTAINED_2026[[st_]] <- paste0(NOT_OBTAINED_2026[[st_]], r16_text(st_))
# revise round 6 (2026-11-10, R20): the county route, state by state, for the states still without a file
R20_ROUTE_TEXT <- c(
  WI = "; revise round 6 (the county route, BRIEF section 8 of 2026-11-10): the 18 needed districts cover 66 counties; the Elections Commission's site, which holds the list of county clerks, refused the script twice on 2026-11-10, so no county site was confirmed from the official list and none was requested (output/county_map_2026.csv)",
  MI = "; revise round 6 (the county route): the 12 needed districts cover 21 counties; the county clerk directory sits on mvic.sos.state.mi.us, which refused the script twice on 2026-11-10, and the SOS page on www.michigan.gov links no list of county clerks, so no county site was confirmed and none was requested (output/county_map_2026.csv)",
  OK = "; revise round 6 (the county route): the 11 needed districts cover 54 counties; the State Election Board's list of county election boards (oklahoma.gov, read by the script) names no county site: the county boards are offices of the State Election Board and results are published only by its own application, which refuses the script (output/county_map_2026.csv)")
for (st_ in intersect(names(R20_ROUTE_TEXT), names(NOT_OBTAINED_2026))) NOT_OBTAINED_2026[[st_]] <- paste0(NOT_OBTAINED_2026[[st_]], R20_ROUTE_TEXT[[st_]])
fixture_label <- function(fs) paste(unique(tolower(tools::file_ext(fs))), collapse = ",")
# -- the MANIFEST row template (D23 onward) for each imported state, written to output/manifest_rows_2026.md for the
#    dispatcher (the real rows are written only when the operator's files exist) --
manifest_rows_template <- function(states_tab, first_id = 24) {
  if (!nrow(states_tab)) return(character())
  provider <- c(TX = "Texas Secretary of State, Election Night Returns", PA = "Pennsylvania Department of State, Election Returns Report Center", GA = "Georgia Secretary of State, Election Results (Enhanced Voting)", AZ = "Arizona Secretary of State, results.arizona.vote", OH = "Ohio Secretary of State, Election Results and Data", IN = "Indiana Election Division, Election Night Reporting", WI = "Wisconsin Elections Commission (county canvass or WEC ward file)", MI = "Michigan Department of State, mielections.us", NY = "New York State Board of Elections", OK = "Oklahoma State Election Board", IA = "Iowa Secretary of State", NM = "New Mexico Secretary of State (Clarity)", TN = "Tennessee Secretary of State", SC = "South Carolina Election Commission (enr-scvotes.org, Clarity)", VA = "Virginia Department of Elections", NJ = "New Jersey Division of Elections", NC = "North Carolina State Board of Elections (S3 precinct zip)", MN = "Minnesota Secretary of State", AL = "Alabama Secretary of State")
  landing <- c(TX = "https://goelect.txelections.civixapps.com/ivis-enr-ui/races", PA = "https://www.electionreturns.pa.gov/ReportCenter/Reports", GA = "https://results.sos.ga.gov/results/public/Georgia", AZ = "https://app.enhancedvoting.com/results/public/Arizona/elections/110326GeneralElection", OH = "https://www.ohiosos.gov/elections/election-results-and-data/", IN = "https://enr.indianavoters.in.gov/", WI = "https://elections.wi.gov/elections/election-results", MI = "https://mielections.us/election/results/", NY = "https://elections.ny.gov/", OK = "https://results.okelections.us/", IA = "https://electionresults.iowa.gov/", NM = "https://electionresults.sos.nm.gov/", TN = "https://sos.tn.gov/elections/results", SC = "https://scvotes.gov/elections-statistics/election-results/", VA = "https://results.elections.virginia.gov/", NJ = "https://www.nj.gov/state/elections/election-information-results.shtml", NC = "https://er.ncsbe.gov/downloads.html", MN = "https://www.sos.mn.gov/elections-voting/election-results/", AL = "https://www.sos.alabama.gov/alabama-votes/voter/election-data")
  rows <- character()
  for (i in seq_len(nrow(states_tab[rows > 0]))) {
    s <- states_tab[rows > 0][i]
    dl <- grepl("^download", s$source); fd <- grepl("^feed", s$source)
    rows <- c(rows, sprintf("| D%d | %s 2026 general election results, unofficial as published by the state office (%s) | %s | %s (%s %s; converted in analysis.R by %s) | %s public record (terms as stated on the landing page) | OPEN (%s) | %s kB | %s | %s | %s (%s); reporting status: %s |",
      first_id + i - 1L, s$state, s$source, landing[[s$state]], fcoalesce(s$url, if (dl) "direct file URLs in download_data.R" else "URL as given in the operator's README.txt"), if (dl || fd) "fetched by download_data.R to" else "operator download placed at", s$path, paste0("read_", tolower(s$state), "_2026", if (fd) "_feed (section 8b)" else " / converters of section 8"), s$state, if (fd) "public data feed of the official results application, operator authorisation 2026-11-04 (BRIEF §8)" else if (dl) "direct file" else "operator download as the fetch", round(s$bytes / 1000), if (fd) "cache (substack/data/cache/feeds_2026/)" else if (dl) "open or cache" else "uploads", if (fd) "public data feed" else if (dl) "direct file" else "manual download", s$downloaded, s$download_time_source, s$reporting_status))
  }
  rows
}
# a candidate listed on several party lines (New York fusion ballots; MEDSL party_simplified blank on some rows) is
# one candidate: votes summed, party the major party among the candidate's lines (as contests_from does for baselines)
collapse_fusion <- function(res) {
  keep <- intersect(c("contest"), names(res))
  res[, .(party = if (any(party == "DEMOCRAT")) "DEMOCRAT" else if (any(party == "REPUBLICAN")) "REPUBLICAN" else "OTHER", votes = sum(votes)), by = c("st","office","dist", keep, "candidate")]
}
score_outcome <- function(units, res, completeness = NULL) {
  # res: canonical long results for the outcome year; computes the incumbent's share, defeat, open seat.
  # completeness: optional table (st, office, dist, out_complete) from the county-coverage test of the outcome
  # file; an incomplete outcome contest gives out_share NA (the unit stays in the defeat rates).
  # winner_last may hold several surnames separated by "|" (roster units of two-member districts).
  # Winning: the top n_win candidates win (n_win = 2 in Arizona's two-member house districts, else 1). An incumbent on
  # the ballot is defeated when not among the winners; an open seat when no winner belongs to the incumbent party.
  if (is.null(res) || nrow(res) == 0) return(units)
  res <- copy(res)[, votes := fcoalesce(as.numeric(votes), 0)]
  res[, candidate := clean_name(candidate)]   # W17
  res <- res[!grepl(PSEUDO_RE, toupper(candidate))]
  res[, party := fifelse(party %in% c("DEMOCRAT","REPUBLICAN"), party, "OTHER")]
  res <- collapse_fusion(res)
  # county commissioner rows carry the contest name; they take the unit's numeric key for that contest (NCC22 dist)
  if ("contest" %in% names(res) && "contest" %in% names(units)) {
    cm <- unique(units[chamber == "county" & !is.na(contest), .(contest, dist_u = dist)])
    res <- merge(res, cm, by = "contest", all.x = TRUE); res[!is.na(dist_u), dist := dist_u]; res <- res[!(office == "COUNTY COMMISSIONER" & is.na(dist))]; res[, c("dist_u", "contest") := NULL]
  }
  key <- c("st","office","dist")
  res[, total := sum(votes), by = key]
  setorder(res, -votes)
  res[, rank := seq_len(.N), by = key]
  res[, n_win := fifelse(st == "AZ" & office == "STATE HOUSE", 2L, 1L)]
  res[, cl := last_name(candidate)]
  ct <- res[, .(out_winner = candidate[1], out_winner_party = party[1], out_total = total[1], out_has_dem = any(party == "DEMOCRAT"), out_has_rep = any(party == "REPUBLICAN"),
                out_winners_last = paste(cl[rank <= n_win], collapse = "|"), out_winner_parties = paste(party[rank <= n_win], collapse = "|"),
                out_cands = paste(candidate, collapse = "|"), out_last = paste(cl, collapse = "|"), out_n_cand = .N), by = key]
  units <- merge(units, ct, by = c("st","office","dist"), all.x = TRUE)
  any_in <- function(a, b) !is.na(a) && !is.na(b) && any(strsplit(a, "|", fixed = TRUE)[[1]] %in% strsplit(b, "|", fixed = TRUE)[[1]])
  units[, inc_on_ballot := mapply(any_in, winner_last, out_last)]
  inc_votes <- merge(units[, .(unit_id, st, office, dist, winner_last)], res[, .(st, office, dist, candidate, party, votes, total, cl)],
                     by = c("st","office","dist"), allow.cartesian = TRUE)[mapply(any_in, cl, winner_last), .(inc_votes = sum(votes), tot = total[1]), by = unit_id]
  units <- merge(units, inc_votes, by = "unit_id", all.x = TRUE)
  units[, out_share := fifelse(inc_on_ballot, inc_votes / tot, NA_real_)]
  if (!is.null(completeness)) {
    units <- merge(units, completeness, by = c("st","office","dist"), all.x = TRUE)
    units[chamber == "county", out_complete := TRUE]
    units[is.na(out_complete) & !is.na(out_winner), out_complete := FALSE]
    units[out_complete == FALSE, out_share := NA_real_]
  } else units[, out_complete := !is.na(out_winner)]
  units[, open_seat := !is.na(out_winner) & !inc_on_ballot]
  units[, inc_won := mapply(any_in, winner_last, out_winners_last)]
  units[, party_won := mapply(any_in, party, out_winner_parties)]
  units[, defeated := fifelse(is.na(out_winner), NA, fifelse(inc_on_ballot, !inc_won, !party_won))]
  units[party == "MIXED" | is.na(party), defeated := NA]   # two-member district with incumbents of both parties: no incumbent party to score
  units[, out_contested := out_has_dem & out_has_rep]
  units[]
}

# =================================================================================================
# 9. THE PRE-REGISTERED LIST (cohort 2026) and its matched controls: written to substack/data/open/
# =================================================================================================
U26 <- build_units("2026")
DROP26 <- attr(U26, "dropped_no_incumbent")
cat("Units in the 2026 universe:", nrow(U26), "| treated (incl. B):", sum(U26$treated), "| dropped for want of any incumbent source:", nrow(DROP26), "\n"); print(DROP26)
print(U26[, .(units = .N, baseline_complete = sum(baseline_complete), roster = sum(grepl("^roster", incumbent_source)), partial_file = sum(grepl("^partial", incumbent_source))), by = .(st, chamber)][order(st, chamber)])
T26 <- U26[treated == TRUE]
# coverage diagnostics: every unit of the universe whose baseline contest exists but fails the test, with the
# missing counties and their share of the district's area (output/coverage_diagnostics.csv)
DIAG <- U26[baseline_present == TRUE & baseline_complete == FALSE & chamber != "county", .(unit_id, st, chamber, dist, treated, n_expected, n_present, missing_counties)]
DIAG[, missing_area_shares := mapply(function(s, ch, d, m) { ms <- strsplit(m, ";")[[1]]; x <- DCX[st == s & chamber == ch & dist == d & county_fips %in% ms]; paste(sprintf("%s:%.4f", x$county_fips, x$area_share), collapse = ";") }, st, chamber, dist, missing_counties)]
DIAG[, max_missing_share := sapply(missing_area_shares, function(z) { v <- as.numeric(sub(".*:", "", strsplit(z, ";")[[1]])); if (length(v)) max(v) else NA_real_ })]
fwrite(DIAG, file.path(OUT, "coverage_diagnostics.csv"))
cat("Incomplete baselines in the universe (contest present, county missing):\n"); print(DIAG[, .(units = .N, max_missing_share_under_1pct = sum(max_missing_share < 0.01), treated = sum(treated)), by = .(st, chamber)][order(st, chamber)])
num("units_universe_2026", nrow(U26), "units", "Seats in the 2026 universe (every TIGER district of a chamber with a 3 Nov 2026 election in the 19 states, US House on unchanged lines, plus the NC commissioner contests) with an incumbent from the baseline file or a roster", "D16,D16b,D07,D08,D12,D18,D22")
num("units_universe_baseline_complete", nrow(U26[baseline_complete == TRUE]), "units", "Seats in the 2026 universe whose baseline contest passes the county-coverage test", "D07,D08,D21,D12,D16")
num("units_dropped_no_incumbent", nrow(DROP26), "units", "Districts of the 2026 universe dropped because neither the baseline file nor the roster names an incumbent (vacancies, roster gaps)", "D18,D22")
num("treated_units_pooled", nrow(T26), "units", "Pre-registered treated units (seats containing a qualifying site), all offices, B rows included", "D01,D02,D07,D08,D16")
num("treated_units_not_B", nrow(T26[treat_flag == "treated"]), "units", "Treated units after dropping B rows (site dated within six months before the window)", "D01,D02")
num("treated_units_B", nrow(T26[treat_flag == "B"]), "units", "Treated units whose every site is flagged B (kept in the main run, dropped in the robustness run)", "D01,D02")
num("treated_units_dem", nrow(T26[party == "DEMOCRAT"]), "units", "Treated units with a Democratic incumbent (baseline winner or roster)", "D07,D08,D18,D22")
num("treated_units_rep", nrow(T26[party == "REPUBLICAN"]), "units", "Treated units with a Republican incumbent (baseline winner or roster)", "D07,D08,D18,D22")
num("treated_units_party_other_or_mixed", nrow(T26[!party %in% c("DEMOCRAT","REPUBLICAN")]), "units", "Treated units whose incumbent is neither Democratic nor Republican, or a two-member district with incumbents of both parties (pooled set only)", "D07,D08,D18")
num("treated_units_contested", nrow(T26[contested_unit == "contested"]), "units", "Treated units with at least one contested site", "sites_manual.csv")
num("treated_units_quiet", nrow(T26[contested_unit == "quiet"]), "units", "Treated units whose sites are all coded quiet", "sites_manual.csv")
num("treated_units_unsearched", nrow(T26[contested_unit == "unsearched"]), "units", "Treated units with an unsearched site only (pooled set, excluded from the contested or quiet split)", "sites_manual.csv")
num("treated_units_lower", nrow(T26[chamber == "lower"]), "units", "Treated state house seats", "D07,D08")
num("treated_units_upper", nrow(T26[chamber == "upper"]), "units", "Treated state senate seats", "D07,D08")
num("treated_units_ushouse", nrow(T26[chamber == "ushouse"]), "units", "Treated US House seats (states with unchanged 2026 lines)", "D21,D07")
num("treated_units_county", nrow(T26[chamber == "county"]), "units", "Treated county commissioner seats (Cherokee and Edgecombe, NC, 2022 contests)", "D12")
num("treated_units_lines_changed", nrow(T26[lines_same == FALSE]), "units", "Treated units excluded from the vote-share estimate because legislative lines changed between the compared elections (kept in defeat rates)", "specification.md")
num("treated_units_base_uncontested", nrow(T26[baseline_complete == TRUE & base_contested == FALSE]), "units", "Treated units with a complete baseline that lacked a major-party opponent (out of vote share, in defeat rates)", "D07,D08,D21")
num("treated_units_baseline_incomplete", nrow(T26[baseline_present == TRUE & baseline_complete == FALSE]), "units", "Treated units whose baseline contest exists in the precinct file but fails the county-coverage test (share and margin NA; incumbent from the roster; in the defeat rates)", "D07,D08,D16")
num("treated_units_baseline_absent", nrow(T26[baseline_present == FALSE]), "units", "Treated units with no baseline contest in any file (incumbent and party from the roster; baseline_contested FALSE; in the defeat rates)", "D07,D08,D18,D22")
num("treated_units_incumbent_from_roster", nrow(T26[grepl("^roster", incumbent_source)]), "units", "Treated units whose incumbent and party come from a roster (Open States D18 for legislatures, House Clerk D22 for the US House) because the baseline contest is absent or incomplete", "D18,D22")
num("treated_units_party_from_roster", nrow(T26[grepl("party from Open States", incumbent_source)]), "units", "Treated units whose baseline winner's party is blank in the precinct file and is taken from the Open States member of the same surname", "D07,D08,D18")
num("treated_units_incumbent_partial_file", nrow(T26[grepl("^partial", incumbent_source)]), "units", "Treated units whose baseline is incomplete and whose district has no roster member, so the partial file's winner stands as incumbent (flagged)", "D07,D08")
num("treated_units_baseline_usable", nrow(T26[baseline_complete == TRUE]), "units", "Treated units with a usable (complete) baseline", "D07,D08,D21,D12")
num("treated_units_voteshare_eligible", nrow(T26[lines_same == TRUE & base_contested == TRUE & baseline_complete == TRUE]), "units", "Treated units eligible for the vote-share estimate before the 2026 ballot is known (same lines, complete baseline, baseline contested)", "D07,D08,D21")
num("treated_units_os_mismatch", nrow(T26[os_match == FALSE]), "units", "Treated units (baseline-file incumbents) whose baseline winner's surname is not among Open States' current members for the district (resignation, name variant, or Open States lag)", "D18")
num("treated_units_dropped_no_incumbent", nrow(DROP26[treated == TRUE]), "units", "Districts holding a qualifying site that leave the list because neither the baseline file nor the roster names an incumbent", "D18,D22")
num("sites_total_us", nrow(sites[!is.na(epoch_name)]), "sites", "US sites in Epoch D01", "D01")
num("sites_manual_added", nrow(sites[is.na(epoch_name)]), "sites", "Sites added from the research appendix (not in Epoch)", "sites_manual.csv")
num("sites_qualifying_2026", nrow(sites[!is.na(date) & size_ok == TRUE & state %in% states$st & date >= four_year_start - 183]), "sites", "Sites meeting the size rule, in an election state, dated after May 2022", "D01,D02")
num("sites_size_excluded", nrow(sites[!is.na(date) & size_ok == FALSE]), "sites", "Sites excluded by the size rule (under 100 MW and under 1 billion USD, or size unknown)", "D01,D02")
num("sites_with_units", length(unique(unlist(strsplit(T26$sites, ";")))), "sites", "Distinct sites that put at least one unit in the treated set", "treatment_list.csv")
num("sites_geocoded_no_match", nrow(sites[grepl("^no match", geocode_method) & is.na(lon)]), "sites", "Sites with no geocoder match and no county centroid (lon and lat NA; no district)", "geocoded_sites.csv")

# The pre-registered files (commit ca9e4b1, 2026-11-02): a copy of each is kept beside the live file so the amended
# run can be compared with it (first run after the pre-registration copies the live file, which is the frozen one)
PREREG_MC <- file.path(OPEN, "matched_controls_prereg.csv"); PREREG_TL <- file.path(OPEN, "treatment_list_prereg.csv")
if (!file.exists(PREREG_MC) && file.exists(file.path(OPEN, "matched_controls.csv"))) file.copy(file.path(OPEN, "matched_controls.csv"), PREREG_MC)
if (!file.exists(PREREG_TL) && file.exists(file.path(OPEN, "treatment_list.csv"))) file.copy(file.path(OPEN, "treatment_list.csv"), PREREG_TL)
# W16 (review_analysis_v3.md finding 6, ruling made blind to every result and committed before the first polls
# closed): the PRIMARY control set of the 2026 run is the corrected-rule set, match_controls(U26) with the corrected
# distance and the A2 rules, as committed in output/matched_controls_corrected_rule.csv of 998b7f592e9bed329d8b42f25ddeb304ab0d5c36.
# The pre-registered rows (substack/data/open/matched_controls_prereg.csv, the matched_controls.csv of ca9e4b1) with the
# A2 re-match are the ROBUSTNESS set, written to output/matched_controls_prereg_a2.csv and never to substack/data/open/.
MC26_rule <- match_controls(U26)
MC26_rule[, control_incumbent := clean_name(control_incumbent)]   # W17
MC26_pre <- apply_a2_rematch(MC26_rule, PREREG_MC)
MC26 <- copy(MC26_rule)
REM26 <- attr(MC26_rule, "removed"); print(REM26)
A2_CHANGES <- attr(MC26_pre, "changes"); A2_DIFF_OTHER <- attr(MC26_pre, "diff_other")
cat("A2 re-match (IN:upper:14, IN:upper:45, OK:ushouse:2): old and new controls (identical in both sets)\n"); print(A2_CHANGES)
cat("Rows of every other treated unit where the pre-registered file (ca9e4b1) differs from the primary (corrected-rule) set:", if (is.null(A2_DIFF_OTHER)) 0 else nrow(A2_DIFF_OTHER), "\n"); if (!is.null(A2_DIFF_OTHER) && nrow(A2_DIFF_OTHER)) print(A2_DIFF_OTHER)
num("a2_rematched_units", if (is.null(A2_CHANGES)) 0L else uniqueN(A2_CHANGES$treated_unit), "units", "Amendment A2: treated units re-matched in the pre-registered rows (IN:upper:14, IN:upper:45, OK:ushouse:2); their rows are identical in the primary set and the robustness set", "matched_controls.csv")
num("a2_control_rows_changed", if (is.null(A2_CHANGES)) 0L else nrow(A2_CHANGES[is.na(old_control) | is.na(new_control) | old_control != new_control]), "rows", "Amendment A2: matched-control rows of the three re-matched units whose control unit differs from the ca9e4b1 file", "matched_controls.csv")
num("a2_other_rows_rule_would_change", if (is.null(A2_DIFF_OTHER)) 0L else nrow(A2_DIFF_OTHER), "rows", "Rows of treated units outside the A2 re-match where the pre-registered file (ca9e4b1, computed with the rotated standardisation) differs from the primary corrected-rule set (substack/data/open/matched_controls.csv, the ruling of review_analysis_v3.md finding 6); the pre-registered rows with the A2 re-match are the robustness set output/matched_controls_prereg_a2.csv", "matched_controls.csv")
num("a2_other_units_rule_would_change", if (is.null(A2_DIFF_OTHER)) 0L else uniqueN(A2_DIFF_OTHER$treated_unit), "units", "Treated units outside the A2 re-match with at least one row where the pre-registered file differs from the primary set", "matched_controls.csv")
# the 998b7f5 copy of the corrected-rule set is read (git show, read-only; else the file as it stands before this run
# rewrites it) BEFORE the file is rewritten, and the primary set must equal it row for row on the key columns
mc998_txt <- tryCatch(system2("git", c("show", "998b7f592e9bed329d8b42f25ddeb304ab0d5c36:substack/analysis/output/matched_controls_corrected_rule.csv"), stdout = TRUE, stderr = FALSE), error = function(e) character())
MC998 <- if (length(mc998_txt) > 1) fread(text = mc998_txt, na.strings = c("", "NA")) else if (file.exists(file.path("substack/analysis/output", "matched_controls_corrected_rule.csv"))) fread(file.path("substack/analysis/output", "matched_controls_corrected_rule.csv"), na.strings = c("", "NA")) else NULL
MC998_SOURCE <- if (length(mc998_txt) > 1) "git show 998b7f5" else "output/matched_controls_corrected_rule.csv as it stood before this run"
key4 <- c("treated_unit","control_unit","control_rank","match_distance")
same998 <- !is.null(MC998) && nrow(MC998) == nrow(MC26_rule) && isTRUE(all.equal(as.data.frame(MC998[order(treated_unit, control_rank), key4, with = FALSE]), as.data.frame(MC26_rule[order(treated_unit, control_rank), key4, with = FALSE]), check.attributes = FALSE, tolerance = 1e-9))
cat("Primary control set against the 998b7f5 copy (", MC998_SOURCE, ") on treated_unit, control_unit, control_rank, match_distance:", if (same998) "identical" else "DIFFERS", "\n")
if (!same998) { print(merge(MC998[, key4, with = FALSE], MC26_rule[, key4, with = FALSE], by = c("treated_unit","control_rank"), all = TRUE)[control_unit.x != control_unit.y | is.na(control_unit.x) | is.na(control_unit.y)]); stop("the primary control set must equal the 998b7f5 corrected-rule set (review_analysis_v3.md finding 6)") }
num("primary_controls_match_998b7f5", as.integer(same998), "flag", paste0("1 when the primary control set (substack/data/open/matched_controls.csv, the corrected-rule set) equals output/matched_controls_corrected_rule.csv of commit 998b7f592e9bed329d8b42f25ddeb304ab0d5c36 row for row on treated_unit, control_unit, control_rank and match_distance (compared with ", MC998_SOURCE, ")"), "matched_controls.csv")
fwrite(MC26_rule, file.path(OUT, "matched_controls_corrected_rule.csv"))
fwrite(MC26_pre[, names(MC26_rule), with = FALSE], file.path(OUT, "matched_controls_prereg_a2.csv"))
# A1 change log: units whose baseline_contested flag the blank-party rule changes
A1_CHANGED <- U26[base_contested != base_contested_pre_A1, .(unit_id, treated, incumbent, party, winner_share = round(base_share, 4), n_cand, n_cand_ge10 = if ("n_cand_ge10" %in% names(U26)) n_cand_ge10 else NA_integer_, before = base_contested_pre_A1, after = base_contested)]
cat("A1: units of the 2026 universe whose baseline_contested flag the blank-party rule changes:", nrow(A1_CHANGED), "(treated:", sum(A1_CHANGED$treated), ")\n"); print(A1_CHANGED); cat("  of which matched controls:", paste(A1_CHANGED[unit_id %in% MC26$control_unit]$unit_id, collapse = " "), "\n")
num("a1_units_flag_changed", nrow(A1_CHANGED), "units", "Amendment A1: units of the 2026 universe whose baseline_contested flag changes under the blank-party rule (two candidates at 10 percent or more)", "D07")
num("a1_treated_units_flag_changed", nrow(A1_CHANGED[treated == TRUE]), "units", "Amendment A1: treated units whose baseline_contested flag changes (AZ:upper:17, into the vote-share estimate, and AZ:lower:17, a roster unit whose flag changes but which stays out of the vote share)", "D07")
num("control_candidates_removed_register", REM26[rule == "holds a site of the site register"]$n, "units", "Non-treated units of the 2026 universe removed from the control pool because their district (or, for NC commissioners, county) holds a site of the site register with coordinates, any date and any size", "site_register.csv")
num("control_candidates_removed_d05", REM26[grepl("^main county", rule)]$n, "units", "Non-treated units removed from the control pool because the district's main county holds an older operating data center in the IM3 atlas (and no register site)", "D05")
num("control_candidates_removed_incomplete", REM26[grepl("^baseline", rule)]$n, "units", "Non-treated units removed from the control pool because their baseline is absent or fails the county-coverage test (and neither rule above applies)", "D07,D08")
num("control_pool_size", attr(MC26_rule, "pool_size"), "units", "Units eligible as controls after the three exclusions", "matched_controls.csv")
num("control_units_matched", length(unique(MC26$control_unit)), "units", "Distinct matched control units in the primary (corrected-rule) set, up to three per treated unit", "matched_controls.csv")
num("treated_units_without_controls", nrow(T26[!unit_id %in% MC26$treated_unit]), "units", "Treated units for which no eligible same-state same-office control exists (primary set)", "matched_controls.csv")
num("treated_units_fewer_than_3_controls", nrow(T26) - nrow(MC26[, .N, by = treated_unit][N >= 3]), "units", "Treated units with fewer than three matched controls in the primary set (including those with none)", "matched_controls.csv")
num("matches_same_party_pct", mean(MC26$same_party) * 100, "percent", "Share of matched control units with the same incumbent party as their treated unit (primary set)", "matched_controls.csv")
num("matches_on_pres_share_only", nrow(MC26[grepl("^presidential", matched_on)]), "rows", "Matched-control rows whose treated unit has no complete baseline (matched on the 2024 presidential share alone; primary set)", "matched_controls.csv")
num("control_units_matched_preregmatch", length(unique(MC26_pre$control_unit)), "units", "Distinct matched control units in the robustness set (the ca9e4b1 pre-registered rows with the A2 re-match, output/matched_controls_prereg_a2.csv)", "matched_controls_prereg_a2.csv")
num("treated_units_without_controls_preregmatch", nrow(T26[!unit_id %in% MC26_pre$treated_unit]), "units", "Treated units without a control in the robustness set", "matched_controls_prereg_a2.csv")
num("treated_units_fewer_than_3_controls_preregmatch", nrow(T26) - nrow(MC26_pre[, .N, by = treated_unit][N >= 3]), "units", "Treated units with fewer than three matched controls in the robustness set (including those with none)", "matched_controls_prereg_a2.csv")
num("matches_same_party_pct_preregmatch", mean(MC26_pre$same_party) * 100, "percent", "Share of matched control units with the same incumbent party as their treated unit (robustness set)", "matched_controls_prereg_a2.csv")

# US House baseline check (finding 2): the D07 precinct aggregate against the source used, for treated and control seats
HC <- merge(C24_d07_house[, .(st, dist, d07_winner = winner, d07_share = winner_share, d07_complete = complete, d07_missing_counties = missing_counties)],
            C24[chamber == "ushouse", .(st, dist, source_winner = winner, source_share = winner_share, source = baseline_source)], by = c("st","dist"), all = TRUE)
HC[, unit_id := paste("ushouse", st, dist, sep = ":")][, unit_id := paste0(st, ":ushouse:", dist)]
HC[, role := fifelse(unit_id %in% T26$unit_id, "treated", fifelse(unit_id %in% MC26$control_unit, "control", "other"))]
HC[, diff_points := round((d07_share - source_share) * 100, 2)]
HC[, winner_differs := !is.na(d07_winner) & !is.na(source_winner) & last_name(d07_winner) != last_name(source_winner)]
setorder(HC, role, st, dist)
fwrite(HC[st %in% ushouse_lines_ok_2026], file.path(OUT, "ushouse_baseline_check.csv"))
HCX <- HC[role != "other" & (abs(diff_points) > 0.5 | winner_differs)]
cat("US House treated or control seats where the D07 aggregate differs from", house24_source, "by more than 0.5 points or names another winner:", nrow(HCX), "\n"); print(HCX[, .(unit_id, role, d07_winner, d07_share = round(d07_share, 4), source_winner, source_share = round(source_share, 4), diff_points, d07_missing_counties)])
num("ushouse_units_d07_differs_over_half_point", nrow(HCX), "units", paste0("Treated or control US House seats whose D07 precinct aggregate differs from the baseline source used (", house24_source, ") by more than 0.5 points or names a different winner"), "D07,D21")
num("ushouse_baseline_source_is_d21", as.integer(house24_source == "D21"), "flag", paste0("1 when the US House 2024 baselines come from D21 (House Clerk statistics), 0 when from D06 (MEDSL file placed by the operator) or the D07 aggregation; this run: ", house24_source_name), "D21,D06")

# the treatment list (one row per treated unit) and the site register
tl_out <- T26[, .(unit_id, state = st, office, chamber, district = fifelse(chamber == "county", contest, as.character(dist)), term_years = term,
                  baseline_year, outcome_year, incumbent, incumbent_party = party, incumbent_source, baseline_source = fifelse(baseline_present, baseline_source, "none"),
                  baseline_complete, baseline_missing_counties = missing_counties, baseline_share = round(base_share, 4), baseline_margin = round(base_margin, 4),
                  baseline_contested = base_contested, lines_unchanged = lines_same, openstates_current = os_names, openstates_party = os_party, openstates_name_match = os_match,
                  treat_flag, contested = contested_unit, sites, projects, earliest_site_date = site_date, n_sites, max_it_power_mw = max_it_mw, max_size_mw, max_size_bn,
                  pres_r2_2024 = round(pres_r2, 4), pres_r2_source, county_fips, county_pres_r2_2016 = round(r2_2016, 4), county_pres_r2_2020 = round(r2_2020, 4), county_pres_r2_2024 = round(r2_2024, 4),
                  log_vote_density = round(density, 3))]
# notes column (amendments of review_analysis_v2.md, applied 2026-11-03 before any 2026 file was read)
TL_NOTES <- c(
  "TX:upper:22" = "A4 (review_analysis_v2.md finding 5): incumbent Brian Birdwell resigned after his confirmation on 18 May 2026 as an assistant US secretary of defense (Fox 4, 19 Aug 2026, https://www.fox4news.com/news/abbott-announces-special-election-replace-former-state-sen-brian-birdwell); the seat is open and is scored by the incumbent party (Republican); the Texas converter takes the full-term SD-22 contest of 3 Nov 2026 (David Cook (R) against Amy Martinez-Salas (D)), never the special election for the unexpired term",
  "AZ:upper:17" = "A1 (review_analysis_v2.md finding 2): the MEDSL Arizona 2024 file leaves the party blank on every row; the contest counts as contested by a major party under the blank-party rule (two candidates at 10 percent or more: Leach 51 percent, McLean 49 percent), so the seat is eligible for the vote-share estimate",
  "TX:upper:28" = "A4: if Charles Perry is absent from the 2026 ballot the seat is an open seat scored by the incumbent party (specification section 3); reported with every treated open seat in NOTES.md")
tl_out[, notes := fcoalesce(TL_NOTES[unit_id], "")]
setorder(tl_out, state, office, district)
# W17: the frozen files are written from normalised names, with empty strings as empty fields (fwrite would write "" for
# an empty string and nothing for NA, and fread reads both back as the same value), so that fread followed by fwrite
# reproduces each file byte for byte (frozen_files_roundtrip_stable, asserted below)
write_frozen <- function(d, path) { d <- clean_names_in(d); for (cn in names(d)[vapply(d, is.character, logical(1))]) set(d, i = which(!is.na(d[[cn]]) & d[[cn]] == ""), j = cn, value = NA_character_); fwrite(d, path) }
read_frozen <- function(path) clean_names_in(fread(path, colClasses = "character", na.strings = ""))
roundtrip_stable <- function(path) { x <- read_frozen(path); tmp <- tempfile(fileext = ".csv"); fwrite(x, tmp); identical(readBin(path, "raw", file.size(path)), readBin(tmp, "raw", file.size(tmp))) }
write_frozen(tl_out, file.path(OPEN_W, "treatment_list.csv"))
# the amended list against the pre-registered copy (expected differences: the A1 flags of AZ:upper:17 and AZ:lower:17 and
# the notes column); the pre-registered copy is normalised in memory (W17) and never rewritten
if (file.exists(PREREG_TL)) {
  pre_tl <- clean_names_in(fread(PREREG_TL, na.strings = c("", "NA"), colClasses = "character")); now_tl <- clean_names_in(fread(file.path(OPEN_W, "treatment_list.csv"), na.strings = c("", "NA"), colClasses = "character"))
  common <- setdiff(intersect(names(pre_tl), names(now_tl)), c("notes", "unit_id"))
  m <- merge(pre_tl[, c("unit_id", common), with = FALSE], now_tl[, c("unit_id", common), with = FALSE], by = "unit_id", all = TRUE, suffixes = c(".pre", ".now"))
  TL_DIFF <- rbindlist(lapply(setdiff(common, "unit_id"), function(cn) { a <- m[[paste0(cn, ".pre")]]; b <- m[[paste0(cn, ".now")]]; a[!is.na(a) & a == ""] <- NA; b[!is.na(b) & b == ""] <- NA; d <- which(!(is.na(a) & is.na(b)) & (is.na(a) | is.na(b) | a != b)); if (length(d)) data.table(unit_id = m$unit_id[d], column = cn, prereg = a[d], now = b[d]) else NULL }))
  cat("Treatment list against the pre-registered copy: rows", nrow(pre_tl), "->", nrow(now_tl), "; cells changed:", nrow(TL_DIFF), "\n"); if (nrow(TL_DIFF)) print(TL_DIFF)
  num("treatment_list_cells_changed_vs_prereg", nrow(TL_DIFF), "cells", "Cells of treatment_list.csv (notes column excluded) that differ from the pre-registered copy of ca9e4b1 after both are normalised in memory (expected 2: the A1 baseline_contested flags of AZ:upper:17 and AZ:lower:17)", "treatment_list.csv")
  num("treatment_list_rows", nrow(now_tl), "units", "Rows of treatment_list.csv after the amendments (unchanged by them)", "treatment_list.csv")
}
site_reg <- sites[, .(site_id, project, epoch_name, state, county_fips, county_name, lon = round(lon, 5), lat = round(lat, 5), geocode_method, query,
                      d_lower, d_upper, d_ushouse, date, date_basis, epoch_date, manual_date = date_event, date_type, date_source,
                      size_mw = round(size_mw_use, 1), size_usd_bn = round(size_bn_use, 2), size_ok, size_source, max_it_power_mw = round(max_it_mw, 1),
                      contested, marker, marker_date, marker_url, search, notes,
                      in_2026_list = site_id %in% unlist(strsplit(T26$sites, ";")),
                      exclusion_reason = fifelse(is.na(date), "no date", fifelse(!state %in% states$st, "state without a qualifying election or baseline file (no 2026 state legislature or US House on unchanged lines in the MANIFEST states)",
                                         fifelse(size_ok == FALSE, "size rule", fifelse(date < four_year_start - 183, "dated before May 2022 (outside every window)", fifelse(site_id %in% unlist(strsplit(T26$sites, ";")), "", "no seat up in 2026 within its window (or no district assigned)"))))))]
setorder(site_reg, state, project)
fwrite(site_reg, file.path(OPEN_W, "site_register.csv"))
write_frozen(MC26, file.path(OPEN_W, "matched_controls.csv"))   # W16: the primary (corrected-rule) set is the frozen file
cat("Wrote treatment_list.csv (", nrow(tl_out), " rows), site_register.csv (", nrow(site_reg), "), matched_controls.csv (", nrow(MC26), "; the corrected-rule primary set) to", OPEN_W, "\n")
# W17: fread then fwrite must reproduce the two frozen files in substack/data/open/ byte for byte (names normalised on read)
RT <- c(treatment_list = roundtrip_stable(file.path(OPEN, "treatment_list.csv")), matched_controls = roundtrip_stable(file.path(OPEN, "matched_controls.csv")))
cat("Frozen-file round trip (fread, normalise names, fwrite; byte for byte):", paste(names(RT), RT, collapse = ", "), "\n")
if (!all(RT) && OPEN_W == OPEN) stop("frozen files do not round-trip after being rewritten (W17)")
num("frozen_files_roundtrip_stable", as.integer(all(RT)), "flag", "1 when fread followed by fwrite reproduces substack/data/open/treatment_list.csv and matched_controls.csv byte for byte (names normalised once on read: backslashes removed, runs of double quotes collapsed to one; W17)", "treatment_list.csv,matched_controls.csv")
print(T26[, .N, by = .(party, contested_unit)][order(party, contested_unit)])
print(T26[, .N, by = .(st, chamber)][order(st, chamber)])
cat("Treated units entering through a roster or a partial file:\n"); print(T26[incumbent_source != "baseline file", .(unit_id, incumbent, party, incumbent_source, treat_flag, sites)])
cat("Treated units in the register but not the universe (sites in a district of a chamber with no 2026 election or outside the universe) are listed in site_register.csv exclusion_reason\n")

# named-examples rule (frozen): three largest contested and three largest quiet by Epoch IT power (else announced cost; ties earliest date);
# the incumbent-on-the-2026-ballot condition is applied in stage 2 when the 2026 file is read
ex <- T26[contested_unit %in% c("contested","quiet")][order(contested_unit, -fifelse(is.finite(max_it_mw), max_it_mw, -1), -fifelse(is.finite(max_size_bn), max_size_bn, -1), site_date)]
ex <- ex[, head(.SD, 6), by = contested_unit][, .(contested_unit, unit_id, incumbent, party, projects, max_it_mw, max_size_bn, site_date)]
fwrite(ex, file.path(OUT, "examples_rule_candidates.csv"))

# =================================================================================================
# 10. DRY RUN (STAGE=dryrun): the November 2022 to November 2024 cohort scored on the 2024 results
# =================================================================================================
# the dry run also runs in STAGE=2026 (its ids keep the dry_ prefix and stay unchanged; its charts are overwritten by the
# 2026 charts below), so numbers.csv of the 2026 run still carries every dry-run id the stage 1 claims point to
if (STAGE %in% c("dryrun", "2026")) {
  UD <- build_units("dryrun")
  # outcome from the 2024 MEDSL contests (same aggregation as the baseline)
  res24 <- rbindlist(lapply(states$st, function(s) { d <- read_medsl(s, 2024); if (is.null(d)) return(NULL)
    d[office != "US PRESIDENT" & !is.na(dist), .(votes = sum(votes, na.rm = TRUE)), by = .(st, office, dist, candidate, party)] }))
  # US House 2024 outcomes from the official source (D06 or D21) when available; the rest under the coverage test
  if (!is.null(H24)) res24 <- rbind(res24[office != "US HOUSE"], H24[, .(st, office, dist, candidate, party, votes)], fill = TRUE)
  UD <- score_outcome(UD, res24, completeness = C24[, .(st, office, dist, out_complete = complete)])
  UD[, d_share := fifelse(lines_same & base_contested & out_contested & inc_on_ballot, out_share - base_share, NA_real_)]
  UD[, d_pres := r2_2020 - r2_2016]   # county presidential swing before the cohort's window (placebo)
  TD <- UD[treated == TRUE]
  MCD <- match_controls(UD)
  REMD <- attr(MCD, "removed")
  cat("Dry run: units", nrow(UD), "| treated", nrow(TD), "| matched control rows", nrow(MCD), "\n"); print(REMD)
  print(TD[, .N, by = .(party, contested_unit)])
  num("dry_control_candidates_removed_register", REMD[rule == "holds a site of the site register"]$n, "units", "Dry run: non-treated units removed from the control pool because their district holds a site of the site register", "site_register.csv")
  num("dry_treated_fewer_than_3_controls", nrow(TD) - nrow(MCD[, .N, by = treated_unit][N >= 3]), "units", "Dry run: treated units with fewer than three matched controls", "dryrun_matched_controls.csv")
  num("dry_treated_baseline_incomplete", nrow(TD[baseline_complete == FALSE]), "units", "Dry run: treated units whose 2022 baseline fails the county-coverage test (share NA, in the defeat rates)", "D08,D16")
  num("dry_treated_outcome_incomplete", nrow(TD[out_complete == FALSE]), "units", "Dry run: treated units whose 2024 outcome contest fails the county-coverage test (share NA, in the defeat rates)", "D07,D16")
  num("dry_treated_units", nrow(TD), "units", "Dry run: treated two-year units (sites dated 8 Nov 2022 to 5 Nov 2024)", "D08,D07")
  num("dry_treated_dem", nrow(TD[party == "DEMOCRAT"]), "units", "Dry run: treated units with a Democratic incumbent", "D08")
  num("dry_treated_rep", nrow(TD[party == "REPUBLICAN"]), "units", "Dry run: treated units with a Republican incumbent", "D08")
  num("dry_treated_voteshare", nrow(TD[!is.na(d_share)]), "units", "Dry run: treated units with a vote-share change (same lines, contested both years, incumbent on the 2024 ballot)", "D08,D07")
  num("dry_treated_lines_changed", nrow(TD[lines_same == FALSE]), "units", "Dry run: treated units on changed lines (defeat rates only)", "specification.md")
  num("dry_treated_open_or_uncontested", nrow(TD[lines_same == TRUE & is.na(d_share)]), "units", "Dry run: treated units on unchanged lines without a vote-share change (open seat or uncontested in a year)", "D08,D07")
  E1 <- pair_estimates(UD, MCD, "d_share", "incumbent share change 2022 to 2024 (dry run)")
  E2 <- pair_estimates(UD, MCD, "d_pres", "county presidential Republican two-party share change 2016 to 2020 (dry-run placebo)")
  DR <- defeat_rates(UD, MCD)
  print(E1); print(E2); print(DR)
  emit_cells(E1, "dry_", "dshare", "Dry run: treated minus matched-control change in the incumbent's vote share 2022 to 2024", "D07,D08")
  emit_cells(E2, "dry_", "placebo", "Dry-run placebo: treated minus matched-control county presidential Republican two-party swing 2016 to 2020", "D10a,D10b")
  emit_defeats(DR, "dry_", "Dry run: ", "2024", "D07,D08")
  # A3: the same rates excluding treated and control units whose lines changed between 2022 and 2024
  DRS <- defeat_rates(UD, MCD, samelines = TRUE); print(DRS)
  emit_defeats(DRS, "dry_", "Dry run, unchanged lines only (A3): ", "2024", "D07,D08", samelines = TRUE)
  cat("Dry run: the defeated units (treated and control), with their line status (A3 note: AL-2 was redrawn by court order in 2023; NY-21's 'incumbent' is the partial 2022 file's loser):\n")
  print(UD[defeated == TRUE & (treated == TRUE | unit_id %in% MCD$control_unit), .(unit_id, treated, incumbent, party, out_winner, out_winner_party, lines_same, open_seat)])
  # robustness: drop B rows
  UDB <- UD[is.na(treat_flag) | treat_flag != "B"]; UDB[treat_flag == "B", treated := FALSE]
  E1B <- pair_estimates(UDB, MCD[treated_unit %in% UDB[treated == TRUE]$unit_id], "d_share", "dry run without B rows")
  num("dry_dshare_pooled_all_noB_est", E1B[party == "pooled" & split == "all"]$estimate_pct, "percentage points", "Dry run robustness: pooled estimate after dropping B rows", "D07,D08")
  num("dry_dshare_pooled_all_noB_n", E1B[party == "pooled" & split == "all"]$n_treated, "units", "Dry run robustness: treated units after dropping B rows", "D07,D08")
  fwrite(UD[treated == TRUE | unit_id %in% MCD$control_unit, .(unit_id, treated, treat_flag, contested_unit, party, incumbent, baseline_complete, baseline_missing_counties = missing_counties, out_complete, base_share, out_share, d_share, defeated, open_seat, lines_same, base_contested, out_contested, r2_2016, r2_2020, d_pres, sites, projects)], file.path(OUT, "dryrun_units.csv"))
  fwrite(MCD, file.path(OUT, "dryrun_matched_controls.csv"))
  fwrite(rbind(E1, E2, fill = TRUE), file.path(OUT, "dryrun_estimates.csv"))

  # ---- charts (final layout; dry-run numbers; replaced by the 2026 charts at stage 2) ---------------
  src <- "Source: MEDSL 2022 and 2024 precinct returns (CC0); Epoch AI data centers (CC BY);\nVEST 2020 and MEDSL 2016 presidential returns; author's matching"
  pD <- E1[party == "pooled" & split == "all"]   # W27: the dry-run chart 1 title follows the same rule as the 2026 title (no direction under 20 seats)
  plot_cells(E1, takeaway_title(pD$estimate_pct, pD$ci90_low, pD$ci90_high, pD$n_treated, what = "Dry run: incumbents near new data centers", year = "2024"),
             "Change in the incumbent's vote share 2022 to 2024, treated minus matched controls\n(points; 90% intervals only where at least 20 treated units)",
             file.path(OUT, "chart_1.png"), "Treated minus controls (percentage points)", src)
  plot_cells(E2, "The two elections before the data center:\ntreated counties swung like their matched controls",
             "Change in the Republican two-party presidential share 2016 to 2020,\ntreated county minus matched-control counties (dry-run placebo)",
             file.path(OUT, "chart_2.png"), "Treated minus controls (percentage points)", src)
  plot_defeats(DR, defeats_title(DR, "2024", prefix = "Dry run: ", fallback = "Dry run: incumbents near new data centers lost\nabout as often as matched incumbents in 2024 (both defeats are artefacts, A3)", dshare_n = E1[party == "pooled" & split == "all"]$n_treated),
               "Share of incumbents (incumbent party for open seats) who lost, by party; each bar: defeated of scored (percent)", file.path(OUT, "chart_3.png"), src)
}

# =================================================================================================
# 11. STAGE 2 (STAGE=2026): score the frozen list on the 2026 results, same code paths. Writes every id of the
#     STAGE 2 START BLOCK item 5 (ids without the dry_ prefix), examples_selected.csv, estimates_2026.csv,
#     defeats_2026.csv, units_2026_scored.csv, states_2026.csv, manifest_rows_2026.md and the three charts.
#     With TEST_FIXTURE=2024 the same block runs on the 2024 fixture under substack/analysis/test_2026_path/.
# =================================================================================================
build_fixture_2024 <- function() {
  # the code-test stand-ins (real data only): official 2024 files for NC, MN, AL and SC through their readers;
  # canonical results_2026.csv files from the MEDSL 2024 precinct files (D07, state legislature) and the House
  # Clerk's 2024 statistics (D21, US House) for the other manual states, written to UPL (the scratch folder).
  # New Jersey is left out on purpose so the missing-state path is exercised.
  fx <- list(NC = list(kind = "fixture: NCSBE 2024 zip (D12) through read_nc_2026", path = file.path(OPEN, "nc_results_pct_20241105.zip")),
             MN = list(kind = "fixture: MN SOS 2024 precinct xlsx (D19) through read_mn_xlsx", path = file.path(OPEN, "mn_2024_general_results_by_precinct.xlsx")),
             AL = list(kind = "fixture: AL SOS 2024 precinct zip (D20) through read_al_zip", path = file.path(CACHE, "al_2024_general_precinct_results.zip")))
  sc <- file.path(OPEN, "sc_2024_clarity_summary.zip")
  if (file.exists(sc)) { d <- file.path(UPL, "N09", "SC"); dir.create(d, showWarnings = FALSE, recursive = TRUE); unzip(sc, exdir = d, overwrite = TRUE)
    writeLines(c("CODE TEST FIXTURE (not an operator upload): South Carolina 2024 general election Clarity Summary CSV export (D23),", "downloaded 2026-11-03 by download_data.R from https://www.enr-scvotes.org/SC/122436/<current_ver>/reports/summary.zip", "reporting status: all precincts reporting (certified 2024 result)"), file.path(d, "README.txt"))
    fx$SC <- list(kind = "fixture: SC 2024 Clarity summary export (D23) through read_clarity_summary", path = d) }
  for (st in setdiff(names(STATE_READERS), c("SC", "NJ"))) {
    d <- file.path(UPL, UPLOAD_DIRS[[st]]); dir.create(d, showWarnings = FALSE, recursive = TRUE)
    m <- read_medsl(st, 2024); if (is.null(m)) next
    s_ <- st
    r <- m[office %in% c("STATE HOUSE","STATE SENATE") & !is.na(dist), .(votes = sum(votes, na.rm = TRUE)), by = .(st, office, dist, candidate, party)]
    if (!is.null(H24)) r <- rbind(r, H24[st == s_ & office == "US HOUSE", .(st, office, dist, candidate, party, votes)], fill = TRUE)
    r <- r[st == s_]
    fwrite(r[, .(state = st, office, district = dist, candidate, party, votes)], file.path(d, "results_2026.csv"))
    writeLines(c(paste0("CODE TEST FIXTURE (not an operator upload): ", st, " canonical file built from the MEDSL 2024 precinct file (D07) and the House Clerk's 2024 statistics (D21) by analysis.R on ", Sys.Date()), "reporting status: certified 2024 results"), file.path(d, "README.txt"))
    fx[[st]] <- list(kind = paste0("fixture: canonical results_2026.csv from MEDSL 2024 (D07) and the House Clerk 2024 statistics (D21)"), path = d)
    rm(m); gc(verbose = FALSE)
  }
  fx
}
if (STAGE == "2026") {
  cat("\n==== STAGE 2: 2026 outcomes", if (TEST_MODE) "(CODE TEST: 2024 RESULTS FED THROUGH THE 2026 PATH, NOT A FINDING)" else "", "====\n")
  # -- the frozen files against the rebuilt copies (the pre-registered files are the record; nothing is overwritten)
  frozen_check <- function(name, key_cols, drop = character()) {
    f <- fread(file.path(OPEN, name), colClasses = "character", na.strings = c("", "NA")); r <- fread(file.path(OPEN_W, name), colClasses = "character", na.strings = c("", "NA"))
    cols <- setdiff(intersect(names(f), names(r)), drop)
    a <- f[, cols, with = FALSE]; b <- r[, cols, with = FALSE]; setkeyv(a, key_cols); setkeyv(b, key_cols)
    same <- nrow(a) == nrow(b) && isTRUE(all.equal(as.data.frame(a), as.data.frame(b), check.attributes = FALSE))
    cat("  frozen check:", name, "rows", nrow(f), "(frozen) vs", nrow(r), "(rebuilt):", if (same) "identical" else "DIFFER", "\n")
    as.integer(!same)
  }
  num("frozen_treatment_list_differs", frozen_check("treatment_list.csv", "unit_id"), "flag", "1 when the treatment list rebuilt by this run differs from the frozen substack/data/open/treatment_list.csv (the frozen file is the record)", "treatment_list.csv")
  num("frozen_matched_controls_differs", frozen_check("matched_controls.csv", c("treated_unit","control_rank")), "flag", "1 when the matched controls rebuilt by this run differ from the frozen substack/data/open/matched_controls.csv (the frozen file is the record and is the set scored)", "matched_controls.csv")
  # W16: the frozen substack/data/open/matched_controls.csv (the corrected-rule PRIMARY set) is what is scored; the
  # robustness set is the ca9e4b1 pre-registered rows with the A2 re-match (output/matched_controls_prereg_a2.csv)
  MC26 <- fread(file.path(OPEN, "matched_controls.csv"), na.strings = c("", "NA")); MC26[, control_incumbent := clean_name(control_incumbent)]
  MCP <- fread(file.path(OUT, "matched_controls_prereg_a2.csv"), na.strings = c("", "NA")); MCP[, control_incumbent := clean_name(control_incumbent)]
  cat("Primary control set:", nrow(MC26), "rows,", uniqueN(MC26$control_unit), "distinct controls | robustness (prereg + A2):", nrow(MCP), "rows,", uniqueN(MCP$control_unit), "distinct controls\n")
  # -- the 2026 results (per state) --
  FIX <- if (TEST_MODE) build_fixture_2024() else NULL
  # revise round 6 (R20): the counties each treated seat and primary matched control of the five county-route states covers
  # (the TIGER overlaps DCX already in use: at least 0.1 percent of the district's area and 0.05 square km)
  COUNTY_ROUTE_STATES <- c("PA", "WI", "MI", "OK", "NY")
  need_u <- rbind(T26[st %in% COUNTY_ROUTE_STATES & chamber %in% c("lower", "upper", "ushouse"), .(unit = unit_id, treated = TRUE, state = st, chamber, dist = as.integer(dist))],
                  U26[treated == FALSE & unit_id %in% MC26$control_unit & st %in% COUNTY_ROUTE_STATES & chamber %in% c("lower", "upper", "ushouse"), .(unit = unit_id, treated = FALSE, state = st, chamber, dist = as.integer(dist))])
  COUNTY_NEEDED <- merge(need_u, DCX[, .(state = st, chamber, dist = as.integer(dist), county_fips, area_share)], by = c("state", "chamber", "dist"))
  COUNTY_NEEDED <- merge(COUNTY_NEEDED, as.data.table(sf::st_drop_geometry(counties))[, .(county_fips = GEOID, county = NAME)], by = "county_fips")
  COUNTY_NEEDED <- COUNTY_NEEDED[, .(state, unit, treated, chamber, dist, county, county_fips, area_share)][order(match(state, COUNTY_ROUTE_STATES), -treated, unit, county)]
  if (!TEST_MODE) fwrite(COUNTY_NEEDED, file.path(OUT, "county_needed_2026.csv"))
  cat("County route (R20): needed units", uniqueN(COUNTY_NEEDED$unit), "| counties", nrow(unique(COUNTY_NEEDED[, .(state, county_fips)])), "\n"); print(COUNTY_NEEDED[, .(units = uniqueN(unit), treated = uniqueN(unit[treated]), counties = uniqueN(county_fips)), by = state])
  O <- outcomes_2026(FIX)
  res26 <- O$res; ST26 <- O$states
  cat("2026 result rows read:", if (is.null(res26)) 0 else nrow(res26), "| states with a results file:", nrow(ST26), "\n"); print(ST26[, .(state, source, file, bytes, rows, contests, downloaded, reporting_status)])
  # finding 4: every legislative or US House contest the A4 rule (unexpired term or special election) dropped, per state
  DCX26 <- if (length(DROPPED_CONTESTS)) unique(rbindlist(DROPPED_CONTESTS))[order(st, contest)] else data.table(st = character(), contest = character(), rule = character())
  cat("Contests dropped by the A4 rule (unexpired term or special election), per state:", nrow(DCX26), "\n"); if (nrow(DCX26)) print(DCX26, nrows = 500)
  fwrite(DCX26, file.path(OUT, "dropped_contests_2026.csv"))
  fwrite(ST26, file.path(OUT, "states_2026.csv"))
  writeLines(c("# MANIFEST rows for the 2026 results files (template written by analysis.R; the dispatcher or the analysis agent copies the rows into substack/data/MANIFEST.md once the files are the operator's real downloads)", "", manifest_rows_template(ST26)), file.path(OUT, "manifest_rows_2026.md"))
  treated_states <- sort(unique(T26$st)); states_present <- ST26[rows > 0]$state
  states_missing <- setdiff(treated_states, states_present)
  cat("States with treated seats:", length(treated_states), "| imported:", length(intersect(treated_states, states_present)), "| missing:", length(states_missing), paste(states_missing, collapse = " "), "\n")
  num("states_results_imported_n", length(intersect(treated_states, states_present)), "states", "States with treated seats whose 2026 results file was read (download or operator upload)", "states_2026.csv")
  num("states_results_manual_n", nrow(ST26[rows > 0 & grepl("^upload|fixture: (canonical|SC)", source) & state %in% treated_states]), "states", "States whose 2026 results file came from the operator's uploads (NC downloads itself; MN and AL count as uploads unless fetched from a URL in their README.txt)", "states_2026.csv")
  num("states_results_feed_n", nrow(ST26[rows > 0 & grepl("^feed", source) & state %in% treated_states]), "states", "States whose 2026 results came from the public data feed or data file of the official results application (D25 GA, D26 IN, D27 VA, D28 SC, D29 IA; operator authorisation 2026-11-04, BRIEF.md section 8; from 2026-11-06 also D38 TX, the ENR data file, operator authorisation 2026-11-06). Revise round 2: Arizona's Media Export (D39) is counted as a plain download (states_results_download_n), as review_analysis_v6.md finding 2 classed it; no feed is requested from Arizona's application (W32)", "states_2026.csv")
  num("states_results_download_n", nrow(ST26[rows > 0 & grepl("^download", source) & state %in% treated_states]), "states", "States whose 2026 results came from a plain official download link (D11 NC, D24 MN; from 2026-11-06 also D40 NM, the SOS site's All Results CSV export; from revise round 2 also D39 AZ, the official results page's Media Export link)", "states_2026.csv")
  # revise round 1 (2026-11-06): which Texas data version the run used (the D38 feed when present and not older than the operator's file)
  num("tx_enr_data_version_used", if (nrow(ST26[state == "TX" & rows > 0 & grepl("^feed", source)])) TX_VERSIONS$feed else TX_VERSIONS$operator, "version", "Texas: the data version (enr/53815/<n>) of the ENR data file this run read: the D38 feed copy when present and not older than the operator's browser copy, else the operator's file (uploads/N02)", "D38,D30")
  num("tx_enr_data_version_operator_file", TX_VERSIONS$operator, "version", "Texas: the data version of the operator's browser copy of 4 November 22:02 UTC (uploads/N02; MANIFEST D30), the fallback", "D30")
  num("states_results_missing_n", length(states_missing), "states", "States with treated seats and no usable 2026 results file (excluded and counted)", "states_2026.csv")
  num("treated_units_excluded_missing_state", nrow(T26[st %in% states_missing]), "units", "Treated units excluded because their state's 2026 results file is absent or could not be converted", "states_2026.csv")
  # D35 (review_analysis_v14.md section 8; revise round 12, 2026-11-24): the flag results_vintage_certified (0 since stage 2) is REPLACED by
  # results_states_marked_certified_or_official_n, written with the status statements below. The old id is no longer written.
  # -- stage 2d, step 1 (W20; review_analysis_v4.md finding 1): a state whose feed or file reports fewer reporting units
  # (precincts, polling locations, election districts, counties or areas, as the file counts them) than its total is
  # incomplete; every treated and control unit of it is held out of the vote-share pairs and the defeat rates. The unit
  # stays in units_2026_scored.csv with held_incomplete = TRUE and its outcome columns filled. A scoring step, not a rule
  # change: nothing in the list, the register, the coding, the controls or the thresholds changes.
  # ---- D35 (ruling W82 of 2026-11-21, review_analysis_v14.md section 3, item 7; revise round 12, 2026-11-24) ----
  # Step 1 is the completeness test of an unofficial count. Where the election authority's own source states that the results
  # it serves are certified or official, the state passes step 1 whatever its unit counter reads; the counter and the
  # statement are both recorded. What counts as the statement, by the closed list of W82 point 3:
  #   (a) Indiana: the settings feed's Certified flag reads T;
  #   (b) a feed or export of the Enhanced Voting kind (Arizona, Georgia, Virginia): its own field reads official
  #       (isOfficialResults true, or a status field of the export that reads official or certified);
  #   (c) a state file or document titled certified results, official canvass or statement of votes (W82_TITLED: none read);
  #   (d) the county route (New Jersey, Pennsylvania, Wisconsin): W55 stands, the state pair is its counter.
  # What never counts (point 4): "Final Unofficial", a date, a calendar, a counter that has stopped, a heading over an
  # application the code cannot read; New York's pages say in their own words that the count is incomplete.
  # Every state's statement is QUOTED in states_2026.csv (status_statement, statement_source); no state enters without it.
  # Nothing else changes: the list, the controls, the estimator, the 20-seat floor and W20, W25, W36 and W55 are as before.
  w82_q <- function(re, x) { m <- regmatches(x, regexpr(re, x, perl = TRUE)); if (length(m)) m else NA_character_ }
  W82_COUNTY_ROUTE <- c("NJ", "PA", "WI"); W82_TITLED <- character()
  W82_RE <- c(TX = "UNOFFICIAL RESULTS", NM = "Unofficial Results", AL = "Unofficial \\(ENR Export Data\\)", OH = "README.txt: Unofficial", TN = "Final Unofficial Results")
  w82_az <- function(path) {   # the export's own official, unofficial, certified or status fields, wherever they stand in the file
    f <- trimws(strsplit(path, ";", fixed = TRUE)[[1]]); f <- f[grepl("\\.json$", f) & file.exists(f)]; if (!length(f)) return(list(q = "the export was not read as a JSON file by this run", pass = FALSE))
    raw <- readChar(f[1], file.size(f[1]), useBytes = TRUE)
    m <- unique(regmatches(raw, gregexpr("\"(is)?(un)?official[A-Za-z]*\"\\s*:\\s*(\"[^\"]{0,60}\"|true|false|null)|\"(is)?certified[A-Za-z]*\"\\s*:\\s*(\"[^\"]{0,60}\"|true|false|null)|\"(results|election)Status\"\\s*:\\s*\"[^\"]{0,60}\"", raw, ignore.case = TRUE, perl = TRUE, useBytes = TRUE))[[1]])
    keys <- unique(sub("^\"([^\"]+)\".*$", "\\1", regmatches(substr(raw, 1, 400), gregexpr("\"[A-Za-z]+\"\\s*:", substr(raw, 1, 400)))[[1]])); rm(raw); gc(verbose = FALSE)
    if (!length(m)) return(list(q = sprintf("none: the Media Export carries no official, unofficial or certified field (its first keys: %s; its only status fields are the reportingStatus of each precinct and count group). The word UNOFFICIAL in reporting_status is this script's label since revise round 2, not the file's", paste(utils::head(keys, 5), collapse = ", ")), pass = FALSE))
    ml <- tolower(m); pass <- any(grepl("\"is(official|certified)[a-z]*\"\\s*:\\s*true", ml) | (grepl(":\\s*\"[^\"]*(official|certified)", ml) & !grepl("unofficial", ml)))
    list(q = paste(utils::head(m, 6), collapse = " ; "), pass = pass) }
  ST26[, `:=`(status_statement = NA_character_, statement_source = NA_character_, statement_passes = FALSE)]
  for (i in seq_len(nrow(ST26))) { s_ <- ST26$state[i]; rs <- ST26$reporting_status[i]; q <- NA_character_; src_ <- ""; pass <- FALSE
    if (!isTRUE(ST26$rows[i] > 0)) { q <- "no official source read"; src_ <- "none" }
    else if (s_ == "IN") { q <- w82_q("Certified [A-Za-z]+", rs); src_ <- "W82 (a): the settings feed's Certified flag (D26)"; pass <- identical(q, "Certified T") }
    else if (s_ %in% c("GA", "VA")) { q <- w82_q("isOfficialResults (true|false)", rs); src_ <- "W82 (b): the election feed's isOfficialResults field"; pass <- identical(q, "isOfficialResults true") }
    else if (s_ == "AZ") { a_ <- w82_az(ST26$path[i]); q <- a_$q; pass <- isTRUE(a_$pass); src_ <- "W82 (b): the Media Export's own fields (D39; the election status feed is not requested, W32)" }
    else if (s_ %in% W82_COUNTY_ROUTE) { q <- "county route: no state statement; each county file states its own status (W55)"; src_ <- "W82 (d): W55 stands; the state pair is its counter" }
    else if (s_ == "NY") { q <- w82_q("site banner: [^;]*", rs); src_ <- "the operator's pages (27 November from round 14; 4 November before): the site's own banner (a source that says the count is incomplete stays out; W82 point 4)" }
    else if (s_ == "MI") { q <- w82_q("RECORDS: [0-9]+ RESULTS: [A-Z]+", rs); src_ <- "W82 (c), round 14: the last line of the state's own vote history Election Data file (the operator's note quotes the page: Type: STATE GENERAL, OFFICIAL; Counties: 83/83)"; pass <- isTRUE(grepl("RESULTS: OFFICIAL$", q)) }
    else if (s_ %in% names(W82_RE)) { q <- w82_q(W82_RE[[s_]], rs); src_ <- "the file, feed or page as read (reporting_status)" }
    else { q <- "none stated in the file, feed or export read"; src_ <- "the file, feed or export as read" }
    if (s_ %in% W82_TITLED) { pass <- TRUE; src_ <- paste(src_, "| W82 (c): a state file titled certified results, official canvass or statement of votes") }
    if (is.na(q)) q <- "none found in the status text read"
    set(ST26, i, "status_statement", q); set(ST26, i, "statement_source", src_); set(ST26, i, "statement_passes", pass) }
  ST26[, counter_short := rows > 0 & is.finite(units_reporting) & is.finite(units_total) & units_reporting < units_total]
  ST26[, entered_on_statement := counter_short & statement_passes & !(state %in% c(W82_COUNTY_ROUTE, "NY"))]
  ST26[, held_incomplete := counter_short & !entered_on_statement]
  ST26[, step1_status := fifelse(is.na(rows) | rows <= 0, "no official source", fifelse(held_incomplete, "held out (counter short, no certified or official statement)", fifelse(entered_on_statement, "ENTERED ON ITS STATEMENT (W82): counter short, source marked certified or official", "complete by its counter")))]
  fwrite(ST26, file.path(OUT, "states_2026.csv"))
  cat("D35 (W82): status statements and step 1\n"); print(ST26[, .(state, units_reporting, units_total, counter_short, statement_passes, entered_on_statement, held_incomplete, status_statement = substr(status_statement, 1, 90))])
  w82_marked <- ST26[rows > 0 & statement_passes == TRUE]$state; w82_entered <- ST26[entered_on_statement == TRUE]$state; counter_short_states <- ST26[counter_short == TRUE]$state
  num("results_states_marked_certified_or_official_n", length(w82_marked), "states", paste0("D35 (ruling W82): imported states whose own source marks its count certified or official, by the closed list of W82 point 3 (Indiana's Certified flag T; isOfficialResults true or an official status field in an Enhanced Voting feed or export; a state file titled certified results, official canvass or statement of votes): ", if (length(w82_marked)) paste(w82_marked, collapse = ", ") else "none", ". Replaces the flag results_vintage_certified. Every state's statement is quoted in states_2026.csv"), "states_2026.csv")
  num("w82_states_counter_short_n", length(counter_short_states), "states", paste0("Imported states whose reporting-unit counter is below its total at this run: ", paste(counter_short_states, collapse = ", ")), "states_2026.csv")
  num("w82_states_entered_on_statement_n", length(w82_entered), "states", paste0("States that pass step 1 on their authority's own statement with a short counter (ruling W82, a reading made on 2026-11-21 with the unfinished counts known): ", if (length(w82_entered)) paste(sprintf("%s (%s of %s; \"%s\")", w82_entered, ST26[match(w82_entered, state)]$units_reporting, ST26[match(w82_entered, state)]$units_total, ST26[match(w82_entered, state)]$status_statement), collapse = "; ") else "none"), "states_2026.csv")
  num("w82_states_complete_by_counter_n", nrow(ST26[rows > 0 & counter_short == FALSE]), "states", paste0("Imported states complete by their own counter (the states of the comparison on counter-complete states only): ", paste(ST26[rows > 0 & counter_short == FALSE]$state, collapse = ", ")), "states_2026.csv")
  incomplete_states <- ST26[held_incomplete == TRUE]$state
  cat("States held incomplete under step 1 (reporting units below the total):", length(incomplete_states), paste(incomplete_states, collapse = " "), "\n")
  print(ST26[rows > 0, .(state, units_reporting, units_total, held_incomplete)])
  num("results_states_incomplete_reporting_n", length(incomplete_states), "states", "Imported states whose file, feed or README.txt shows fewer reporting units (precincts, polling locations, election districts, counties or areas) than the total; every treated and control unit of these states is held out of the pairs and the defeat rates (W20)", "states_2026.csv")
  in_row <- ST26[state == "IN"]
  num("in_precincts_reporting", if (nrow(in_row) && in_row$rows > 0) in_row$units_reporting else NA_real_, "precincts", "Indiana: precincts reporting statewide in the office-category list feed (D26) at this run's fetch (NA when the feed was not read)", "D26")
  num("in_precincts_total", if (nrow(in_row) && in_row$rows > 0) in_row$units_total else NA_real_, "precincts", "Indiana: precincts in total in the office-category list feed (D26); Indiana's seats enter the aggregates only when in_precincts_reporting equals this", "D26")
  CST26 <- O$contests
  fwrite(CST26, file.path(OUT, "contest_status_2026.csv"))
  # -- scoring (the frozen specification; nothing in the list, the register, the coding, the controls or the thresholds changes) --
  U <- score_outcome(U26, res26)
  U[st %in% states_missing, `:=`(defeated = NA, out_share = NA_real_, inc_on_ballot = NA, open_seat = NA)]
  # revise round 6 (R21): in a state read by county, a unit whose district was not imported (a county is missing) has no
  # 2026 file at all; it is treated as a unit of a missing state, not as a contest absent from a file
  route_unread_ids <- if (length(COUNTY_IMPORT)) U[st %in% names(COUNTY_IMPORT) & is.na(out_winner)]$unit_id else character()   # dispatch 2: every state read by county (Pennsylvania, Wisconsin)
  U[unit_id %in% route_unread_ids, `:=`(defeated = NA, out_share = NA_real_, inc_on_ballot = NA, open_seat = NA)]
  U[, d_share := fifelse(lines_same & base_contested & out_contested & inc_on_ballot, out_share - base_share, NA_real_)]
  U[, d_pres := fifelse(term == 2, r2_2024 - r2_2020, r2_2020 - r2_2016)]   # county presidential swing before the window (E3 placebo)
  # own-seat pre-trend (E2): two-year units on unchanged 2022-2024 lines, same winner, contested and complete both years
  pre <- merge(C22[, .(st, office, dist, s22 = winner_share, w22 = winner_last, c22 = major_contested & complete)], C24[, .(st, office, dist, s24 = winner_share, w24 = winner_last, c24 = major_contested & complete)], by = c("st","office","dist"))
  pre <- pre[w22 == w24 & c22 & c24][, pre_ok := mapply(lines_ok, st, c("STATE HOUSE"="lower","STATE SENATE"="upper","US HOUSE"="ushouse")[office], "2022-2024")]
  U <- merge(U, pre[pre_ok == TRUE, .(st, office, dist, d_pre = s24 - s22)], by = c("st","office","dist"), all.x = TRUE)
  U[term != 2, d_pre := NA_real_]
  # the hold-out flags: primary (state level, step 1) and the DIAGNOSTIC variant (the unit's own contest incomplete:
  # fewer reporting units than its total in that contest, or, where the file gives only a county-level or state-level
  # statement, that statement; never presented as primary; for the reviewer's ruling at dispatch 20)
  if (nrow(CST26)) U <- merge(U, CST26[, .(st, office, dist, contest_units_reporting = units_reporting, contest_units_total = units_total, contest_complete = complete, contest_reporting_status = text)], by = c("st", "office", "dist"), all.x = TRUE)
  else U[, `:=`(contest_units_reporting = NA_real_, contest_units_total = NA_real_, contest_complete = NA, contest_reporting_status = NA_character_)]
  U[chamber == "county" & st %in% states_present & is.na(contest_reporting_status), `:=`(contest_complete = !"NC" %in% incomplete_states, contest_reporting_status = "county commissioner contest; no reporting field in the NC file")]
  U <- merge(U, ST26[, .(st = state, state_reporting_status = reporting_status, state_units_reporting = units_reporting, state_units_total = units_total)], by = "st", all.x = TRUE)
  U[, held_incomplete := !is.na(out_winner) & st %in% incomplete_states]
  U[, held_incomplete_district := !is.na(out_winner) & fifelse(!is.na(contest_complete), !contest_complete, st %in% incomplete_states)]
  U[is.na(out_winner), contest_reporting_status := NA_character_]
  TU <- U[treated == TRUE]
  held_T <- TU[held_incomplete == TRUE]; held_C <- U[treated == FALSE & held_incomplete == TRUE & unit_id %in% MC26$control_unit]
  cat("Treated units HELD OUT under step 1 (state incomplete):", nrow(held_T), "\n"); print(held_T[, .(unit_id, incumbent, party, out_winner, out_share = round(out_share, 3), d_share = round(d_share * 100, 2), defeated, contest_reporting_status)], nrows = 200)
  cat("Primary-set control units HELD OUT under step 1:", nrow(held_C), "\n"); print(held_C[, .(unit_id, incumbent, party, out_winner, d_share = round(d_share * 100, 2), defeated, contest_reporting_status)], nrows = 200)
  cat("DIAGNOSTIC variant (own contest incomplete): treated held", nrow(TU[held_incomplete_district == TRUE]), "| controls held", nrow(U[treated == FALSE & held_incomplete_district == TRUE & unit_id %in% MC26$control_unit]), "\n")
  print(U[(treated == TRUE | unit_id %in% MC26$control_unit) & !is.na(out_winner) & (held_incomplete | held_incomplete_district), .(unit_id, treated, held_incomplete, held_incomplete_district, contest_reporting_status)], nrows = 300)
  num("treated_units_held_incomplete_count", nrow(held_T), "units", "Treated units with a 2026 outcome read but held out of the vote-share pairs and the defeat rates because their state's file or feed reports fewer reporting units than its total (step 1, W20); named in NOTES.md and run_log.txt", "2026 results")
  num("controls_held_incomplete_count", nrow(held_C), "units", "Primary-set matched-control units with a 2026 outcome read but held out for the same reason (step 1, W20)", "2026 results")
  num("treated_units_held_incomplete_districtcomplete_count", nrow(TU[held_incomplete_district == TRUE]), "units", "DIAGNOSTIC variant (not primary): treated units held out only because their own 2026 contest is incomplete (fewer reporting units than its total in that contest, or the county- or state-level statement where the file gives no contest-level status)", "2026 results")
  num("controls_held_incomplete_districtcomplete_count", nrow(U[treated == FALSE & held_incomplete_district == TRUE & unit_id %in% MC26$control_unit]), "units", "DIAGNOSTIC variant (not primary): primary-set control units held out because their own 2026 contest is incomplete", "2026 results")
  # -- revise round 2 (2026-11-06; analysis requests R7, R8, R9): New Jersey's import record, the Ohio re-download check and
  #    the Arizona status source; converters and records only, no rule of the frozen specification changes --
  if (!is.null(NJ_IMPORT) && !TEST_MODE) {
    fwrite(NJ_IMPORT$county_rows, file.path(OUT, "nj_2026_county_rows.csv")); fwrite(NJ_IMPORT$coverage[, .(dist, n_expected, n_present, missing, all_counties_present, units_reporting, units_total, all_finite, all_reporting, complete, detail)], file.path(OUT, "nj_2026_districts.csv")); fwrite(NJ_IMPORT$spotcheck, file.path(OUT, "nj_2026_spotcheck.csv"))
    cat("NJ county files read:", NJ_IMPORT$files, "| county status lines:\n"); print(NJ_IMPORT$county_status, nrows = 20)
    num("nj_county_files_read", NJ_IMPORT$files, "files", if (is.null(NJ_IMPORT$origin)) "New Jersey (R7): the operator's county results files read from substack/data/uploads/N09/NJ/ (eleven Clarity summary.zip exports, Salem's LiveVoterTurnout summary CSV, the Hunterdon, Sussex and Warren county PDFs; DOWNLOAD_LOG_ROUND2.md, D41 to D55)" else "New Jersey (R7, R15): county results files read, one per county (eleven Clarity summary.zip exports, Salem's LiveVoterTurnout summary CSV, the Hunterdon, Sussex and Warren county PDFs; D41 to D55); from revise round 5 each is the code's fetch of 2026-11-10 where that could be fetched and read, else the operator's file of 2026-11-06 (nj_counties_code_fetched_n, nj_counties_operator_file_n)", "D41-D55")
    if (!is.null(NJ_IMPORT$origin)) { og <- NJ_IMPORT$origin   # revise round 5 (R15): county by county, the source and the reporting pair of the county's House rows
      cr <- unique(NJ_IMPORT$county_rows[office == "US HOUSE" & dist %in% NJ_IMPORT$kept, .(county, dist, units_reporting, units_total)])
      cs_ <- cr[, .(house_units_reporting = if (all(is.finite(units_reporting))) sum(units_reporting) else NA_real_, house_units_total = if (all(is.finite(units_total))) sum(units_total) else NA_real_, pairs = paste0("NJ-", dist, " ", fifelse(is.finite(units_reporting), as.character(units_reporting), "no count"), " of ", fifelse(is.finite(units_total), as.character(units_total), "no total stated"), collapse = "; ")), by = county]
      og <- merge(og, cs_, by = "county", all.x = TRUE); og[, complete_as_stated := is.finite(house_units_reporting) & is.finite(house_units_total) & house_units_reporting >= house_units_total]
      fwrite(og[, .(county, origin, reason, file = basename(file), version, fetched_utc, last_modified, url, identical_to_operator_file, house_units_reporting, house_units_total, pairs, complete_as_stated)], file.path(OUT, "nj_2026_county_sources.csv"))
      cat("NJ (round 5) county sources and reporting pairs:\n"); print(og[, .(county, origin, version = substr(version, 1, 24), identical_to_operator_file, pairs, complete_as_stated)])
      num("nj_counties_code_fetched_n", sum(og$origin == "code"), "counties", paste0("New Jersey (R15): counties whose export the code fetched on 2026-11-10 and the converter read: ", paste(og[origin == "code"]$county, collapse = ", ")), "D41-D55")
      num("nj_counties_operator_file_n", sum(og$origin == "operator"), "counties", paste0("New Jersey (R15): counties for which the operator's file of 2026-11-06 stands, with the reason: ", paste(og[origin == "operator", paste0(county, " (", reason, ")")], collapse = "; ")), "D41-D55")
      num("nj_code_files_identical_to_operator_n", sum(og$origin == "code" & og$identical_to_operator_file), "counties", paste0("New Jersey (R15): code fetches byte-identical (SHA-256) with the operator's file of 2026-11-06, so the county posted nothing newer: ", paste(og[origin == "code" & identical_to_operator_file == TRUE]$county, collapse = ", ")), "D41-D55")
      num("nj_code_files_newer_than_operator_n", sum(og$origin == "code" & !og$identical_to_operator_file), "counties", paste0("New Jersey (R15): code fetches that differ from the operator's file of 2026-11-06 (a newer export): ", paste(og[origin == "code" & identical_to_operator_file == FALSE, paste0(county, " (version ", version, ")")], collapse = ", ")), "D41-D55")
      num("nj_counties_complete_as_stated_n", sum(og$complete_as_stated), "counties", paste0("New Jersey (R15): counties whose file states a reporting pair for every House contest of an imported district and reports every unit: ", paste(og[complete_as_stated == TRUE]$county, collapse = ", ")), "D41-D55")
      num("nj_counties_short_or_unstated_n", sum(!og$complete_as_stated), "counties", paste0("New Jersey (R15): counties whose file reports fewer units than its total or states no pair: ", paste(og[complete_as_stated == FALSE, paste0(county, " (", pairs, ")")], collapse = "; ")), "D41-D55")
      for (i in seq_len(nrow(og))) { L <- grep("for (i in seq_len(nrow(og))) { L <- grep(", script_lines, fixed = TRUE)[1]; z <- og[i]; p <- paste0("nj_county_", tolower(gsub(" ", "_", z$county)), "_")
        num(paste0(p, "source_code"), as.integer(z$origin == "code"), "flag", paste0(z$county, " County (R15): 1 when the file read is the code's fetch of 2026-11-10 (", fcoalesce(z$version, ""), "; fetched ", fcoalesce(z$fetched_utc, ""), "), 0 when it is the operator's file of 2026-11-06", if (nzchar(z$reason)) paste0(" (", z$reason, ")") else ""), "D41-D55", line = L)
        num(paste0(p, "house_units_reporting"), z$house_units_reporting, "reporting units", paste0(z$county, " County: reporting units reporting over the county's House contests of the imported districts, as the file counts them (", z$pairs, "); NA when the file states no count"), "D41-D55", line = L)
        num(paste0(p, "house_units_total"), z$house_units_total, "reporting units", paste0(z$county, " County: reporting units in total over the same contests; NA when the file states no total"), "D41-D55", line = L) } }
    num("nj_districts_imported_n", length(NJ_IMPORT$kept), "districts", paste0("New Jersey: US House districts summed over their counties and imported because every county the district intersects (TIGER, DCX) is present: ", paste0("NJ-", NJ_IMPORT$kept, collapse = ", ")), "D41-D55")
    num("nj_districts_partial_not_imported_n", length(NJ_IMPORT$dropped), "districts", paste0("New Jersey: US House districts present in the county files but with a county missing, so not imported (neither treated nor controls): ", paste0("NJ-", NJ_IMPORT$dropped, collapse = ", ")), "D41-D55")
    num("nj_counties_present_n", uniqueN(NJ_IMPORT$county_rows$county), "counties", "New Jersey: counties with a results file read (the 15 counties of NJ-2, NJ-3, NJ-4 and NJ-7 in TIGER)", "D41-D55")
    for (i in seq_len(nrow(NJ_IMPORT$coverage))) { cv <- NJ_IMPORT$coverage[i]; if (!cv$all_counties_present) next; L <- grep("for (i in seq_len(nrow(NJ_IMPORT$coverage)))", script_lines, fixed = TRUE)[1]; p <- paste0("nj_cd", cv$dist, "_")
      num(paste0(p, "counties_expected"), cv$n_expected, "counties", paste0("NJ-", cv$dist, ": counties the district intersects (TIGER county-coverage test, DCX)"), "D16", line = L)
      num(paste0(p, "counties_present"), cv$n_present, "counties", paste0("NJ-", cv$dist, ": of those, counties whose file is present"), "D41-D55", line = L)
      num(paste0(p, "units_reporting"), cv$units_reporting, "reporting units", paste0("NJ-", cv$dist, ": reporting units reporting, summed over the county files' House contest rows that state a pair, as each file counts them (", cv$detail, ")"), "D41-D55", line = L)
      num(paste0(p, "units_total"), cv$units_total, "reporting units", paste0("NJ-", cv$dist, ": reporting units in total over the same county rows"), "D41-D55", line = L)
      num(paste0(p, "complete_district"), as.integer(cv$complete), "flag", paste0("NJ-", cv$dist, ": 1 when every county is present, every county states a pair and every pair is complete (the district-level DIAGNOSTIC, W25); 0 otherwise (", cv$detail, ")"), "D41-D55", line = L) }
    bl <- NJ_IMPORT$county_rows[county == "Burlington" & office == "US HOUSE" & dist == 3][1]
    num("nj_burlington_cd3_units_reporting", bl$units_reporting, "districts", "Burlington County's Clarity export, CD3 contest: num District rptg (the operator's log quotes 372 of 415 from the page's summary.json at 20:20 UTC; the summary.csv export of the same download carries this value)", "D42")
    num("nj_burlington_cd3_units_total", bl$units_total, "districts", "Burlington County's Clarity export, CD3 contest: num District total", "D42")
    num("nj_state_units_reporting", NJ_IMPORT$state_reporting, "reporting units", "New Jersey, step 1 (W20, W25, state level): reporting units reporting summed over the imported districts' county rows that state a pair (the state's 'file' is the set of county files)", "D41-D55")
    num("nj_state_units_total", NJ_IMPORT$state_total, "reporting units", "New Jersey, step 1: reporting units in total over the same rows; New Jersey is held out while the first is below this", "D41-D55")
    num("nj_held_incomplete", as.integer("NJ" %in% incomplete_states), "flag", "1 when New Jersey is held out under step 1 (state level, primary): its county files report fewer reporting units than their total", "D41-D55")
    num("nj_treated_held_incomplete_n", nrow(held_T[st == "NJ"]), "units", "New Jersey treated units (NJ-2 Van Drew) with a 2026 outcome read and held out under step 1", "D41-D55")
    num("nj_controls_held_incomplete_n", nrow(held_C[st == "NJ"]), "units", "New Jersey primary-set control units (NJ-3, NJ-4, NJ-7) with a 2026 outcome read and held out under step 1", "D41-D55")
    num("nj_mail_in_window_days", 6L, "days", "New Jersey: mail-in ballots are accepted up to six days after the polls close (the Monmouth County results page banner, quoted in the operator's DOWNLOAD_LOG_ROUND2.md of 2026-11-06), so ballots could arrive until 9 November 2026; that window has ended at revise round 5 (2026-11-10) and the county files are still unofficial", "DOWNLOAD_LOG_ROUND2.md")
    num("nj_spotcheck_rows_n", nrow(NJ_IMPORT$spotcheck), "rows", "New Jersey spot check: candidate vote totals (two contests per county, the Republican and the Democrat) transcribed from each of the operator's county files of 2026-11-06 as served and compared with the converter's county rows of those files (from revise round 5 the operator's files are read on their own for this check)", "D41-D55")
    num("nj_spotcheck_mismatches_n", sum(!NJ_IMPORT$spotcheck$match), "rows", "New Jersey spot check: rows where the converter's value differs from the file as served (0 expected)", "D41-D55")
  }
  # revise round 5 (R16): what the hosts behind a bot-protection service answered the plain client string (output/requests_round5_log.csv)
  if (!is.null(R16_LOG) && !TEST_MODE) { x <- R16_LOG[id == "R16" & requested == "TRUE"]; x[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]
    hh <- x[, .(state = state[1], refused = any(refused == "TRUE"), results_answered = any(!grepl("robots", what) & refused != "TRUE" & status == "200"), robots_answered = any(grepl("robots", what) & refused != "TRUE" & status == "200"), requests = .N, answers = paste(unique(answer[refused == "TRUE"]), collapse = "; ")), by = host]
    cat("R16: hosts behind a bot-protection service called with the plain client string:\n"); print(hh)
    num("r16_hosts_tested_n", nrow(hh), "hosts", paste0("Robot-check clause lifted (R16, 2026-11-10): official results hosts behind a bot-protection service that the script called with its plain client string (robots.txt first, then the results address): ", paste0(hh$state, " ", hh$host, collapse = "; ")), "requests_round5_log.csv")
    num("r16_hosts_refused_n", sum(hh$refused), "hosts", paste0("R16: of those, hosts that refused or challenged the script (it then stopped calling the host; one later attempt at least ten minutes on, refused again): ", paste0(hh[refused == TRUE]$host, " (", hh[refused == TRUE]$answers, ")", collapse = "; ")), "requests_round5_log.csv")
    num("r16_hosts_results_answered_n", sum(hh$results_answered), "hosts", "R16: hosts whose results address answered the plain client string with content (0: lifting the clause obtained no results on 2026-11-10)", "requests_round5_log.csv")
    num("r16_hosts_robots_answered_n", sum(hh$robots_answered), "hosts", paste0("R16: hosts that answered the robots.txt request (the terms check) before refusing the results address: ", paste(hh[robots_answered == TRUE]$host, collapse = "; ")), "requests_round5_log.csv")
    pa <- x[state == "PA"]
    num("pa_r16_requests_made_n", nrow(pa), "requests", paste0("Pennsylvania (R16): requests the script made to the Report Center host www.electionreturns.pa.gov on 2026-11-10 under the lifted clause (", paste(substr(pa$requested_utc, 12, 19), collapse = " and "), " UTC; each the robots.txt request, each answered with ", paste(unique(pa$answer), collapse = "; "), ", HTTP ", paste(unique(pa$status), collapse = "/"), "). Relabelled in revise round 6 (D11, ruling W45): these are the two GUARDED robots.txt requests only; the script sent the host four requests in round 5 (pa_r16_requests_all_round5_n), because the unguarded dry-run test asked for the Report Center page twice at about 13:25 UTC after two refusals"), "requests_round5_log.csv")
    pa_all <- R16_LOG[grepl("^https://www\\.electionreturns\\.pa\\.gov", url) & requested == "TRUE" & substr(requested_utc, 1, 10) == "2026-11-10" & run_id >= "20261110T13"]
    num("pa_r16_requests_all_round5_n", nrow(pa_all) + sum(grepl("up to two tries", pa_all$what)), "requests", paste0("Pennsylvania (R16; deferred fix D11, ruling W45 correction 2): ALL requests the script sent the Report Center host in the round 5 dispatch of 2026-11-10: ", nrow(pa_all), " logged rows (", paste(substr(pa_all$requested_utc, 12, 19), collapse = ", "), " UTC) plus one unlogged second try of the Report Center page three seconds after the logged one (the unguarded fetch() of the dry-run test block repeated any answer but HTTP 200 once); every request was answered with an Imperva incident page, HTTP 403, and nothing was read"), "requests_round5_log.csv")
    num("pa_r16_treated_seats_read_n", if (!is.null(PA_IMPORT)) 0L else nrow(U[st == "PA" & treated == TRUE & !is.na(out_winner)]), "seats", "Pennsylvania (R16): treated seats whose 2026 result the code read from the Report Center (0 of 7: the host refused the script's first request in both attempts, so the state stays missing)", "requests_round5_log.csv")
    num("pa_r16_control_seats_read_n", if (!is.null(PA_IMPORT)) 0L else nrow(U[st == "PA" & treated == FALSE & unit_id %in% MC26$control_unit & !is.na(out_winner)]), "seats", "Pennsylvania (R16): matched control seats read from the Report Center (0)", "requests_round5_log.csv")
    # D13 (ruling W45, correction 2): the record of the lapses of round 5, one row per request. The 17 rows that were added
    # to requests_round5_log.csv from the run log stand for 17 TESTS; fetch() repeated every answer but HTTP 200 once, three
    # seconds later, so 12 of them (the 11 refused tests and the South Carolina 404) were sent twice. The round 5 log is a
    # closed record and is not edited; the second tries and the correction of row 103 are written to an addendum.
    lap <- R16_LOG[grepl("sent by fetch\\(\\) outside the guard", what)]; lap2 <- lap[status != "200" | is.na(status) | status == ""]
    add_rows <- rbind(lap2[, .(log_row_of_first_try = match(paste(run_id, requested_utc, url), paste(R16_LOG$run_id, R16_LOG$requested_utc, R16_LOG$url)) + 1L, run_id, requested_utc = paste0(format(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC") + 3, "%Y-%m-%d %H:%M:%S", tz = "UTC"), " UTC (about; three seconds after the first try)"), state, url, status, refused, answer, note = "second try of the unguarded fetch(), not logged at the time; its answer is the one the log row shows (fetch() logged only its last try)")],
                      R16_LOG[grepl("MediaResult/171", url) & run_id == "20261110T132138Z", .(log_row_of_first_try = match(paste(run_id, requested_utc, url), paste(R16_LOG$run_id, R16_LOG$requested_utc, R16_LOG$url)) + 1L, run_id, requested_utc, state, url, status, refused = "TRUE", answer = "CAPTCHA page (Radware), 15,087 bytes; logged at the time as an HTML page", note = "correction of the log row (W49, D13): the answer was the CAPTCHA page, so refused should read TRUE; no second request (fetch() stops at HTTP 200)")])
    if (!TEST_MODE) fwrite(add_rows, file.path(OUT, "requests_round5_addendum.csv"))
    num("r5_lapse_test_rows_n", nrow(lap), "rows", "Round 5 lapses (D13, ruling W45): rows of requests_round5_log.csv that were added from the run log for the dry-run test block of run 20261110T132138Z, which still used the unguarded fetch(); each row is one TEST", "requests_round5_log.csv")
    num("r5_lapse_second_tries_n", nrow(lap2), "requests", "Round 5 lapses (D13): of those tests, the ones whose first answer was not HTTP 200 (11 refusals and the South Carolina 404), each of which fetch() sent a second time three seconds later; listed in output/requests_round5_addendum.csv", "requests_round5_addendum.csv")
    num("r5_lapse_requests_n", nrow(lap) + nrow(lap2), "requests", "Round 5 lapses (D13): requests the 17 test rows stand for (17 first tries and 12 second tries)", "requests_round5_addendum.csv") }
  # =============================================================================================================
  # REVISE ROUND 6 (2026-11-10; analysis requests R19 to R21 and R23): the New Jersey terms outcome (D10), the unit of the
  # held-out states' reporting pairs (D15), the request record of the round, the county map (R20) and Pennsylvania by
  # county (R21). Records and one partial state import; no rule of the frozen specification changes.
  # =============================================================================================================
  if (!TEST_MODE) {
    r6_logf <- "substack/analysis/output/requests_round6_log.csv"
    R6_LOG <- if (file.exists(r6_logf)) fread(r6_logf, colClasses = "character", sep = ",") else NULL
    R6_LOG_ALL <- R6_LOG
    if (!is.null(R6_LOG)) { R6_LOG[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; R6_LOG_ALL <- copy(R6_LOG)
      R6_LOG <- R6_LOG[requested_utc < "2026-11-11"]   # dispatch 3: the ids r6_ and r6d2_ describe the requests of 2026-11-10 (dispatches 1 and 2) and keep doing so; the requests of 2026-11-11 are under r6d3_
      m6 <- R6_LOG[requested == "TRUE"]
      ref6 <- m6[refused == "TRUE", .(first_refusal = min(requested_utc), answer = answer[1]), by = host]
      after <- merge(m6, ref6, by = "host")[requested_utc > first_refusal]
      lap202 <- m6[status == "202" & refused != "TRUE"]
      rep6 <- m6[, .N, by = url][N > 1]
      cat("Round 6 request record: rows", nrow(R6_LOG), "| requests made", nrow(m6), "| hosts", uniqueN(m6$host), "| hosts that refused or did not answer", nrow(ref6), "| requests to a host after it refused", nrow(after), "| HTTP 202 answers not classed as a challenge at the time", nrow(lap202), "\n")
      num("r6_requests_made_n", nrow(m6), "requests", paste0("Revise round 6: requests the script sent on 2026-11-10 from ", substr(min(m6$requested_utc), 12, 19), " to ", substr(max(m6$requested_utc), 12, 19), " UTC, every one through the guarded requester (one row per request in output/requests_round6_log.csv)"), "requests_round6_log.csv")
      num("r6_requests_withheld_n", nrow(R6_LOG[requested != "TRUE"]), "requests", "Revise round 6: requests the guard withheld (the host had refused earlier, or its robots.txt disallows the path); one row each in the log", "requests_round6_log.csv")
      num("r6_hosts_requested_n", uniqueN(m6$host), "hosts", "Revise round 6: distinct hosts the script sent a request to", "requests_round6_log.csv")
      num("r6_hosts_refused_n", nrow(ref6), "hosts", paste0("Revise round 6: hosts that refused the script or did not answer it (HTTP 403, a challenge, or a connection reset); the script stopped calling each at its first refusal: ", paste(sort(ref6$host), collapse = ", ")), "requests_round6_log.csv")
      num("r6_requests_after_refusal_n", nrow(after), "requests", "Revise round 6: requests sent to a host after that host had refused the script (0 expected: the limit of BRIEF section 8)", "requests_round6_log.csv")
      num("r6_lapse_http202_requests_n", max(0L, nrow(lap202) - 1L), "requests", paste0("Revise round 6, a LAPSE against the request limit: the Monmouth County (NJ) Clerk's site answered HTTP 202 with an empty body (an AWS load balancer asking the client to pass a check); the classifier did not yet count that as a challenge, so after the first such answer the script sent the host ", max(0L, nrow(lap202) - 1L), " further requests (", paste(substr(lap202$requested_utc, 12, 19), collapse = ", "), " UTC; robots.txt and the front page, in two runs four and a half minutes apart). Every answer was the same empty HTTP 202; nothing was read. The classifier now counts HTTP 202 with an empty body as a challenge"), "requests_round6_log.csv")
      num("r6_urls_requested_more_than_once_n", nrow(rep6), "addresses", paste0("Revise round 6: addresses requested more than once while the reconnaissance code was written (", sum(grepl("robots\\.txt$", rep6$url)), " of them robots.txt files; none after a refusal; each at least one second after the last request to the same host)"), "requests_round6_log.csv") }
    # ---- D10 (ruling W47): the New Jersey terms outcome, county by county ----
    njt <- nj_terms_table()
    if (!is.null(njt)) { cat("D10: New Jersey county sites, terms outcome:\n"); print(njt[, .(county, host, page_status, policy = substr(policy_text, 1, 30), policy_status, hits, outcome = substr(outcome, 1, 60))])
      num("nj_terms_sites_scanned_n", nrow(njt), "sites", "New Jersey (D10, ruling W47): County Clerk sites of the eleven Clarity counties and Salem, taken from the Division of Elections' list of county election officials, whose terms or policy page the script asked for on 2026-11-10 (output/terms_scan_2026.csv)", "terms_scan_2026.csv")
      num("nj_terms_sites_read_n", nrow(njt[grepl("^terms or policy page read|^site read", outcome)]), "sites", paste0("New Jersey (D10): of those, sites that served the script and whose terms or policy page (or, where none is linked, page text) was searched for clauses on automated access: ", paste(njt[grepl("^terms or policy page read|^site read", outcome)]$county, collapse = ", ")), "terms_scan_2026.csv")
      num("nj_terms_forbid_n", nrow(njt[outcome == "terms forbid automated access"]), "sites", "New Jersey (D10): county sites whose terms forbid automated access (0: no passage on robots, automated access, scraping, crawling, spiders, bots, harvesting or data mining was found on any page read)", "terms_scan_2026.csv")
      num("nj_terms_sites_refused_n", nrow(njt[outcome == "site refused or challenged the script"]), "sites", paste0("New Jersey (D10): County Clerk sites that refused or challenged the script, so that their terms could not be read: ", paste(njt[outcome == "site refused or challenged the script"]$county, collapse = ", ")), "terms_scan_2026.csv")
      if (!is.null(NJ_IMPORT$origin)) num("nj_counties_code_fetch_set_aside_n", nrow(NJ_IMPORT$origin[grepl("^D10", reason)]), "counties", paste0("New Jersey (D10, the more cautious reading, for the reviewer's ruling): counties whose code fetch of round 5 is set aside for the operator's file of 6 November because the County Clerk's site refused or challenged the script and its terms could not be read: ", paste(NJ_IMPORT$origin[grepl("^D10", reason)]$county, collapse = ", "), "; of them the code's file is byte-identical to the operator's for ", paste(NJ_IMPORT$origin[grepl("^D10", reason) & identical_to_operator_file == TRUE]$county, collapse = ", ")), "terms_scan_2026.csv") }
    # ---- D15: the unit of each held-out state's reporting pair ----
    for (s_ in c("AZ", "NY", "IN", "NJ")) { rw <- ST26[state == s_]; if (!nrow(rw)) next
      num(paste0("holdout_pair_units_", tolower(s_), "_reporting"), rw$units_reporting, "reporting units", paste0(c(AZ = "Arizona (D15): the state-level reporting pair counts a precinct once per CONTEST (summed over the legislative and US House contests of the Media Export), not once per precinct; units reporting",
        NY = "New York (D15): the state-level reporting pair counts an election district once per CONTEST (summed over the Congress, State Senate and Assembly contests of the operator's pages of 4 November), not once per election district; units reporting",
        IN = "Indiana (D15): the state-level reporting pair counts each precinct ONCE (the statewide figure of the office-category feed); precincts reporting",
        NJ = "New Jersey (D15): the state-level reporting pair counts a county's reporting district once per imported US House district (summed over the county rows of NJ-2, NJ-3, NJ-4 and NJ-7 that state a pair); units reporting")[[s_]], " at this run"), "states_2026.csv")
      num(paste0("holdout_pair_units_", tolower(s_), "_total"), rw$units_total, "reporting units", paste0("The total of the same pair (", s_, "); the state is held out under step 1 while the first is below this"), "states_2026.csv") }
    # ---- R20: the county map ----
    recon_f <- file.path(FEEDS, "round6", "county_recon.csv"); recon <- if (file.exists(recon_f)) fread(recon_f, colClasses = "character", sep = ",", na.strings = "NA") else NULL
    ts_ <- terms_scan(); lf_f <- file.path(FEEDS, "round6", "list_finders.csv"); lfind <- if (file.exists(lf_f)) fread(lf_f, colClasses = "character", sep = ",") else NULL
    CM <- COUNTY_NEEDED[, .(units_n = uniqueN(unit), treated_units = paste(sort(unique(unit[treated])), collapse = " "), control_units = paste(sort(unique(unit[!treated])), collapse = " ")), by = .(state, county, county_fips)]
    list_src <- c(PA = "https://www.pa.gov/agencies/vote/contact-us/contact-your-election-officials (Department of State, Contact Your County Election Officials; read by the script)",
                  OK = "https://oklahoma.gov/elections/about-us/county-election-boards.html (State Election Board; read by the script: it names no county site, the county election boards are offices of the State Election Board and results are published only by its own application)",
                  WI = "the Wisconsin Elections Commission's site (elections.wi.gov) refused the script twice on 2026-11-10 (round 5); under the limit it is not asked again that day, so no county site is confirmed",
                  MI = "the Michigan county clerk directory sits on mvic.sos.state.mi.us, which refused the script twice on 2026-11-10 (round 5); the SOS page on www.michigan.gov that the script read links no list of county clerks; no county site is confirmed",
                  NY = "the State Board of Elections' site (elections.ny.gov) refused the script twice on 2026-11-10 (round 5); under the limit it is not asked again that day, so no county site is confirmed")
    CM[, official_list := list_src[state]]
    if (!is.null(recon)) { for (k in c("results_page", "source_links", "file_links", "note", "robots")) recon[is.na(get(k)), (k) := ""]
      CM <- merge(CM, recon[, .(state, county, county_site = list_site, site_host, pages_read, results_page, recon_kind = kind, source_links, file_links, recon_note = note)], by = c("state", "county"), all.x = TRUE) } else CM[, `:=`(county_site = NA_character_, site_host = NA_character_, pages_read = NA_character_, results_page = NA_character_, recon_kind = NA_character_, source_links = NA_character_, file_links = NA_character_, recon_note = NA_character_)]
    if (!is.null(ts_)) { tm <- ts_[state %in% COUNTY_ROUTE_STATES]; tm[, county := sub(" County$", "", site)]; tm[, terms_position := terms_outcome(tm)]
      CM <- merge(CM, tm[, .(state, county, terms_page = policy_url, terms_position)], by = c("state", "county"), all.x = TRUE) } else CM[, `:=`(terms_page = NA_character_, terms_position = NA_character_)]
    # robots.txt as each run's log printed it (the latest line per host)
    lg <- unlist(lapply(list.files("substack/analysis/download_logs", pattern = "round6|^download_log_2026", full.names = TRUE), function(f) grep("\\| [A-Z0-9-]+ [A-Z]{2} TERMS ", readLines(f, warn = FALSE), value = TRUE)))
    rb <- if (length(lg)) { m <- str_match(lg, "TERMS (\\S+) \\| (?:\\(read (?:earlier today|yesterday, reused)\\) )?(.*) \\| (proceed|STOP)\\s*$"); x <- data.table(site_host = m[, 2], robots = substr(m[, 3], 1, 300))[!is.na(site_host)]; x[, .SD[.N], by = site_host] } else data.table(site_host = character(), robots = character())
    CM <- merge(CM, rb, by = "site_host", all.x = TRUE)
    pmf <- file.path(FEEDS, "pa_counties", "pa_code_fetch_meta.csv"); pmeta <- if (file.exists(pmf)) fread(pmf, colClasses = "character") else data.table(county = character(), kind = character(), url = character(), fetched_utc = character(), last_modified = character(), id = character())
    cok <- if (!is.null(PA_IMPORT)) PA_IMPORT$county_ok else data.table(county = character(), stated = logical(), complete = logical())
    lvt_nobutton <- if (!is.null(R6_LOG)) unique(sub("^.*/ENR/([a-z]+)paenr/.*$", "\\1", R6_LOG[grepl("livevoterturnout", url) & grepl("results page", what) & status == "200"]$url)) else character()
    # Dispatch 2 (R24, R25, R22): the classification covers the three states whose county sites were requested (PA, WI, MI).
    meta_all <- rbindlist(lapply(c("PA", "WI", "MI"), function(S_) { f <- file.path(FEEDS, paste0(tolower(S_), "_counties"), paste0(tolower(S_), "_code_fetch_meta.csv")); if (file.exists(f)) fread(f, colClasses = "character")[, state := S_] else NULL }), fill = TRUE)
    if (!nrow(meta_all)) meta_all <- data.table(state = character(), county = character(), kind = character())
    read_all <- rbindlist(lapply(names(COUNTY_IMPORT), function(S_) data.table(state = S_, county = COUNTY_IMPORT[[S_]]$counties_read))); ok_all <- rbindlist(lapply(names(COUNTY_IMPORT), function(S_) cbind(state = S_, COUNTY_IMPORT[[S_]]$county_ok)), fill = TRUE)
    unread_all <- rbindlist(lapply(names(COUNTY_IMPORT), function(S_) cbind(state = S_, COUNTY_IMPORT[[S_]]$unread)), fill = TRUE)
    # what the download logs of dispatch 2 established for single counties (the reconnaissance table cannot say it)
    R6_NOTES <- c("MI Washtenaw" = "closed to the code: the document of the 2026 tab of the county's Election Results page sits on a host whose robots.txt disallows every path to every client (mi-washtenawcounty2.civicplus.pro), and the county's election archive (electionarchive.washtenaw.org) is closed under the second limit; not served to the script",
                  "PA Butler" = "county site not served to the script (it reset the connection in two runs on 2026-11-10, at 16:31 and 16:43 UTC; the summary PDF its Current Election Returns page links was not served)",
                  "PA York" = "mapped: Clarity summary export (a converter exists); the Clarity host is closed to the script on 2026-11-10 by the guard (W50); the county site's copyright page was not served, so its terms are still unread",
                  "PA Dauphin" = "no results source recognised: the PDFs the county page links are notices of canvassing and of machine testing, not results",
                  "PA McKean" = "no results source recognised: the PDF the county page links is the candidate list, not results",
                  "WI Pierce" = "mapped: a results workbook is linked (2026 General election unofficial results, xlsx); not fetched: the other county of its district (St. Croix) did not answer the script, and no converter exists")
    k_ <- paste(CM$state, CM$county); mk_ <- paste(meta_all$state, meta_all$county); in_meta <- k_ %in% mk_; is_read <- k_ %in% paste(read_all$state, read_all$county)
    okc <- if (nrow(ok_all)) k_ %in% ok_all[complete == TRUE, paste(state, county)] else rep(FALSE, length(k_)); nopair <- if (nrow(ok_all)) k_ %in% ok_all[stated == FALSE, paste(state, county)] else rep(FALSE, length(k_))
    unr <- if (nrow(unread_all)) unread_all$why[match(k_, paste(unread_all$state, unread_all$county))] else rep(NA_character_, length(k_)); note_ <- unname(R6_NOTES[k_])
    CM[, readable := fifelse(!(state %in% c("PA", "WI", "MI")), fifelse(state == "OK", "no county source: the state's list names no county site", "not mapped: the state's list of county offices sits on a host closed to the script"),
      fifelse(in_meta & is_read, paste0("READ: ", meta_all$kind[match(k_, mk_)], fifelse(okc, "; every reporting pair complete", fifelse(nopair, "; the file states no reporting pair", "; a reporting pair is incomplete"))),
      fifelse(in_meta, paste0("fetched, not readable: ", fcoalesce(unr, "no contest of a needed office read"), " (", meta_all$kind[match(k_, mk_)], ")"),
      fifelse(!is.na(recon_kind) & recon_kind == "closed under the second limit", "closed under the second limit (R24): the county site's robots.txt addresses Anthropic's agents by name; not served to the code, and nothing that rests on its pages is used",
      fifelse(!is.na(note_), note_,
      fifelse(state %in% c("WI", "MI") & is.na(recon_kind), "not mapped: not requested in round 6 (the state's list of county clerks sits on a host closed to the script; R22 reached the counties of the treated seats that could still be completed and of their first controls)",
      fifelse(!is.na(terms_position) & terms_position == "terms forbid automated access", "skipped: the county site's terms forbid automated access",
      fifelse(is.na(pages_read) | pages_read == "0", paste0("county site not served to the script (", fifelse(grepl("EVERY path is disallowed|robots.txt read", fcoalesce(recon_note, "")), "its robots.txt disallows every path", fifelse(grepl("404", fcoalesce(recon_note, "")), "the state list's link answers HTTP 404", "it refused, challenged or did not answer")), ")"),
      fifelse(grepl("^Clarity", recon_kind), "mapped: Clarity summary export (a converter exists); the Clarity host is closed to the script on 2026-11-10 by the guard (W50)",
      fifelse(grepl("^LiveVoterTurnout", recon_kind), "mapped: LiveVoterTurnout application whose page offers no summary CSV button",
      fifelse(grepl("\\.pdf", fcoalesce(file_links, ""), ignore.case = TRUE), "mapped: a results PDF is linked (not fetched)",
      fifelse(grepl("\\.xlsx?", fcoalesce(file_links, ""), ignore.case = TRUE), "mapped: a results workbook is linked (not fetched; no converter)",
      fifelse(nzchar(gsub("https?://(www\\.)?electionreturns\\.pa\\.gov[^ ;]*( ; )?", "", fcoalesce(source_links, ""))), "mapped: the county's own results page or another application (no converter)",
      fifelse(grepl("electionreturns\\.pa\\.gov", fcoalesce(source_links, "")), "the county page links only the state's Report Center, which refuses the script", "no results source recognised on the pages read"))))))))))))))]
    CM[state %in% c("WI", "MI") & !is.na(county_site), official_list := paste0(official_list, "; dispatch 2 (R22): this county's site is the county government's own address (found by web search or known, no state list), confirmed on the page the script was served")]
    setorder(CM, state, county)
    fwrite(CM[, .(state, county, county_fips, units_n, treated_units, control_units, official_list, county_site, robots, terms_page, terms_position, results_page, source_kind = recon_kind, source_links, file_links, readable, note = recon_note)], file.path(OUT, "county_map_2026.csv"))
    rd_class <- function(x) fifelse(grepl("^READ", x) & grepl("every reporting pair complete", x), "read_complete", fifelse(grepl("^READ", x), "read_not_complete", fifelse(grepl("Clarity", x), "clarity_closed_today", fifelse(grepl("^mapped: a results (PDF|workbook)", x), "file_linked", fifelse(grepl("^fetched, not readable", x), "unreadable", fifelse(grepl("^mapped", x), "other_source", fifelse(grepl("not served|skipped|forbid|^closed", x), "blocked", fifelse(grepl("^not mapped|^no county source", x), "not_mapped", "no_source"))))))))
    CM[, cls := rd_class(readable)]
    DM <- merge(COUNTY_NEEDED[, .(state, unit, treated, county, county_fips)], CM[, .(state, county_fips, cls)], by = c("state", "county_fips"))
    DM <- DM[, .(counties_n = .N, read_complete = sum(cls == "read_complete"), read_not_complete = sum(cls == "read_not_complete"), clarity_closed_today = sum(cls == "clarity_closed_today"), file_linked = sum(cls == "file_linked"), other_source = sum(cls == "other_source"), unreadable = sum(cls == "unreadable"), no_source = sum(cls == "no_source"), blocked = sum(cls == "blocked"), not_mapped = sum(cls == "not_mapped"),
                 counties = paste0(county, " [", cls, "]", collapse = "; ")), by = .(state, unit, treated)]
    DM[, status := fifelse(read_complete == counties_n, "every county read and complete: district complete",
                   fifelse(read_complete + read_not_complete == counties_n, "every county read; a county states no complete reporting pair: not complete",
                   fifelse(not_mapped == counties_n, "not mapped",
                   fifelse(blocked > 0, "cannot be completed by code: a county site refuses the script or forbids it",
                   fifelse(read_complete + read_not_complete + clarity_closed_today == counties_n, "completable with the converters that exist once the Clarity host may be asked again",
                   fifelse(no_source + other_source + unreadable == 0, "completable if the linked county files can be read (new PDF or workbook converters)", "needs a results source the pages read do not name, or a new converter for a county page"))))))]
    DM[, rank_key := fifelse(grepl("^every county read and complete", status), 1L, fifelse(grepl("^every county read;", status), 2L, fifelse(grepl("^completable with", status), 3L, fifelse(grepl("^completable if", status), 4L, fifelse(grepl("^needs", status), 5L, fifelse(grepl("^cannot", status), 6L, 7L))))))]
    setorder(DM, state, rank_key, counties_n, -treated, unit); DM[, rank_in_state := seq_len(.N), by = state]
    fwrite(DM[, .(state, rank_in_state, unit, treated, counties_n, read_complete, read_not_complete, clarity_closed_today, file_linked, other_source, unreadable, no_source, blocked, not_mapped, status, counties)], file.path(OUT, "county_map_districts_2026.csv"))
    cat("R20: the county map, counties by state and class:\n"); print(dcast(CM[, .N, by = .(state, cls)], state ~ cls, value.var = "N", fill = 0L)); cat("R20: needed districts by state and status:\n"); print(DM[, .N, by = .(state, treated, status)][order(state, -treated)])
    for (s_ in COUNTY_ROUTE_STATES) { cm <- CM[state == s_]; dm <- DM[state == s_]; p_ <- paste0("map_", tolower(s_), "_")
      num(paste0(p_, "units_needed_n"), nrow(dm), "units", paste0("County map (R20), ", s_, ": treated seats and primary matched controls whose districts the map covers (", sum(dm$treated), " treated, ", sum(!dm$treated), " controls)"), "county_map_districts_2026.csv")
      num(paste0(p_, "treated_seats_n"), sum(dm$treated), "units", paste0("County map (R20), ", s_, ": treated seats"), "county_map_districts_2026.csv")
      num(paste0(p_, "counties_needed_n"), nrow(cm), "counties", paste0("County map (R20), ", s_, ": counties those districts cover (TIGER overlaps of at least 0.1 percent of the district's area and 0.05 square km)"), "county_map_2026.csv")
      num(paste0(p_, "counties_site_confirmed_n"), sum(!is.na(cm$county_site)), "counties", paste0("County map (R20), ", s_, ": of those, counties whose election office site address the script holds (Pennsylvania: from the state's official list; Wisconsin and Michigan, dispatch 2: the county government's own address, asked through the script, whether or not the site then served it); before dispatch 2 this read: counties whose election office site the script took from the state's official list of county election offices (", if (s_ == "PA") "the Department of State's list" else unname(list_src[s_]), ")"), "county_map_2026.csv")
      num(paste0(p_, "counties_read_n"), sum(grepl("^read", cm$cls)), "counties", paste0("County map (R20), ", s_, ": counties whose 2026 results file the code read in round 6"), "county_map_2026.csv")
      num(paste0(p_, "treated_seats_complete_n"), nrow(dm[treated == TRUE & rank_key == 1L]), "units", paste0("County map (R20), ", s_, ": treated seats every one of whose counties is read and complete (the district-level status)"), "county_map_districts_2026.csv") }
    cmp <- CM[state == "PA"]
    for (k in c("read_complete", "read_not_complete", "clarity_closed_today", "file_linked", "other_source", "unreadable", "no_source", "blocked")) num(paste0("map_pa_counties_", k, "_n"), sum(cmp$cls == k), "counties", paste0("County map (R20), Pennsylvania: counties in the class '", k, "' (", c(read_complete = "file read, every reporting pair complete", read_not_complete = "file read, no complete reporting pair stated", clarity_closed_today = "a Clarity summary export is linked, which the code can convert; the Clarity host is closed to the script on 2026-11-10 by the guard", file_linked = "a results PDF or workbook is linked on the county's page; not fetched in round 6",
      other_source = "the county's own results page or another results application; no converter", unreadable = "a results file was fetched but none of the converters reads it (a scan without a text layer, or another layout)", no_source = "no results source recognised on the pages read, or only the state's Report Center", blocked = "the county site refused or did not answer the script, its robots.txt disallows every path, the list's link is dead, or its terms forbid automated access")[[k]], "): ", paste(cmp[cls == k]$county, collapse = ", ")), "county_map_2026.csv")
    # The keyed import check for the seats imported by county (R21; dispatch 2: R23): each scored candidate's votes against
    # the raw county files, read by code separate from the converters (the CSV as text fields; the PDFs as text lines: the
    # contest's block, the line that holds the surname, its total; the JSON feed walked with jsonlite, not the converter)
    county_keyed_check <- function(S, cvn) { offs <- c(ushouse = "US HOUSE", upper = "STATE SENATE", lower = "STATE HOUSE")
      off_re <- if (S == "WI") c("US HOUSE" = "REP(RESENTATIVE)? IN CONGRESS,", "STATE SENATE" = "STATE SENATOR,", "STATE HOUSE" = "REP(RESENTATIVE)? TO (THE )?ASSEMBLY,") else c("US HOUSE" = "REPRESENTATIVE IN CONGRESS", "STATE SENATE" = "SENATOR IN THE GENERAL ASSEMBLY", "STATE HOUSE" = "REPRESENTATIVE IN THE GENERAL ASSEMBLY")
      raw_lines <- function(f) if (grepl("\\.pdf$", f)) trimws(unlist(strsplit(paste(pdftools::pdf_text(f), collapse = "\n"), "\n"))) else readLines(f, warn = FALSE, encoding = "UTF-8")
      files <- list.files(file.path(FEEDS, paste0(tolower(S), "_counties")), pattern = sprintf("^%s_.+_summary\\.(csv|pdf|json|zip)$", S), full.names = TRUE); KP <- list()
      for (i in seq_len(nrow(cvn))) { c1 <- cvn[i]; if (!c1$all_counties_present) next; off <- offs[[c1$chamber]]
        cre <- if (S == "WI") paste0(off_re[[off]], " DIST(RICT|\\.)? ?0*", c1$dist, "\\b") else paste0(off_re[[off]], " 0*", c1$dist, "(ST|ND|RD|TH)\\b")
        sc <- res26[res26$st == S & office == off & dist == c1$dist, .(candidate, party, votes)]; sc[, surname := last_name(candidate)]; sc[, raw_votes := 0]; sc[, raw_counties := ""]
        for (f in files) { cty <- pa_county_of_file(f)
          if (grepl("\\.json$", f)) { jj <- jsonlite::fromJSON(f, simplifyVector = FALSE); for (b in jj$ballotItems) { bn <- b$name; bn <- if (is.character(bn)) bn[1] else bn[[1]]$text; if (!grepl(cre, toupper(bn))) next
              for (o in b$summaryResults$ballotOptions) { on <- o$name; on <- if (is.character(on)) on[1] else on[[1]]$text; k <- which(sc$surname == last_name(on)); if (length(k) == 1) { sc$raw_votes[k] <- sc$raw_votes[k] + as.numeric(o$voteCount); sc$raw_counties[k] <- paste(sc$raw_counties[k], cty) } } }; next }
          # dispatch 3 (R26): a Clarity export, read as text lines from the zip (not through fread or the converter): a line is
          # <line number>,"<contest>","<choice>","<party>",<total votes>,...; the contest is matched on its office words and its
          # district number, the candidate on the surname
          if (grepl("\\.zip$", f)) { zn <- grep("summary\\.csv$", unzip(f, list = TRUE)$Name, value = TRUE)[1]; con <- unz(f, zn); L <- readLines(con, warn = FALSE); close(con); bad_ <- !validUTF8(L); if (any(bad_)) L[bad_] <- iconv(L[bad_], "windows-1252", "UTF-8", sub = " ")
            m <- str_match(L, "^[0-9]+,\"([^\"]*)\",\"([^\"]*)\",\"([^\"]*)\",([0-9]+),"); cu_ <- gsub("\\s+", " ", toupper(m[, 2]))
            hit <- !is.na(m[, 1]) & grepl(off_re[[off]], cu_, fixed = TRUE) & grepl(sprintf("\\b0*%d(ST|ND|RD|TH)\\b|\\bDIST(RICT)?\\.? 0*%d\\b", c1$dist, c1$dist), cu_) & nzchar(fcoalesce(m[, 4], ""))
            for (j in which(hit)) { k <- which(sc$surname == last_name(sub("^\\([0-9]+\\)\\s*", "", m[j, 3]))); if (length(k) == 1) { sc$raw_votes[k] <- sc$raw_votes[k] + as.numeric(m[j, 5]); sc$raw_counties[k] <- paste(sc$raw_counties[k], cty) } }; next }
          L <- raw_lines(f); U_ <- toupper(L)
          if (grepl("\\.csv$", f)) { h <- which(grepl(paste0("^\"?", cre), U_)); for (j in h) { fld <- gsub("^\"|\"$", "", strsplit(L[j], "\",\"", fixed = TRUE)[[1]]); k <- which(sc$surname == last_name(fld[2])); if (length(k) == 1) { sc$raw_votes[k] <- sc$raw_votes[k] + as.numeric(fld[7]); sc$raw_counties[k] <- paste(sc$raw_counties[k], cty) } } }
          else { h <- which(grepl(cre, U_))[1]; if (is.na(h)) next; nxt <- which(seq_along(U_) > h & (grepl("\\(VOTE FOR [0-9]+\\)\\s*$", U_) | grepl(paste(off_re, collapse = "|"), U_) | grepl("^GOVERNOR|REFERENDUM|QUESTION", U_)))[1]; blk <- L[h:(if (is.na(nxt)) min(length(L), h + 40) else nxt - 1)]; dom <- any(grepl("Election Summary Report", L, fixed = TRUE))
            for (k in seq_len(nrow(sc))) { hit <- blk[grepl(paste0("\\b", sc$surname[k], "\\b"), toupper(gsub("[-']", "", blk)))]; if (!length(hit)) next; h1 <- sub("\\s+[0-9.]+%\\s*$", "", hit[1]); pct <- h1 != hit[1]; nums <- as.numeric(gsub(",", "", str_extract_all(sub("^.*?[A-Za-z.]\\s{2,}", "", h1), "[0-9][0-9,]*")[[1]])); if (!length(nums)) next
              sc$raw_votes[k] <- sc$raw_votes[k] + (if (dom || pct) nums[length(nums)] else nums[1]); sc$raw_counties[k] <- paste(sc$raw_counties[k], cty) } } }
        KP[[length(KP) + 1]] <- sc[, .(unit_id = c1$unit_id, treated = c1$treated, st = S, office = off, dist = c1$dist, candidate, party, votes_scored = votes, surname, raw_counties = trimws(raw_counties), raw_votes, match = raw_votes == votes)] }
      if (length(KP)) rbindlist(KP) else NULL }
    # ---- R21: Pennsylvania by county ----
    if (!is.null(PA_IMPORT)) { cv <- PA_IMPORT$coverage; cvn <- cv[needed == TRUE]
      fwrite(PA_IMPORT$county_rows, file.path(OUT, "pa_2026_county_rows.csv")); fwrite(cv, file.path(OUT, "pa_2026_districts.csv"))
      src <- merge(pmeta, PA_IMPORT$county_status[, .(county, status_text)], by = "county", all.x = TRUE); src <- merge(src, PA_IMPORT$county_ok, by = "county", all.x = TRUE)
      src <- merge(src, CM[state == "PA", .(county, county_site, robots, terms_page, terms_position, results_page, treated_units, control_units)], by = "county", all.x = TRUE)
      fwrite(src[, .(county, id, kind, url, fetched_utc, last_modified, bytes, sha256, file, county_site, results_page, robots, terms_page, terms_position, reporting = status_text, pair_stated = stated, pair_complete = complete, treated_units, control_units, last_read_day = substr(fetched_utc, 1, 10), w67_not_reread_since_20261110 = county %in% c("Cameron", "Carbon", "Forest") & substr(fetched_utc, 1, 10) == "2026-11-10")], file.path(OUT, "pa_2026_county_sources.csv"))   # D26: the copies ruling W67 keeps, flagged
      cat("R21: Pennsylvania county files read:", PA_IMPORT$files, "\n"); print(PA_IMPORT$county_status); cat("R21: needed districts present in the county files:\n"); print(cvn[, .(unit_id, treated, n_expected, n_present, missing = substr(missing, 1, 50), outside_tiger, units_reporting, units_total, complete, detail = substr(detail, 1, 70))])
      num("pa_county_files_read_n", PA_IMPORT$files, "files", paste0("Pennsylvania (R21): county results files the code fetched and read between 2026-11-10 and 2026-11-12 (", paste(src[, paste0(county, ": ", kind)], collapse = "; "), "); MANIFEST D57 to D62, D64 to D78, the Clarity exports D82 to D87 (R26) and, from revise round 7 (R27, the second limit as settled), D60 again (Montgomery, read by its recorded address on a host with no robots.txt) and D88 (Washington)"), "D57-D88")
      num("pa_counties_needed_n", PA_IMPORT$state_total, "counties", "Pennsylvania (R21): counties the 26 needed districts (7 treated seats, 19 primary controls) cover; the total of the state-level reporting pair, which is counted in counties because the precinct totals of the counties not read are unknown", "D16")
      num("pa_counties_read_complete_n", PA_IMPORT$state_reporting, "counties", paste0("Pennsylvania (R21): counties read whose file states a reporting pair for every contest read and whose every pair is complete (", paste(PA_IMPORT$county_ok[complete == TRUE]$county, collapse = ", "), "); the state-level units reporting"), "D57-D87")
      num("pa_counties_read_no_pair_n", sum(!PA_IMPORT$county_ok$stated), "counties", paste0("Pennsylvania (R21): counties read whose file states no precinct-reporting pair, so that under the rule applied to New Jersey (W20, W25) they cannot be confirmed complete: ", paste(PA_IMPORT$county_ok[stated == FALSE]$county, collapse = ", "), " (Berks: an election-night report stamped 3 November 2026 11:41 PM)"), "D57-D87")
      num("pa_held_incomplete", as.integer("PA" %in% incomplete_states), "flag", "1 when Pennsylvania is held out under step 1 (state level, primary; W20, W25): the state's 'file' is the set of county files and counties of the needed districts are missing, so none of its seats enters a pair or a defeat rate", "D57-D87")
      num("pa_needed_districts_imported_n", nrow(cvn[all_counties_present == TRUE]), "districts", paste0("Pennsylvania (R21): needed districts imported because every county the district intersects is present: ", paste(cvn[all_counties_present == TRUE]$unit_id, collapse = ", ")), "D57-D87")
      num("pa_needed_districts_complete_n", nrow(cvn[complete == TRUE]), "districts", paste0("Pennsylvania (R21), district level (the DIAGNOSTIC, W25): of those, districts whose every county states a complete reporting pair: ", paste(cvn[complete == TRUE]$unit_id, collapse = ", ")), "D57-D87")
      num("pa_needed_districts_partial_n", nrow(cvn[all_counties_present == FALSE]), "districts", paste0("Pennsylvania (R21): needed districts that appear in a county file read but have a county missing, so not imported: ", paste(cvn[all_counties_present == FALSE, paste0(unit_id, " (", n_present, " of ", n_expected, ")")], collapse = ", ")), "D57-D87")
      num("pa_treated_seats_imported_n", nrow(cvn[treated == TRUE & all_counties_present == TRUE]), "units", paste0("Pennsylvania (R21): treated seats imported (every county present): ", paste(cvn[treated == TRUE & all_counties_present == TRUE]$unit_id, collapse = ", "), "; all held out under step 1"), "D57-D87")
      num("pa_treated_seats_district_complete_n", nrow(cvn[treated == TRUE & complete == TRUE]), "units", "Pennsylvania (R21): treated seats complete at the district level (they enter only the district-level diagnostic)", "D57-D87")
      num("pa_controls_imported_n", nrow(cvn[treated == FALSE & all_counties_present == TRUE]), "units", paste0("Pennsylvania (R21): primary matched controls imported (every county present): ", paste(cvn[treated == FALSE & all_counties_present == TRUE]$unit_id, collapse = ", ")), "D57-D87")
      num("pa_controls_district_complete_n", nrow(cvn[treated == FALSE & complete == TRUE]), "units", paste0("Pennsylvania (R21): primary matched controls complete at the district level: ", paste(cvn[treated == FALSE & complete == TRUE]$unit_id, collapse = ", ")), "D57-D87")
      num("pa_treated_seats_not_read_n", length(intersect(route_unread_ids, TU$unit_id)), "units", paste0("States read by county, Pennsylvania and Wisconsin (the id keeps its name of round 6; label corrected in revise round 8, D29): treated seats with no 2026 result read because a county of the district is missing: ", paste(intersect(route_unread_ids, TU$unit_id), collapse = ", ")), "D57-D87")
      num("pa_controls_not_read_n", length(intersect(route_unread_ids, U[treated == FALSE & unit_id %in% MC26$control_unit]$unit_id)), "units", "Pennsylvania (R21): primary matched controls with no 2026 result read because a county of the district is missing", "D57-D87")
      pa_pair <- TU[st == "PA" & !is.na(d_share) & held_incomplete_district == FALSE]; pa_pair <- pa_pair[vapply(unit_id, function(u) nrow(U[unit_id %in% MC26[treated_unit == u]$control_unit & !is.na(d_share) & held_incomplete_district == FALSE]) > 0, TRUE)]
      num("pa_pairs_districtcomplete_n", nrow(pa_pair), "units", paste0("Pennsylvania (R21), district-level DIAGNOSTIC only: treated seats with a vote-share change whose district is complete and that have at least one matched control with a change and a complete district: ", if (nrow(pa_pair)) paste(pa_pair$unit_id, collapse = ", ") else "none", "; the primary comparison holds every Pennsylvania seat out"), "D57-D87")
      for (i in seq_len(nrow(cvn))) { c1 <- cvn[i]; if (!c1$all_counties_present) next; L <- grep("for (i in seq_len(nrow(cvn)))", script_lines, fixed = TRUE)[1]; p_ <- paste0("pa_", c1$chamber, "_", c1$dist, "_")
        num(paste0(p_, "counties_expected"), c1$n_expected, "counties", paste0(c1$unit_id, ": counties the district intersects (TIGER county-coverage test, DCX)"), "D16", line = L)
        num(paste0(p_, "counties_present"), c1$n_present, "counties", paste0(c1$unit_id, ": of those, counties whose file is present and carries the contest"), "D57-D87", line = L)
        num(paste0(p_, "units_reporting"), c1$units_reporting, "reporting units", paste0(c1$unit_id, ": precincts reporting, summed over the county files' rows of the contest that state a pair, as each file counts them (", c1$detail, ")"), "D57-D87", line = L)
        num(paste0(p_, "units_total"), c1$units_total, "reporting units", paste0(c1$unit_id, ": precincts in total over the same rows"), "D57-D87", line = L)
        num(paste0(p_, "complete_district"), as.integer(c1$complete), "flag", paste0(c1$unit_id, ": 1 when every county is present, every county states a pair and every pair is complete (the district-level DIAGNOSTIC, W25); 0 otherwise (", c1$detail, ")"), "D57-D87", line = L) }
      # the TIGER county list of each needed district against the contest lists of the county files read
      chk <- merge(COUNTY_NEEDED[state == "PA" & county %in% PA_IMPORT$counties_read, .(unit, county)], unique(PA_IMPORT$county_rows[, .(unit = paste0("PA:", c("US HOUSE" = "ushouse", "STATE SENATE" = "upper", "STATE HOUSE" = "lower")[office], ":", dist), county, in_file = TRUE)]), by = c("unit", "county"), all.x = TRUE)
      num("pa_tiger_county_pairs_checked_n", nrow(chk), "district-county pairs", "Pennsylvania (R20): pairs of a needed district and a county read that TIGER says overlap, checked against the contest list the county file itself carries", "D16,D57-D87")
      num("pa_tiger_county_pairs_contest_absent_n", sum(is.na(chk$in_file)), "district-county pairs", paste0("Pennsylvania (R20): of those, pairs where the county file carries no contest for the district (0 expected; a sliver would show here)", if (any(is.na(chk$in_file))) paste0(": ", paste(chk[is.na(in_file), paste(unit, county)], collapse = "; ")) else ""), "D16,D57-D87")
      num("pa_file_contests_outside_tiger_n", nrow(cvn[nzchar(outside_tiger)]), "districts", paste0("Pennsylvania (R20): needed districts for which a county file carries the contest although TIGER shows no overlap above the sliver threshold (0 expected)", if (nrow(cvn[nzchar(outside_tiger)])) paste0(": ", paste(cvn[nzchar(outside_tiger), paste(unit_id, outside_tiger)], collapse = "; ")) else ""), "D16,D57-D87")
      # the keyed import check for the new seats (R21): each scored candidate's votes against the raw county files, read
      # line by line by code separate from the converters (the CSV as text fields; the PDFs as text lines: the contest's
      # block, the line that holds the surname, its total)
      KP <- list(county_keyed_check("PA", cvn))
      KP <- rbindlist(KP); fwrite(KP, file.path(OUT, "import_check_keyed_pa_2026.csv"))
      cat("R21: keyed import check, Pennsylvania's imported needed seats:", uniqueN(KP$unit_id), "seats |", nrow(KP), "candidate rows |", sum(!KP$match), "mismatches\n"); print(KP[, .(unit_id, candidate, party, votes_scored, raw_counties, raw_votes, match)])
      num("import_keyed_pa_seats_n", uniqueN(KP$unit_id), "seats", paste0("Import check keyed by contest, extended to Pennsylvania's new seats (R21): imported needed seats whose scored candidate votes were compared with the raw county files, read line by line by code separate from the converters (", sum(unique(KP[, .(unit_id, treated)])$treated), " treated, ", sum(!unique(KP[, .(unit_id, treated)])$treated), " controls); a check only, the seats are held out"), "D57-D87")
      num("import_keyed_pa_rows_n", nrow(KP), "rows", "Import check keyed by contest, Pennsylvania: scored candidate rows compared (each candidate's votes summed over the district's county files)", "D57-D87")
      num("import_keyed_pa_mismatches_n", sum(!KP$match), "rows", "Import check keyed by contest, Pennsylvania: rows where the converter's sum differs from the raw files' (0 expected)", "D57-D87") }
    # ---- Dispatch 2 (R25): Pennsylvania's further counties ----
    if (!is.null(PA_IMPORT)) { pu <- PA_IMPORT$unread; pmw <- file.path(FEEDS, "pa_counties", "withdrawn_second_limit", "withdrawn_meta.csv"); wd <- if (file.exists(pmw)) fread(pmw, colClasses = "character") else NULL
      num("pa_county_files_fetched_n", nrow(meta_all[state == "PA"]), "files", paste0("Pennsylvania (R21, R25): county results files and feeds the code holds from official county sources, fetched between 2026-11-10 and 2026-11-12 (", paste(meta_all[state == "PA", paste0(county, " ", id)], collapse = ", "), ")"), "D57-D87")
      num("pa_county_files_unreadable_n", nrow(pu), "files", paste0("Pennsylvania (R25): of those, files none of the converters reads (a scan without a text layer, or a layout without a converter)", if (nrow(pu)) paste0(": ", paste(pu[, paste0(county, " (", why, ")")], collapse = "; ")) else ""), "D57-D87")
      num("pa_counties_read_n", length(PA_IMPORT$counties_read), "counties", paste0("Pennsylvania (R21, R25): counties whose 2026 results the code read: ", paste(PA_IMPORT$counties_read, collapse = ", ")), "D57-D87")
      num("pa_counties_read_pair_incomplete_n", nrow(PA_IMPORT$county_ok[stated == TRUE & complete == FALSE]), "counties", paste0("Pennsylvania (R25): counties read whose file states a reporting pair that is not complete under the rule applied to New Jersey (ruling W36: where a report states a 'Precincts Complete' pair, that pair is the reporting pair; these county reports print 'Precincts Complete 0 of n' beside 'Election Day Precincts Reporting n of n'): ", paste(PA_IMPORT$county_ok[stated == TRUE & complete == FALSE]$county, collapse = ", ")), "D57-D87")
      num("pa_contests_district_filled_n", nrow(PA_IMPORT$filled), "contests", paste0("Pennsylvania (R25): county contests printed without a district number, whose district was filled from the TIGER overlaps because one district of that chamber intersects the county", if (nrow(PA_IMPORT$filled)) paste0(": ", paste(PA_IMPORT$filled[, paste0(county, " ", office, " ", dist)], collapse = "; ")) else ""), "D16,D57-D87")
      num("pa_county_files_withdrawn_r24_n", if (is.null(wd)) 0L else nrow(wd), "files", paste0("Pennsylvania (R24): county files that left the code's sources because their address was taken from a page of a host closed under the dispatcher's second limit", if (!is.null(wd)) paste0(": ", paste(wd$county, collapse = ", "), " (kept in the cache, unread)") else ""), "D60") }
    # ---- Dispatch 2 (R22): the other states read by county (Wisconsin; no Michigan county file could be read) ----
    for (S_ in setdiff(names(COUNTY_IMPORT), "PA")) { ci <- COUNTY_IMPORT[[S_]]; lo <- tolower(S_); sn <- c(WI = "Wisconsin", MI = "Michigan")[[S_]]; cv <- ci$coverage; cvn <- cv[needed == TRUE]; ms <- meta_all[state == S_]; ds <- paste(sort(unique(ms$id)), collapse = ",")
      fwrite(ci$county_rows, file.path(OUT, paste0(lo, "_2026_county_rows.csv"))); fwrite(cv, file.path(OUT, paste0(lo, "_2026_districts.csv")))
      src <- merge(ms, ci$county_status[, .(county, status_text)], by = "county", all.x = TRUE); src <- merge(src, ci$county_ok, by = "county", all.x = TRUE); src <- merge(src, CM[state == S_, .(county, county_site, robots, terms_page, terms_position, results_page, treated_units, control_units)], by = "county", all.x = TRUE)
      fwrite(src[, .(county, id, kind, url, fetched_utc, last_modified, bytes, sha256, file, county_site, results_page, robots, terms_page, terms_position, reporting = status_text, pair_stated = stated, pair_complete = complete, treated_units, control_units)], file.path(OUT, paste0(lo, "_2026_county_sources.csv")))
      cat("R22:", sn, "county files read:", ci$files, "\n"); print(ci$county_status); print(cvn[, .(unit_id, treated, n_expected, n_present, missing = substr(missing, 1, 50), units_reporting, units_total, complete, detail = substr(detail, 1, 70))])
      Lw <- grep("for (S_ in setdiff(names(COUNTY_IMPORT), \"PA\"))", script_lines, fixed = TRUE)[1]; nw <- function(id, value, unit, desc, ds_ = ds) num(paste0(lo, "_", id), value, unit, desc, ds_, line = Lw)
      nw("county_files_read_n", ci$files, "files", paste0(sn, " (R22): county results files the code fetched and read on 2026-11-10 (", paste(src[, paste0(county, ": ", kind)], collapse = "; "), ")"))
      nw("counties_needed_n", ci$state_total, "counties", paste0(sn, " (R22): counties the needed districts cover (TIGER); the total of the state-level reporting pair, counted in counties as for Pennsylvania"), "D16")
      nw("counties_read_complete_n", ci$state_reporting, "counties", paste0(sn, " (R22): counties read whose file states a complete reporting pair for every contest read (", paste(ci$county_ok[complete == TRUE]$county, collapse = ", "), "); the state-level units reporting"))
      nw("held_incomplete", as.integer(S_ %in% incomplete_states), "flag", paste0("1 when ", sn, " is held out under step 1 (state level, primary; W20, W25): counties of the needed districts are missing, so none of its seats enters a pair or a defeat rate of the primary comparison"))
      nw("needed_districts_imported_n", nrow(cvn[all_counties_present == TRUE]), "districts", paste0(sn, " (R22): needed districts imported because every county the district intersects is present: ", paste(cvn[all_counties_present == TRUE]$unit_id, collapse = ", ")))
      nw("needed_districts_complete_n", nrow(cvn[complete == TRUE]), "districts", paste0(sn, " (R22), district level (the DIAGNOSTIC, W25): of those, districts whose every county states a complete reporting pair: ", paste(cvn[complete == TRUE]$unit_id, collapse = ", ")))
      nw("needed_districts_partial_n", nrow(cvn[all_counties_present == FALSE]), "districts", paste0(sn, " (R22): needed districts that appear in a county file read but have a county missing, so not imported: ", paste(cvn[all_counties_present == FALSE, paste0(unit_id, " (", n_present, " of ", n_expected, ")")], collapse = ", ")))
      nw("treated_seats_imported_n", nrow(cvn[treated == TRUE & all_counties_present == TRUE]), "units", paste0(sn, " (R22): treated seats imported (every county present): ", paste(cvn[treated == TRUE & all_counties_present == TRUE]$unit_id, collapse = ", "), "; held out under step 1"))
      nw("treated_seats_district_complete_n", nrow(cvn[treated == TRUE & complete == TRUE]), "units", paste0(sn, " (R22): treated seats complete at the district level (they enter only the district-level diagnostic)"))
      nw("controls_imported_n", nrow(cvn[treated == FALSE & all_counties_present == TRUE]), "units", paste0(sn, " (R22): primary matched controls imported (every county present): ", paste(cvn[treated == FALSE & all_counties_present == TRUE]$unit_id, collapse = ", ")))
      nw("treated_seats_not_read_n", length(intersect(route_unread_ids, TU[st == S_]$unit_id)), "units", paste0(sn, " (R22): treated seats with no 2026 result read because a county of the district is missing: ", paste(intersect(route_unread_ids, TU[st == S_]$unit_id), collapse = ", ")))
      w_pair <- TU[st == S_ & !is.na(d_share) & held_incomplete_district == FALSE]; w_pair <- w_pair[vapply(unit_id, function(u) nrow(U[unit_id %in% MC26[treated_unit == u]$control_unit & !is.na(d_share) & held_incomplete_district == FALSE]) > 0, TRUE)]
      nw("pairs_districtcomplete_n", nrow(w_pair), "units", paste0(sn, " (R22), district-level DIAGNOSTIC only: treated seats with a vote-share change whose district is complete and that have at least one matched control with a change and a complete district: ", if (nrow(w_pair)) paste(w_pair$unit_id, collapse = ", ") else "none (no matched control of an imported treated seat could be read)"))
      for (i in seq_len(nrow(cvn))) { c1 <- cvn[i]; if (!c1$all_counties_present) next; p_ <- paste0(c1$chamber, "_", c1$dist, "_")
        nw(paste0(p_, "counties_expected"), c1$n_expected, "counties", paste0(c1$unit_id, ": counties the district intersects (TIGER county-coverage test, DCX)"), "D16")
        nw(paste0(p_, "counties_present"), c1$n_present, "counties", paste0(c1$unit_id, ": of those, counties whose file is present and carries the contest"))
        nw(paste0(p_, "units_reporting"), c1$units_reporting, "reporting units", paste0(c1$unit_id, ": reporting units, summed over the county files' rows of the contest, as each file counts them (", c1$detail, ")"))
        nw(paste0(p_, "units_total"), c1$units_total, "reporting units", paste0(c1$unit_id, ": reporting units in total over the same rows"))
        nw(paste0(p_, "complete_district"), as.integer(c1$complete), "flag", paste0(c1$unit_id, ": 1 when every county is present, every county states a pair and every pair is complete (the district-level DIAGNOSTIC, W25); 0 otherwise (", c1$detail, ")")) }
      KW <- county_keyed_check(S_, cvn)
      if (!is.null(KW)) { fwrite(KW, file.path(OUT, paste0("import_check_keyed_", lo, "_2026.csv"))); cat("R22: keyed import check,", sn, ":", uniqueN(KW$unit_id), "seats |", nrow(KW), "candidate rows |", sum(!KW$match), "mismatches\n"); print(KW[, .(unit_id, candidate, party, votes_scored, raw_counties, raw_votes, match)])
        num(paste0("import_keyed_", lo, "_seats_n"), uniqueN(KW$unit_id), "seats", paste0("Import check keyed by contest, extended to ", sn, "'s new seats (R23): imported needed seats whose scored candidate votes were compared with the raw county files, read by code separate from the converters; a check only, the seats are held out"), ds, line = Lw)
        num(paste0("import_keyed_", lo, "_rows_n"), nrow(KW), "rows", paste0("Import check keyed by contest, ", sn, ": scored candidate rows compared (each candidate's votes summed over the district's county files)"), ds, line = Lw)
        num(paste0("import_keyed_", lo, "_mismatches_n"), sum(!KW$match), "rows", paste0("Import check keyed by contest, ", sn, ": rows where the converter's sum differs from the raw files' (0 expected)"), ds, line = Lw) } }
    # ---- Dispatch 2 (R24): the dispatcher's second limit, and the request record of the dispatch ----
    # round 7: the ids r24_ describe the record of 2026-11-10, frozen as second_limit_round6_record.csv (download_data.R, R27);
    # second_limit_2026.csv now holds the record under the settled wording (ids r27_ below)
    slf <- file.path(OUT, "second_limit_round6_record.csv"); if (!file.exists(slf)) slf <- file.path(OUT, "second_limit_2026.csv")
    if (file.exists(slf)) { SL <- fread(slf, colClasses = "character"); for (k in c("robots_requests_sent", "page_requests_sent", "requests_withheld")) SL[, (k) := fcoalesce(suppressWarnings(as.integer(get(k))), 0L)]
      num("r24_hosts_closed_n", nrow(SL), "hosts", paste0("R24, the dispatcher's second limit (BRIEF section 8, 2026-11-10): hosts whose robots.txt has a group naming Claude-User, Claude-Web or anthropic-ai with a Disallow rule, closed to the code: ", paste(SL$host, collapse = ", ")), "second_limit_2026.csv")
      num("r24_hosts_closed_every_path_n", nrow(SL[grepl("every path", basis)]), "hosts", "R24: of those, hosts whose named group disallows every path (the limit as worded)", "second_limit_2026.csv")
      num("r24_hosts_closed_cautious_n", nrow(SL[!grepl("every path", basis)]), "hosts", paste0("R24: of those, hosts whose robots.txt lists anthropic-ai in one group with every client and disallows only administrative paths, not the path read; closed on the cautious reading, for the reviewer's ruling: ", paste(SL[!grepl("every path", basis)]$host, collapse = ", ")), "second_limit_2026.csv")
      d1 <- SL[page_requests_sent > 0]
      num("r24_page_requests_before_limit_n", sum(SL$page_requests_sent), "requests", paste0("R24: requests other than robots.txt that the request logs of revise rounds 5 and 6 (2026-11-10) record to those hosts before the second limit was built into the guard (", paste(d1[, paste0(host, " ", page_requests_sent)], collapse = "; "), "); nine of them went to the six hosts R24 names (dispatch 1, 15:30 to 15:48 UTC); the two Texas hosts were also requested on earlier days (2 to 7 November), which these logs do not hold"), "second_limit_2026.csv")
      six <- c("www.montgomerycountypa.gov", "www.washingtoncopa.gov", "www.sullivancountypa.gov", "www.salemcountynj.gov", "cumberlandcountyclerknj.gov", "ccclerknj.com")
      num("r24_page_requests_six_hosts_n", sum(SL[host %in% six]$page_requests_sent), "requests", "R24: page requests dispatch 1 of round 6 sent to the six hosts R24 names (15:30 to 15:48 UTC on 2026-11-10), before the second limit existed; nothing that rests on those pages is used by the code", "second_limit_2026.csv")
      num("r24_hosts_beyond_the_six_n", nrow(SL[!(host %in% six)]), "hosts", paste0("R24: hosts the second limit closes beyond the six R24 names, found when the guard read every host's robots.txt: ", paste(SL[!(host %in% six)]$host, collapse = ", ")), "second_limit_2026.csv")
      if (exists("TX_R24")) num("r24_texas_on_operator_file", as.integer(isTRUE(TX_R24)), "flag", "R24, then R27: 1 while Texas was read from the operator's browser copy of 4 November (rounds 6 dispatch 2 and 3, under the first wording of the second limit); 0 from revise round 7 (2026-11-12), when the operator settled the limit, the Texas results host is open and the code reads its own fetch of the data file (D38) again", "D30,D38")
      num("r24_hosts_with_page_requests_n", nrow(d1), "hosts", "R24: hosts closed under the second limit that had received a page request in dispatch 1", "second_limit_2026.csv")
      num("r24_robots_requests_n", sum(SL$robots_requests_sent), "requests", "R24: robots.txt requests sent to hosts closed under the second limit (reading the file is how the limit is learned)", "second_limit_2026.csv")
      num("r24_hosts_closed_at_first_reading_n", nrow(SL[page_requests_sent == 0]), "hosts", paste0("R24: hosts the guard closed at the first reading of their robots.txt in dispatch 2, before any page request: ", paste(SL[page_requests_sent == 0]$host, collapse = ", ")), "second_limit_2026.csv")
      if (!is.null(NJ_IMPORT$origin)) num("r24_nj_counties_to_operator_file_n", nrow(NJ_IMPORT$origin[grepl("^R24", reason)]), "counties", paste0("R24: New Jersey counties that rest on the operator's file of 2026-11-06 because the county site's terms could only be read on a host closed under the second limit: ", paste(NJ_IMPORT$origin[grepl("^R24", reason)]$county, collapse = ", ")), "D41-D55") }
    if (!is.null(R6_LOG)) { d2 <- R6_LOG[requested_utc >= "2026-11-10 16:28:00"]; m2 <- d2[requested == "TRUE"]; d1l <- R6_LOG[requested_utc < "2026-11-10 16:28:00" & requested == "TRUE"]
      num("r6d2_requests_made_n", nrow(m2), "requests", paste0("Revise round 6, dispatch 2: requests the script sent on 2026-11-10 from ", substr(min(m2$requested_utc), 12, 19), " to ", substr(max(m2$requested_utc), 12, 19), " UTC, every one through the guarded requester"), "requests_round6_log.csv")
      num("r6d2_requests_withheld_n", nrow(d2[requested != "TRUE"]), "requests", "Revise round 6, dispatch 2: requests the guard withheld (a refusal, robots.txt, or the second limit)", "requests_round6_log.csv")
      num("r6d2_hosts_requested_n", uniqueN(m2$host), "hosts", "Revise round 6, dispatch 2: distinct hosts the script sent a request to", "requests_round6_log.csv")
      r2 <- m2[refused == "TRUE", .(first = min(requested_utc), n = .N, runs = uniqueN(run_id)), by = host]
      num("r6d2_hosts_refused_n", nrow(r2), "hosts", paste0("Revise round 6, dispatch 2: hosts that refused, challenged or did not answer the script: ", paste(sort(r2$host), collapse = ", ")), "requests_round6_log.csv")
      aft <- merge(m6, ref6, by = "host")[requested_utc > first_refusal]; aft[, gap_min := as.numeric(difftime(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"), as.POSIXct(first_refusal, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"), units = "mins"))]; aft[, k := seq_len(.N), by = host]
      num("r6_later_attempts_within_rule_n", nrow(aft[k == 1 & gap_min >= 10]), "requests", paste0("Revise round 6: the one later attempt the limit allows, at least ten minutes after a host's refusal: ", paste(aft[k == 1 & gap_min >= 10, paste0(host, " (", round(gap_min), " min later: ", fifelse(refused == "TRUE", "refused again", "served"), ")")], collapse = "; ")), "requests_round6_log.csv")
      num("r6_requests_after_refusal_outside_rule_n", nrow(aft[!(k == 1 & gap_min >= 10)]), "requests", paste0("Revise round 6: requests sent to a host after its refusal that the limit does not allow (sooner than ten minutes, or more than one later attempt; 0 expected)", if (nrow(aft[!(k == 1 & gap_min >= 10)])) paste0(": ", paste(aft[!(k == 1 & gap_min >= 10), paste(host, requested_utc)], collapse = "; ")) else ""), "requests_round6_log.csv")
      rr <- m2[grepl("/robots\\.txt$", url) & url %in% d1l$url]
      num("r6d2_lapse_robots_repeated_n", nrow(rr), "requests", paste0("Revise round 6, dispatch 2, a LAPSE against the limit on repeats: robots.txt files asked for again although dispatch 1 had read them earlier the same day (the day's readings were kept only from 16:00 UTC, so earlier readings were not found); the guard now takes the earlier answer from the request log. Hosts: ", paste(sort(unique(rr$host)), collapse = ", ")), "requests_round6_log.csv")
      rp <- m2[!grepl("/robots\\.txt$", url) & url %in% d1l[status == "200"]$url]
      num("r6d2_pages_repeated_n", nrow(rp), "requests", paste0("Revise round 6, dispatch 2: addresses other than robots.txt that dispatch 1 had been served and dispatch 2 asked for again", if (nrow(rp)) paste0(": ", paste(unique(rp$url), collapse = " ; ")) else " (0 expected)"), "requests_round6_log.csv") }
    # ---- Revise round 7 (2026-11-12; R27 to R30): the second limit as settled, the request record of the day, D18, R29 ----
    r7f <- file.path(OUT, "requests_round7_log.csv")
    if (file.exists(r7f)) { R7 <- fread(r7f, colClasses = "character", sep = ","); R7[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; m7 <- R7[requested == "TRUE"]; L7 <- grep("m7 <- R7[requested == \"TRUE\"]", script_lines, fixed = TRUE)[1]
      n7 <- function(id, value, unit, description, dataset = "requests_round7_log.csv") num(id, value, unit, description, dataset, line = L7)
      ts7 <- as.POSIXct(m7$requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"); g7 <- m7[order(host, run_id, requested_utc)]; g7[, gap := c(NA_real_, diff(as.numeric(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")))), by = .(host, run_id)]
      old_ <- rbindlist(lapply(c("requests_round5_log.csv", "requests_round6_log.csv"), function(z) if (file.exists(file.path(OUT, z))) fread(file.path(OUT, z), colClasses = "character", sep = ",") else NULL), fill = TRUE)[requested == "TRUE"]; old_[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]
      lastref_ <- old_[, .SD[which.max(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"))], by = host][refused == "TRUE"]$host
      ref7 <- m7[refused == "TRUE", .(first = min(requested_utc)), by = .(host, run_id)]; aft7 <- merge(m7, ref7, by = c("host", "run_id"))[requested_utc > first]
      n7("r7_runs_n", uniqueN(R7$run_id), "runs", paste0("Revise round 7: runs of download_data.R on 2026-11-12 that sent or withheld a request (run ids: ", paste(unique(R7$run_id), collapse = ", "), ")"))
      n7("r7_requests_made_n", nrow(m7), "requests", paste0("Revise round 7: requests the script sent on 2026-11-12 from ", substr(min(m7$requested_utc), 12, 19), " to ", substr(max(m7$requested_utc), 12, 19), " UTC, every one through the guarded requester; each hop of a redirect is one request"))
      n7("r7_requests_withheld_n", nrow(R7[requested != "TRUE"]), "requests", "Revise round 7: requests the guard withheld on 2026-11-12 (a host whose last answer was a refusal, robots.txt for every client, the second limit as settled, a redirect target that is not allowed, or the cap against a loop)")
      n7("r7_hosts_requested_n", uniqueN(m7$host), "hosts", "Revise round 7: distinct hosts the script sent a request to on 2026-11-12")
      n7("r7_requests_refused_n", sum(m7$refused == "TRUE"), "requests", "Revise round 7: requests of 2026-11-12 that were answered with a refusal, a challenge or no answer")
      n7("r7_hosts_refused_n", uniqueN(m7[refused == "TRUE"]$host), "hosts", paste0("Revise round 7: hosts that refused, challenged or did not answer the script on 2026-11-12", if (any(m7$refused == "TRUE")) paste0(": ", paste(m7[refused == "TRUE", .(a = answer[1]), by = host][, paste0(host, " (", a, ")")], collapse = "; ")) else ""))
      n7("r7_requests_after_refusal_same_run_n", nrow(aft7), "requests", paste0("Revise round 7: requests sent to a host after it refused or challenged in the same run (0 expected: a refusal stops the host for the run)", if (nrow(aft7)) paste0(": ", paste(unique(aft7$host), collapse = ", ")) else ""))
      n7("r7_hosts_last_refused_earlier_asked_n", uniqueN(m7[host %in% lastref_]$host), "hosts", paste0("Revise round 7: hosts asked on 2026-11-12 whose last answer on 10 or 11 November was a refusal (only a host that a ruling or the dispatch names may be: s3.amazonaws.com, ruling W58): ", paste(unique(m7[host %in% lastref_]$host), collapse = ", ")))
      n7("r7_robots_requests_n", nrow(m7[grepl("/robots\\.txt/?$", url)]), "requests", "Revise round 7: robots.txt requests sent on 2026-11-12 (a host's robots.txt is read before the first other request to it, once per UTC day; the count includes the hops of redirected robots.txt requests and the 50 requests of the redirect loop at www.washcowisco.gov)")
      n7("r7_redirect_hops_n", nrow(m7[nzchar(redirect_to)]), "requests", "Revise round 7 (D17): requests of 2026-11-12 that were answered with a redirect, which the guard read and did not let the client follow")
      n7("r7_redirects_to_another_host_n", nrow(m7[nzchar(redirect_to) & sub("^https?://([^/?#]+).*$", "\\1", redirect_to) != host]), "requests", "Revise round 7 (D17): of those, redirects that named ANOTHER host; the whole guard (that host's robots.txt, the second limit, the refusal record, the rate limit) ran on it before it was asked")
      n7("r7_redirect_targets_withheld_n", nrow(R7[requested != "TRUE" & grepl("redirects to", answer)]), "requests", paste0("Revise round 7 (D17): redirect targets the guard did not ask because the target host's robots.txt disallows the path for every client: ", paste(unique(R7[requested != "TRUE" & grepl("redirects to", answer)]$url), collapse = " ; ")))
      lp <- m7[host == "www.washcowisco.gov"]
      n7("r7_lapse_redirect_loop_requests_n", nrow(lp), "requests", paste0("Revise round 7, a LAPSE of the agent's own D17 code, stated plainly: requests sent to www.washcowisco.gov (Washington County, Wisconsin) for its robots.txt in a redirect loop, one per second, from ", substr(min(lp$requested_utc), 12, 19), " to ", substr(max(lp$requested_utc), 12, 19), " UTC on 2026-11-12, every one answered HTTP 301 (the host redirects /robots.txt to /robots.txt/ and back; the guard started a new reading inside the first). The run was stopped by hand, the guard fixed (no second reading inside a reading; at most three requests per address per run; no address asked again after two non-200 answers in a day) and the host was not asked again that day. Nothing was read from it and nothing in use rests on it"))
      n7("r7_max_requests_one_address_n", max(m7[host != "www.washcowisco.gov", .N, by = .(url, run_id)]$N), "requests", "Revise round 7: the most requests any one address received in one run on 2026-11-12, the loop at www.washcowisco.gov apart (a HEAD, a GET and one page test are the most any path makes)")
      n7("r7_min_gap_same_host_seconds", min(g7$gap, na.rm = TRUE), "seconds", "Revise round 7: the shortest time between two successive requests to one host within a run on 2026-11-12, from the log's whole seconds (the limit is one request per second per host)")
      n7("r7_requests_texas_results_host_n", nrow(m7[host == "goelect.txelections.civixapps.com"]), "requests", "Revise round 7 (R27): requests sent on 2026-11-12 to the Texas results host goelect.txelections.civixapps.com (its robots.txt, then the data file D38), which the settled limit leaves open")
      n7("r7_requests_capitol_api_path_n", nrow(m7[host == "data.capitol.texas.gov" & grepl("^https?://[^/]+/api/", url)]), "requests", "Revise round 7 (D20): requests sent on 2026-11-12 to the path /api/ of data.capitol.texas.gov, which that host's robots.txt disallows for every client (0 expected: the two package_show calls never request)")
      n7("r7_requests_archive_hosts_n", nrow(m7[host %in% c("web.archive.org", "archive.org")]), "requests", "Revise round 7 (R29 b): requests sent on 2026-11-12 to the Internet Archive's two hosts (robots.txt, the Terms of Use page and its redirect, the interface documentation page, the availability queries, one of which was answered HTTP 429; web.archive.org reset the connection at both attempts, so no CDX query was sent and no capture was fetched)")
      cat("Round 7 request record: rows", nrow(R7), "| made", nrow(m7), "| hosts", uniqueN(m7$host), "| refused", sum(m7$refused == "TRUE"), "| withheld", nrow(R7[requested != "TRUE"]), "| runs", uniqueN(R7$run_id), "\n") }
    sl7f <- file.path(OUT, "second_limit_2026.csv")
    if (file.exists(sl7f) && "status" %in% names(fread(sl7f, nrows = 1, colClasses = "character"))) { S7 <- fread(sl7f, colClasses = "character", sep = ","); L27 <- grep("S7 <- fread(sl7f", script_lines, fixed = TRUE)[1]
      num("r27_hosts_naming_agents_n", nrow(S7), "hosts", "R27, the second limit as the operator settled it on 2026-11-12: hosts read so far whose robots.txt names Claude-User, Claude-Web or anthropic-ai in any group", "second_limit_2026.csv", line = L27)
      num("r27_hosts_naming_claude_user_n", nrow(S7[grepl("claude-user", agents_named)]), "hosts", "R27: of those, hosts whose robots.txt names Claude-User (0 expected so far)", "second_limit_2026.csv", line = L27)
      num("r27_hosts_closed_every_path_n", nrow(S7[status == "closed for every path"]), "hosts", paste0("R27: hosts closed to the code for every path: a group names anthropic-ai or Claude-Web outside a list the file presents as training crawlers and disallows every path: ", paste(S7[status == "closed for every path", paste0(host, " (heading in force: ", heading, ")")], collapse = "; ")), "second_limit_2026.csv", line = L27)
      num("r27_hosts_closed_some_paths_n", nrow(S7[status == "closed for the paths its list disallows"]), "hosts", paste0("R27: hosts closed only for the paths their own list disallows (the naming group stands outside a training heading): ", paste(S7[status == "closed for the paths its list disallows", paste0(host, " (", disallow, ")")], collapse = "; ")), "second_limit_2026.csv", line = L27)
      num("r27_hosts_open_training_list_n", nrow(S7[grepl("^open: named only", status)]), "hosts", paste0("R27: hosts that name anthropic-ai or Claude-Web only in a list the file presents as training crawlers, which closes nothing: ", paste(S7[grepl("^open: named only", status), paste0(host, " (heading: ", substr(training_heading, 1, 60), ")")], collapse = "; ")), "second_limit_2026.csv", line = L27)
      num("r27_hosts_reopened_n", nrow(S7[nzchar(closed_round6_utc) & status != "closed for every path"]), "hosts", paste0("R27: hosts that the first wording closed on 2026-11-10 and the settled wording leaves open for the paths read: ", paste(S7[nzchar(closed_round6_utc) & status != "closed for every path"]$host, collapse = ", ")), "second_limit_2026.csv", line = L27) }
    mhf <- file.path(OUT, "manifest_hosts_robots_2026.csv")
    if (file.exists(mhf)) { MH <- fread(mhf, colClasses = "character", sep = ","); L18 <- grep("MH <- fread(mhf", script_lines, fixed = TRUE)[1]
      num("d18_manifest_hosts_n", nrow(MH), "hosts", "D18: distinct hosts named in substack/data/MANIFEST.md (any column of any row)", "manifest_hosts_robots_2026.csv", line = L18)
      mh_new <- MH[read_before == "FALSE"]; mh_read <- mh_new[grepl("^robots.txt read|^no robots.txt", answer)]; mh_ref <- mh_new[grepl("^the host answered the robots.txt request with a refusal", answer)]; mh_na <- mh_new[grepl("^robots.txt not requested", answer)]
      num("d18_manifest_hosts_robots_read_now_n", nrow(mh_new), "hosts", paste0("D18: MANIFEST hosts whose robots.txt no earlier run had asked for, HANDLED on 2026-11-12 through the guard (label corrected in revise round 8, D26 and ruling W68: ", nrow(mh_read), " were read, ", nrow(mh_ref), " refused the request and ", nrow(mh_na), " were not asked because their last answer was a refusal): ", paste(mh_new$host, collapse = ", ")), "manifest_hosts_robots_2026.csv", line = L18)
      num("d18_manifest_hosts_robots_files_read_n", nrow(mh_read), "hosts", paste0("D18 (D26): of those hosts, the hosts whose robots.txt request was answered and read on 2026-11-12 (", nrow(mh_read[grepl("^robots.txt read", answer)]), " with a file, ", nrow(mh_read[grepl("^no robots.txt", answer)]), " answering that none exists): ", paste(mh_read$host, collapse = ", ")), "manifest_hosts_robots_2026.csv", line = L18)
      num("d18_manifest_hosts_robots_refused_n", nrow(mh_ref), "hosts", paste0("D18 (D26): of those hosts, the hosts that refused the robots.txt request and were left alone: ", paste(mh_ref$host, collapse = ", ")), "manifest_hosts_robots_2026.csv", line = L18)
      num("d18_manifest_hosts_robots_not_asked_n", nrow(mh_na), "hosts", paste0("D18 (D26): of those hosts, the hosts not asked because their last answer was a refusal: ", paste(mh_na$host, collapse = ", ")), "manifest_hosts_robots_2026.csv", line = L18)
      num("d18_manifest_hosts_stop_n", nrow(MH[read_before == "FALSE" & proceed == "FALSE"]), "hosts", paste0("D18: of those, hosts whose reading says stop (the request was refused or not answered, or every path is disallowed): ", paste(MH[read_before == "FALSE" & proceed == "FALSE"]$host, collapse = ", ")), "manifest_hosts_robots_2026.csv", line = L18)
      num("d18_manifest_hosts_second_limit_n", nrow(MH[read_before == "FALSE" & grepl("outside a training list", second_limit)]), "hosts", paste0("D18: of those, hosts with a group naming Claude-User, or anthropic-ai or Claude-Web outside a training list (none when 0)", if (nrow(MH[read_before == "FALSE" & grepl("outside a training list", second_limit)])) paste0(": ", paste(MH[read_before == "FALSE" & grepl("outside a training list", second_limit), paste0(host, " (", second_limit, ")")], collapse = "; ")) else ""), "manifest_hosts_robots_2026.csv", line = L18) }
    avf <- file.path(OUT, "archive_availability_2026.csv")
    if (file.exists(avf)) { AV <- fread(avf, colClasses = "character", sep = ","); Lav <- grep("AV <- fread(avf", script_lines, fixed = TRUE)[1]; AV[is.na(snapshot_timestamp), snapshot_timestamp := ""]
      num("r29_archive_addresses_asked_n", nrow(AV), "addresses", paste0("R29 (b): official addresses that refuse the script for which the Internet Archive's availability interface (archive.org/wayback/available) was asked on 2026-11-12 for the capture closest to that day: ", paste(AV[, paste0(state, " ", original)], collapse = " ; ")), "archive_availability_2026.csv", line = Lav)
      num("r29_archive_addresses_with_capture_n", nrow(AV[nzchar(snapshot_timestamp)]), "addresses", paste0("R29 (b): of those, addresses of which the archive holds any capture; the closest capture of each: ", paste(AV[nzchar(snapshot_timestamp), paste0(state, " ", original, " at ", snapshot_timestamp, " (HTTP ", snapshot_status, ")")], collapse = " ; ")), "archive_availability_2026.csv", line = Lav)
      num("r29_archive_addresses_capture_since_election_n", nrow(AV[nzchar(snapshot_timestamp) & snapshot_timestamp >= "20261104"]), "addresses", paste0("R29 (b): of those, addresses whose closest capture is dated 4 November 2026 (UTC) or later, that is, after the polls closed: ", paste(AV[nzchar(snapshot_timestamp) & snapshot_timestamp >= "20261104", paste0(state, " ", original, " at ", snapshot_timestamp)], collapse = " ; "), "; neither is a results file or a page that states a reporting count known to be complete (an application's front page of election night and one of 8 November), and neither could be fetched, because web.archive.org did not answer the script"), "archive_availability_2026.csv", line = Lav)
      num("r29_archive_copies_used_n", 0, "files", "R29 (b): archived copies of official files or pages that enter any number of this run (none: no capture met the rule that its snapshot time is after the count it reports was complete, and the host that serves the captures did not answer)", "archive_availability_2026.csv", line = Lav) }
    opf <- file.path(OUT, "official_pages_2026.csv")
    if (file.exists(opf)) { OP <- fread(opf, colClasses = "character", sep = ","); Lop <- grep("OP <- fread(opf", script_lines, fixed = TRUE)[1]
      num("r29_official_pages_read_n", uniqueN(OP[page_status == "200"]$page), "pages", paste0("R29 (a): official pages of Oklahoma, Pennsylvania and Michigan read again on 2026-11-12 for files posted since 10 November: ", paste(unique(OP[page_status == "200"]$page), collapse = " ; ")), "official_pages_2026.csv", line = Lop)
      num("r29_official_links_data_files_n", nrow(OP[grepl("\\.(csv|zip|xlsx?|txt)([?#]|$)", href, ignore.case = TRUE)]), "links", paste0("R29 (a): links on those pages that name a data file (csv, zip, xls, xlsx or txt): ", paste(unique(OP[grepl("\\.(csv|zip|xlsx?|txt)([?#]|$)", href, ignore.case = TRUE)]$href), collapse = " ; "), " (Pennsylvania's daily mail ballot report, which holds no results)"), "official_pages_2026.csv", line = Lop) }
    ahf <- file.path(OUT, "archive_holdings_2026.csv")
    if (file.exists(ahf)) { AH <- fread(ahf, colClasses = "character", sep = ","); L29 <- grep("AH <- fread(ahf", script_lines, fixed = TRUE)[1]; AHc <- AH[nzchar(timestamp)]
      num("r29_archive_queries_n", uniqueN(AH$query), "queries", "R29 (b): queries put to the Internet Archive's CDX interface on 2026-11-12 for the official pages and files that refuse the script (captures since 2026-11-03)", "archive_holdings_2026.csv", line = L29)
      for (s_ in unique(AH$state)) num(paste0("r29_archive_captures_", tolower(s_), "_n"), nrow(AHc[state == s_ & statuscode == "200"]), "captures", paste0("R29 (b): captures with HTTP 200 dated 2026-11-03 or later that the Internet Archive lists for the official ", s_, " addresses queried (", paste(unique(AH[state == s_]$query), collapse = " ; "), "); distinct addresses ", uniqueN(AHc[state == s_ & statuscode == "200"]$original)), "archive_holdings_2026.csv", line = L29) }
    # ---- Dispatch 3 (2026-11-11; R26): the requests of the new UTC day, Pennsylvania's Clarity counties, New Jersey's ----
    if (!is.null(R6_LOG_ALL) && nrow(R6_LOG_ALL[requested_utc >= "2026-11-11"])) { d3 <- R6_LOG_ALL[requested_utc >= "2026-11-11"]; m3 <- d3[requested == "TRUE"]; y_ <- R6_LOG_ALL[requested_utc < "2026-11-11" & requested == "TRUE"]
      r5o_ <- if (file.exists(file.path(OUT, "requests_round5_log.csv"))) fread(file.path(OUT, "requests_round5_log.csv"), colClasses = "character", sep = ",")[requested == "TRUE"] else NULL
      if (!is.null(r5o_)) { r5o_[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; y_ <- rbind(r5o_, y_, fill = TRUE) }   # every request of 2026-11-10, rounds 5 and 6
      last10 <- y_[, .SD[which.max(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC"))], by = host][refused == "TRUE"]$host; any10 <- unique(y_[refused == "TRUE"]$host)
      SLh <- if (file.exists(file.path(OUT, "second_limit_round6_record.csv"))) fread(file.path(OUT, "second_limit_round6_record.csv"), colClasses = "character")$host else character()
      g3 <- m3[order(host, requested_utc)]; g3[, gap := c(NA_real_, diff(as.numeric(as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")))), by = host]
      cat("Dispatch 3 request record: rows", nrow(d3), "| made", nrow(m3), "| hosts", uniqueN(m3$host), "| refused", sum(m3$refused == "TRUE"), "| withheld", nrow(d3[requested != "TRUE"]), "\n"); print(m3[, .N, by = host][order(-N)])
      num("r6d3_requests_made_n", nrow(m3), "requests", paste0("Revise round 6, dispatch 3: requests the script sent on 2026-11-11 from ", substr(min(m3$requested_utc), 12, 19), " to ", substr(max(m3$requested_utc), 12, 19), " UTC in ", uniqueN(m3$run_id), " runs (one for York County's copyright page, one full run), every one through the guarded requester: ", paste(m3[, .N, by = host][order(-N), paste0(host, " ", N)], collapse = ", ")), "requests_round6_log.csv")
      num("r6d3_requests_withheld_n", nrow(d3[requested != "TRUE"]), "requests", paste0("Revise round 6, dispatch 3: requests the guard withheld (a host whose last answer on 10 November was a refusal, the second limit, or robots.txt): ", paste(unique(d3[requested != "TRUE"]$host), collapse = ", ")), "requests_round6_log.csv")
      num("r6d3_hosts_requested_n", uniqueN(m3$host), "hosts", "Revise round 6, dispatch 3: distinct hosts the script sent a request to on 2026-11-11", "requests_round6_log.csv")
      num("r6d3_hosts_refused_n", uniqueN(m3[refused == "TRUE"]$host), "hosts", paste0("Revise round 6, dispatch 3: hosts that refused, challenged or did not answer the script on 2026-11-11", if (any(m3$refused == "TRUE")) paste0(": ", paste(unique(m3[refused == "TRUE"]$host), collapse = ", ")) else ""), "requests_round6_log.csv")
      num("r6d3_requests_not_http200_n", nrow(m3[is.na(status) | status != "200"]), "requests", "Revise round 6, dispatch 3: requests sent on 2026-11-11 that were answered with anything other than HTTP 200", "requests_round6_log.csv")
      num("r6d3_robots_requests_n", nrow(m3[grepl("/robots\\.txt$", url)]), "requests", "Revise round 6, dispatch 3: robots.txt files asked for on 2026-11-11 (0 expected: the readings of 2026-11-10 are reused)", "requests_round6_log.csv")
      num("r6d3_requests_second_limit_hosts_n", nrow(m3[host %in% SLh]), "requests", "Revise round 6, dispatch 3: requests sent on 2026-11-11 to a host on the record of the second limit (0 expected; the two Texas hosts are on that record)", "requests_round6_log.csv,second_limit_2026.csv")
      num("r6d3_requests_texas_hosts_n", nrow(m3[host %in% c("goelect.txelections.civixapps.com", "data.capitol.texas.gov", "results.texas-election.com")]), "requests", "Revise round 6, dispatch 3: requests sent on 2026-11-11 to a Texas host, robots.txt included (0 expected)", "requests_round6_log.csv")
      num("r6d3_requests_clarity_host_n", nrow(m3[host == "results.enr.clarityelections.com"]), "requests", "Revise round 6, dispatch 3: requests sent to the Clarity host on 2026-11-11 (current_ver.txt and reports/summary.zip for six Pennsylvania and four New Jersey counties), one per second", "requests_round6_log.csv")
      num("r6d3_hosts_last_refused_10nov_asked_n", uniqueN(m3[host %in% last10]$host), "hosts", paste0("Revise round 6, dispatch 3: hosts asked on 2026-11-11 whose last answer on 2026-11-10 was a refusal (only the Clarity host, which the dispatch names; it had refused the retired Georgia test path alone): ", paste(unique(m3[host %in% last10]$host), collapse = ", ")), "requests_round6_log.csv")
      num("r6d3_hosts_any_refusal_10nov_asked_n", uniqueN(m3[host %in% any10]$host), "hosts", paste0("Revise round 6, dispatch 3: hosts asked on 2026-11-11 that had refused at least once on 2026-11-10 (the Clarity host; York County's site and Hunterdon County's site, each of which had served the script again after one refusal that day): ", paste(m3[host %in% any10, .N, by = host][, paste0(host, " ", N)], collapse = ", ")), "requests_round6_log.csv")
      num("r6d3_urls_fetched_more_than_once_n", nrow(m3[!grepl("^HEAD request", what), .N, by = url][N > 1]), "addresses", "Revise round 6, dispatch 3: addresses fetched (GET) more than once on 2026-11-11 (0 expected)", "requests_round6_log.csv")
      num("r6d3_head_then_get_files_n", nrow(m3[grepl("^HEAD request", what) & url %in% m3[!grepl("^HEAD request", what)]$url]), "files", "Revise round 6, dispatch 3: files whose Last-Modified was read with a HEAD request and which were then fetched because the server's copy was newer (Minnesota's three media files and Arizona's export); two requests to one address by design, a second apart", "requests_round6_log.csv")
      num("r6d3_min_gap_same_host_seconds", min(g3$gap, na.rm = TRUE), "seconds", "Revise round 6, dispatch 3: the shortest time between two successive requests to one host on 2026-11-11, from the log's whole seconds (the limit is one request per second per host)", "requests_round6_log.csv")
      yk <- if (!is.null(ts_)) ts_[state == "PA" & site == "York County"] else NULL
      if (!is.null(yk) && nrow(yk)) num("r26_york_terms_passages_n", suppressWarnings(as.integer(yk$hits[1])), "passages", paste0("R26: passages on automated access (robot, automat, scrap, crawl, spider, bot, harvest, data mining) in York County's Copyright Notices page (", yk$policy_url[1], ", HTTP ", yk$policy_status[1], ", read 2026-11-11 00:18 UTC before the county's export was requested); 0 means no clause forbids automated access"), "terms_scan_2026.csv")
      if (!is.null(PA_IMPORT)) { cl <- pmeta[kind == "Clarity summary.zip"]; cko <- PA_IMPORT$county_ok
        num("r26_pa_clarity_counties_fetched_n", nrow(cl), "counties", paste0("R26: Pennsylvania counties whose Clarity summary export the code holds, each fetched last on 2026-11-12 (", paste(cl[, paste0(county, " ", id, ": version ", version, ", Last-Modified ", last_modified)], collapse = "; "), "); from revise round 7 (2026-11-12) the list includes Washington County (D88), which the settled second limit leaves open; Susquehanna County's terms forbid a script"), "D82-D88")
        num("r26_pa_clarity_counties_read_n", sum(cl$county %in% PA_IMPORT$counties_read), "counties", "R26: of those, counties whose export the converter read (contests for Congress or the legislature recognised)", "D82-D87")
        num("r26_pa_clarity_counties_complete_n", sum(cl$county %in% cko[complete == TRUE]$county), "counties", paste0("R26: of those, counties whose every reporting pair read is complete: ", paste(intersect(cl$county, cko[complete == TRUE]$county), collapse = ", ")), "D82-D87")
        for (i in seq_len(nrow(cl))) { pp <- clarity_countywide_pair(file.path(FEEDS, "pa_counties", cl$file[i])); L <- grep("pp <- clarity_countywide_pair(file.path(FEEDS, \"pa_counties\"", script_lines, fixed = TRUE)[1]; k_ <- tolower(gsub("[^A-Za-z]", "", cl$county[i]))
          num(paste0("r26_pa_", k_, "_precincts_reporting"), pp[1], "reporting units", paste0("R26: ", cl$county[i], " County (PA), Clarity export version ", cl$version[i], ": precincts reporting in the contest with the most precincts (the Governor's, countywide), as the file states it"), cl$id[i], line = L)
          num(paste0("r26_pa_", k_, "_precincts_total"), pp[2], "reporting units", paste0("R26: ", cl$county[i], " County (PA): precincts in total in the same contest"), cl$id[i], line = L) } }
      njm_f <- file.path(FEEDS, "nj_counties", "nj_code_fetch_meta.csv")
      if (file.exists(njm_f)) { njm <- fread(njm_f, colClasses = "character"); njc <- njm[kind == "Clarity summary.zip" & fetched_utc >= "2026-11-11"]
        old_v <- vapply(njc$county, function(cn) { u <- y_[grepl(sprintf("/NJ/%s/[0-9]+/[0-9]+/reports/summary\\.zip$", gsub(" ", "_", cn)), url) & status == "200"]$url; if (length(u)) sub("^.*/([0-9]+)/reports/summary\\.zip$", "\\1", u[length(u)]) else NA_character_ }, "")
        num("r26_nj_clarity_counties_fetched_n", nrow(njc), "counties", paste0("R26: New Jersey Clarity counties the terms table leaves with the code, whose export was fetched again on 2026-11-11 (", paste(njc[, paste0(county, " ", id, ": version ", version)], collapse = "; "), "); not Cumberland (second limit) and not the six whose clerk sites refused the script"), "D41,D43,D50,D54")
        num("r26_nj_clarity_counties_new_version_n", sum(!is.na(old_v) & old_v != njc$version), "counties", paste0("R26: of those, counties whose export version differs from the one the code fetched on 2026-11-10", if (any(!is.na(old_v) & old_v != njc$version)) paste0(": ", paste(njc$county[!is.na(old_v) & old_v != njc$version], " (", old_v[!is.na(old_v) & old_v != njc$version], " to ", njc$version[!is.na(old_v) & old_v != njc$version], ")", collapse = "; ")) else ""), "D41,D43,D50,D54") } }
    num("treated_units_county_route_not_read", length(intersect(route_unread_ids, TU$unit_id)), "units", "Treated units of a state read by county (Pennsylvania; from dispatch 2 of revise round 6 also Wisconsin) whose district was not imported because a county is missing; they are counted with the units that have no 2026 file, not with treated_units_excluded_missing_state, which from revise round 6 counts only the states with no file at all (Michigan and Oklahoma; label corrected in revise round 8, D29: Wisconsin is read by county)", "states_2026.csv")
    num("treated_units_no_2026_file_n", nrow(T26[st %in% states_missing]) + length(intersect(route_unread_ids, TU$unit_id)), "units", "Treated units with no 2026 result read at all: the units of the states with no file (treated_units_excluded_missing_state) plus the seats of the states read by county, Pennsylvania and Wisconsin, whose counties are not all read (treated_units_county_route_not_read; label corrected in revise round 8, D29)", "states_2026.csv")
  }
  # Ohio (R8): the operator's round 2 re-download (substack/data/operator_drop/OH2_all_results.xlsx, 2026-11-06 20:13:02 UTC)
  # against the 4 November file read here (uploads/N06/OH_all_results.xlsx) and the SHA-256 of the operator's log
  oh_a <- file.path(UPL, "N06", "OH_all_results.xlsx"); oh_b <- "substack/data/operator_drop/OH2_all_results.xlsx"
  oh_same <- if (file.exists(oh_a) && file.exists(oh_b) && requireNamespace("digest", quietly = TRUE)) { ha <- digest::digest(file = oh_a, algo = "sha256"); hb <- digest::digest(file = oh_b, algo = "sha256"); cat("OH: SHA-256 of uploads/N06/OH_all_results.xlsx", ha, "| operator_drop/OH2_all_results.xlsx", hb, "|", if (identical(ha, hb)) "IDENTICAL" else "DIFFER", "\n"); as.integer(identical(ha, hb)) } else NA_integer_
  num("oh_round2_refetch_identical", oh_same, "flag", "Ohio (R8): 1 when the operator's re-download of the liveresults All Results workbook on 2026-11-06 20:13:02 UTC (operator_drop/OH2_all_results.xlsx, server file 11032026GenUnTotCanSumm11062026-2012.xlsx, Last-Modified 20:12:38 GMT) is byte-identical (SHA-256) to the 4 November 22:26:06 UTC file this run reads (uploads/N06), so Ohio's counts are unchanged as of 6 November 20:13 UTC: 8,834 of 8,834 Election Day precincts, 102,148 outstanding UOCAVA and provisional ballots; NA when a file is absent", "D33")
  # Arizona (R9, W32): the status source is the export's own fields; no election feed requested or read
  num("az_export_reporting_fields", as.integer(isTRUE(AZ_EXPORT$has_fields)), "flag", paste0("Arizona (R9, W32): 1 when the Media Export (D39) itself carries the reporting fields the completeness rule needs (per-county precinctsParticipating and precinctsReporting per contest; reportingStatuses per ballot group), so no status feed is requested; this export: createdAt ", nz(AZ_EXPORT$createdAt), ", Election Day group complete in ", nz(AZ_EXPORT$ed_done), " of ", nz(AZ_EXPORT$counties), " counties, ", nz(AZ_EXPORT$reporting), " of ", nz(AZ_EXPORT$total), " precincts over the legislative and US House contests, Pima at 0 in every treated contest: ", nz(AZ_EXPORT$pima_zero)), "D39")
  # the scoring tables: U_eff (primary: held-out units carry no share change and no defeat score) and U_diag (diagnostic)
  U_eff <- copy(U); U_eff[held_incomplete == TRUE, `:=`(d_share = NA_real_, defeated = NA)]
  U_diag <- copy(U); U_diag[held_incomplete_district == TRUE, `:=`(d_share = NA_real_, defeated = NA)]
  TUE <- U_eff[treated == TRUE]
  cat("Treated units: scored for defeat", sum(!is.na(TU$defeated)), "| with a vote-share change", sum(!is.na(TU$d_share)), "| open seats", sum(TU$open_seat, na.rm = TRUE), "| contest not found", sum(is.na(TU$out_winner) & !TU$st %in% states_missing & !TU$unit_id %in% route_unread_ids), "\n")
  cat("Treated open seats (incumbent absent from the 2026 ballot; scored by the incumbent party):\n"); print(TU[open_seat == TRUE, .(unit_id, incumbent, party, out_winner, out_winner_party, defeated, sites)])
  cat("Treated units whose contest was not found in the state's file (surname or district mismatch to check):\n"); print(TU[is.na(out_winner) & !st %in% states_missing & !unit_id %in% route_unread_ids, .(unit_id, incumbent, party, incumbent_source)])
  num("treated_units_outcome_read_2026", sum(!is.na(TU$out_winner)), "units", "Treated units whose 2026 contest was found in a results file or feed (held-out units of incomplete states included)", "2026 results")
  num("treated_units_scored_2026", sum(!is.na(TUE$defeated)), "units", "Treated units scored for defeat on the 2026 results and entering the defeat rates (contest found; MIXED two-member districts excluded; units of incomplete states held out under step 1)", "2026 results")
  num("treated_units_voteshare_2026", sum(!is.na(TUE$d_share)), "units", "Treated units with a realised vote-share change to 2026 entering the pairs (same lines, major-party contest both years, incumbent on the 2026 ballot; units of incomplete states held out under step 1)", "2026 results")
  num("treated_units_scored_districtcomplete_2026", sum(!is.na(U_diag[treated == TRUE]$defeated)), "units", "DIAGNOSTIC variant (not primary): treated units scored for defeat when only units whose own contest is incomplete are held out", "2026 results")
  num("treated_units_voteshare_districtcomplete_2026", sum(!is.na(U_diag[treated == TRUE]$d_share)), "units", "DIAGNOSTIC variant (not primary): treated units with a vote-share change when only units whose own contest is incomplete are held out", "2026 results")
  num("treated_units_open_seat_2026", sum(TU$open_seat, na.rm = TRUE), "units", "Treated units whose contest was found and whose incumbent is not on the 2026 ballot (open seat, scored by the incumbent party)", "2026 results")
  num("treated_units_incumbent_absent_2026", nrow(TU[!st %in% states_missing & !unit_id %in% route_unread_ids & (is.na(inc_on_ballot) | !inc_on_ballot)]), "units", "Treated units in imported states whose incumbent's surname is absent from the 2026 file for the seat (open seats plus contests not found)", "2026 results")
  num("treated_units_contest_not_found_2026", nrow(TU[is.na(out_winner) & !st %in% states_missing & !unit_id %in% route_unread_ids]), "units", "Treated units in imported states whose contest could not be found in the file (district or office mismatch; checked in NOTES.md)", "2026 results")
  num("treated_units_outcome_uncontested_2026", nrow(TU[!is.na(out_winner) & out_contested == FALSE]), "units", "Treated units whose 2026 contest had no major-party opponent (out of the vote share, in the defeat rates)", "2026 results")
  # -- estimates --
  # (step 1) the primary estimates and defeat rates are computed on U_eff, where every unit of an incomplete state carries
  # no share change and no defeat score; the pre-trend and the placebo do not depend on a 2026 count and use U as before
  E1 <- pair_estimates(U_eff, MC26, "d_share", "incumbent share change to 2026")
  E2 <- pair_estimates(U, MC26, "d_pre", "own-seat change 2022 to 2024 (pre-trend)")
  E3 <- pair_estimates(U, MC26, "d_pres", "county presidential swing before the window (placebo)")
  DR <- defeat_rates(U_eff, MC26); DRS <- defeat_rates(U_eff, MC26, samelines = TRUE)
  UB <- U_eff[is.na(treat_flag) | treat_flag != "B"]
  E1B <- pair_estimates(UB, MC26[treated_unit %in% UB[treated == TRUE]$unit_id], "d_share", "incumbent share change to 2026, without B rows")
  # robustness: the main estimate and the pooled defeat rates on the pre-registered rows with the A2 re-match (W16)
  E1P <- pair_estimates(U_eff, MCP, "d_share", "incumbent share change to 2026, pre-registered (ca9e4b1 + A2) controls")
  DRP <- defeat_rates(U_eff, MCP)
  # DIAGNOSTIC variant (dispatcher note on step 1; not primary): only units whose own contest is incomplete are held out
  E1D <- pair_estimates(U_diag, MC26, "d_share", "incumbent share change to 2026 (DIAGNOSTIC: own-contest hold-out)")
  DRD <- defeat_rates(U_diag, MC26)
  print(E1); print(E2); print(E3); print(DR); print(DRS); cat("DIAGNOSTIC variant (own-contest hold-out), not primary:\n"); print(E1D); print(DRD)
  emit_cells(E1, "", "dshare", "Treated minus matched-control change in the incumbent's vote share to 2026 (points)", "2026 results")
  emit_cells(E2, "", "pretrend", "Own-seat pre-trend: treated minus matched-control change in the incumbent's vote share 2022 to 2024 (two-year seats on unchanged lines)", "D07,D08,D21")
  emit_cells(E3, "", "placebo", "Placebo: treated minus matched-control county presidential Republican two-party swing before the window (2020 to 2024 for two-year seats, 2016 to 2020 for four-year seats)", "D07,D10a,D10b")
  emit_defeats(DR, "", "2026: ", "2026", "2026 results")
  # D35 (ruling W82 point 6; revise round 12): the same comparison on the states whose counters are complete, printed beside
  # the primary every time a state rests on the reading. With no state entered on a statement the two are the same numbers.
  U_cc <- copy(U_eff); U_cc[st %in% counter_short_states, `:=`(d_share = NA_real_, defeated = NA)]
  E1CC <- pair_estimates(U_cc, MC26, "d_share", "incumbent share change to 2026, counter-complete states only (W82 point 6)"); DRCC <- defeat_rates(U_cc, MC26)
  cat("COUNTER-COMPLETE STATES ONLY (W82 point 6):\n"); print(E1CC); print(DRCC)
  emit_cells(E1CC, "cc_", "dshare", "COUNTER-COMPLETE STATES ONLY (ruling W82 point 6; the states entered on a certified or official statement with a short counter are left out): treated minus matched-control change in the incumbent's vote share to 2026 (points)", "2026 results")
  emit_defeats(DRCC, "cc_", "COUNTER-COMPLETE STATES ONLY (W82 point 6), 2026: ", "2026", "2026 results")
  num("cc_pairs_differ_from_primary_n", E1[party == "pooled" & split == "all"]$n_treated - E1CC[party == "pooled" & split == "all"]$n_treated, "units", "Pairs of the comparison on the complete states that rest on a state entered on its statement (the primary's pooled pairs minus those of the counter-complete states); 0 when no state rests on the reading of W82", "2026 results")
  emit_defeats(DRS, "", "2026, unchanged lines only (A3): ", "2026", "2026 results", samelines = TRUE)
  emit_cells(E1D, "", "dshare", "DIAGNOSTIC variant, not primary (only units whose own 2026 contest is incomplete held out): treated minus matched-control change in the incumbent's vote share to 2026 (points)", "2026 results", suffix = "_districtcomplete")
  emit_defeats(DRD, "", "DIAGNOSTIC variant, not primary (own-contest hold-out), 2026: ", "2026", "2026 results", suffix = "_districtcomplete")
  num("dshare_pooled_all_noB_est", E1B[party == "pooled" & split == "all"]$estimate_pct, "percentage points", "Robustness: pooled treated minus matched-control change to 2026 after dropping the B rows", "2026 results")
  num("dshare_pooled_all_noB_n", E1B[party == "pooled" & split == "all"]$n_treated, "units", "Robustness: treated units behind the estimate without B rows", "2026 results")
  num("dshare_pooled_all_preregmatch_est", E1P[party == "pooled" & split == "all"]$estimate_pct, "percentage points", "Robustness: pooled estimate on the ca9e4b1 pre-registered control rows with the A2 re-match (output/matched_controls_prereg_a2.csv), instead of the corrected-rule primary set", "2026 results")
  num("dshare_pooled_all_preregmatch_n", E1P[party == "pooled" & split == "all"]$n_treated, "units", "Robustness: treated units behind the pooled estimate on the pre-registered control rows with the A2 re-match", "2026 results")
  dpp <- DRP[party == "pooled"]
  num("defeated_treated_preregmatch_pooled", dpp$treated_defeated_pct, "percent", "Robustness (pre-registered control rows with the A2 re-match): share of treated incumbents (or incumbent parties) defeated in 2026, pooled", "2026 results")
  num("defeated_control_preregmatch_pooled", dpp$control_defeated_pct, "percent", "Robustness (pre-registered control rows with the A2 re-match): share of those matched-control incumbents defeated in 2026, pooled", "2026 results")
  num("defeated_treated_preregmatch_pooled_n", dpp$n_treated_defeated, "units", "Robustness: treated incumbents (or incumbent parties) defeated in 2026, count, pooled (same treated units as the primary set)", "2026 results")
  num("treated_scored_preregmatch_pooled_n", dpp$n_treated, "units", "Robustness: treated units scored for defeat, pooled", "2026 results")
  num("defeated_control_preregmatch_pooled_n", dpp$n_controls_defeated, "units", "Robustness: matched-control incumbents of the pre-registered rows (with the A2 re-match) defeated in 2026, count, pooled", "2026 results")
  num("controls_scored_preregmatch_pooled_n", dpp$n_controls, "units", "Robustness: matched-control units of the pre-registered rows (with the A2 re-match) scored for defeat, pooled", "2026 results")
  pre_n <- E2[party == "pooled" & split == "all"]$n_treated; if (!length(pre_n)) pre_n <- 0L
  CHART2_OWNSEAT <- as.integer(pre_n >= 20)
  num("chart2_ownseat", CHART2_OWNSEAT, "flag", "1 when the own-seat pre-trend (2022 to 2024) has 20 or more pooled treated units and chart 2 shows it; 0 when chart 2 shows the county presidential placebo", "2026 results")
  # -- named examples (frozen rule, specification section 7): the candidates in examples_rule_candidates.csv order, incumbent on the 2026 ballot --
  EXC <- fread(file.path(OUT, "examples_rule_candidates.csv"))
  if (!nrow(EXC)) EXC <- ex
  ctrl_d <- MC26[, .(controls_dshare = mean(U[match(control_unit, unit_id)]$d_share, na.rm = TRUE) * 100, controls_n_dshare = sum(!is.na(U[match(control_unit, unit_id)]$d_share))), by = treated_unit]
  EXU <- merge(EXC, U[, .(unit_id, st, base_share, out_share, d_share, defeated, inc_on_ballot, open_seat, out_winner, out_winner_party, lines_same, out_contested, held_incomplete, held_incomplete_district, contest_reporting_status)], by = "unit_id", all.x = TRUE, sort = FALSE)
  EXU <- merge(EXU, ctrl_d, by.x = "unit_id", by.y = "treated_unit", all.x = TRUE, sort = FALSE)
  EXU <- EXU[match(EXC$unit_id, unit_id)]
  for (i in seq_len(nrow(EXU))) {
    u <- EXU[i]; id <- paste0("ex_", gsub(":", "_", u$unit_id)); L <- grep("for (i in seq_len(nrow(EXU)))", script_lines, fixed = TRUE)[1]
    num(paste0(id, "_baseline_share"), round(u$base_share * 100, 4), "percent", paste0("Example ", u$unit_id, " (", u$incumbent, "): incumbent's baseline vote share"), "treatment_list.csv", line = L)
    num(paste0(id, "_share_2026"), round(u$out_share * 100, 4), "percent", paste0("Example ", u$unit_id, ": incumbent's 2026 vote share (NA when not on the ballot or the state is missing)"), "2026 results", line = L)
    num(paste0(id, "_dshare"), round(u$d_share * 100, 4), "percentage points", paste0("Example ", u$unit_id, ": change in the incumbent's vote share to 2026 (NA on changed lines, open seats or uncontested years)"), "2026 results", line = L)
    num(paste0(id, "_controls_dshare"), round(u$controls_dshare, 4), "percentage points", paste0("Example ", u$unit_id, ": mean change of its matched controls' incumbents (", u$controls_n_dshare, " controls with a change)"), "2026 results", line = L)
    num(paste0(id, "_defeated"), as.integer(u$defeated), "flag", paste0("Example ", u$unit_id, ": 1 when the incumbent (or, open seat, the incumbent party) lost in 2026, 0 when won, NA when not scored"), "2026 results", line = L)
    num(paste0(id, "_on_ballot"), as.integer(u$inc_on_ballot), "flag", paste0("Example ", u$unit_id, ": 1 when the incumbent's surname is on the 2026 ballot for the seat"), "2026 results", line = L)
    num(paste0(id, "_held_incomplete"), as.integer(u$held_incomplete), "flag", paste0("Example ", u$unit_id, ": 1 when the unit is held out of the aggregates under step 1 (its state's file reports fewer reporting units than its total); its share and defeat values above are as the file stands"), "2026 results", line = L)
  }
  # stage 2b: with few imported states, every treated unit scored on a 2026 file gets its own ids (unit_<id>_*), so the
  # writer can name a seat without recomputing anything (the twelve ex_ ids above stay as the frozen example rule)
  TUS <- merge(TU[!is.na(out_winner), .(unit_id, incumbent, party, contested_unit, base_share, out_share, d_share, defeated, inc_on_ballot, open_seat, out_winner, out_winner_party, out_contested, held_incomplete, held_incomplete_district, contest_reporting_status)], ctrl_d, by.x = "unit_id", by.y = "treated_unit", all.x = TRUE)[order(unit_id)]
  for (i in seq_len(nrow(TUS))) {
    u <- TUS[i]; id <- paste0("unit_", gsub("[^A-Za-z0-9]+", "_", u$unit_id)); L <- grep("for (i in seq_len(nrow(TUS)))", script_lines, fixed = TRUE)[1]
    num(paste0(id, "_baseline_share"), round(u$base_share * 100, 4), "percent", paste0("Treated seat ", u$unit_id, " (", u$incumbent, ", ", u$party, ", ", u$contested_unit, "): incumbent's baseline vote share (NA when the baseline is uncontested or from a roster)"), "treatment_list.csv", line = L)
    num(paste0(id, "_share_2026"), round(u$out_share * 100, 4), "percent", paste0("Treated seat ", u$unit_id, ": incumbent's 2026 vote share (NA when not on the ballot); 2026 winner ", u$out_winner, " (", u$out_winner_party, ")", if (isTRUE(u$open_seat)) "; open seat, scored by the incumbent party" else "", if (!isTRUE(u$out_contested)) "; no major-party opponent in 2026" else ""), "2026 results", line = L)
    num(paste0(id, "_dshare"), round(u$d_share * 100, 4), "percentage points", paste0("Treated seat ", u$unit_id, ": change in the incumbent's vote share to 2026 (NA on changed lines, open seats or uncontested years)"), "2026 results", line = L)
    num(paste0(id, "_controls_dshare"), round(u$controls_dshare, 4), "percentage points", paste0("Treated seat ", u$unit_id, ": mean change of its matched controls' incumbents (", fcoalesce(u$controls_n_dshare, 0L), " controls with a change; NA when none)"), "2026 results", line = L)
    num(paste0(id, "_defeated"), as.integer(u$defeated), "flag", paste0("Treated seat ", u$unit_id, ": 1 when the incumbent (or, open seat, the incumbent party) lost in 2026, 0 when won"), "2026 results", line = L)
    num(paste0(id, "_on_ballot"), as.integer(u$inc_on_ballot), "flag", paste0("Treated seat ", u$unit_id, ": 1 when the incumbent's surname is on the 2026 ballot for the seat"), "2026 results", line = L)
    num(paste0(id, "_held_incomplete"), as.integer(u$held_incomplete), "flag", paste0("Treated seat ", u$unit_id, ": 1 when held out of the pairs and the defeat rates under step 1 (state file or feed incomplete; its values above are as the file stands; own contest: ", fcoalesce(u$contest_reporting_status, "no status"), ")"), "2026 results", line = L)
  }
  cat("Treated units with a 2026 outcome read, with their controls' mean change (held_incomplete marks the step 1 hold-out):\n"); print(TUS[, .(unit_id, incumbent, party, contested_unit, base_share = round(base_share, 3), out_share = round(out_share, 3), d_share = round(d_share * 100, 2), controls_dshare = round(controls_dshare, 2), controls_n_dshare, defeated, open_seat, held_incomplete, held_incomplete_district, out_winner, out_winner_party)], nrows = 200)
  # the matched controls scored on a 2026 file (for the record of which control changed or lost)
  CUS <- U[unit_id %in% MC26[treated_unit %in% TUS$unit_id]$control_unit & !is.na(out_winner), .(unit_id, incumbent, party, base_share = round(base_share, 3), out_share = round(out_share, 3), d_share = round(d_share * 100, 2), defeated, open_seat, out_contested, held_incomplete, held_incomplete_district, out_winner, out_winner_party)][order(unit_id)]
  cat("Matched controls with a 2026 outcome read (held_incomplete marks the step 1 hold-out):\n"); print(CUS, nrows = 300)
  EXS <- EXU[inc_on_ballot == TRUE, head(.SD, 3), by = contested_unit][, .(contested_unit, unit_id, incumbent, party, projects, max_it_mw, baseline_share = round(base_share * 100, 2), share_2026 = round(out_share * 100, 2), dshare = round(d_share * 100, 2), controls_dshare = round(controls_dshare, 2), defeated, lines_same, out_contested, held_incomplete, held_incomplete_district, contest_reporting_status)]
  fwrite(EXS, file.path(OUT, "examples_selected.csv")); cat("Named examples selected (frozen rule, incumbent on the ballot):\n"); print(EXS)
  num("examples_selected_contested_n", nrow(EXS[contested_unit == "contested"]), "units", "Contested named examples selected by the frozen rule (largest sites, incumbent on the 2026 ballot)", "examples_selected.csv")
  num("examples_selected_quiet_n", nrow(EXS[contested_unit == "quiet"]), "units", "Quiet named examples selected by the frozen rule", "examples_selected.csv")
  # -- side files --
  fwrite(rbind(E1, E2, E3, E1B, E1P, E1D, fill = TRUE), file.path(OUT, "estimates_2026.csv")); fwrite(rbind(DR[, `:=`(samelines = FALSE, control_set = "primary (corrected rule)")], DRS[, `:=`(samelines = TRUE, control_set = "primary (corrected rule)")], DRP[, `:=`(samelines = FALSE, control_set = "robustness (ca9e4b1 + A2)")], DRD[, `:=`(samelines = FALSE, control_set = "DIAGNOSTIC own-contest hold-out (primary controls), not primary")]), file.path(OUT, "defeats_2026.csv"))
  U[, control_set := fifelse(unit_id %in% MC26$control_unit & unit_id %in% MCP$control_unit, "primary and robustness", fifelse(unit_id %in% MC26$control_unit, "primary", fifelse(unit_id %in% MCP$control_unit, "robustness", "")))]
  fwrite(U[treated == TRUE | unit_id %in% c(MC26$control_unit, MCP$control_unit), .(unit_id, st, treated, treat_flag, control_set, contested_unit, party, incumbent, incumbent_source, baseline_complete, base_share, base_contested, lines_same, out_winner, out_winner_party, out_contested, out_share, inc_on_ballot, open_seat, defeated, d_share, d_pre, d_pres, held_incomplete, held_incomplete_district, contest_units_reporting, contest_units_total, contest_reporting_status, state_units_reporting, state_units_total, sites, projects)], file.path(OUT, "units_2026_scored.csv"))
  # -- charts (item 6): 2026 labels; the banner in the code test --
  banner <- if (TEST_MODE) "CODE TEST: 2024 RESULTS FED THROUGH THE 2026 PATH, NOT A FINDING" else NULL
  yr <- if (TEST_MODE) "2024 (code test)" else "2026"
  src26 <- paste0("Source: official ", yr, " results files (state election offices", if (TEST_MODE) ", MEDSL 2024 as the test input" else "", "); MEDSL 2022 and 2024 precinct returns (CC0);\nHouse Clerk 2024 statistics; Epoch AI data centers (CC BY); VEST 2020 and MEDSL 2016 presidential returns; author's matching")
  cells1 <- rbind(E1[party == "pooled" & split %in% c("all","contested","quiet")][, cell := cell_label(party, split)],
                  E1[party != "pooled" & split == "all"][, cell := cell_label(party, split)],
                  E1B[party == "pooled" & split == "all"][, cell := "Both parties, all, without B rows"], fill = TRUE)
  p1 <- E1[party == "pooled" & split == "all"]
  t1 <- takeaway_title(p1$estimate_pct, p1$ci90_low, p1$ci90_high, p1$n_treated, year = yr)
  if (TEST_MODE) t1 <- paste0("CODE TEST: ", t1)
  plot_cells(cells1, t1, paste0("Change in the incumbent's vote share to ", yr, ", treated minus matched controls\n(points; 90% intervals only where at least 20 treated units; n on every point)"),
             file.path(OUT, "chart_1.png"), "Treated minus controls (percentage points)", src26, cells = unique(cells1$cell), banner = banner)
  if (CHART2_OWNSEAT == 1) {
    cells2 <- rbind(E2[party == "pooled" & split %in% c("all","contested","quiet")], E2[party != "pooled" & split == "all"], fill = TRUE)[, cell := cell_label(party, split)]
    p2 <- E2[party == "pooled" & split == "all"]
    t2 <- paste0("The two elections before the data center: treated seats\n", if (abs(p2$estimate_pct) <= 1) "moved like their matched controls (2022 to 2024)" else sprintf("drifted %+.1f points against their controls (2022 to 2024)", p2$estimate_pct))
    plot_cells(cells2, if (TEST_MODE) paste0("CODE TEST: ", t2) else t2, "Own-seat change in the incumbent's vote share 2022 to 2024, treated minus matched controls\n(two-year seats on unchanged lines; points; 90% intervals at 20 or more units)", file.path(OUT, "chart_2.png"), "Treated minus controls (percentage points)", src26, cells = unique(cells2$cell), banner = banner)
  } else {
    cells2 <- rbind(E3[party == "pooled" & split %in% c("all","contested","quiet")], E3[party != "pooled" & split == "all"], fill = TRUE)[, cell := cell_label(party, split)]
    p2 <- E3[party == "pooled" & split == "all"]
    t2 <- paste0("The two elections before the data center: treated counties\n", if (!length(p2$estimate_pct) || is.na(p2$estimate_pct)) "have no placebo value" else if (abs(p2$estimate_pct) <= 1) "swung like their matched controls" else sprintf("swung %+.1f points against their matched controls", p2$estimate_pct))
    plot_cells(cells2, if (TEST_MODE) paste0("CODE TEST: ", t2) else t2, "Change in the Republican two-party presidential share before the window (2020 to 2024 for two-year\nseats, 2016 to 2020 for four-year seats), treated county minus matched-control counties", file.path(OUT, "chart_2.png"), "Treated minus controls (percentage points)", src26, cells = unique(cells2$cell), banner = banner)
  }
  t3 <- defeats_title(DR, yr, dshare_n = p1$n_treated)   # W22: counts only while the run is descriptive (pooled vote-share cell under 20) or every defeat cell is under 20
  plot_defeats(DR, if (TEST_MODE) paste0("CODE TEST: ", t3) else t3, "Share of incumbents (incumbent party for open seats) who lost, by party; each bar: defeated of scored (percent)", file.path(OUT, "chart_3.png"), src26, banner = banner)
  # ===============================================================================================================
  # 11c. Revise round 4 (2026-11-10; substack/post/analysis_requests.md R13 c): the IMPORT CHECK. For every treated seat in
  #      a pair under the primary rule and every one of its primary controls with a vote-share change, each candidate's
  #      2026 votes as scored (the canonical rows the converters produced, after the fusion and pseudo-candidate steps of
  #      score_outcome) are compared with the raw official file by a route that uses none of the converters of section 8:
  #      NC: the precinct file's four vote-mode columns summed (the converter sums Total Votes); GA: the data feed
  #      (the converter reads the Total Votes workbook); VA: the precinct-level Election Results CSV report summed (the
  #      converter reads the data feed); OH and AL: the workbook's cells searched and the county rows summed; TX: the
  #      base64 sections decoded and searched as text; MN, NM, IA, SC: the raw lines searched. A candidate row matches when
  #      the raw file holds exactly the scored vote count for that surname. A check only: it changes no number.
  # ===============================================================================================================
  # D40 (review_analysis_v15.md section 7; round 14): an independent route for Arizona's Media Export, and one for Michigan's file.
  # Arizona: the converter reads the statewide items (results.ballotItems); this route sums the fifteen county items
  # (localResults[].ballotItems[].ballotOptions[].voteCount) by contest name and candidate name. Michigan: the raw lines are read
  # with read.delim, the contest is the office description's own words (the converter keys on the office and district codes), a
  # declared write-in line is marked so the converse check reads it as a pseudo-candidate line.
  r14_off <- function(cn) { u <- toupper(gsub("\\s+", " ", cn)); us <- grepl("^U\\. ?S\\.|UNITED STATES|CONGRESS", u); fifelse(grepl("UNEXPIRED|SPECIAL|PARTIAL", u), NA_character_, fifelse(us & grepl("REPRESENTATIVE", u) & !grepl("SENAT", u), "US HOUSE", fifelse(!us & grepl("STATE SENATOR", u), "STATE SENATE", fifelse(!us & grepl("STATE REPRESENTATIVE|REPRESENTATIVE IN STATE LEGISLATURE", u), "STATE HOUSE", NA_character_)))) }
  r14_dd <- function(cn) { u <- toupper(cn); suppressWarnings(as.integer(fcoalesce(str_match(u, "DISTRICT NO\\. ?0*([0-9]+)")[, 2], str_match(u, "^0*([0-9]+)(?:ST|ND|RD|TH) DISTRICT")[, 2]))) }
  r14_nn <- function(x) { x <- iconv(as.character(x), "UTF-8", "ASCII//TRANSLIT", sub = ""); x <- toupper(x); x <- gsub("[-']", "", x); trimws(gsub("[^A-Z0-9]+", " ", x)) }
  r14_az_county_sum <- function(fs) { f <- fs[grepl("\\.json$", fs) & file.exists(fs)][1]; if (is.na(f)) return(NULL); j <- fromJSON(f, simplifyVector = FALSE)
    R <- rbindlist(lapply(j$localResults, function(cy) rbindlist(lapply(cy$ballotItems, function(it) { o <- it$ballotOptions; if (!length(o)) return(NULL); data.table(county = as.character(cy$name), cn = as.character(it$name), name = vapply(o, function(z) as.character(z$name), ""), votes = vapply(o, function(z) as.numeric(if (is.null(z$voteCount)) NA else z$voteCount), 0)) }))))
    R <- R[, .(votes = sum(votes, na.rm = TRUE), counties = uniqueN(county)), by = .(cn, name)]; R[, `:=`(off = r14_off(cn), dd = r14_dd(cn), nn = r14_nn(name))]; R[] }
  r14_mi_raw <- function(fs) { f <- fs[grepl("\\.txt$", fs) & file.exists(fs)][1]; if (is.na(f)) return(NULL)
    d <- read.delim(f, skip = 1, sep = "\t", quote = "", header = TRUE, check.names = FALSE, stringsAsFactors = FALSE, colClasses = "character", fill = TRUE); d <- d[grepl("^[0-9]{4}-", d[[1]]), ]
    R <- data.table(cn = d[[7]], name = paste0(trimws(d[[12]]), " ", trimws(d[[11]]), ifelse(d[[16]] %in% "Y", " (WRITE-IN)", "")), votes = suppressWarnings(as.numeric(d[[15]])), wi = d[[16]] %in% "Y")
    R <- R[, .(votes = sum(votes, na.rm = TRUE)), by = .(cn, name, wi)]; R[, `:=`(off = r14_off(cn), dd = r14_dd(cn), nn = r14_nn(name))]; R[wi == TRUE, nn := paste("WRITEIN", nn)]; R[] }
  if (!TEST_MODE) {
    cat("\n==== R13 (c): import check, scored candidate votes against the raw official files (routes independent of the converters) ====\n")
    ic_has <- U_eff[!is.na(d_share)]$unit_id
    ic_tr <- intersect(U_eff[treated == TRUE & !is.na(d_share)]$unit_id, MC26[control_unit %in% ic_has]$treated_unit)
    ic_ct <- unique(MC26[treated_unit %in% ic_tr & control_unit %in% ic_has]$control_unit)
    IC_U <- U_eff[unit_id %in% c(ic_tr, ic_ct), .(unit_id, st, office, dist, treated)]
    ic_canon <- copy(res26)[, votes := fcoalesce(as.numeric(votes), 0)][, candidate := clean_name(candidate)][!grepl(PSEUDO_RE, toupper(candidate)), .(st, office, dist, candidate, party, votes)]
    ic_canon[, party := fifelse(party %in% c("DEMOCRAT","REPUBLICAN"), party, "OTHER")]
    IC <- merge(IC_U, collapse_fusion(ic_canon), by = c("st", "office", "dist"))
    IC[, surname := last_name(candidate)]
    ic_norm <- function(x) { x <- iconv(x, "UTF-8", "ASCII//TRANSLIT", sub = ""); x <- toupper(x); x <- gsub("[-']", "", x); gsub("[^A-Z0-9]+", " ", x) }
    ic_v <- function(v) sprintf("%.0f", v)
    ic_path <- function(st_) { p <- ST26[state == st_]$path; if (!length(p) || is.na(p)) character() else trimws(strsplit(p, ";", fixed = TRUE)[[1]]) }
    ic_lines <- function(files) unlist(lapply(files, function(f) if (!file.exists(f)) character() else if (grepl("\\.zip$", f, ignore.case = TRUE)) { nm <- unzip(f, list = TRUE)$Name; nm <- nm[grepl("\\.(csv|txt)$", nm, ignore.case = TRUE)]; unlist(lapply(nm, function(n) { con <- unz(f, n); on.exit(close(con)); readLines(con, warn = FALSE, encoding = "latin1") })) } else readLines(f, warn = FALSE, encoding = "latin1")))
    ic_line_check <- function(lines, s, v) { if (!length(lines)) return(NA); h <- lines[grepl(paste0("\\b", s, "\\b"), ic_norm(lines))]; length(h) > 0 && any(grepl(paste0("(^|[;,\"\t])", ic_v(v), "($|[;,\"\t])"), h)) }
    ic_text_check <- function(txt, s, v) {   # the vote count as a JSON number within 2,000 characters after (or 400 before) the surname
      if (!nzchar(txt)) return(NA)
      pos <- gregexpr(paste0("\\b", s, "\\b"), txt)[[1]]; if (pos[1] < 0) return(FALSE)
      for (p in pos) { w <- substr(txt, max(1, p - 400), p + 2000); if (grepl(paste0(":\\s*\"?", ic_v(v), "\"?\\s*[,}\\]]"), w, perl = TRUE)) return(TRUE) }
      FALSE
    }
    ic_xlsx <- function(f) { if (!file.exists(f)) return(NULL); lapply(readxl::excel_sheets(f), function(sh) { M <- as.matrix(suppressMessages(readxl::read_excel(f, sheet = sh, col_names = FALSE, col_types = "text"))); list(M = M, N = suppressWarnings(matrix(as.numeric(gsub(",", "", M)), nrow(M))), U = matrix(ic_norm(M), nrow(M))) }) }
    ic_xlsx_check <- function(sheets, s, v) {
      if (is.null(sheets)) return(NA_character_)
      for (S in sheets) { hit <- which(matrix(grepl(paste0("\\b", s, "\\b"), S$U) & nchar(S$U) <= 80, nrow(S$U)), arr.ind = TRUE); if (!nrow(hit)) next
        for (c_ in unique(hit[, "col"])) { r0 <- min(hit[hit[, "col"] == c_, "row"]); col <- S$N[seq_len(nrow(S$N)) > r0, c_]; col <- col[!is.na(col)]
          if (length(col) && (isTRUE(all.equal(sum(col[col != v]), v)) || isTRUE(all.equal(sum(col), 2 * v)))) return("county rows of the candidate's column sum to the scored votes")
          if (v %in% col) return("the candidate's column holds the scored votes (total row)") }
        rows <- unique(hit[, "row"]); for (j in seq_len(ncol(S$N))) { x <- S$N[rows, j]; x <- x[!is.na(x)]; if (length(x) > 1 && isTRUE(all.equal(sum(x), v))) return("rows naming the candidate sum to the scored votes") }
        if (any(S$N[rows, , drop = FALSE] == v, na.rm = TRUE)) return("a row naming the candidate holds the scored votes") }
      NA_character_
    }
    IC[, `:=`(raw_match = NA, route = NA_character_, alt_count = NA_real_)]
    for (st_ in unique(IC$st)) {
      ii <- which(IC$st == st_); res_ <- rep(NA, length(ii)); route_ <- NA_character_
      if (st_ == "NC") { z <- file.path(CACHE, "nc_results_pct_20261103.zip"); route_ <- "NC precinct file: Election Day + Early Voting + Absentee by Mail + Provisional summed by contest and choice"
        if (file.exists(z)) { con <- unz(z, unzip(z, list = TRUE)$Name[1]); d <- read.delim(con, sep = "\t", quote = "", check.names = FALSE, stringsAsFactors = FALSE)
          d$v4 <- rowSums(sapply(d[, c("Election Day", "Early Voting", "Absentee by Mail", "Provisional")], function(x) suppressWarnings(as.numeric(x))), na.rm = TRUE); d$cn <- toupper(d[["Contest Name"]]); d$ch <- ic_norm(d[["Choice"]])
          for (k in seq_along(ii)) { r <- IC[ii[k]]; okc <- grepl(if (r$office == "STATE SENATE") "STATE SENATE" else if (r$office == "STATE HOUSE") "HOUSE OF REPRESENTATIVES" else "ZZZ", d$cn) & grepl(paste0("DISTRICT 0*", r$dist, "$"), trimws(d$cn)); res_[k] <- isTRUE(all.equal(sum(d$v4[okc & grepl(paste0("\\b", r$surname, "\\b"), d$ch)]), r$votes)) } }
      } else if (st_ == "GA") { f <- file.path(FEEDS, "ga_data.json"); route_ <- "GA data feed (ballot items with summary results), searched as text; the converter reads the Total Votes workbook"
        txt <- if (file.exists(f)) toupper(readChar(f, file.size(f), useBytes = TRUE)) else ""; txt <- gsub("[-']", "", iconv(txt, "UTF-8", "ASCII//TRANSLIT", sub = "")); for (k in seq_along(ii)) res_[k] <- ic_text_check(txt, IC$surname[ii[k]], IC$votes[ii[k]])
      } else if (st_ == "VA") { f <- VA_DATA_FILE; route_ <- "VA data feed searched as text (separate code from the converter); the precinct-level Election Results CSV report is summed beside it (alt_count): it holds numbered precincts only and sums lower than the feed's contest summary"
        txt <- if (file.exists(f)) toupper(readChar(f, file.size(f), useBytes = TRUE)) else ""; txt <- gsub("[-']", "", iconv(txt, "UTF-8", "ASCII//TRANSLIT", sub = "")); for (k in seq_along(ii)) res_[k] <- ic_text_check(txt, IC$surname[ii[k]], IC$votes[ii[k]])
        fs <- list.files(FEEDS, pattern = "^va_report_Election_Results_.*\\.csv$", full.names = TRUE)
        if (length(fs)) { d <- fread(fs[which.max(file.mtime(fs))], select = c("CandidateName", "TOTAL_VOTES", "OfficeTitle"), colClasses = "character")[grepl("House of Representatives", OfficeTitle)]; d[, `:=`(ch = ic_norm(CandidateName), dd = suppressWarnings(as.integer(gsub("\\D", "", OfficeTitle))), v = suppressWarnings(as.numeric(TOTAL_VOTES)))]
          for (k in seq_along(ii)) { r <- IC[ii[k]]; if (r$office == "US HOUSE") set(IC, ii[k], "alt_count", sum(d$v[d$dd == as.integer(r$dist) & grepl(paste0("\\b", r$surname, "\\b"), d$ch)], na.rm = TRUE)) } }
      } else if (st_ == "TX") { f <- ic_path("TX"); f <- f[grepl("\\.json$", f)][1]; route_ <- "TX ENR data file: every base64 section decoded and searched as text"
        txt <- ""; if (!is.na(f) && file.exists(f)) { j <- fromJSON(f, simplifyVector = FALSE); parts <- vapply(j, function(x) if (is.character(x) && length(x) == 1 && nchar(x) > 200) tryCatch(rawToChar(jsonlite::base64_dec(x)), error = function(e) "") else "", ""); txt <- paste(parts, collapse = " "); txt <- gsub("[-']", "", toupper(iconv(txt, "UTF-8", "ASCII//TRANSLIT", sub = ""))) }
        for (k in seq_along(ii)) res_[k] <- ic_text_check(txt, IC$surname[ii[k]], IC$votes[ii[k]])
      } else if (st_ %in% c("MN", "NM", "IA", "SC")) { L <- ic_lines(ic_path(st_)[grepl("\\.(txt|csv|zip)$", ic_path(st_), ignore.case = TRUE)]); route_ <- paste0(st_, " raw file lines: a line naming the candidate holds the scored votes as a field")
        for (k in seq_along(ii)) res_[k] <- ic_line_check(L, IC$surname[ii[k]], IC$votes[ii[k]])
      } else if (st_ == "AL") { f <- ic_path("AL"); f <- f[grepl("\\.xlsx?$", f, ignore.case = TRUE)][1]; route_ <- "AL ENR export workbook: the Votes column summed over the county rows of the contest title and candidate (read with readxl by column name)"
        if (!is.na(f) && file.exists(f)) { d <- as.data.table(suppressMessages(readxl::read_excel(f, sheet = 1, col_types = "text"))); d[, `:=`(ct = toupper(`Contest Title`), ch = ic_norm(`Candidate Name`), v = suppressWarnings(as.numeric(Votes)))]
          for (k in seq_along(ii)) { r <- IC[ii[k]]; okc <- grepl(if (r$office == "STATE SENATE") "STATE SENATOR" else if (r$office == "STATE HOUSE") "STATE REPRESENTATIVE" else "ZZZ", d$ct) & grepl(paste0("DISTRICT (NO\\. *)?0*", r$dist, "$"), trimws(d$ct)); res_[k] <- isTRUE(all.equal(sum(d$v[okc & grepl(paste0("\\b", r$surname, "\\b"), d$ch)], na.rm = TRUE), r$votes)) } }
      } else if (st_ == "OH") { f <- ic_path(st_); f <- f[grepl("\\.xlsx?$", f, ignore.case = TRUE)][1]; SH <- if (!is.na(f)) ic_xlsx(f) else NULL; route_ <- paste0(st_, " workbook cells")
        for (k in seq_along(ii)) { m <- ic_xlsx_check(SH, IC$surname[ii[k]], IC$votes[ii[k]]); res_[k] <- if (is.null(SH)) NA else !is.na(m); if (!is.na(m)) set(IC, ii[k], "route", paste0(st_, " workbook: ", m)) }
      } else if (st_ %in% c("AZ", "MI")) {   # D40 (round 14): Arizona's county items summed; Michigan's raw lines read by separate code
        R_ <- tryCatch(if (st_ == "AZ") r14_az_county_sum(ic_path("AZ")) else r14_mi_raw(ic_path("MI")), error = function(e) NULL)
        route_ <- if (st_ == "AZ") "AZ Media Export: the county items (localResults) summed by contest and candidate; the converter reads the statewide items (results.ballotItems)" else "MI vote history file: the raw lines read with read.delim and the county rows summed by the office description's own words and the candidate; the converter keys on the office and district codes"
        if (!is.null(R_) && nrow(R_)) for (k in seq_along(ii)) { r <- IC[ii[k]]; h <- R_[!is.na(off) & off == r$office & !is.na(dd) & dd == as.integer(r$dist) & grepl(paste0("\\b", r$surname, "\\b"), nn)]; res_[k] <- nrow(h) > 0 && isTRUE(all.equal(sum(h$votes), r$votes)) }
      } else route_ <- "no independent route written for this state's file"
      set(IC, ii, "raw_match", res_); set(IC, ii[is.na(IC$route[ii])], "route", route_)
    }
    setorder(IC, st, office, dist, -votes)
    fwrite(IC[, .(unit_id, treated, st, office, dist, candidate, party, votes_scored = votes, surname, raw_match, route, alt_count)], file.path(OUT, "import_check_2026.csv"))
    ic_va <- IC[st == "VA" & !is.na(alt_count)]
    if (nrow(ic_va)) { cat("Virginia: scored votes (data feed) against the precinct-level CSV report summed:\n"); print(ic_va[, .(unit_id, candidate, votes, alt_count, short = votes - alt_count, short_pct = round(100 * (votes - alt_count) / votes, 2))])
      num("import_check_va_csv_rows_n", nrow(ic_va), "candidates", "Import check (R13 c), Virginia: candidate rows of the compared US House seats also summed from the precinct-level Election Results CSV report (the report the election feed lists; numbered precincts only)", "D27")
      num("import_check_va_csv_lower_n", sum(ic_va$alt_count < ic_va$votes), "candidates", "Import check (R13 c), Virginia: of those, rows whose precinct-level CSV sum is lower than the data feed's contest summary (the scored count)", "D27")
      num("import_check_va_csv_shortfall_max_pct", max(100 * (ic_va$votes - ic_va$alt_count) / ic_va$votes), "percent", "Import check (R13 c), Virginia: the largest shortfall of the precinct-level CSV sum below the data feed's contest summary, in percent of the feed's count, over the compared candidate rows", "D27")
      num("import_check_va10_csv_shortfall_max_pct", if (nrow(ic_va[unit_id == "VA:ushouse:10"])) ic_va[unit_id == "VA:ushouse:10", max(100 * (votes - alt_count) / votes)] else NA_real_, "percent", "Import check (R13 c), Virginia: the same shortfall over the candidates of the treated seat VA-10", "D27") }
    ic_seat <- IC[, .(checked = all(!is.na(raw_match)), ok = all(raw_match %in% TRUE)), by = .(unit_id, treated)]
    cat("Import check: seats", nrow(ic_seat), "(treated", sum(ic_seat$treated), ", controls", sum(!ic_seat$treated), ") | candidate rows", nrow(IC), "| matched", sum(IC$raw_match %in% TRUE), "| mismatched", sum(IC$raw_match %in% FALSE), "| not checked", sum(is.na(IC$raw_match)), "\n")
    if (any(!(IC$raw_match %in% TRUE))) { cat("Import check rows NOT matched:\n"); print(IC[!(raw_match %in% TRUE), .(unit_id, candidate, party, votes, surname, raw_match, route)], nrows = 200) }
    print(IC[, .(rows = .N, matched = sum(raw_match %in% TRUE)), by = .(st, route = substr(route, 1, 90))], nrows = 100)
    num("import_check_seats_n", nrow(ic_seat), "seats", "Import check (R13 c): seats whose scored 2026 candidate votes were compared with the raw official file by a route independent of the converters (every treated seat in a pair under the primary rule and every one of its primary controls with a vote-share change)", "2026 results")
    num("import_check_treated_seats_n", sum(ic_seat$treated), "seats", "Import check (R13 c): treated seats compared (the seats in a pair under the primary rule)", "2026 results")
    num("import_check_control_seats_n", sum(!ic_seat$treated), "seats", "Import check (R13 c): control seats compared (primary controls with a vote-share change of the treated seats in a pair; a control that serves two treated seats counts once)", "2026 results")
    num("import_check_candidate_rows_n", nrow(IC), "candidates", "Import check (R13 c): candidate rows compared (every candidate of the compared seats after the fusion and pseudo-candidate steps)", "2026 results")
    num("import_check_matched_n", sum(IC$raw_match %in% TRUE), "candidates", "Import check (R13 c): candidate rows whose scored votes equal the raw official file's count by the independent route", "2026 results")
    num("import_check_mismatches_n", sum(IC$raw_match %in% FALSE), "candidates", "Import check (R13 c): candidate rows whose scored votes were NOT found in the raw official file by the independent route (listed in output/import_check_2026.csv)", "2026 results")
    num("import_check_not_checked_n", sum(is.na(IC$raw_match)), "candidates", "Import check (R13 c): candidate rows of states for which no independent route is written or whose raw file was absent", "2026 results")
    num("import_check_seats_all_matched_n", sum(ic_seat$ok), "seats", "Import check (R13 c): compared seats in which every candidate row matched", "2026 results")
  }
  # ===============================================================================================================
  # 11c-2. Revise round 5 (2026-11-10; substack/post/analysis_requests.md R17 a; ruling W43, deferred fix D6): the import
  #      check KEYED BY CONTEST, for every seat of the defeat rates (the treated units and the primary controls with a
  #      defeat outcome under the primary rule) and not only the seats of the pairs. For each state the raw official
  #      file is read again by code that shares nothing with the converters of section 8, into records (contest name,
  #      candidate name, votes): NC the precinct file's four vote-mode columns summed by contest and choice; AL the
  #      workbook's Votes column summed by contest title and candidate; GA and VA the data feed's ballot items and their
  #      ballot options (GA's converter reads the Total Votes workbook, so this is a second file; VA's converter reads
  #      the same feed, so this is separate code over the same file); TX the OfficeSummary section (the converter reads
  #      the race sections); MN the media files' fields 5, 8 and 14; NM the CSV's RaceName, AreaNum, CandidateName and
  #      CandidateVotes; IA and SC the Clarity summary.csv's contest, choice and total votes; OH the General Assembly
  #      sheet's contest row, candidate row and Total row; TN the page's bar labels under each race title (the converter
  #      reads the data-candidates attribute). A seat's raw contest is the one whose NAME gives the seat's office and
  #      district (county boards: the contest name itself); a candidate row matches when the votes of the raw records of
  #      THAT contest whose name holds the candidate's surname sum to the scored votes. Contests for an unexpired term or
  #      a special election are left out, as rule A4 leaves them out. A check only: it changes no number.
  # ===============================================================================================================
  if (!TEST_MODE) {
    cat("\n==== R17 (a): import check keyed by contest, every seat of the defeat rates ====\n")
    kc_norm <- function(x) { x <- iconv(as.character(x), "UTF-8", "ASCII//TRANSLIT", sub = ""); x <- toupper(x); x <- gsub("[-']", "", x); trimws(gsub("[^A-Z0-9]+", " ", x)) }
    kc_office <- function(cn) { u <- toupper(gsub("\\s+", " ", cn)); us <- grepl("^U\\. ?S\\.|UNITED STATES|^US |CONGRESS|^MEMBER, HOUSE OF REPRESENTATIVES", u); sen <- grepl("SENAT", u); hou <- grepl("REPRESENTATIVE|HOUSE", u)
      fifelse(grepl("UNEXPIRED|SPECIAL|VACANC", u), NA_character_, fifelse(us & hou & !sen, "US HOUSE", fifelse(!us & sen, "STATE SENATE", fifelse(!us & hou, "STATE HOUSE", NA_character_)))) }
    kc_dist <- function(cn) { u <- toupper(gsub("\\s+", " ", sub("\\(VOTE FOR.*$", "", cn, ignore.case = TRUE))); d <- str_match(u, "DISTRICT,?\\s*(?:NO\\.?\\s*)?0*([0-9]+)")[, 2]; d2 <- str_match(u, "\\b0*([0-9]+)(?:ST|ND|RD|TH)\\s+(?:CONGRESSIONAL\\s+)?DISTRICT")[, 2]; suppressWarnings(as.integer(fcoalesce(d, d2))) }
    kc_num <- function(x) suppressWarnings(as.numeric(gsub("[^0-9.]", "", as.character(x))))
    kc_path <- function(st_) { p <- ST26[state == st_]$path; if (!length(p) || is.na(p)) character() else trimws(strsplit(p, ";", fixed = TRUE)[[1]]) }
    kc_ev <- function(f) { j <- fromJSON(f, simplifyVector = FALSE); en <- function(x) { for (t in x) if (identical(t$languageId, "en")) return(t$text); if (length(x)) x[[1]]$text else NA_character_ }
      rbindlist(lapply(j$ballotItems, function(b) { o <- b$summaryResults$ballotOptions; if (!length(o)) return(NULL); data.table(cn = en(b$name), name = vapply(o, function(z) en(z$name), ""), votes = vapply(o, function(z) as.numeric(if (is.null(z$voteCount)) NA else z$voteCount), 0)) })) }
    kc_clarity <- function(z) { nm <- unzip(z, list = TRUE)$Name; nm <- nm[grepl("summary\\.csv$", nm)][1]; con <- unz(z, nm); d <- read.csv(con, check.names = FALSE, stringsAsFactors = FALSE, colClasses = "character"); names(d) <- tolower(trimws(names(d))); data.table(cn = d[["contest name"]], name = d[["choice name"]], votes = kc_num(d[["total votes"]])) }
    kc_raw <- function(st_) tryCatch({
      if (st_ == "AZ") r14_az_county_sum(kc_path("AZ"))[, .(cn, name, votes)]   # D40 (round 14)
      else if (st_ == "MI") r14_mi_raw(kc_path("MI"))[, .(cn, name, votes)]   # round 14
      else if (st_ == "NC") { z <- file.path(CACHE, "nc_results_pct_20261103.zip"); con <- unz(z, unzip(z, list = TRUE)$Name[1]); d <- read.delim(con, sep = "\t", quote = "", check.names = FALSE, stringsAsFactors = FALSE)
        v4 <- rowSums(sapply(d[, c("Election Day", "Early Voting", "Absentee by Mail", "Provisional")], function(x) suppressWarnings(as.numeric(x))), na.rm = TRUE); as.data.table(list(cn = d[["Contest Name"]], name = d[["Choice"]], votes = v4))[, .(votes = sum(votes)), by = .(cn, name)]
      } else if (st_ == "AL") { f <- kc_path("AL"); f <- f[grepl("\\.xlsx?$", f, ignore.case = TRUE)][1]; d <- as.data.table(suppressMessages(readxl::read_excel(f, sheet = 1, col_types = "text"))); d[, .(votes = sum(kc_num(Votes), na.rm = TRUE)), by = .(cn = `Contest Title`, name = `Candidate Name`)]
      } else if (st_ == "GA") kc_ev(file.path(FEEDS, "ga_data.json"))
      else if (st_ == "VA") kc_ev(VA_DATA_FILE)
      else if (st_ == "TX") { f <- kc_path("TX"); f <- f[grepl("\\.json$", f)][1]; j <- fromJSON(f, simplifyVector = FALSE); os <- fromJSON(rawToChar(jsonlite::base64_dec(j$OfficeSummary)), simplifyVector = FALSE)$OS
        rbindlist(lapply(os, function(o) if (!length(o$C)) NULL else data.table(cn = o$ON, name = vapply(o$C, function(z) as.character(z$N), ""), votes = vapply(o$C, function(z) as.numeric(z$T), 0))))
      } else if (st_ == "MN") { fs <- kc_path("MN"); rbindlist(lapply(fs[file.exists(fs)], function(f) { d <- read.table(f, sep = ";", quote = "", header = FALSE, stringsAsFactors = FALSE, colClasses = "character", fill = TRUE, comment.char = "", fileEncoding = "latin1"); data.table(cn = d$V5, name = d$V8, votes = kc_num(d$V14)) }))
      } else if (st_ == "NM") { f <- kc_path("NM"); L <- readLines(f[grepl("\\.csv$", f)][1], warn = FALSE, encoding = "UTF-8"); hd <- strsplit(sub("^\\W+", "", L[1]), ",")[[1]]   # the data rows end in a comma (one field more than the header), so the header is read apart
        d <- read.csv(text = L[-1], header = FALSE, stringsAsFactors = FALSE, colClasses = "character"); ix <- function(k) d[[match(k, hd)]]; as.data.table(list(cn = paste(ix("RaceName"), ix("AreaNum")), name = ix("CandidateName"), votes = kc_num(ix("CandidateVotes"))))[, .(votes = sum(votes), n_rows = .N), by = .(cn, name)]
      } else if (st_ %in% c("IA", "SC")) { z <- kc_path(st_); kc_clarity(z[grepl("summary\\.zip$", z)][1])
      } else if (st_ == "OH") { f <- kc_path("OH"); f <- f[grepl("\\.xlsx?$", f, ignore.case = TRUE)][1]
        rbindlist(lapply(intersect(c("General Assembly", "U.S. Congress"), readxl::excel_sheets(f)), function(sh) { M <- as.matrix(suppressMessages(readxl::read_excel(f, sheet = sh, col_names = FALSE, col_types = "text", n_max = 3))); h <- M[1, ]; for (i in seq_along(h)[-1]) if (is.na(h[i])) h[i] <- h[i - 1]
          keep <- which(!is.na(M[2, ]) & seq_len(ncol(M)) > 8 & trimws(fcoalesce(M[3, 1], "")) == "Total"); data.table(cn = h[keep], name = M[2, keep], votes = kc_num(M[3, keep])) }))
      } else if (st_ == "TN") { f <- kc_path("TN"); txt <- paste(readLines(f[grepl("\\.html?$", f)][1], warn = FALSE, encoding = "UTF-8"), collapse = " "); bl <- strsplit(txt, "<h3 class=\"chart-title\">", fixed = TRUE)[[1]][-1]
        rbindlist(lapply(bl, function(b) { ttl <- sub("</h3>.*$", "", b); lab <- regmatches(b, gregexpr("<text class=\"bar-label\"[^>]*>[^<]*</text>", b))[[1]]; lab <- gsub("&amp;", "&", gsub("<[^>]*>", "", lab)); m <- str_match(lab, "^(.*?)\\s+-\\s+([0-9][0-9,]*)\\s*$"); m <- m[!is.na(m[, 1]), , drop = FALSE]; if (!nrow(m)) NULL else data.table(cn = ttl, name = m[, 2], votes = kc_num(m[, 3])) }))
      } else NULL }, error = function(e) { cat("  keyed import check,", st_, ": raw reader error:", conditionMessage(e), "\n"); NULL })
    KS <- U_eff[(treated == TRUE | unit_id %in% MC26$control_unit) & !is.na(defeated), .(unit_id, st, office, dist, treated, chamber, contest_u = if ("contest" %in% names(U_eff)) contest else NA_character_)]
    kc_canon <- copy(res26)[, votes := fcoalesce(as.numeric(votes), 0)][, candidate := clean_name(candidate)][!grepl(PSEUDO_RE, toupper(candidate))]
    kc_canon[, party := fifelse(party %in% c("DEMOCRAT","REPUBLICAN"), party, "OTHER")]
    KC <- list(); KX <- list()
    for (st_ in sort(unique(KS$st))) { R <- kc_raw(st_); ks <- KS[st == st_]
      if (is.null(R) || !nrow(R)) { cat("  keyed import check,", st_, ": no raw records read;", nrow(ks), "seats not checked\n") } else { R[, `:=`(off = kc_office(cn), dd = kc_dist(cn), nn = kc_norm(name), cnn = kc_norm(cn))] }
      for (i in seq_len(nrow(ks))) { u <- ks[i]
        cz <- if (u$chamber == "county") { x <- if ("contest" %in% names(kc_canon)) kc_canon[st == st_ & office == u$office & !is.na(contest)] else kc_canon[0]; x <- x[kc_norm(contest) == kc_norm(u$contest_u)]; x[, .(party = party[1], votes = sum(votes)), by = candidate] } else collapse_fusion(kc_canon[st == st_ & office == u$office & dist == u$dist, .(st, office, dist, candidate, party, votes)])[, .(candidate, party, votes)]
        if (!nrow(cz)) next
        rc <- if (is.null(R) || !nrow(R)) NULL else if (u$chamber == "county") R[cnn == kc_norm(u$contest_u)] else R[!is.na(off) & off == u$office & !is.na(dd) & dd == as.integer(u$dist)]
        n_con <- if (is.null(rc)) NA_integer_ else uniqueN(rc$cn)
        cz[, `:=`(unit_id = u$unit_id, treated = u$treated, st = st_, office = u$office, dist = u$dist, surname = last_name(candidate), raw_contests = n_con, raw_contest = if (is.null(rc) || !nrow(rc)) NA_character_ else paste(unique(rc$cn), collapse = " || "))]
        cz[, raw_votes := vapply(surname, function(s) if (is.null(rc) || !nrow(rc) || is.na(s)) NA_real_ else { h <- rc[grepl(paste0("\\b", s, "\\b"), nn)]; if (nrow(h)) sum(h$votes) else NA_real_ }, 0)]
        cz[, match := if (is.null(rc)) NA else (!is.na(raw_votes) & raw_votes == votes & n_con == 1L)]
        # the converse: raw records of the seat's contest that carry votes and the surname of no scored candidate (a dropped row would show here; write-in and other pseudo-candidate lines are expected)
        if (!is.null(rc) && nrow(rc)) { sn <- cz$surname[!is.na(cz$surname)]; hit <- rep(FALSE, nrow(rc)); for (s_ in sn) hit <- hit | grepl(paste0("\\b", s_, "\\b"), rc$nn); ex <- rc[!hit & !is.na(votes) & votes > 0]
          if (nrow(ex)) KX[[length(KX) + 1]] <- data.table(unit_id = u$unit_id, st = st_, raw_contest = ex$cn, raw_name = ex$name, votes = ex$votes, pseudo = grepl(PSEUDO_RE, toupper(clean_name(ex$name))) | grepl("WRITE.?IN|\\(W/?I\\)|PERSONAL CHOICE|OVER ?VOTE|UNDER ?VOTE|TOTAL|SCATTER", toupper(ex$name))) }   # "(WI)" is the Ohio workbook's own marker of a write-in candidate
        KC[[length(KC) + 1]] <- cz }
    }
    KX <- if (length(KX)) rbindlist(KX) else data.table(unit_id = character(), st = character(), raw_contest = character(), raw_name = character(), votes = numeric(), pseudo = logical())
    fwrite(KX, file.path(OUT, "import_check_keyed_unmatched_raw_2026.csv"))
    cat("Keyed import check, raw records with votes that match no scored candidate:", nrow(KX), "| of them write-in or other pseudo-candidate lines:", sum(KX$pseudo), "| other:", sum(!KX$pseudo), "\n"); if (any(!KX$pseudo)) print(KX[pseudo == FALSE], nrows = 100)
    num("import_keyed_raw_unmatched_n", nrow(KX), "records", "Import check keyed by contest (R17 a), the converse: raw records of the compared seats' contests that carry votes and the surname of no scored candidate (write-in and other pseudo-candidate lines, which the specification drops, are expected here)", "2026 results")
    num("import_keyed_raw_unmatched_not_pseudo_n", sum(!KX$pseudo), "records", "Import check keyed by contest (R17 a), the converse: of those, records that are NOT a write-in or other pseudo-candidate line, that is, a named candidate with votes in the raw contest who is missing from the scored rows (0 expected)", "2026 results")
    KC <- rbindlist(KC, fill = TRUE); setorder(KC, st, office, dist, -votes)
    kc_seat <- KC[, .(ok = all(match %in% TRUE), checked = !all(is.na(match)), n = .N, one_contest = all(raw_contests %in% 1L)), by = .(unit_id, st, treated)]
    fwrite(KC[, .(unit_id, treated, st, office, dist, candidate, party, votes_scored = votes, surname, raw_contest, raw_contests, raw_votes, match)], file.path(OUT, "import_check_keyed_2026.csv"))
    cat("Keyed import check:", nrow(kc_seat), "seats of", nrow(KS), "defeat-rate seats,", nrow(KC), "candidate rows | matched", sum(KC$match %in% TRUE), "| mismatched", sum(KC$match %in% FALSE), "| not checked", sum(is.na(KC$match)), "\n")
    print(KC[, .(seats = uniqueN(unit_id), rows = .N, matched = sum(match %in% TRUE), mismatched = sum(match %in% FALSE), not_checked = sum(is.na(match))), by = st])
    if (any(KC$match %in% FALSE)) { cat("Keyed import check, rows that did NOT match:\n"); print(KC[match %in% FALSE, .(unit_id, candidate, votes, raw_votes, raw_contests, raw_contest = substr(raw_contest, 1, 60))], nrows = 200) }
    if (nrow(KS[!unit_id %in% KC$unit_id])) { cat("Keyed import check, defeat-rate seats without a canonical candidate row (not compared):\n"); print(KS[!unit_id %in% KC$unit_id, .(unit_id)]) }
    num("import_keyed_defeat_seats_n", nrow(KS), "seats", "Import check keyed by contest (R17 a): seats of the defeat rates under the primary rule (treated units and primary controls with a defeat outcome), the set the check is run on", "2026 results")
    num("import_keyed_seats_n", nrow(kc_seat[checked == TRUE]), "seats", "Import check keyed by contest (R17 a): seats whose scored 2026 candidate votes were compared with the records of the raw official file's own contest of that office and district (separate code from the converters)", "2026 results")
    num("import_keyed_treated_seats_n", nrow(kc_seat[checked == TRUE & treated == TRUE]), "seats", "Import check keyed by contest (R17 a): treated seats compared", "2026 results")
    num("import_keyed_control_seats_n", nrow(kc_seat[checked == TRUE & treated == FALSE]), "seats", "Import check keyed by contest (R17 a): primary control seats compared", "2026 results")
    num("import_keyed_candidate_rows_n", nrow(KC[!is.na(match)]), "candidates", "Import check keyed by contest (R17 a): candidate rows compared (every candidate of the compared seats after the fusion and pseudo-candidate steps)", "2026 results")
    num("import_keyed_matched_n", sum(KC$match %in% TRUE), "candidates", "Import check keyed by contest (R17 a): candidate rows whose scored votes equal the votes of the raw file's records of that contest that carry the candidate's surname, with exactly one raw contest for the seat", "2026 results")
    num("import_keyed_mismatches_n", sum(KC$match %in% FALSE), "candidates", "Import check keyed by contest (R17 a): candidate rows that did NOT match (0 means no import error was found where this check looks; it does not prove the import)", "2026 results")
    num("import_keyed_not_checked_n", sum(is.na(KC$match)) + 0L, "candidates", "Import check keyed by contest (R17 a): candidate rows of a state whose raw file could not be read by the separate code", "2026 results")
    num("import_keyed_seats_all_matched_n", sum(kc_seat$ok), "seats", "Import check keyed by contest (R17 a): compared seats in which every candidate row matched", "2026 results")
    num("import_keyed_seats_not_one_raw_contest_n", sum(!kc_seat$one_contest & kc_seat$checked), "seats", "Import check keyed by contest (R17 a): compared seats for which the raw file holds no contest or more than one contest of that office and district (0 expected)", "2026 results")
    num("import_keyed_states_n", uniqueN(KC[!is.na(match)]$st), "states", paste0("Import check keyed by contest (R17 a): states covered: ", paste(sort(unique(KC[!is.na(match)]$st)), collapse = ", ")), "2026 results")
  }
  # ===============================================================================================================
  # 11d. Revise round 4 (2026-11-10; substack/post/analysis_requests.md R14 a): the IMPLEMENTATION AUDIT of the path from the
  #      canonical rows to units_2026_scored.csv and on to the estimates. Each check restates a rule of the frozen
  #      specification (sections 3, 4 and 6; the W20 and W25 step 1) in separate code and counts the units or values that
  #      depart from it; the pair means and the defeat counts are recomputed with a plain loop. Checks only: no number of
  #      the run is changed here. The flagged units are printed for reading; NOTES.md (revise round 4) reports them.
  # ===============================================================================================================
  if (!TEST_MODE) {
    cat("\n==== R14 (a): implementation audit (checks only) ====\n")
    au_spl <- function(x) strsplit(fcoalesce(as.character(x), ""), "|", fixed = TRUE)
    AU <- copy(U[!is.na(out_winner) & (treated == TRUE | unit_id %in% MC26$control_unit)])
    AU_CAN <- collapse_fusion(ic_canon)[, cl := last_name(candidate)]
    AU_CAN[, tot := sum(votes), by = .(st, office, dist)]
    # (1) incumbent assignment: more candidates carry the incumbent's surname than the unit has incumbents (their votes would be summed)
    AU[, n_inc := lengths(au_spl(winner_last))]
    AU[, n_hits := mapply(function(a, b) sum(b %in% a), au_spl(winner_last), au_spl(out_last))]
    au_dup <- AU[inc_on_ballot == TRUE & n_hits > n_inc]
    cat("(1) units whose 2026 contest holds more candidates with the incumbent's surname than incumbents:", nrow(au_dup), "\n"); if (nrow(au_dup)) print(au_dup[, .(unit_id, treated, incumbent, out_cands)])
    # (2) and (3): the 2026 candidate matched by surname, against the incumbent's given names and party (single-incumbent units)
    au_m <- merge(AU[inc_on_ballot == TRUE & n_inc == 1, .(unit_id, treated, st, office, dist, incumbent, party, winner_last, out_share, held_incomplete)], AU_CAN[, .(st, office, dist, cand = candidate, cand_party = party, votes, tot, cl)], by = c("st", "office", "dist"), allow.cartesian = TRUE)[cl == winner_last]
    au_tok <- function(x, drop) { w <- strsplit(norm_name(x), " ")[[1]]; w[!w %in% c(drop, "JR", "SR", "II", "III", "IV") & nchar(w) > 0] }
    au_m[, name_agrees := mapply(function(a, b, s) { x <- au_tok(a, s); y <- au_tok(b, s); !length(x) || !length(y) || any(x %in% y) || any(substr(x, 1, 3) %in% substr(y, 1, 3)) || any(nchar(x) == 1 & x %in% substr(y, 1, 1)) || any(nchar(y) == 1 & y %in% substr(x, 1, 1)) }, incumbent, cand, winner_last)]
    au_name <- au_m[name_agrees == FALSE]; au_party <- au_m[party %in% c("DEMOCRAT", "REPUBLICAN") & cand_party != party]
    cat("(2) units whose surname-matched 2026 candidate shares no given name with the incumbent (to read: a nickname, or another person):", nrow(au_name), "\n"); if (nrow(au_name)) print(au_name[, .(unit_id, treated, incumbent, cand, party, cand_party)], nrows = 200)
    cat("(3) units whose surname-matched 2026 candidate carries another party than the incumbent:", nrow(au_party), "\n"); if (nrow(au_party)) print(au_party[, .(unit_id, treated, incumbent, cand, party, cand_party)], nrows = 200)
    # (4) the vote-share definition: the incumbent's votes over all votes cast for candidates in the contest, recomputed from the canonical rows
    au_sh <- au_m[, .(share2 = sum(votes) / tot[1]), by = .(unit_id, out_share)]
    au_sh_diff <- if (nrow(au_sh)) max(abs(au_sh$share2 - au_sh$out_share), na.rm = TRUE) else NA_real_
    # (5) the vote-share change rule (specification section 4): same lines, major-party contest both years, incumbent on the ballot, complete baseline
    au_exp <- U[, fifelse(lines_same & base_contested & out_contested & inc_on_ballot, out_share - base_share, NA_real_)]
    au_d5 <- sum(xor(is.na(au_exp), is.na(U$d_share)) | (!is.na(au_exp) & !is.na(U$d_share) & abs(au_exp - U$d_share) > 1e-12))
    au_d5b <- nrow(U[!is.na(d_share) & (baseline_complete %in% FALSE | is.na(base_share))])
    # (6) open seats and defeats (specification sections 3 and 4)
    au_open <- nrow(AU[open_seat != (!inc_on_ballot)])
    AU[, exp_def := mapply(function(onb, wl, ws, p, wp) if (isTRUE(onb)) !any(wl %in% ws) else !(p %in% wp), inc_on_ballot, au_spl(winner_last), au_spl(out_winners_last), party, au_spl(out_winner_parties))]
    au_def <- nrow(AU[party %in% c("DEMOCRAT", "REPUBLICAN") & (is.na(defeated) | defeated != exp_def)]) + nrow(AU[!(party %in% c("DEMOCRAT", "REPUBLICAN")) & !is.na(defeated)])
    # (7) the step 1 flag (W20, W25): held when the state's file reports fewer units than its total
    au_held <- nrow(U[!is.na(out_winner) & is.finite(state_units_reporting) & is.finite(state_units_total) & held_incomplete != (state_units_reporting < state_units_total)]) + nrow(U[is.na(out_winner) & held_incomplete == TRUE])
    # (8) the pair means, recomputed with a loop over the treated units (specification section 6)
    au_pair <- function(keep) { tt <- U_eff[treated == TRUE & !is.na(d_share)]; tt <- tt[keep(tt)]; d <- numeric(); for (t_ in tt$unit_id) { cv <- U_eff[unit_id %in% MC26[treated_unit == t_]$control_unit & !is.na(d_share)]$d_share; if (length(cv)) d <- c(d, tt[unit_id == t_]$d_share - mean(cv)) }; c(length(d), if (length(d)) mean(d) * 100 else NA_real_) }
    au_cells <- list(pooled_all = function(x) rep(TRUE, nrow(x)), pooled_contested = function(x) x$contested_unit %in% "contested", pooled_quiet = function(x) x$contested_unit %in% "quiet", DEMOCRAT_all = function(x) x$party %in% "DEMOCRAT", REPUBLICAN_all = function(x) x$party %in% "REPUBLICAN")
    au_tab <- rbindlist(lapply(names(au_cells), function(nm) { r <- au_pair(au_cells[[nm]]); pp <- strsplit(nm, "_")[[1]]; e <- E1[party == pp[1] & split == pp[2]]; data.table(cell = nm, n_loop = r[1], est_loop = r[2], n_run = e$n_treated, est_run = e$estimate_pct) }))
    cat("(8) pair means, loop against the run:\n"); print(au_tab)
    au_pair_diff <- max(c(abs(au_tab$est_loop - au_tab$est_run), abs(au_tab$n_loop - au_tab$n_run)), na.rm = TRUE)
    # (9) the defeat counts, recomputed
    au_t <- U_eff[treated == TRUE & !is.na(defeated)]; au_c <- U_eff[unit_id %in% unique(MC26[treated_unit %in% au_t$unit_id]$control_unit) & !is.na(defeated)]
    au_dr <- DR[party == "pooled"]; au_def_diff <- sum(c(nrow(au_t) != au_dr$n_treated, sum(au_t$defeated) != au_dr$n_treated_defeated, nrow(au_c) != au_dr$n_controls, sum(au_c$defeated) != au_dr$n_controls_defeated))
    cat("(4) max |share recomputed - out_share|:", au_sh_diff, "| (5) d_share rule departures:", au_d5, "and changes on an incomplete baseline:", au_d5b, "| (6) open-seat flag departures:", au_open, ", defeat rule departures:", au_def, "| (7) step 1 flag departures:", au_held, "| (8) pair recomputation max difference:", au_pair_diff, "| (9) defeat count differences:", au_def_diff, "\n")
    num("audit_units_checked_n", nrow(AU), "units", "Audit (R14 a): units with a 2026 outcome read that the audit checked (every treated unit and every primary control, held-out states included)", "2026 results")
    num("audit_surname_duplicate_units_n", nrow(au_dup), "units", "Audit (R14 a): checked units whose 2026 contest holds more candidates with the incumbent's surname than the unit has incumbents (their votes would be summed as the incumbent's)", "2026 results")
    num("audit_incumbent_name_flags_n", nrow(au_name), "units", "Audit (R14 a): single-incumbent units on the 2026 ballot whose surname-matched candidate shares no given name or initial with the incumbent (read one by one in NOTES.md, revise round 4)", "2026 results")
    num("audit_incumbent_party_flags_n", nrow(au_party), "units", "Audit (R14 a): units whose surname-matched 2026 candidate carries another major-party label than the incumbent's party", "2026 results")
    num("audit_out_share_max_abs_diff", au_sh_diff, "share", "Audit (R14 a): largest absolute difference between the 2026 incumbent share in units_2026_scored.csv and the share recomputed from the canonical rows (incumbent's votes over all votes for candidates in the contest)", "2026 results")
    num("audit_dshare_rule_departures_n", au_d5 + au_d5b, "units", "Audit (R14 a): units whose vote-share change departs from specification section 4 (a change only on the same lines, with a major-party contest in both years, the incumbent on the ballot and a complete baseline; the change equal to the 2026 share minus the baseline share)", "2026 results")
    num("audit_open_seat_rule_departures_n", au_open, "units", "Audit (R14 a): checked units whose open-seat flag departs from the rule (contest found and the incumbent's surname absent from the 2026 ballot)", "2026 results")
    num("audit_defeat_rule_departures_n", au_def, "units", "Audit (R14 a): checked units whose defeat score departs from the rule (an incumbent on the ballot is defeated when not among the winners; an open seat when no winner belongs to the incumbent party; no score for a mixed-party two-member district)", "2026 results")
    num("audit_step1_flag_departures_n", au_held, "units", "Audit (R14 a): units whose step 1 hold-out flag departs from W20 and W25 (held exactly when the state's file reports fewer units than its total and the unit's contest was read)", "2026 results")
    num("audit_pair_recompute_max_abs_diff", au_pair_diff, "points", "Audit (R14 a): largest absolute difference between the run's pair estimates or counts (pooled, contested, quiet, Democratic, Republican) and a recomputation with a plain loop over the treated units", "2026 results")
    num("audit_defeat_recompute_differences_n", au_def_diff, "counts", "Audit (R14 a): how many of the four pooled defeat counts (treated scored, treated defeated, controls scored, controls defeated) differ from a separate recomputation", "2026 results")
  }
  # ===============================================================================================================
  # 11b. Revise round 3 (2026-11-07; substack/post/analysis_requests.md R12): EXPLORATORY covariate-adjusted versions of
  #      the primary estimates. Asked for after the count was seen; not pre-registered; never a replacement for the
  #      primary line above, never a change to a frozen reading; reported in full whatever it shows. The specification
  #      (covariates, samples, models, errors, fitting rules, versions) was written into NOTES.md (revise round 3,
  #      section B) before any estimate was computed; this block implements it and adds nothing. Covariates come from the
  #      ACS 2020-2024 5-year table-based summary files (D56, keyless official downloads, cache only), read column-selected
  #      and filtered to the summary levels 040, 050, 500, 610 and 620. Outputs: output/covariates_2026.csv,
  #      output/exploratory_covariates_2026.csv, output/exploratory_covariates_balance_2026.csv, the expl_ ids of
  #      numbers.csv (every description starts "EXPLORATORY"), and substack/data/open/acs2024_5yr_seat_covariates.csv
  #      (the derived per-seat covariate file, public domain, under 5 MB). No chart.
  # ===============================================================================================================
  if (!TEST_MODE) {
    cat("\n==== R12 (EXPLORATORY, not pre-registered): covariate-adjusted versions of the primary estimates ====\n")
    acs_dir <- file.path(CACHE, "acs2024_5yr")
    acs_tabs <- c("b15003", "b19013", "b03002", "b01002", "b23025", "b01003")
    acs_ok <- all(file.exists(file.path(acs_dir, c(sprintf("acsdt5y2024-%s.dat", acs_tabs), "Geos20245YR.txt"))))
    num("expl_acs_files_present", as.integer(acs_ok), "flag", "EXPLORATORY (R12): 1 when the six ACS 2020-2024 5-year table files and the geography file (D56) are on disk; 0 when R12 could not run", "D56")
    if (acs_ok) {
      # -- the geography file, column-selected; only the summary levels needed, in the 19 states --
      G <- fread(file.path(acs_dir, "Geos20245YR.txt"), sep = "|", quote = "", select = c("STUSAB","SUMLEVEL","COMPONENT","STATE","COUNTY","CDCURR","SLDU","SLDL","GEO_ID","NAME"), colClasses = "character", encoding = "UTF-8", showProgress = FALSE)
      G <- G[SUMLEVEL %in% c("040","050","500","610","620") & COMPONENT == "00" & STATE %in% states$fips]
      G[, st := toupper(STUSAB)]
      cat("ACS geography rows kept (19 states; levels 040, 050, 500, 610, 620):", nrow(G), "\n"); print(G[, .N, by = SUMLEVEL])
      cat("ACS state legislative district names, a sample (the vintage of the lines is in the name):\n"); print(G[SUMLEVEL %in% c("610","620"), .(st, SUMLEVEL, GEO_ID, NAME)][c(1, 50, 200, 400)])
      acs_num <- function(x) { v <- suppressWarnings(as.numeric(gsub("[^0-9.eE+-]", "", as.character(x)))); v[!is.finite(v) | v < 0] <- NA_real_; v }   # the file's negative codes (-666666666, -555555555, -222222222) mean no estimate
      read_acs <- function(tb, cols) { d <- fread(file.path(acs_dir, sprintf("acsdt5y2024-%s.dat", tb)), sep = "|", quote = "", select = c("GEO_ID", cols), colClasses = "character", showProgress = FALSE); d <- d[GEO_ID %in% G$GEO_ID]; for (cn in cols) set(d, j = cn, value = acs_num(d[[cn]])); d }
      A1 <- read_acs("b15003", c("B15003_E001","B15003_E022","B15003_E023","B15003_E024","B15003_E025"))[, .(GEO_ID, ba_share = (B15003_E022 + B15003_E023 + B15003_E024 + B15003_E025) / B15003_E001)]
      A2 <- read_acs("b19013", "B19013_E001")[, .(GEO_ID, log_income = log(B19013_E001))]
      A3 <- read_acs("b03002", c("B03002_E001","B03002_E003"))[, .(GEO_ID, nhw_share = B03002_E003 / B03002_E001)]
      A4 <- read_acs("b01002", "B01002_E001")[, .(GEO_ID, median_age = B01002_E001)]
      A5 <- read_acs("b23025", c("B23025_E003","B23025_E005"))[, .(GEO_ID, unemp_rate = B23025_E005 / B23025_E003)]
      A6 <- read_acs("b01003", "B01003_E001")[, .(GEO_ID, population = B01003_E001)]
      ACS <- Reduce(function(a, b) merge(a, b, by = "GEO_ID", all = TRUE), list(A1, A2, A3, A4, A5, A6))
      ACS <- merge(G[, .(GEO_ID, st, SUMLEVEL, STATE, COUNTY, CDCURR, SLDU, SLDL, acs_name = NAME)], ACS, by = "GEO_ID")
      ACS[, chamber := c("040" = "state", "050" = "county", "500" = "ushouse", "610" = "upper", "620" = "lower")[SUMLEVEL]]
      ACS[, dist := fifelse(chamber == "ushouse", dist_int(CDCURR), fifelse(chamber == "upper", dist_int(SLDU), fifelse(chamber == "lower", dist_int(SLDL), NA_integer_)))]
      ACS[, county_fips := fifelse(chamber == "county", paste0(STATE, COUNTY), NA_character_)]
      ACS_ST <- ACS[chamber == "state", .(st, ba_share_state = ba_share, log_income_state = log_income)]
      cat("ACS covariate rows by level:\n"); print(ACS[, .(rows = .N, with_all = sum(!is.na(ba_share) & !is.na(log_income) & !is.na(nhw_share) & !is.na(median_age) & !is.na(unemp_rate) & !is.na(population))), by = chamber])
      rm(A1, A2, A3, A4, A5, A6); gc(verbose = FALSE)
      # -- geography check: four-year senates are assigned to the 2022 TIGER lines; the ACS districts are the 2024 vintage --
      geo_diff <- list()
      for (s in states$st) { if (senate_term[s] != 4) next; f22 <- file.path(CACHE, sprintf("tl_2022_%s_sldu.zip", fips_of[s])); f24 <- file.path(CACHE, sprintf("tl_2024_%s_sldu.zip", fips_of[s])); if (!file.exists(f22) || !file.exists(f24)) next
        a <- as.data.table(st_drop_geometry(read_tiger(f22)))[, .(dist = dist_int(SLDUST), aland22 = as.numeric(ALAND))]; b <- as.data.table(st_drop_geometry(read_tiger(f24)))[, .(dist = dist_int(SLDUST), aland24 = as.numeric(ALAND))]
        m <- merge(a, b, by = "dist", all = TRUE); differs <- nrow(a) != nrow(b) || any(is.na(m$aland22) | is.na(m$aland24)) || any(abs(m$aland24 / m$aland22 - 1) > 0.005)
        geo_diff[[s]] <- data.table(st = s, districts_2022 = nrow(a), districts_2024 = nrow(b), max_area_ratio_dev = max(abs(m$aland24 / m$aland22 - 1), na.rm = TRUE), lines_differ = differs) }
      geo_diff <- rbindlist(geo_diff); cat("TIGER 2022 against 2024 upper-chamber lines (four-year senates):\n"); print(geo_diff)
      geo_diff_states <- geo_diff[lines_differ == TRUE]$st
      # -- the per-seat covariate table (the whole universe of the run, so every sample below draws from one table) --
      UX <- copy(U_eff)[, .(unit_id, st, chamber, dist, office, party, incumbent, treated, treat_flag, contested_unit, term, aland, county_fips, d_share, defeated, held_incomplete, in_complete_state = st %in% states_present & !st %in% incomplete_states)]
      UX[, key_dist := fifelse(chamber == "county", NA_integer_, as.integer(dist))]
      UX <- merge(UX, ACS[chamber %in% c("lower","upper","ushouse"), .(st, chamber, key_dist = dist, acs_geo_id = GEO_ID, acs_name, ba_share, log_income, nhw_share, median_age, unemp_rate, population)], by = c("st","chamber","key_dist"), all.x = TRUE)
      cx <- ACS[chamber == "county", .(county_fips, acs_geo_id_c = GEO_ID, acs_name_c = acs_name, ba_share_c = ba_share, log_income_c = log_income, nhw_share_c = nhw_share, median_age_c = median_age, unemp_rate_c = unemp_rate, population_c = population)]
      UX <- merge(UX, cx, by = "county_fips", all.x = TRUE)
      UX[chamber == "county", `:=`(acs_geo_id = acs_geo_id_c, acs_name = acs_name_c, ba_share = ba_share_c, log_income = log_income_c, nhw_share = nhw_share_c, median_age = median_age_c, unemp_rate = unemp_rate_c, population = population_c)]
      UX[, c("acs_geo_id_c","acs_name_c","ba_share_c","log_income_c","nhw_share_c","median_age_c","unemp_rate_c","population_c") := NULL]
      UX[, log_density := log(population / pmax(aland, 1) * 1e6)]
      UX[!is.finite(log_density), log_density := NA_real_]
      UX <- merge(UX, ACS_ST, by = "st", all.x = TRUE)
      UX[, acs_geo_differs := chamber == "upper" & term == 4 & st %in% geo_diff_states]
      COVS <- c("ba_share","log_income","nhw_share","median_age","unemp_rate","log_density"); COVS_ST <- c("ba_share_state","log_income_state")
      UX[, covs_complete := Reduce(`&`, lapply(c(COVS, COVS_ST), function(cv) is.finite(UX[[cv]])))]
      cat("Seats of the universe with an ACS district match:", sum(!is.na(UX$acs_geo_id)), "of", nrow(UX), "| with every covariate:", sum(UX$covs_complete), "\n")
      cat("Seats without an ACS match, by state and chamber:\n"); print(UX[is.na(acs_geo_id), .N, by = .(st, chamber)])
      num("expl_covariates_universe_n", nrow(UX), "seats", "EXPLORATORY (R12): seats of the run's universe (every seat up in 2026 in the 19 states with an incumbent from any source)", "D56")
      num("expl_covariates_matched_n", sum(!is.na(UX$acs_geo_id)), "seats", "EXPLORATORY (R12): seats of the universe matched to an ACS 2020-2024 5-year district (summary level 500, 610, 620) or county (050) row", "D56")
      num("expl_covariates_complete_n", sum(UX$covs_complete), "seats", "EXPLORATORY (R12): seats of the universe with every one of the six local covariates and the two state-level covariates", "D56")
      num("expl_covariates_treated_complete_n", sum(UX$covs_complete & UX$treated), "seats", "EXPLORATORY (R12): treated seats (of 76) with every covariate", "D56")
      num("expl_acs_geo_differs_n", sum(UX$acs_geo_differs), "seats", paste0("EXPLORATORY (R12): four-year senate seats in a state whose 2022 TIGER upper-chamber lines differ from the 2024 lines the ACS districts follow (", paste(geo_diff_states, collapse = ", "), "); they keep the 2024-line covariates; the lines rule gives them no vote-share change, so they can appear in the defeat models only"), "D16,D16b,D56")
      num("expl_acs_geo_differs_in_samples_n", 0L, "seats", "EXPLORATORY (R12): of those, seats that enter any R12 sample (filled below)", "D56")
      # -- samples --
      UXp <- UX[party %in% c("DEMOCRAT","REPUBLICAN")]
      T1 <- UXp[treated == TRUE & !is.na(d_share)]$unit_id; C1 <- setdiff(UXp[unit_id %in% MC26[treated_unit %in% T1]$control_unit & !is.na(d_share) & treated == FALSE]$unit_id, T1)
      T3 <- UXp[treated == TRUE & !is.na(defeated)]$unit_id; C3 <- setdiff(UXp[unit_id %in% MC26[treated_unit %in% T3]$control_unit & !is.na(defeated) & treated == FALSE]$unit_id, T3)
      S1 <- UXp[unit_id %in% c(T1, C1)][, y := d_share * 100]; S2 <- UXp[!is.na(d_share) & in_complete_state == TRUE][, y := d_share * 100]
      S3 <- UXp[unit_id %in% c(T3, C3)][, y := as.numeric(defeated) * 100]; S4 <- UXp[!is.na(defeated) & in_complete_state == TRUE][, y := as.numeric(defeated) * 100]
      SAMPLES <- list(s1 = S1, s2 = S2, s3 = S3, s4 = S4)
      SAMPLE_DESC <- c(s1 = "S1 matched sample of the primary line (treated seats with a vote-share change and their primary controls with one)", s2 = "S2 every seat with a vote-share change in an imported, complete state", s3 = "S3 matched defeat sample (treated seats scored for defeat and their primary controls scored)", s4 = "S4 every seat scored for defeat in an imported, complete state")
      LS <- grep("for (sn in names(SAMPLES)) { S <- SAMPLES[[sn]]", script_lines, fixed = TRUE)[1]
      for (sn in names(SAMPLES)) { S <- SAMPLES[[sn]]; cat(sprintf("%s: %d seats (treated %d, control %d; with every covariate %d; TX SD-19 present: %s)\n", toupper(sn), nrow(S), sum(S$treated), sum(!S$treated), sum(S$covs_complete), "TX:upper:19" %in% S$unit_id))
        num(paste0("expl_", sn, "_seats_n"), nrow(S), "seats", paste0("EXPLORATORY (R12): seats in ", SAMPLE_DESC[sn]), "2026 results,D56", line = LS)
        num(paste0("expl_", sn, "_treated_n"), sum(S$treated), "seats", paste0("EXPLORATORY (R12): treated seats in ", SAMPLE_DESC[sn]), "2026 results,D56", line = LS)
        num(paste0("expl_", sn, "_control_n"), sum(!S$treated), "seats", paste0("EXPLORATORY (R12): control seats in ", SAMPLE_DESC[sn]), "2026 results,D56", line = LS) }
      UX[, `:=`(in_s1 = unit_id %in% S1$unit_id, in_s2 = unit_id %in% S2$unit_id, in_s3 = unit_id %in% S3$unit_id, in_s4 = unit_id %in% S4$unit_id)]
      NUMBERS[["expl_acs_geo_differs_in_samples_n"]]$value <- as.numeric(sum(UX$acs_geo_differs & (UX$in_s1 | UX$in_s2 | UX$in_s3 | UX$in_s4)))
      cat("Seats with acs_geo_differs in a sample:", NUMBERS[["expl_acs_geo_differs_in_samples_n"]]$value, "\n"); print(UX[acs_geo_differs == TRUE & (in_s1 | in_s2 | in_s3 | in_s4), .(unit_id, incumbent, party, in_s3, in_s4, acs_name)], nrows = 100)
      fwrite(UX[order(unit_id), .(unit_id, st, chamber, dist, office, party, incumbent, treated, treat_flag, contested_unit, in_complete_state, in_s1, in_s2, in_s3, in_s4, d_share_pts = round(d_share * 100, 4), defeated, acs_geo_id, acs_name, acs_geo_differs, ba_share, log_income, nhw_share, median_age, unemp_rate, population, aland_m2 = aland, log_density, ba_share_state, log_income_state, covs_complete)], file.path(OUT, "covariates_2026.csv"))
      fwrite(UX[order(unit_id), .(unit_id, st, chamber, dist, office, acs_geo_id, acs_name, acs_geo_differs, ba_share, log_income, nhw_share, median_age, unemp_rate, population, aland_m2 = aland, log_density, ba_share_state, log_income_state)], file.path(OPEN, "acs2024_5yr_seat_covariates.csv"))
      # -- covariate balance (descriptive) for S1 and S2 --
      BAL <- rbindlist(lapply(c("s1","s2"), function(sn) { S <- SAMPLES[[sn]]; rbindlist(lapply(c(COVS, COVS_ST), function(cv) { a <- S[treated == TRUE][[cv]]; b <- S[treated == FALSE][[cv]]; sp <- sqrt((var(a, na.rm = TRUE) + var(b, na.rm = TRUE)) / 2)
        data.table(sample = sn, covariate = cv, mean_treated = mean(a, na.rm = TRUE), mean_control = mean(b, na.rm = TRUE), n_treated = sum(is.finite(a)), n_control = sum(is.finite(b)), std_diff = (mean(a, na.rm = TRUE) - mean(b, na.rm = TRUE)) / sp) })) }))
      fwrite(BAL, file.path(OUT, "exploratory_covariates_balance_2026.csv")); cat("Covariate balance (descriptive):\n"); print(BAL)
      # -- the model fitter (the fitting rules of the specification) --
      fit_expl <- function(S, spec, treat_cols = "treated", id, label, version = "main") {
        D <- copy(S); D[, treated := as.integer(treated)]
        if (identical(treat_cols, c("contested","quiet"))) { D[, contested := as.integer(treated == 1L & contested_unit == "contested")]; D[, quiet := as.integer(treated == 1L & contested_unit == "quiet")]; D <- D[treated == 0L | contested_unit %in% c("contested","quiet")] }
        rhs <- treat_cols; if (spec != "u") rhs <- c(rhs, COVS, "party", "office"); if (spec == "a") rhs <- c(rhs, "st"); if (spec == "b") rhs <- c(rhs, COVS_ST)
        need <- unique(c("y", rhs)); n0 <- nrow(D)
        D <- D[Reduce(`&`, lapply(need, function(cn) !is.na(D[[cn]])))]; n_miss <- n0 - nrow(D)
        for (cn in c("party","office","st")) if (cn %in% rhs && uniqueN(D[[cn]]) < 2) rhs <- setdiff(rhs, cn)
        for (cn in setdiff(rhs, c("party","office","st"))) if (cn %in% names(D) && (all(is.na(D[[cn]])) || sd(D[[cn]]) == 0)) rhs <- setdiff(rhs, cn)
        for (cn in intersect(c("party","office","st"), rhs)) set(D, j = cn, value = factor(D[[cn]]))
        n_lev <- 0L; fit <- NULL
        for (it in 1:4) { if (nrow(D) < 3 || !all(treat_cols %in% rhs)) break
          fit <- lm(as.formula(paste("y ~", paste(rhs, collapse = " + "))), data = D); h <- hatvalues(fit); bad <- which(h >= 0.999)
          if (!length(bad)) break; n_lev <- n_lev + length(bad); D <- D[-bad]; for (cn in intersect(c("party","office","st"), rhs)) { set(D, j = cn, value = droplevels(D[[cn]])); if (nlevels(D[[cn]]) < 2) rhs <- setdiff(rhs, cn) }; fit <- NULL }
        base <- data.table(model_id = id, version = version, sample = label, spec = c(u = "unadjusted", a = "local covariates + party + office + state fixed effects", b = "local covariates + party + office + state-level education and income")[spec],
                           n = nrow(D), n_treated = sum(D$treated == 1L), n_control = sum(D$treated == 0L), n_missing_dropped = n_miss, n_leverage_dropped = n_lev, covariates = paste(setdiff(rhs, treat_cols), collapse = "+"))
        if (is.null(fit) || !all(treat_cols %in% rhs)) return(cbind(base[rep(1, length(treat_cols))], data.table(coef = treat_cols, estimable = FALSE, reason = "too few seats or the treatment column has no variation", est = NA_real_, se = NA_real_, ci90_low = NA_real_, ci90_high = NA_real_, p = NA_real_, df_resid = NA_real_)))
        co <- coef(fit); dfr <- fit$df.residual
        if (sd(D$y) == 0) return(cbind(base[rep(1, length(treat_cols))], data.table(coef = treat_cols, estimable = FALSE, reason = "outcome has no variation in this sample (no defeat among these seats), so no coefficient, error or p-value exists", est = 0, se = NA_real_, ci90_low = NA_real_, ci90_high = NA_real_, p = NA_real_, df_resid = dfr)))   # degenerate-case label added after the first run (NOTES.md revise round 3, section D); no model added or removed
        if (dfr < 5 || any(is.na(co[treat_cols]))) return(cbind(base[rep(1, length(treat_cols))], data.table(coef = treat_cols, estimable = FALSE, reason = if (dfr < 5) paste0("residual degrees of freedom ", dfr, " (under 5)") else "treatment coefficient aliased", est = unname(co[treat_cols]), se = NA_real_, ci90_low = NA_real_, ci90_high = NA_real_, p = NA_real_, df_resid = dfr)))
        V <- tryCatch(sandwich::vcovHC(fit, type = "HC2"), error = function(e) NULL)
        if (is.null(V) || any(!is.finite(diag(V)[treat_cols]))) return(cbind(base[rep(1, length(treat_cols))], data.table(coef = treat_cols, estimable = FALSE, reason = "HC2 variance undefined", est = unname(co[treat_cols]), se = NA_real_, ci90_low = NA_real_, ci90_high = NA_real_, p = NA_real_, df_resid = dfr)))
        se <- sqrt(diag(V)[treat_cols]); est <- co[treat_cols]; tc <- qt(0.95, dfr)
        cbind(base[rep(1, length(treat_cols))], data.table(coef = treat_cols, estimable = TRUE, reason = "", est = unname(est), se = unname(se), ci90_low = unname(est - tc * se), ci90_high = unname(est + tc * se), p = unname(2 * pt(-abs(est / se), dfr)), df_resid = dfr))
      }
      run_set <- function(S, sn, version, suffix, specs = c("u","a","b"), treat_cols = "treated") {
        out <- list()
        for (sp in specs) { r <- fit_expl(S, sp, treat_cols, paste0(sn, "_", sp, suffix), SAMPLE_DESC[sn], version)
          if (sp != "u") { # the unadjusted estimate on exactly the seats of the adjusted model
            keep <- copy(S); keep[, treated := as.integer(treated)]; need <- unique(c("y", COVS, "party", "office", if (sp == "a") "st", if (sp == "b") COVS_ST)); need <- intersect(need, names(keep))   # the seats of the adjusted model (controls carry no contested_unit, so it is not a filter)
            keep <- keep[Reduce(`&`, lapply(need, function(cn) !is.na(keep[[cn]])))]
            ru <- fit_expl(keep, "u", treat_cols, paste0(sn, "_", sp, suffix, "_unadj"), SAMPLE_DESC[sn], version)
            r[, `:=`(unadj_same_seats_est = ru$est, unadj_same_seats_ci90_low = ru$ci90_low, unadj_same_seats_ci90_high = ru$ci90_high, unadj_same_seats_p = ru$p, unadj_same_seats_n = ru$n)] }
          out[[length(out) + 1]] <- r }
        rbindlist(out, fill = TRUE)
      }
      RES <- list()
      for (sn in names(SAMPLES)) RES[[length(RES) + 1]] <- run_set(SAMPLES[[sn]], sn, "main", "")
      for (sn in c("s1","s2")) RES[[length(RES) + 1]] <- run_set(SAMPLES[[sn]], sn, "split: contested and quiet treated seats", "_split", specs = c("a","b"), treat_cols = c("contested","quiet"))
      for (sn in names(SAMPLES)) for (p in c("DEMOCRAT","REPUBLICAN")) RES[[length(RES) + 1]] <- run_set(SAMPLES[[sn]][party == p], sn, paste0("by party: ", p), paste0("_", tolower(substr(p, 1, 3))))
      s1_no19_ctrl <- setdiff(MC26[treated_unit == "TX:upper:19"]$control_unit, MC26[treated_unit != "TX:upper:19" & treated_unit %in% T1]$control_unit)
      RES[[length(RES) + 1]] <- run_set(S1[!unit_id %in% c("TX:upper:19", s1_no19_ctrl)], "s1", "sensitivity: without TX SD-19 (and its own controls)", "_nosd19")
      RES[[length(RES) + 1]] <- run_set(S2[unit_id != "TX:upper:19"], "s2", "sensitivity: without TX SD-19", "_nosd19")
      RES <- rbindlist(RES, fill = TRUE)
      RES[, outcome := fifelse(grepl("^s[12]", model_id), "incumbent vote-share change to 2026 (percentage points)", "defeated in 2026 (linear probability, percentage points)")]
      RES[, excludes_zero := estimable & (ci90_low > 0 | ci90_high < 0)]
      setcolorder(RES, c("model_id","version","sample","spec","coef","outcome","estimable","reason","est","se","ci90_low","ci90_high","p","df_resid","n","n_treated","n_control","n_missing_dropped","n_leverage_dropped","excludes_zero"))
      fwrite(RES, file.path(OUT, "exploratory_covariates_2026.csv"))
      cat("R12 models (EXPLORATORY):\n"); print(RES[, .(model_id, coef, estimable, est = round(est, 2), se = round(se, 2), ci90_low = round(ci90_low, 2), ci90_high = round(ci90_high, 2), p = round(p, 3), df_resid, n, n_treated, n_control, n_missing_dropped, n_leverage_dropped, unadj = round(unadj_same_seats_est, 2), reason)], nrows = 200)
      L12 <- grep("for (i in seq_len(nrow(RES)))", script_lines, fixed = TRUE)[1]
      for (i in seq_len(nrow(RES))) { r <- RES[i]; id <- paste0("expl_", r$model_id, if (r$coef != "treated") paste0("_", r$coef) else "")
        dsc <- paste0("EXPLORATORY (R12, not pre-registered, never the primary line): ", r$sample, "; ", r$spec, "; ", r$version, "; coefficient on ", r$coef, "; outcome ", r$outcome, "; HC2 errors, t with ", r$df_resid, " residual df")
        if (!r$estimable) { num(paste0(id, "_est"), NA_real_, "percentage points", paste0(dsc, "; NOT ESTIMABLE: ", r$reason), "2026 results,D56", line = L12); next }
        num(paste0(id, "_est"), r$est, "percentage points", paste0(dsc, ": treatment coefficient"), "2026 results,D56", line = L12)
        num(paste0(id, "_ci_low"), r$ci90_low, "percentage points", paste0(dsc, ": 90 percent interval, lower"), "2026 results,D56", line = L12)
        num(paste0(id, "_ci_high"), r$ci90_high, "percentage points", paste0(dsc, ": 90 percent interval, upper"), "2026 results,D56", line = L12)
        num(paste0(id, "_p"), r$p, "probability", paste0(dsc, ": two-sided p-value"), "2026 results,D56", line = L12)
        num(paste0(id, "_n_treated"), r$n_treated, "seats", paste0(dsc, ": treated seats in the fitted model"), "2026 results,D56", line = L12)
        num(paste0(id, "_n_control"), r$n_control, "seats", paste0(dsc, ": control seats in the fitted model"), "2026 results,D56", line = L12)
        if (!is.na(r$unadj_same_seats_est)) num(paste0(id, "_unadj_est"), r$unadj_same_seats_est, "percentage points", paste0(dsc, ": the UNADJUSTED estimate on exactly the same seats (", r$unadj_same_seats_n, "), for comparison"), "2026 results,D56", line = L12) }
      num("expl_models_n", nrow(RES), "models", "EXPLORATORY (R12): models specified in NOTES.md (revise round 3, section B) and fitted or listed as not estimable (one row per treatment coefficient)", "2026 results,D56")
      num("expl_models_estimable_n", sum(RES$estimable), "models", "EXPLORATORY (R12): of those, models whose treatment coefficient was estimable under the fitting rules", "2026 results,D56")
      num("expl_main_models_excluding_zero_n", sum(RES[version == "main"]$excludes_zero, na.rm = TRUE), "models", "EXPLORATORY (R12): of the 12 main models (S1 to S4 by unadjusted, state fixed effects, state covariates), those whose 90 percent interval excludes zero", "2026 results,D56")
      num("expl_all_models_excluding_zero_n", sum(RES$excludes_zero, na.rm = TRUE), "models", "EXPLORATORY (R12): of every model fitted (main, split, by party, without SD-19), those whose 90 percent interval excludes zero", "2026 results,D56")
      num("expl_all_models_excluding_zero_negative_n", sum(RES$excludes_zero & RES$est < 0, na.rm = TRUE), "models", "EXPLORATORY (R12): of every model fitted, those whose 90 percent interval excludes zero with a NEGATIVE treatment coefficient (an incumbent penalty)", "2026 results,D56")
      # Revise round 7 (D23; ruling W60): DESCRIPTIVE ids of sample S1, no model added. S1 holds every seat once: the treated
      # seats with a vote-share change and their primary controls with one. Its first (unadjusted) model is the mean of the
      # treated seats minus the mean of the controls; it is NOT the primary's mean of pair differences, and the two agree
      # only by arithmetic when they do.
      Ld23 <- grep("Ld23 <- grep(", script_lines, fixed = TRUE)[1]
      s1_t <- S1[treated == TRUE]; s1_c <- S1[treated == FALSE]; s1_nopair <- s1_t[!unit_id %in% MC26[control_unit %in% s1_c$unit_id]$treated_unit]
      num("expl_s1_treated_seats_n", nrow(s1_t), "seats", "EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): treated seats in sample S1 (every treated seat with a 2026 vote-share change, each once)", "2026 results", line = Ld23)
      num("expl_s1_control_seats_n", nrow(s1_c), "seats", "EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): control seats in sample S1 (the primary controls of those treated seats that have a vote-share change, each once)", "2026 results", line = Ld23)
      num("expl_s1_treated_mean", mean(s1_t$y), "percentage points", "EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): mean change in the incumbent party's vote share over the treated seats of sample S1; S1's first model is this mean minus the mean of the controls, not the primary's mean of pair differences", "2026 results", line = Ld23)
      num("expl_s1_control_mean", mean(s1_c$y), "percentage points", "EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): mean change in the incumbent party's vote share over the control seats of sample S1, each counted once", "2026 results", line = Ld23)
      num("expl_s1_treated_minus_control_mean", mean(s1_t$y) - mean(s1_c$y), "percentage points", "EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): the treated mean minus the control mean of sample S1; it equals the estimate of S1's unadjusted model (expl_s1_u_est) by construction", "2026 results", line = Ld23)
      num("expl_s1_treated_without_control_n", nrow(s1_nopair), "seats", paste0("EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): treated seats of sample S1 none of whose primary controls has a vote-share change, so they are in S1 and in no primary pair: ", paste(s1_nopair$unit_id, collapse = ", ")), "2026 results", line = Ld23)
      if (nrow(S1[unit_id == "NC:upper:5"])) num("expl_s1_nc_upper_5_change", S1[unit_id == "NC:upper:5"]$y[1], "percentage points", "EXPLORATORY (R12), DESCRIPTIVE (D23, ruling W60): the 2026 change in the incumbent party's vote share in North Carolina Senate district 5, the treated seat that is in sample S1 but in no primary pair (its controls have no vote-share change)", "2026 results", line = Ld23)
      cat("R12 intervals excluding zero: main", NUMBERS[["expl_main_models_excluding_zero_n"]]$value, "of 12 | all", NUMBERS[["expl_all_models_excluding_zero_n"]]$value, "of", nrow(RES), "\n")
    } else cat("R12 NOT RUN: the ACS files (D56) are not on disk; run download_data.R first\n")
  }
  # ---- Revise round 7 (R31; D21 of review_analysis_v11.md): descriptive ids for the claim rows a post needs. Nothing here
  #      is a new estimate: each id restates, pair by pair or state by state, what the frozen run above already computed.
  if (!TEST_MODE) { Ld21 <- grep("Ld21 <- grep(", script_lines, fixed = TRUE)[1]; d21 <- function(id, value, unit, description, dataset = "2026 results") num(id, value, unit, description, dataset, line = Ld21)
    uu_ <- U_eff[!is.na(d_share)]
    cm_ <- MC26[control_unit %in% uu_$unit_id][, .(ctrl_mean = mean(uu_[match(control_unit, unit_id)]$d_share, na.rm = TRUE), n_ctrl = .N, controls = paste(control_unit, collapse = " ")), by = treated_unit]
    PR <- merge(uu_[treated == TRUE, .(unit_id, st, party, contested_unit, treat_flag, incumbent, d_share)], cm_, by.x = "unit_id", by.y = "treated_unit"); PR[, diff := (d_share - ctrl_mean) * 100]; setorder(PR, -diff)
    fwrite(PR[, .(unit_id, st, party, contested_unit, treat_flag, incumbent, change_treated_points = d_share * 100, change_controls_mean_points = ctrl_mean * 100, n_controls_with_change = n_ctrl, controls, pair_difference_points = diff)], file.path(OUT, "pairs_2026.csv"))
    e1p_ <- E1[party == "pooled" & split == "all"]; cat("D21: pairs of the primary pooled cell:", nrow(PR), "| mean of pair differences", round(mean(PR$diff), 6), "| the run's pooled estimate", round(e1p_$est[1], 6), "| difference", signif(mean(PR$diff) - e1p_$est[1], 3), "\n"); print(PR[, .(unit_id, party, contested_unit, treat_flag, change = round(d_share * 100, 2), controls = round(ctrl_mean * 100, 2), n_ctrl, diff = round(diff, 2))])
    d21("pairs_primary_n", nrow(PR), "pairs", paste0("Primary comparison (run of record, descriptive): matched pairs behind the pooled estimate, one per treated seat with a vote-share change and at least one primary control with one, by state: ", paste(PR[, .N, by = st][order(-N), paste(st, N)], collapse = ", ")))
    d21("pairs_primary_recompute_abs_diff", abs(mean(PR$diff) - e1p_$est[1]), "points", "Primary comparison: absolute difference between the mean of the pair differences listed in output/pairs_2026.csv and the run's pooled estimate (0 expected)")
    d21("pairs_primary_sum_points", sum(PR$diff), "percentage points", "Primary comparison (descriptive): the sum of the pair differences (treated seat's change minus the mean change of its controls)")
    d21("pairs_primary_positive_n", sum(PR$diff > 0), "pairs", "Primary comparison (descriptive): pairs in which the treated incumbent did better than the mean of the matched controls")
    d21("pairs_primary_negative_n", sum(PR$diff < 0), "pairs", "Primary comparison (descriptive): pairs in which the treated incumbent did worse than the mean of the matched controls")
    d21("pairs_primary_median_points", median(PR$diff), "percentage points", "Primary comparison (descriptive): the median pair difference")
    d21("pairs_primary_largest_diff_points", PR$diff[1], "percentage points", paste0("Primary comparison (descriptive): the largest pair difference, ", PR$unit_id[1], " (", PR$incumbent[1], ", ", PR$party[1], ", ", PR$contested_unit[1], "): the seat's change ", round(PR$d_share[1] * 100, 2), " points against ", round(PR$ctrl_mean[1] * 100, 2), " for its ", PR$n_ctrl[1], " control(s)"))
    d21("pairs_primary_largest_share_of_sum_pct", 100 * PR$diff[1] / sum(PR$diff), "percent", paste0("Primary comparison (descriptive): the largest pair difference (", PR$unit_id[1], ") as a share of the sum of all pair differences; above 100 means the other pairs sum to less than zero"))
    d21("pairs_primary_est_without_largest", mean(PR$diff[-1]), "percentage points", paste0("Primary comparison (descriptive, not a pre-registered estimate): the mean of the pair differences without the largest pair (", PR$unit_id[1], "), over ", nrow(PR) - 1, " pairs"))
    for (i in seq_len(nrow(PR))) d21(paste0("pair_", gsub("[^A-Za-z0-9]+", "_", PR$unit_id[i]), "_diff"), PR$diff[i], "percentage points", paste0("Primary comparison, pair ", PR$unit_id[i], " (", PR$incumbent[i], ", ", PR$party[i], ", ", PR$contested_unit[i], if (!is.na(PR$treat_flag[i]) && nzchar(PR$treat_flag[i])) paste0(", flag ", PR$treat_flag[i]) else "", "): the treated incumbent's vote-share change (", round(PR$d_share[i] * 100, 2), ") minus the mean change of its ", PR$n_ctrl[i], " matched control(s) with a change (", round(PR$ctrl_mean[i] * 100, 2), ")"))
    # the seats of the held-out states: read, not scored
    hu_ <- U[treated == TRUE & held_incomplete %in% TRUE]; hc_ <- U[treated == FALSE & unit_id %in% MC26$control_unit & held_incomplete %in% TRUE]
    d21("heldout_treated_seats_n", nrow(hu_), "seats", paste0("Treated seats with a 2026 outcome read that are held out under step 1 because their state's source is not complete, by state: ", paste(hu_[, .N, by = st][order(-N), paste(st, N)], collapse = ", ")))
    d21("heldout_treated_defeated_n", sum(hu_$defeated %in% 1), "seats", paste0("Of those held-out treated seats, seats where the incumbent (or, open seat, the incumbent party) trails or lost in the incomplete count as read; NOT scored and in no rate: ", paste(hu_[defeated %in% 1, paste0(unit_id, " (", party, ")")], collapse = ", ")))
    d21("heldout_treated_defeat_status_read_n", sum(!is.na(hu_$defeated)), "seats", "Of the held-out treated seats, seats where a win or a loss can be read from the incomplete count (the rest are not on the ballot as a contest, or mixed)")
    d21("heldout_controls_seats_n", nrow(hc_), "seats", paste0("Primary matched controls with a 2026 outcome read that are held out under step 1, by state: ", paste(hc_[, .N, by = st][order(-N), paste(st, N)], collapse = ", ")))
    d21("heldout_controls_defeated_n", sum(hc_$defeated %in% 1), "seats", paste0("Of those held-out controls, seats where the incumbent trails or lost in the incomplete count as read; NOT scored: ", paste(hc_[defeated %in% 1, paste0(unit_id, " (", party, ")")], collapse = ", ")))
    # the fetch record of the run, state by state
    if (exists("ST26") && is.data.table(ST26) && all(c("state", "downloaded", "units_reporting", "units_total") %in% names(ST26))) { FR <- ST26[!grepl("^not obtained", source)]
      d21("fetch_record_states_read_n", nrow(FR), "states", paste0("The fetch record of the run (R31): for each state read, the time its source was fetched or saved (UTC) and its reporting count as the source states it: ", paste(FR[, paste0(state, " ", downloaded, ", ", units_reporting, " of ", units_total)], collapse = " | ")), "states_2026.csv")
      d21("fetch_record_states_code_today_n", nrow(FR[grepl("2026-11-12", downloaded)]), "states", paste0("The fetch record of the run: states whose source on disk the code fetched on 2026-11-12 (the id of revise round 7; from revise round 8 the sources were read again on 2026-11-16, see fetch_record_states_code_run_day_n): ", paste(FR[grepl("2026-11-12", downloaded)]$state, collapse = ", ")), "states_2026.csv")
      run_day_ <- { dd_ <- unlist(regmatches(FR[!grepl("^upload", source)]$downloaded, gregexpr("20[0-9]{2}-[0-9]{2}-[0-9]{2}", FR[!grepl("^upload", source)]$downloaded))); if (length(dd_)) max(dd_) else NA_character_ }
      d21("fetch_record_states_code_run_day_n", nrow(FR[!grepl("^upload", source) & grepl(run_day_, downloaded, fixed = TRUE)]), "states", paste0("The fetch record of the run (revise round 8): states whose source the code fetched on the latest fetch day, ", run_day_, " (every one through the guarded requester): ", paste(FR[!grepl("^upload", source) & grepl(run_day_, downloaded, fixed = TRUE)]$state, collapse = ", ")), "states_2026.csv")
      d21("fetch_record_states_operator_file_n", nrow(FR[grepl("^upload", source)]), "states", paste0("The fetch record of the run: states read from a file or page the operator saved in a browser (dates as the README of each upload gives them): ", paste(FR[grepl("^upload", source), paste0(state, " ", substr(downloaded, 1, 10))], collapse = ", ")), "states_2026.csv") }
    # the request record of revise round 6, dispatch 1 (2026-11-10 before 16:28 UTC), by run id (C325 mixed it with dispatch 2)
    r6f_ <- file.path(OUT, "requests_round6_log.csv")
    if (file.exists(r6f_)) { D1 <- fread(r6f_, colClasses = "character", sep = ",")[requested_utc < "2026-11-10 16:28:00"]; D1[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; m1 <- D1[requested == "TRUE"]
      byrun <- D1[, .(made = sum(requested == "TRUE"), withheld = sum(requested != "TRUE"), refused = sum(refused == "TRUE"), first = substr(min(requested_utc), 12, 19), last = substr(max(requested_utc), 12, 19)), by = run_id][order(run_id)]
      d21("r6d1_runs_n", nrow(byrun), "runs", paste0("Revise round 6, dispatch 1 (2026-11-10, before 16:28 UTC): runs of download_data.R in the request log, by run id (requests made, withheld, refused; first to last request, UTC): ", paste(byrun[, paste0(run_id, ": ", made, ", ", withheld, ", ", refused, "; ", first, " to ", last)], collapse = " | ")), "requests_round6_log.csv")
      d21("r6d1_requests_made_n", nrow(m1), "requests", paste0("Revise round 6, dispatch 1: requests the script sent on 2026-11-10 from ", substr(min(m1$requested_utc), 12, 19), " to ", substr(max(m1$requested_utc), 12, 19), " UTC (the ids r6_ hold the whole day, both dispatches)"), "requests_round6_log.csv")
      d21("r6d1_requests_withheld_n", nrow(D1[requested != "TRUE"]), "requests", "Revise round 6, dispatch 1: requests the guard withheld", "requests_round6_log.csv")
      d21("r6d1_hosts_requested_n", uniqueN(m1$host), "hosts", "Revise round 6, dispatch 1: distinct hosts the script sent a request to", "requests_round6_log.csv")
      d21("r6d1_hosts_refused_n", uniqueN(m1[refused == "TRUE"]$host), "hosts", paste0("Revise round 6, dispatch 1: hosts that refused, challenged or did not answer the script: ", paste(sort(unique(m1[refused == "TRUE"]$host)), collapse = ", ")), "requests_round6_log.csv") }
  }
  # ---- Revise round 8 (D26 of review_analysis_v12.md section 8): ids for the counts of the write-in rule D22 (finding 23). A
  #      record of what the Clarity readers of Pennsylvania's county exports dropped; no number of the run changes.
  if (!TEST_MODE && length(PA_CLARITY_D22)) { LD22 <- grep("LD22 <- grep(", script_lines, fixed = TRUE)[1]; D22T <- rbindlist(PA_CLARITY_D22, fill = TRUE); fwrite(D22T, file.path(OUT, "pa_clarity_writein_rule_2026.csv"))
    d22 <- function(id, value, unit, description) num(id, value, unit, description, "D82-D88", line = LD22)
    d22("d22_clarity_files_n", nrow(D22T), "files", paste0("D22 (ruling W59; review_analysis_v12.md finding 23): Pennsylvania county Clarity exports read under the write-in rule by name: ", paste(D22T$county, collapse = ", ")))
    d22("d22_lines_dropped_by_name_n", sum(D22T$dropped_by_name), "lines", "D22: lines of Congress or the legislature dropped by their name (write-in, unassigned, scattered, rejected), summed over those files")
    d22("d22_lines_dropped_itemised_writeins_n", sum(D22T$dropped_itemised_writeins), "lines", paste0("D22: lines without a party code that stand after their contest's write-in line (itemised write-in names) and are dropped, summed over those files: ", paste(D22T[dropped_itemised_writeins > 0, paste0(county, " ", dropped_itemised_writeins)], collapse = ", ")))
    for (i in which(D22T$dropped_itemised_writeins > 0)) d22(sprintf("d22_%s_dropped_itemised_writeins_n", tolower(gsub("[^A-Za-z]+", "_", D22T$county[i]))), D22T$dropped_itemised_writeins[i], "lines", sprintf("D22: %s County, lines dropped as itemised write-in names after the contest's write-in line", D22T$county[i]))
    d22("d22_lines_kept_without_party_n", sum(D22T$kept_without_party), "lines", "D22: any other line without a party code, kept and flagged, summed over those files (0 expected)")
    d22("d22_contests_items_exceed_writein_line_n", sum(D22T$contests_items_exceed_writein_line), "contests", "D22: contests whose itemised write-in names sum to more than the contest's write-in line (0 expected: the guard on the rule)")
    cat("D26: the D22 counts by county:\n"); print(D22T[, .(county, office_lines, dropped_by_name, dropped_itemised_writeins, kept_without_party, contests_items_exceed_writein_line)]) }
  # ===============================================================================================================
  # 11e. Revise round 8 (2026-11-16; substack/post/analysis_requests.md R34 to R36): THE EXTENDED LINE and the check of the
  #      compilation. NOT pre-registered. It stands beside the pre-registered comparison above and never replaces it: no
  #      number below enters E1, DR, the diagnostic, the R12 models or any id written above. The specification (sources and
  #      their order, flags, estimator, interval, cells, the reading of the compilation, the check) was written into
  #      NOTES.md (revise round 8, E0) before any request went to a new source; this block implements it and adds nothing.
  #      Every id starts ext_ or wikichk_ and every description starts "EXTENDED LINE (not pre-registered)".
  #      Inputs: output/wikipedia_pages_2026.csv (download_data.R, R8_STEPS=wiki: title, revision id, time of last edit) and
  #      the cached article pages. Outputs: output/wikipedia_page_tables_2026.csv, output/wikipedia_check_2026.csv,
  #      output/extended_units_2026.csv, output/extended_pairs_2026.csv, output/extended_line_2026.csv,
  #      output/extended_defeats_2026.csv and substack/data/open/wikipedia_2026_compiled_counts.csv (the derived table of
  #      the compiled counts of the seats of the run, with each page's revision id; counts are facts, the text is CC BY-SA).
  # ===============================================================================================================
  if (!TEST_MODE) { LX <- grep("LX <- grep(", script_lines, fixed = TRUE)[1]
    nx <- function(id, value, unit, description, dataset = "D89") num(id, value, unit, paste("EXTENDED LINE (not pre-registered).", description), dataset, line = LX)
# ---- Revise round 8 (2026-11-16; R34 b): the reader of Wikipedia's "Election box" result tables, in their rendered form ----
# Fixed in NOTES.md (revise round 8, E0 point 10 and its addendum) before any election page was read. A result table is a
# table holding rows of class vcard (what the Election box templates produce): party in the cell of class org, candidate
# in the cell of class fn, the votes in the cell after it. The district comes from the table's caption, else from the
# page headings in force; a table whose caption or headings say primary, runoff, special, convention or caucus is
# dropped; among the tables left for a district the one that says general, else the last; a table without a vote total for
# each listed candidate is unread. Nothing is entered by hand.
WK_DROP_RE <- "primary|primaries|run-?off|special|convention|caucus"
WK_DIST_RE <- c("(?i)\\b([0-9]{1,3})(?:st|nd|rd|th)\\b[^0-9]{0,60}?district", "(?i)district[^0-9]{0,4}([0-9]{1,3})\\b")
wk_dist <- function(x) { for (re in WK_DIST_RE) { m <- regmatches(x, regexec(re, x, perl = TRUE))[[1]]; if (length(m) >= 2L) return(as.integer(m[2L])) }; NA_integer_ }
wk_txt <- function(x) { x <- gsub("\\[[^]]{0,12}\\]", "", x); x <- gsub(intToUtf8(160L), " ", enc2utf8(x), fixed = TRUE); trimws(gsub("\\s+", " ", x)) }   # reference marks such as [42] and [a] are dropped
wk_party <- function(p) fifelse(grepl("democrat|\\bDFL\\b|farmer", p, ignore.case = TRUE), "DEMOCRAT", fifelse(grepl("republican", p, ignore.case = TRUE), "REPUBLICAN", toupper(p)))
wk_parse_html <- function(file, st, office) {
  d <- tryCatch(xml2::read_html(file), error = function(e) NULL); if (is.null(d)) return(NULL)
  nodes <- xml2::xml_find_all(d, "//h2|//h3|//h4|//h5|//h6|//table[.//tr[contains(@class,'vcard')] and not(.//table[.//tr[contains(@class,'vcard')]])]")
  if (!length(nodes)) return(NULL)
  stack <- character(6L); out <- list(); k <- 0L
  for (nd in nodes) { nm <- xml2::xml_name(nd)
    if (nm != "table") { lv <- as.integer(substr(nm, 2L, 2L)); stack[lv] <- wk_txt(sub("\\[edit\\]", "", xml2::xml_text(nd))); if (lv < 6L) stack[(lv + 1L):6L] <- ""; next }
    k <- k + 1L; cap_node <- xml2::xml_find_first(nd, "./caption"); cap <- if (inherits(cap_node, "xml_missing")) "" else wk_txt(xml2::xml_text(cap_node))
    rows <- xml2::xml_find_all(nd, ".//tr[contains(@class,'vcard')]"); if (!length(rows)) next
    party_raw <- vapply(rows, function(r) { x <- xml2::xml_find_first(r, "./*[self::td or self::th][contains(@class,'org')]"); if (inherits(x, "xml_missing")) "" else wk_txt(xml2::xml_text(x)) }, "")
    cand <- vapply(rows, function(r) { x <- xml2::xml_find_first(r, "./*[self::td or self::th][contains(@class,'fn')]"); if (inherits(x, "xml_missing")) "" else wk_txt(xml2::xml_text(x)) }, "")
    votes_raw <- vapply(rows, function(r) { x <- xml2::xml_find_first(r, "./*[self::td or self::th][contains(@class,'fn')]/following-sibling::td[1]"); if (inherits(x, "xml_missing")) "" else wk_txt(xml2::xml_text(x)) }, "")
    votes <- suppressWarnings(as.numeric(gsub(",", "", votes_raw))); votes[!grepl("^[0-9][0-9,]*$", votes_raw)] <- NA_real_
    cand <- trimws(gsub("\\((incumbent|inc\\.?|i)\\)", "", cand, ignore.case = TRUE)); writein <- grepl("^write-?ins?$", cand, ignore.case = TRUE) | grepl("^write-?in", party_raw, ignore.case = TRUE)
    stk <- stack[nzchar(stack)]; ctx <- paste(c(stk, cap), collapse = " | ")
    dd <- wk_dist(cap); dsrc <- "caption"; if (is.na(dd)) { for (h in rev(stk)) { dd <- wk_dist(h); if (is.na(dd) && grepl("^(District )?[0-9]{1,3}$", h)) dd <- as.integer(gsub("[^0-9]", "", h)); if (!is.na(dd)) break }; dsrc <- "heading" }
    # the source the table cites: the first reference mark of the caption, resolved in the page's reference list
    ref <- if (inherits(cap_node, "xml_missing")) NA_character_ else xml2::xml_attr(xml2::xml_find_first(cap_node, ".//sup[contains(@class,'reference')]//a"), "href")
    cited <- ""; if (!is.na(ref) && grepl("#", ref, fixed = TRUE)) { li <- xml2::xml_find_first(d, sprintf("//li[@id=%s]", paste0("'", gsub("'", "", sub("^.*#", "", ref)), "'"))); if (!inherits(li, "xml_missing")) { ex <- xml2::xml_attr(xml2::xml_find_first(li, ".//a[contains(@class,'external')]"), "href"); cited <- if (!is.na(ex)) ex else paste("reference without a link:", substr(wk_txt(xml2::xml_text(li)), 1L, 120L)) } }
    out[[length(out) + 1L]] <- data.table(st = st, office = office, dist = dd, dist_from = dsrc, box_no = k, box_title = cap, headings = paste(stk, collapse = " > "), dropped = grepl(WK_DROP_RE, ctx, ignore.case = TRUE), says_general = grepl("general", ctx, ignore.case = TRUE),
      has_votes = any(!writein) && all(!is.na(votes[!writein])), cited = substr(cited, 1L, 300L), candidate = cand, party_raw = party_raw, party = wk_party(party_raw), votes = votes, writein = writein) }
  if (!length(out)) return(NULL)
  X <- rbindlist(out)
  B <- unique(X[dropped == FALSE & !is.na(dist), .(dist, box_no, says_general)])[order(dist, -says_general, -box_no)]; B[, keep := seq_len(.N) == 1L, by = dist]; B[, n_boxes := .N, by = dist]
  X <- merge(X, B[, .(dist, box_no, keep, n_boxes)], by = c("dist", "box_no"), all.x = TRUE); X[is.na(keep), keep := FALSE]
  X[order(box_no)]
}
# ---- Round 14 (2026-11-28; R50; NOTES.md J0.1 item 4 and J5): a second reader, for the DISTRICT RESULTS TABLE of a legislative page.
# The two Pennsylvania pages the operator saved (2026 Pennsylvania Senate election, 2026 Pennsylvania House of Representatives
# election) give their general-election results in one table, not in Election box tables: a wikitable whose header row reads
# exactly District, Party, Incumbent, Status, Party, Candidate, Votes, %. A district's first row holds the district number, the
# incumbent, the status and the first candidate; each further candidate has a row of its own. Only a table with exactly that
# header is read (the pages' primary tables, headed District, Candidates, Votes, Percent, are not). A district is read when every
# listed candidate has a vote total. Written after the first runs of the round showed that the Election box reader finds no
# general-election table on these two pages; the pages themselves were named as sources in J0.1 before any run.
WK_DT_HEADER <- c("district", "party", "incumbent", "status", "party", "candidate", "votes", "%")
wk_parse_district_table <- function(file, st, office) {
  d <- tryCatch(xml2::read_html(file), error = function(e) NULL); if (is.null(d)) return(NULL)
  tabs <- xml2::xml_find_all(d, "//table[contains(@class,'wikitable')]"); out <- list()
  for (ti in seq_along(tabs)) { tr <- xml2::xml_find_all(tabs[[ti]], ".//tr"); if (length(tr) < 3L) next
    hd <- tolower(wk_txt(xml2::xml_text(xml2::xml_find_all(tr[[1L]], "./th|./td")))); if (!identical(hd, WK_DT_HEADER)) next
    cur <- NA_integer_; status <- NA_character_
    for (k in 2:length(tr)) { x <- wk_txt(xml2::xml_text(xml2::xml_find_all(tr[[k]], "./th|./td"))); n <- length(x); if (n < 5L) next
      if (n >= 9L && grepl("^[0-9]{1,3}$", x[1L])) { cur <- as.integer(x[1L]); status <- x[5L] }
      if (is.na(cur)) next
      out[[length(out) + 1L]] <- data.table(dist = cur, status = status, party_raw = x[n - 3L], candidate = x[n - 2L], votes_raw = x[n - 1L]) } }
  if (!length(out)) return(NULL)
  X <- rbindlist(out); X[, votes := suppressWarnings(as.numeric(gsub(",", "", votes_raw)))]; X[!grepl("^[0-9][0-9,]*$", votes_raw), votes := NA_real_]
  X[, candidate := trimws(gsub("\\((incumbent|inc\\.?|i)\\)", "", candidate, ignore.case = TRUE))]; X[, writein := grepl("^write-?ins?$", candidate, ignore.case = TRUE) | grepl("^write-?in", party_raw, ignore.case = TRUE)]
  X[, has_votes := any(!writein) && all(!is.na(votes[!writein])), by = dist]
  X[, .(st = st, office = office, dist, dist_from = "district table row", box_no = 100000L + dist, box_title = "District results table (District, Party, Incumbent, Status, Party, Candidate, Votes, %)", headings = paste0("district table; status as the table states it: ", status), dropped = FALSE, says_general = TRUE,
        has_votes, cited = "", candidate, party_raw, party = wk_party(party_raw), votes, writein, keep = TRUE, n_boxes = 1L)]
}
    WPf <- file.path(OUT, "wikipedia_pages_2026.csv"); WP <- if (file.exists(WPf)) fread(WPf, colClasses = "character", sep = ",") else data.table(state = character(), office = character(), role = character(), title = character(), revision_id = character(), file = character(), last_edited = character(), note = character(), status = character())
    WPR <- WP[nzchar(revision_id) & nzchar(file) & file.exists(file)]
    # Round 14 (R49, R50): the four pages the operator saved on 27 November (uploads/D100). No request is made: the page name, the
    # revision id and the time of the last edit are read from the saved page itself. A page the operator saved takes the place of
    # the copy of 16 November of the same title; the other pages stay as read on 16 November.
    wk_op <- R14_UPL("D100", "_wikipedia_.*\\.html$"); WP_OLD <- WP[0]
    if (length(wk_op)) { WPO <- rbindlist(lapply(wk_op, function(f) { raw <- readChar(f, file.size(f), useBytes = TRUE); g <- function(re) { m <- regmatches(raw, regexpr(re, raw, perl = TRUE, useBytes = TRUE)); if (length(m)) m else NA_character_ }
        pn <- sub('"$', "", sub('^"wgPageName":"', "", g('"wgPageName":"[^"]*"'))); rv <- gsub("[^0-9]", "", g('"wgRevisionId":[0-9]+')); le <- sub("^last edited on ", "", g("last edited on [0-9]{1,2} [A-Za-z]+ [0-9]{4}, at [0-9:]{4,5}")); b <- basename(f)
        data.table(state = substr(b, 1, 2), office = if (grepl("ushouse", b)) "US HOUSE" else if (grepl("stsenate", b)) "STATE SENATE" else "STATE HOUSE", role = "blocked", title = gsub("_", " ", pn), route = "the operator's saved page (uploads/D100)", url = paste0("https://en.wikipedia.org/wiki/", pn), status = "200", revision_id = rv, current_revision_id = rv, last_edited = le, file = f, note = "saved by the operator on 2026-11-27 (round 14); it takes the place of the copy of 16 November", fetched_utc = "2026-11-27 21:50:57") }))
      WP_OLD <- WP[title %in% WPO$title]; WP <- rbind(WP[!title %in% WPO$title], WPO, fill = TRUE); WPR <- WP[nzchar(revision_id) & nzchar(file) & file.exists(file)]
      cat("Round 14: Wikipedia pages saved by the operator:", nrow(WPO), "| they replace copies of 16 November:", nrow(WP_OLD), "\n"); print(merge(WPO[, .(title = substr(title, 1, 70), revision_27nov = revision_id, last_edited)], WP_OLD[, .(title = substr(title, 1, 70), revision_16nov = revision_id)], by = "title", all.x = TRUE)) }
    cat("EXTENDED LINE: Wikipedia pages asked", nrow(WP), "| read (a revision on disk)", nrow(WPR), "\n")
    WX <- if (nrow(WPR) && requireNamespace("xml2", quietly = TRUE)) rbindlist(lapply(seq_len(nrow(WPR)), function(i) { x <- wk_parse_html(WPR$file[i], WPR$state[i], WPR$office[i])
      # round 14: the district results table of the page, for the districts no Election box table gives with vote totals
      y <- tryCatch(wk_parse_district_table(WPR$file[i], WPR$state[i], WPR$office[i]), error = function(e) NULL); if (!is.null(y) && !is.null(x)) y <- y[!(dist %in% x[keep == TRUE & has_votes == TRUE]$dist)]
      if (!is.null(y) && nrow(y)) { cat("Round 14: district results table read on", WPR$title[i], "(revision", WPR$revision_id[i], "): districts", uniqueN(y$dist), "| with a vote total for every candidate", uniqueN(y[has_votes == TRUE]$dist), "\n"); x <- if (is.null(x)) y else rbind(x, y, fill = TRUE) }
      if (is.null(x)) return(NULL); x[, `:=`(title = WPR$title[i], revision_id = WPR$revision_id[i], last_edited = WPR$last_edited[i], role = WPR$role[i])]; x }), fill = TRUE) else NULL
    if (is.null(WX) || !nrow(WX)) WX <- data.table(st = character(), office = character(), dist = integer(), box_no = integer(), box_title = character(), headings = character(), dropped = logical(), says_general = logical(), has_votes = logical(), cited = character(), candidate = character(), party_raw = character(), party = character(), votes = numeric(), writein = logical(), keep = logical(), n_boxes = integer(), title = character(), revision_id = character(), last_edited = character(), role = character())
    # a fusion candidate's "Total" line repeats the votes of that candidate's party lines: dropped when the candidate has another line in the table
    WX[, n_cand_rows := .N, by = .(title, box_no, candidate)]; WX <- WX[!(grepl("^total$", party_raw, ignore.case = TRUE) & n_cand_rows > 1L)]
    PT <- if (nrow(WX)) { b_ <- unique(WX[, .(title, st, office, role, revision_id, last_edited, box_no, dist, dropped, keep, has_votes, cited)]); b_[, .(tables = .N, dropped_primary_runoff_special = sum(dropped), no_district = sum(is.na(dist) & !dropped), kept_general = sum(keep), kept_with_votes = sum(keep & has_votes), cited_sources = paste(utils::head(unique(sub("^(https?://[^/]+).*$", "\\1", cited[keep & nzchar(cited)])), 4), collapse = " ; ")), by = .(title, st, office, role, revision_id, last_edited)] } else data.table()
    PT <- merge(WP[, .(title, state, office, role, status, note, revision_id, last_edited)], if (nrow(PT)) PT[, .(title, tables, dropped_primary_runoff_special, no_district, kept_general, kept_with_votes, cited_sources)] else data.table(title = character()), by = "title", all.x = TRUE, sort = FALSE)
    fwrite(PT, file.path(OUT, "wikipedia_page_tables_2026.csv")); cat("EXTENDED LINE: the result tables read, page by page:\n"); print(PT[, .(title = substr(title, 1, 62), role, revision_id, last_edited, tables, kept_general, kept_with_votes, note = substr(note, 1, 40))], nrows = 80)
    WRES <- WX[keep == TRUE & has_votes == TRUE & !is.na(dist), .(st, office, dist = methods::as(dist, class(U26$dist)[1]), candidate, party, votes)]
    # Round 14 (R50; NOTES.md J0.1, written before this code ran): the operator's OpenElections county file for Oklahoma stands before
    # Wikipedia for a seat whose contest the file holds in every county the district covers (TIGER, the table DCX). The Wikipedia
    # rows of those seats are kept aside (WRES_WIKI) and compared with the file's.
    WRES_WIKI <- copy(WRES); OE <- NULL; oe_f <- R14_UPL("D101", "general_county.*\\.csv$")
    if (length(oe_f)) { oe <- tryCatch(read_ok_openelections(oe_f[1]), error = function(e) { cat("  OK OpenElections reader error:", conditionMessage(e), "\n"); NULL })
      if (!is.null(oe) && nrow(oe)) { chm <- c("US HOUSE" = "ushouse", "STATE SENATE" = "upper", "STATE HOUSE" = "lower"); cn_ <- as.data.table(sf::st_drop_geometry(counties))[STATEFP == fips_of[["OK"]], .(ckey = gsub("[^A-Z]", "", toupper(NAME)), county_fips = GEOID)]   # county names are matched on their letters alone (the file writes LEFLORE, TIGER Le Flore)
        oe[, ckey := gsub("[^A-Z]", "", toupper(county))]; oe <- merge(oe, cn_, by = "ckey", all.x = TRUE); oe[, chamber := chm[office]]
        exp_ <- DCX[st == "OK", .(expected = list(sort(unique(county_fips)))), by = .(chamber, dist = as.integer(dist))]
        prs_ <- oe[, .(present = list(sort(unique(county_fips[!is.na(county_fips)]))), counties_in_file = uniqueN(county), unmatched_county_names = sum(is.na(county_fips))), by = .(office, chamber, dist)]
        cov_ <- merge(prs_, exp_, by = c("chamber", "dist"), all.x = TRUE)
        cov_[, `:=`(n_expected = lengths(expected), n_missing = mapply(function(e, p) length(setdiff(e, p)), expected, present), n_extra = mapply(function(e, p) length(setdiff(p, e)), expected, present))]
        cov_[, covered := n_expected > 0 & n_missing == 0 & unmatched_county_names == 0]
        oe_res <- merge(oe, cov_[covered == TRUE, .(office, dist)], by = c("office", "dist"))[, .(votes = sum(votes, na.rm = TRUE)), by = .(office, dist, candidate, party)][, st := "OK"]
        oe_res[, dist := methods::as(dist, class(U26$dist)[1])]
        OE <- list(res = oe_res[, .(st, office, dist, candidate, party, votes)], cov = cov_, file = oe_f[1], counties = uniqueN(oe$county), county_rows = oe)
        cat("Round 14: OpenElections Oklahoma county file:", OE$counties, "counties | contests for Congress and the legislature", nrow(cov_), "| holding every county the district covers (TIGER)", sum(cov_$covered), "\n"); print(cov_[, .(office, dist, counties_in_file, n_expected, n_missing, n_extra, covered)][order(office, dist)], nrows = 100)
        oe_keys <- unique(OE$res[, paste(st, office, dist)]); WRES <- rbind(WRES[!paste(st, office, dist) %in% oe_keys], OE$res) } }
    UW <- if (nrow(WRES)) score_outcome(copy(U26), WRES) else NULL
    if (!is.null(UW)) UW[, d_share := fifelse(lines_same & base_contested & out_contested & inc_on_ballot, out_share - base_share, NA_real_)]
    inset <- U$treated == TRUE | U$unit_id %in% MC26$control_unit
    UXT <- copy(U); UXT[, ext_source := fifelse(is.na(out_winner), NA_character_, fifelse(held_incomplete, "official_not_final", "official_final"))]
    xc <- c("out_winner", "out_winner_party", "out_total", "out_share", "inc_on_ballot", "open_seat", "defeated", "out_contested", "d_share")
    take <- if (is.null(UW)) character() else intersect(UXT[is.na(out_winner)]$unit_id, UW[!is.na(out_winner)]$unit_id)
    if (length(take)) { i_ <- match(take, UXT$unit_id); j_ <- match(take, UW$unit_id); for (cn in xc) set(UXT, i_, cn, UW[[cn]][j_]); set(UXT, i_, "ext_source", "compiled") }
    UXT[, ext_page := NA_character_]; if (length(take)) { pg_ <- unique(WX[keep == TRUE, .(st, office, dist = methods::as(dist, class(U26$dist)[1]), title, revision_id, last_edited, cited)])[, .SD[1], by = .(st, office, dist)]; m_ <- merge(UXT[unit_id %in% take, .(unit_id, st, office, dist)], pg_, by = c("st", "office", "dist"), all.x = TRUE); UXT[match(m_$unit_id, unit_id), ext_page := paste0(m_$title, " (revision ", m_$revision_id, ", last edited ", m_$last_edited, "; the table cites ", fifelse(nzchar(m_$cited), m_$cited, "no source"), ")")]; UXT[match(m_$unit_id, unit_id), ext_cited := m_$cited] }
    # what the table of a compiled seat cites: an official site (a host ending .gov or .state.xx.us, or the South Carolina results host), another site, or nothing. A record: the seat enters the extended line either way (E0), and the cells count the pairs resting on a table that cites no official site
    if (!("ext_cited" %in% names(UXT))) UXT[, ext_cited := NA_character_]
    wk_cites <- function(u) fifelse(is.na(u), NA_character_, fifelse(!grepl("^https?://", u), "no source cited", fifelse(grepl("^https?://[^/]*(\\.gov|\\.state\\.[a-z]{2}\\.us|enr-scvotes\\.org)(/|$)", u), "official site", "other site (not official)")))   # a host ending .gov or .state.xx.us, or the South Carolina results host; any other host (a news site, a commercial service such as multistate.us) is not official
    UXT[, ext_cites := fifelse(ext_source %in% "compiled", wk_cites(fcoalesce(ext_cited, "")), NA_character_)]
    # Round 14: which compilation a compiled seat rests on. A seat of the OpenElections file carries the file as its source text.
    OE_CITES <- "OpenElections file (built from the state's export, by its commit message)"
    OE_LABEL <- "OpenElections, openelections-data-ok, 2026/20261103__ok__general__county.csv (commit 08b3524d4f of 2026-11-22, as the operator recorded on 2026-11-28; the operator's copy, uploads/D101)"
    oe_units <- if (is.null(OE)) character() else intersect(take, merge(U26[, .(unit_id, st, office, dist)], unique(OE$res[, .(st, office, dist)]), by = c("st", "office", "dist"))$unit_id)
    UXT[, ext_kind := fifelse(is.na(ext_source), NA_character_, fifelse(ext_source == "compiled", fifelse(unit_id %in% oe_units, "openelections", "wikipedia"), "official"))]
    UXT[unit_id %in% oe_units, `:=`(ext_page = OE_LABEL, ext_cites = OE_CITES)]
    XS <- UXT[inset, .(unit_id, st, treated, party, contested_unit, incumbent, ext_source = fcoalesce(ext_source, "unread"), out_winner, out_winner_party, out_total, share_2026 = out_share, inc_on_ballot, open_seat, defeated, out_contested, lines_same, base_contested, base_share, change_points = d_share * 100, held_incomplete, held_incomplete_district, compiled_table_cites = ext_cites, compiled_from = ext_page)][order(-treated, unit_id)]
    fwrite(XS, file.path(OUT, "extended_units_2026.csv"))
    cat("EXTENDED LINE: seats by source (treated seats; primary controls):\n"); print(dcast(XS[, .N, by = .(ext_source, treated)], ext_source ~ treated, value.var = "N", fill = 0L))
    cat("EXTENDED LINE: seats taken from the compilation:\n"); nx("ext_compiled_seats_citing_official_n", nrow(XS[ext_source == "compiled" & compiled_table_cites %in% "official site"]), "units", "Seats taken from the compilation (treated seats and primary controls) whose Wikipedia table cites an official site (a host ending .gov or .state.xx.us, or a state results host)"); nx("ext_compiled_seats_not_citing_official_n", nrow(XS[ext_source == "compiled" & !(compiled_table_cites %in% c("official site", OE_CITES))]), "units", paste0("Seats taken from the compilation whose Wikipedia table cites a news site, a commercial service or another site, or no source: ", paste(XS[ext_source == "compiled" & !(compiled_table_cites %in% c("official site", OE_CITES))]$unit_id, collapse = ", ")))
    print(XS[ext_source == "compiled", .(unit_id, treated, cites = substr(compiled_table_cites, 1, 14), incumbent = substr(incumbent, 1, 22), party, winner = substr(out_winner, 1, 22), out_winner_party, share = round(share_2026 * 100, 2), change = round(change_points, 2), defeated, open_seat)], nrows = 200)
    cat("EXTENDED LINE: treated seats and primary controls with no count from any source (unread):\n"); print(XS[ext_source == "unread", .(unit_id, treated, incumbent)], nrows = 200)
    # the derived table of the compiled counts (open data: the seats of the run only)
    CC <- merge(WX[keep == TRUE & !is.na(dist), .(st, office, dist = methods::as(dist, class(U26$dist)[1]), candidate, party_as_written = party_raw, party, votes, write_in_line = writein, table_has_all_votes = has_votes, page_title = title, revision_id, last_edited, table_caption = box_title, source_cited_by_table = cited, role)], U[inset, .(st, office, dist, unit_id, treated)], by = c("st", "office", "dist"))
    CC <- merge(CC, UXT[, .(unit_id, used_in_extended_line = ext_source %in% "compiled")], by = "unit_id")[order(st, office, dist, -votes)]
    fwrite(CC[, .(unit_id, treated, st, office, dist, candidate, party_as_written, party, votes, write_in_line, table_has_all_votes, used_in_extended_line, role, page_title, revision_id, last_edited, table_caption, source_cited_by_table)], "substack/data/open/wikipedia_2026_compiled_counts.csv")
    nx("ext_wiki_pages_asked_n", nrow(WP), "pages", "Wikipedia election pages asked for by title (article pages, /wiki/<Title>; output/wikipedia_pages_2026.csv)")
    nx("ext_wiki_pages_read_n", nrow(WPR), "pages", "Wikipedia election pages read, each with its revision id and the time of its last edit recorded")
    nx("ext_wiki_pages_read_blocked_states_n", nrow(WPR[role == "blocked"]), "pages", "Wikipedia election pages read for the five states whose official results sites refuse the script (Michigan, Oklahoma, Pennsylvania, Wisconsin, New York)")
    nx("ext_wiki_pages_read_check_states_n", nrow(WPR[role == "check"]), "pages", "Wikipedia election pages read for states with a complete official file (the check of the compilation)")
    nx("ext_wiki_districts_with_votes_n", nrow(unique(WRES[, .(st, office, dist)])), "districts", "Districts whose general-election result table on a Wikipedia page read gives a vote total for each listed candidate")
    nx("ext_members_elect_lists_read_n", 0L, "lists", "Official lists of members-elect read (the Clerk of the U.S. House and the legislatures of the five blocked states): none was found on the pages the code could read on 2026-11-16 (output/members_elect_search_2026.csv), so no defeat outcome rests on a list", "members_elect_search_2026.csv")
    for (tf in c(TRUE, FALSE)) for (s_ in c("official_final", "official_not_final", "compiled", "unread")) nx(sprintf("ext_%s_%s_n", if (tf) "treated" else "controls", s_), nrow(XS[treated == tf & ext_source == s_]), "units",
      sprintf("%s by the source of the 2026 count: %s", if (tf) "Treated seats (of 76)" else "Primary matched controls", c(official_final = "an official count from a state that passes step 1 (the seats of the pre-registered comparison)", official_not_final = "an official count, state file or county files, from a state held out under W20, W25, W36 or W55 (a count that is not final)", compiled = "the compilation (Wikipedia's district result table; not an official file)", unread = "no source gives vote totals: unread")[[s_]]), "2026 results,D89")
    for (s_ in c("MI", "OK", "PA", "WI", "NY")) { nx(sprintf("ext_compiled_treated_%s_n", tolower(s_)), nrow(XS[treated == TRUE & st == s_ & ext_source == "compiled"]), "units", sprintf("Treated seats of %s whose 2026 count is taken from the compilation (Wikipedia), of %d treated seats in the state", s_, nrow(XS[treated == TRUE & st == s_])))
      nx(sprintf("ext_compiled_controls_%s_n", tolower(s_)), nrow(XS[treated == FALSE & st == s_ & ext_source == "compiled"]), "units", sprintf("Primary matched controls of %s whose 2026 count is taken from the compilation (Wikipedia), of %d controls in the state", s_, nrow(XS[treated == FALSE & st == s_]))) }
    # ---- the check of the compilation (R34 c): the seats an official complete file also gives ----
    CK <- if (is.null(UW)) data.table() else merge(U[inset & !is.na(out_winner) & held_incomplete == FALSE, .(unit_id, st, treated, incumbent, off_winner = out_winner, off_party = out_winner_party, off_total = out_total, off_share = out_share, off_change = d_share, off_defeated = defeated)],
                                                    UW[!is.na(out_winner), .(unit_id, wk_winner = out_winner, wk_party = out_winner_party, wk_total = out_total, wk_share = out_share, wk_change = d_share, wk_defeated = defeated)], by = "unit_id")
    if (nrow(CK)) { CK[, `:=`(share_diff_points = (wk_share - off_share) * 100, total_ratio = wk_total / off_total, same_winner_party = wk_party == off_party, same_winner_surname = last_name(wk_winner) == last_name(off_winner), same_defeat = wk_defeated == off_defeated)]
      pgk <- unique(WX[keep == TRUE, .(st, office, dist = methods::as(dist, class(U26$dist)[1]), title, revision_id, cited)])[, .SD[1], by = .(st, office, dist)]; CK <- merge(CK, merge(U[, .(unit_id, st, office, dist)], pgk, by = c("st", "office", "dist"))[, .(unit_id, page_title = title, revision_id, source_cited_by_table = cited)], by = "unit_id", all.x = TRUE)[order(-abs(share_diff_points))]
      cat("CHECK OF THE COMPILATION (R34 c): seats that an official complete file and a Wikipedia table both give:", nrow(CK), "\n"); print(CK[, .(unit_id, off_share = round(off_share * 100, 3), wk_share = round(wk_share * 100, 3), diff = round(share_diff_points, 3), total_ratio = round(total_ratio, 4), same_winner_party, same_winner_surname, same_defeat)], nrows = 300) }
    fwrite(CK, file.path(OUT, "wikipedia_check_2026.csv"))
    ckd <- if (nrow(CK)) CK[!is.na(share_diff_points)] else data.table(share_diff_points = numeric())
    nc_ <- function(id, value, unit, description) nx(id, value, unit, paste("CHECK OF THE COMPILATION against the official complete files (it shows whether Wikipedia's tables matched the official counts where both exist, at the two reading times; it does not show that the tables of the blocked states are right, nor that either count is final):", description), "D89,2026 results")
    nc_("wikichk_seats_compared_n", nrow(CK), "units", "treated seats and primary controls of the scored states that a Wikipedia result table also gives with vote totals")
    nc_("wikichk_states_n", if (nrow(CK)) uniqueN(CK$st) else 0L, "states", "scored states with at least one seat compared")
    nc_("wikichk_seats_official_not_in_compilation_n", nrow(U[inset & !is.na(out_winner) & held_incomplete == FALSE]) - nrow(CK), "units", "treated seats and primary controls of the scored states that no Wikipedia table read gives with vote totals (not compared)")
    nc_("wikichk_winner_party_agree_n", if (nrow(CK)) sum(CK$same_winner_party, na.rm = TRUE) else 0L, "units", "seats whose winner has the same party in both sources")
    nc_("wikichk_winner_party_disagree_n", if (nrow(CK)) sum(!CK$same_winner_party, na.rm = TRUE) else 0L, "units", "seats whose winner has a different party in the two sources")
    nc_("wikichk_defeat_agree_n", if (nrow(CK)) sum(CK$same_defeat, na.rm = TRUE) else 0L, "units", "seats with the same defeat outcome in both sources")
    nc_("wikichk_defeat_disagree_n", if (nrow(CK)) sum(!CK$same_defeat, na.rm = TRUE) else 0L, "units", "seats with a different defeat outcome in the two sources")
    nc_("wikichk_share_compared_n", nrow(ckd), "units", "seats with an incumbent's share in both sources")
    # D31 (review_analysis_v13.md, ruling W73 point 4; revise round 9): the id below counts shares that agree to WITHIN 0.005 points,
    # not identical shares; its value and its computation are unchanged and its label now says so. The identical shares get their own id.
    nc_("wikichk_share_identical_n", sum(abs(ckd$share_diff_points) < 0.005), "units", "seats whose incumbent's share agrees to within 0.005 points (an absolute difference under 0.005 points). The id's name says identical, which is true only of the seats counted by wikichk_share_exactly_identical_n; label corrected in revise round 9 (D31), value and computation unchanged")
    nc_("wikichk_share_exactly_identical_n", sum(abs(ckd$share_diff_points) < 1e-9), "units", "seats whose incumbent's share is identical in the two sources (the same votes for the incumbent and the same total; a difference under 0.000000001 points). New id of revise round 9 (D31)")
    nc_("wikichk_share_identical_cite_official_n", if (nrow(ckd) && "source_cited_by_table" %in% names(ckd)) sum(abs(ckd$share_diff_points) < 1e-9 & wk_cites(ckd$source_cited_by_table) %in% "official site") else NA_integer_, "units", "of the seats whose incumbent's share is identical in the two sources, those whose Wikipedia table cites an official site (the classifier of the compiled seats, wk_cites: a host ending .gov or .state.xx.us, or the South Carolina results host). New id of revise round 9 (D31). The first run of 2026-11-21 compared the cited address with the words 'official site' and wrote 0, which was wrong; corrected before the run of record")
    nc_("wikichk_share_diff_gt_0p1_n", sum(abs(ckd$share_diff_points) > 0.1), "units", "seats whose incumbent's share differs by more than 0.1 points")
    nc_("wikichk_share_diff_gt_1_n", sum(abs(ckd$share_diff_points) > 1), "units", "seats whose incumbent's share differs by more than 1 point")
    nc_("wikichk_share_mean_abs_diff", if (nrow(ckd)) mean(abs(ckd$share_diff_points)) else NA_real_, "percentage points", "mean absolute difference of the incumbent's share")
    nc_("wikichk_share_max_abs_diff", if (nrow(ckd)) max(abs(ckd$share_diff_points)) else NA_real_, "percentage points", "largest absolute difference of the incumbent's share")
    nc_("wikichk_share_mean_diff", if (nrow(ckd)) mean(ckd$share_diff_points) else NA_real_, "percentage points", "mean signed difference of the incumbent's share (Wikipedia minus official)")
    # ---- the cells: the primary's estimator and interval, on all sources and without the compiled seats ----
    UXN <- copy(UXT); UXN[ext_source %in% "compiled", `:=`(d_share = NA_real_, defeated = NA)]
    # a third version, added at 15:32 UTC on 2026-11-16 after the first two were seen (NOTES.md E0, fourth addendum): the compiled
    # seats whose table cites no official site leave; the compiled seats whose table cites an official site stay
    UXO <- copy(UXT); UXO[ext_source %in% "compiled" & !(ext_cites %in% "official site"), `:=`(d_share = NA_real_, defeated = NA)]
    ext_pairs <- function(UU) { u <- UU[!is.na(d_share)]; tr <- u[treated == TRUE]
      rbindlist(lapply(seq_len(nrow(tr)), function(i) { cc <- u[unit_id %in% MC26[treated_unit == tr$unit_id[i]]$control_unit]; if (!nrow(cc)) return(NULL)
        data.table(unit_id = tr$unit_id[i], st = tr$st[i], party = tr$party[i], contested_unit = tr$contested_unit[i], incumbent = tr$incumbent[i], source_treated = tr$ext_source[i], change_treated_points = tr$d_share[i] * 100, change_controls_mean_points = mean(cc$d_share) * 100, n_controls_with_change = nrow(cc), controls = paste(cc$unit_id, collapse = " "), control_sources = paste(cc$ext_source, collapse = " "),
                   rests_on_compiled = tr$ext_source[i] == "compiled" || any(cc$ext_source == "compiled"), rests_on_compiled_not_citing_official = any(c(tr$ext_cites[i], cc$ext_cites) %in% c("no source cited", "other site (not official)")), rests_on_not_final = tr$ext_source[i] == "official_not_final" || any(cc$ext_source == "official_not_final"), pair_difference_points = (tr$d_share[i] - mean(cc$d_share)) * 100) }), fill = TRUE) }
    XL <- list(); XD <- list(); XPall <- NULL
    for (v in c("all", "nocomp", "compoff")) { UU <- if (v == "all") UXT else if (v == "nocomp") UXN else UXO; EXv <- pair_estimates(UU, MC26, "d_share", c(all = "EXTENDED LINE, all sources", nocomp = "EXTENDED LINE, without the compiled seats", compoff = "EXTENDED LINE, without the compiled seats whose table cites no official site")[[v]]); PRv <- ext_pairs(UU); if (v == "all") XPall <- PRv
      if (is.null(PRv) || !nrow(PRv)) PRv <- data.table(unit_id = character(), party = character(), contested_unit = character(), rests_on_compiled = logical(), rests_on_compiled_not_citing_official = logical(), rests_on_not_final = logical(), pair_difference_points = numeric(), source_treated = character())
      EXv[, `:=`(pairs_resting_on_compiled = mapply(function(p, s) nrow(PRv[(p == "pooled" | party == p) & (s == "all" | contested_unit == s) & rests_on_compiled == TRUE]), party, split), pairs_resting_on_not_final = mapply(function(p, s) nrow(PRv[(p == "pooled" | party == p) & (s == "all" | contested_unit == s) & rests_on_not_final == TRUE]), party, split), pairs_resting_on_compiled_not_citing_official = mapply(function(p, s) nrow(PRv[(p == "pooled" | party == p) & (s == "all" | contested_unit == s) & rests_on_compiled_not_citing_official == TRUE]), party, split),
                 pairs_all_official_final = mapply(function(p, s) nrow(PRv[(p == "pooled" | party == p) & (s == "all" | contested_unit == s) & !rests_on_compiled & !rests_on_not_final]), party, split), recomputed_from_pairs = mapply(function(p, s) { d <- PRv[(p == "pooled" | party == p) & (s == "all" | contested_unit == s)]$pair_difference_points; if (length(d)) mean(d) else NA_real_ }, party, split), version = v)]
      stopifnot(all(abs(EXv$estimate_pct - EXv$recomputed_from_pairs) < 1e-8 | is.na(EXv$estimate_pct)))
      XL[[v]] <- EXv; pre <- c(all = "ext_", nocomp = "ext_nocomp_", compoff = "ext_compoff_")[[v]]; vt <- c(all = "all sources (official final, official not final, compiled)", nocomp = "WITHOUT the compiled seats (official counts only, final or not)", compoff = "WITHOUT the compiled seats whose Wikipedia table cites no official site (a version added after the first two were seen)")[[v]]
      for (i in which((EXv$party == "pooled") | EXv$split == "all")) { e <- EXv[i]; tag <- paste0(pre, "dshare_", tolower(e$party), "_", e$split); cl <- paste0(e$party, ", ", e$split)
        if (is.na(e$n_treated) || e$n_treated == 0) { nx(paste0(tag, "_n"), 0L, "units", sprintf("Treated seats in pairs, %s, %s: none, so no estimate for this cell", cl, vt), "2026 results,D89"); next }
        nx(paste0(tag, "_est"), e$estimate_pct, "percentage points", sprintf("Treated minus matched-control change in the incumbent's vote share to 2026, the primary's estimator on the frozen list and controls, %s, %s. Descriptive; no pre-registered reading applies to it", cl, vt), "2026 results,D89")
        nx(paste0(tag, "_n"), e$n_treated, "units", sprintf("Treated seats in pairs behind that estimate, %s, %s", cl, vt), "2026 results,D89")
        if (e$n_treated >= 20 && !is.na(e$ci90_low)) { nx(paste0(tag, "_ci_low"), e$ci90_low, "percentage points", sprintf("90 percent t-interval over the pair differences, lower bound (the interval the specification defines for a cell of 20 seats or more), %s, %s", cl, vt), "2026 results,D89"); nx(paste0(tag, "_ci_high"), e$ci90_high, "percentage points", sprintf("90 percent t-interval over the pair differences, upper bound, %s, %s", cl, vt), "2026 results,D89") }
        nx(paste0(tag, "_pairs_compiled_n"), e$pairs_resting_on_compiled, "units", sprintf("Of those pairs, the pairs resting on the compilation (the treated seat or a control with a change takes its count from Wikipedia), %s, %s", cl, vt), "2026 results,D89")
        nx(paste0(tag, "_pairs_compiled_unofficial_cite_n"), e$pairs_resting_on_compiled_not_citing_official, "units", sprintf("Of those pairs, the pairs resting on a Wikipedia table that cites no official site (a news site or another site, or no source), %s, %s", cl, vt), "2026 results,D89")
        nx(paste0(tag, "_pairs_not_final_n"), e$pairs_resting_on_not_final, "units", sprintf("Of those pairs, the pairs resting on an official count that is not final (the treated seat or a control with a change is in a state held out under step 1), %s, %s", cl, vt), "2026 results,D89") }
      DRv <- defeat_rates(UU, MC26); uu <- UU[!is.na(defeated)]
      DRv[, `:=`(treated_compiled = vapply(party, function(p) nrow(uu[treated == TRUE & (p == "pooled" | party == p) & ext_source == "compiled"]), 1L), treated_not_final = vapply(party, function(p) nrow(uu[treated == TRUE & (p == "pooled" | party == p) & ext_source == "official_not_final"]), 1L),
                 controls_compiled = vapply(party, function(p) nrow(uu[unit_id %in% MC26[treated_unit %in% uu[treated == TRUE & (p == "pooled" | party == p)]$unit_id]$control_unit & ext_source == "compiled"]), 1L), controls_not_final = vapply(party, function(p) nrow(uu[unit_id %in% MC26[treated_unit %in% uu[treated == TRUE & (p == "pooled" | party == p)]$unit_id]$control_unit & ext_source == "official_not_final"]), 1L), version = v)]
      XD[[v]] <- DRv
      for (i in seq_len(nrow(DRv))) { e <- DRv[i]; p <- tolower(e$party)
        nx(paste0(pre, "defeated_treated_", p, "_n"), e$n_treated_defeated, "units", sprintf("Treated incumbents (or incumbent parties) defeated in 2026 by the count read, %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "treated_scored_", p, "_n"), e$n_treated, "units", sprintf("Treated seats scored for defeat, %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "defeated_treated_", p), e$treated_defeated_pct, "percent", sprintf("Share of treated incumbents (or incumbent parties) defeated in 2026 by the count read, %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "defeated_control_", p, "_n"), e$n_controls_defeated, "units", sprintf("Matched-control incumbents defeated in 2026 by the count read, %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "controls_scored_", p, "_n"), e$n_controls, "units", sprintf("Matched controls scored for defeat, %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "defeated_control_", p), e$control_defeated_pct, "percent", sprintf("Share of matched-control incumbents defeated in 2026 by the count read, %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "treated_scored_", p, "_compiled_n"), e$treated_compiled, "units", sprintf("Of the treated seats scored for defeat, those whose outcome rests on the compilation (Wikipedia), %s, %s", e$party, vt), "2026 results,D89")
        nx(paste0(pre, "treated_scored_", p, "_not_final_n"), e$treated_not_final, "units", sprintf("Of the treated seats scored for defeat, those whose outcome rests on an official count that is not final, %s, %s", e$party, vt), "2026 results,D89") } }
    XLT <- rbindlist(XL, fill = TRUE)[, .(version, party, split, n_treated, n_controls, treated_mean_pct, control_mean_pct, estimate_pct, se_pct, ci90_low, ci90_high, interval_reported = n_treated >= 20, pairs_resting_on_compiled, pairs_resting_on_compiled_not_citing_official, pairs_resting_on_not_final, pairs_all_official_final)]
    fwrite(XLT, file.path(OUT, "extended_line_2026.csv")); fwrite(rbindlist(XD, fill = TRUE), file.path(OUT, "extended_defeats_2026.csv")); if (!is.null(XPall) && nrow(XPall)) fwrite(XPall[order(-pair_difference_points)], file.path(OUT, "extended_pairs_2026.csv"))
    cat("EXTENDED LINE (not pre-registered), every cell, both versions:\n"); print(XLT[, .(version, party, split, n = n_treated, est = round(estimate_pct, 3), ci_low = round(ci90_low, 3), ci_high = round(ci90_high, 3), compiled = pairs_resting_on_compiled, comp_unoff_cite = pairs_resting_on_compiled_not_citing_official, not_final = pairs_resting_on_not_final, final = pairs_all_official_final)], nrows = 40)
    cat("EXTENDED LINE, defeats:\n"); print(rbindlist(XD, fill = TRUE)); if (!is.null(XPall) && nrow(XPall)) { cat("EXTENDED LINE, the pairs (all sources):\n"); print(XPall[order(-pair_difference_points), .(unit_id, party, contested_unit, source_treated, treated = round(change_treated_points, 2), controls = round(change_controls_mean_points, 2), n_c = n_controls_with_change, compiled = rests_on_compiled, unoff_cite = rests_on_compiled_not_citing_official, not_final = rests_on_not_final, diff = round(pair_difference_points, 2))], nrows = 100) }
    # disagreements between a compiled count and an official count that is not final, for seats both give (a record; the official count is used)
    BO <- if (is.null(UW)) data.table() else merge(U[inset & !is.na(out_winner) & held_incomplete == TRUE, .(unit_id, off_winner_party = out_winner_party, off_share = out_share, off_defeated = defeated)], UW[!is.na(out_winner), .(unit_id, wk_winner_party = out_winner_party, wk_share = out_share, wk_defeated = defeated)], by = "unit_id")
    nx("ext_not_final_seats_also_compiled_n", nrow(BO), "units", "Seats with an official count that is not final for which a Wikipedia table read also gives vote totals (the official count is used, as the order of sources says)", "2026 results,D89")
    nx("ext_not_final_vs_compiled_defeat_disagree_n", if (nrow(BO)) sum(BO$off_defeated != BO$wk_defeated, na.rm = TRUE) else 0L, "units", "Of those seats, the seats whose defeat outcome differs between the official count that is not final and the Wikipedia table", "2026 results,D89")
    if (nrow(BO)) { cat("EXTENDED LINE: seats with an official count that is not final and a Wikipedia table (the official count is used):\n"); print(BO[, .(unit_id, off_winner_party, wk_winner_party, off_share = round(off_share * 100, 2), wk_share = round(wk_share * 100, 2), off_defeated, wk_defeated)], nrows = 100) }
    # ---- Revise round 12 (2026-11-24; analysis requests R41, R43 and R42; rulings W89 and W91). Additions only: the cells above
    #      are computed as before (specification E0, Wikipedia tables as read on 2026-11-16). Texas Senate district 19
    #      (TX:upper:19) is the largest pair; the same estimator and interval are run again with that one treated seat left out.
    TX19 <- "TX:upper:19"; PR30 <- XPall; PR25 <- ext_pairs(UXN)
    n12 <- function(id, value, unit, description) nx(id, value, unit, paste("Revise round 12.", description), "2026 results,D89")
    E12 <- list()
    if (!is.null(PR30) && nrow(PR30) && TX19 %in% PR30$unit_id) {
      vlab <- c(all = "all sources (official final, official not final, Wikipedia)", nocomp = "WITHOUT the Wikipedia seats")
      for (v in c("all", "nocomp")) { UU <- copy(if (v == "all") UXT else UXN); UU[unit_id == TX19, d_share := NA_real_]
        Ev <- pair_estimates(UU, MC26, "d_share", paste0("EXTENDED LINE without ", TX19, ", ", vlab[[v]])); E12[[v]] <- Ev; pre <- c(all = "ext_notx19_", nocomp = "ext_nocomp_notx19_")[[v]]
        for (i in which(Ev$party == "pooled" | Ev$split == "all")) { e <- Ev[i]; if (is.na(e$n_treated) || e$n_treated == 0) next; tag <- paste0(pre, "dshare_", tolower(e$party), "_", e$split); cl <- paste0(e$party, ", ", e$split)
          n12(paste0(tag, "_est"), e$estimate_pct, "percentage points", sprintf("Treated minus matched-control change in the incumbent's vote share to 2026 WITHOUT the pair of Texas Senate district 19 (TX:upper:19, the largest pair difference), the same estimator on the frozen list and controls, %s, %s. Descriptive", cl, vlab[[v]]))
          n12(paste0(tag, "_n"), e$n_treated, "units", sprintf("Treated seats in pairs behind that estimate (without TX:upper:19), %s, %s", cl, vlab[[v]]))
          if (e$n_treated >= 20 && !is.na(e$ci90_low)) { n12(paste0(tag, "_ci_low"), e$ci90_low, "percentage points", sprintf("90 percent t-interval over the pair differences, lower bound (the interval the specification defines for a cell of 20 seats or more), without TX:upper:19, %s, %s", cl, vlab[[v]])); n12(paste0(tag, "_ci_high"), e$ci90_high, "percentage points", sprintf("90 percent t-interval over the pair differences, upper bound, without TX:upper:19, %s, %s", cl, vlab[[v]])) } }
        print(Ev[, .(measure, party, split, n = n_treated, est = round(estimate_pct, 4), ci_low = round(ci90_low, 4), ci_high = round(ci90_high, 4))]) }
      for (v in c("all", "nocomp")) { PR <- if (v == "all") PR30 else PR25; d <- PR$pair_difference_points; pre <- c(all = "ext_", nocomp = "ext_nocomp_")[[v]]; tx <- PR[unit_id == TX19]$pair_difference_points; nn <- length(d)
        n12(paste0(pre, "pairs_positive_n"), sum(d > 0), "units", sprintf("Of the %d pair differences, %s: the pairs in which the treated incumbent's share change is above the mean of its controls", nn, vlab[[v]]))
        n12(paste0(pre, "pairs_negative_n"), sum(d < 0), "units", sprintf("Of the %d pair differences, %s: the pairs in which the treated incumbent's share change is below the mean of its controls", nn, vlab[[v]]))
        n12(paste0(pre, "pairs_median_diff"), stats::median(d), "percentage points", sprintf("Median of the %d pair differences, %s", nn, vlab[[v]]))
        n12(paste0(pre, "pairs_sum_diff"), sum(d), "percentage points", sprintf("Sum of the %d pair differences, %s (the pooled estimate times the number of pairs)", nn, vlab[[v]]))
        if (length(tx) == 1) { n12(paste0(pre, "tx19_share_of_sum_pct"), 100 * tx / sum(d), "percent", sprintf("The pair difference of Texas Senate district 19 (TX:upper:19, %+.4f points, an official final count) as a percentage of the summed difference of the %d pairs, %s; above 100 means the other pairs sum to less than zero", tx, nn, vlab[[v]]))
          n12(paste0(pre, "pairs_sum_diff_without_tx19"), sum(d) - tx, "percentage points", sprintf("Sum of the other %d pair differences (without TX:upper:19), %s", nn - 1L, vlab[[v]])) } }
      n12("ext_tx19_pair_difference", PR30[unit_id == TX19]$pair_difference_points, "percentage points", "The pair difference of Texas Senate district 19 (TX:upper:19; Democratic incumbent, contested project, three controls; official final counts)")
      # -- R42 (review_post_v16.md section 2.5 point 5): the chart of the 30-pair comparison, in the place of chart 1 --
      cx <- function(E, p, s) E[party == p & split == s]; xa <- XL[["all"]]; xn <- XL[["nocomp"]]; pcount <- function(PR, f = TRUE) c(nf = sum(PR[f]$rests_on_not_final), wk = sum(PR[f]$rests_on_compiled))
      rowc <- function(lab, e, cnt) data.table(cell = lab, n_pairs = e$n_treated, estimate_pct = e$estimate_pct, ci90_low = if (e$n_treated >= 20) e$ci90_low else NA_real_, ci90_high = if (e$n_treated >= 20) e$ci90_high else NA_real_, interval_shown = e$n_treated >= 20 && !is.na(e$ci90_low), pairs_on_unfinished_counts = cnt[["nf"]], pairs_on_wikipedia_tables = cnt[["wk"]])
      CH <- rbind(rowc("All pairs", cx(xa, "pooled", "all"), pcount(PR30)),
                  rowc("Without Texas Senate 19", cx(E12[["all"]], "pooled", "all"), pcount(PR30, PR30$unit_id != TX19)),
                  rowc("Without the Wikipedia seats", cx(xn, "pooled", "all"), pcount(PR25)),
                  rowc("Contested projects", cx(xa, "pooled", "contested"), pcount(PR30, PR30$contested_unit == "contested")),
                  rowc("Quiet projects", cx(xa, "pooled", "quiet"), pcount(PR30, PR30$contested_unit == "quiet")),
                  rowc("Democratic incumbents", cx(xa, "DEMOCRAT", "all"), pcount(PR30, PR30$party == "DEMOCRAT")),
                  rowc("Republican incumbents", cx(xa, "REPUBLICAN", "all"), pcount(PR30, PR30$party == "REPUBLICAN")))
      p0 <- CH[1]; day_ <- trimws(format(Sys.time(), "%e %B %Y", tz = "UTC"))
      lead <- if (isTRUE(p0$interval_shown) && p0$ci90_low < 0 && p0$ci90_high > 0) "No clear vote penalty near new data centers" else if (isTRUE(p0$interval_shown) && p0$ci90_high <= 0) "Incumbents near new data centers did worse than matched incumbents" else if (isTRUE(p0$interval_shown)) "Incumbents near new data centers did better than matched incumbents" else "Incumbents near new data centers against matched incumbents"
      t1x <- if (isTRUE(p0$interval_shown)) sprintf("%s: %+.1f points over %d pairs (90%% interval %+.1f to %+.1f); %d pairs rest on unfinished counts, %d on Wikipedia tables", lead, p0$estimate_pct, p0$n_pairs, p0$ci90_low, p0$ci90_high, p0$pairs_on_unfinished_counts, p0$pairs_on_wikipedia_tables) else sprintf("%s: %+.1f points over %d pairs (too few pairs for an interval); %d pairs rest on unfinished counts, %d on Wikipedia tables", lead, p0$estimate_pct, p0$n_pairs, p0$pairs_on_unfinished_counts, p0$pairs_on_wikipedia_tables)
      CHp <- copy(CH); CHp[, `:=`(lab = sprintf("%+.1f (%d pairs)", estimate_pct, n_pairs), cellf = factor(cell, levels = rev(cell)))]
      g1x <- ggplot(CHp, aes(x = estimate_pct, y = cellf)) + geom_vline(xintercept = 0, colour = "grey40") +
        geom_errorbarh(aes(xmin = ci90_low, xmax = ci90_high), height = 0.22, colour = "#1f4e79", na.rm = TRUE) +
        geom_point(size = 4, colour = "#1f4e79") + geom_text(aes(label = lab), nudge_y = 0.32, vjust = 0, size = 4.2) +
        scale_x_continuous(expand = expansion(mult = 0.25)) + scale_y_discrete(expand = expansion(add = c(0.5, 0.9))) +
        labs(title = paste(strwrap(t1x, 60), collapse = "\n"),
             subtitle = paste(strwrap(sprintf("Change in the incumbent's vote share to 2026, seats near a new data center minus their matched controls (percentage points). Lines: 90%% intervals, drawn only for groups of 20 pairs or more. Preliminary: counts as read by %s.", day_), 92), collapse = "\n"),
             x = "Difference from matched controls (percentage points)", y = NULL,
             caption = paste(strwrap(sprintf("Source: official 2026 results files and feeds of state and county election offices, read to %s (%d pairs on counts not yet final); Wikipedia district result tables read on 16 November 2026 (%d pairs); MEDSL 2022 and 2024 precinct returns; House Clerk 2024 statistics; Epoch AI data centers; author's matching.", day_, p0$pairs_on_unfinished_counts, p0$pairs_on_wikipedia_tables), 100), collapse = "\n")) +
        theme_post + theme(plot.title = element_text(size = 16), plot.subtitle = element_text(size = 11.5), axis.title.x = element_text(size = 13))
      # Round 14 (R51): chart 1 is drawn by block 11f below (the main comparison under the sources rule of 28 November). The round 12
      # drawing (its row without the Wikipedia seats, its title naming the pairs on Wikipedia tables) is not saved any more, and the
      # id chart1_pairs_n gives way to m14_chart1_pairs_n. The table CH is still printed as the record of the round 12 layout.
      cat("R42 (round 12 layout, not drawn since round 14): the table behind the former chart 1:\n"); print(CH)
    } else cat("Revise round 12: TX:upper:19 is not among the pairs of the wider count; R41, R43 and R42 not computed\n")
    # ===============================================================================================================
    # 11f. Revise round 14 (2026-11-28; substack/post/analysis_requests.md R50 and R51; BRIEF section 8, last bullet): THE MAIN
    #      COMPARISON under the sources rule of 28 November. The operator ruled that Wikipedia's result tables and the
    #      operator's OpenElections files are accepted sources, so their seats enter like any other seat and no separate line is
    #      kept. The comparison is the one computed above (the estimator, the frozen list, the matched controls, the cells and the
    #      interval rule of E0), with the order of sources of NOTES.md J0.1, which was written and committed before this code ran.
    #      This block adds the ids a post prints (prefix m14_), each seat's source (output/seat_sources_2026.csv), one id per
    #      source link, the checks of the compilations, and chart 1. Not pre-registered: the comparison was chosen after the count.
    # ===============================================================================================================
    L14 <- grep("L14 <- grep(", script_lines, fixed = TRUE)[1]
    n14 <- function(id, value, unit, description, dataset = "2026 results,D89,D100,D101") num(id, value, unit, paste("MAIN COMPARISON (round 14; sources rule of 28 November 2026: official counts first, then the operator's OpenElections file for Oklahoma, then Wikipedia's district result tables; chosen after the count, not pre-registered).", description), dataset, line = L14)
    xa14 <- XL[["all"]]; P14 <- copy(XPall); day14 <- trimws(format(Sys.time(), "%e %B %Y", tz = "UTC"))
    if (!is.null(P14) && nrow(P14)) {
      src_of <- function(ids) { u <- UXT[match(ids, unit_id)]; fifelse(u$ext_source %in% "compiled", u$ext_kind, u$ext_source) }
      P14[, `:=`(kind_treated = src_of(unit_id), kinds_controls = vapply(strsplit(controls, " ", fixed = TRUE), function(z) paste(src_of(z), collapse = " "), ""))]
      P14[, `:=`(rests_on_wikipedia = grepl("wikipedia", paste(kind_treated, kinds_controls)), rests_on_openelections = grepl("openelections", paste(kind_treated, kinds_controls)), all_official_final = !grepl("wikipedia|openelections|official_not_final", paste(kind_treated, kinds_controls)))]
      fwrite(P14[order(-pair_difference_points), .(unit_id, st, party, contested_unit, incumbent, source_treated = kind_treated, change_treated_points, change_controls_mean_points, n_controls_with_change, controls, control_sources = kinds_controls, all_official_final, rests_on_not_final, rests_on_wikipedia, rests_on_openelections, pair_difference_points)], file.path(OUT, "pairs_main_2026.csv"))
      cat("\n==== ROUND 14: THE MAIN COMPARISON (all accepted sources) ====\n"); print(P14[order(-pair_difference_points), .(unit_id, party, contested_unit, src = kind_treated, ctrl = kinds_controls, treated = round(change_treated_points, 2), controls = round(change_controls_mean_points, 2), diff = round(pair_difference_points, 2))], nrows = 100)
      cells14 <- list(c("pooled", "all", "pooled"), c("pooled", "contested", "contested"), c("pooled", "quiet", "quiet"), c("DEMOCRAT", "all", "democrat"), c("REPUBLICAN", "all", "republican"))
      clab14 <- c(pooled = "every pair", contested = "pairs whose treated seat holds a contested project", quiet = "pairs whose treated seat holds a quiet project", democrat = "Democratic incumbents", republican = "Republican incumbents")
      for (cl in cells14) { e <- xa14[party == cl[1] & split == cl[2]]; tag <- paste0("m14_", cl[3]); pp <- P14[(cl[1] == "pooled" | party == cl[1]) & (cl[2] == "all" | contested_unit == cl[2])]
        if (!nrow(e) || is.na(e$n_treated) || e$n_treated == 0) { n14(paste0(tag, "_n"), 0L, "units", sprintf("Pairs, %s: none", clab14[[cl[3]]])); next }
        n14(paste0(tag, "_est"), e$estimate_pct, "percentage points", sprintf("Treated minus matched-control change in the incumbent's vote share to 2026, %s (the mean of the pair differences; the frozen list and controls; descriptive)", clab14[[cl[3]]]))
        n14(paste0(tag, "_n"), e$n_treated, "units", sprintf("Pairs behind that figure, %s", clab14[[cl[3]]]))
        if (e$n_treated >= 20 && !is.na(e$ci90_low)) { n14(paste0(tag, "_ci_low"), e$ci90_low, "percentage points", sprintf("90 percent t-interval over the pair differences, lower bound (reported only from 20 pairs), %s", clab14[[cl[3]]])); n14(paste0(tag, "_ci_high"), e$ci90_high, "percentage points", sprintf("90 percent t-interval over the pair differences, upper bound, %s", clab14[[cl[3]]])) }
        n14(paste0(tag, "_pairs_official_final_only_n"), sum(pp$all_official_final), "units", sprintf("Of those pairs, the pairs in which the treated seat and every control with a change rest on an official count of a state that passes the completeness test, %s", clab14[[cl[3]]]))
        n14(paste0(tag, "_pairs_not_final_n"), sum(pp$rests_on_not_final), "units", sprintf("Of those pairs, the pairs in which the treated seat or a control rests on an official count that is not final, %s", clab14[[cl[3]]]))
        n14(paste0(tag, "_pairs_wikipedia_n"), sum(pp$rests_on_wikipedia), "units", sprintf("Of those pairs, the pairs in which the treated seat or a control rests on a Wikipedia result table, %s", clab14[[cl[3]]]))
        n14(paste0(tag, "_pairs_openelections_n"), sum(pp$rests_on_openelections), "units", sprintf("Of those pairs, the pairs in which the treated seat or a control rests on the OpenElections file for Oklahoma, %s", clab14[[cl[3]]])) }
      d14 <- P14$pair_difference_points
      n14("m14_pairs_states_n", uniqueN(P14$st), "states", paste0("States with at least one pair: ", paste(sort(unique(P14$st)), collapse = ", ")))
      n14("m14_pairs_positive_n", sum(d14 > 0), "units", "Pairs in which the treated incumbent's share change is above the mean of its controls")
      n14("m14_pairs_negative_n", sum(d14 < 0), "units", "Pairs in which the treated incumbent's share change is below the mean of its controls")
      n14("m14_pairs_median_diff", stats::median(d14), "percentage points", "Median of the pair differences")
      n14("m14_pairs_sum_diff", sum(d14), "percentage points", "Sum of the pair differences (the pooled figure times the number of pairs)")
      n14("m14_pairs_largest_abs_unit_diff", d14[which.max(abs(d14))], "percentage points", paste0("The pair difference largest in absolute size: ", P14$unit_id[which.max(abs(d14))]))
      if (length(E12) && !is.null(E12[["all"]])) { e <- E12[["all"]][party == "pooled" & split == "all"]
        n14("m14_notx19_pooled_est", e$estimate_pct, "percentage points", "The same figure over every pair WITHOUT Texas Senate district 19 (TX:upper:19), the robustness check a reader would ask for")
        n14("m14_notx19_pooled_n", e$n_treated, "units", "Pairs behind that figure (without TX:upper:19)")
        if (e$n_treated >= 20 && !is.na(e$ci90_low)) { n14("m14_notx19_pooled_ci_low", e$ci90_low, "percentage points", "90 percent t-interval, lower bound, without TX:upper:19"); n14("m14_notx19_pooled_ci_high", e$ci90_high, "percentage points", "90 percent t-interval, upper bound, without TX:upper:19") }
        for (cc_ in list(c("pooled", "contested", "contested"), c("DEMOCRAT", "all", "democrat"))) { e2 <- E12[["all"]][party == cc_[1] & split == cc_[2]]; if (nrow(e2) && !is.na(e2$n_treated) && e2$n_treated > 0) { n14(paste0("m14_notx19_", cc_[3], "_est"), e2$estimate_pct, "percentage points", sprintf("The same figure without TX:upper:19, %s", clab14[[cc_[3]]])); n14(paste0("m14_notx19_", cc_[3], "_n"), e2$n_treated, "units", sprintf("Pairs behind that figure (without TX:upper:19), %s", clab14[[cc_[3]]])) } }
        tx_ <- P14[unit_id == TX19]$pair_difference_points; if (length(tx_) == 1) { n14("m14_tx19_pair_difference", tx_, "percentage points", "The pair difference of Texas Senate district 19 (an official count of a complete state)"); n14("m14_tx19_share_of_sum_pct", 100 * tx_ / sum(d14), "percent", "That pair difference as a percentage of the summed difference of all pairs (above 100 means the other pairs sum to less than zero)") } }
      # the complete states beside it (the pre-registered comparison on official counts that pass step 1; computed above as E1 and DR)
      e1 <- E1[party == "pooled" & split == "all"]; cs14 <- ST26[rows > 0 & held_incomplete == FALSE]$state
      n14("m14_complete_states_n", length(cs14), "states", paste0("States whose official count passes the completeness test at this run (the complete states): ", paste(cs14, collapse = ", ")), "states_2026.csv")
      n14("m14_states_with_count_n", nrow(ST26[rows > 0]) + as.integer(!is.null(OE) && !("OK" %in% ST26[rows > 0]$state)), "states", paste0("States with a count read from any accepted source: the ", nrow(ST26[rows > 0]), " states with an official file, feed or county files (", paste(ST26[rows > 0]$state, collapse = ", "), ")", if (!is.null(OE) && !("OK" %in% ST26[rows > 0]$state)) " and Oklahoma (OpenElections and Wikipedia only)" else ""), "states_2026.csv,D101")
      n14("m14_complete_pooled_est", e1$estimate_pct, "percentage points", "BESIDE the main comparison: the same figure over the pairs of the complete states only (the pre-registered comparison; equal to dshare_pooled_all_est)", "2026 results")
      n14("m14_complete_pooled_n", e1$n_treated, "units", "Pairs of the complete states (equal to dshare_pooled_all_n)", "2026 results")
      if (!is.na(e1$n_treated) && e1$n_treated >= 20 && !is.na(e1$ci90_low)) { n14("m14_complete_pooled_ci_low", e1$ci90_low, "percentage points", "90 percent t-interval, lower bound, the pairs of the complete states", "2026 results"); n14("m14_complete_pooled_ci_high", e1$ci90_high, "percentage points", "90 percent t-interval, upper bound, the pairs of the complete states", "2026 results") }
      # seats by source
      XS14 <- UXT[inset, .(unit_id, st, office, dist, treated, party, contested_unit, incumbent, source_class = fifelse(is.na(ext_source), "unread", fifelse(ext_source == "compiled", ext_kind, ext_source)), out_winner, out_winner_party, share_2026 = out_share, change_points = d_share * 100, defeated, open_seat)]
      for (tf in c(TRUE, FALSE)) for (k_ in c("official_final", "official_not_final", "openelections", "wikipedia", "unread")) n14(sprintf("m14_%s_%s_n", if (tf) "treated" else "controls", k_), nrow(XS14[treated == tf & source_class == k_]), "units",
        sprintf("%s whose 2026 count comes from %s", if (tf) "Treated seats (of 76)" else "Primary matched controls", c(official_final = "an official count of a state that passes the completeness test", official_not_final = "an official count that is not final (a state held out by the completeness test)", openelections = "the OpenElections file for Oklahoma", wikipedia = "a Wikipedia district result table", unread = "no source: no vote totals read")[[k_]]))
      # defeats by the count read
      dr14 <- XD[["all"]]; for (i in seq_len(nrow(dr14))) { e <- dr14[i]; p_ <- tolower(e$party)
        n14(paste0("m14_defeated_treated_", p_, "_n"), e$n_treated_defeated, "units", sprintf("Treated incumbents (or incumbent parties, for open seats) defeated in 2026 by the count read, %s", e$party)); n14(paste0("m14_treated_scored_", p_, "_n"), e$n_treated, "units", sprintf("Treated seats with a defeat outcome, %s", e$party))
        n14(paste0("m14_defeated_treated_", p_, "_pct"), e$treated_defeated_pct, "percent", sprintf("Share of treated seats lost, %s", e$party))
        n14(paste0("m14_defeated_control_", p_, "_n"), e$n_controls_defeated, "units", sprintf("Matched-control incumbents (or incumbent parties) defeated in 2026 by the count read, %s", e$party)); n14(paste0("m14_controls_scored_", p_, "_n"), e$n_controls, "units", sprintf("Matched controls with a defeat outcome, %s", e$party))
        n14(paste0("m14_defeated_control_", p_, "_pct"), e$control_defeated_pct, "percent", sprintf("Share of matched-control seats lost, %s", e$party)) }
      # ---- R50: each seat's source, with the exact page (revision id, permanent address) or file ----
      OFF_LINK <- c(NC = "https://s3.amazonaws.com/dl.ncsbe.gov/ENRS/2026_11_03/results_pct_20261103.zip", MN = "https://electionresults.sos.mn.gov/Select/MediaFiles/Index?ersElectionId=201")   # the two addresses the state table does not carry (download_data.R, D11 and D24)
      first_url <- function(x) { m <- regmatches(x, regexpr("https?://[^ ;)]+", x)); if (length(m)) m else NA_character_ }
      CTY_TAB <- c(NJ = "one address per county: output/nj_2026_county_sources.csv", PA = "one address per county: output/pa_2026_county_sources.csv (Monroe: the operator's file, uploads/D98)", WI = "one address per county: output/wi_2026_county_sources.csv")   # a state read by county has no single address
      st_src <- ST26[rows > 0, .(st = state, off_source = source, off_address = vapply(seq_len(.N), function(i) if (state[i] %in% names(CTY_TAB)) CTY_TAB[[state[i]]] else if (state[i] %in% names(OFF_LINK)) OFF_LINK[[state[i]]] else first_url(fcoalesce(url[i], "")), ""), off_file = file, off_read = downloaded, off_statement = status_statement, off_units = paste0(units_reporting, " of ", units_total))]
      pg14 <- unique(WX[keep == TRUE, .(st, office, dist = methods::as(dist, class(U26$dist)[1]), title, revision_id, last_edited, cited)])[, .SD[1], by = .(st, office, dist)]; wk_head_cite <- function(file) { d <- tryCatch(xml2::read_html(file), error = function(e) NULL); if (is.null(d)) return(""); tabs <- xml2::xml_find_all(d, "//table[contains(@class,'wikitable')]"); for (ti in seq_along(tabs)) { tr <- xml2::xml_find_all(tabs[[ti]], ".//tr"); if (length(tr) < 3L || !identical(tolower(wk_txt(xml2::xml_text(xml2::xml_find_all(tr[[1L]], "./th|./td")))), WK_DT_HEADER)) next; h <- xml2::xml_find_first(tabs[[ti]], "preceding::*[self::h2 or self::h3 or self::h4][1]"); if (inherits(h, "xml_missing")) return(""); ref <- xml2::xml_attr(xml2::xml_find_first(h, ".//sup[contains(@class,'reference')]//a"), "href"); if (is.na(ref) || !grepl("#", ref, fixed = TRUE)) return(""); li <- xml2::xml_find_first(d, sprintf("//li[@id=%s]", paste0("'", gsub("'", "", sub("^.*#", "", ref)), "'"))); if (inherits(li, "xml_missing")) return(""); ex <- xml2::xml_attr(xml2::xml_find_first(li, ".//a[contains(@class,'external')]"), "href"); ct <- xml2::xml_find_first(li, ".//cite"); tx <- sub("\\.$", "", gsub("\"", "", wk_txt(xml2::xml_text(if (inherits(ct, "xml_missing")) li else ct)), fixed = TRUE)); return(sprintf("the heading %s, above the district results table, cites %s (%s)", wk_txt(xml2::xml_text(h)), substr(tx, 1L, 160L), if (is.na(ex)) "a reference without a link" else paste0(ex, if (grepl("^https?://[^/]*(\\.gov|\\.state\\.[a-z]{2}\\.us|enr-scvotes\\.org)(/|$)", ex)) "; an official site" else "; not an official site"))) }; "" }; dt14 <- unique(WX[keep == TRUE & grepl("^District results table", box_title), .(st, office, dist = methods::as(dist, class(U26$dist)[1]), title)]); hc14 <- if (nrow(dt14)) vapply(unique(dt14$title), function(t_) { f_ <- WPR[title == t_]$file; if (length(f_)) tryCatch(wk_head_cite(f_[1]), error = function(e) "") else "" }, "") else character(); pg14[, head_cite := ""]; if (nrow(dt14)) pg14[dt14, on = c("st", "office", "dist", "title"), head_cite := fifelse(nzchar(fcoalesce(cited, "")), "", unname(hc14[title]))]; pg14[is.na(head_cite), head_cite := ""]   # correction pass of 28 November (review_analysis_v16.md, section 4, item 5; NOTES.md J9): the district table reader records no citation; the reference a page sets on the heading above its district results table is read here from the saved page, for the source label only (no count, no class and no cell depends on it)
      SS <- merge(XS14, st_src, by = "st", all.x = TRUE); SS <- merge(SS, pg14, by = c("st", "office", "dist"), all.x = TRUE)
      SS[, in_pair := unit_id %in% c(P14$unit_id, unlist(strsplit(P14$controls, " ", fixed = TRUE)))]
      SS[, source_name := fifelse(source_class %in% c("official_final", "official_not_final"), off_source, fifelse(source_class == "openelections", OE_LABEL, fifelse(source_class == "wikipedia", paste0("Wikipedia, ", title, ", revision ", revision_id, " (last edited ", last_edited, " UTC)"), "none")))]
      SS[, source_address := fifelse(source_class %in% c("official_final", "official_not_final"), off_address, fifelse(source_class == "openelections", "https://github.com/openelections/openelections-data-ok/blob/master/2026/20261103__ok__general__county.csv", fifelse(source_class == "wikipedia", paste0("https://en.wikipedia.org/w/index.php?title=", gsub(" ", "_", title), "&oldid=", revision_id), NA_character_)))]
      SS[, source_version := fifelse(source_class %in% c("official_final", "official_not_final"), paste0("read ", off_read, "; reporting units ", off_units, "; the source's own statement: ", off_statement), fifelse(source_class == "openelections", "commit 08b3524d4f of 2026-11-22; the operator's copy of 2026-11-28 12:23 UTC", fifelse(source_class == "wikipedia", paste0("revision ", revision_id, "; ", fifelse(nzchar(fcoalesce(head_cite, "")), fcoalesce(head_cite, ""), paste0("the table cites ", fifelse(nzchar(fcoalesce(cited, "")), cited, "no source")))), NA_character_)))]
      SS[, source_key := fifelse(source_class %in% c("official_final", "official_not_final"), paste0("official: ", st), fifelse(source_class == "openelections", "OpenElections: OK", fifelse(source_class == "wikipedia", paste0("Wikipedia: ", title), "unread")))]
      fwrite(SS[order(-treated, st, office, dist), .(unit_id, treated, st, office, dist, incumbent, source_class, source_name, source_address, source_version, source_file = fifelse(source_class %in% c("official_final", "official_not_final"), off_file, NA_character_), in_pair, share_2026, change_points, defeated)], file.path(OUT, "seat_sources_2026.csv"))
      SL <- SS[source_class != "unread", .(source_class = paste(sort(unique(source_class)), collapse = "/"), source_name = source_name[1], source_address = source_address[1], source_version = source_version[1], seats = .N, treated_seats = sum(treated), seats_in_pairs = sum(in_pair), treated_in_pairs = paste(unit_id[treated & in_pair], collapse = " ")), by = .(source_key)]
      SL[, ord := match(sub(":.*$", "", source_key), c("official", "OpenElections", "Wikipedia"))]; setorder(SL, ord, source_key); SL[, link_no := seq_len(.N)]
      fwrite(SL[, .(link_no, source_key, source_class, source_name, source_address, source_version, seats, treated_seats, seats_in_pairs, treated_in_pairs)], file.path(OUT, "source_links_2026.csv"))
      cat("ROUND 14 (R50): sources of the seats (treated seats and primary controls):\n"); print(SL[, .(link_no, source_key, source_class, seats, treated_seats, seats_in_pairs, address = substr(source_address, 1, 90))], nrows = 100)
      n14("m14_source_links_n", nrow(SL), "sources", "Distinct sources behind the 2026 counts of the treated seats and primary controls (one per state's official source, one per Wikipedia page, one OpenElections file); listed in output/source_links_2026.csv and, seat by seat, in output/seat_sources_2026.csv", "source_links_2026.csv")
      for (i in seq_len(nrow(SL))) n14(sprintf("m14_src_%02d_seats_n", SL$link_no[i]), SL$seats[i], "units", sprintf("SOURCE LINK %d. %s. Address to link: %s . Version: %s. Seats resting on it (treated seats and primary controls): %d, of which %d treated and %d in pairs", SL$link_no[i], SL$source_name[i], SL$source_address[i], SL$source_version[i], SL$seats[i], SL$treated_seats[i], SL$seats_in_pairs[i]), "source_links_2026.csv")
      # ---- R50: the compilations compared with official counts, and with each other ----
      ck_mi <- if (nrow(CK)) CK[st == "MI" & !is.na(share_diff_points)] else data.table(share_diff_points = numeric())
      n14("m14_chk_mi_wiki_vs_official_seats_n", nrow(ck_mi), "units", "Check of a compilation: Michigan seats (treated seats and primary controls with an incumbent's share) that the official vote history file and the Wikipedia table of 15 and 16 November both give", "D93,D89")
      n14("m14_chk_mi_wiki_vs_official_identical_n", sum(abs(ck_mi$share_diff_points) < 1e-9), "units", "Of those Michigan seats, the seats whose incumbent's share is identical in the two sources", "D93,D89")
      n14("m14_chk_mi_wiki_vs_official_max_abs_diff", if (nrow(ck_mi)) max(abs(ck_mi$share_diff_points)) else NA_real_, "percentage points", "Largest absolute difference of the incumbent's share between Wikipedia's Michigan tables and the official file", "D93,D89")
      bo14 <- if (nrow(BO)) BO[!is.na(off_share) & !is.na(wk_share)] else data.table(off_share = numeric(), wk_share = numeric())
      n14("m14_chk_wiki_vs_not_final_seats_n", nrow(BO), "units", paste0("Check of a compilation: seats (treated seats and primary controls) with an official count that is not final for which a Wikipedia table also gives vote totals (the official count is used): ", if (nrow(BO)) paste(BO$unit_id, collapse = ", ") else "none"), "2026 results,D89,D100")
      n14("m14_chk_wiki_vs_not_final_winner_party_disagree_n", if (nrow(BO)) sum(BO$off_winner_party != BO$wk_winner_party, na.rm = TRUE) else 0L, "units", "Of those seats, the seats whose winner has a different party in the two sources", "2026 results,D89,D100")
      n14("m14_chk_wiki_vs_not_final_share_max_abs_diff", if (nrow(bo14)) max(abs(bo14$wk_share - bo14$off_share)) * 100 else NA_real_, "percentage points", "Largest absolute difference of the incumbent's share between a Wikipedia table and an official count that is not final, over the seats both give with an incumbent's share", "2026 results,D89,D100")
      UWW <- if (nrow(WRES_WIKI[st == "OK"])) score_outcome(copy(U26), WRES_WIKI[st == "OK"]) else NULL
      okc <- if (is.null(UWW) || is.null(OE)) data.table() else merge(UW[st == "OK" & !is.na(out_winner) & (treated == TRUE | unit_id %in% MC26$control_unit), .(unit_id, oe_winner = out_winner, oe_total = out_total, oe_share = out_share)], UWW[!is.na(out_winner), .(unit_id, wk_winner = out_winner, wk_total = out_total, wk_share = out_share)], by = "unit_id")
      if (nrow(okc)) { okc[, `:=`(share_diff_points = (wk_share - oe_share) * 100, total_diff = wk_total - oe_total)]; cat("ROUND 14: Oklahoma, the OpenElections file against Wikipedia's table (seats both give):\n"); print(okc) }
      fwrite(okc, file.path(OUT, "compilations_compared_ok_2026.csv"))
      n14("m14_chk_ok_oe_vs_wiki_seats_n", nrow(okc), "units", "Check of the two compilations against each other: Oklahoma seats (treated seats and primary controls) that the OpenElections county file and the Wikipedia page the operator saved (revision 1386522228) both give", "D100,D101")
      n14("m14_chk_ok_oe_vs_wiki_totals_identical_n", if (nrow(okc)) sum(okc$total_diff == 0) else 0L, "units", "Of those Oklahoma seats, the seats whose total votes are identical in the two compilations", "D100,D101")
      n14("m14_chk_ok_oe_vs_wiki_share_max_abs_diff", if (nrow(okc) && any(!is.na(okc$share_diff_points))) max(abs(okc$share_diff_points), na.rm = TRUE) else NA_real_, "percentage points", "Largest absolute difference of the incumbent's share between the two Oklahoma compilations", "D100,D101")
      # the OpenElections county file against its own precinct file (separate code: read.csv from the zip, summed by office, district and candidate)
      oe_pz <- R14_UPL("D101", "general_precinct.*\\.zip$"); pchk <- data.table()
      if (!is.null(OE) && length(oe_pz)) { pz <- tryCatch({ nm_ <- unzip(oe_pz[1], list = TRUE)$Name[1]; con <- unz(oe_pz[1], nm_); d <- read.csv(con, stringsAsFactors = FALSE, colClasses = "character", check.names = FALSE); as.data.table(d) }, error = function(e) NULL)
        if (!is.null(pz) && all(c("office", "district", "candidate", "votes") %in% names(pz))) { pzs <- pz[office %in% c("U.S. House", "State Senate", "State House"), .(precinct_sum = sum(suppressWarnings(as.numeric(votes)), na.rm = TRUE), precinct_rows = .N), by = .(office = c("U.S. House" = "US HOUSE", "State Senate" = "STATE SENATE", "State House" = "STATE HOUSE")[office], dist = suppressWarnings(as.integer(district)), candidate = trimws(candidate))]
          need_ok <- merge(OE$res[, .(office, dist = as.integer(dist), candidate, county_sum = votes)], unique(U26[st == "OK" & (treated == TRUE | unit_id %in% MC26$control_unit), .(office, dist = as.integer(dist), unit_id)]), by = c("office", "dist"))
          pchk <- merge(need_ok, pzs, by = c("office", "dist", "candidate"), all.x = TRUE)[, match := !is.na(precinct_sum) & precinct_sum == county_sum]; cat("ROUND 14: Oklahoma, the OpenElections county file against its precinct file, the seats of the run:\n"); print(pchk) } }
      fwrite(pchk, file.path(OUT, "import_check_openelections_ok_2026.csv"))
      n14("m14_chk_ok_oe_precinct_rows_n", nrow(pchk), "candidates", "Import check of the OpenElections file: candidate rows of the Oklahoma seats of the run (treated seats and primary controls the county file holds) whose county-file total was compared with the precinct file summed by separate code", "D101")
      n14("m14_chk_ok_oe_precinct_mismatches_n", if (nrow(pchk)) sum(!pchk$match) else NA_integer_, "candidates", "Of those rows, the rows whose precinct-file sum differs from the county-file total (0 means the two files of the compilation agree; it does not show that either matches the state's count)", "D101")
      n14("m14_ok_oe_house_districts_in_file_n", if (is.null(OE)) NA_integer_ else nrow(OE$cov[office == "STATE HOUSE"]), "districts", "Oklahoma State House districts with a contest in the OpenElections county file, of 101: a district without one had no contest on the general election ballot in the file (OK:lower:8 and OK:lower:13, both treated, are not in it, so they have no count from any source)", "D101")
      # ---- chart 1: the main comparison (R51; D42: value labels on a white ground, off the zero line; Epoch AI's licence named) ----
      cx14 <- function(E, p, s_) E[party == p & split == s_]
      row14 <- function(lab, e, pp) data.table(cell = lab, n_pairs = e$n_treated, estimate_pct = e$estimate_pct, ci90_low = if (e$n_treated >= 20) e$ci90_low else NA_real_, ci90_high = if (e$n_treated >= 20) e$ci90_high else NA_real_, interval_shown = e$n_treated >= 20 && !is.na(e$ci90_low),
                                         pairs_on_unfinished_counts = sum(pp$rests_on_not_final), pairs_on_wikipedia_tables = sum(pp$rests_on_wikipedia), pairs_on_openelections_file = sum(pp$rests_on_openelections))
      CH14 <- rbind(row14("All pairs", cx14(xa14, "pooled", "all"), P14),
                    if (length(E12) && !is.null(E12[["all"]])) row14("Without Texas Senate 19", cx14(E12[["all"]], "pooled", "all"), P14[unit_id != TX19]) else NULL,
                    row14("Complete states only", e1, P14[all_official_final == TRUE]),
                    row14("Contested projects", cx14(xa14, "pooled", "contested"), P14[contested_unit == "contested"]), row14("Quiet projects", cx14(xa14, "pooled", "quiet"), P14[contested_unit == "quiet"]),
                    row14("Democratic incumbents", cx14(xa14, "DEMOCRAT", "all"), P14[party == "DEMOCRAT"]), row14("Republican incumbents", cx14(xa14, "REPUBLICAN", "all"), P14[party == "REPUBLICAN"]))
      p0 <- CH14[1]; npair <- function(n) sprintf("%d %s", n, if (n == 1) "pair" else "pairs")
      lead14 <- if (isTRUE(p0$interval_shown) && p0$ci90_low < 0 && p0$ci90_high > 0) "No clear vote penalty near new data centers" else if (isTRUE(p0$interval_shown) && p0$ci90_high <= 0) "Incumbents near new data centers did worse than matched incumbents" else if (isTRUE(p0$interval_shown)) "Incumbents near new data centers did better than matched incumbents" else "Incumbents near new data centers against matched incumbents"
      t14 <- if (isTRUE(p0$interval_shown)) sprintf("%s: %+.1f points over %d pairs (90%% interval %+.1f to %+.1f)", lead14, p0$estimate_pct, p0$n_pairs, p0$ci90_low, p0$ci90_high) else sprintf("%s: %+.1f points over %d pairs (too few pairs for an interval)", lead14, p0$estimate_pct, p0$n_pairs)
      CHp <- copy(CH14); CHp[, `:=`(lab = sprintf("%+.1f (%s)", estimate_pct, vapply(n_pairs, npair, "")), cellf = factor(cell, levels = rev(cell)))]
      g14 <- ggplot(CHp, aes(x = estimate_pct, y = cellf)) + geom_vline(xintercept = 0, colour = "grey40") +
        geom_errorbarh(aes(xmin = ci90_low, xmax = ci90_high), height = 0.22, colour = "#1f4e79", na.rm = TRUE) +
        geom_point(size = 4, colour = "#1f4e79") + geom_label(aes(label = lab), nudge_y = 0.36, vjust = 0, size = 4.2, fill = "white", label.size = 0, label.padding = unit(0.12, "lines")) +
        scale_x_continuous(expand = expansion(mult = 0.25)) + scale_y_discrete(expand = expansion(add = c(0.5, 0.95))) +
        labs(title = paste(strwrap(t14, 58), collapse = "\n"),
             subtitle = paste(strwrap(sprintf("Change in the incumbent's vote share to 2026, seats near a new data center minus their matched controls (percentage points). Lines: 90%% intervals, drawn only for groups of 20 pairs or more. Preliminary: counts as read by %s.", day14), 92), collapse = "\n"),
             x = "Difference from matched controls (percentage points)", y = NULL,
             caption = paste(strwrap(sprintf("Source: official 2026 results files and feeds of state and county election offices, read to %s (%s on counts not yet final); Wikipedia district result tables (%s); OpenElections Oklahoma county file (%s); MEDSL 2022 and 2024 precinct returns; House Clerk 2024 statistics; Epoch AI data centers (CC BY); author's matching.", day14, npair(p0$pairs_on_unfinished_counts), npair(p0$pairs_on_wikipedia_tables), npair(p0$pairs_on_openelections_file)), 100), collapse = "\n")) +
        theme_post + theme(plot.title = element_text(size = 16), plot.subtitle = element_text(size = 11.5), axis.title.x = element_text(size = 13))
      ggsave(file.path(OUT, "chart_1.png"), g14, width = 8, height = 6.6, dpi = 200, bg = "white"); fwrite(CH14, file.path(OUT, "chart_1.csv")); ggsave(file.path(OUT, "chart_1.svg"), g14, device = svglite::svglite, width = 8, height = 6.6, bg = "white")   # J10: the same plot object as an SVG with editable text
      cat("ROUND 14: chart_1.png redrawn as the chart of the main comparison. Title as drawn:\n", paste(strwrap(t14, 58), collapse = "\n "), "\n"); print(CH14)
      n14("m14_chart1_pairs_n", p0$n_pairs, "units", paste0("Chart 1 (the main comparison): pairs behind the pooled figure of its title. The title as drawn: ", t14))
    }
    # ---- the request record of round 8 (output/requests_round8_log.csv) ----
    r8f <- file.path(OUT, "requests_round8_log.csv")
    if (file.exists(r8f)) { R8 <- fread(r8f, colClasses = "character", sep = ","); R8[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; q8 <- R8[requested == "TRUE"]; q8[, t := as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")]; setorder(q8, host, t); q8[, gap := c(NA_real_, diff(as.numeric(t))), by = host]
      n8 <- function(id, value, unit, description) num(id, value, unit, description, "requests_round8_log.csv", line = LX)
      n8("r8_requests_n", nrow(q8), "requests", "Revise round 8 (2026-11-16): requests sent by download_data.R, every one through the guarded requester (output/requests_round8_log.csv)")
      n8("r8_hosts_n", uniqueN(q8$host), "hosts", "Revise round 8: hosts that received at least one request")
      n8("r8_requests_withheld_n", nrow(R8[requested != "TRUE"]), "requests", "Revise round 8: requests the guard withheld (a robots.txt rule, an earlier refusal, the second limit or a cap)")
      n8("r8_requests_refused_n", nrow(q8[refused == "TRUE"]), "requests", "Revise round 8: requests answered with a refusal, a challenge or no answer; none was followed by another request to that host in the same run")
      n8("r8_hosts_refusing_n", uniqueN(q8[refused == "TRUE"]$host), "hosts", "Revise round 8: hosts that refused, challenged or did not answer at least one request")
      n8("r8_min_gap_same_host_seconds", if (any(!is.na(q8$gap))) min(q8$gap, na.rm = TRUE) else NA_real_, "seconds", "Revise round 8: the shortest time between two requests to one host (the limit is one request per second per host)")
      n8("r8_requests_after_refusal_same_run_n", { a_ <- q8[, .(bad = { fr <- which(refused == "TRUE")[1]; if (is.na(fr)) 0L else .N - fr }), by = .(run_id, host)]; sum(a_$bad) }, "requests", "Revise round 8: requests sent to a host after it had refused in the same run (the limit: none)")
      n8("r8_robots_requests_max_per_host_run", { a_ <- q8[grepl("/robots\\.txt$", asked_url), .N, by = .(run_id, host)]; if (nrow(a_)) max(a_$N) else 0L }, "requests", "Revise round 8 (D25): the largest number of robots.txt requests, redirects included, sent to one host in one run (the ceiling is five)")
      n8("r8_wikipedia_requests_n", nrow(q8[host == "en.wikipedia.org"]), "requests", "Revise round 8: requests sent to en.wikipedia.org (its robots.txt and article pages)")
      n8("r8_wikipedia_refused_n", nrow(q8[host == "en.wikipedia.org" & refused == "TRUE"]), "requests", "Revise round 8: requests en.wikipedia.org answered with HTTP 429 (a rate limit); each ended the run's requests to that host")
      n8("r8_wikipedia_api_requests_n", nrow(q8[host == "en.wikipedia.org" & grepl("/w/|/api/", url)]), "requests", "Revise round 8: requests sent to a path of en.wikipedia.org that its robots.txt disallows to every client (/w/, /api/: the MediaWiki interface); the guard withheld them, so the count is zero")
      n8("r8_wikipedia_api_withheld_n", nrow(R8[requested != "TRUE" & host == "en.wikipedia.org" & grepl("/w/api\\.php", url)]), "requests", "Revise round 8: requests for the MediaWiki Action API address the guard withheld because the robots.txt of en.wikipedia.org disallows /w/ to every client")
    }
  }
  # ---- Revise round 12 (2026-11-24; R45, R46): the request record of the round (output/requests_round12_log.csv). A record only.
  if (!TEST_MODE) { L12 <- grep("L12 <- grep(", script_lines, fixed = TRUE)[1]; r12f <- file.path(OUT, "requests_round12_log.csv")
    n12r <- function(id, value, unit, description) num(id, value, unit, description, "requests_round12_log.csv", line = L12)
    if (file.exists(r12f)) { R12 <- fread(r12f, colClasses = "character", sep = ","); R12[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; q12 <- R12[requested == "TRUE"]; q12[, t := as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")]; setorder(q12, host, t); q12[, gap := c(NA_real_, diff(as.numeric(t))), by = host]
      wk12 <- "(^|\\.)(wikipedia|wikimedia|mediawiki|wikidata|wiktionary|wikisource|wikibooks|wikiquote|wikinews|wikiversity|wikivoyage)\\.org$"
      named12 <- c("www.electionreturns.pa.gov", "enr.elections.virginia.gov", "electionresultsfiles.sos.mn.gov"); notnamed12 <- c("results.okelections.us", "results.okelections.gov", "mielections.us", "mvic.sos.state.mi.us", "elections.wi.gov", "nyenr.elections.ny.gov")
      n12r("r12_requests_n", nrow(q12), "requests", paste0("Revise round 12 (", paste(sort(unique(substr(q12$requested_utc, 1, 10))), collapse = ", "), "): requests sent by download_data.R from ", substr(min(q12$requested_utc), 12, 19), " to ", substr(max(q12$requested_utc), 12, 19), " UTC, every one through the guarded requester (output/requests_round12_log.csv)"))
      n12r("r12_runs_n", uniqueN(R12$run_id), "runs", paste0("Revise round 12: runs of download_data.R in the request log, by run id (requests made, withheld, refused): ", paste(R12[, .(made = sum(requested == "TRUE"), withheld = sum(requested != "TRUE"), refused = sum(refused == "TRUE")), by = run_id][order(run_id), sprintf("%s (%d, %d, %d)", run_id, made, withheld, refused)], collapse = "; ")))
      n12r("r12_hosts_n", uniqueN(q12$host), "hosts", "Revise round 12: hosts that received at least one request")
      n12r("r12_requests_withheld_n", nrow(R12[requested != "TRUE"]), "requests", "Revise round 12: requests the guard withheld (a robots.txt rule, an earlier refusal, the second limit, a host not named, a cap or D32)")
      n12r("r12_requests_refused_n", nrow(q12[refused == "TRUE"]), "requests", paste0("Revise round 12: requests answered with a refusal, a challenge or no answer: ", paste(q12[refused == "TRUE", sprintf("%s (%s, HTTP %s)", host, substr(requested_utc, 12, 19), status)], collapse = "; ")))
      n12r("r12_hosts_refusing_n", uniqueN(q12[refused == "TRUE"]$host), "hosts", "Revise round 12: hosts that refused, challenged or did not answer at least one request")
      n12r("r12_min_gap_same_host_seconds", if (any(!is.na(q12$gap))) min(q12$gap, na.rm = TRUE) else NA_real_, "seconds", "Revise round 12: the shortest time between two requests to one host (the limit is one request per second per host)")
      n12r("r12_requests_after_refusal_same_run_n", { a_ <- q12[, .(bad = { fr <- which(refused == "TRUE")[1]; if (is.na(fr)) 0L else .N - fr }), by = .(run_id, host)]; sum(a_$bad) }, "requests", "Revise round 12: requests sent to a host after it had refused in the same run (the limit: none)")
      n12r("r12_wikimedia_requests_n", nrow(q12[grepl(wk12, tolower(host), perl = TRUE)]), "requests", "Revise round 12 (D32): requests sent to a Wikimedia host (the limit: none)")
      n12r("r12_not_named_hosts_requests_n", nrow(q12[host %in% notnamed12]), "requests", "Revise round 12: requests sent to the six official hosts that refused on 2026-11-21 and that the dispatch does not name (Oklahoma's two, Michigan's two, Wisconsin's, New York's; the limit: none)")
      n12r("r12_named_page_requests_max_per_host", { a_ <- q12[host %in% named12 & !grepl("/robots\\.txt$", url), .N, by = host]; if (nrow(a_)) max(a_$N) else 0L }, "requests", "Revise round 12: the largest number of requests, the robots.txt request not counted, sent to one of the three named hosts (Pennsylvania's Report Center, Virginia's feed host, Minnesota's file host; the grant is one, and one more for an export Pennsylvania's page itself links)")
      n12r("r12_named_hosts_served_n", uniqueN(q12[host %in% named12 & !grepl("/robots\\.txt$", url) & status == "200" & refused != "TRUE"]$host), "hosts", "Revise round 12: named hosts that served their one request with HTTP 200")
      n12r("r12_addresses_asked_twice_n", { a_ <- q12[, .N, by = url][N > 1]; nrow(a_) }, "addresses", paste0("Revise round 12: addresses asked more than once in the round: ", { a_ <- q12[, .N, by = url][N > 1]; if (nrow(a_)) paste(utils::head(sprintf("%s (%d)", a_$url, a_$N), 12), collapse = "; ") else "none" }))
    } }
  # ---- Revise round 9 (2026-11-21; substack/post/analysis_requests.md R37 to R40): the request record of the round
  #      (output/requests_round9_log.csv), what the named hosts answered (output/named_hosts_round9_2026.csv), the route
  #      watch (output/official_pages_round9_2026.csv) and the county watch (output/county_watch_round9_2026.csv). A record
  #      only: nothing here is an estimate and nothing above reads these ids. The frozen STAGE=2026 specification, the R12
  #      models and the wider count (block 11e, NOTES.md E0) run unchanged above; the Wikipedia tables are the pages read on
  #      2026-11-16 (no request went to a Wikimedia host in round 9: D32).
  if (!TEST_MODE) { L9 <- grep("L9 <- grep(", script_lines, fixed = TRUE)[1]; r9f <- file.path(OUT, "requests_round9_log.csv")
    n9 <- function(id, value, unit, description, dataset = "requests_round9_log.csv") num(id, value, unit, description, dataset, line = L9)
    if (file.exists(r9f)) { R9 <- fread(r9f, colClasses = "character", sep = ","); R9[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; q9 <- R9[requested == "TRUE"]; q9[, t := as.POSIXct(requested_utc, format = "%Y-%m-%d %H:%M:%S", tz = "UTC")]; setorder(q9, host, t); q9[, gap := c(NA_real_, diff(as.numeric(t))), by = host]
      wk_re <- "(^|\\.)(wikipedia|wikimedia|mediawiki|wikidata|wiktionary|wikisource|wikibooks|wikiquote|wikinews|wikiversity|wikivoyage)\\.org$"
      named9 <- c("results.okelections.us", "results.okelections.gov", "mielections.us", "mvic.sos.state.mi.us", "www.electionreturns.pa.gov", "elections.wi.gov", "nyenr.elections.ny.gov")
      n9("r9_requests_n", nrow(q9), "requests", paste0("Revise round 9 (", paste(sort(unique(substr(q9$requested_utc, 1, 10))), collapse = ", "), "): requests sent by download_data.R from ", substr(min(q9$requested_utc), 12, 19), " to ", substr(max(q9$requested_utc), 12, 19), " UTC, every one through the guarded requester (output/requests_round9_log.csv)"))
      n9("r9_runs_n", uniqueN(R9$run_id), "runs", paste0("Revise round 9: runs of download_data.R in the request log, by run id (requests made, withheld, refused): ", paste(R9[, .(made = sum(requested == "TRUE"), withheld = sum(requested != "TRUE"), refused = sum(refused == "TRUE")), by = run_id][order(run_id), paste0(run_id, ": ", made, ", ", withheld, ", ", refused)], collapse = " | ")))
      n9("r9_hosts_n", uniqueN(q9$host), "hosts", "Revise round 9: hosts that received at least one request")
      n9("r9_requests_withheld_n", nrow(R9[requested != "TRUE"]), "requests", "Revise round 9: requests the guard withheld (a robots.txt rule, an earlier refusal, the second limit, a cap, D32 or the rule for the named hosts)")
      n9("r9_requests_refused_n", nrow(q9[refused == "TRUE"]), "requests", "Revise round 9: requests answered with a refusal, a challenge or no answer")
      n9("r9_hosts_refusing_n", uniqueN(q9[refused == "TRUE"]$host), "hosts", paste0("Revise round 9: hosts that refused, challenged or did not answer at least one request: ", paste(sort(unique(q9[refused == "TRUE"]$host)), collapse = ", ")))
      n9("r9_min_gap_same_host_seconds", if (any(!is.na(q9$gap))) min(q9$gap, na.rm = TRUE) else NA_real_, "seconds", "Revise round 9: the shortest time between two requests to one host, from the log's whole seconds (the limit is one request per second per host)")
      n9("r9_requests_after_refusal_same_run_n", { a_ <- q9[, .(bad = { fr <- which(refused == "TRUE")[1]; if (is.na(fr)) 0L else .N - fr }), by = .(run_id, host)]; sum(a_$bad) }, "requests", "Revise round 9: requests sent to a host after it had refused in the same run (the limit: none)")
      n9("r9_requests_after_refusal_round_n", { a_ <- q9[, .(bad = { fr <- which(refused == "TRUE")[1]; if (is.na(fr)) 0L else .N - fr }), by = host]; sum(a_$bad) }, "requests", "Revise round 9: requests sent to a host after it had refused at any earlier time in the round, across runs")
      n9("r9_robots_requests_max_per_host_run", { a_ <- q9[grepl("/robots\\.txt$", asked_url), .N, by = .(run_id, host)]; if (nrow(a_)) max(a_$N) else 0L }, "requests", "Revise round 9 (D25): the largest number of robots.txt requests, redirects included, sent to one host in one run (the ceiling is five)")
      n9("r9_wikimedia_requests_n", nrow(q9[grepl(wk_re, tolower(host), perl = TRUE)]), "requests", "Revise round 9 (D32, ruling W71): requests sent to a Wikimedia host (wikipedia.org, wikimedia.org, mediawiki.org and their sister hosts); the limit is none")
      n9("r9_wikimedia_withheld_n", nrow(R9[requested != "TRUE" & grepl(wk_re, tolower(host), perl = TRUE)]), "requests", "Revise round 9 (D32): addresses on a Wikimedia host that were put to the guard and withheld (the guard's own check)")
      n9("r9_urls_requested_more_than_once_n", nrow(q9[!grepl("^HEAD request", what), .N, by = url][N > 1]), "addresses", paste0("Revise round 9: addresses fetched (GET) more than once in the round", { rp_ <- q9[!grepl("^HEAD request", what), .N, by = url][N > 1]; if (nrow(rp_)) paste0(": ", paste(utils::head(paste0(rp_$url, " (", rp_$N, ")"), 12), collapse = " ; ")) else "" }))
      va9 <- q9[grepl("(^|\\.)elections\\.virginia\\.gov$", host)]; mn9 <- R9[host == "electionresultsfiles.sos.mn.gov"]
      n9("r9_virginia_requests_n", nrow(va9), "requests", paste0("Revise round 9: requests sent to Virginia's three official hosts (the feed host of D27 and the two hosts of the page tests): ", paste(va9[, paste0(host, " ", substr(requested_utc, 12, 19), " HTTP ", status)], collapse = "; ")))
      n9("r9_virginia_requests_refused_n", nrow(va9[refused == "TRUE"]), "requests", "Revise round 9: of those, requests answered with a refusal (HTTP 403, Access Denied); the feed host was asked a second time in a later run, the one later attempt the guard allows, and refused again, so Virginia's feed is the copy of 2026-11-16")
      n9("r9_minnesota_files_host_requests_n", nrow(mn9[requested == "TRUE"]), "requests", "Revise round 9: requests sent to the host of Minnesota's media files (D24, electionresultsfiles.sos.mn.gov); its last answer on 2026-11-16 was a connection reset and the dispatch does not name it, so the guard asked it nothing")
      n9("r9_minnesota_files_host_withheld_n", nrow(mn9[requested != "TRUE"]), "requests", "Revise round 9: requests to the host of Minnesota's media files that the guard withheld; Minnesota's files are the copies of 2026-11-16 (the state's own files of 13 November)")
      nm9 <- q9[host %in% named9]; nmp <- nm9[!grepl("/robots\\.txt$", url)]
      n9("r9_named_hosts_n", length(named9), "hosts", paste0("Revise round 9 (R38 c): official results hosts the dispatch names for one request each after the robots.txt (their last answer was a refusal or a challenge): ", paste(named9, collapse = ", ")))
      n9("r9_named_hosts_asked_n", uniqueN(nm9$host), "hosts", "Revise round 9 (R38 c): named hosts that received at least one request (the robots.txt request or the one request)")
      n9("r9_named_requests_n", nrow(nm9), "requests", paste0("Revise round 9 (R38 c): requests sent to the named hosts, robots.txt requests included, by host: ", paste(nm9[, .N, by = host][order(host), paste(host, N)], collapse = ", ")))
      n9("r9_named_page_requests_max_per_host", if (nrow(nmp)) max(nmp[, .N, by = host]$N) else 0L, "requests", "Revise round 9 (R38 c): the largest number of requests other than robots.txt sent to one named host in the round (the limit is one)")
      n9("r9_named_hosts_refused_n", uniqueN(nm9[refused == "TRUE"]$host), "hosts", paste0("Revise round 9 (R38 c): named hosts that refused, challenged or did not answer (at the robots.txt request or at the one request); none was called again: ", paste(nm9[refused == "TRUE", paste0(host, " (", fifelse(grepl("/robots\\.txt$", url), "robots.txt", "the one request"), ": ", substr(answer, 1, 70), ")")], collapse = "; ")))
      n9("r9_named_hosts_served_n", uniqueN(nmp[status == "200" & refused != "TRUE"]$host), "hosts", paste0("Revise round 9 (R38 c): named hosts whose one request was answered HTTP 200 without a refusal or a challenge: ", paste(sort(unique(nmp[status == "200" & refused != "TRUE"]$host)), collapse = ", ")))
      cat("ROUND 9 request record: made", nrow(q9), "| withheld", nrow(R9[requested != "TRUE"]), "| refused", nrow(q9[refused == "TRUE"]), "| hosts", uniqueN(q9$host), "| to a Wikimedia host", nrow(q9[grepl(wk_re, tolower(host), perl = TRUE)]), "\n"); print(nm9[, .(host, requested_utc, status, refused, answer = substr(answer, 1, 70), url = substr(url, 1, 90))])
    } else cat("ROUND 9: output/requests_round9_log.csv is absent (download_data.R has not run in this round)\n")
    opf <- file.path(OUT, "official_pages_round9_2026.csv")
    if (file.exists(opf)) { OP <- fread(opf, colClasses = "character", sep = ","); pg_ <- unique(OP[, .(state, page, page_status)])
      n9("r9_watch_pages_asked_n", nrow(pg_), "pages", paste0("Revise round 9 (R38 b), the route watch: official pages asked for, by state: ", paste(pg_[, .N, by = state][, paste(state, N)], collapse = ", ")), "official_pages_round9_2026.csv")
      n9("r9_watch_pages_served_n", nrow(pg_[page_status == "200"]), "pages", "Revise round 9 (R38 b): of those, pages served (HTTP 200)", "official_pages_round9_2026.csv")
      n9("r9_watch_links_new_since_20261116_n", nrow(OP[new_since_20261116 == "TRUE"]), "links", paste0("Revise round 9 (R38 b): links on the pages read on 16 November that speak of 2026 results, a canvass or a certification, or name a data file, and that the record of 16 November does not hold", if (nrow(OP[new_since_20261116 == "TRUE"])) paste0(": ", paste(utils::head(OP[new_since_20261116 == "TRUE", paste0(state, " ", href)], 12), collapse = " ; ")) else ""), "official_pages_round9_2026.csv") }
    cwf <- file.path(OUT, "county_watch_round9_2026.csv")
    if (file.exists(cwf)) { CW <- fread(cwf, colClasses = "character", sep = ","); cp_ <- unique(CW[state != "MI" | county != "Washtenaw", .(state, county, page_status)])
      n9("r9_county_pages_asked_n", nrow(cp_), "pages", "Revise round 9 (D28), the county watch: county results pages put to the guard to be read again (one per county whose file the code reads, and Sullivan County, Pennsylvania)", "county_watch_round9_2026.csv")
      n9("r9_county_pages_served_n", nrow(cp_[page_status == "200"]), "pages", "Revise round 9 (D28): of those, pages served (HTTP 200)", "county_watch_round9_2026.csv")
      n9("r9_county_links_new_n", nrow(CW[new_since_cached_copy == "TRUE"]), "links", paste0("Revise round 9 (D28): links on those pages that speak of the 2026 general results and that the cached copies of 10 to 12 November do not hold, by county: ", paste(CW[new_since_cached_copy == "TRUE", .N, by = .(state, county)][, paste(state, county, N)], collapse = ", ")), "county_watch_round9_2026.csv")
      n9("r9_d28_files_fetched_n", nrow(CW[grepl("^fetched", fetched)]), "files", paste0("Revise round 9 (D28): county files fetched to the cache of the round by the link the county page gives today; none is among the files the run reads: ", paste(CW[grepl("^fetched", fetched), paste(state, county)], collapse = ", ")), "county_watch_round9_2026.csv")
      n9("r9_d28_washtenaw_archive_links_2026_n", nrow(CW[state == "MI" & county == "Washtenaw" & nzchar(href)]), "links", "Revise round 9 (D28): links on the cached copy of Washtenaw County's archive page that speak of 2026 or of 3 November (searched at no request)", "county_watch_round9_2026.csv") }
  }
  # -- fixture checks (code test only): the readers' contests against the MEDSL-based 2024 baseline contests --
  if (TEST_MODE) {
    chk <- merge(collapse_fusion(res26[!grepl(PSEUDO_RE, toupper(candidate)), .(st, office, dist, candidate, party, votes)])[, .(w = candidate[which.max(votes)], s = max(votes) / sum(votes)), by = .(st, office, dist)],
                 C24[, .(st, office, dist, w24 = winner, s24 = winner_share)], by = c("st","office","dist"))
    chk[, `:=`(same_winner = last_name(w) == last_name(w24), share_diff = abs(s - s24) * 100)]
    FX <- chk[, .(contests = .N, same_winner = sum(same_winner, na.rm = TRUE), share_within_half_point = sum(share_diff <= 0.5, na.rm = TRUE)), by = .(st, office)][order(st, office)]
    cat("Fixture check: reader contests against the MEDSL/Clerk 2024 baseline contests (winner surname and winner share):\n"); print(FX)
    fwrite(FX, file.path(OUT, "fixture_reader_checks.csv"))
    for (s in c("NC","MN","AL","SC")) { f <- FX[st == s]; num(paste0("fixture_", tolower(s), "_contests"), sum(f$contests), "contests", paste0("Code test: contests the ", s, " reader produced that also exist in the 2024 baseline contests"), "test fixture"); num(paste0("fixture_", tolower(s), "_same_winner"), sum(f$same_winner), "contests", paste0("Code test: of those, contests with the same winner surname"), "test fixture") }
    cat("Code test: two-year treated units whose share change through the path is not zero (same 2024 contest on both sides; a non-zero value beyond rounding flags a reader mismatch):\n"); print(TU[term == 2 & !is.na(d_share) & abs(d_share) > 1e-9, .(unit_id, incumbent, base_share = round(base_share, 5), out_share = round(out_share, 5), d_points = round(d_share * 100, 3))])
    num("fixture_two_year_dshare_nonzero", nrow(TU[term == 2 & !is.na(d_share) & abs(d_share) > 1e-9]), "units", "Code test: two-year treated units whose 2024-through-2026-path share change is not exactly zero (NC and SC come from another official file than the MEDSL baseline, so differences under half a point are expected there)", "test fixture")
    num("fixture_two_year_dshare_over_half_point", nrow(TU[term == 2 & !is.na(d_share) & abs(d_share) > 0.005]), "units", "Code test: two-year treated units whose share change through the path exceeds half a point (a reader mismatch)", "test fixture")
    num("fixture_two_year_dshare_n", nrow(TU[term == 2 & !is.na(d_share)]), "units", "Code test: two-year treated units with a share change through the path", "test fixture")
  }
}

# =================================================================================================
# 11g. Revise round 14 (2026-11-28; substack/post/analysis_requests.md R52; BRIEF section 8, last bullet): COUNTY EXAMPLES
#      WITH MAPS. EXPLORATORY: designed on 28 November, after the count; descriptive only. The office, the eligible states,
#      the selection rule, the places and the measures are those of NOTES.md J0.2, written and committed (d0f5b17) before
#      this code existed and before any county outcome was computed. Nothing here enters the comparison of seats.
#      2026 county files (already held or the operator's): Michigan's vote history file (D93), Ohio's workbook (D95),
#      the OpenElections Oklahoma county file (D101), Arizona's Media Export county items (D39), Georgia's Total Votes
#      workbook, sheet County Results (D25), Alabama's export (D20), North Carolina's precinct file (D11). 2022: the MEDSL
#      precinct files (D08, D08a) summed to counties. Trend: the county presidential table (D10a 2016, D07 2024).
#      Outputs: output/chart_4.png and chart_4.csv, output/county_examples_2026.csv, county_examples_pooled_2026.csv,
#      county_changes_2026.csv, county_examples_eligibility_2026.csv; ids cty_.
# =================================================================================================
if (STAGE == "2026" && !TEST_MODE) {
  LC <- grep("LC <- grep(", script_lines, fixed = TRUE)[1]
  nc14 <- function(id, value, unit, description, dataset = "2026 county files (D93,D95,D101,D39,D25,D20,D11),D08,D16") num(id, value, unit, paste("COUNTY EXAMPLES (round 14; EXPLORATORY, designed after the count; descriptive, no causal reading).", description), dataset, line = LC)
  # ---- Round 14 (R49): the record of the operator's files (what entered, what did not, and why) and of the round's requests ----
  nr14 <- function(id, value, unit, description, dataset) num(id, value, unit, paste("Revise round 14 (2026-11-28).", description), dataset, line = LC)
  of14 <- file.path(OUT, "operator_files_round14.csv")
  if (file.exists(of14)) { OF <- fread(of14, colClasses = "character", sep = ","); OFr <- OF[received == "TRUE"]
    seats_on <- function(key) if (exists("SS")) nrow(SS[source_key == key]) else NA_integer_
    st_row <- function(s_) ST26[state == s_]
    pa_cty <- if (exists("PA_IMPORT") && !is.null(PA_IMPORT)) PA_IMPORT$counties_read else character()
    why <- function(f) {
      if (grepl("^MI_votehistory", f)) return(c("TRUE", sprintf("official state file: Michigan is read from it (%s of %s counties; the file's last line: %s); %d seats of the run rest on it; step 1: %s", st_row("MI")$units_reporting, st_row("MI")$units_total, fcoalesce(MI_IMPORT$footer, "none"), seats_on("official: MI"), st_row("MI")$step1_status)))
      if (grepl("^MN_ushouse", f)) return(c(if (is.null(MN_R14)) "FALSE" else "TRUE", if (is.null(MN_R14)) "not read" else sprintf("read in place of the code's copy of 13 November for the U.S. House contests; %d candidate rows, %d differ from that copy (largest difference %s votes)", MN_R14$rows, MN_R14$rows_differ, format(MN_R14$max_abs_diff))))
      if (grepl("^OH_", f)) return(c(as.character(grepl("D95", st_row("OH")$path)), sprintf("read in place of the workbook of 4 November; step 1: %s (%s of %s)", st_row("OH")$step1_status, st_row("OH")$units_reporting, st_row("OH")$units_total)))
      if (grepl("^NY_", f)) return(c(as.character(grepl("D96", st_row("NY")$path)), sprintf("read in place of the pages of 4 November; election districts reporting %s of %s over the contests; step 1: %s", st_row("NY")$units_reporting, st_row("NY")$units_total, st_row("NY")$step1_status)))
      if (grepl("^VA_", f)) return(c(as.character(!is.null(VA_R14) && VA_R14$used), if (is.null(VA_R14)) "not read" else sprintf("lastUpdated %s against %s of the code's copy of 16 November: %s; step 1: %s", VA_R14$last_updated_operator, VA_R14$last_updated_code, if (VA_R14$used) "the operator's two feed files are read" else "the code's copy is kept", st_row("VA")$step1_status)))
      if (grepl("^PA_Monroe", f)) return(c(as.character("Monroe" %in% pa_cty), if ("Monroe" %in% pa_cty) sprintf("read into Pennsylvania's county route as a complete county (55 of 55 precincts in its largest contest); the two needed districts it serves (PA:ushouse:7 and PA:ushouse:8, both controls) still miss other counties, so no seat is added; Pennsylvania's counter: %s of %s counties", st_row("PA")$units_reporting, st_row("PA")$units_total) else "the county route did not read it"))
      if (grepl("^PA_Northumberland", f)) return(c("FALSE", "NOT entered: the report states 3 of 74 Election Day precincts reporting and 885 ballots cast, and is stamped 11/03/2026 20:12 (election night): not a complete county, so it cannot complete PA:ushouse:9; kept in uploads/D99, unread"))
      if (grepl("_wikipedia_", f)) { ttl <- if (exists("WPO")) WPO[basename(file) == f]$title else NA_character_; rv <- if (exists("WPO")) WPO[basename(file) == f]$revision_id else NA_character_
        return(c("TRUE", sprintf("read in place of the copy of 16 November (revision %s; page %s); seats of the run that take their count from it: %s (an official count wins where one exists)", rv, ttl, seats_on(paste0("Wikipedia: ", ttl))))) }
      if (grepl("openelections.*county", f)) return(c(as.character(!is.null(OE)), if (is.null(OE)) "not read" else sprintf("read: %d counties; %d contests for Congress and the legislature, %d of them holding every county the district covers; seats of the run resting on it: %s", OE$counties, nrow(OE$cov), sum(OE$cov$covered), seats_on("OpenElections: OK"))))
      if (grepl("openelections.*precinct", f)) return(c("TRUE", "read for a check only: its sums by office, district and candidate are compared with the county file's (output/import_check_openelections_ok_2026.csv); no count is taken from it"))
      c("FALSE", "no rule for this file") }
    w_ <- t(vapply(OFr$file, why, c("", ""))); OFE <- data.table(file = OFr$file, manifest_id = OFr$manifest_id, state = OFr$state, kind = OFr$kind, sha256 = OFr$sha256, entered = w_[, 1], how_or_why_not = w_[, 2])
    OFE <- rbind(OFE, OF[received != "TRUE", .(file, manifest_id, state, kind, sha256, entered = "FALSE", how_or_why_not = "NOT received: listed in the operator's notes, absent from substack/data/operator_drop/")])
    fwrite(OFE, file.path(OUT, "operator_files_entered_round14.csv")); cat("ROUND 14 (R49): the operator's files, what entered and what did not:\n"); print(OFE[, .(file = substr(file, 1, 48), entered, how = substr(how_or_why_not, 1, 120))], nrows = 40)
    nr14("r14_operator_files_received_n", nrow(OFr), "files", "Operator files of 27 and 28 November received in substack/data/operator_drop/ and copied to substack/data/uploads/ with their SHA-256 (output/operator_files_round14.csv)", "operator_files_round14.csv")
    nr14("r14_operator_files_copy_identical_n", sum(OFr$copy_identical == "TRUE"), "files", "Of those, the files whose copy in uploads/ has the same SHA-256 as the file in the drop", "operator_files_round14.csv")
    nr14("r14_operator_files_entered_n", sum(OFE$entered == "TRUE"), "files", paste0("Operator files that entered the run (read for a count, or for a check). Not entered: ", paste(OFE[entered != "TRUE" & !grepl("^NOT received", how_or_why_not)]$file, collapse = ", ")), "operator_files_entered_round14.csv")
    nr14("r14_operator_files_not_received_n", nrow(OF[received != "TRUE"]), "files", paste0("Files the operator's notes list that are not in the drop: ", paste(OF[received != "TRUE"]$file, collapse = ", ")), "operator_files_round14.csv") }
  if (!is.null(MI_IMPORT)) { nr14("mi_file_counties_n", MI_IMPORT$counties, "counties", paste0("Michigan's vote history file: counties with rows, of 83. The file's last line reads: ", fcoalesce(MI_IMPORT$footer, "none")), "D93")
    nr14("mi_file_writein_rows_dropped_n", MI_IMPORT$writein_rows, "rows", sprintf("Michigan's vote history file: county rows of declared write-in candidates dropped from the contests for Congress and the legislature (%s votes in all)", format(MI_IMPORT$writein_votes, big.mark = ",")), "D93")
    dx <- merge(unique(MI_IMPORT$county_rows[, .(office, dist, county)])[, .(in_file = .N), by = .(office, dist)], DCX[st == "MI", .(expected = uniqueN(county_fips)), by = .(office = c(ushouse = "US HOUSE", upper = "STATE SENATE", lower = "STATE HOUSE")[chamber], dist = as.integer(dist))], by = c("office", "dist"), all.x = TRUE)
    nr14("mi_file_districts_n", nrow(dx), "districts", "Michigan's vote history file: contests for Congress (13), the State Senate (38) and the State House (110) read", "D93")
    nr14("mi_file_districts_fewer_counties_than_tiger_n", nrow(dx[!is.na(expected) & in_file < expected]), "districts", "Michigan: districts for which the file holds rows from fewer counties than the district covers by TIGER (0 expected for a complete file; a county the district touches by a sliver can have no precinct)", "D93,D16") }
  if (!is.null(MN_R14)) nr14("mn_ushouse_operator_rows_differ_n", MN_R14$rows_differ, "rows", sprintf("Minnesota: candidate rows of ushouse.txt that differ between the operator's copy of 27 November and the code's copy of 13 November (of %d rows; largest difference %s votes)", MN_R14$rows, format(MN_R14$max_abs_diff)), "D94,D24")
  if (!is.null(VA_R14)) nr14("va_operator_feed_used", as.integer(VA_R14$used), "flag", sprintf("Virginia: 1 when the operator's feed files of 27 November are read (their lastUpdated %s is later than %s of the code's copy)", VA_R14$last_updated_operator, VA_R14$last_updated_code), "D97,D27")
  r14f <- file.path(OUT, "requests_round14_log.csv")
  if (file.exists(r14f)) { R14 <- fread(r14f, colClasses = "character", sep = ","); R14[, host := sub("^https?://([^/?#]+).*$", "\\1", url)]; q14 <- R14[requested == "TRUE"]
    nr14("r14_requests_n", nrow(q14), "requests", paste0("Requests sent by download_data.R in round 14, every one through the guarded requester (output/requests_round14_log.csv). Hosts: ", paste(unique(q14$host), collapse = ", ")), "requests_round14_log.csv")
    nr14("r14_hosts_n", uniqueN(q14$host), "hosts", "Round 14: hosts that received at least one request", "requests_round14_log.csv")
    nr14("r14_requests_refused_n", nrow(q14[refused == "TRUE"]), "requests", "Round 14: requests answered with a refusal, a challenge or no answer", "requests_round14_log.csv")
    nr14("r14_same_address_twice_n", sum(q14[, .N, by = .(run_id, url)]$N > 1), "addresses", "Round 14 (D43): addresses requested more than once inside one run (the limit: none)", "requests_round14_log.csv")
    nr14("r14_wikimedia_or_github_requests_n", nrow(q14[grepl("wikipedia\\.org|wikimedia\\.org|github\\.com|githubusercontent\\.com", host)]), "requests", "Round 14: requests sent to a Wikimedia host or to github.com (the limit: none; the pages and the OpenElections files are the operator's)", "requests_round14_log.csv") }
  # ---- R44 (carried from round 11) and D41: one id for the sources the post names; the Arizona seats that hold one site ----
  mf <- readLines("substack/data/MANIFEST.md", warn = FALSE, encoding = "UTF-8"); r44_ids <- c("D05", "D07", "D08", "D12", "D15", "D16", "D16b", "D19", "D20", "D21", "D22")
  r44 <- rbindlist(lapply(r44_ids, function(i) { l <- grep(paste0("^\\| ", i, " \\|"), mf, value = TRUE); if (!length(l)) return(NULL); z <- trimws(strsplit(l[1], "|", fixed = TRUE)[[1]]); data.table(id = i, dataset = substr(z[3], 1, 110), landing = { m <- regmatches(z[4], regexpr("https?://[^ ;)]+", z[4])); if (length(m)) m else z[4] }, licence = substr(z[6], 1, 60)) }))
  nr14("sources_named_in_post_manifest_rows_n", nrow(r44), "datasets", paste0("R44: the datasets the post names as its sources, each with a row in substack/data/MANIFEST.md (dataset; landing address; licence as the row states it): ", paste(sprintf("%s: %s; %s; %s", r44$id, r44$dataset, r44$landing, r44$licence), collapse = " || ")), "MANIFEST.md")
  tl_ <- fread(file.path(OPEN, "treatment_list.csv"), colClasses = "character"); az2 <- tl_[unit_id %in% c("AZ:ushouse:6", "AZ:upper:17")]
  if (nrow(az2) == 2) nr14("az_ushouse6_and_upper17_share_a_site", as.integer(length(intersect(strsplit(az2$sites[1], "[ ;,|]+")[[1]], strsplit(az2$sites[2], "[ ;,|]+")[[1]])) > 0), "flag", sprintf("D41: 1 when the treated seats AZ:ushouse:6 and AZ:upper:17 are treated by the same site of the frozen list (sites %s and %s; projects: %s | %s)", az2$sites[1], az2$sites[2], az2$projects[1], az2$projects[2]), "treatment_list.csv")
  cat("\n==== ROUND 14 (R52): county examples with maps (exploratory) ====\n")
  CN <- as.data.table(sf::st_drop_geometry(counties))[, .(county_fips = GEOID, statefp = STATEFP, county_name = NAME)]
  CN[, st := setNames(states$st, states$fips)[statefp]]; CN <- CN[!is.na(st)]
  cty_key <- function(x) { x <- toupper(iconv(as.character(x), "UTF-8", "ASCII//TRANSLIT", sub = "")); x <- sub(" COUNTY$", "", trimws(x)); x <- gsub("\\bSAINT\\b", "ST", x); gsub("[^A-Z]", "", x) }
  CN[, key := cty_key(county_name)]
  cty_party <- function(p) fifelse(grepl("^(REP|R|GOP)\\b|^REPUBLICAN", toupper(trimws(fcoalesce(p, "")))), "REPUBLICAN", fifelse(grepl("^(DEM|D|DFL)\\b|^DEMOCRAT", toupper(trimws(fcoalesce(p, "")))), "DEMOCRAT", "OTHER"))
  cty_pseudo <- function(nm) grepl("WRITE.?IN|OVER ?VOTE|UNDER ?VOTE|TOTAL VOTES|BALLOTS CAST|^TOTAL$|SCATTER|\\(WI\\)", toupper(fcoalesce(nm, "")))
  # ---- 2026, one reader per file: county name, candidate, party, votes of the office ----
  cty_2026 <- list(
    MI = function() { f <- R14_UPL("D93", "^MI_votehistory_.*\\.txt$"); if (!length(f)) return(NULL); x <- mi_votehistory_rows(f[1]); x <- x[grepl("^GOVERNOR", office_desc) & !(writein %in% "Y")]; list(office = "GOVERNOR", d = x[, .(county, candidate, party = cty_party(party_raw), votes)], src = "Michigan Department of State, vote history Election Data file (official)") },
    OH = function() { f <- R14_UPL("D95", "\\.xlsx$"); if (!length(f) || !("Statewide Offices" %in% excel_sheets(f[1]))) return(NULL); M <- as.matrix(suppressMessages(read_excel(f[1], sheet = "Statewide Offices", col_names = FALSE, col_types = "text")))
      h <- M[1, ]; for (i in seq_along(h)[-1]) if (is.na(h[i])) h[i] <- h[i - 1]; cols <- which(grepl("^Governor", h) & !is.na(M[2, ])); r0 <- which(trimws(M[, 1]) == "Percentage")[1]; rows <- seq_len(nrow(M)); rows <- rows[rows > r0 & !is.na(M[, 1]) & nzchar(trimws(M[, 1]))]
      d <- rbindlist(lapply(cols, function(j) data.table(county = trimws(M[rows, 1]), candidate = gsub("\\s+", " ", M[2, j]), votes = suppressWarnings(as.numeric(M[rows, j]))))); d <- d[!cty_pseudo(candidate)]
      d[, party := fifelse(grepl("\\(R\\)\\s*$", candidate), "REPUBLICAN", fifelse(grepl("\\(D\\)\\s*$", candidate), "DEMOCRAT", "OTHER"))]; list(office = "GOVERNOR", d = d[, .(county, candidate, party, votes)], src = "Ohio Secretary of State, unofficial canvass workbook of 27 November") },
    OK = function() { f <- R14_UPL("D101", "general_county.*\\.csv$"); if (!length(f)) return(NULL); x <- fread(f[1], colClasses = "character"); x <- x[office == "Governor"]; list(office = "GOVERNOR", d = x[, .(county, candidate, party = cty_party(party), votes = suppressWarnings(as.numeric(votes)))], src = "OpenElections Oklahoma county file (a compilation)") },
    AZ = function() { f <- file.path(FEEDS, "az_export-110326GeneralElection.json"); if (!file.exists(f)) return(NULL); j <- fromJSON(f, simplifyVector = FALSE)
      d <- rbindlist(lapply(j$localResults, function(cy) rbindlist(lapply(cy$ballotItems, function(it) { if (!grepl("^Governor", trimws(it$name))) return(NULL); o <- it$ballotOptions; if (!length(o)) return(NULL); data.table(county = as.character(cy$name), candidate = vapply(o, function(z) as.character(z$name), ""), party = cty_party(vapply(o, function(z) if (is.null(z$politicalParty)) "" else as.character(z$politicalParty), "")), votes = vapply(o, function(z) as.numeric(if (is.null(z$voteCount)) NA else z$voteCount), 0)) }))))
      if (!nrow(d)) return(NULL); list(office = "GOVERNOR", d = d[!cty_pseudo(candidate)], src = "Arizona Secretary of State, Media Export (county items)") },
    GA = function() { gx <- list.files(FEEDS, pattern = "^ga_report_.*\\.xlsx$", full.names = TRUE); if (!length(gx)) return(NULL); gx <- gx[order(file.mtime(gx), decreasing = TRUE)][1]; if (!("County Results" %in% excel_sheets(gx))) return(NULL)
      g <- as.data.table(suppressMessages(read_excel(gx, sheet = "County Results", col_types = "text"))); setnames(g, tolower(trimws(names(g)))); g <- g[`office name` == "Governor" & !cty_pseudo(`ballot name`)]
      list(office = "GOVERNOR", d = g[, .(county, candidate = `ballot name`, party = cty_party(party), votes = suppressWarnings(as.numeric(total)))], src = "Georgia Secretary of State, Total Votes workbook, sheet County Results (marked official)") },
    AL = function() { f <- list.files(file.path(UPL, "D20"), pattern = "\\.xlsx$", full.names = TRUE); if (!length(f)) return(NULL); a <- as.data.table(suppressMessages(read_excel(f[1], sheet = 1, col_types = "text"))); a <- a[toupper(trimws(`Contest Title`)) == "GOVERNOR" & !cty_pseudo(`Candidate Name`)]
      list(office = "GOVERNOR", d = a[, .(county = `County Name`, candidate = `Candidate Name`, party = cty_party(`Party Code`), votes = suppressWarnings(as.numeric(Votes)))], src = "Alabama Secretary of State, election night export of 4 November") },
    NC = function() { z <- file.path(CACHE, "nc_results_pct_20261103.zip"); if (!file.exists(z) || nc_zip_is_placeholder(z)) return(NULL); d <- read_nc_official(z); d <- d[toupper(trimws(contest)) == "US SENATE" & !cty_pseudo(candidate)]
      list(office = "US SENATE", d = d[, .(county, candidate, party, votes = as.numeric(votes))], src = "North Carolina State Board of Elections, precinct results file") })
  # ---- 2022: the MEDSL precinct file of the state, summed to counties (named candidates; a county that reports a TOTAL mode uses only it) ----
  cty_2022 <- function(st_, office_) { rds <- file.path(DERIVED, sprintf("county_office_2022_%s_%s.rds", tolower(st_), gsub(" ", "_", tolower(office_)))); if (file.exists(rds)) return(readRDS(rds))
    base <- file.path(CACHE, sprintf("medsl_2022_%s", tolower(st_))); f <- c(paste0(base, ".tab"), paste0(base, ".csv"), paste0(base, ".zip")); f <- f[file.exists(f)]; if (!length(f)) return(NULL); f <- f[1]
    sel <- c("office", "party_simplified", "mode", "votes", "county_fips", "stage", "special", "writein", "candidate")
    d <- if (grepl("\\.zip$", f)) { inner <- unzip(f, list = TRUE)$Name; inner <- inner[grepl("\\.(csv|tab|txt)$", inner)][1]; fread(cmd = sprintf("unzip -p %s '%s'", f, inner), select = sel) } else fread(f, select = sel, sep = if (grepl("\\.tab$", f)) "\t" else "auto", quote = "\"")
    d <- d[toupper(office) == office_]; if ("stage" %in% names(d)) d <- d[toupper(stage) %in% c("GEN", "GENERAL") | is.na(stage)]
    d <- d[is.na(special) | toupper(as.character(special)) %in% c("FALSE", "0", "")]; d <- d[!(toupper(as.character(writein)) %in% c("TRUE", "1")) & !cty_pseudo(candidate)]
    d[, mode := toupper(mode)]; d <- d[!is.na(county_fips)]; d[, county_fips := sprintf("%05d", as.integer(county_fips))]
    d <- d[, if (any(mode == "TOTAL")) .SD[mode == "TOTAL"] else .SD, by = county_fips]
    d[, party := fifelse(toupper(party_simplified) == "REPUBLICAN", "REPUBLICAN", fifelse(toupper(party_simplified) %in% c("DEMOCRAT", "DEMOCRATIC"), "DEMOCRAT", "OTHER"))]
    out <- d[, .(votes = sum(as.numeric(votes), na.rm = TRUE)), by = .(county_fips, party)]; saveRDS(out, rds); out }
  wide <- function(d, yr) { w <- dcast(d[, .(v = sum(votes, na.rm = TRUE)), by = .(county_fips, party)], county_fips ~ party, value.var = "v", fill = 0); for (p_ in c("DEMOCRAT", "REPUBLICAN", "OTHER")) if (!(p_ %in% names(w))) w[, (p_) := 0]; w[, .(county_fips, dem = DEMOCRAT, rep = REPUBLICAN, oth = OTHER)][, setNames(.SD, c("county_fips", paste0(c("dem", "rep", "oth"), yr)))] }
  EL <- list(); CC <- list()
  for (st_ in names(cty_2026)) { r <- tryCatch(cty_2026[[st_]](), error = function(e) { cat("  county reader error,", st_, ":", conditionMessage(e), "\n"); NULL }); cn <- CN[st == st_]; why <- ""
    if (is.null(r) || !nrow(r$d)) { EL[[st_]] <- data.table(st = st_, office = NA_character_, counties = nrow(cn), counties_2026 = 0L, counties_2022 = 0L, eligible = FALSE, why = "no 2026 county rows read for the office", source_2026 = NA_character_); next }
    d26 <- copy(r$d)[, key := cty_key(county)]; d26 <- merge(d26, cn[, .(key, county_fips)], by = "key", all.x = TRUE); unm <- unique(d26[is.na(county_fips)]$county)
    w26 <- wide(d26[!is.na(county_fips)], "26"); d22 <- tryCatch(cty_2022(st_, r$office), error = function(e) { cat("  2022 county reader error,", st_, ":", conditionMessage(e), "\n"); NULL })
    w22 <- if (is.null(d22) || !nrow(d22)) NULL else wide(d22[county_fips %in% cn$county_fips], "22")
    ok26 <- nrow(w26[dem26 > 0 & rep26 > 0 & county_fips %in% cn$county_fips]); ok22 <- if (is.null(w22)) 0L else nrow(w22[dem22 > 0 & rep22 > 0])
    elig <- ok26 == nrow(cn) && ok22 == nrow(cn) && !length(unm)
    if (!elig) why <- paste0(if (ok26 < nrow(cn)) sprintf("2026: Democratic and Republican votes in %d of %d counties; ", ok26, nrow(cn)) else "", if (ok22 < nrow(cn)) sprintf("2022 (MEDSL): Democratic and Republican votes in %d of %d counties; ", ok22, nrow(cn)) else "", if (length(unm)) paste0("county names not matched: ", paste(unm, collapse = ", ")) else "")
    EL[[st_]] <- data.table(st = st_, office = r$office, counties = nrow(cn), counties_2026 = ok26, counties_2022 = ok22, eligible = elig, why = why, source_2026 = r$src)
    if (elig) CC[[st_]] <- merge(merge(cn[, .(st, county_fips, county_name)], w26, by = "county_fips"), w22, by = "county_fips")[, office := r$office] }
  EL <- rbindlist(EL, fill = TRUE); fwrite(EL, file.path(OUT, "county_examples_eligibility_2026.csv")); cat("County examples: eligibility of the states tried (J0.2):\n"); print(EL[, .(st, office, counties, counties_2026, counties_2022, eligible, why = substr(why, 1, 90))])
  nc14("cty_states_tried_n", nrow(EL), "states", paste0("States whose 2026 county-level file was tried for the governor's race (U.S. Senate where no governor's race stood in 2022 and 2026): ", paste(EL$st, collapse = ", ")))
  nc14("cty_states_eligible_n", sum(EL$eligible), "states", paste0("Of those, the states with Democratic and Republican votes for the office in every county in 2026 and in the MEDSL 2022 precinct returns: ", paste(EL[eligible == TRUE, paste0(st, " (", tolower(office), ")")], collapse = ", "), if (any(!EL$eligible)) paste0(". Not eligible: ", paste(EL[eligible == FALSE, paste0(st, " (", why, ")")], collapse = " | ")) else ""))
  if (length(CC)) {
    CC <- rbindlist(CC)
    # the presidential trend: county and state two-party shares of 2016 and 2024 (the county table PC; the state's share from county votes)
    pv16f <- file.path(DERIVED, "county_pres_votes_2016.rds")
    if (!file.exists(pv16f)) { p16 <- fread(file.path(CACHE, "medsl_2016_precinct_president.tab"), sep = "\t", select = c("state_postal", "county_fips", "mode", "votes", "office", "candidate_normalized")); p16 <- p16[state_postal %in% states$st & toupper(office) %like% "PRESIDENT" & !is.na(county_fips)]; p16[, mode := tolower(mode)]
      p16 <- p16[, if (any(mode == "total")) .SD[mode == "total"] else .SD, by = .(state_postal, county_fips)]; p16[, party := fifelse(tolower(candidate_normalized) %like% "trump", "r", fifelse(tolower(candidate_normalized) %like% "clinton", "d", NA_character_))]
      P16v <- dcast(p16[!is.na(party), .(v = sum(votes, na.rm = TRUE)), by = .(st = state_postal, county_fips = sprintf("%05d", as.integer(county_fips)), party)], st + county_fips ~ party, value.var = "v", fill = 0); saveRDS(P16v, pv16f); rm(p16) }
    P16v <- readRDS(pv16f)[st %in% unique(CC$st), .(st, county_fips, r16 = r, d16 = d)]
    P24v <- rbindlist(lapply(unique(CC$st), function(s_) { d <- read_medsl(s_, 2024); if (is.null(d)) return(NULL); p <- d[office == "US PRESIDENT" & party %in% c("DEMOCRAT", "REPUBLICAN"), .(v = sum(votes, na.rm = TRUE)), by = .(county_fips, county_name, party)]
      cnm <- CN[st == s_, .(key, fips_from_name = county_fips)]; p[, key := cty_key(county_name)]; p <- merge(p, cnm, by = "key", all.x = TRUE); p[, cf := fifelse(!is.na(county_fips) & county_fips != "", sprintf("%05d", as.integer(county_fips)), fips_from_name)]
      w <- dcast(p[!is.na(cf), .(v = sum(v)), by = .(county_fips = cf, party)], county_fips ~ party, value.var = "v", fill = 0); data.table(st = s_, county_fips = w$county_fips, r24 = w$REPUBLICAN, d24 = w$DEMOCRAT) }))
    CC <- merge(merge(CC, P16v[, .(county_fips, r16, d16)], by = "county_fips", all.x = TRUE), P24v[, .(county_fips, r24, d24)], by = "county_fips", all.x = TRUE)
    # AMENDMENT of 28 November, made after the first test run of this block and before the run of record (NOTES.md, J5): the MEDSL
    # 2016 precinct file holds 30 of Georgia's 159 counties, so the trend of J0.2 (2016 to 2024) cannot be computed there. The trend
    # of J0.2 is kept as written and is left empty for a state whose 2016 file lacks a county; a second trend, the county's
    # presidential change of 2020 to 2024 minus the state's (one cycle; the VEST 2020 county table, complete in every eligible
    # state), is computed for every state beside it (measures n20_a and n20_b).
    P20v <- readRDS(vest_file)[, .(county_fips, r20 = r, d20 = d)]; CC <- merge(CC, P20v, by = "county_fips", all.x = TRUE)
    # measures (J0.2): (a) the Republican two-party share; (b) the incumbent party's share of all votes for the office
    CC[, `:=`(a22 = 100 * rep22 / (dem22 + rep22), a26 = 100 * rep26 / (dem26 + rep26))]
    STT <- CC[, .(dem22 = sum(dem22), rep22 = sum(rep22), oth22 = sum(oth22), dem26 = sum(dem26), rep26 = sum(rep26), oth26 = sum(oth26), r16 = sum(r16, na.rm = TRUE), d16 = sum(d16, na.rm = TRUE), r24 = sum(r24, na.rm = TRUE), d24 = sum(d24, na.rm = TRUE), r20 = sum(r20, na.rm = TRUE), d20 = sum(d20, na.rm = TRUE), cov16 = all(!is.na(r16) & !is.na(d16) & !is.na(r24)), cov20 = all(!is.na(r20) & !is.na(r24)), n16 = sum(!is.na(r16)), counties = .N, office = office[1]), by = st]
    STT[, inc_party := fifelse(rep22 > dem22, "REPUBLICAN", "DEMOCRAT")]
    STT[, `:=`(s_a22 = 100 * rep22 / (dem22 + rep22), s_a26 = 100 * rep26 / (dem26 + rep26), s_b22 = 100 * fifelse(inc_party == "REPUBLICAN", rep22, dem22) / (dem22 + rep22 + oth22), s_b26 = 100 * fifelse(inc_party == "REPUBLICAN", rep26, dem26) / (dem26 + rep26 + oth26), s_p16 = 100 * r16 / (r16 + d16), s_p24 = 100 * r24 / (r24 + d24), s_p20 = 100 * r20 / (r20 + d20))]
    cat("County examples: the presidential county tables by state (counties with a 2016 share; J0.2's trend needs every county):\n"); print(STT[, .(st, counties, n16, cov16, cov20)])
    CC <- merge(CC, STT[, .(st, inc_party, s_da = s_a26 - s_a22, s_db = s_b26 - s_b22, s_dp = fifelse(cov16, s_p24 - s_p16, NA_real_), s_dp20 = fifelse(cov20, s_p24 - s_p20, NA_real_))], by = "st")
    CC[, `:=`(b22 = 100 * fifelse(inc_party == "REPUBLICAN", rep22, dem22) / (dem22 + rep22 + oth22), b26 = 100 * fifelse(inc_party == "REPUBLICAN", rep26, dem26) / (dem26 + rep26 + oth26), p16 = 100 * r16 / (r16 + d16), p24 = 100 * r24 / (r24 + d24), p20 = 100 * r20 / (r20 + d20))]
    CC[, `:=`(da = a26 - a22, db = b26 - b22)]; CC[, `:=`(rel_a = da - s_da, rel_b = db - s_db, trend = ((p24 - p16) - s_dp) / 2, trend20 = (p24 - p20) - s_dp20)]
    CC[, `:=`(net_a = rel_a - trend, net_b = rel_b - fifelse(inc_party == "REPUBLICAN", 1, -1) * trend, n20_a = rel_a - trend20, n20_b = rel_b - fifelse(inc_party == "REPUBLICAN", 1, -1) * trend20)]
    nc14("cty_trend_2016_states_complete_n", nrow(STT[cov16 == TRUE]), "states", paste0("Eligible states in which every county has a 2016 and a 2024 presidential share, so the trend of J0.2 (2016 to 2024, halved) is computed: ", paste(STT[cov16 == TRUE]$st, collapse = ", "), ". Without it: ", paste(STT[cov16 == FALSE, sprintf("%s (%d of %d counties in the MEDSL 2016 precinct file)", st, n16, counties)], collapse = ", "), ". The amended trend (2020 to 2024, one cycle) is computed in every eligible state"), "D10a,D10b,D07")
    # places: host, adjacent (TIGER polygons that touch the host, same state, not a host), rest of the state
    SR <- fread(file.path(OPEN, "site_register.csv"), colClasses = "character", na.strings = c("", "NA"))[in_2026_list == "TRUE" & !is.na(county_fips)]
    SR[, `:=`(size_mw = suppressWarnings(as.numeric(size_mw)), lon = as.numeric(lon), lat = as.numeric(lat))]; SRE <- SR[state %in% unique(CC$st)]
    hosts <- unique(SRE$county_fips); geo <- sf::st_transform(counties[counties$GEOID %in% CC$county_fips, c("GEOID", "NAME", "STATEFP")], 5070); tch <- sf::st_touches(geo)
    ADJ <- rbindlist(lapply(which(geo$GEOID %in% hosts), function(i) { j <- tch[[i]]; j <- j[geo$STATEFP[j] == geo$STATEFP[i] & !(geo$GEOID[j] %in% hosts)]; data.table(host = geo$GEOID[i], county_fips = geo$GEOID[j]) }))
    CC[, role := fifelse(county_fips %in% hosts, "host", fifelse(county_fips %in% ADJ$county_fips, "adjacent", "rest"))]
    HC <- SRE[, .(sites = paste(site_id, collapse = " "), projects = paste(project, collapse = "; "), contested = if (any(contested == "contested")) "contested" else "quiet", max_size_mw = suppressWarnings(max(size_mw, na.rm = TRUE)), earliest = min(date)), by = .(st = state, county_fips)]; HC[!is.finite(max_size_mw), max_size_mw := NA_real_]
    fwrite(CC[order(st, county_fips), .(st, county_fips, county_name, office, role, incumbent_party = inc_party, rep_two_party_2022 = a22, rep_two_party_2026 = a26, change_a = da, state_change_a = s_da, change_a_minus_state = rel_a, incumbent_share_2022 = b22, incumbent_share_2026 = b26, change_b = db, state_change_b = s_db, change_b_minus_state = rel_b, pres_two_party_2016 = p16, pres_two_party_2020 = p20, pres_two_party_2024 = p24, trend_T = trend, change_a_net_of_trend = net_a, change_b_net_of_trend = net_b, trend_2020_2024 = trend20, change_a_net_of_trend_2020_2024 = n20_a, change_b_net_of_trend_2020_2024 = n20_b)], file.path(OUT, "county_changes_2026.csv"))
    MS <- c(rel_a = "the change in the Republican two-party share, the county's minus the state's", net_a = "the change in the Republican two-party share, the county's minus the state's, net of the county's own presidential trend of 2016 to 2024", rel_b = "the change in the incumbent party's share of all votes for the office, the county's minus the state's", net_b = "the change in the incumbent party's share, the county's minus the state's, net of the county's own trend",
            n20_a = "the change in the Republican two-party share, the county's minus the state's, net of the county's presidential change of 2020 to 2024 relative to the state's (the amended trend, one cycle; added on 28 November because the 2016 file lacks most Georgia counties)", n20_b = "the change in the incumbent party's share, the county's minus the state's, net of the county's presidential change of 2020 to 2024 relative to the state's (the amended trend)")
    hrow <- function(h) { s_ <- CC[county_fips == h]$st; a_ <- CC[county_fips %in% ADJ[host == h]$county_fips]; r_ <- CC[st == s_ & role == "rest"]; x <- CC[county_fips == h]
      o <- data.table(st = s_, county_fips = h, county_name = x$county_name, n_adjacent = nrow(a_), n_rest = nrow(r_)); for (m in names(MS)) { set(o, j = paste0("host_", m), value = x[[m]]); set(o, j = paste0("adjacent_", m), value = if (nrow(a_)) mean(a_[[m]], na.rm = TRUE) else NA_real_); set(o, j = paste0("rest_", m), value = mean(r_[[m]], na.rm = TRUE))
        set(o, j = paste0("host_minus_rest_", m), value = o[[paste0("host_", m)]] - o[[paste0("rest_", m)]]); set(o, j = paste0("adjacent_minus_rest_", m), value = o[[paste0("adjacent_", m)]] - o[[paste0("rest_", m)]]) }; o }
    HR <- merge(rbindlist(lapply(hosts, hrow)), HC, by = c("st", "county_fips")); HR <- merge(HR, STT[, .(st, office, inc_party, state_change_a = s_a26 - s_a22, state_change_b = s_b26 - s_b22)], by = "st")
    # ---- the selection rule (J0.2): the two largest contested and the two largest quiet sites by planned power, one per state ----
    cand <- SRE[!is.na(size_mw)][order(-size_mw, date)]; picks <- character(); taken <- character()
    for (k in 1:2) for (cls in c("contested", "quiet")) { c_ <- cand[contested == cls & !(state %in% taken)]; if (nrow(c_)) { picks <- c(picks, c_$site_id[1]); taken <- c(taken, c_$state[1]) } }
    EX <- SRE[match(picks, site_id), .(example = seq_along(picks), site_id, project, st = state, county_fips, county_name, size_mw, contested, date, lon, lat)]
    cat("County examples: sites eligible for the rule (a power figure, an eligible state), by planned power:\n"); print(cand[, .(site_id, project = substr(project, 1, 40), state, county_name, size_mw, contested, date)]); cat("Selected by the rule:\n"); print(EX[, .(example, site_id, project = substr(project, 1, 40), st, county_name, size_mw, contested)])
    EXR <- merge(EX[, .(example, site_id, project, size_mw, site_contested = contested, date, county_fips)], HR, by = "county_fips")[order(example)]
    fwrite(EXR, file.path(OUT, "county_examples_2026.csv")); fwrite(HR[order(st, county_fips)], file.path(OUT, "county_examples_hosts_2026.csv"))
    nc14("cty_sites_eligible_n", nrow(cand), "sites", "Sites of the frozen 2026 list in an eligible state with a planned power figure (the sites the selection rule ranks)")
    nc14("cty_examples_n", nrow(EXR), "examples", paste0("Examples the rule selects (the two largest contested and the two largest quiet sites by planned power, one per state): ", paste(sprintf("%s, %s County, %s (%s MW, %s)", EXR$project, EXR$county_name, EXR$st, format(EXR$size_mw), EXR$site_contested), collapse = "; ")))
    for (i in seq_len(nrow(EXR))) { e <- EXR[i]; tg <- sprintf("cty_ex%d_", e$example); who <- sprintf("Example %d: %s County, %s (%s, %s MW, %s; the %s race, 2022 to 2026; incumbent party %s)", e$example, e$county_name, e$st, e$project, format(e$size_mw), e$site_contested, tolower(e$office), tolower(e$inc_party))
      nc14(paste0(tg, "adjacent_n"), e$n_adjacent, "counties", paste0(who, ": adjacent counties (same state, touching the host, not hosts themselves)")); nc14(paste0(tg, "rest_n"), e$n_rest, "counties", paste0(who, ": counties in the rest of the state (neither a host of a listed site nor adjacent to one)"))
      nc14(paste0(tg, "state_change_a"), e$state_change_a, "percentage points", paste0(who, ": the state's change in the Republican two-party share (state totals)")); nc14(paste0(tg, "state_change_b"), e$state_change_b, "percentage points", paste0(who, ": the state's change in the incumbent party's share of all votes for the office"))
      for (m in names(MS)) for (w_ in c("host", "adjacent", "rest", "host_minus_rest", "adjacent_minus_rest")) nc14(paste0(tg, w_, "_", m), e[[paste0(w_, "_", m)]], "percentage points", sprintf("%s: %s, %s", who, c(host = "the host county", adjacent = "unweighted mean of the adjacent counties", rest = "unweighted mean of the counties in the rest of the state", host_minus_rest = "the host county minus the rest of the state", adjacent_minus_rest = "the adjacent counties minus the rest of the state")[[w_]], MS[[m]])) }
    # ---- pooled over every host county of a listed site in an eligible state ----
    PO <- rbindlist(lapply(c("all", "contested", "quiet"), function(g_) { h <- if (g_ == "all") HR else HR[contested == g_]; rbindlist(lapply(names(MS), function(m) rbindlist(lapply(c("host_minus_rest", "adjacent_minus_rest"), function(w_) { v <- h[[paste0(w_, "_", m)]]; v <- v[!is.na(v)]; n <- length(v); se <- if (n > 1) sd(v) / sqrt(n) else NA_real_
      data.table(group = g_, measure = m, comparison = w_, n_host_counties = n, mean_points = if (n) mean(v) else NA_real_, median_points = if (n) stats::median(v) else NA_real_, n_positive = sum(v > 0), n_negative = sum(v < 0), ci90_low = if (n >= 20) mean(v) - qt(0.95, n - 1) * se else NA_real_, ci90_high = if (n >= 20) mean(v) + qt(0.95, n - 1) * se else NA_real_, interval_reported = n >= 20) })))) }))
    fwrite(PO, file.path(OUT, "county_examples_pooled_2026.csv")); cat("County examples, pooled over every host county with county data:\n"); print(PO[, .(group, measure, comparison, n = n_host_counties, mean = round(mean_points, 3), median = round(median_points, 3), pos = n_positive, neg = n_negative, ci90_low, ci90_high)], nrows = 50)
    nc14("cty_pool_host_counties_n", nrow(HR), "counties", paste0("Host counties of a listed site in an eligible state (every one enters the pooled comparison): ", paste(sprintf("%s %s", HR$county_name, HR$st), collapse = ", "), ". Under 20, so no interval is reported"))
    nc14("cty_pool_host_counties_contested_n", nrow(HR[contested == "contested"]), "counties", "Of those host counties, the counties with a contested project"); nc14("cty_pool_host_counties_quiet_n", nrow(HR[contested == "quiet"]), "counties", "Of those host counties, the counties with quiet projects only")
    for (i in seq_len(nrow(PO))) { e <- PO[i]; tg <- sprintf("cty_pool_%s%s_%s", if (e$group == "all") "" else paste0(e$group, "_"), e$comparison, e$measure); gl <- c(all = "every host county", contested = "host counties with a contested project", quiet = "host counties with quiet projects only")[[e$group]]; cl <- c(host_minus_rest = "the host county minus the unweighted mean of the rest of its state", adjacent_minus_rest = "the unweighted mean of the host's adjacent counties minus that of the rest of its state")[[e$comparison]]
      nc14(paste0(tg, "_mean"), e$mean_points, "percentage points", sprintf("Pooled, %s: mean over host counties of %s; %s", gl, cl, MS[[e$measure]])); nc14(paste0(tg, "_n"), e$n_host_counties, "counties", sprintf("Host counties behind that mean (%s; %s; %s)", gl, e$comparison, e$measure))
      if (e$group == "all") { nc14(paste0(tg, "_median"), e$median_points, "percentage points", sprintf("Pooled, %s: median over host counties of %s; %s", gl, cl, MS[[e$measure]])); nc14(paste0(tg, "_negative_n"), e$n_negative, "counties", sprintf("Pooled, %s: host counties in which %s is below zero; %s", gl, cl, MS[[e$measure]])) }
      if (isTRUE(e$interval_reported)) { nc14(paste0(tg, "_ci_low"), e$ci90_low, "percentage points", "90 percent t-interval over host counties, lower bound (reported only from 20 host counties)"); nc14(paste0(tg, "_ci_high"), e$ci90_high, "percentage points", "90 percent t-interval over host counties, upper bound") } }
    # ---- Correction pass of 28 November (review_analysis_v16.md, section 4, items 1 to 3; NOTES.md J9): the hosts and their neighbours
    # against the STATE'S OWN swing (host_rel_a, adjacent_rel_a: the county's change minus the change of the state's totals), beside the
    # comparison with the unweighted mean of the other counties (rest_rel_a), which lies above the state's own change wherever small
    # counties moved toward Republicans relative to the statewide total. No earlier id changes; the new ids start cty_.
    STN <- c(MI = "Michigan", OH = "Ohio", OK = "Oklahoma", AZ = "Arizona", GA = "Georgia", AL = "Alabama", NC = "North Carolina"); f2 <- function(v) sprintf("%+.2f", v)
    k_below <- sum(EXR$host_rel_a < 0); k_above <- sum(EXR$host_rel_a > 0); n_word <- function(n) if (n >= 1 && n <= 10) c("one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten")[n] else as.character(n)
    t4 <- sprintf("In %s data center counties, Republicans ran behind their state's swing in %d and ahead of it in %d", n_word(nrow(EXR)), k_below, k_above)
    ex_lab <- function(sel) if (any(sel)) paste(sprintf("%s %s (%s)", EXR$county_name[sel], EXR$st[sel], f2(EXR$host_rel_a[sel])), collapse = ", ") else "none"
    nc14("cty_examples_host_below_state_swing_n", k_below, "examples", paste0("Example host counties (of ", nrow(EXR), ") whose change in the Republican two-party share, 2022 to 2026, is BELOW their state's own change (state totals): ", ex_lab(EXR$host_rel_a < 0), ". The first count in the title of chart 4; the title as drawn: ", t4))
    nc14("cty_examples_host_above_state_swing_n", k_above, "examples", paste0("Example host counties (of ", nrow(EXR), ") whose change in the Republican two-party share, 2022 to 2026, is ABOVE their state's own change (state totals): ", ex_lab(EXR$host_rel_a > 0), ". The second count in the title of chart 4"))
    hv <- HR$host_rel_a[!is.na(HR$host_rel_a)]; av <- HR$adjacent_rel_a[!is.na(HR$adjacent_rel_a)]; sw_txt <- "against the state's own swing (the county's change in the Republican two-party share, 2022 to 2026, minus the change of the state's totals; not the comparison with the unweighted mean of other counties)"
    nc14("cty_pool_host_rel_a_mean", mean(hv), "percentage points", sprintf("Pooled, every host county: mean over the %d host counties of the host county's change %s. Under 20 counties, so no interval", length(hv), sw_txt))
    nc14("cty_pool_host_rel_a_median", stats::median(hv), "percentage points", sprintf("Pooled, every host county: median over the %d host counties of the host county's change %s", length(hv), sw_txt))
    nc14("cty_pool_host_rel_a_negative_n", sum(hv < 0), "counties", sprintf("Pooled, every host county: host counties (of %d) whose change %s is below zero: %s", length(hv), sw_txt, paste(sprintf("%s %s (%s)", HR[host_rel_a < 0]$county_name, HR[host_rel_a < 0]$st, f2(HR[host_rel_a < 0]$host_rel_a)), collapse = ", ")))
    nc14("cty_pool_host_rel_a_positive_n", sum(hv > 0), "counties", sprintf("Pooled, every host county: host counties (of %d) whose change %s is above zero: %s", length(hv), sw_txt, paste(sprintf("%s %s (%s)", HR[host_rel_a > 0]$county_name, HR[host_rel_a > 0]$st, f2(HR[host_rel_a > 0]$host_rel_a)), collapse = ", ")))
    nc14("cty_pool_host_rel_a_n", length(hv), "counties", "Host counties behind the pooled figures of the hosts against the state's own swing")
    i_big <- which.max(abs(HR$host_rel_a))
    nc14("cty_pool_host_rel_a_mean_without_largest", mean(HR$host_rel_a[-i_big], na.rm = TRUE), "percentage points", sprintf("Pooled: the mean of the host county's change %s, WITHOUT the host county with the largest absolute value, %s County, %s (%s); %d host counties left", sw_txt, HR$county_name[i_big], STN[[HR$st[i_big]]], f2(HR$host_rel_a[i_big]), sum(!is.na(HR$host_rel_a[-i_big]))))
    nc14("cty_pool_adjacent_rel_a_mean", mean(av), "percentage points", sprintf("Pooled, every host county: mean over the %d host counties of the unweighted mean of the host's adjacent counties, each county's change %s. Under 20 counties, so no interval", length(av), sw_txt))
    nc14("cty_pool_adjacent_rel_a_median", stats::median(av), "percentage points", sprintf("Pooled, every host county: median over the %d host counties of the unweighted mean of the host's adjacent counties, each county's change %s", length(av), sw_txt))
    nc14("cty_pool_adjacent_rel_a_negative_n", sum(av < 0), "counties", sprintf("Pooled, every host county: host counties (of %d) whose adjacent counties' mean change %s is below zero: %s", length(av), sw_txt, paste(sprintf("%s %s (%s)", HR[adjacent_rel_a < 0]$county_name, HR[adjacent_rel_a < 0]$st, f2(HR[adjacent_rel_a < 0]$adjacent_rel_a)), collapse = ", ")))
    nc14("cty_pool_adjacent_rel_a_positive_n", sum(av > 0), "counties", sprintf("Pooled, every host county: host counties (of %d) whose adjacent counties' mean change %s is above zero", length(av), sw_txt))
    RS <- CC[role == "rest", .(rest_rel_a = mean(rel_a, na.rm = TRUE), n_rest = .N), by = st][order(st)]
    rest_txt <- "the average other county (the unweighted mean, over the state's counties that neither hold nor touch a listed site, of the county's change in the Republican two-party share, 2022 to 2026, minus the change of the state's totals)"
    nc14("cty_states_rest_rel_a_positive_n", nrow(RS[rest_rel_a > 0]), "states", sprintf("Eligible states (of %d) in which %s is above zero, so that an average over counties, which weighs a small county like a large one, lies above the state's own change. By state: %s", nrow(RS), rest_txt, paste(sprintf("%s %s (%d counties)", RS$st, f2(RS$rest_rel_a), RS$n_rest), collapse = ", ")))
    nc14("cty_states_rest_rel_a_min", min(RS$rest_rel_a), "percentage points", sprintf("The smallest value over the %d eligible states of %s: %s", nrow(RS), rest_txt, STN[[RS$st[which.min(RS$rest_rel_a)]]]))
    nc14("cty_states_rest_rel_a_max", max(RS$rest_rel_a), "percentage points", sprintf("The largest value over the %d eligible states of %s: %s", nrow(RS), rest_txt, STN[[RS$st[which.max(RS$rest_rel_a)]]]))
    cat("CORRECTION PASS (review_analysis_v16.md, section 4): hosts and neighbours against the state's own swing, by host county:\n"); print(HR[order(st, county_fips), .(st, county_name, contested, host_rel_a = round(host_rel_a, 2), adjacent_rel_a = round(adjacent_rel_a, 2), rest_rel_a = round(rest_rel_a, 2), host_n20_a = round(host_n20_a, 2), rest_n20_a = round(rest_n20_a, 2))]); cat("The average other county by eligible state:\n"); print(RS[, .(st, n_rest, rest_rel_a = round(rest_rel_a, 2))])
    # ---- the map: one panel per example state, one shared diverging scale, the host and its neighbours outlined, the site marked ----
    if (nrow(EXR) && requireNamespace("patchwork", quietly = TRUE)) {
      MD <- merge(geo, as.data.frame(CC[, .(GEOID = county_fips, st, role, rel_a)]), by = "GEOID"); lim <- ceiling(as.numeric(stats::quantile(abs(CC[st %in% EXR$st]$rel_a), 0.98, na.rm = TRUE)))
      f1 <- function(v) sprintf("%+.1f", fifelse(abs(v) < 0.05, 0, v))   # one decimal with its sign; a value that rounds to zero is written +0.0, never -0.0
      # the panel line (review_analysis_v16.md, section 4, item 2), broken at fixed places so that no line is clipped at phone width (the longest line holds about 47 characters)
      panel_line <- function(e) paste(c(sprintf("%s MW, %s.", format(round(e$size_mw), big.mark = ","), e$site_contested), sprintf("Against the state's swing: host %s,", f1(e$host_rel_a)), sprintf("neighbours %s, average other county %s.", f1(e$adjacent_rel_a), f1(e$rest_rel_a)), sprintf("Net of each county's 2020-24 trend: host %s,", f1(e$host_n20_a)), sprintf("average other county %s", f1(e$rest_n20_a))), collapse = "\n")
      mk_panels <- function(MD, MD0 = MD) lapply(seq_len(nrow(EXR)), function(i) { e <- EXR[i]; g <- MD[MD$st == e$st, ]; bb <- sf::st_bbox(MD0[MD0$st == e$st, ]); hst <- g[g$GEOID == e$county_fips, ]; adj <- g[g$GEOID %in% ADJ[host == e$county_fips]$county_fips, ]; oth <- g[g$role == "host" & g$GEOID != e$county_fips, ]
        pt <- sf::st_transform(sf::st_as_sf(data.frame(lon = EX$lon[i], lat = EX$lat[i]), coords = c("lon", "lat"), crs = 4269), 5070)
        ggplot(g) + geom_sf(aes(fill = rel_a), colour = "grey70", linewidth = 0.08) + geom_sf(data = adj, fill = NA, colour = "black", linewidth = 0.45) + geom_sf(data = hst, fill = NA, colour = "black", linewidth = 1.15) + { if (nrow(oth)) geom_sf(data = oth, fill = NA, colour = "black", linewidth = 0.45, linetype = "22") } +
          geom_sf(data = pt, shape = 21, fill = "#ffd92f", colour = "black", size = 2.6, stroke = 0.8) + { if (!identical(MD, MD0)) coord_sf(xlim = c(bb[["xmin"]], bb[["xmax"]]), ylim = c(bb[["ymin"]], bb[["ymax"]])) } +   # J10: a drawing from simplified polygons keeps the panel limits of the full geometry, so no text moves
          scale_fill_gradient2(low = "#2166ac", mid = "white", high = "#b2182b", midpoint = 0, limits = c(-lim, lim), oob = scales::squish, name = "County change minus state change,\nRepublican two-party share (points)") +
          labs(title = sprintf("%s County, %s", e$county_name, STN[[e$st]]), subtitle = panel_line(e)) +
          theme_void(base_size = 16) + theme(plot.title = element_text(size = 13, face = "bold"), plot.subtitle = element_text(size = 10.5, lineheight = 1.05), legend.position = "bottom", legend.title = element_text(size = 11), legend.text = element_text(size = 10), legend.key.width = unit(1.6, "cm"), plot.margin = margin(4, 4, 4, 4)) }); panels <- mk_panels(MD)
      k_neg <- sum(EXR$host_minus_rest_rel_a < 0)
      offs <- unique(EXR[, .(st, office)]); off_txt <- paste(vapply(unique(offs$office), function(o) sprintf("%s (%s)", if (o == "GOVERNOR") "governor" else "U.S. Senate", paste(offs[office == o]$st, collapse = ", ")), ""), collapse = "; ")
      mk_g4 <- function(panels) patchwork::wrap_plots(panels, ncol = 2, guides = "collect", widths = c(1, 1), heights = c(1, 1)) + patchwork::plot_annotation(title = paste(strwrap(t4, 56), collapse = "\n"),
        subtitle = paste(strwrap(sprintf("Each county's change in the Republican two-party share from 2022 to 2026, minus its state's change. Red: moved toward Republicans relative to the state. Blue: away. Heavy outline: the host county. Thin outline: its neighbours. Dashed: another data center county. Dot: the site. Average other county: the unweighted mean of the state's counties that neither hold nor touch a listed site. Trend: the county's change in the Republican presidential share from 2020 to 2024, minus its state's; added after a first run. Races: %s. Exploratory, made after the count; preliminary counts.", off_txt), 96), collapse = "\n"),
        caption = paste(strwrap(sprintf("Source: %s; MEDSL 2022 precinct returns; Census TIGER/Line 2024 counties; Epoch AI data centers (CC BY) and author's site list.", paste(unique(EL[match(EXR$st, st)]$source_2026), collapse = "; ")), 110), collapse = "\n"),
        theme = theme(plot.title = element_text(size = 17, face = "bold"), plot.subtitle = element_text(size = 11), plot.caption = element_text(size = 9, hjust = 0), plot.title.position = "plot", plot.caption.position = "plot")) & theme(legend.position = "bottom"); g4 <- mk_g4(panels)
      ggsave(file.path(OUT, "chart_4.png"), g4, width = 8, height = 11, dpi = 200, bg = "white"); for (tol4 in c(seq(10, 100, 10), 150, 200, 300, 500, 1000, 2000)) { ggsave(file.path(OUT, "chart_4.svg"), mk_g4(mk_panels(sf::st_simplify(MD, preserveTopology = TRUE, dTolerance = tol4), MD)), device = svglite::svglite, width = 8, height = 11, bg = "white"); sz4 <- file.size(file.path(OUT, "chart_4.svg")); cat(sprintf("J10: chart_4.svg drawn with the county polygons simplified at %.0f m (sf::st_simplify, preserveTopology, EPSG 5070): %.0f bytes\n", tol4, sz4)); if (sz4 < 1.5e6) break }   # J10: the SVG with editable text; same code, texts, fills, outlines and dot as the PNG, the polygons simplified at the smallest tolerance of the ladder that brings the file under 1.5 MB (the full geometry gave 19 MB); the PNG is drawn from the full geometry as before
      C4 <- merge(CC[st %in% EXR$st, .(st, county_fips, county_name, office, role, rep_two_party_2022 = a22, rep_two_party_2026 = a26, change_a = da, state_change_a = s_da, plotted_change_a_minus_state = rel_a, change_a_net_of_trend = net_a, change_a_net_of_trend_2020_2024 = n20_a, incumbent_party = inc_party, change_b_minus_state = rel_b, change_b_net_of_trend = net_b, change_b_net_of_trend_2020_2024 = n20_b)], EXR[, .(st, example, example_host_fips = county_fips, example_site = project, example_size_mw = size_mw, example_contested = site_contested, panel_host_minus_state = host_rel_a, panel_neighbours_minus_state = adjacent_rel_a, panel_average_other_county_minus_state = rest_rel_a, panel_host_net_of_trend_2020_2024 = host_n20_a, panel_average_other_county_net_of_trend_2020_2024 = rest_n20_a)], by = "st")
      C4[, role_in_example := fifelse(county_fips == example_host_fips, "host", fifelse(mapply(function(c_, h_) c_ %in% ADJ[host == h_]$county_fips, county_fips, example_host_fips), "adjacent", fifelse(role == "host", "host of another listed site", fifelse(role == "adjacent", "adjacent to another listed site", "rest of the state"))))]
      fwrite(C4[order(example, role_in_example != "host", role_in_example != "adjacent", county_fips)], file.path(OUT, "chart_4.csv"))
      cat("ROUND 14 (R52), correction pass: chart_4.png written. Title as drawn:\n", paste(strwrap(t4, 56), collapse = "\n "), "\n | colour limit (points):", lim, "\n | panel lines as drawn:\n", paste(vapply(seq_len(nrow(EXR)), function(i) paste0("[", EXR$county_name[i], "] ", gsub("\n", " / ", panel_line(EXR[i]))), ""), collapse = "\n "), "\n")
      nc14("cty_chart4_examples_host_below_rest_n", k_neg, "examples", "Chart 4 (the map): examples in which the host county's change in the Republican two-party share, minus the state's, is below the average other county (the unweighted mean of the state's counties that neither hold nor touch a listed site). Not the count in the chart's title, which counts the hosts below and above their state's own swing (cty_examples_host_below_state_swing_n, cty_examples_host_above_state_swing_n)")
      nc14("cty_chart4_colour_limit", lim, "percentage points", "Chart 4: the limit of the shared colour scale (the 98th percentile of the absolute county value over the example states, rounded up; values beyond it take the end colour)")
    }
  } else cat("County examples: no eligible state; nothing computed\n")
}

# =================================================================================================
# 11h. Revise round 15 (2026-11-29; substack/post/analysis_requests.md R53, R54 and R55; substack/COMMENTS.md round 15).
#      ADDITIONS ONLY. The estimator, the treatment list, the matched controls and every earlier id stay as they are; this
#      block stands after every earlier num() call, so no earlier script line moves. It sends no request and reads no new file.
#      R53: a 90 percent interval for EVERY group chart 1 reports, whatever its number of pairs (the rule "an interval only
#           from 20 pairs" is dropped at the operator's comment). The method is the pooled interval's, unchanged: the
#           estimate plus and minus qt(0.95, n - 1) times the standard error pair_estimates() already returns for every
#           cell (sd of the pair differences over the square root of n). Ids ci15_. A check recomputes each interval from
#           the pair differences themselves.
#           Beside the seven rows of chart 1: three cells without Texas Senate 19 (two of earlier rounds, and the complete
#           states, added after their interval was seen), and four EXPLORATORY by-party groups on same-party controls.
#      R54: what the by-party figures compare: the party, state and office of the controls of each pair. Ids ctl15_.
#      R55: the four charts redrawn under STYLE.md rule 8 (little text in the picture; no source line inside the image).
#           The charts drawn above are overwritten here; chart_4.csv is the file written above, unchanged.
# =================================================================================================
if (STAGE == "2026" && !TEST_MODE && exists("P14") && !is.null(P14) && nrow(P14) && exists("xa14") && exists("CH14")) {
  L15 <- grep("L15 <- grep(", script_lines, fixed = TRUE)[1]
  n15 <- function(id, value, unit, description, dataset = "2026 results,D89,D100,D101") num(id, value, unit, paste("Revise round 15 (2026-11-29; an addition, no earlier id changed).", description), dataset, line = L15)
  pk15 <- function(E, p, s_) E[party == p & split == s_]
  s15 <- function(v) ifelse(abs(v) < 0.05, "0.0", sprintf("%+.1f", v))   # one decimal with its sign; a value that rounds to zero is written 0.0
  has12 <- exists("E12") && length(E12) > 0 && !is.null(E12[["all"]])
  # the complete states' pairs, rebuilt as in the round 7 block (U_eff: the units of the states that pass step 1; MC26: the frozen controls)
  uu15 <- U_eff[!is.na(d_share)]
  cm15 <- MC26[control_unit %in% uu15$unit_id][, .(ctrl_mean = mean(uu15[match(control_unit, unit_id)]$d_share, na.rm = TRUE), n_ctrl = .N, controls = paste(control_unit, collapse = " ")), by = treated_unit]
  PC15 <- merge(uu15[treated == TRUE, .(unit_id, st, party, contested_unit, d_share)], cm15, by.x = "unit_id", by.y = "treated_unit"); PC15[, pair_difference_points := (d_share - ctrl_mean) * 100]
  # the complete states without Texas Senate 19: the same estimator on the same units with that one treated seat left out (as E12 does for all sources)
  U15 <- copy(U_eff); U15[unit_id == TX19, d_share := NA_real_]; E15C <- pair_estimates(U15, MC26, "d_share", "incumbent share change to 2026, complete states without TX:upper:19 (round 15)")
  # the controls of each pair (R54), built here because two exploratory groups of R53 use them
  off15 <- function(id) vapply(strsplit(id, ":", fixed = TRUE), function(z) z[2], "")
  KC15 <- rbindlist(lapply(seq_len(nrow(P14)), function(i) { cs <- strsplit(P14$controls[i], " ", fixed = TRUE)[[1]]; cu <- UXT[match(cs, unit_id)]; fz <- MC26[treated_unit == P14$unit_id[i]]; sp <- cu$party %in% P14$party[i]
    data.table(unit_id = P14$unit_id[i], party = P14$party[i], st = P14$st[i], office = off15(P14$unit_id[i]), contested_unit = P14$contested_unit[i], controls = P14$controls[i], control_parties = paste(cu$party, collapse = " "), n_controls = length(cs),
               n_same_party = sum(sp), n_same_state = sum(cu$st %in% P14$st[i]), n_same_office = sum(off15(cs) == off15(P14$unit_id[i])), n_party_unknown = sum(is.na(cu$party)),
               frozen_controls = paste(fz$control_unit, collapse = " "), n_frozen = nrow(fz), n_frozen_same_party = sum(fz$same_party %in% TRUE),
               change_treated_points = P14$change_treated_points[i], change_controls_mean_points = P14$change_controls_mean_points[i], controls_mean_recomputed_points = mean(cu$d_share) * 100,
               same_party_controls_mean_points = if (any(sp)) mean(cu$d_share[sp]) * 100 else NA_real_, pair_difference_points = P14$pair_difference_points[i]) }))
  KC15[, `:=`(all_same_party = n_same_party == n_controls, all_same_state = n_same_state == n_controls, all_same_office = n_same_office == n_controls, pair_difference_same_party_controls = change_treated_points - same_party_controls_mean_points)]; KC15[, all_same := all_same_party & all_same_state & all_same_office]
  # ---- R53: the groups (the seven rows of chart 1, then cells without Texas Senate 19, then the exploratory same-party groups) ----
  G15 <- list(
    all        = list(e = pk15(xa14, "pooled", "all"), cell = "All pairs", row = "All pairs", what = "every pair", d = P14$pair_difference_points),
    notx19     = if (has12) list(e = pk15(E12[["all"]], "pooled", "all"), cell = "Without Texas Senate 19", row = "Without Texas Senate 19", what = "every pair without Texas Senate district 19 (TX:upper:19)", d = P14[unit_id != TX19]$pair_difference_points) else NULL,
    complete   = list(e = e1, cell = "Complete states only", row = "Complete states", what = "the pairs of the complete states only (official counts of the states that pass the completeness test)", d = PC15$pair_difference_points),
    contested  = list(e = pk15(xa14, "pooled", "contested"), cell = "Contested projects", row = "Contested projects", what = "pairs whose treated seat holds a contested project", d = P14[contested_unit == "contested"]$pair_difference_points),
    quiet      = list(e = pk15(xa14, "pooled", "quiet"), cell = "Quiet projects", row = "Quiet projects", what = "pairs whose treated seat holds a quiet project", d = P14[contested_unit == "quiet"]$pair_difference_points),
    democrat   = list(e = pk15(xa14, "DEMOCRAT", "all"), cell = "Democratic incumbents", row = "Democrats", what = "Democratic incumbents", d = P14[party == "DEMOCRAT"]$pair_difference_points),
    republican = list(e = pk15(xa14, "REPUBLICAN", "all"), cell = "Republican incumbents", row = "Republicans", what = "Republican incumbents", d = P14[party == "REPUBLICAN"]$pair_difference_points),
    democrat_notx19  = if (has12) list(e = pk15(E12[["all"]], "DEMOCRAT", "all"), cell = NA_character_, row = NA_character_, what = "Democratic incumbents without Texas Senate district 19 (TX:upper:19); not a row of chart 1", d = P14[party == "DEMOCRAT" & unit_id != TX19]$pair_difference_points) else NULL,
    contested_notx19 = if (has12) list(e = pk15(E12[["all"]], "pooled", "contested"), cell = NA_character_, row = NA_character_, what = "pairs whose treated seat holds a contested project, without Texas Senate district 19 (TX:upper:19); not a row of chart 1", d = P14[contested_unit == "contested" & unit_id != TX19]$pair_difference_points) else NULL,
    complete_notx19  = if (TX19 %in% PC15$unit_id) list(e = pk15(E15C, "pooled", "all"), cell = NA_character_, row = NA_character_, what = "the pairs of the complete states only, without Texas Senate district 19 (TX:upper:19); not a row of chart 1; a check added in round 15 after the interval of the complete states was seen", d = PC15[unit_id != TX19]$pair_difference_points) else NULL)
  # EXPLORATORY groups, defined in round 15 after the count, from the party of the controls (R54). They have no cell in the estimator,
  # so the mean, the standard error and the interval come from the pair differences by the same formula.
  for (p_ in c("DEMOCRAT", "REPUBLICAN")) { pl <- if (p_ == "DEMOCRAT") "Democratic" else "Republican"; k <- KC15[party == p_]
    G15[[paste0(tolower(p_), "_sameparty_pairs")]] <- list(e = NULL, cell = NA_character_, row = NA_character_, what = sprintf("EXPLORATORY (defined in round 15, after the count): %s incumbents, only the pairs in which every control that enters is of the same party; not a row of chart 1", pl), d = k[all_same_party == TRUE]$pair_difference_points)
    G15[[paste0(tolower(p_), "_sameparty_controls")]] <- list(e = NULL, cell = NA_character_, row = NA_character_, what = sprintf("EXPLORATORY (defined in round 15, after the count): %s incumbents, every pair with at least one same-party control, each treated seat against the mean of its same-party controls only (controls of another party left out); not a row of chart 1", pl), d = k[!is.na(pair_difference_same_party_controls)]$pair_difference_same_party_controls) }
  G15 <- G15[!vapply(G15, is.null, TRUE)]
  IV15 <- rbindlist(lapply(names(G15), function(g) { x <- G15[[g]]; d <- x$d; e <- if (is.null(x$e)) data.table(n_treated = length(d), estimate_pct = mean(d), se_pct = if (length(d) > 1) sd(d) / sqrt(length(d)) else NA_real_, ci90_low = NA_real_, ci90_high = NA_real_) else x$e
    n <- as.integer(e$n_treated); est <- as.numeric(e$estimate_pct); se <- as.numeric(e$se_pct); t_ <- if (n >= 2) qt(0.95, n - 1) else NA_real_; rec <- if (length(d) >= 2) mean(d) + c(-1, 1) * qt(0.95, length(d) - 1) * sd(d) / sqrt(length(d)) else c(NA_real_, NA_real_)
    data.table(group = g, cell = x$cell, row_label = x$row, what = x$what, from_estimator = !is.null(x$e), new_in_round15 = is.null(x$e) || g == "complete_notx19", n_pairs = n, estimate_pct = est, se_pct = se, t_multiplier = t_, ci90_low = est - t_ * se, ci90_high = est + t_ * se,
               earlier_ci90_low = as.numeric(e$ci90_low), earlier_ci90_high = as.numeric(e$ci90_high), pairs_recomputed_n = length(d), recomputed_low = rec[1], recomputed_high = rec[2]) }))
  IV15[, `:=`(excludes_zero = ci90_low > 0 | ci90_high < 0, diff_from_earlier = pmax(abs(ci90_low - earlier_ci90_low), abs(ci90_high - earlier_ci90_high)), diff_from_pairs = pmax(abs(ci90_low - recomputed_low), abs(ci90_high - recomputed_high)))]
  cat("\n==== ROUND 15 (R53): a 90 percent interval for every group ====\n"); print(IV15[, .(group, n = n_pairs, est = round(estimate_pct, 3), se = round(se_pct, 3), t = round(t_multiplier, 3), low = round(ci90_low, 3), high = round(ci90_high, 3), earlier_low = round(earlier_ci90_low, 3), earlier_high = round(earlier_ci90_high, 3), n_rec = pairs_recomputed_n, rec_low = round(recomputed_low, 3), rec_high = round(recomputed_high, 3), excludes_zero)])
  fwrite(IV15, file.path(OUT, "intervals_round15_2026.csv"))
  for (i in seq_len(nrow(IV15))) { v <- IV15[i]; tag <- paste0("ci15_", v$group)
    how <- sprintf("the estimate plus and minus %.4f (the 95th percentile of Student's t on %d degrees of freedom) times the standard error %.4f (the standard deviation of the pair differences over the square root of %d), the method of the pooled interval", v$t_multiplier, v$n_pairs - 1L, v$se_pct, v$n_pairs)
    n15(paste0(tag, "_est"), v$estimate_pct, "percentage points", sprintf("Treated minus matched-control change in the incumbent's vote share to 2026, %s: the mean of the pair differences (%s)", v$what, if (v$new_in_round15) "a figure first computed in round 15" else "the value the earlier ids give; repeated here beside its interval"))
    n15(paste0(tag, "_n"), v$n_pairs, "units", sprintf("Pairs behind that figure, %s", v$what))
    n15(paste0(tag, "_ci_low"), v$ci90_low, "percentage points", sprintf("90 percent interval, lower bound, %s: %s. Reported whatever the number of pairs (the rule of 20 pairs is dropped at the operator's comment of round 15); with few pairs the interval is wide and rests on the pair differences being roughly normal", v$what, how))
    n15(paste0(tag, "_ci_high"), v$ci90_high, "percentage points", sprintf("90 percent interval, upper bound, %s (same method)", v$what)) }
  ch15 <- IV15[!is.na(cell)]
  n15("ci15_chart1_groups_n", nrow(ch15), "groups", paste0("Groups chart 1 draws, each with its 90 percent interval: ", paste(ch15$cell, collapse = "; ")))
  n15("ci15_chart1_groups_interval_excludes_zero_n", sum(ch15$excludes_zero), "groups", paste0("Of those groups, the groups whose 90 percent interval does not contain zero", if (any(ch15$excludes_zero)) paste0(": ", paste(sprintf("%s (%s to %s, %d pairs)", ch15[excludes_zero == TRUE]$cell, s15(ch15[excludes_zero == TRUE]$ci90_low), s15(ch15[excludes_zero == TRUE]$ci90_high), ch15[excludes_zero == TRUE]$n_pairs), collapse = "; ")) else ": none"))
  n15("ci15_chart1_groups_interval_contains_zero_n", sum(!ch15$excludes_zero), "groups", paste0("Of those groups, the groups whose 90 percent interval contains zero: ", paste(ch15[excludes_zero == FALSE]$cell, collapse = "; ")))
  n15("ci15_check_earlier_intervals_n", nrow(IV15[!is.na(earlier_ci90_low)]), "groups", paste0("Check: groups whose interval earlier rounds already reported (20 pairs or more): ", paste(IV15[!is.na(earlier_ci90_low)]$group, collapse = ", ")))
  n15("ci15_check_earlier_intervals_max_abs_diff", if (nrow(IV15[!is.na(earlier_ci90_low)])) round(max(IV15[!is.na(earlier_ci90_low)]$diff_from_earlier), 9) else NA_real_, "percentage points", "Check: the largest absolute difference, rounded to nine decimals, between a bound computed in this block and the bound the estimator reported for the same group in earlier rounds (0 means the method is the same)")
  n15("ci15_check_pairs_recomputed_groups_n", nrow(IV15[from_estimator == TRUE & !is.na(diff_from_pairs) & pairs_recomputed_n == n_pairs]), "groups", "Check: groups whose interval comes from the estimator's standard error and was computed a second time from the pair differences themselves (mean, standard deviation and number of the pairs), with the same number of pairs as the estimator")
  n15("ci15_check_pairs_recomputed_max_abs_diff", round(max(IV15[from_estimator == TRUE]$diff_from_pairs, na.rm = TRUE), 9), "percentage points", "Check: the largest absolute difference, rounded to nine decimals, between a bound from the estimator's standard error and the bound recomputed from the pair differences (0 means the two agree)")
  # ---- R54: what each party's figure compares (the controls that enter the pair: the frozen controls of the treated seat with a share change) ----
  fwrite(KC15[order(party, -pair_difference_points)], file.path(OUT, "pairs_controls_round15_2026.csv"))
  cat("\n==== ROUND 15 (R54): the controls of each pair ====\n"); print(KC15[order(party, -pair_difference_points), .(unit_id, party, controls, control_parties, n = n_controls, same_party = n_same_party, same_state = n_same_state, same_office = n_same_office, frozen = n_frozen, frozen_same_party = n_frozen_same_party, diff = round(pair_difference_points, 2))], nrows = 100)
  for (p_ in c("DEMOCRAT", "REPUBLICAN")) { k <- KC15[party == p_]; tg <- paste0("ctl15_", tolower(p_)); pl <- if (p_ == "DEMOCRAT") "Democratic" else "Republican"; e <- pk15(xa14, p_, "all")
    lst <- function(sel) if (any(sel)) paste(sprintf("%s (controls %s: %s)", k$unit_id[sel], k$controls[sel], k$control_parties[sel]), collapse = "; ") else "none"
    n15(paste0(tg, "_pairs_n"), nrow(k), "units", sprintf("By-party figure, %s incumbents: pairs behind it (a treated seat whose incumbent is %s, with a share change, and its matched controls with one)", pl, pl))
    n15(paste0(tg, "_pairs_all_same_party_state_office_n"), sum(k$all_same), "units", sprintf("Of the %d %s pairs, the pairs in which EVERY control that enters the figure has an incumbent of the same party, lies in the same state and is a seat of the same office (chamber or U.S. House) as the treated seat", nrow(k), pl))
    n15(paste0(tg, "_pairs_other_party_control_n"), sum(!k$all_same_party), "units", sprintf("Of the %d %s pairs, the pairs with at least one control of ANOTHER party (the rule takes another party only where fewer than three same-party candidates exist in the state and office): %s", nrow(k), pl, lst(!k$all_same_party)))
    n15(paste0(tg, "_pairs_other_state_control_n"), sum(!k$all_same_state), "units", sprintf("Of the %d %s pairs, the pairs with at least one control from ANOTHER state (the rule allows none): %s", nrow(k), pl, lst(!k$all_same_state)))
    n15(paste0(tg, "_pairs_other_office_control_n"), sum(!k$all_same_office), "units", sprintf("Of the %d %s pairs, the pairs with at least one control of ANOTHER office (the rule allows none): %s", nrow(k), pl, lst(!k$all_same_office)))
    n15(paste0(tg, "_controls_n"), sum(k$n_controls), "units", sprintf("Controls that enter the %s figure (a control enters when it has a share change; a control can serve more than one treated seat and is counted once per pair). Pairs with three controls: %d; with two: %d; with one: %d", pl, sum(k$n_controls == 3), sum(k$n_controls == 2), sum(k$n_controls == 1)))
    n15(paste0(tg, "_controls_same_party_n"), sum(k$n_same_party), "units", sprintf("Of those controls of the %s figure, the controls whose incumbent is of the same party as the treated seat's", pl))
    n15(paste0(tg, "_pairs_frozen_all_same_party_n"), sum(k$n_frozen_same_party == k$n_frozen), "units", sprintf("Of the %d %s pairs, the pairs whose controls on the frozen list (up to three per treated seat, whether or not they have a share change) are all of the same party as the treated seat", nrow(k), pl))
    n15(paste0(tg, "_treated_mean_change"), e$treated_mean_pct, "percentage points", sprintf("What the %s figure compares, first part: the mean change in the incumbent's vote share to 2026 over the %d treated %s seats in pairs", pl, nrow(k), pl))
    n15(paste0(tg, "_controls_mean_change"), e$control_mean_pct, "percentage points", sprintf("What the %s figure compares, second part: the mean over the same %d pairs of the mean change of each pair's controls. The first part minus this part is the by-party figure (%s)", pl, nrow(k), s15(e$estimate_pct))) }
  n15("ctl15_pairs_all_same_party_state_office_n", sum(KC15$all_same), "units", sprintf("All %d pairs: the pairs in which every control that enters has an incumbent of the same party, lies in the same state and is a seat of the same office as the treated seat", nrow(KC15)))
  n15("ctl15_controls_party_unknown_n", sum(KC15$n_party_unknown), "units", "Check: controls of the pairs whose party is missing in the units table (0 means every control was classified)")
  n15("ctl15_check_controls_mean_max_abs_diff", round(max(abs(KC15$controls_mean_recomputed_points - KC15$change_controls_mean_points)), 9), "percentage points", "Check: the largest absolute difference, rounded to nine decimals, over the pairs, between the mean change of a pair's controls recomputed in this block from the units table and the value the comparison used (0 means the controls listed are the controls that entered)")
  tx15 <- KC15[unit_id == TX19]; if (nrow(tx15) == 1) { n15("ctl15_tx19_controls_same_party_n", tx15$n_same_party, "units", sprintf("Texas Senate district 19 (TX:upper:19, a Democratic incumbent; the largest pair difference, %s points): of its %d controls (%s; parties %s), the controls with a Democratic incumbent", s15(tx15$pair_difference_points), tx15$n_controls, tx15$controls, tx15$control_parties))
    n15("ctl15_tx19_pair_difference_same_party_controls", tx15$pair_difference_same_party_controls, "percentage points", "EXPLORATORY (round 15, after the count): the pair difference of Texas Senate district 19 against its same-party control or controls only") }
  # ---- R55: the charts, little text inside the picture (STYLE.md rule 8). No source line in the image: the post prints it under each chart ----
  dot15 <- function(D, title, subtitle, xlab, file, height) { D <- copy(D); D[, rowf := factor(row_label, levels = rev(row_label))]
    g <- ggplot(D, aes(x = estimate_pct, y = rowf)) + geom_vline(xintercept = 0, colour = "grey40") +
      geom_errorbarh(aes(xmin = ci90_low, xmax = ci90_high), height = 0.24, colour = "#1f4e79", linewidth = 0.7) +
      geom_point(size = 4, colour = "#1f4e79") + geom_label(aes(label = lab), nudge_y = 0.34, vjust = 0, size = 4.4, fill = "white", label.size = 0, label.padding = unit(0.12, "lines")) +
      scale_x_continuous(expand = expansion(mult = 0.06)) + scale_y_discrete(expand = expansion(add = c(0.5, 0.95))) +
      labs(title = title, subtitle = subtitle, x = xlab, y = NULL) + theme_post + theme(plot.title = element_text(size = 20, face = "bold"), plot.subtitle = element_text(size = 13.5), axis.title.x = element_text(size = 13.5))
    ggsave(file, g, width = 8, height = height, dpi = 200, bg = "white"); ggsave(sub("\\.png$", ".svg", file), g, device = svglite::svglite, width = 8, height = height, bg = "white"); invisible(g) }
  # chart 1: the operator's title; every row with its interval
  t1_15 <- "Vote penalty"; sub1_15 <- "2026: change in the incumbent's vote share, 90% intervals"; x1_15 <- "Points against matched controls (below 0: a penalty)"
  CH15 <- merge(CH14[, .(cell, pairs_on_unfinished_counts, pairs_on_wikipedia_tables, pairs_on_openelections_file)], ch15[, .(cell, row_label, n_pairs, estimate_pct, ci90_low, ci90_high)], by = "cell", sort = FALSE)[match(ch15$cell, cell)]
  CH15[, interval_shown := !is.na(ci90_low) & !is.na(ci90_high)]; CH15[, lab := sprintf("%s (%d pairs)", s15(estimate_pct), n_pairs)]
  dot15(CH15, t1_15, sub1_15, x1_15, file.path(OUT, "chart_1.png"), 6)
  fwrite(CH15[, .(cell, n_pairs, estimate_pct, ci90_low, ci90_high, interval_shown, pairs_on_unfinished_counts, pairs_on_wikipedia_tables, pairs_on_openelections_file, row_label, value_label = lab)], file.path(OUT, "chart_1.csv"))
  cat("\nROUND 15 (R55): chart_1 redrawn. Title:", t1_15, "| subtitle:", sub1_15, "| x axis:", x1_15, "\n"); print(CH15)
  n15("chart15_1_rows_n", nrow(CH15), "rows", sprintf("Chart 1 as redrawn in round 15 (little text): rows drawn, %d of them with a 90 percent interval. Title as drawn: %s. Subtitle: %s. Axis: %s. Rows: %s. No source line inside the image. This title replaces the one quoted in the description of m14_chart1_pairs_n", sum(CH15$interval_shown), t1_15, sub1_15, x1_15, paste(CH15$row_label, collapse = "; ")))
  # chart 2: the operator's title; the pre-trend check as before (every row had its interval already)
  t2_15 <- "Treated counties swung like their matched controls"; sub2_15 <- "Before the data centers: presidential swing, 90% intervals"; x2_15 <- "Points against matched controls (Republican share)"
  row2 <- c("Both parties, all" = "All seats", "Both parties, contested" = "Contested projects", "Both parties, quiet" = "Quiet projects", "Democratic incumbents, all" = "Democrats", "Republican incumbents, all" = "Republicans")
  C2_15 <- as.data.table(cells2)[n_treated > 0, .(cell = as.character(cell), party, split, n_treated, estimate_pct = as.numeric(estimate_pct), ci90_low = as.numeric(ci90_low), ci90_high = as.numeric(ci90_high), descriptive_only)]
  C2_15 <- C2_15[match(intersect(names(row2), cell), cell)]; C2_15[, row_label := unname(row2[cell])]; C2_15[, lab := sprintf("%s (%d seats)", s15(estimate_pct), n_treated)]
  if (CHART2_OWNSEAT == 1) { sub2_15 <- "Before the data centers: incumbent's vote share, 90% intervals"; x2_15 <- "Points against matched controls" }
  dot15(C2_15, t2_15, sub2_15, x2_15, file.path(OUT, "chart_2.png"), 5)
  fwrite(C2_15[, .(cell, party, split, n_treated, estimate_pct, ci90_low, ci90_high, descriptive_only, row_label, value_label = lab)], file.path(OUT, "chart_2.csv"))
  cat("\nROUND 15 (R55): chart_2 redrawn. Title:", t2_15, "| subtitle:", sub2_15, "| x axis:", x2_15, "\n"); print(C2_15)
  n15("chart15_2_rows_n", nrow(C2_15), "rows", sprintf("Chart 2 as redrawn in round 15 (little text): rows drawn, %d of them with a 90 percent interval (no value changed). Title as drawn: %s. Subtitle: %s. Axis: %s. Rows: %s. No source line inside the image", sum(!is.na(C2_15$ci90_low)), t2_15, sub2_15, x2_15, paste(C2_15$row_label, collapse = "; ")), "2026 results,D10a,D10b,D07")
  # chart 3: defeats in the complete states, the counts on the bars
  D3_15 <- rbind(DR[, .(party, group = "Near a new data center", pct = treated_defeated_pct, n_defeated = n_treated_defeated, n = n_treated)], DR[, .(party, group = "Matched controls", pct = control_defeated_pct, n_defeated = n_controls_defeated, n = n_controls)])
  D3_15[, group := factor(group, levels = c("Near a new data center", "Matched controls"))]; D3_15[, label := sprintf("%d of %d", n_defeated, n)]
  D3_15[, party_lab := factor(fifelse(party == "pooled", "Both parties", fifelse(party == "DEMOCRAT", "Democrats", "Republicans")), levels = c("Both parties", "Democrats", "Republicans"))]
  dp15 <- DR[party == "pooled"]; t3_15 <- if (max(dp15$treated_defeated_pct, dp15$control_defeated_pct, na.rm = TRUE) < 10) "Few incumbents lost in either group" else "Incumbents defeated"; sub3_15 <- "States with complete counts"; y3_15 <- "Incumbents defeated (percent)"
  g3_15 <- ggplot(D3_15, aes(x = party_lab, y = pct, fill = group)) + geom_col(position = position_dodge(width = 0.8), width = 0.72) +
    geom_text(aes(label = label, group = group), position = position_dodge(width = 0.8), vjust = -0.5, size = 4.6) +
    scale_y_continuous(limits = c(0, max(10, max(D3_15$pct, na.rm = TRUE) * 1.2)), expand = expansion(mult = c(0, 0.02))) + scale_fill_manual(values = c("Near a new data center" = "#1f4e79", "Matched controls" = "grey65")) +
    labs(title = t3_15, subtitle = sub3_15, x = NULL, y = y3_15, fill = NULL) + theme_post + theme(legend.position = "top", legend.justification = "left", legend.text = element_text(size = 13.5), plot.title = element_text(size = 20, face = "bold"), plot.subtitle = element_text(size = 13.5), axis.title.y = element_text(size = 13.5))
  ggsave(file.path(OUT, "chart_3.png"), g3_15, width = 8, height = 5.6, dpi = 200, bg = "white"); ggsave(file.path(OUT, "chart_3.svg"), g3_15, device = svglite::svglite, width = 8, height = 5.6, bg = "white"); fwrite(D3_15, file.path(OUT, "chart_3.csv"))
  cat("\nROUND 15 (R55): chart_3 redrawn. Title:", t3_15, "| subtitle:", sub3_15, "| y axis:", y3_15, "\n"); print(D3_15)
  n15("chart15_3_bars_n", nrow(D3_15), "bars", sprintf("Chart 3 as redrawn in round 15 (little text): bars drawn (defeats in the complete states; no value changed). Title as drawn: %s. Subtitle: %s. Axis: %s. Labels on the bars: %s. No source line inside the image", t3_15, sub3_15, y3_15, paste(D3_15$label, collapse = "; ")), "2026 results")
  # chart 4: the four county maps; one short line a panel, a short legend title, no subtitle and no source line. The panels are
  # those built above (mk_panels: fills, outlines, dot and limits unchanged); only their texts and the legend title are replaced.
  if (exists("EXR") && exists("MD") && exists("mk_panels") && exists("panels") && nrow(EXR) && requireNamespace("patchwork", quietly = TRUE)) {
    kb15 <- sum(EXR$host_rel_a < 0); ka15 <- sum(EXR$host_rel_a > 0)
    t4_15 <- if (kb15 == nrow(EXR)) "Republicans ran behind in every data center county" else if (ka15 == nrow(EXR)) "Republicans ran ahead in every data center county" else "Data center counties did not swing one way"
    leg4_15 <- "Republican swing against the state (points)"
    line4_15 <- function(e) sprintf("Host %s, neighbours %s", s15(e$host_rel_a), s15(e$adjacent_rel_a))
    relab15 <- function(pl) lapply(seq_along(pl), function(i) { e <- EXR[i]
      suppressMessages(pl[[i]] + scale_fill_gradient2(low = "#2166ac", mid = "white", high = "#b2182b", midpoint = 0, limits = c(-lim, lim), oob = scales::squish, name = leg4_15) +
        labs(title = sprintf("%s County, %s", e$county_name, STN[[e$st]]), subtitle = line4_15(e)) +
        theme(plot.title = element_text(size = 14.5, face = "bold"), plot.subtitle = element_text(size = 13.5), legend.title = element_text(size = 13, vjust = 0.8), legend.text = element_text(size = 12))) })
    g4_15 <- function(pl) patchwork::wrap_plots(relab15(pl), ncol = 2, guides = "collect", widths = c(1, 1), heights = c(1, 1)) + patchwork::plot_annotation(title = t4_15, theme = theme(plot.title = element_text(size = 20, face = "bold"), plot.title.position = "plot")) & theme(legend.position = "bottom")
    ggsave(file.path(OUT, "chart_4.png"), g4_15(panels), width = 8, height = 9, dpi = 200, bg = "white")
    for (tol15 in c(seq(10, 100, 10), 150, 200, 300, 500, 1000, 2000)) { ggsave(file.path(OUT, "chart_4.svg"), g4_15(mk_panels(sf::st_simplify(MD, preserveTopology = TRUE, dTolerance = tol15), MD)), device = svglite::svglite, width = 8, height = 9, bg = "white"); sz15 <- file.size(file.path(OUT, "chart_4.svg")); cat(sprintf("ROUND 15: chart_4.svg drawn with the county polygons simplified at %.0f m: %.0f bytes\n", tol15, sz15)); if (sz15 < 1.5e6) break }
    lines15 <- vapply(seq_len(nrow(EXR)), function(i) sprintf("%s County, %s: %s", EXR$county_name[i], STN[[EXR$st[i]]], line4_15(EXR[i])), "")
    cat("\nROUND 15 (R55): chart_4 redrawn. Title:", t4_15, "| legend title:", leg4_15, "| panel lines:\n", paste(lines15, collapse = "\n "), "\n")
    n15("chart15_4_panels_n", nrow(EXR), "panels", sprintf("Chart 4 as redrawn in round 15 (little text): map panels drawn (no value changed; chart_4.csv is unchanged). Title as drawn: %s. No subtitle. One line a panel: %s. Legend title: %s. No source line inside the image. This title replaces the one quoted in the description of cty_examples_host_below_state_swing_n", t4_15, paste(lines15, collapse = "; "), leg4_15), "2026 county files (D93,D95,D101,D39,D25,D20,D11),D08,D16")
    n15("chart15_4_svg_bytes", file.size(file.path(OUT, "chart_4.svg")), "bytes", sprintf("Chart 4's SVG as redrawn in round 15: file size (the county polygons simplified at %.0f metres for the SVG only; the PNG is drawn from the full geometry)", tol15), "D16")
  } else cat("ROUND 15: chart 4 not redrawn (no county examples in memory)\n")
} else if (STAGE == "2026" && !TEST_MODE) cat("ROUND 15: no pairs of the main comparison in memory; R53 to R55 not computed\n")

# =================================================================================================
# 11i. Revise round 16 (2026-11-30; substack/post/analysis_requests.md R56 to R59; substack/COMMENTS.md round 16).
#      ADDITIONS ONLY. The estimator, the treatment list, the matched controls and every earlier id stay as they are; this
#      block stands after every earlier num() call, so no earlier script line moves. It sends no request and reads no new file.
#      R56: 95 percent intervals beside the 90 percent ones, which keep their ids. The method is unchanged except for the
#           level: the estimate plus and minus qt(0.975, n - 1) times the same standard error (sd of the pair differences
#           over the square root of n). Ids ci16_ (the comparison of seats) and ci16_pre_ (the groups of chart 2).
#      R57: the by-party figures against controls of the incumbent's OWN PARTY only (the operator's note 2): each treated
#           seat's change minus the mean change of its same-party controls, then the mean over the pairs. Ids party16_.
#           The same definition as the exploratory groups of round 15 (ci15_*_sameparty_controls_*), computed afresh here
#           from the pairs and the units table and checked against them.
#      R58: chart 1 redrawn with six rows (the row without Texas Senate 19 leaves the picture; the figure stays in the
#           text), 95 percent intervals and the party rows of R57; chart 2 with 95 percent intervals; the operator's label
#           edits in charts 2, 3 and 4 ("datacenter"). The charts drawn above are overwritten here; chart_4.csv is the
#           file written above, unchanged.
#      R59: for the operator's information only, NOT for the post: the other groups on same-party controls only. Ids sp16_.
# =================================================================================================
if (STAGE == "2026" && !TEST_MODE && exists("IV15") && exists("KC15") && exists("PC15") && exists("G15") && exists("P14") && !is.null(P14) && nrow(P14)) {
  L16 <- grep("L16 <- grep(", script_lines, fixed = TRUE)[1]
  n16 <- function(id, value, unit, description, dataset = "2026 results,D89,D100,D101") num(id, value, unit, paste("Revise round 16 (2026-11-30; an addition, no earlier id changed).", description), dataset, line = L16)
  LV16 <- 0.975   # the two-sided 95 percent level
  # mean, standard error and the 95 percent interval of a vector of pair differences (and the 90 percent one, for the checks)
  iv16 <- function(d) { d <- d[!is.na(d)]; n <- length(d); m <- if (n) mean(d) else NA_real_; se <- if (n > 1) sd(d) / sqrt(n) else NA_real_; t_ <- if (n > 1) qt(LV16, n - 1) else NA_real_; t90 <- if (n > 1) qt(0.95, n - 1) else NA_real_
    data.table(n_pairs = n, estimate_pct = m, se_pct = se, t_multiplier = t_, ci95_low = m - t_ * se, ci95_high = m + t_ * se, ci90_low = m - t90 * se, ci90_high = m + t90 * se) }
  how16 <- function(t_, n, se) sprintf("the estimate plus and minus %.4f (qt(0.975, n - 1): the 97.5th percentile of Student's t on %d degrees of freedom) times the standard error %.4f (the standard deviation of the pair differences over the square root of %d); the method of the 90 percent interval with only the level changed", t_, as.integer(n) - 1L, se, as.integer(n))
  zero16 <- function(lo, hi) ifelse(lo <= 0 & hi >= 0, "contains zero", "does not contain zero")
  # ---- R56: the groups that have a cell in the estimator (the ten of round 15), at 95 percent ----
  A16 <- IV15[from_estimator == TRUE]
  R56_16 <- rbindlist(lapply(seq_len(nrow(A16)), function(i) { v <- A16[i]; t_ <- qt(LV16, v$n_pairs - 1); r <- iv16(G15[[v$group]]$d)
    data.table(request = "R56", group = v$group, id_prefix = paste0("ci16_", v$group), cell = v$cell, row_label = v$row_label, what = v$what, controls = "all matched controls", n_pairs = as.integer(v$n_pairs), n_controls_used = NA_integer_, n_controls_all = NA_integer_,
               estimate_pct = v$estimate_pct, se_pct = v$se_pct, t_multiplier = t_, ci95_low = v$estimate_pct - t_ * v$se_pct, ci95_high = v$estimate_pct + t_ * v$se_pct, ci90_low = v$ci90_low, ci90_high = v$ci90_high,
               estimate_all_controls_pct = v$estimate_pct, recomputed_n = as.integer(r$n_pairs), recomputed_low = r$ci95_low, recomputed_high = r$ci95_high) }))
  # ---- R57 and R59: each pair against the controls of the incumbent's own party only ----
  # the 32 pairs of the comparison (all sources): the controls that entered each pair, their party from the units table
  off16 <- function(id) vapply(strsplit(id, ":", fixed = TRUE), function(z) z[2], "")
  K16 <- rbindlist(lapply(seq_len(nrow(P14)), function(i) { cs <- strsplit(P14$controls[i], " ", fixed = TRUE)[[1]]; cu <- UXT[match(cs, unit_id)]; sp <- !is.na(cu$party) & cu$party %in% P14$party[i]
    fz <- MC26[treated_unit == P14$unit_id[i]]; ff <- fz$same_party[match(cs, fz$control_unit)] %in% TRUE
    data.table(unit_id = P14$unit_id[i], party = P14$party[i], st = P14$st[i], office = off16(P14$unit_id[i]), contested_unit = P14$contested_unit[i], n_controls = length(cs), n_same_party_controls = sum(sp),
               same_party_controls = paste(cs[sp], collapse = " "), other_party_controls_left_out = paste(cs[!sp], collapse = " "), frozen_flag_disagrees_n = sum(ff != sp),
               change_treated_points = P14$change_treated_points[i], all_controls_mean_points = mean(cu$d_share) * 100, same_party_controls_mean_points = if (any(sp)) mean(cu$d_share[sp]) * 100 else NA_real_,
               pair_difference_all_controls_points = P14$pair_difference_points[i], all_controls_mean_in_comparison_points = P14$change_controls_mean_points[i]) }))
  K16[, pair_difference_same_party_points := change_treated_points - same_party_controls_mean_points]
  # the pairs of the complete states (PC15: the units of the states that pass step 1), by the same rule from their own table
  KC16 <- rbindlist(lapply(seq_len(nrow(PC15)), function(i) { cs <- strsplit(PC15$controls[i], " ", fixed = TRUE)[[1]]; cu <- uu15[match(cs, unit_id)]; sp <- !is.na(cu$party) & cu$party %in% PC15$party[i]
    data.table(unit_id = PC15$unit_id[i], party = PC15$party[i], st = PC15$st[i], contested_unit = PC15$contested_unit[i], n_controls = length(cs), n_same_party_controls = sum(sp),
               same_party_controls = paste(cs[sp], collapse = " "), other_party_controls_left_out = paste(cs[!sp], collapse = " "), change_treated_points = PC15$d_share[i] * 100, all_controls_mean_points = mean(cu$d_share) * 100,
               same_party_controls_mean_points = if (any(sp)) mean(cu$d_share[sp]) * 100 else NA_real_, pair_difference_all_controls_points = PC15$pair_difference_points[i]) }))
  KC16[, pair_difference_same_party_points := change_treated_points - same_party_controls_mean_points]
  K16[, in_complete_states := unit_id %in% KC16$unit_id]; K16[, pair_difference_same_party_complete_states_table := KC16$pair_difference_same_party_points[match(unit_id, KC16$unit_id)]]
  hasTX16 <- TX19 %in% K16$unit_id; hasTXC16 <- TX19 %in% KC16$unit_id
  S16 <- list(
    party16_democrat     = list(request = "R57", cell = "Democratic incumbents", row = "Democrats", what = "Democratic incumbents", k = K16[party == "DEMOCRAT"]),
    party16_republican   = list(request = "R57", cell = "Republican incumbents", row = "Republicans", what = "Republican incumbents", k = K16[party == "REPUBLICAN"]),
    sp16_all             = list(request = "R59", cell = NA_character_, row = NA_character_, what = "every pair", k = K16),
    sp16_notx19          = if (hasTX16) list(request = "R59", cell = NA_character_, row = NA_character_, what = "every pair without Texas Senate district 19 (TX:upper:19)", k = K16[unit_id != TX19]) else NULL,
    sp16_complete        = list(request = "R59", cell = NA_character_, row = NA_character_, what = "the pairs of the complete states only", k = KC16),
    sp16_complete_notx19 = if (hasTXC16) list(request = "R59", cell = NA_character_, row = NA_character_, what = "the pairs of the complete states only, without Texas Senate district 19 (TX:upper:19)", k = KC16[unit_id != TX19]) else NULL,
    sp16_contested       = list(request = "R59", cell = NA_character_, row = NA_character_, what = "pairs whose treated seat holds a contested project", k = K16[contested_unit == "contested"]),
    sp16_quiet           = list(request = "R59", cell = NA_character_, row = NA_character_, what = "pairs whose treated seat holds a quiet project", k = K16[contested_unit == "quiet"]))
  S16 <- S16[!vapply(S16, is.null, TRUE)]
  SP16 <- rbindlist(lapply(names(S16), function(g) { x <- S16[[g]]; k <- x$k; ok <- !is.na(k$pair_difference_same_party_points); r <- iv16(k$pair_difference_same_party_points)
    data.table(request = x$request, group = g, id_prefix = g, cell = x$cell, row_label = x$row, what = x$what, controls = "same-party controls only", n_pairs = as.integer(r$n_pairs), n_controls_used = as.integer(sum(k$n_same_party_controls[ok])), n_controls_all = as.integer(sum(k$n_controls)),
               estimate_pct = r$estimate_pct, se_pct = r$se_pct, t_multiplier = r$t_multiplier, ci95_low = r$ci95_low, ci95_high = r$ci95_high, ci90_low = r$ci90_low, ci90_high = r$ci90_high,
               estimate_all_controls_pct = mean(k$pair_difference_all_controls_points), pairs_without_same_party_control = as.integer(sum(!ok)), pairs_with_a_control_left_out = as.integer(sum(k$n_same_party_controls < k$n_controls)),
               treated_mean_change = mean(k$change_treated_points[ok]), same_party_controls_mean_change = mean(k$same_party_controls_mean_points[ok])) }))
  # ---- R56, chart 2: the pre-trend groups at 95 percent, from the standard error the estimator returned for each cell ----
  key2_16 <- c("Both parties, all" = "all", "Both parties, contested" = "contested", "Both parties, quiet" = "quiet", "Democratic incumbents, all" = "democrat", "Republican incumbents, all" = "republican")
  c2_16 <- as.data.table(cells2); C2_16 <- copy(C2_15); m2_16 <- match(C2_16$cell, as.character(c2_16$cell))
  C2_16[, se_pct := as.numeric(c2_16$se_pct[m2_16])]; C2_16[, n_treated := as.integer(n_treated)]; C2_16[, t_multiplier := qt(LV16, n_treated - 1)]
  C2_16[, `:=`(ci95_low = estimate_pct - t_multiplier * se_pct, ci95_high = estimate_pct + t_multiplier * se_pct,
               ci90_reproduced_diff = pmax(abs(estimate_pct - qt(0.95, n_treated - 1) * se_pct - ci90_low), abs(estimate_pct + qt(0.95, n_treated - 1) * se_pct - ci90_high)))]
  C2_16[, lab := sprintf("%s (%d seats)", s15(estimate_pct), n_treated)]; C2_16[, key16 := unname(key2_16[cell])]
  pre_what16 <- if (CHART2_OWNSEAT == 1) "own-seat change in the incumbent's vote share 2022 to 2024 (the pre-trend check of chart 2), treated seats minus their matched controls" else "change in the Republican two-party presidential share in the counties before each seat's window (the check of chart 2; not a 2026 result), treated seats' counties minus their matched controls' counties"
  PRE16 <- C2_16[, .(request = "R56 chart 2", group = paste0("pre_", key16), id_prefix = paste0("ci16_pre_", key16), cell, row_label, what = paste0(pre_what16, ": ", row_label), controls = "all matched controls", n_pairs = n_treated, estimate_pct, se_pct, t_multiplier, ci95_low, ci95_high, ci90_low, ci90_high)]
  IV16 <- rbind(R56_16, SP16, PRE16, fill = TRUE)
  IV16[, `:=`(contains_zero_95 = ci95_low <= 0 & ci95_high >= 0, contains_zero_90 = ci90_low <= 0 & ci90_high >= 0, diff_from_pairs = pmax(abs(ci95_low - recomputed_low), abs(ci95_high - recomputed_high)))]
  cat("\n==== ROUND 16 (R56, R57, R59): 95 percent intervals ====\n"); print(IV16[, .(id_prefix, controls, n = n_pairs, ctl_used = n_controls_used, ctl_all = n_controls_all, est = round(estimate_pct, 4), se = round(se_pct, 4), t = round(t_multiplier, 4), low95 = round(ci95_low, 4), high95 = round(ci95_high, 4), low90 = round(ci90_low, 4), high90 = round(ci90_high, 4), zero95 = contains_zero_95, zero90 = contains_zero_90)], nrows = 100)
  cat("\n==== ROUND 16 (R57, R59): each pair against its same-party controls ====\n"); print(K16[order(party, -pair_difference_same_party_points), .(unit_id, party, contested_unit, complete = in_complete_states, n = n_controls, same = n_same_party_controls, left_out = other_party_controls_left_out, treated = round(change_treated_points, 3), same_party_mean = round(same_party_controls_mean_points, 3), diff_same_party = round(pair_difference_same_party_points, 3), diff_all = round(pair_difference_all_controls_points, 3))], nrows = 100)
  cat("\n==== ROUND 16 (R59): the pairs of the complete states against their same-party controls ====\n"); print(KC16[order(party, -pair_difference_same_party_points), .(unit_id, party, n = n_controls, same = n_same_party_controls, left_out = other_party_controls_left_out, diff_same_party = round(pair_difference_same_party_points, 3), diff_all = round(pair_difference_all_controls_points, 3))], nrows = 100)
  fwrite(IV16, file.path(OUT, "intervals_round16_2026.csv")); fwrite(K16[order(party, -pair_difference_same_party_points)], file.path(OUT, "pairs_sameparty_round16_2026.csv"))
  # ---- ids of R56 (the comparison of seats) ----
  note16 <- c(notx19 = " A figure of the text; from round 16 no longer a row of chart 1.",
              democrat = " This is the figure against ALL matched controls of the pair (in some pairs a control is of the other party), as in rounds 14 and 15; from round 16 the post's party figure is party16_democrat_est (same-party controls only), not this one.",
              republican = " This is the figure against ALL matched controls of the pair (in some pairs a control is of the other party), as in rounds 14 and 15; from round 16 the post's party figure is party16_republican_est (same-party controls only), not this one.")
  for (i in seq_len(nrow(R56_16))) { v <- IV16[request == "R56"][i]; tag <- v$id_prefix; nt <- if (v$group %in% names(note16)) note16[[v$group]] else ""
    n16(paste0(tag, "_est"), v$estimate_pct, "percentage points", sprintf("Treated minus matched-control change in the incumbent's vote share to 2026, %s: the mean of the pair differences (the value the earlier ids give; repeated here beside its 95 percent interval).%s", v$what, nt))
    n16(paste0(tag, "_n"), v$n_pairs, "units", sprintf("Pairs behind that figure, %s", v$what))
    n16(paste0(tag, "_ci_low"), v$ci95_low, "percentage points", sprintf("95 percent interval, lower bound, %s: %s. This interval %s. The 90 percent interval of the same figure (%s to %s; ids ci15_%s_ci_low and ci15_%s_ci_high, which stand) %s", v$what, how16(v$t_multiplier, v$n_pairs, v$se_pct), zero16(v$ci95_low, v$ci95_high), s15(v$ci90_low), s15(v$ci90_high), v$group, v$group, zero16(v$ci90_low, v$ci90_high)))
    n16(paste0(tag, "_ci_high"), v$ci95_high, "percentage points", sprintf("95 percent interval, upper bound, %s (same method)", v$what)) }
  r56 <- IV16[request == "R56"]
  n16("ci16_groups_n", nrow(r56), "groups", paste0("Groups of the comparison of seats (all matched controls) given a 95 percent interval in round 16: ", paste(r56$group, collapse = ", ")))
  n16("ci16_groups_excluding_zero_at_90_n", sum(!r56$contains_zero_90), "groups", paste0("Of those groups, the groups whose 90 percent interval (round 15) does not contain zero", if (any(!r56$contains_zero_90)) paste0(": ", paste(sprintf("%s (%s to %s, %d pairs)", r56[contains_zero_90 == FALSE]$group, s15(r56[contains_zero_90 == FALSE]$ci90_low), s15(r56[contains_zero_90 == FALSE]$ci90_high), r56[contains_zero_90 == FALSE]$n_pairs), collapse = "; ")) else ": none"))
  n16("ci16_groups_excluding_zero_at_95_n", sum(!r56$contains_zero_95), "groups", paste0("Of those groups, the groups whose 95 percent interval does not contain zero", if (any(!r56$contains_zero_95)) paste0(": ", paste(sprintf("%s (%s to %s, %d pairs)", r56[contains_zero_95 == FALSE]$group, s15(r56[contains_zero_95 == FALSE]$ci95_low), s15(r56[contains_zero_95 == FALSE]$ci95_high), r56[contains_zero_95 == FALSE]$n_pairs), collapse = "; ")) else ": none"))
  n16("ci16_check_pairs_recomputed_groups_n", nrow(r56[!is.na(diff_from_pairs) & recomputed_n == n_pairs]), "groups", "Check: groups whose 95 percent interval comes from the estimator's standard error and was computed a second time from the pair differences themselves (mean, standard deviation and number of the pairs), with the same number of pairs as the estimator")
  n16("ci16_check_pairs_recomputed_max_abs_diff", round(max(r56$diff_from_pairs, na.rm = TRUE), 9), "percentage points", "Check: the largest absolute difference, rounded to nine decimals, between a 95 percent bound from the estimator's standard error and the bound recomputed from the pair differences (0 means the two agree)")
  # ---- ids of R57 (the party figures on same-party controls only) ----
  lst16 <- function(k) { z <- k[n_same_party_controls < n_controls]; if (nrow(z)) paste(sprintf("%s (left out: %s)", z$unit_id, z$other_party_controls_left_out), collapse = "; ") else "none" }
  for (p_ in c("democrat", "republican")) { v <- IV16[id_prefix == paste0("party16_", p_)]; k <- S16[[paste0("party16_", p_)]]$k; pl <- if (p_ == "democrat") "Democratic" else "Republican"; tag <- v$id_prefix
    n16(paste0(tag, "_est"), v$estimate_pct, "percentage points", sprintf("By-party figure against controls of the incumbent's OWN PARTY only (request R57; the operator's note 2 of round 16), %s incumbents: for each treated seat, its change in vote share to 2026 minus the mean change of its same-party controls (controls of the other party left out), then the mean over the pairs. Defined in round 15 after the count, as an exploratory check (ci15_%s_sameparty_controls_est, the same value); from round 16 the party figure of the post and of chart 1. Against all matched controls the same pairs give %s (ci15_%s_est)", pl, p_, s15(v$estimate_all_controls_pct), p_))
    n16(paste0(tag, "_n"), v$n_pairs, "units", sprintf("Pairs behind the %s figure on same-party controls (every %s treated seat in the comparison that has at least one same-party control with a share change)", pl, pl))
    n16(paste0(tag, "_pairs_without_same_party_control_n"), v$pairs_without_same_party_control, "units", sprintf("Of the %d %s pairs of the comparison, the pairs with NO same-party control, which would drop out of the figure (0 means every pair keeps at least one)", nrow(k), pl))
    n16(paste0(tag, "_controls_n"), v$n_controls_used, "units", sprintf("Same-party controls used in the %s figure (a control can serve more than one treated seat and is counted once per pair), of the %d controls that enter the figure against all matched controls", pl, v$n_controls_all))
    n16(paste0(tag, "_controls_left_out_n"), v$n_controls_all - v$n_controls_used, "units", sprintf("Controls of the other party left out of the %s figure, in %d of the %d pairs: %s", pl, v$pairs_with_a_control_left_out, nrow(k), lst16(k)))
    n16(paste0(tag, "_ci_low"), v$ci95_low, "percentage points", sprintf("95 percent interval, lower bound, %s incumbents against same-party controls only: %s. This interval %s. With %d pairs the interval is wide and rests on the pair differences being roughly normal", pl, how16(v$t_multiplier, v$n_pairs, v$se_pct), zero16(v$ci95_low, v$ci95_high), v$n_pairs))
    n16(paste0(tag, "_ci_high"), v$ci95_high, "percentage points", sprintf("95 percent interval, upper bound, %s incumbents against same-party controls only (same method)", pl))
    n16(paste0(tag, "_treated_mean_change"), v$treated_mean_change, "percentage points", sprintf("What the %s figure on same-party controls compares, first part: the mean change in the incumbent's vote share to 2026 over the %d treated %s seats in pairs", pl, v$n_pairs, pl))
    n16(paste0(tag, "_same_party_controls_mean_change"), v$same_party_controls_mean_change, "percentage points", sprintf("What the %s figure on same-party controls compares, second part: the mean over the same %d pairs of the mean change of each pair's same-party controls. The first part minus this part is the figure (%s)", pl, v$n_pairs, s15(v$estimate_pct))) }
  x15 <- IV15[match(c("democrat_sameparty_controls", "republican_sameparty_controls"), group)]; x16 <- IV16[match(c("party16_democrat", "party16_republican"), id_prefix)]
  n16("party16_check_round15_est_max_abs_diff", round(max(abs(x16$estimate_pct - x15$estimate_pct)), 9), "percentage points", sprintf("Check of R57 against round 15: the largest absolute difference, rounded to nine decimals, between the two party figures computed here and the exploratory values of round 15 (Democratic %s over %d pairs, Republican %s over %d pairs; ids ci15_democrat_sameparty_controls_est and ci15_republican_sameparty_controls_est). 0 means they are the same figures", s15(x15$estimate_pct[1]), x15$n_pairs[1], s15(x15$estimate_pct[2]), x15$n_pairs[2]))
  n16("party16_check_round15_pairs_max_abs_diff", max(abs(x16$n_pairs - x15$n_pairs)), "units", "Check of R57 against round 15: the largest difference in the number of pairs between the two party figures computed here and the exploratory groups of round 15 (0 means the same pairs)")
  n16("party16_check_round15_ci90_max_abs_diff", round(max(abs(x16$ci90_low - x15$ci90_low), abs(x16$ci90_high - x15$ci90_high)), 9), "percentage points", "Check of the interval code: the 90 percent bounds of the two party figures, computed by this block's function, against the bounds round 15 reported for the same groups; the largest absolute difference, rounded to nine decimals (0 means the function reproduces round 15, so only the level differs)")
  n16("party16_check_pair_table_max_abs_diff", round(max(abs(K16$pair_difference_same_party_points - KC15$pair_difference_same_party_controls[match(K16$unit_id, KC15$unit_id)])), 9), "percentage points", sprintf("Check: the same-party pair difference of each of the %d pairs, computed afresh in this block, against the column of round 15's table (output/pairs_controls_round15_2026.csv); the largest absolute difference, rounded to nine decimals", nrow(K16)))
  n16("party16_check_all_controls_mean_max_abs_diff", round(max(abs(K16$all_controls_mean_points - K16$all_controls_mean_in_comparison_points)), 9), "percentage points", "Check: the mean change of each pair's controls, recomputed in this block from the units table for the controls listed, against the value the comparison used; the largest absolute difference, rounded to nine decimals (0 means the controls split by party here are the controls that entered)")
  n16("party16_check_frozen_flag_disagree_n", sum(K16$frozen_flag_disagrees_n), "units", sprintf("Check: of the %d controls of the %d pairs, the controls whose same-party status by the units table (the party of the control's incumbent equals the treated seat's) differs from the same_party flag of the frozen list of matched controls (0 means the two sources agree on which controls are of the same party)", sum(K16$n_controls), nrow(K16)))
  # ---- ids of R59 (not for the post) ----
  for (g in grep("^sp16_", IV16$id_prefix, value = TRUE)) { v <- IV16[id_prefix == g]; k <- S16[[g]]$k; pre <- "FOR THE OPERATOR'S INFORMATION ONLY, NOT FOR THE POST (request R59)."
    n16(paste0(g, "_est"), v$estimate_pct, "percentage points", sprintf("%s Treated minus control change in the incumbent's vote share to 2026 with controls of the incumbent's own party only, %s: for each treated seat, its change minus the mean change of its same-party controls, then the mean over the pairs. Against all matched controls the same pairs give %s", pre, v$what, s15(v$estimate_all_controls_pct)))
    n16(paste0(g, "_n"), v$n_pairs, "units", sprintf("%s Pairs behind that figure, %s (pairs with no same-party control, which drop out: %d)", pre, v$what, v$pairs_without_same_party_control))
    n16(paste0(g, "_controls_n"), v$n_controls_used, "units", sprintf("%s Same-party controls used, %s, of the %d controls that enter the figure against all matched controls; controls of the other party left out in %d pairs: %s", pre, v$what, v$n_controls_all, v$pairs_with_a_control_left_out, lst16(k)))
    n16(paste0(g, "_ci_low"), v$ci95_low, "percentage points", sprintf("%s 95 percent interval, lower bound, same-party controls only, %s: %s. This interval %s", pre, v$what, how16(v$t_multiplier, v$n_pairs, v$se_pct), zero16(v$ci95_low, v$ci95_high)))
    n16(paste0(g, "_ci_high"), v$ci95_high, "percentage points", sprintf("%s 95 percent interval, upper bound, same-party controls only, %s (same method)", pre, v$what)) }
  n16("sp16_check_complete_pairs_not_in_comparison_n", sum(!KC16$unit_id %in% K16$unit_id), "units", sprintf("Check (R59, not for the post): of the %d pairs of the complete states, the pairs that are not among the %d pairs of the comparison on all sources (0 means the complete states' pairs are a subset)", nrow(KC16), nrow(K16)))
  n16("sp16_check_complete_vs_all_sources_max_abs_diff", { z <- K16[in_complete_states == TRUE]; if (nrow(z)) round(max(abs(z$pair_difference_same_party_points - z$pair_difference_same_party_complete_states_table)), 9) else NA_real_ }, "percentage points", "Check (R59, not for the post): for the pairs of the complete states, the same-party pair difference built from the complete states' own table against the one built from the table of all sources; the largest absolute difference, rounded to nine decimals (0 means a complete-state pair has the same controls and the same values in both)")
  n16("sp16_check_complete_all_controls_max_abs_diff", round(max(abs((KC16$change_treated_points - KC16$all_controls_mean_points) - KC16$pair_difference_all_controls_points)), 9), "percentage points", "Check (R59, not for the post): for the pairs of the complete states, the pair difference against all controls recomputed in this block against the value of round 15; the largest absolute difference, rounded to nine decimals")
  # ---- ids of R56, chart 2 (the pre-trend groups) ----
  for (i in seq_len(nrow(C2_16))) { v <- C2_16[i]; tag <- paste0("ci16_pre_", v$key16); w <- paste0(pre_what16, ", ", v$row_label)
    n16(paste0(tag, "_est"), v$estimate_pct, "percentage points", sprintf("Chart 2, %s: the estimate (the value the earlier ids give; repeated here beside its 95 percent interval)", w), "2026 results,D10a,D10b,D07")
    n16(paste0(tag, "_n"), v$n_treated, "units", sprintf("Chart 2, treated seats behind that figure, %s", v$row_label), "2026 results,D10a,D10b,D07")
    n16(paste0(tag, "_ci_low"), v$ci95_low, "percentage points", sprintf("Chart 2, 95 percent interval, lower bound, %s: %s. This interval %s. The 90 percent interval of the same figure (%s to %s, which stands in its earlier ids) %s", w, how16(v$t_multiplier, v$n_treated, v$se_pct), zero16(v$ci95_low, v$ci95_high), s15(v$ci90_low), s15(v$ci90_high), zero16(v$ci90_low, v$ci90_high)), "2026 results,D10a,D10b,D07")
    n16(paste0(tag, "_ci_high"), v$ci95_high, "percentage points", sprintf("Chart 2, 95 percent interval, upper bound, %s (same method)", w), "2026 results,D10a,D10b,D07") }
  n16("ci16_pre_groups_n", nrow(C2_16), "groups", paste0("Groups chart 2 draws, each with its 95 percent interval: ", paste(C2_16$row_label, collapse = "; ")), "2026 results,D10a,D10b,D07")
  n16("ci16_pre_groups_interval_contains_zero_n", sum(C2_16$ci95_low <= 0 & C2_16$ci95_high >= 0), "groups", paste0("Of the groups of chart 2, the groups whose 95 percent interval contains zero: ", paste(C2_16[ci95_low <= 0 & ci95_high >= 0]$row_label, collapse = "; ")), "2026 results,D10a,D10b,D07")
  n16("ci16_pre_check_ci90_reproduced_max_abs_diff", round(max(C2_16$ci90_reproduced_diff), 9), "percentage points", "Check of chart 2's intervals: the 90 percent bounds rebuilt from each group's estimate, standard error and number of seats with qt(0.95, n - 1), against the bounds the estimator reported; the largest absolute difference, rounded to nine decimals (0 means the standard error used for the 95 percent interval is the one behind the 90 percent interval)", "2026 results,D10a,D10b,D07")
  # ---- R58: the charts. Little text inside the picture (STYLE.md rule 8); no source line in the image ----
  dot16 <- function(D, title, subtitle, xlab, file, height) { D <- copy(D); D[, rowf := factor(row_label, levels = rev(row_label))]
    g <- ggplot(D, aes(x = estimate_pct, y = rowf)) + geom_vline(xintercept = 0, colour = "grey40") +
      geom_errorbarh(aes(xmin = ci95_low, xmax = ci95_high), height = 0.24, colour = "#1f4e79", linewidth = 0.7) +
      geom_point(size = 4, colour = "#1f4e79") + geom_label(aes(label = lab), nudge_y = 0.34, vjust = 0, size = 4.4, fill = "white", label.size = 0, label.padding = unit(0.12, "lines")) +
      scale_x_continuous(expand = expansion(mult = 0.06)) + scale_y_discrete(expand = expansion(add = c(0.5, 0.95))) +
      labs(title = title, subtitle = subtitle, x = xlab, y = NULL) + theme_post + theme(plot.title = element_text(size = 20, face = "bold"), plot.subtitle = element_text(size = 13.5), axis.title.x = element_text(size = 13.5))
    ggsave(file, g, width = 8, height = height, dpi = 200, bg = "white"); ggsave(sub("\\.png$", ".svg", file), g, device = svglite::svglite, width = 8, height = height, bg = "white"); invisible(g) }
  # chart 1: six rows; the party rows are the figures of R57; the row without Texas Senate 19 is not drawn
  t1_16 <- "Vote penalty"; sub1_16 <- "2026: change in the incumbent's vote share, 95% intervals"; x1_16 <- "Points against matched controls (below 0: a penalty)"
  rows1_16 <- c("ci16_all", "ci16_complete", "ci16_contested", "ci16_quiet", "party16_democrat", "party16_republican")
  CH16 <- IV16[match(rows1_16, id_prefix)][!is.na(id_prefix), .(id_prefix, cell, row_label, controls, n_pairs, estimate_pct, ci95_low, ci95_high)]
  mm16 <- match(CH16$cell, CH14$cell); for (cc in c("pairs_on_unfinished_counts", "pairs_on_wikipedia_tables", "pairs_on_openelections_file")) set(CH16, j = cc, value = CH14[[cc]][mm16])
  CH16[, interval_shown := !is.na(ci95_low) & !is.na(ci95_high)]; CH16[, lab := sprintf("%s (%d pairs)", s15(estimate_pct), n_pairs)]
  dot16(CH16, t1_16, sub1_16, x1_16, file.path(OUT, "chart_1.png"), 6)
  fwrite(CH16[, .(cell, n_pairs, estimate_pct, ci95_low, ci95_high, interval_level = 95L, interval_shown, controls, pairs_on_unfinished_counts, pairs_on_wikipedia_tables, pairs_on_openelections_file, row_label, value_label = lab, ids = id_prefix)], file.path(OUT, "chart_1.csv"))
  cat("\nROUND 16 (R58): chart_1 redrawn. Title:", t1_16, "| subtitle:", sub1_16, "| x axis:", x1_16, "\n"); print(CH16)
  cz16 <- CH16$ci95_low <= 0 & CH16$ci95_high >= 0
  n16("ci16_chart1_groups_n", nrow(CH16), "groups", paste0("Groups chart 1 draws from round 16, each with its 95 percent interval: ", paste(CH16$row_label, collapse = "; "), ". The first four against all matched controls; Democrats and Republicans against same-party controls only (party16_)"))
  n16("ci16_chart1_groups_interval_contains_zero_n", sum(cz16), "groups", paste0("Of those groups of chart 1, the groups whose 95 percent interval contains zero: ", if (any(cz16)) paste(CH16$row_label[cz16], collapse = "; ") else "none"))
  n16("ci16_chart1_groups_interval_excludes_zero_n", sum(!cz16), "groups", paste0("Of those groups of chart 1, the groups whose 95 percent interval does not contain zero", if (any(!cz16)) paste0(": ", paste(sprintf("%s (%s to %s, %d pairs)", CH16$row_label[!cz16], s15(CH16$ci95_low[!cz16]), s15(CH16$ci95_high[!cz16]), CH16$n_pairs[!cz16]), collapse = "; ")) else ": none"))
  n16("chart16_1_rows_n", nrow(CH16), "rows", sprintf("Chart 1 as redrawn in round 16 (request R58; little text): rows drawn, %d of them with a 95 percent interval. Title as drawn: %s. Subtitle: %s. Axis: %s. Rows: %s. Value labels: %s. The row Without Texas Senate 19 is no longer drawn (the figure stays in the text; ids ci16_notx19_). The rows Democrats and Republicans are the figures against same-party controls only (party16_); the other rows use all matched controls. No source line inside the image. These texts replace the ones quoted in chart15_1_rows_n", sum(CH16$interval_shown), t1_16, sub1_16, x1_16, paste(CH16$row_label, collapse = "; "), paste(CH16$lab, collapse = "; ")))
  # chart 2: the same five groups with their 95 percent intervals; the operator's spelling in the subtitle
  t2_16 <- "Treated counties swung like their matched controls"; sub2_16 <- "Before the datacenters: presidential swing, 95% intervals"; x2_16 <- "Points against matched controls (Republican share)"
  if (CHART2_OWNSEAT == 1) { sub2_16 <- "Before the datacenters: incumbent's vote share, 95% intervals"; x2_16 <- "Points against matched controls" }
  dot16(C2_16, t2_16, sub2_16, x2_16, file.path(OUT, "chart_2.png"), 5)
  fwrite(C2_16[, .(cell, party, split, n_treated, estimate_pct, ci95_low, ci95_high, interval_level = 95L, descriptive_only, row_label, value_label = lab, ids = paste0("ci16_pre_", key16))], file.path(OUT, "chart_2.csv"))
  cat("\nROUND 16 (R58): chart_2 redrawn. Title:", t2_16, "| subtitle:", sub2_16, "| x axis:", x2_16, "\n"); print(C2_16)
  n16("chart16_2_rows_n", nrow(C2_16), "rows", sprintf("Chart 2 as redrawn in round 16 (request R58; little text): rows drawn, %d of them with a 95 percent interval (no estimate changed). Title as drawn: %s. Subtitle: %s. Axis: %s. Rows: %s. Value labels: %s. No source line inside the image. These texts replace the ones quoted in chart15_2_rows_n", sum(!is.na(C2_16$ci95_low)), t2_16, sub2_16, x2_16, paste(C2_16$row_label, collapse = "; "), paste(C2_16$lab, collapse = "; ")), "2026 results,D10a,D10b,D07")
  # chart 3: the chart of round 15 with the operator's legend label; nothing else changes
  g3a_16 <- "Near a new datacenter"; g3b_16 <- "Matched controls"
  D3_16 <- rbind(DR[, .(party, group = g3a_16, pct = treated_defeated_pct, n_defeated = n_treated_defeated, n = n_treated)], DR[, .(party, group = g3b_16, pct = control_defeated_pct, n_defeated = n_controls_defeated, n = n_controls)])
  D3_16[, group := factor(group, levels = c(g3a_16, g3b_16))]; D3_16[, label := sprintf("%d of %d", n_defeated, n)]
  D3_16[, party_lab := factor(fifelse(party == "pooled", "Both parties", fifelse(party == "DEMOCRAT", "Democrats", "Republicans")), levels = c("Both parties", "Democrats", "Republicans"))]
  g3_16 <- ggplot(D3_16, aes(x = party_lab, y = pct, fill = group)) + geom_col(position = position_dodge(width = 0.8), width = 0.72) +
    geom_text(aes(label = label, group = group), position = position_dodge(width = 0.8), vjust = -0.5, size = 4.6) +
    scale_y_continuous(limits = c(0, max(10, max(D3_16$pct, na.rm = TRUE) * 1.2)), expand = expansion(mult = c(0, 0.02))) + scale_fill_manual(values = setNames(c("#1f4e79", "grey65"), c(g3a_16, g3b_16))) +
    labs(title = t3_15, subtitle = sub3_15, x = NULL, y = y3_15, fill = NULL) + theme_post + theme(legend.position = "top", legend.justification = "left", legend.text = element_text(size = 13.5), plot.title = element_text(size = 20, face = "bold"), plot.subtitle = element_text(size = 13.5), axis.title.y = element_text(size = 13.5))
  ggsave(file.path(OUT, "chart_3.png"), g3_16, width = 8, height = 5.6, dpi = 200, bg = "white"); ggsave(file.path(OUT, "chart_3.svg"), g3_16, device = svglite::svglite, width = 8, height = 5.6, bg = "white"); fwrite(D3_16, file.path(OUT, "chart_3.csv"))
  cat("\nROUND 16 (R58): chart_3 redrawn. Title:", t3_15, "| subtitle:", sub3_15, "| y axis:", y3_15, "| legend:", g3a_16, ";", g3b_16, "\n"); print(D3_16)
  n16("chart16_3_bars_n", nrow(D3_16), "bars", sprintf("Chart 3 as redrawn in round 16 (request R58): bars drawn (defeats in the complete states; no value changed). The one change is the operator's legend label: %s (it read: Near a new data center); the other legend label: %s. Title as drawn: %s. Subtitle: %s. Axis: %s. Labels on the bars: %s. No source line inside the image. chart_3.csv carries the new label in its column group and is otherwise unchanged", g3a_16, g3b_16, t3_15, sub3_15, y3_15, paste(D3_16$label, collapse = "; ")), "2026 results")
  # chart 4: the maps of round 15 with the operator's title; the panels, their lines and the legend are the same objects
  if (exists("EXR") && exists("MD") && exists("mk_panels") && exists("panels") && exists("relab15") && exists("tol15") && nrow(EXR) && requireNamespace("patchwork", quietly = TRUE)) {
    t4_16 <- if (kb15 == nrow(EXR)) "Republicans ran behind in every datacenter county" else if (ka15 == nrow(EXR)) "Republicans ran ahead in every datacenter county" else "Datacenter counties did not swing one way"
    g4_16 <- function(pl) patchwork::wrap_plots(relab15(pl), ncol = 2, guides = "collect", widths = c(1, 1), heights = c(1, 1)) + patchwork::plot_annotation(title = t4_16, theme = theme(plot.title = element_text(size = 20, face = "bold"), plot.title.position = "plot")) & theme(legend.position = "bottom")
    ggsave(file.path(OUT, "chart_4.png"), g4_16(panels), width = 8, height = 9, dpi = 200, bg = "white")
    tl16 <- c(seq(10, 100, 10), 150, 200, 300, 500, 1000, 2000); tl16 <- tl16[tl16 >= tol15]   # start at the tolerance round 15 settled on, so the SVG's geometry is the same
    for (tol16 in tl16) { ggsave(file.path(OUT, "chart_4.svg"), g4_16(mk_panels(sf::st_simplify(MD, preserveTopology = TRUE, dTolerance = tol16), MD)), device = svglite::svglite, width = 8, height = 9, bg = "white"); sz16 <- file.size(file.path(OUT, "chart_4.svg")); cat(sprintf("ROUND 16: chart_4.svg drawn with the county polygons simplified at %.0f m: %.0f bytes\n", tol16, sz16)); if (sz16 < 1.5e6) break }
    cat("\nROUND 16 (R58): chart_4 redrawn. Title:", t4_16, "| legend title:", leg4_15, "| panel lines:\n", paste(lines15, collapse = "\n "), "\n")
    n16("chart16_4_panels_n", nrow(EXR), "panels", sprintf("Chart 4 as redrawn in round 16 (request R58): map panels drawn (no value changed; chart_4.csv is unchanged). The one change is the operator's title: %s (it read: Data center counties did not swing one way). No subtitle. One line a panel: %s. Legend title: %s. No source line inside the image. These texts replace the ones quoted in chart15_4_panels_n", t4_16, paste(lines15, collapse = "; "), leg4_15), "2026 county files (D93,D95,D101,D39,D25,D20,D11),D08,D16")
    n16("chart16_4_svg_bytes", file.size(file.path(OUT, "chart_4.svg")), "bytes", sprintf("Chart 4's SVG as redrawn in round 16: file size (the county polygons simplified at %.0f metres for the SVG only, as in round 15; the PNG is drawn from the full geometry)", tol16), "D16")
  } else cat("ROUND 16: chart 4 not redrawn (no county examples in memory)\n")
} else if (STAGE == "2026" && !TEST_MODE) cat("ROUND 16: the tables of round 15 are not in memory; R56 to R59 not computed\n")

# =================================================================================================
# 12. OUTPUTS
# =================================================================================================
numbers <- rbindlist(NUMBERS)
# Revise round 7 (R27): the alternative Texas run is retired. No TX_CODE_COPY switch, no ids txalt_, and the file
# output/numbers_alt_tx_code_copy.csv is removed when it is still there.
if (file.exists(file.path(OUT, "numbers_alt_tx_code_copy.csv"))) { unlink(file.path(OUT, "numbers_alt_tx_code_copy.csv")); cat("R27: output/numbers_alt_tx_code_copy.csv removed\n") }
fwrite(numbers, file.path(OUT, "numbers.csv"))
writeLines(capture.output(sessionInfo()), if (TEST_MODE) file.path(OUT, "sessionInfo.txt") else "substack/analysis/sessionInfo.txt")
cat("Done in", round(as.numeric(difftime(Sys.time(), t0, units = "mins")), 1), "minutes;", nrow(numbers), "numbers written\n")
