# Pre-registered specification: do data centers cost incumbents votes? (3 November 2026)

Frozen before the first polls close on 3 November 2026. The treatment list is `substack/data/open/treatment_list.csv`
(one row per treated seat, with its incumbent and party), the site register `substack/data/open/site_register.csv`
(every US Epoch site plus the research appendix's sites, with date, size, county, districts, contested coding
and the search record), the matched controls `substack/data/open/matched_controls.csv`, and the code
`substack/analysis/analysis.R` (STAGE=2026 scores the frozen list; nothing else changes). Numbers are
`substack/analysis/output/numbers.csv`. Written 2026-11-02 by the analysis agent; applies substack/angle_v2.md,
substack/review_angle_v2.md findings 1 to 5, substack/review_research_v1.md findings 1 to 15 and 18, and
(round 2, same day) substack/review_analysis_v1.md findings 1 to 9.

## 1. Treatment: sites, dates, sizes

- Sites: every US site in Epoch AI's data center list (D01, D02) plus the research appendix's non-Epoch
  projects, transcribed with sources in `substack/data/open/sites_manual.csv`.
- Date: the earliest dated event of the brief's three kinds (announced, approved, construction begun), computed
  in code as the minimum of the site's earliest D02 timeline date and the manual dated event; never
  transcribed. Google Lancaster (D02 earliest 2021-10-01) is out. Meta Bowling Green's date is 2024-11-01
  (D02 land clearing). Stargate Wisconsin's date is the WEDC certification of 2025-10-31.
- Window by office: since 5 Nov 2024 for two-year seats; since 8 Nov 2022 for four-year seats. A site dated
  within six months before the boundary (on or after 5 May 2024 for two-year seats, 8 May 2022 for four-year
  seats) is flagged B: kept in the main run, dropped in the robustness run. A seat with at least one site
  inside the window is not B.
- Size: at least 100 MW (Epoch planned power, maximum over the timeline, else current power, else the
  announced capacity) or at least 1 billion USD (Epoch capital cost or the announced cost). The five sizes the
  research flagged were confirmed from one opened URL each, recorded in sites_manual.csv (Beaver Dam, Project
  Blue, Franklin Township, Twiggs, Barber Lake's county).
- Location: the D01 street address is geocoded (Census geocoder first; it returned no match for any address
  from this sandbox, so the Nominatim (OpenStreetMap) geocoder at one request per second; the match type is
  recorded per site), and the point is placed in its county, state house, state senate and US House district
  by a TIGER/Line 2024 spatial join (D16). Query order: a manual geocode_query in sites_manual.csv; else the
  street address; else the place and county hints; else a place-only address; else, for a site with no
  street address and no hints, the place words of the Epoch name with the state ("Mesa, AZ", "Storey County,
  NV", "Kansas City, MO"). No query that starts with "County" is ever submitted; a site whose queries fail
  gets lon and lat NA and method "no match" (with the county centroid, and a district only if the whole
  county lies in that district, when a county hint exists). Meta Aiken (Z02a) is queried as Sage Mill
  Industrial Park, Graniteville, Aiken County, with Graniteville as the fallback (WACH, 29 Aug 2024).
  Coordinates are frozen in `substack/data/open/geocoded_sites.csv`.

## 2. Contested or quiet

A site is contested when a dated public source, opened by the researcher or the analysis agent, shows one of
the markers (lawsuit, moratorium or ban adopted or formally initiated by a recorded vote of the host body,
recall, withdrawal, rejection by vote, packed or hostile hearing) in the host county or municipality, after
the site's treatment date, and concerning data centers (this project or any other). Otherwise quiet. Every
site carries its search record (web news search by project name and county, dated) and the marker URL or
"none found". A site that could not be searched is "unsearched": its seats stay in the pooled treated set
and leave the contested or quiet split; the count is reported. A seat with a contested site is contested.

## 3. Units and incumbents

- Universe: every TIGER/Line district (D16; TIGER 2022 upper-chamber lines, D16b, for four-year senates) of
  every chamber with an election on 3 November 2026 in the 19 states, plus the NC county commissioner
  contests, whether or not a baseline contest exists in the files (review_analysis_v1.md finding 2). Chambers
  and classes: every state house (Alabama's house is a four-year seat elected in 2022); two-year senates (GA,
  AZ, NC, NY) in full; four-year senate seats only where up in 2026: Texas 1, 2, 3, 4, 5, 9, 11, 13, 18, 19,
  21, 22, 24, 26, 28, 31; Indiana 1, 4, 6, 11, 14, 15, 17, 19, 21, 22, 23, 25, 26, 27, 29, 31, 38, 39, 41, 43,
  45, 46, 47, 48, 49; the odd-numbered districts in Wisconsin, Ohio, Tennessee and Iowa (Wikipedia, 2022
  Tennessee Senate election: the 17 odd-numbered seats were elected in 2022; 2026 Iowa Senate election: 25
  odd-numbered districts; Ohio's 2022 class is odd-numbered in the D08 file; opened 2026-11-02); the
  even-numbered districts in Pennsylvania (2022 class in the D08 file) and Oklahoma (Wikipedia, 2022 Oklahoma
  Senate election: 24 even-numbered seats elected to four-year terms, opened 2026-11-02); every seat in
  Michigan, Minnesota and Alabama (whole chambers elected in 2022). No legislative units in Virginia, New
  Jersey, New Mexico's senate or South Carolina's senate (no 2026 election). US House seats only in states
  whose 2026 lines equal 2024 lines (GA, AZ, PA, IN, WI, MI, NY, OK, IA, NM, SC, MN, VA, NJ; excluded TX, CA,
  NC, OH, UT, FL, TN, LA, AL; source: Wikipedia, 2025-2026 United States redistricting, opened 2026-11-02;
  Missouri and Virginia keep their old lines). County commissioner seats in Cherokee and Edgecombe, NC, that
  had a 2022 contest in D12 (Cherokee I, III, IV; Edgecombe 4, 6, 7). No city, township or school boards.
  Governors and utility regulators only as named examples. A seat is treated when a qualifying site lies in
  it inside its window (section 1).
- Baseline contest and the county-coverage test: the baseline is the 2024 contest for two-year seats and the
  2022 contest for four-year seats. State legislative baselines are aggregated from the MEDSL precinct files
  (D07, D08, D08a, D08b); NC commissioner baselines from the NCSBE 2022 zip (D12). US House 2024 baselines
  come, in this order, from the MEDSL U.S. House 1976 to 2024 file (D06) when the operator has placed it at
  substack/data/uploads/D06/1976-2024-house.tab (or .csv, or substack/data/open/medsl_house_1976_2024.tab);
  else from the House Clerk's Statistics of the Presidential and Congressional Election of November 5, 2024
  (D21, parsed with pdftools, fusion lines summed per candidate); else from the D07 precinct aggregation. The
  round 2 run used D21 (NOTES.md names the source and logs every treated or control US House seat whose D07
  aggregate differs from it by more than 0.5 points). A contest aggregated from a precinct file is complete
  only when every county its district intersects (TIGER overlap of at least 0.1 percent of the district's
  area and 0.05 square km) appears in the file for that office; otherwise the baseline is incomplete: share
  and margin are NA, the seat stays in the defeat rates, and the count is `treated_units_baseline_incomplete`
  in numbers.csv. Official statewide sources (D21, D06, D12) are complete by construction.
- Incumbent and party: the winner of a complete baseline contest, cross-checked by surname against Open
  States current people (D18); mismatches are flagged in the list, not resolved. A seat whose baseline
  contest is absent from the files or incomplete takes its incumbent and party from a roster: Open States
  current people (D18) for legislatures, the House Clerk's member list (D22, fields statedistrict and party)
  for the US House; its baseline share is NA, baseline_contested is FALSE when no contest exists (and the
  file's value when an incomplete contest exists), and the count is `treated_units_incumbent_from_roster`.
  This is how Arizona's legislative seats (no district code on Pima County's rows in the MEDSL 2024 file),
  Michigan's and Indiana's four-year senate seats (no fetchable 2022 state legislative returns) and Oklahoma's
  seats absent from the MEDSL 2024 file (for example HD-13, Neil Hays) enter. A two-member district (Arizona
  house) whose roster names incumbents of both parties has party MIXED: pooled set only, no defeat score. A
  seat whose incomplete contest has no roster member keeps the partial file's winner, flagged. A seat with no
  incumbent from any source leaves the universe, counted. Four-year senators are assigned to the 2022 lines
  (TIGER 2022, D16b). Where a MEDSL file leaves the party blank on part of a candidate's rows, the
  candidate's party is the non-blank value within the contest; pseudo-candidates (total, over and under
  votes) are dropped. A unit whose incumbent's surname is absent from the 2026 results file is an open seat
  scored by the incumbent party (Edgecombe district 6, Donald Boswell, lost his 2026 primary and is one).

## 4. Measures

- Vote share: the incumbent's votes divided by all votes cast in the contest (Arizona's two-member House seats
  included), in the baseline year and in 2026; the change is in percentage points.
- A vote-share change enters only when (a) both elections were held on the same lines, (b) a major party
  contested the seat in both years, (c) the incumbent is on the 2026 ballot and (d) the baseline contest is
  complete under the county-coverage test of section 3 (and, where the outcome is aggregated from a precinct
  file, the outcome contest too). Otherwise the unit is out of the vote-share estimate and in the defeat
  rates; counts are reported. The same test applies to the dry run's 2024 outcomes.
- Legislative lines between the compared elections (dated sources opened 2026-11-02): unchanged for 2024 to
  2026 in every state with two-year treated seats; changed for 2022 to 2026 (four-year senates) in Ohio (Ohio
  Redistricting Commission maps of 26 Sep 2023, WOSU 27 Sep 2023), Wisconsin (new legislative maps signed Feb
  2024 after Clarke v. WEC, PBS NewsHour Dec 2023), Michigan (six Senate districts redrawn for 2026, Crane A1,
  Michigan Public 26 Jul 2024). For the dry run (2022 to 2024): changed in Georgia (Dec 2023 remedial maps,
  Atlanta News First 5 and 9 Dec 2023), North Carolina (25 Oct 2023 maps, Carolina Journal), Ohio, Wisconsin,
  Michigan House (seven Detroit-area districts, Michigan Advance 2 Feb 2024), New York Assembly (enacted 24
  Apr 2023, Ballotpedia News 28 Apr 2023), South Carolina House (Wikipedia 2024 state legislative elections);
  US House lines changed 2022 to 2024 in NC, GA, AL, LA, NY.
- Defeat: the incumbent (or, for an open seat, the incumbent's party) does not win the 2026 contest.

## 5. Matched controls (frozen rule)

For each treated unit, up to three control units from the same state and the same office (chamber or US
House, or NC county commissioner), with the same incumbent party where at least three exist (else any party),
that are not treated, that contain no site of the site register (any date) and whose district's main county
(the county holding the district's centroid) holds no older operating data center in the IM3 atlas (D05
mirror), and whose baseline contest is complete under the county-coverage test of section 3 (an NC
commissioner unit contains a register site when its county does), nearest in standardised Euclidean distance
on: the incumbent's baseline margin, the district's 2024 presidential Republican two-party share (from the US
PRESIDENT rows of D07 joined to the precinct's district), and the log of baseline votes per square kilometre
(the rural or urban proxy; ACS income and population are not used because CENSUS_API_KEY is not set and D10
could not be fetched, see NOTES.md). A treated unit without a complete baseline has no margin and no density
and is matched on the presidential share alone (recorded in matched_controls.csv, column matched_on). Ties
keep the file order. The counts of control candidates removed by each exclusion are in numbers.csv
(`control_candidates_removed_register`, `control_candidates_removed_d05`,
`control_candidates_removed_incomplete`).

## 6. Estimates

- Primary: the mean over treated units of (treated unit's change minus the mean change of its matched
  controls), pooled across parties and offices (office and state enter as matching strata), reported for all
  treated units, contested and quiet separately, with a 90 percent t-interval. Secondary: the same by party
  (Democratic and Republican incumbents). A cell with fewer than 20 treated units is reported as descriptive
  with its count shown and no interval.
- Defeat rates: percent and count defeated among treated units and among their matched controls, by party
  (chart 3, each bar labelled "defeated of scored (percent)").
- Pre-trend and placebo (chart 2, titled as the two elections before the data center): (a) the own-seat
  change 2022 to 2024 of the two-year units on unchanged 2022-2024 lines, treated minus matched controls;
  (b) for every unit, the county-level presidential Republican two-party swing (2020 to 2024 for two-year
  units; 2016 to 2020 for four-year units), treated county minus matched controls' counties, from the D07
  presidential rows (2024), VEST 2020 (D10b) and MEDSL 2016 (D10a). Chart 2 shows (a) if it has at least 20
  units, else (b).
- Robustness: the whole run without B rows.
- Reading: the thresholds of substack/angle_v2.md section 2 apply unchanged (contested minus controls -1.5
  points expected, -0.5 to -3; quiet within plus or minus 0.5; above -0.5 contradicts; an interval spanning
  0 and -1.5 is inconclusive; an effect smaller than the interval's half-width is not detectable, never
  zero; a pre-trend beyond plus or minus 1 point means no effect is claimed).

## 7. Named examples (frozen rule)

The three largest contested and the three largest quiet treated seats by the site's Epoch IT power (else
announced cost; ties by earliest date), restricted to seats whose incumbent is on the 2026 ballot (read from
the 2026 file). The ordered candidates are in `substack/analysis/output/examples_rule_candidates.csv`.

## 8. Dry run

The code was tested before the 2026 results on the November 2022 to November 2024 cohort: two-year seats
whose site is dated 8 Nov 2022 to 5 Nov 2024, baseline 2022, outcome 2024, same rules, with the county
presidential swing 2016 to 2020 as the placebo. Its numbers are in numbers.csv with the prefix `dry_`.

## 9. Amendments applied before the 2026 import (2026-11-03, before any 2026 results file was read)

The four amendments pre-registered in substack/review_analysis_v2.md (findings 2 to 5, approved 2026-11-02 and
committed in ca9e4b17ad5b9139b150221fd675a96468be83f5 at 17:50 UTC) were applied on 2026-11-03 between about
07:50 and 12:00 UTC, before the first polls closed and before any 2026 results file existed. Each is a
deterministic rule; the stage 1 dry run was re-run and its numbers re-proposed. Nothing else in sections 1 to 8
changes.

- A1 (finding 2; section 4(b), `contests_from_long`): a baseline contest whose party field is blank on every row
  counts as contested by a major party when at least two candidates each hold 10 percent or more of the votes
  cast; otherwise uncontested. Effect: AZ:upper:17 (Leach 51 percent, McLean 49) becomes baseline_contested TRUE
  and `treated_units_voteshare_eligible` is 42; AZ:lower:17 (a roster unit with an incomplete contest, Pima
  County absent) also carries the flag TRUE but stays out of the vote-share estimate; two non-treated Iowa
  units of the universe change flag (named in NOTES.md). No other treated unit changes.
- A2 (finding 3; section 5, `match_controls`): (a) a contest with a single candidate and no recorded vote (the
  House Clerk's footnoted unopposed seats, D21) gets share 1, margin 1 and contested FALSE; (b) a candidate with
  a missing value (NA, or a non-finite value such as the density of a contest with no recorded vote) on any
  covariate of the match is dropped from the candidate set; (c) when the treated unit's 2024 presidential share
  is NA, the match uses the main county's 2020 Republican two-party share (VEST, D10b; `county_pres_r2_2020`)
  for the treated unit and its candidates. Only IN:upper:14, IN:upper:45 and OK:ushouse:2 are re-matched; every
  other row of `substack/data/open/matched_controls.csv` is as committed in ca9e4b1 (the committed file is kept as
  `substack/data/open/matched_controls_prereg.csv`). Old and new controls are listed in NOTES.md.
- A3 (finding 4; section 6, `defeat_rates`): every defeat rate is reported a second time excluding treated and
  control units whose lines changed between the compared elections (ids `defeated_treated_samelines_<party>`,
  `defeated_control_samelines_<party>`, `defeated_treated_samelines_<party>_n`,
  `treated_scored_samelines_<party>_n`, `defeated_control_samelines_<party>_n`,
  `controls_scored_samelines_<party>_n`; the dry run with the prefix `dry_`). The two dry-run defeats are
  artefacts: AL-2 (court-ordered 2023 redistricting) and NY-21 (the partial 2022 file's loser); both vanish on
  unchanged lines (0 of 23 treated, 0 of 55 controls).
- A4 (finding 5): TX SD-22's incumbent Brian Birdwell resigned after his confirmation on 18 May 2026 as an
  assistant US secretary of defense (Fox 4, 19 Aug 2026); the seat is open and scored by the incumbent party
  (Republican) under section 3; the Texas converter takes the full-term SD-22 contest of 3 November 2026 and
  never the special election for the unexpired term (every converter drops contests named "unexpired" or
  "special"). Every treated open seat is reported in NOTES.md and numbers.csv (`treated_units_open_seat_2026`),
  TX SD-28 (Charles Perry) included if he is absent from the ballot. Recorded in the `notes` column of
  `treatment_list.csv`.

Implementation corrections found while applying the amendments (reported, not pre-registered as rule changes;
the pre-registered rows stand):

- Distance standardisation and the control-set ruling (substack/review_analysis_v3.md finding 6; STATUS.md W16;
  made blind to every result and committed before the first polls closed on 3 November 2026). The stage 1 code
  divided the n-by-3 matrix of covariate differences by the length-3 vector of standard deviations; R recycles
  that vector down the columns, so most three-covariate distances of the pre-registered rows used a rotated
  scale factor (margin differences divided by the density's standard deviation, and so on). The code divides
  each column by its own standard deviation (`sweep`). The matching rule of section 5 is unchanged in words;
  computed correctly it picks a different control in 160 of the 223 pre-registered rows (67 of the 76 treated
  units). RULING: the PRIMARY control set of the 2026 run is the corrected-rule set, the output of the rule as
  written with the corrected distance and the A2 rules, `substack/analysis/output/matched_controls_corrected_rule.csv`
  as committed in 998b7f592e9bed329d8b42f25ddeb304ab0d5c36 (2026-11-03 about 08:29 UTC; 223 rows, 183 distinct
  controls); from dispatch 16 on it is also `substack/data/open/matched_controls.csv`, and the run asserts that the
  two are identical row for row on treated_unit, control_unit, control_rank and match_distance
  (`primary_controls_match_998b7f5` = 1). The ROBUSTNESS set is the pre-registered rows of
  `substack/data/open/matched_controls_prereg.csv` (byte-identical to the matched_controls.csv of
  ca9e4b17ad5b9139b150221fd675a96468be83f5, 2026-11-02 17:50 UTC) with the A2 re-match, written to
  `substack/analysis/output/matched_controls_prereg_a2.csv` (223 rows) and reported as
  `dshare_pooled_all_preregmatch_est`, `_n` and the defeat pair `defeated_treated_preregmatch_pooled`,
  `defeated_control_preregmatch_pooled` with their counts. Reasons (finding 6): the words of section 5 and the
  treatment list are what was pre-registered, the rows were a faulty implementation found and corrected before
  any result existed, the corrected set was itself committed before the polls closed, and the corrected
  controls are nearer their treated units on the three covariates the rule names; both sets are reported. The
  dry run, which is a code test and not frozen, uses the corrected computation.
- Defeat scoring. An incumbent on the ballot is defeated when not among the winners (the stage 1 code compared
  the winner's party with the incumbent's, which fails when a file carries no party codes); the two-member
  Arizona house districts have two winners; for an open seat the incumbent party is defeated when no winner
  belongs to it. Pseudo-candidates (totals, write-ins, blanks) are dropped from every outcome file. No dry-run
  defeat changes.
- Minnesota (D19 layout): the precinct spreadsheet carries party totals and no candidate names, so a Minnesota
  seat is scored by the incumbent party (open-seat rule) and has no incumbent vote share unless the operator
  supplies a candidate-level canonical file.
