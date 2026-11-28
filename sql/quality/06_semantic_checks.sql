-- ==============================================================================
-- AV-Ready-Saudi - semantic layer checks (Lab 5: "publish it as a view, then prove it")
--   * every semantic view reads only Gold (or another semantic view)
--   * each view's totals equal the Gold / Silver totals it is built from
--   * the annual values really are constant over the 12 months (so taking them once is correct)
--   * the model input view holds exactly the feature / label columns of metadata.gold_columns
-- Results go to audit.dq_result (layer 'semantic') and are printed.
-- ==============================================================================
USE av_ready_saudi_dw;
GO
SET NOCOUNT ON;
DECLARE @r TABLE (check_name VARCHAR(200), expected NVARCHAR(200), actual NVARCHAR(200), passed BIT);

-- reads only Gold
INSERT @r SELECT 'semantic views reference only gold.av_readiness_region_month or semantic views', '0 other objects',
       CONCAT(COUNT(*), ' other objects'), IIF(COUNT(*) = 0, 1, 0)
FROM sys.sql_expression_dependencies d
JOIN sys.views v ON v.object_id = d.referencing_id AND SCHEMA_NAME(v.schema_id) = 'semantic'
WHERE NOT (ISNULL(d.referenced_schema_name, 'semantic') = 'semantic'
           OR (d.referenced_schema_name = 'gold' AND d.referenced_entity_name = 'av_readiness_region_month'));
INSERT @r SELECT 'semantic layer has 4 views and a metric catalog', '4 views, >= 10 metrics',
       CONCAT((SELECT COUNT(*) FROM sys.views WHERE SCHEMA_NAME(schema_id) = 'semantic'), ' views, ',
              (SELECT COUNT(*) FROM metadata.semantic_metrics), ' metrics'),
       IIF((SELECT COUNT(*) FROM sys.views WHERE SCHEMA_NAME(schema_id) = 'semantic') = 4
           AND (SELECT COUNT(*) FROM metadata.semantic_metrics) >= 10, 1, 0);

-- 1. conditions by region and season
INSERT @r SELECT 'v_conditions_region_season: 13 regions x 4 seasons', '52 rows',
       CONCAT(COUNT(*), ' rows'), IIF(COUNT(*) = 52, 1, 0) FROM semantic.v_conditions_region_season;
INSERT @r SELECT 'v_conditions_region_season: months add up to the complete Gold months', CAST(g.n AS NVARCHAR),
       CAST(s.n AS NVARCHAR), IIF(g.n = s.n, 1, 0)
FROM (SELECT SUM(complete_months) AS n FROM semantic.v_conditions_region_season) s
CROSS JOIN (SELECT COUNT(*) AS n FROM gold.av_readiness_region_month WHERE wx_complete = 1) g;
INSERT @r SELECT 'v_conditions_region_season: mean x months gives back the Gold sum of env_readiness_cons (+-0.01)',
       CAST(CAST(g.x AS DECIMAL(12,4)) AS NVARCHAR), CAST(CAST(s.x AS DECIMAL(12,4)) AS NVARCHAR), IIF(ABS(g.x - s.x) < 0.01, 1, 0)
FROM (SELECT SUM(CAST(env_readiness_cons AS FLOAT) * complete_months) AS x FROM semantic.v_conditions_region_season) s
CROSS JOIN (SELECT SUM(CAST(env_readiness_cons AS FLOAT)) AS x FROM gold.av_readiness_region_month WHERE wx_complete = 1) g;
INSERT @r SELECT 'v_conditions_region_season: the five condition shares sum to 1 (+-0.001)', '0 rows off',
       CONCAT(SUM(IIF(ABS(dust_share + haze_dry_share + fog_moist_share + rain_share + normal_share - 1) > 0.001, 1, 0)), ' rows off'),
       IIF(SUM(IIF(ABS(dust_share + haze_dry_share + fog_moist_share + rain_share + normal_share - 1) > 0.001, 1, 0)) = 0, 1, 0)
FROM semantic.v_conditions_region_season;

-- 2. safety by region and year
INSERT @r SELECT 'Gold annual values are equal on the 12 months of each region-year (so MAX = the value)', '0 region-years differ',
       CONCAT(COUNT(*), ' region-years differ'), IIF(COUNT(*) = 0, 1, 0)
FROM (SELECT region_code, [year] FROM gold.av_readiness_region_month GROUP BY region_code, [year]
      HAVING MIN(acc_year_serious) <> MAX(acc_year_serious) OR MIN(acc_year_deaths) <> MAX(acc_year_deaths)
          OR MIN(population) <> MAX(population) OR MIN(ISNULL(road_km_per_1000_people, -1)) <> MAX(ISNULL(road_km_per_1000_people, -1))
          OR COUNT(*) <> 12) x;
INSERT @r SELECT 'v_safety_region_year: 13 regions x 5 years', '65 rows',
       CONCAT(COUNT(*), ' rows'), IIF(COUNT(*) = 65, 1, 0) FROM semantic.v_safety_region_year;
INSERT @r SELECT 'v_safety_region_year: serious accidents = silver.accidents_region_year', CAST(s.n AS NVARCHAR),
       CAST(v.n AS NVARCHAR), IIF(s.n = v.n, 1, 0)
FROM (SELECT SUM(serious_accidents) AS n FROM semantic.v_safety_region_year) v
CROSS JOIN (SELECT SUM(serious_accidents) AS n FROM silver.accidents_region_year) s;
INSERT @r SELECT 'v_safety_region_year: deaths = silver.accidents_region_year', CAST(s.n AS NVARCHAR),
       CAST(v.n AS NVARCHAR), IIF(s.n = v.n, 1, 0)
FROM (SELECT SUM(deaths) AS n FROM semantic.v_safety_region_year) v
CROSS JOIN (SELECT SUM(deaths) AS n FROM silver.accidents_region_year) s;
INSERT @r SELECT 'summing the annual column over Gold months would count it 12 times (the trap the view removes)',
       CONCAT('12 x ', v.n), CAST(g.n AS NVARCHAR), IIF(g.n = 12 * v.n, 1, 0)
FROM (SELECT SUM(CAST(acc_year_serious AS BIGINT)) AS n FROM gold.av_readiness_region_month) g
CROSS JOIN (SELECT SUM(CAST(serious_accidents AS BIGINT)) AS n FROM semantic.v_safety_region_year) v;

-- 3. national
INSERT @r SELECT 'v_safety_national_year: 5 years, totals = regional totals', CONCAT('5 rows, ', r.n),
       CONCAT(n.rows_n, ' rows, ', n.n), IIF(n.rows_n = 5 AND n.n = r.n, 1, 0)
FROM (SELECT COUNT(*) AS rows_n, SUM(serious_accidents) AS n FROM semantic.v_safety_national_year) n
CROSS JOIN (SELECT SUM(serious_accidents) AS n FROM semantic.v_safety_region_year) r;

-- 4. model input
INSERT @r SELECT 'v_ml_region_month_features: one row per complete Gold month', CAST(g.n AS NVARCHAR),
       CAST(v.n AS NVARCHAR), IIF(g.n = v.n, 1, 0)
FROM (SELECT COUNT(*) AS n FROM semantic.v_ml_region_month_features) v
CROSS JOIN (SELECT COUNT(*) AS n FROM gold.av_readiness_region_month WHERE wx_complete = 1) g;
INSERT @r SELECT 'v_ml_region_month_features: every non-key column is a feature / label in metadata.gold_columns', '0 other columns',
       CONCAT(COUNT(*), ' other columns'), IIF(COUNT(*) = 0, 1, 0)
FROM sys.columns c
LEFT JOIN metadata.gold_columns g ON g.column_name = c.name
WHERE c.object_id = OBJECT_ID('semantic.v_ml_region_month_features')
  AND c.name NOT IN ('region_code', 'month_start', 'year', 'season')
  AND ISNULL(g.ml_role, '') NOT IN ('feature', 'label');
INSERT @r SELECT 'v_ml_region_month_features: no NULL in the environment and safety inputs (road inputs: NULL in 2021 by design)',
       '0 NULL cells', CONCAT(SUM(n), ' NULL cells'), IIF(SUM(n) = 0, 1, 0)
FROM (SELECT COUNT(*) - COUNT(share_dust_hours) + COUNT(*) - COUNT(env_readiness_cons) + COUNT(*) - COUNT(acc_serious_per_100k)
             + COUNT(*) - COUNT(acc_deaths_per_100k) + COUNT(*) - COUNT(response_outside_s) AS n
      FROM semantic.v_ml_region_month_features) x;

INSERT audit.dq_result (layer, check_name, expected, actual, passed)
SELECT 'semantic', check_name, expected, actual, passed FROM @r;
SELECT check_name, expected, actual, IIF(passed = 1, 'PASS', 'FAIL') AS result FROM @r;

-- what the views say (shown at the defence)
SELECT * FROM semantic.v_safety_national_year ORDER BY [year];
SELECT TOP 5 region_code, season, complete_months, dust_share, haze_dry_share, env_readiness_cons
FROM semantic.v_conditions_region_season ORDER BY env_readiness_cons;
SELECT metric, view_name, formula, grain FROM metadata.semantic_metrics ORDER BY view_name, metric;
GO
