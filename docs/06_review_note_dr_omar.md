# Review note for Dr. Omar Elzaki — AV-Ready-Saudi (Ali Ezzat, 29 Nov 2026; updated 30 Nov and 5 Dec 2026)

Purpose: show what changed since the review of 24 Nov, why, and what the Gold table and the models now say.
Everything is still **100 % real data** (0 % generated, imputed or projected), and there is still **exactly one Gold
table** that all analysis and models are built on. Full design: [05_relations_and_lineage.md](05_relations_and_lineage.md);
diagrams: [07_erd.md](07_erd.md); results: [reports/04_eda_and_models.md](reports/04_eda_and_models.md);
explainable AI: [reports/07_explainability.md](reports/07_explainability.md).

## 1. What changed since 24 Nov, and why

| # | Problem found in the 24 Nov version | What we did |
|---|---|---|
| 1 | The AV weather risks came from pooled ratios that were **confounded**: a month's fleet miles were spread evenly over its days, but 98 % of disengagements happen Monday–Friday, and fleets and seasons move together. The "fog/haze 1.35, rain 0.79" ratios vanish when like is compared with like. | AV evidence is now a **stratified relative risk with a 95 % confidence interval** (Mantel–Haenszel): crashes compared within the same state and month, disengagements within the same month and weekday class. Cross-checked with regression models (statsmodels); both agree within 5 %. |
| 2 | Saudi "fog/haze" is not California fog: only 5.7 % of Saudi fog/haze hours carry a fog code, 64.5 % are haze codes, and the air is dry (median temperature–dew-point gap 5.6 °C). California's is moist fog (median gap 1.6 °C). A California fog ratio was being applied to Saudi dust haze. | The dew point (already in Bronze, never parsed) is now used: **dry haze** and **moist fog** are separate conditions, with the same rules for Saudi and US stations. |
| 3 | Gold had 7 AV columns with no variation (4 constants, 3 empty), and the two AV indices were exact linear functions of the weather shares, so any model on them would be circular. | Removed. Gold now carries AV measures that vary by row (share of hours outside the AV evidence, environment readiness, crash multiplier). A check fails if any Gold column is constant. |
| 4 | Accidents are annual, but GASTAT also publishes **monthly intercity traffic by region**, which we were not using. | Added: 13 regions × 60 months of real Saudi traffic in Gold (seasonality index). |
| 5 | 2023–2025 rates used the 2022 census, so populations were 7–17 % too low. | 2023–2025 now use **GASTAT's own denominator**, recovered from its published rates (count × 100 000 / rate). It reproduces GASTAT's other published rates within 0.035 %. |
| 6 | The hypothesis "weather causes more accidents" was not tested properly. | Tested at region-year level with group cross-validation and year-adjusted rank tests: **null result** (see §4). |
| 7 | Heat was listed as a gap. | Measured: 6.1 % of Saudi hours are ≥ 40 °C; Phoenix, where AV fleets run commercially, has 7.5 %. |
| 8 | The weather ↔ AV relation existed only as text inside SQL CASE statements, and some foreign keys were missing. | One vocabulary table, `silver.dim_condition`, one day-type function `silver.fn_day_type`, and **18 declared foreign keys** (all checked as trusted). ERD in `docs/07_erd.md`. |
| 9 | EDA had 3 queries without the Unit 5 OLAP operators; no ML code, metadata catalog or semantic views existed. | `sql/04_analysis.sql`: 15 queries with ROLLUP, CUBE, GROUPING SETS, GROUPING(), RANK, DENSE_RANK, NTILE, LAG, PERCENTILE_CONT, Pearson r and written findings. `sql/05_metadata.sql` (catalog, lineage, 386-column NULL profile), `sql/06_semantic.sql` (4 metric views on Gold), `python/05_readiness_model.py`, `notebooks/av_ready_saudi_results.ipynb`, and `docs/reports/AV-Ready-Saudi_reports_draft.pdf`. |

## 2. Data (all real)

| Family | Source | Period | Grain | Origin |
|---|---|---|---|---|
| Weather | NOAA Global Hourly — 13 Saudi airport stations + LAX, SFO, PHX, AUS | 2021 – Aug 2025 | weather report | Saudi + US |
| Accidents | GASTAT transport statistics | 2021–2025 | region × year | Saudi |
| Traffic | GASTAT monthly intercity traffic | 2021–2025 | region × month | Saudi |
| Population | GASTAT Census 2022 table + GASTAT rate denominators | 2021–2025 | region × year | Saudi |
| Roads, region service | GASTAT road network; ambulance response time and registered vehicles | 2022–2025; 2025 | region × year; region | Saudi |
| AV failures and exposure | California DMV disengagements + fleet mileage | Dec 2020 – Nov 2024 | event; vehicle-month | US |
| AV crashes | NHTSA Standing General Order ADS reports (CA, AZ, TX) | 2021–2025 | crash | US |

The new Saudi variables (traffic, rate denominators, region service) are new sheets of workbooks that were already in
Bronze: no new files were added.

## 3. Gold: `gold.av_readiness_region_month` (13 regions × 60 months = 780 rows)

Saudi weather mix (normal / rain / moist fog / dry haze / dust shares, heat, dew point, day types), monthly traffic,
accidents and rates per 100,000 (same-year population), roads, region service, and the AV-derived measures:

```
env_readiness      = share of hours inside the US AV evidence: dust weight 0 (no US AV data), rain weight 1/1.52, others 1
env_readiness_cons = the same, with Saudi dry haze also weight 0
```

**AV evidence behind it** (stratified, 95 % CI; used only if it comes from crashes, has ≥ 30 events and CI > 1):

| Source | Condition | Events | Crude ratio | Adjusted ratio [95 % CI] | Used |
|---|---|---:|---:|---|---|
| NHTSA crashes | rain | 70 | 1.40 | 1.52 [1.14, 2.00] | yes |
| NHTSA crashes | fog / smoke / haze | 2 | 0.02 | 0.02 [0.006, 0.10] | no — implausible, artefact |
| NHTSA crashes | dust | 0 | — | — | no — uncovered |
| DMV disengagements | rain days | 4 916 | 0.78 | 1.04 [0.95, 1.15] | no |
| DMV disengagements | moist fog days | 12 093 | 1.21 | 0.97 [0.91, 1.04] | no |
| DMV disengagements | dry haze days | 5 954 | 1.65 | 1.13 [1.03, 1.23] | no — take-over signal, reported only |

## 4. What the data says

- **Environment.** Over complete months, environment readiness averages 0.964 (0.952 conservatively): dust is 3.4 % of
  hours and dry haze 1.2 %. The weakest region-seasons are Jazan in summer (dust + dry haze), and Najran, Riyadh, Qassim
  and the Eastern Province in spring (dust). Hail ranks first in summer and autumn, Aseer in winter and spring.
- **Your comparison of good vs bad weather years** (query E8, rates adjusted for the national rate of each year):
  10 of 13 regions look worse in their most obscured year, but that year is 2022 for 12 of the 13 regions. Once the year
  itself is taken out, the association disappears (rank correlation 0.06, p 0.68). Weather → accidents is a **null result**
  with this data, and no model predicts a region it has not seen better than the average. This is why the readiness score
  uses the AV evidence, the region's safety record and its infrastructure, and not a weather → accident model.
- **Readiness score, clusters and sensitivity:** [reports/04_eda_and_models.md](reports/04_eda_and_models.md).

## 5. Explainable AI (XAI): where every result comes from (added 30 Nov, after the review of 29 Nov)

You asked that anyone shown the project can see where each result comes from. Every model in the project is now
explained with SHAP (`python/09_explainability.py`, pipeline step 7b), and every explanation is checked by a second,
independent method. Full report: [reports/07_explainability.md](reports/07_explainability.md); paper figures and tables:
section 8 of the results notebook.

| Model | What it produces | XAI method | Independent check |
|---|---|---|---|
| AV evidence (Mantel–Haenszel, Poisson / NB GLMs) | weather risk ratios, rain weight in Gold | crude vs adjusted decomposition; linear SHAP by term | out-of-time permutation of the hold-out model |
| Readiness score | score per region and season | exact Shapley values (`shap.ExactExplainer`) on its 7 raw inputs | additivity, closed-form Shapley, black-box RandomForest surrogate |
| KMeans clustering | High … Low tiers | permutation importance on KMeans itself | RandomForest surrogate + `TreeExplainer`; decision-tree rules |
| Ridge / RandomForest (weather → accidents) | the null result | `LinearExplainer`, `TreeExplainer` | out-of-fold permutation importance (both CVs) |

**Your question — why does Northern Borders get 68.8?** Average region-season 59.7, + divided roads 4.0, + low death
rate 2.8, + little dust 2.1, + ambulance time 1.8, + road km 1.5, − serious-accident rate 2.8, − rain 0.3 = 68.8
(exact to 1e-13). Over all regions, dust drives the score most (27 % of the total SHAP), then the accident and death
rates (19 % each); rain hardly matters (1 %). The explanations also show that the DMV disengagements are driven by
weekday and month, not weather, and that the weather → accident models only recognise the region (no input helps for an
unseen region).

**Added 5 Dec: how much of the data is Saudi?** (section 0b of the XAI report, `explain_provenance()` in
`python/09_explainability.py`)

| Measure | Value |
|---|---|
| Real vs generated | **100 % real**, 0 generated records |
| Saudi share of all records | **64.2 %** (697,203 of 1,086,572; the rest is US weather and US AV records) |
| Saudi share, every data family counted once | **82.2 %** (accidents, traffic, roads, population, services 100 % Saudi; weather 75.6 %; AV 0 %, no AVs in Saudi) |
| Gold table | 780 of 780 rows are Saudi region-months; 6 of 66 columns carry US AV evidence |
| Readiness score (from the exact SHAP values) | **98.6 %** of what moves the score comes from Saudi measurements; the only US number, the rain risk ratio, accounts for 1.4 % |

Non-Saudi data is used only where Saudi Arabia has none: AV failures and crashes, and the US weather they are compared
with hour by hour. The record count is dominated by hourly weather reports, which is why three measures are given.

## 6. Checks (run of 5 Dec 2026, Python 3.13.18 on a MacBook Air M5, SQL Server 2022 in Docker; versions in [ENVIRONMENT.md](ENVIRONMENT.md))

93 quality checks, all PASS (Bronze 11 · Silver 35 · rollback 1 · Gold 20 · Metadata 11 · Semantic 15). The SQL Gold equals
the independent pandas rebuild on all 780 rows and 66 columns (64 value columns compared column-by-column); the XAI checks
pass (SHAP adds up to every score; the notebook recomputes them and matches the run); the regression cross-check agrees
with the SQL relative risks; all four semantic views reconcile with Gold and Silver; national accident totals equal
GASTAT's published totals; traffic totals equal GASTAT's national row. Defence queries are in `sql/demo/defence_demo.sql`.

## 7. Limitations we will state in the paper

Dust has no US AV evidence (treated as uncovered, not as measured risk); Saudi dry haze is mineral dust, California's is
mostly smoke (hence the conservative variant); DMV reports have no location and NHTSA has month-level dates; crash
exposure is weather time, not AV miles; accidents are annual; GASTAT revised its 2024 rates in the 2025 workbook; Saudi
weather ends on 25 Aug 2025, when NOAA stopped updating the product (ISD); one station per region; association is not causation.
