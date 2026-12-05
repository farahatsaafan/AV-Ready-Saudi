# AV-Ready-Saudi: Data Warehouse & Data Mining Project

**New Mansoura University — Faculty of Computer Science and Engineering**
**Course:** Data Mining & Data Warehousing (Fall 2026) — Dr. Omar Elzaki, Eng. Ghada
**Team:** Farahat Saafan, Ali Ezzat, Rokaia, Hajar Radwan, Malak Tamer
**Repository:** [github.com/farahatsaafan/AV-Ready-Saudi](https://github.com/farahatsaafan/AV-Ready-Saudi)

> Design v2 of 28 Nov 2026: real data only (0 % generated), relations declared as foreign keys, condition vocabulary v2
> (dust / dry haze / moist fog / rain / normal, by dew point), stratified AV evidence with confidence intervals, one Gold
> table with no constant column. Full design: **[docs/05_relations_and_lineage.md](docs/05_relations_and_lineage.md)** ·
> [ERD + proposed system](docs/07_erd.md) · layer reports: [Bronze](docs/reports/01_bronze_report.md),
> [Silver](docs/reports/02_silver_report.md), [Gold](docs/reports/03_gold_report.md),
> [EDA, models and evaluation](docs/reports/04_eda_and_models.md),
> [Gold feature description + column lineage](docs/reports/05_gold_feature_description.md),
> [SQL EDA findings](docs/reports/06_sql_eda_findings.md),
> [explainable AI: where every result comes from](docs/reports/07_explainability.md) ·
> [environment and versions](docs/ENVIRONMENT.md) · [data dictionary](docs/02_data_dictionary.md) ·
> [review note for Dr. Omar](docs/06_review_note_dr_omar.md) ·
> [team playbook, in Arabic: the project from start to end](docs/08_team_playbook.md).

## 1. Question

How ready is each Saudi region, by season, for autonomous vehicles (AVs)? The output is a readiness score per region ×
season with its drivers. No AVs operate in Saudi Arabia yet, so AV evidence comes from US records (NHTSA crashes,
California DMV disengagements and mileage) and is transferred through one weather vocabulary measured the same way in
both places. A region-month is as ready as the share of its hours inside the US AV evidence, penalised only by risks
the US crash data shows with confidence (today: rain, RR 1.52 [1.14, 2.00]); dust has no US AV evidence at all and
counts as uncovered. Safety (accident and death rates per 100,000) and infrastructure (divided roads, road density,
ambulance response time) are the other two pillars.

## 2. Data (all real)

| Family | Source | Grain | Origin |
|---|---|---|---|
| Weather | NOAA NCEI Global Hourly — 13 Saudi stations (one per region) + LAX, SFO, PHX, AUS, 2021 – 25 Aug 2025, the end of NOAA's ISD product (incl. dew point) | weather report | Saudi + US |
| Accidents | GASTAT transport statistics 2022–2025 (serious accidents, deaths, injuries by region) | region × year | Saudi |
| Traffic | GASTAT monthly intercity traffic by region, every month 2021–2025 (same workbooks) | region × month | Saudi |
| Population | GASTAT Census 2022 table (2010–2022) + GASTAT's own denominator from its published rates (2023–2025) | region × year | Saudi |
| Roads | GASTAT road network tables 2022–2025 (density, intercity lengths by type) | region × year | Saudi |
| Region service | GASTAT 2025: ambulance response time, registered vehicles | region | Saudi |
| AV failures | California DMV disengagement + mileage reports, Dec 2020 – Nov 2024 | event / vehicle-month | US |
| AV crashes | NHTSA Standing General Order ADS reports 2021–2025 | crash | US |

Details and **every link used in the project** (source page + download link per file, and the sources that were
dropped): [docs/DATA_SOURCES.md](docs/DATA_SOURCES.md) · register: [docs/data_source_register.csv](docs/data_source_register.csv).
Raw files are not in Git (`Data/` is ignored). **Download:** [Google Drive — New Data](https://drive.google.com/drive/folders/1hmh-0XqcQ9MZ5juEkdRgR7CMA9GsERj3)
→ `AV-Ready-Saudi_Data_raw.zip`, unzip it in the project folder (it creates `Data/raw/`).

## 3. Architecture

```
Data/raw ──python/00_land_raw.py──► Data/landing/*.tsv   (format only, values verbatim)
        ──BULK INSERT──► bronze.*   6 raw tables, text + provenance + batch id
        ──silver.load_silver──► silver.*   typed, cleaned, deduplicated, reject_log, reference tables
        ──gold.load_gold──► prep.* (work tables) ──► gold.av_readiness_region_month   (ONE table)
        ──sql/06_semantic.sql──► semantic.*   4 metric views, read Gold only
metadata.*  catalog + lineage of every Gold column, table lineage, NULL profile of every column (sql/05_metadata.sql)
```

| Layer | Objects |
|---|---|
| Bronze | `noaa_hourly`, `gastat_cells`, `dmv_disengagements`, `dmv_mileage`, `nhtsa_sgo_ads`, `gastat_population` |
| Silver | `weather_obs`, `accidents_region_year`, `roads_region_year`, `population_region_year`, `traffic_region_month`, `region_service_2025`, `dmv_disengagement`, `dmv_mileage_monthly`, `nhtsa_crash`, `reject_log`; reference: `dim_region`, `dim_station`, `dim_condition`, `region_alias`, `gastat_sheet_map`, `gastat_traffic_map`; function `fn_day_type` |
| prep | `weather_station_hour`, `weather_station_day`, `saudi_region_month`, `av_relative_risk` |
| Gold | `av_readiness_region_month` — 13 regions × 60 months = 780 rows, the only table in schema `gold`; meaning + lineage of every column also stored on the table (`MS_Description`) |
| semantic | `v_conditions_region_season`, `v_safety_region_year`, `v_safety_national_year`, `v_ml_region_month_features` — each metric defined once, proved against Gold / Silver |
| metadata | `gold_columns` (feature description + column lineage), `lineage_tables` (every hop raw → semantic with join keys), `column_profile` (rows, NULLs, distinct, min, max of all 386 columns), `semantic_metrics`; views `v_gold_feature_description`, `v_gold_lineage`, `v_gold_null_profile`, `v_null_summary` |

Relations (18 foreign keys, diagram in [docs/07_erd.md](docs/07_erd.md)): weather, traffic, roads, population and
service ↔ accidents / Gold on `region_code` (+ `year` or `month_start`); weather ↔ AV events through `silver.dim_condition`
(every hour bucket, day type, NHTSA category and relative-risk row is a FK to it); AV events ↔ US weather on state ×
month (crashes) and date × weekday class (disengagements, weighted by fleet miles). Every source reaches Gold (checked by
`sql/quality/03_gold_checks.sql`).

## 4. Run it (macOS, SQL Server 2022 in Docker)

```bash
cd ~/AV-Ready-Saudi
SA_PASSWORD='your-sa-password' bash run_pipeline_mac.sh   # creates .venv on the first run
```

The script lands the raw files, copies `sql/` and `Data/landing/` into the container `sql2022`, runs
`00_init → 01_bronze → 02_silver → 03_gold` with their load procedures, `05_metadata` (catalog, lineage, column
profile) and `06_semantic` (semantic views), the six quality scripts (93 checks) and the EDA suite
(`sql/04_analysis.sql`), then: the independent pandas rebuild (`python/02_reference_gold.py`), the GLM cross-check of the
AV evidence (`python/04_av_evidence_models.py`), the export of Gold to `Data/gold_export/` with a column-by-column
comparison against the reference, and the readiness model (`python/05_readiness_model.py`, which writes
`Data/model/`, `docs/figures/` and `docs/reports/04_eda_and_models.md`), and finally the results notebook
(`notebooks/av_ready_saudi_results.ipynb`, run by `python/06_run_notebook.py`), which makes every figure and table of
the paper's Results section in `docs/paper/` and checks that it reproduces the run, and step 9 writes the lineage diagram
and reports 05-06 from the metadata, and step 10 records the machine, Python, package, Docker and SQL Server versions
of the run in [docs/ENVIRONMENT.md](docs/ENVIRONMENT.md). Python 3.9+ (tested on 3.9 and 3.13). To try a new Python
without losing the working one: `mv .venv .venv39 && PYTHON=python3.13 SA_PASSWORD='...' bash run_pipeline_mac.sh`
(back: `rm -rf .venv && mv .venv39 .venv`).
Without Homebrew, Python 3.13 can be added with `uv` (user folder only, no sudo):
`python3 -m pip install --user uv && ~/Library/Python/3.9/bin/uv python install 3.13`, then
`PYTHON="$(~/Library/Python/3.9/bin/uv python find 3.13)"`.

**Built and last run with (5 Dec 2026)** — full list, read from the machine by step 10: [docs/ENVIRONMENT.md](docs/ENVIRONMENT.md)

| | |
|---|---|
| Computer | MacBook Air, Apple M5, 16 GB, macOS 27.2.1 (Apple Silicon is the main platform; Windows 10/11 supported through `run_pipeline.ps1`) |
| Database | SQL Server 2022 Developer (CU28) in Docker Desktop 29.10 (container `sql2022`); Windows: local SQL Server Express / Developer |
| Python | 3.13.18 (also tested on 3.9.6): pandas 3.1, numpy 2.5, scikit-learn 1.9, statsmodels 0.15, scipy 1.18, shap 0.54, matplotlib 3.11 |
| Tools | Git + GitHub, VS Code (mssql and Jupyter extensions), Graphviz (optional, lineage diagram) |

Windows (local SQL Server, e.g. SQLEXPRESS): `powershell -ExecutionPolicy Bypass -File .\run_pipeline.ps1`
(add `-ServerInstance "localhost"` for a default instance). Step-by-step for the team, in Arabic:
[docs/04_team_collaboration_guide.md](docs/04_team_collaboration_guide.md).

An existing `av_ready_saudi_dw` from the old design is upgraded automatically: `sql/00_init.sql` removes the old
Star Schema, semantic / ml objects and the old `audit.load_log`.

Connect from VS Code (mssql extension): server `localhost,1433`, user `sa`, database `av_ready_saudi_dw`.

## 5. Repository

```
python/00_land_raw.py              raw -> landing TSV (container format only)
python/02_reference_gold.py        independent pandas build of Silver / prep / Gold (+ --compare with the SQL Gold)
python/03_data_dictionary.py       rebuilds the data dictionary from the DDL
python/04_av_evidence_models.py    GLM cross-check of the AV relative risks, robustness, hold-out, forest plot
python/05_readiness_model.py       readiness score, KMeans tiers, weather -> accidents test, sensitivity, report 04
python/06_run_notebook.py          runs the results notebook (pipeline step 8)
python/07_lineage_diagram.py       table-lineage diagram from metadata.lineage_tables (docs/figures/lineage_tables.png)
python/08_metadata_docs.py         report 05 (Gold feature description + lineage) and report 06 (SQL EDA findings)
python/09_explainability.py        explainable AI (SHAP) for every model + Saudi / non-Saudi data provenance, report 07
python/10_environment.py           docs/ENVIRONMENT.md: computer, Python and package versions, Docker, SQL Server
notebooks/av_ready_saudi_results.ipynb  paper figures and tables, recomputed with the pipeline's own functions
python/01_profile_raw_data.py      profiling helper
sql/00_init.sql                    database, schemas, audit tables
sql/01_bronze.sql                  Bronze tables + bronze.load_bronze
sql/02_silver.sql                  Silver tables, reference data, fn_day_type + silver.load_silver
sql/03_gold.sql                    prep tables, the Gold table + gold.load_gold (AV evidence in SQL)
sql/04_analysis.sql                EDA suite on Gold: 15 queries (ROLLUP, CUBE, GROUPING SETS, window functions,
                                   PERCENTILE_CONT, Pearson r) with findings
sql/05_metadata.sql                schema metadata: catalog + column lineage, table lineage, column (NULL) profile
sql/06_semantic.sql                schema semantic: 4 metric views on Gold + metric catalog
sql/quality/                       Bronze validation (11), Silver reconciliation + rollback demo (36), Gold checks +
                                   data shares (20), metadata checks (11), semantic proofs (15): 93 checks
docs/05_relations_and_lineage.md   relations, rules, lineage, data shares, limitations
docs/07_erd.md                     ERD (Mermaid) + proposed-system diagram
docs/reports/01-06                 Bronze, Silver, Gold reports; EDA, models and evaluation; Gold feature description;
                                   SQL EDA findings
docs/figures/                      forest plot, readiness heatmap, pillars, losses, clusters, sensitivity
docs/paper/figures, docs/paper/tables  made by the notebook for the IEEE paper (PNG 300 dpi, CSV)
docs/02_data_dictionary.md         every column of every table (also data_dictionary.csv)
docs/01_architecture_overview.md   layers and run order at a glance
docs/04_team_collaboration_guide.md  setup guide for the team (Arabic)
docs/06_review_note_dr_omar.md     what changed since 24 Nov and why
run_pipeline_mac.sh / run_pipeline.ps1
```

## 6. Results at a glance (run of 28 Nov 2026)

- **Data shares:** 100 % real. By records feeding Gold: weather 84.7 % (Saudi 64.0 %, US 20.7 %), AV 15.2 %, Saudi
  GASTAT tables (accidents, traffic, population, roads, service) 0.15 % — the 247 accident values describe 86 734 serious
  accidents. By Gold columns that vary: weather 25, accidents 9, AV evidence 5, roads 4, region service 3, traffic 2,
  population 1 (49 numeric data columns, none constant).
- **AV evidence:** only NHTSA rain passes the evidence rule (1.52 [1.14, 2.00], 70 crashes). The crude DMV ratios
  (fog/haze 1.35, rain 0.78) disappear once month and weekday are held fixed; weather adds nothing out of time.
- **Readiness score** (0–100, equal weights for environment, safety, infrastructure): Al-Jouf 86.0, Eastern Province 72.0,
  Hail 70.7, Northern Borders 68.8 … Al-Baha 47.4, Madinah 44.9, Jazan 43.6; lowest region-season Jazan in summer (27.2).
  Spring is the weakest season in 10 of 13 regions (dust). Over 66 weight choices the ranking keeps a median Kendall tau
  of 0.68; Al-Jouf, Hail and Jazan keep their tier in ≥ 97 % of them. Details, clusters and figures:
  [report 04](docs/reports/04_eda_and_models.md).
- **Explainable AI:** every model is explained with SHAP and checked by a second method
  ([report 07](docs/reports/07_explainability.md)). Example: Northern Borders 68.8 = average 59.7 + divided roads +4.0
  + deaths +2.8 + dust +2.1 + ambulance +1.8 + road km +1.5 − serious accidents 2.8 − rain 0.3.
- **Weather → accidents** at region-year level is a null result with this data (year-adjusted rank correlations
  p ≥ 0.48; no model generalises to an unseen region).
