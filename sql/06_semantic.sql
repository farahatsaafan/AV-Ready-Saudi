-- ==============================================================================
-- Project : AV-Ready-Saudi
-- Script  : 06_semantic.sql  -  semantic layer on top of the ONE Gold table (Lab 5, Unit 4)
--
-- Gold stores the data; the semantic layer says what the numbers mean. Every metric is defined ONCE here and every
-- reader (EDA, dashboards, the readiness model, the paper) uses the same definition, so one question cannot get
-- two answers. Rules of this layer:
--   * the views read ONLY gold.av_readiness_region_month (or another semantic view) - no new data, no cleaning,
--     no merging of sources (checked in sql/quality/06_semantic_checks.sql through sys.sql_expression_dependencies)
--   * every view is proved against Gold / Silver totals in sql/quality/06_semantic_checks.sql
--   * the metric definitions are stored in metadata.semantic_metrics (name, meaning, formula, grain, slice by)
--
-- The two traps the views remove:
--   1. Accident, population, road and service values are ANNUAL values repeated on the 12 months of a year:
--      summing them over months multiplies them by 12. semantic.v_safety_region_year takes them once per region-year.
--   2. Weather is only analysed on complete months (wx_complete = 1, coverage >= 80 %); Sep-Dec 2025 have no data.
-- ==============================================================================
USE av_ready_saudi_dw;
GO
IF SCHEMA_ID('semantic') IS NULL EXEC('CREATE SCHEMA semantic');
GO

-- ------------------------------------------------------------------------------ 1. conditions by region and season
-- Metric definition: the mean of the complete months of the region-season (each month counts once) - the same
-- definition the readiness model uses for its environment pillar.
CREATE OR ALTER VIEW semantic.v_conditions_region_season AS
SELECT region_code,
       MAX(region_name_en)                                                      AS region_name_en,
       season,
       COUNT(*)                                                                 AS complete_months,
       CAST(AVG(CAST(share_dust_hours      AS FLOAT)) AS DECIMAL(7,5))          AS dust_share,
       CAST(AVG(CAST(share_haze_dry_hours  AS FLOAT)) AS DECIMAL(7,5))          AS haze_dry_share,
       CAST(AVG(CAST(share_fog_moist_hours AS FLOAT)) AS DECIMAL(7,5))          AS fog_moist_share,
       CAST(AVG(CAST(share_rain_hours      AS FLOAT)) AS DECIMAL(7,5))          AS rain_share,
       CAST(AVG(CAST(share_normal_hours    AS FLOAT)) AS DECIMAL(7,5))          AS normal_share,
       CAST(AVG(CAST(share_hot45_hours     AS FLOAT)) AS DECIMAL(7,5))          AS hot45_share,
       CAST(AVG(CAST(env_readiness         AS FLOAT)) AS DECIMAL(7,5))          AS env_readiness,
       CAST(AVG(CAST(env_readiness_cons    AS FLOAT)) AS DECIMAL(7,5))          AS env_readiness_cons
FROM gold.av_readiness_region_month
WHERE wx_complete = 1
GROUP BY region_code, season;
GO

-- ------------------------------------------------------------------------------ 2. road safety by region and year
-- Metric definition: annual values are taken ONCE per region-year (MAX of 12 equal values; the checks prove the
-- 12 values are equal). Rates per 100,000 use the same-year population.
CREATE OR ALTER VIEW semantic.v_safety_region_year AS
SELECT region_code,
       MAX(region_name_en)                 AS region_name_en,
       [year],
       MAX(acc_year_serious)               AS serious_accidents,
       MAX(acc_year_deaths)                AS deaths,
       MAX(acc_year_injuries)              AS injuries,
       MAX(population)                     AS population,
       MAX(population_basis)               AS population_basis,
       MAX(acc_serious_per_100k)           AS serious_per_100k,
       MAX(acc_deaths_per_100k)            AS deaths_per_100k,
       MAX(acc_injuries_per_100k)          AS injuries_per_100k,
       MAX(acc_share_outside_cities)       AS share_outside_cities,     -- 2024-2025 only
       MAX(road_km_per_1000_people)        AS road_km_per_1000_people,  -- 2022-2025 only
       MAX(intercity_divided_share)        AS intercity_divided_share,  -- 2022-2025 only
       MAX(response_outside_s)             AS response_outside_s        -- 2025 value
FROM gold.av_readiness_region_month
GROUP BY region_code, [year];
GO

-- ------------------------------------------------------------------------------ 3. national road safety by year
-- Metric definition: national rate = 100,000 x sum of regional counts / sum of regional populations (not the mean
-- of regional rates).
CREATE OR ALTER VIEW semantic.v_safety_national_year AS
SELECT [year],
       SUM(serious_accidents)                                                          AS serious_accidents,
       SUM(deaths)                                                                     AS deaths,
       SUM(injuries)                                                                   AS injuries,
       SUM(CAST(population AS BIGINT))                                                 AS population,
       CAST(100000.0 * SUM(serious_accidents) / SUM(CAST(population AS BIGINT)) AS DECIMAL(9,2)) AS serious_per_100k,
       CAST(100000.0 * SUM(deaths)            / SUM(CAST(population AS BIGINT)) AS DECIMAL(9,2)) AS deaths_per_100k
FROM semantic.v_safety_region_year
GROUP BY [year];
GO

-- ------------------------------------------------------------------------------ 4. the model input (mining feature view)
-- Metric definition: complete weather months only; exactly the columns marked feature / label in
-- metadata.gold_columns (checked). Environment, safety and infrastructure inputs of the readiness score and the
-- clustering / supervised models in python/05_readiness_model.py.
CREATE OR ALTER VIEW semantic.v_ml_region_month_features AS
SELECT region_code, month_start, [year], season,                                              -- keys
       share_dust_hours, share_haze_dry_hours, share_fog_moist_hours, share_rain_hours,        -- environment
       share_hot40_hours, env_readiness, env_readiness_cons,
       acc_year_serious, acc_serious_per_100k, acc_deaths_per_100k,                            -- safety (labels / pillar)
       road_km_per_1000_people, intercity_divided_share, response_outside_s                     -- infrastructure
FROM gold.av_readiness_region_month
WHERE wx_complete = 1;
GO

-- ------------------------------------------------------------------------------ metric catalog (written once)
DROP TABLE IF EXISTS metadata.semantic_metrics;
CREATE TABLE metadata.semantic_metrics (
    metric       VARCHAR(40)    NOT NULL PRIMARY KEY,
    view_name    SYSNAME        NOT NULL,
    meaning      NVARCHAR(300)  NOT NULL,
    formula      NVARCHAR(400)  NOT NULL,
    grain        NVARCHAR(60)   NOT NULL,
    slice_by     NVARCHAR(100)  NOT NULL
);
INSERT metadata.semantic_metrics VALUES
('dust_share', 'semantic.v_conditions_region_season', N'share of observed hours with dust or sand',
 N'AVG(share_dust_hours) over complete months', N'region x season', N'region, season'),
('haze_dry_share', 'semantic.v_conditions_region_season', N'share of observed hours with dry haze (obscured, no dust, dry air)',
 N'AVG(share_haze_dry_hours) over complete months', N'region x season', N'region, season'),
('fog_moist_share', 'semantic.v_conditions_region_season', N'share of observed hours with moist fog',
 N'AVG(share_fog_moist_hours) over complete months', N'region x season', N'region, season'),
('rain_share', 'semantic.v_conditions_region_season', N'share of observed hours with rain (not obscured)',
 N'AVG(share_rain_hours) over complete months', N'region x season', N'region, season'),
('hot45_share', 'semantic.v_conditions_region_season', N'share of observed hours with a report >= 45 degC',
 N'AVG(share_hot45_hours) over complete months', N'region x season', N'region, season'),
('env_readiness', 'semantic.v_conditions_region_season', N'share of time inside the US AV evidence envelope (dust 0, rain 1/RR)',
 N'AVG(env_readiness) over complete months', N'region x season', N'region, season'),
('env_readiness_cons', 'semantic.v_conditions_region_season', N'env_readiness with dry haze also outside the envelope (environment pillar)',
 N'AVG(env_readiness_cons) over complete months', N'region x season', N'region, season'),
('serious_accidents', 'semantic.v_safety_region_year', N'serious road accidents in the year (GASTAT)',
 N'MAX(acc_year_serious) per region-year (annual value, never summed over months)', N'region x year', N'region, year'),
('deaths', 'semantic.v_safety_region_year', N'road deaths in the year (GASTAT)',
 N'MAX(acc_year_deaths) per region-year', N'region x year', N'region, year'),
('serious_per_100k', 'semantic.v_safety_region_year', N'serious accidents per 100,000 people',
 N'100,000 x serious accidents / same-year population', N'region x year', N'region, year'),
('deaths_per_100k', 'semantic.v_safety_region_year', N'road deaths per 100,000 people',
 N'100,000 x deaths / same-year population', N'region x year', N'region, year'),
('national_serious_per_100k', 'semantic.v_safety_national_year', N'national serious accidents per 100,000 people',
 N'100,000 x SUM(regional serious) / SUM(regional population)', N'year', N'year'),
('national_deaths_per_100k', 'semantic.v_safety_national_year', N'national road deaths per 100,000 people',
 N'100,000 x SUM(regional deaths) / SUM(regional population)', N'year', N'year'),
('ml_feature_rows', 'semantic.v_ml_region_month_features', N'region-months the models may use',
 N'Gold rows WHERE wx_complete = 1', N'region x month', N'region, month, season, year');
GO

PRINT 'semantic layer ready: 4 views + metadata.semantic_metrics.';
GO
