# Gold Layer Report — AV-Ready-Saudi

Run: 28 Nov 2026 (evening) · scripts `sql/03_gold.sql` (procedure `gold.load_gold`), `sql/05_metadata.sql` (catalog,
lineage, column profile), `sql/06_semantic.sql` (semantic layer) · checks `sql/quality/03_gold_checks.sql`,
`05_metadata_checks.sql`, `06_semantic_checks.sql`. Every number below comes from that run (`Data/pipeline_run.log`).

What this report covers. Unit 4 deliverables (Gold SQL scripts, model diagram, data catalog, lineage notes, validation
results, business explanation) and Dr. Omar's list for Gold: **lineage**, **Gold feature description**, and a report
**from the sources to Gold** with the **semantic layer**, the **join relationships** and the **rules**.

| Asked for | Where it is |
|---|---|
| lineage | section 2 (every hop raw → Bronze → Silver → prep → Gold → semantic, `metadata.lineage_tables`, figure `docs/figures/lineage_tables.png`) and section 8 (every Gold column back to its raw file, `metadata.v_gold_lineage`, and on the Gold table itself as `MS_Description`) |
| Gold feature description | section 8 and report 05 (`docs/reports/05_gold_feature_description.md`, `metadata.v_gold_feature_description`) |
| join relationships | section 3 |
| rules | section 4 |
| semantic layer | section 10 (`semantic.*`, `metadata.semantic_metrics`) |
| NULLs: how many and why | section 9 (`metadata.v_gold_null_profile`) |

## 1. The single Gold table

`gold.av_readiness_region_month` — **grain: one Saudi administrative region × one calendar month, 2021–2025**
(13 × 60 = **780 rows**, key `region_code + month_start`, FKs to `dim_region` and `dim_station`). Schema `gold` holds only
this table (checked). Work tables used to build it live in schema `prep`.

| Column group | Columns | From |
|---|---:|---|
| keys and labels | 8 | `dim_region`, `dim_station`, calendar |
| Saudi weather | 26 | NOAA hourly → station-hour (v2 vocabulary) → region-month: coverage, `wx_complete`, temperature, wind, dew-point spread, 5 v2 shares (sum 1), 6 raw-flag shares (haze, fog, low visibility, night, ≥ 40 °C, ≥ 45 °C), 7 day counts |
| Saudi traffic | 3 | GASTAT monthly intercity traffic (`traffic_adt_per_point`, `traffic_definition`, `traffic_month_index`) |
| Saudi accidents | 9 | GASTAT region-year (counts, outside-city share, rates per 100,000) |
| Saudi population | 2 | same-year population and its basis (census table / GASTAT rate-implied) |
| Saudi road network | 4 | GASTAT road tables, region-year (2022–2025) |
| region service | 3 | GASTAT 2025 response times and registered vehicles |
| AV-derived | 5 | `av_uncovered_share`, `av_uncovered_share_cons`, `av_crash_multiplier`, `env_readiness`, `env_readiness_cons` |
| lineage | 6 | source text (weather, accidents, traffic, AV), batch id, load time |

Removed in v2 (no variance or circular): the 7 `av_rr_*` columns, `av_crash_risk_index`, `av_diseng_risk_index`,
`share_fog_haze_hours`, `share_obscured_hours`, `fog_haze_days`, `obscured_days`, and `rain_mm` (the Saudi stations
publish no 1-hour precipitation totals, so it was 0 on every row). Every column - meaning, unit, rule, lineage and NULL rule - is in report 05 (`05_gold_feature_description.md`) and in the database (section 8).

## 2. From the sources to Gold: table lineage

![Table-level lineage](../figures/lineage_tables.png)

The figure is drawn by `python/07_lineage_diagram.py` from `metadata.lineage_tables` (40 hops, each with the procedure
that performs it, its join type, join key, cardinality and rule): `SELECT * FROM metadata.lineage_tables ORDER BY step, edge_id;`

| Step | Hops | From → to | Done by |
|---|---:|---|---|
| 1 raw → Bronze | 6 | 108 raw files (NOAA 85 CSV, GASTAT 4 XLSX + 1 CSV, CA DMV 16 CSV, NHTSA 2 CSV) → 6 Bronze tables | `python/00_land_raw.py` (format only) + `bronze.load_bronze` (BULK INSERT) |
| 2 reference | 6 | rules written in `sql/02_silver.sql` → `dim_region`, `dim_station`, `dim_condition`, `region_alias`, `gastat_sheet_map`, `gastat_traffic_map` | `sql/02_silver.sql` |
| 3 Bronze → Silver | 11 | 6 Bronze tables → 9 cleaned Silver tables + `silver.reject_log` | `silver.load_silver` |
| 4 Silver → prep | 5 | weather reports → station-hour → station-day → region-month; AV crashes / disengagements → relative risks | `gold.load_gold` |
| 5 → Gold | 8 | dims, `prep.saudi_region_month`, `prep.av_relative_risk`, traffic, accidents, population, roads, region service → `gold.av_readiness_region_month` | `gold.load_gold` |
| 6 Gold → semantic | 4 | Gold → 4 metric views | `sql/06_semantic.sql` |

Every Bronze, Silver and prep table appears in the lineage, and every one of the six raw source families reaches Gold
(checked in `05_metadata_checks.sql` and `03_gold_checks.sql`: "every file on the server contributes to Gold").

## 3. Join relationships into Gold

`gold.load_gold` first builds a calendar (13 regions × 60 months) and then attaches every source to it. The calendar
fixes the grain at 780 rows; LEFT JOIN keeps every region-month even when a source has no value for it (the value is
then NULL with a documented reason, section 9), so no row is ever lost or duplicated.

| Source (Silver / prep) | Join | Key | Cardinality (Gold rows : source row) | Why |
|---|---|---|---|---|
| `silver.dim_region` + `silver.dim_station` | INNER JOIN + CROSS JOIN calendar | `s.region_code = r.region_code`; years 2021–2025 × months 1–12 | 13 × 60 = 780 rows | one station represents each region; the calendar is the grain |
| `prep.saudi_region_month` | LEFT JOIN | `region_code` + `month_start` | 1 : 0..1 | weather shares, day counts, coverage; no row for Sep–Dec 2025 (no NOAA data) |
| `prep.av_relative_risk` | scalar, no join | `MAX(rr_adjusted) WHERE used_in_index = 1` per condition | 1 value : every row | an evidence-backed ratio is one number applied to every Saudi month (today: NHTSA rain 1.515) |
| `silver.traffic_region_month` | LEFT JOIN | `region_code` + `month_start` | 1 : 1 | monthly intercity traffic |
| `silver.accidents_region_year` | LEFT JOIN | `region_code` + `data_year = year` | 12 : 1 | annual accidents repeated on the 12 months |
| `silver.population_region_year` | LEFT JOIN | `region_code` + `data_year = year` | 12 : 1 | same-year population for the rates per 100,000 |
| `silver.roads_region_year` | LEFT JOIN | `region_code` + `data_year = year` | 12 : 0..1 | road network 2022–2025 (no 2021 tables) |
| `silver.region_service_2025` | LEFT JOIN | `region_code` | 60 : 1 | 2025 response times and registered vehicles |

Joins inside the earlier layers (from `metadata.lineage_tables`): Bronze weather → Silver through `dim_station`
(`station_id = TRIM(STATION)`, n : 1); GASTAT cells → Silver through `gastat_sheet_map` / `gastat_traffic_map`
(`file_key + sheet_name`) and `region_alias` (`alias_key = silver.fn_region_key(label)`); weather → AV evidence through
`dim_condition` (the same condition code on Saudi hours, US hours, NHTSA crashes and every relative-risk row: 18 declared
foreign keys, all enabled and trusted). How the data families relate:

| Relation | Key |
|---|---|
| weather ↔ accidents | `region_code` + `year` |
| traffic ↔ Gold | `region_code` + `month_start` |
| roads, population ↔ accidents | `region_code` + `year` (population: same year for every year) |
| region service ↔ Gold | `region_code` |
| weather ↔ AV events | `silver.dim_condition` (FK on hour buckets, day types, NHTSA categories, relative-risk rows) |
| AV crashes ↔ US weather | state × incident month (CA → LAX + SFO, AZ → PHX, TX → AUS) |
| AV disengagements ↔ CA weather ↔ mileage | date ↔ California day type, month × weekday class, month ↔ fleet miles |

ERD and proposed system: `docs/07_erd.md`.

## 4. Rules

| # | Rule | Where |
|---|---|---|
| R1 | Weather report → flags: dust (MW 06–09, 30–35; AU1 DU/SA), haze (04–05; FU/HZ), fog (MW 40–49, AW 30–35; FG), rain (MW 50–69, 80–99; AW 40–69, 80–89; DZ/RA/UP; 1-h precipitation > 0), low visibility (< 5 000 m), night (sun elevation < −0.833°), heat (≥ 40 / ≥ 45 °C); quality codes 2/3/6/7 → NULL | `silver.load_silver`, `silver.dim_condition.rule_text` |
| R2 | One hour, one condition, priority **dust › haze_dry › fog_moist › rain › normal**; obscured without dust is fog_moist if a fog code or min(temperature − dew point) ≤ 2.5 °C, else haze_dry; rain only if not obscured | `prep.weather_station_hour` |
| R3 | Day type (`silver.fn_day_type`, the only implementation): dust + haze_dry + fog_moist hours ≥ 3 → the largest of the three; else rain if ≥ 1 rain hour; else normal | `prep.weather_station_day` |
| R4 | A month is usable for weather analysis only if coverage ≥ 80 % (`wx_complete = 1`): 715 of 780 | Gold |
| R5 | AV evidence: Mantel–Haenszel relative risk vs normal (NHTSA strata state × month; DMV strata month × weekday class), 95 % CI widened by overdispersion. Applied in Gold only if it comes from AV **crashes**, has **≥ 30 events** and **CI lower bound > 1** (today only NHTSA rain, 1.515 [1.145, 2.005]); disengagement ratios are reported, not applied; dust has no US events → uncovered | `prep.av_relative_risk` |
| R6 | Gold measures from hour counts (exact): `av_uncovered_share` = dust; `_cons` = dust + dry haze; `av_crash_multiplier` = 1 + Σ share × (RR − 1); `env_readiness` = Σ share × weight (dust 0, rain 1/RR, other covered 1); `env_readiness_cons` also gives dry haze weight 0 | Gold |
| R7 | Accidents, population, roads and service are annual values repeated on the 12 months: aggregate with MAX per region-year, never SUM over months (proved in section 10) | Gold, semantic |
| R8 | Rates per 100,000 use the same-year population: census table for 2021–2022, GASTAT's own denominator (count × 100 000 / published rate) for 2023–2025 | Silver, Gold |
| R9 | Traffic: two GASTAT definitions (2021–2022 average per count point; 2023–2025 total ÷ points ÷ days), made comparable by `traffic_month_index` | Silver |
| R10 | Nothing is imputed: a value that was not published stays NULL with a documented reason | all layers |

Formulas with today's ratio:

```
av_uncovered_share      = share_dust_hours                         (no US AV evidence)
av_uncovered_share_cons = share_dust_hours + share_haze_dry_hours
av_crash_multiplier     = 1 + share_rain · (1.515 − 1)              (only the used ratio)
env_readiness           = share_normal + share_fog_moist + share_haze_dry + share_rain / 1.515     (dust weight 0)
env_readiness_cons      = share_normal + share_fog_moist + share_rain / 1.515                      (dry haze weight 0 too)
```

## 5. Build steps

1. `prep.weather_station_hour` (682 398 rows) — several reports per hour → one hour; v2 bucket
   dust › haze_dry › fog_moist › rain › normal, using the smallest temperature–dew-point spread of the hour.
2. `prep.weather_station_day` (28 744) — hours per bucket, day type from `silver.fn_day_type`.
3. `prep.saudi_region_month` (728) — hours and days per condition, heat hours, dew spread, per Saudi station-month.
4. `prep.av_relative_risk` (11) — Mantel–Haenszel relative risk of each condition vs normal (NHTSA: strata state ×
   incident month, exposure station-hours; DMV: strata month × weekday class, exposure fleet miles), 95 % CI widened by
   the overdispersion factor, evidence rule (crash ratio, ≥ 30 events, CI lower bound > 1).
5. Gold — calendar of 780 region-months joined to (3), traffic (region + month), accidents, roads and population
   (region + year), region service (region) and the used ratios.

## 6. AV evidence (prep.av_relative_risk)

| Source | Condition | Events | Crude | Adjusted [95 % CI] | Dispersion | Used | Note |
|---|---|---:|---:|---|---:|---|---|
| NHTSA crash | rain | 70 | 1.400 | 1.515 [1.145, 2.005] | 0.48 | **yes** | significant penalty - used |
| NHTSA crash | obscured_unspecified | 2 | 0.023 | 0.024 [0.006, 0.098] | 0.48 | no | implausible protective - artefact |
| NHTSA crash | dust | 0 | 0.000 | — | 0.48 | no | no events - uncovered |
| NHTSA crash | night (light) | 741 | 0.645 | 0.638 [0.571, 0.712] | 1.17 | no | exposure is darkness hours, not AV miles |
| DMV disengagement | rain days | 4 916 | 0.777 | 1.044 [0.945, 1.153] | 8.87 | no | no detectable penalty |
| DMV disengagement | fog_moist days | 12 093 | 1.210 | 0.973 [0.907, 1.044] | 8.87 | no | no detectable penalty |
| DMV disengagement | haze_dry days | 5 954 | 1.651 | 1.126 [1.030, 1.230] | 8.87 | no | take-over signal, reported, not a crash weight |
| DMV disengagement | dust days | 0 | — | — | 8.87 | no | no events - uncovered |

The crude DMV ratios move to ≈ 1 once month and weekday are held fixed: they were confounding (forest plot
`docs/figures/rr_crude_vs_adjusted.png`; GLM cross-check in `python/04_av_evidence_models.py`).

## 7. First results (715 complete region-months)

| Measure | Mean | Min | Max |
|---|---:|---:|---:|
| share of dust hours | 3.44 % | 0 % | 39.9 % |
| share of dry-haze hours | 1.15 % | 0 % | 20.7 % |
| share of moist-fog hours | 0.51 % | 0 % | 16.4 % |
| share of rain hours | 0.51 % | 0 % | 6.6 % |
| share of hours ≥ 40 °C | 5.8 % | 0 % | 56.3 % |
| monthly max temperature | 36.6 °C | 20.0 °C | 50.0 °C |
| `env_readiness` | 0.964 | 0.601 | 1.000 |
| `env_readiness_cons` | 0.952 | 0.601 | 1.000 |
| `av_crash_multiplier` | 1.003 | 1.000 | 1.034 |
| `traffic_month_index` | 0.99 | 0.38 | 2.21 |

Environment readiness (conservative, region mean): Jazan 0.886 · Najran 0.914 · Eastern 0.919 · Riyadh 0.928 ·
Qassim 0.955 · … · Tabuk 0.979 · Hail 0.983. Jazan loses mostly to summer dust and dry haze; Najran, Riyadh, Qassim and
the Eastern Province to spring dust. The crash multiplier barely moves because rain, the only evidence-backed penalty,
is rare in Saudi Arabia.

Serious accidents per 100,000 people (region mean 2021–2025, same-year population): Al-Baha 97.4 · Madinah 80.3 ·
Makkah 69.6 · Jazan 56.2 · … · Najran 35.5 · Eastern 31.4 · Al-Jouf 28.6. In absolute counts Makkah and Riyadh lead; per
person, Al-Baha is highest — the reason the rates are in Gold.

EDA on this table: `sql/04_analysis.sql`; models and evaluation: `docs/reports/04_eda_and_models.md`.

## 8. Gold feature description and column lineage

The catalog is stored in the database, not only in documents, and written on the Gold table itself:

| Object | What it holds |
|---|---|
| `metadata.gold_columns` | one row per Gold column (66): group, ML role, unit, meaning, rule, Silver/prep source, Bronze table, raw file and sheet, NULL rule and reason |
| `metadata.v_gold_feature_description` | the catalog + data type and the measured NULL %, distinct count, min and max |
| `metadata.v_gold_lineage` | raw source → Bronze → Silver / prep → `gold.av_readiness_region_month.<column>` |
| `MS_Description` on `gold.av_readiness_region_month` and on each of its 66 columns | the same meaning + rule + lineage, shown by SSMS / VS Code / DataGrip next to the column |

| Group | Columns | ML role | Comes from |
|---|---:|---|---|
| keys, calendar | 8 | key / context | `dim_region`, `dim_station`, calendar |
| Saudi weather | 26 | features (dust, dry haze, moist fog, rain, ≥ 40 °C shares), filter (`wx_complete`), quality, context | NOAA → `weather_obs` → station-hour → station-day → `saudi_region_month` |
| traffic | 3 | context | GASTAT sheets → `traffic_region_month` |
| accidents | 9 | labels (`acc_year_serious`, `acc_serious_per_100k`), feature (`acc_deaths_per_100k`) | GASTAT sheets → `accidents_region_year` (+ population) |
| population | 2 | context | census CSV + GASTAT rate sheets → `population_region_year` |
| roads | 4 | features (`road_km_per_1000_people`, `intercity_divided_share`) | GASTAT sheets → `roads_region_year` |
| region service | 3 | feature (`response_outside_s`) | GASTAT 2025 sheets → `region_service_2025` |
| AV evidence | 5 | features (`env_readiness`, `env_readiness_cons`) | Saudi hours × NHTSA crash ratio (`prep.av_relative_risk`) |
| lineage | 6 | lineage | source texts, batch id, load time |

The full table (all 66 columns, rule and lineage of each) is report 05.

## 9. NULLs: how many and why

Gold has **3 536 NULL cells of 51 480 (6.87 %)** in 36 of its 66 columns, all from three causes. The other 30
columns (keys, calendar, `wx_complete`, traffic, accident counts, population, rates, service, lineage) have no NULL.

| Cause | Rows (of 780) | Columns | NULL cells |
|---|---:|---|---:|
| NOAA stopped updating ISD after 24 Aug 2025: no weather reports for Sep–Dec 2025 (13 regions × 4 months) | 52 (6.67 %) | 29: weather and AV-derived | 1 508 |
| GASTAT publishes the within / outside-city split only in the 2024 and 2025 workbooks (2021–2023) | 468 (60 %) | 3: `acc_year_serious_within_cities`, `_outside_cities`, `acc_share_outside_cities` | 1 404 |
| GASTAT road-network tables start with the 2022 workbook (no 2021 values) | 156 (20 %) | 4: road columns | 624 |

`sql/quality/05_metadata_checks.sql` proves both directions for every column: no NULL outside its documented rule, and
no value where the rule says none was published. Nothing is filled in: an invented value would break the 100 % real
data rule. The models read `semantic.v_ml_region_month_features` (complete months), where the environment and safety
inputs have no NULL; the road inputs are NULL only in 2021 and the models that use them run on 2022–2025.
Profile of every column of every layer: `metadata.column_profile`; NULL cells per table and layer: `metadata.v_null_summary`
(Bronze 13.38 %, Silver 19.95 %, prep 3.49 %, Gold 6.87 % - Bronze and Silver NULLs are optional fields of the raw
weather reports, explained in reports 01 and 02).

## 10. Semantic layer

Gold stores the data; the semantic layer says what the numbers mean (Lab 5). Four views read **only** the Gold table
and define every metric once; `metadata.semantic_metrics` stores each metric's meaning, formula, grain and slicing (14
metrics).

| View | Grain | Rows | Defines |
|---|---|---:|---|
| `semantic.v_conditions_region_season` | region × season | 52 | dust, dry haze, moist fog, rain, normal and ≥ 45 °C shares, `env_readiness`, `env_readiness_cons` = mean of complete months (the definition the readiness model uses) |
| `semantic.v_safety_region_year` | region × year | 65 | serious accidents, deaths, injuries, population, rates per 100,000, outside-city share, road and service inputs, each taken **once** per region-year |
| `semantic.v_safety_national_year` | year | 5 | national totals and rates = 100 000 × Σ counts ÷ Σ populations |
| `semantic.v_ml_region_month_features` | region × month | 715 | the model input: complete months, exactly the feature / label columns of the catalog |

Proofs (`sql/quality/06_semantic_checks.sql`, 15 checks, all PASS):

| Proof | Result |
|---|---|
| the views reference only `gold.av_readiness_region_month` (sys.sql_expression_dependencies) | 0 other objects |
| months in `v_conditions_region_season` = complete Gold months | 715 = 715 |
| mean × months gives back the Gold sum of `env_readiness_cons` | 680.9213 = 680.9213 |
| the annual Gold values are equal on all 12 months of every region-year | 0 region-years differ |
| serious accidents in `v_safety_region_year` = Silver | 86 734 = 86 734 |
| deaths in `v_safety_region_year` = Silver | 22 360 = 22 360 |
| summing the annual column over Gold months instead | 1 040 808 = 12 × 86 734 (the trap the view removes) |
| national view totals = regional totals | 5 years, 86 734 |
| `v_ml_region_month_features`: rows = complete months; columns = catalog features / labels | 715; 0 other columns |

National road safety from `semantic.v_safety_national_year`:

| Year | Serious accidents | Deaths | Population | Serious per 100k | Deaths per 100k |
|---|---:|---:|---:|---:|---:|
| 2021 | 18 202 | 4 652 | 30 784 383 | 59.13 | 15.11 |
| 2022 | 16 962 | 4 555 | 32 175 224 | 52.72 | 14.16 |
| 2023 | 16 534 | 4 423 | 33 865 355 | 48.82 | 13.06 |
| 2024 | 17 231 | 4 282 | 35 300 280 | 48.81 | 12.13 |
| 2025 | 17 805 | 4 448 | 37 068 617 | 48.03 | 12.00 |

## 11. Validation

| Script | Checks | Result |
|---|---:|---|
| `sql/quality/03_gold_checks.sql` | 20 | all PASS: one table in `gold`, 780 rows, unique key, 18 FKs trusted, shares sum to 1, readiness in [0, 1], no constant column, every source family reaches Gold |
| `sql/quality/05_metadata_checks.sql` | 11 | all PASS: catalog = the 66 Gold columns, `MS_Description` on table + 66 columns, lineage objects exist and cover every table, profile covers all 386 columns, NULLs exactly where documented |
| `sql/quality/06_semantic_checks.sql` | 15 | all PASS (section 10) |

The exported SQL Gold equals the independent pandas rebuild (`python/02_reference_gold.py --compare`) on all 780 rows.

## 12. Data shares (three views)

1. **Real vs generated:** 100 % real (1 086 572 records), 0 % generated / imputed / projected.
2. **Records per source family:** weather 84.7 % (Saudi 64.0 %, US 20.7 %), AV 15.2 % (DMV mileage 10.5 %,
   disengagements 4.5 %, NHTSA 0.2 %), Saudi GASTAT tables 0.15 % (traffic 780, roads 312, accidents 247, population 208,
   service 39 values; the 247 accident values describe 86 734 serious accidents and 22 360 deaths).
3. **Gold data columns that vary, per family (49):** weather 25 (51.0 %), accidents 9 (18.4 %), AV evidence 5 (10.2 %),
   roads 4 (8.2 %), region service 3 (6.1 %), traffic 2 (4.1 %), population 1 (2.0 %).

## 13. Known gaps

65 region-months have no usable weather (`wx_complete` = 0): Aug 2025 for all 13 regions (77 % coverage: NOAA stopped
updating ISD after 24 Aug 2025) and Sep–Dec 2025 (no ISD data). Accidents, roads and population are annual (same value on the 12 months
of a year, not additive over months); road tables start in 2022; the within/outside-cities split starts in 2024; region
service is 2025 only.

## 14. Showing it in SQL Server

```sql
SELECT TOP 20 * FROM gold.av_readiness_region_month ORDER BY region_code, month_start;  -- the one Gold table
SELECT * FROM metadata.v_gold_feature_description ORDER BY column_order;              -- feature description
SELECT * FROM metadata.v_gold_lineage ORDER BY column_order;                          -- column lineage
SELECT * FROM metadata.lineage_tables ORDER BY step, edge_id;                         -- table lineage and joins
SELECT * FROM metadata.v_gold_null_profile WHERE null_count > 0;                      -- NULLs and why
SELECT * FROM metadata.v_null_summary ORDER BY layer;                                 -- NULLs per table and layer
SELECT * FROM semantic.v_safety_national_year ORDER BY [year];                        -- a semantic view
SELECT * FROM audit.dq_result WHERE run_at > DATEADD(HOUR, -12, SYSDATETIME());       -- the checks of the last run
```
