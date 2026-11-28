-- ==============================================================================
-- AV-Ready-Saudi - queries to show the warehouse live (DataGrip / VS Code, localhost,1433, av_ready_saudi_dw)
-- Run one block at a time (select the block, then Cmd+Enter). Nothing here changes data.
-- Order follows Dr. Omar's list: bronze, silver, gold, lineage, gold feature description, reports
-- (sources -> gold, semantic layer, joins, rules), EDA, model.
-- ==============================================================================
USE av_ready_saudi_dw;

-- 0. What is on the server: tables / views per schema (gold holds exactly ONE table)
SELECT s.name AS schema_name,
       SUM(CASE WHEN o.type = 'U' THEN 1 ELSE 0 END) AS tables_n,
       SUM(CASE WHEN o.type = 'V' THEN 1 ELSE 0 END) AS views_n,
       SUM(CASE WHEN o.type = 'P' THEN 1 ELSE 0 END) AS procedures_n
FROM sys.schemas s JOIN sys.objects o ON o.schema_id = s.schema_id
WHERE s.name IN ('bronze', 'silver', 'prep', 'gold', 'semantic', 'metadata', 'audit')
GROUP BY s.name ORDER BY CASE s.name WHEN 'bronze' THEN 1 WHEN 'silver' THEN 2 WHEN 'prep' THEN 3 WHEN 'gold' THEN 4
                                   WHEN 'semantic' THEN 5 WHEN 'metadata' THEN 6 ELSE 7 END;

-- 1. BRONZE: raw text + provenance, row counts and load evidence
SELECT TOP 5 source_file, source_row_num, [STATION], [DATE], [TMP], [VIS], [MW1], load_batch_id FROM bronze.noaa_hourly;
SELECT layer, source_name, target_table, rows_loaded, DATEDIFF(MILLISECOND, start_time, end_time) / 1000.0 AS seconds, status
FROM audit.load_log WHERE load_id > (SELECT MAX(load_id) - 17 FROM audit.load_log) ORDER BY load_id;

-- 2. SILVER: typed and cleaned; what was rejected and why
SELECT TOP 5 station_id, obs_local, temp_c, dew_c, vis_m, is_dust, is_haze, is_fog, is_night FROM silver.weather_obs;
SELECT source_table, reason, COUNT(*) AS rows_n FROM silver.reject_log GROUP BY source_table, reason ORDER BY rows_n DESC;

-- 3. GOLD: the one table (grain region x month, 780 rows)
SELECT COUNT(*) AS rows_n, COUNT(DISTINCT region_code) AS regions, COUNT(DISTINCT month_start) AS months
FROM gold.av_readiness_region_month;
SELECT TOP 12 region_code, month_start, season, wx_complete, share_dust_hours, share_haze_dry_hours, env_readiness_cons,
       acc_year_serious, acc_serious_per_100k, intercity_divided_share
FROM gold.av_readiness_region_month WHERE region_code = 'RIY' ORDER BY month_start;

-- 4. LINEAGE
-- 4a. every hop raw -> Bronze -> Silver -> prep -> Gold -> semantic, with the join key (figure: docs/figures/lineage_tables.png)
SELECT step, layer_from, source_object, layer_to, target_object, join_type, join_key, cardinality
FROM metadata.lineage_tables ORDER BY step, edge_id;
-- 4b. every Gold column back to its raw file
SELECT column_order, gold_column, prep_silver_source, bronze_source, raw_source FROM metadata.v_gold_lineage ORDER BY column_order;
-- 4c. the same text is on the Gold table itself (MS_Description, shown by DataGrip / SSMS as the column comment)
SELECT c.name AS column_name, CAST(ep.value AS NVARCHAR(400)) AS description
FROM sys.extended_properties ep JOIN sys.columns c ON c.object_id = ep.major_id AND c.column_id = ep.minor_id
WHERE ep.major_id = OBJECT_ID('gold.av_readiness_region_month') AND ep.name = 'MS_Description' ORDER BY c.column_id;

-- 5. GOLD FEATURE DESCRIPTION (data catalog)
SELECT column_order, column_name, data_type, unit, column_group, ml_role, meaning, rule_text, null_pct
FROM metadata.v_gold_feature_description ORDER BY column_order;

-- 6. NULLs: how many and why
SELECT * FROM metadata.v_null_summary ORDER BY layer, CASE WHEN table_name LIKE N'(%' THEN 1 ELSE 0 END, table_name;
SELECT null_reason, COUNT(*) AS columns_n, MAX(null_count) AS null_rows, SUM(null_count) AS null_cells
FROM metadata.v_gold_null_profile WHERE null_count > 0 GROUP BY null_reason ORDER BY null_cells DESC;
SELECT column_name, null_count, null_pct, null_expected_when, null_status FROM metadata.v_gold_null_profile ORDER BY column_order;

-- 7. SEMANTIC LAYER: each metric defined once, read from Gold only
SELECT metric, view_name, meaning, formula, grain FROM metadata.semantic_metrics ORDER BY view_name, metric;
SELECT * FROM semantic.v_safety_national_year ORDER BY [year];
SELECT TOP 10 * FROM semantic.v_conditions_region_season ORDER BY env_readiness_cons;
-- the trap the view removes: annual accidents summed over months count 12 times
SELECT (SELECT SUM(CAST(acc_year_serious AS BIGINT)) FROM gold.av_readiness_region_month) AS wrong_sum_over_months,
       (SELECT SUM(serious_accidents) FROM semantic.v_safety_region_year) AS right_once_per_year;

-- 8. JOINS AND RULES: the hops into Gold and the condition vocabulary
SELECT source_object, join_type, join_key, cardinality, rule_text FROM metadata.lineage_tables WHERE step = 5 ORDER BY edge_id;
SELECT condition_code, priority, us_av_coverage, rule_text FROM silver.dim_condition ORDER BY ISNULL(priority, 99);
SELECT event_source, condition_code, events, CAST(rr_adjusted AS DECIMAL(6,3)) AS rr, CAST(ci_low AS DECIMAL(6,3)) AS ci_low,
       CAST(ci_high AS DECIMAL(6,3)) AS ci_high, used_in_index, evidence_note
FROM prep.av_relative_risk WHERE factor = 'weather' ORDER BY event_source, condition_code;

-- 9. QUALITY: every check of the last run (93, all PASS)
SELECT layer, COUNT(*) AS checks, SUM(CAST(passed AS INT)) AS passed
FROM audit.dq_result WHERE run_at > DATEADD(HOUR, -24, SYSDATETIME()) AND run_at >= (SELECT MAX(start_time) FROM audit.load_log WHERE target_table = 'bronze.noaa_hourly')
GROUP BY layer;

-- 10. EDA: the 15 queries are in sql/04_analysis.sql (findings: docs/reports/06_sql_eda_findings.md); one example:
SELECT region_code, season, CAST(100 * dust_share AS DECIMAL(5,2)) AS dust_pct, env_readiness_cons
FROM semantic.v_conditions_region_season WHERE season = 'spring' ORDER BY env_readiness_cons;

-- 11. MODEL INPUT: what the readiness score / clustering / supervised models read
SELECT TOP 10 * FROM semantic.v_ml_region_month_features ORDER BY region_code, month_start;
