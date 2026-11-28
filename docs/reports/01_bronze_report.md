# Bronze Layer Report — AV-Ready-Saudi

Run: 28 Nov 2026 (evening), SQL Server 2022 (Docker, macOS), database `av_ready_saudi_dw`, script `sql/01_bronze.sql`,
procedure `bronze.load_bronze`. All numbers below are from that run (`Data/pipeline_run.log`, `audit.load_log`,
`metadata.column_profile`).

Bronze is unchanged in design v2 (28 Nov 2026): the new Silver inputs (dew point `DEW`, monthly traffic, GASTAT rate
sheets, region service) were already in `bronze.noaa_hourly` and `bronze.gastat_cells`; no file or column was added.

| Unit 2 deliverable | Where |
|---|---|
| source exploration and source-to-Bronze mapping | sections 2 and 3, `metadata.lineage_tables` (step 1) |
| `bronze.load_bronze` (full-load procedure) | `sql/01_bronze.sql`, section 4 |
| execution evidence (audit output) | section 5 (`audit.load_log`) |
| validation | section 6 (`sql/quality/01_bronze_validation.sql`) |
| quality issues observed, not fixed | sections 7 and 8 |

## 1. Purpose

Bronze is the raw landing zone (Lecture 02 §2.2): every value is stored exactly as the source published it, as text,
with provenance, so Silver always has a stable, inspectable input. No cleaning, typing or dropping happens here.

## 2. Sources and tables

| Bronze table | Source | Raw files | Rows loaded | Columns (data + JSON) |
|---|---|---:|---:|---|
| `bronze.noaa_hourly` | NOAA NCEI Global Hourly — 13 Saudi + 4 US stations, 2021–2025 | 85 | 927 141 | 22 named + `extra_json` (all optional ISD groups) |
| `bronze.gastat_cells` | GASTAT transport statistics workbooks 2022–2025 | 4 | 76 588 | one row per non-empty cell: file, sheet, row, column, value |
| `bronze.dmv_disengagements` | California DMV disengagement reports 2021–2024 | 8 | 49 124 | 9 named + `extra_json` |
| `bronze.dmv_mileage` | California DMV mileage reports 2021–2024 | 8 | 9 483 | 4 named + `months_json` (month columns differ per year) |
| `bronze.nhtsa_sgo_ads` | NHTSA SGO ADS incident reports (archive + current) | 2 | 4 087 | 13 named + `row_json` (complete row) |
| `bronze.gastat_population` | GASTAT Census 2022 population table (region × nationality × gender × year, 2010–2022) | 1 | 676 | 5 named (`Gender`, `Nationality`, `Region`, `Year`, `Population`) |
| **Total** | | **108** | **1 067 099** | |

Every table also has `load_batch_id`, `ingested_at`, `source_file`, `source_row_num` and `row_end`.

## 3. Landing step (format only)

`python/00_land_raw.py` turns the raw files into one TSV per Bronze table (`Data/landing/`). It changes the
container format only:

| Problem in the raw files | What landing does | What stays verbatim |
|---|---|---|
| NOAA files carry different optional columns per station (111 distinct) | fixed columns + the rest as `{header: value}` JSON | every value, with its original header |
| GASTAT tables are `.xlsx` (BULK INSERT cannot read Excel) | one row per cell | cell text, formulas kept as text (`=SUM(B8:B20)`) |
| DMV mileage month headers change every year (`DEC 2020`, `JAN 2022`…) | months kept in JSON | every month value |
| NHTSA archive (137 columns) and current (116) differ | key columns + full row JSON | every value |
| census table is a UTF-8 CSV exported from GASTAT's Tableau server | same 5 columns, re-encoded | every value, including Arabic-Indic digits in `Year` |

Encoding: UTF-16 with byte-order mark, tab-separated, CRLF, plus a constant last column `row_end = "."`. Reasons found
while running on Linux: `CODEPAGE = '65001'` is not supported by SQL Server on Linux, `widechar` needs the BOM, and
Linux BULK INSERT ends rows at LF — the marker column absorbs the CR so no data column is altered.

## 4. Load procedure

`bronze.load_bronze @landing_path` loops over a 6-row load plan. For each table:
`TRUNCATE` → `BULK INSERT` into a load view (so provenance defaults still apply) → stamp `load_batch_id` →
count → write `audit.load_log` (RUNNING → SUCCESS / FAILED with the error text). Full-load pattern as in the course.

## 5. Execution evidence (`audit.load_log`, run of 28 Nov 2026)

| Bronze table | Source | Rows loaded | Seconds | Status |
|---|---|---:|---:|---|
| `bronze.noaa_hourly` | NOAA Global Hourly | 927 141 | 19.2 | SUCCESS |
| `bronze.gastat_cells` | GASTAT workbooks | 76 588 | 0.3 | SUCCESS |
| `bronze.dmv_disengagements` | CA DMV disengagements | 49 124 | 0.6 | SUCCESS |
| `bronze.dmv_mileage` | CA DMV mileage | 9 483 | 0.2 | SUCCESS |
| `bronze.nhtsa_sgo_ads` | NHTSA SGO ADS | 4 087 | 0.7 | SUCCESS |
| `bronze.gastat_population` | GASTAT census population | 676 | 0.0 | SUCCESS |

Each row of `audit.load_log` carries the batch id, start and end time, rows and status (RUNNING → SUCCESS / FAILED with
the error text); every Bronze row carries the same `load_batch_id`.

## 6. Validation (`sql/quality/01_bronze_validation.sql`) — 11 checks, all PASS

| Check | Expected | Actual |
|---|---|---|
| NOAA station-year files | 85 | 85 |
| NOAA stations | 17 | 17 |
| GASTAT workbooks | 4 | 4 |
| DMV disengagement files | 8 | 8 |
| DMV mileage files | 8 | 8 |
| NHTSA files | 2 | 2 |
| census population file | 1 | 1 |
| census population rows (2 genders × 2 nationality groups × 13 regions × 13 years) | 676 | 676 |
| NHTSA `row_json` valid JSON | 0 bad | 0 bad |
| DMV `months_json` valid JSON | 0 bad | 0 bad |
| every row has a batch id | 0 missing | 0 missing |

Row counts equal the landing manifest (`Data/landing/LANDING_MANIFEST.csv`) and the independent pandas build.

## 7. Defects kept on purpose (handled in Silver)

- NOAA: daily/monthly summary records (`SOD`, `SOM`) mixed with observations; duplicate reports; `999999` / `+9999`
  missing markers; quality flags 2/3/6/7.
- GASTAT: region names written several ways (`Eastern Province` / `Eastern Region`, leading spaces); total rows as formulas.
- DMV: 10+ date formats (`1/5/2021`, `2022.03.04.`, `15/Apr/22`, blank), location and initiator spelled freely.
- Census: some `Year` values written in Arabic-Indic digits (٢٠٢٢); region names in a third spelling (`Ar Riyadh`, `Al Qaseem`…).
- NHTSA: several versions of the same report; the same crash reported by two entities; state codes with trailing spaces.

## 8. NULL profile (`metadata.column_profile`)

Profiled by `metadata.profile_columns` (rows, NULLs, % NULL, blanks, distinct values, min, max for every column).
Bronze keeps the source as it is, so a NULL here means the field was empty or absent in the raw file; nothing is filled.

| Table | Columns | Columns with NULLs | NULL cells | % of cells |
|---|---:|---:|---:|---:|
| `noaa_hourly` | 26 | 4 | 3 425 159 | 14.21 |
| `nhtsa_sgo_ads` | 19 | 10 | 3 681 | 4.74 |
| `gastat_cells`, `gastat_population`, `dmv_disengagements`, `dmv_mileage` | 43 | 0 | 0 | 0.00 |
| **Bronze** | **88** | **14** | **3 428 840** | **13.38** |

| Column | NULL % | Why |
|---|---:|---|
| `noaa_hourly.AU1` / `AW1` / `MW1` | 97.78 / 97.61 / 93.74 | optional present-weather groups: a station writes them only when a phenomenon (dust, haze, fog, rain…) is reported, so absent = nothing reported |
| `noaa_hourly.AA1` | 80.30 | optional precipitation group, written only by stations / hours that measure it |
| `nhtsa_sgo_ads.Posted Speed Limit (MPH)` / `Lighting` | 44.83 / 43.92 | empty in 1 832 / 1 795 reports; Silver takes night from the sun position when Lighting is empty |
| `nhtsa_sgo_ads` Make, Model, Model Year, State, City, Incident Date / Time, Roadway Type | 0.07 – 0.37 | a few incomplete reports (3 – 15 each); Silver keeps them with the field NULL (only an unparsable incident month is rejected) |

## 9. Where Bronze goes next (lineage)

| Bronze table | Silver table(s) | Join / rule |
|---|---|---|
| `noaa_hourly` | `silver.weather_obs` | INNER JOIN `silver.dim_station` on `TRIM(STATION)`; parse the fixed-width groups |
| `gastat_cells` | `accidents_region_year`, `roads_region_year`, `traffic_region_month`, `region_service_2025`, `population_region_year` (2023–2025) | `gastat_sheet_map` / `gastat_traffic_map` on workbook + sheet, `region_alias` on the normalised region label |
| `gastat_population` | `population_region_year` (2010–2022) | `region_alias` |
| `dmv_disengagements` | `dmv_disengagement` | one row per disengagement, dates parsed |
| `dmv_mileage` | `dmv_mileage_monthly` | month JSON unpivoted |
| `nhtsa_sgo_ads` | `nhtsa_crash` | latest version of each report |

Full table: `SELECT * FROM metadata.lineage_tables WHERE layer_from IN ('raw', 'bronze');` and figure
`docs/figures/lineage_tables.png`.
