-- ==============================================================================
-- Project : AV-Ready-Saudi
-- Script  : 05_metadata.sql  -  data catalog, lineage and column profile (runs after gold.load_gold)
--
-- Schema metadata (describes the warehouse; holds no analytical data, so schema gold keeps exactly ONE table):
--   metadata.gold_columns     one row per Gold column: meaning, unit, ML role, rule, and its lineage
--                             (prep / Silver -> Bronze -> raw file), plus the documented rule for any NULL
--   metadata.lineage_tables   table-level lineage: every hop raw -> Bronze -> Silver -> prep -> Gold -> semantic,
--                             with the procedure, join type, join key, cardinality and rule of the hop
--   metadata.column_profile   profile of every column of every table in bronze / silver / prep / gold:
--                             rows, NULLs, % NULL, blanks, distinct values, min, max
--   metadata.profile_columns         procedure that fills metadata.column_profile
--   metadata.apply_gold_descriptions procedure that writes each column's meaning + lineage onto the Gold table
--                                    itself (extended property MS_Description, visible in SSMS / VS Code / DataGrip)
--   views: v_gold_feature_description, v_gold_lineage, v_gold_null_profile, v_null_summary
--
-- Lecture 4 / Lab 5: data catalog (column, meaning, source, rule) + lineage (where each Gold object comes from).
-- ==============================================================================
USE av_ready_saudi_dw;
GO
IF SCHEMA_ID('metadata') IS NULL EXEC('CREATE SCHEMA metadata');
GO

DROP VIEW  IF EXISTS metadata.v_gold_feature_description;
DROP VIEW  IF EXISTS metadata.v_gold_lineage;
DROP VIEW  IF EXISTS metadata.v_gold_null_profile;
DROP VIEW  IF EXISTS metadata.v_null_summary;
DROP TABLE IF EXISTS metadata.gold_columns;
DROP TABLE IF EXISTS metadata.lineage_tables;
DROP TABLE IF EXISTS metadata.column_profile;
GO

CREATE TABLE metadata.gold_columns (
    column_order        INT            NOT NULL UNIQUE,
    column_name         SYSNAME        NOT NULL PRIMARY KEY,
    column_group        VARCHAR(20)    NOT NULL,  -- keys / calendar / weather / traffic / accidents / population / roads / service / av_evidence / lineage
    ml_role             VARCHAR(10)    NOT NULL,  -- key / context / filter / quality / feature / label / lineage
    unit                NVARCHAR(40)   NULL,
    meaning             NVARCHAR(400)  NOT NULL,
    rule_text           NVARCHAR(800)  NOT NULL,  -- how the value is produced
    prep_silver_source  NVARCHAR(400)  NOT NULL,  -- lineage, step 1 back from Gold
    bronze_source       NVARCHAR(200)  NOT NULL,  -- lineage, Bronze table(s)
    raw_source          NVARCHAR(900)  NOT NULL,  -- lineage, raw file(s) / sheet(s)
    null_expected_when  NVARCHAR(200)  NULL,      -- SQL condition on the Gold row; NULL = the column must never be NULL
    null_reason         NVARCHAR(400)  NULL,
    CONSTRAINT ck_gold_columns_role CHECK (ml_role IN ('key','context','filter','quality','feature','label','lineage')),
    CONSTRAINT ck_gold_columns_null CHECK ((null_expected_when IS NULL AND null_reason IS NULL)
                                        OR (null_expected_when IS NOT NULL AND null_reason IS NOT NULL))
);

CREATE TABLE metadata.lineage_tables (
    edge_id        INT            NOT NULL PRIMARY KEY,
    step           TINYINT        NOT NULL,   -- 1 raw->bronze, 2 reference, 3 bronze->silver, 4 -> prep, 5 -> gold, 6 gold -> semantic
    layer_from     VARCHAR(10)    NOT NULL,
    source_object  NVARCHAR(200)  NOT NULL,
    layer_to       VARCHAR(10)    NOT NULL,
    target_object  NVARCHAR(200)  NOT NULL,
    via            NVARCHAR(300)  NOT NULL,   -- script / procedure that performs the hop
    join_type      NVARCHAR(100)  NOT NULL,
    join_key       NVARCHAR(200)  NOT NULL,
    cardinality    NVARCHAR(100)  NOT NULL,
    rule_text      NVARCHAR(600)  NOT NULL
);

CREATE TABLE metadata.column_profile (
    profiled_at     DATETIME2      NOT NULL DEFAULT SYSDATETIME(),
    layer           VARCHAR(10)    NOT NULL,
    table_name      SYSNAME        NOT NULL,
    column_id       INT            NOT NULL,
    column_name     SYSNAME        NOT NULL,
    data_type       VARCHAR(40)    NOT NULL,
    row_count       BIGINT         NOT NULL,
    null_count      BIGINT         NOT NULL,
    null_pct        AS CAST(CASE WHEN row_count = 0 THEN 0 ELSE 100.0 * null_count / row_count END AS DECIMAL(6,2)),
    blank_count     BIGINT         NULL,      -- text columns only: '' or spaces
    distinct_count  BIGINT         NULL,
    min_value       NVARCHAR(200)  NULL,
    max_value       NVARCHAR(200)  NULL,
    PRIMARY KEY (layer, table_name, column_id)
);
GO

-- ------------------------------------------------------------------------------ catalog + column lineage of Gold
INSERT metadata.gold_columns (column_order, column_name, column_group, ml_role, unit, meaning, rule_text,
       prep_silver_source, bronze_source, raw_source, null_expected_when, null_reason) VALUES
(1, N'region_code', 'keys', 'key', NULL, N'Saudi administrative region code (3 letters)', N'13 administrative regions of the GASTAT tables; part of the primary key (region_code, month_start)', N'silver.dim_region', N'- (reference data)', N'reference list in sql/02_silver.sql (GASTAT region names)', NULL, NULL),
(2, N'region_name_en', 'keys', 'context', NULL, N'region name, English', N'copied from silver.dim_region', N'silver.dim_region', N'- (reference data)', N'reference list in sql/02_silver.sql', NULL, NULL),
(3, N'region_name_ar', 'keys', 'context', NULL, N'region name, Arabic', N'copied from silver.dim_region', N'silver.dim_region', N'- (reference data)', N'reference list in sql/02_silver.sql', NULL, NULL),
(4, N'weather_station_id', 'keys', 'context', NULL, N'NOAA station that represents the region', N'the one NOAA station that represents the region (silver.dim_station, FK)', N'silver.dim_station', N'- (reference data)', N'station list in sql/02_silver.sql (NOAA ISD station ids)', NULL, NULL),
(5, N'year', 'calendar', 'key', NULL, N'calendar year', N'calendar generated in gold.load_gold: years 2021-2025', N'gold.load_gold (calendar CROSS JOIN)', N'-', N'-', NULL, NULL),
(6, N'month', 'calendar', 'key', NULL, N'calendar month', N'calendar generated in gold.load_gold: months 1-12', N'gold.load_gold (calendar CROSS JOIN)', N'-', N'-', NULL, NULL),
(7, N'month_start', 'calendar', 'key', NULL, N'first day of the month', N'DATEFROMPARTS(year, month, 1); part of the primary key', N'gold.load_gold (calendar CROSS JOIN)', N'-', N'-', NULL, NULL),
(8, N'season', 'calendar', 'context', NULL, N'winter (DJF) / spring / summer / autumn', N'Dec-Feb winter, Mar-May spring, Jun-Aug summer, Sep-Nov autumn', N'gold.load_gold (CASE on month)', N'-', N'-', NULL, NULL),
(9, N'wx_hours_observed', 'weather', 'quality', N'hours', N'hours of the month with weather data', N'count of local clock hours of the month with at least one station report', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(10, N'wx_hours_in_month', 'weather', 'quality', N'hours', N'hours in the month', N'days in month x 24 (DAY(EOMONTH(month_start)) * 24)', N'gold.load_gold (calendar)', N'-', N'-', NULL, NULL),
(11, N'wx_coverage_pct', 'weather', 'quality', N'%', N'observed / total hours %', N'100 x wx_hours_observed / wx_hours_in_month', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(12, N'wx_complete', 'weather', 'filter', N'0/1', N'1 = weather present and coverage >= 80 % (filter for every weather analysis)', N'1 when weather exists and wx_coverage_pct >= 80; every weather analysis and the ML use only wx_complete = 1', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', NULL, NULL),
(13, N'temp_mean_c', 'weather', 'context', N'degC', N'mean of hourly temperatures degC', N'mean of the hourly mean temperatures (TMP parsed in Silver, quality codes 2/3/6/7 dropped)', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(14, N'temp_max_c', 'weather', 'context', N'degC', N'max temperature degC', N'highest report temperature of the month', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(15, N'wind_max_ms', 'weather', 'context', N'm/s', N'max wind m/s', N'highest wind speed of the month (WND parsed in Silver)', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(16, N'mean_dew_spread_c', 'weather', 'context', N'degC', N'mean temperature - dew point of the month (small = moist)', N'mean over hours of (temperature - dew point); small = moist air (DEW parsed in Silver)', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(17, N'share_normal_hours', 'weather', 'context', N'share 0-1', N'share of hours with bucket normal (the five v2 shares sum to 1)', N'hours whose v2 bucket is normal / wx_hours_observed. Hour bucket priority dust > haze_dry > fog_moist > rain > normal (silver.dim_condition); the five shares sum to 1', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(18, N'share_rain_hours', 'weather', 'feature', N'share 0-1', N'share of hours with bucket rain (precipitation and not obscured)', N'hours whose v2 bucket is rain / wx_hours_observed. Hour bucket priority dust > haze_dry > fog_moist > rain > normal (silver.dim_condition); the five shares sum to 1', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(19, N'share_fog_moist_hours', 'weather', 'feature', N'share 0-1', N'share of hours with bucket fog_moist (obscured, no dust, fog code or spread <= 2.5 degC)', N'hours whose v2 bucket is fog_moist / wx_hours_observed. Hour bucket priority dust > haze_dry > fog_moist > rain > normal (silver.dim_condition); the five shares sum to 1', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(20, N'share_haze_dry_hours', 'weather', 'feature', N'share 0-1', N'share of hours with bucket haze_dry (obscured, no dust, dry air)', N'hours whose v2 bucket is haze_dry / wx_hours_observed. Hour bucket priority dust > haze_dry > fog_moist > rain > normal (silver.dim_condition); the five shares sum to 1', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(21, N'share_dust_hours', 'weather', 'feature', N'share 0-1', N'share of hours with dust or sand reported', N'hours whose v2 bucket is dust / wx_hours_observed. Hour bucket priority dust > haze_dry > fog_moist > rain > normal (silver.dim_condition); the five shares sum to 1', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(22, N'share_haze_hours', 'weather', 'context', N'share 0-1', N'share of hours with haze/smoke', N'hours with the raw flag (haze/smoke code (MW 04-05, AW 04-05, AU1 FU/HZ)) / wx_hours_observed', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(23, N'share_fog_hours', 'weather', 'context', N'share 0-1', N'share of hours with fog', N'hours with the raw flag (fog code (MW 40-49, AW 30-35, AU1 FG)) / wx_hours_observed', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(24, N'share_low_vis_hours', 'weather', 'context', N'share 0-1', N'share of hours with visibility < 5 km', N'hours with the raw flag (visibility < 5,000 m) / wx_hours_observed', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(25, N'share_night_hours', 'weather', 'context', N'share 0-1', N'share of night hours', N'hours with the raw flag (solar elevation < -0.833 deg (silver.tvf_solar_elevation)) / wx_hours_observed', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(26, N'share_hot40_hours', 'weather', 'feature', N'share 0-1', N'share of hours with a report >= 40 degC', N'hours with the raw flag (a report >= 40 degC) / wx_hours_observed', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(27, N'share_hot45_hours', 'weather', 'context', N'share 0-1', N'share of hours with a report >= 45 degC', N'hours with the raw flag (a report >= 45 degC) / wx_hours_observed', N'silver.weather_obs -> prep.weather_station_hour -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(28, N'days_observed', 'weather', 'quality', N'days', N'days with data', N'days of the month with at least one observed hour', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(29, N'dust_days', 'weather', 'context', N'days', N'days with any dust hour', N'days with at least one dust hour', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(30, N'dust_type_days', 'weather', 'context', N'days', N'days of day type dust', N'days whose day type is dust. silver.fn_day_type: dust + haze_dry + fog_moist hours >= 3 -> the largest of the three; else rain if >= 1 rain hour; else normal', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(31, N'haze_dry_days', 'weather', 'context', N'days', N'days of day type haze_dry', N'days whose day type is haze_dry. silver.fn_day_type: dust + haze_dry + fog_moist hours >= 3 -> the largest of the three; else rain if >= 1 rain hour; else normal', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(32, N'fog_moist_days', 'weather', 'context', N'days', N'days of day type fog_moist', N'days whose day type is fog_moist. silver.fn_day_type: dust + haze_dry + fog_moist hours >= 3 -> the largest of the three; else rain if >= 1 rain hour; else normal', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(33, N'rain_days', 'weather', 'context', N'days', N'days of day type rain', N'days whose day type is rain. silver.fn_day_type: dust + haze_dry + fog_moist hours >= 3 -> the largest of the three; else rain if >= 1 rain hour; else normal', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(34, N'normal_days', 'weather', 'context', N'days', N'days of day type normal', N'days whose day type is normal. silver.fn_day_type: dust + haze_dry + fog_moist hours >= 3 -> the largest of the three; else rain if >= 1 rain hour; else normal', N'silver.weather_obs -> prep.weather_station_hour -> prep.weather_station_day (silver.fn_day_type) -> prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(35, N'traffic_adt_per_point', 'traffic', 'context', N'vehicles/day', N'average daily intercity vehicles per count point (definition in traffic_definition)', N'average daily intercity vehicles per count point; 2021-2022 published as average per point, 2023-2025 = month total / count points / days in month', N'silver.traffic_region_month (via silver.gastat_traffic_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2022 workbook sheet 14 (2021-2022), 2023 sheet 29, 2024 sheet 3-5, 2025 sheet 3-3-1', NULL, NULL),
(36, N'traffic_definition', 'traffic', 'context', NULL, N'avg_daily_per_count_point (2021-2022) / total_div_points_days (2023-2025)', N'which GASTAT definition the value follows (avg_daily_per_count_point / total_div_points_days)', N'silver.traffic_region_month', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2022 workbook sheet 14 (2021-2022), 2023 sheet 29, 2024 sheet 3-5, 2025 sheet 3-3-1', NULL, NULL),
(37, N'traffic_month_index', 'traffic', 'context', N'ratio', N'month / mean of the region''s 12 months of that year (comparable across years)', N'month value / mean of the region''s 12 months of the same year (comparable across the two definitions)', N'silver.traffic_region_month', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2022 workbook sheet 14 (2021-2022), 2023 sheet 29, 2024 sheet 3-5, 2025 sheet 3-3-1', NULL, NULL),
(38, N'acc_year_serious', 'accidents', 'label', N'accidents/year', N'serious accidents in the region in that year (GASTAT)', N'annual serious accidents of the region, repeated on the 12 months of the year (aggregate with MAX per region-year, never SUM over months)', N'silver.accidents_region_year (via silver.gastat_sheet_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: deaths + injuries / serious = 2022 workbook sheets 17 / 20 (years 2021-2022), 2023 sheets 34 / 37, 2024 sheets 5-1 / 5-5, 2025 sheets 5-1-1 / 5-6-1 (2025 serious = within + outside cities)', NULL, NULL),
(39, N'acc_year_deaths', 'accidents', 'context', N'deaths/year', N'deaths in the region in that year', N'annual road deaths of the region (annual value repeated on 12 months)', N'silver.accidents_region_year (via silver.gastat_sheet_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: deaths + injuries / serious = 2022 workbook sheets 17 / 20 (years 2021-2022), 2023 sheets 34 / 37, 2024 sheets 5-1 / 5-5, 2025 sheets 5-1-1 / 5-6-1 (2025 serious = within + outside cities)', NULL, NULL),
(40, N'acc_year_injuries', 'accidents', 'context', N'injuries/year', N'injuries in the region in that year', N'annual road injuries of the region (annual value repeated on 12 months)', N'silver.accidents_region_year (via silver.gastat_sheet_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: deaths + injuries / serious = 2022 workbook sheets 17 / 20 (years 2021-2022), 2023 sheets 34 / 37, 2024 sheets 5-1 / 5-5, 2025 sheets 5-1-1 / 5-6-1 (2025 serious = within + outside cities)', NULL, NULL),
(41, N'acc_year_serious_within_cities', 'accidents', 'context', N'accidents/year', N'serious accidents within cities (2024-2025)', N'annual serious accidents inside cities', N'silver.accidents_region_year (via silver.gastat_sheet_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2024 sheet 5-5, 2025 sheet 5-6-1', N'[year] <= 2023', N'GASTAT publishes the within / outside-city split only in the 2024 and 2025 workbooks (13 regions x 36 months of 2021-2023 = 468 rows)'),
(42, N'acc_year_serious_outside_cities', 'accidents', 'context', N'accidents/year', N'serious accidents outside cities (2024-2025)', N'annual serious accidents outside cities', N'silver.accidents_region_year (via silver.gastat_sheet_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2024 sheet 5-5, 2025 sheet 5-6-1', N'[year] <= 2023', N'GASTAT publishes the within / outside-city split only in the 2024 and 2025 workbooks (13 regions x 36 months of 2021-2023 = 468 rows)'),
(43, N'acc_share_outside_cities', 'accidents', 'context', N'share 0-1', N'outside / (within + outside)', N'outside / (within + outside)', N'silver.accidents_region_year (via silver.gastat_sheet_map, silver.region_alias)', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2024 sheet 5-5, 2025 sheet 5-6-1', N'[year] <= 2023', N'GASTAT publishes the within / outside-city split only in the 2024 and 2025 workbooks (13 regions x 36 months of 2021-2023 = 468 rows)'),
(44, N'population', 'population', 'context', N'people', N'population of the same year: census table (2021-2022) / GASTAT''s own denominator recovered from its published rate (2023-2025)', N'same-year population: census table for 2021-2022; for 2023-2025 GASTAT''s own denominator = count x 100,000 / published rate', N'silver.population_region_year', N'bronze.gastat_population, bronze.gastat_cells', N'Data/raw/gastat_population/GASTAT_Census2022_Population_2010_2022_by_Region_Nationality_Gender.csv (2021-2022); Data/raw/gastat/GASTAT_*_tables.xlsx: published rate sheets 2023 sheet 35 (deaths per 100k), 2024 sheet 5-4 and 2025 sheet 5-7 (serious per 100k)', NULL, NULL),
(45, N'population_basis', 'population', 'context', NULL, N'census_2022_table (2021-2022) / gastat_rate_implied (2023-2025)', N'census_2022_table (2021-2022) / gastat_rate_implied (2023-2025)', N'silver.population_region_year', N'bronze.gastat_population, bronze.gastat_cells', N'Data/raw/gastat_population/GASTAT_Census2022_Population_2010_2022_by_Region_Nationality_Gender.csv (2021-2022); Data/raw/gastat/GASTAT_*_tables.xlsx: published rate sheets 2023 sheet 35 (deaths per 100k), 2024 sheet 5-4 and 2025 sheet 5-7 (serious per 100k)', NULL, NULL),
(46, N'acc_serious_per_100k', 'accidents', 'label', N'per 100,000 people', N'acc_year_serious / population x 100,000', N'100,000 x acc_year_serious / population (same region, same year)', N'silver.accidents_region_year + silver.population_region_year', N'bronze.gastat_cells, bronze.gastat_population', N'Data/raw/gastat/GASTAT_*_tables.xlsx: deaths + injuries / serious = 2022 workbook sheets 17 / 20 (years 2021-2022), 2023 sheets 34 / 37, 2024 sheets 5-1 / 5-5, 2025 sheets 5-1-1 / 5-6-1 (2025 serious = within + outside cities); Data/raw/gastat_population/GASTAT_Census2022_Population_2010_2022_by_Region_Nationality_Gender.csv (2021-2022); Data/raw/gastat/GASTAT_*_tables.xlsx: published rate sheets 2023 sheet 35 (deaths per 100k), 2024 sheet 5-4 and 2025 sheet 5-7 (serious per 100k)', NULL, NULL),
(47, N'acc_deaths_per_100k', 'accidents', 'feature', N'per 100,000 people', N'acc_year_deaths / population * 100000', N'100,000 x acc_year_deaths / population (same region, same year)', N'silver.accidents_region_year + silver.population_region_year', N'bronze.gastat_cells, bronze.gastat_population', N'Data/raw/gastat/GASTAT_*_tables.xlsx: deaths + injuries / serious = 2022 workbook sheets 17 / 20 (years 2021-2022), 2023 sheets 34 / 37, 2024 sheets 5-1 / 5-5, 2025 sheets 5-1-1 / 5-6-1 (2025 serious = within + outside cities); Data/raw/gastat_population/GASTAT_Census2022_Population_2010_2022_by_Region_Nationality_Gender.csv (2021-2022); Data/raw/gastat/GASTAT_*_tables.xlsx: published rate sheets 2023 sheet 35 (deaths per 100k), 2024 sheet 5-4 and 2025 sheet 5-7 (serious per 100k)', NULL, NULL),
(48, N'acc_injuries_per_100k', 'accidents', 'context', N'per 100,000 people', N'acc_year_injuries / population * 100000', N'100,000 x acc_year_injuries / population (same region, same year)', N'silver.accidents_region_year + silver.population_region_year', N'bronze.gastat_cells, bronze.gastat_population', N'Data/raw/gastat/GASTAT_*_tables.xlsx: deaths + injuries / serious = 2022 workbook sheets 17 / 20 (years 2021-2022), 2023 sheets 34 / 37, 2024 sheets 5-1 / 5-5, 2025 sheets 5-1-1 / 5-6-1 (2025 serious = within + outside cities); Data/raw/gastat_population/GASTAT_Census2022_Population_2010_2022_by_Region_Nationality_Gender.csv (2021-2022); Data/raw/gastat/GASTAT_*_tables.xlsx: published rate sheets 2023 sheet 35 (deaths per 100k), 2024 sheet 5-4 and 2025 sheet 5-7 (serious per 100k)', NULL, NULL),
(49, N'road_km_per_1000_people', 'roads', 'feature', N'km per 1,000 people', N'whole network / population', N'whole road network length / population (as published)', N'silver.roads_region_year', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: density / intercity lengths = 2022 workbook sheets 12 / 7, 2023 sheets 20 / 15, 2024 sheets 7-5 / 7-2, 2025 sheets 7-2 / 7-1-2', N'[year] = 2021', N'the GASTAT road-network tables start with the 2022 workbook: no 2021 values are published (13 regions x 12 months = 156 rows)'),
(50, N'road_km_per_km2', 'roads', 'context', N'km per km2', N'whole network / area', N'whole road network length / area (as published)', N'silver.roads_region_year', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: density / intercity lengths = 2022 workbook sheets 12 / 7, 2023 sheets 20 / 15, 2024 sheets 7-5 / 7-2, 2025 sheets 7-2 / 7-1-2', N'[year] = 2021', N'the GASTAT road-network tables start with the 2022 workbook: no 2021 values are published (13 regions x 12 months = 156 rows)'),
(51, N'intercity_road_km', 'roads', 'context', N'km', N'total intercity road length of the region in the year (km; NULL for 2021)', N'total intercity road length of the region', N'silver.roads_region_year', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: density / intercity lengths = 2022 workbook sheets 12 / 7, 2023 sheets 20 / 15, 2024 sheets 7-5 / 7-2, 2025 sheets 7-2 / 7-1-2', N'[year] = 2021', N'the GASTAT road-network tables start with the 2022 workbook: no 2021 values are published (13 regions x 12 months = 156 rows)'),
(52, N'intercity_divided_share', 'roads', 'feature', N'share 0-1', N'(highway + dual carriageway) / intercity total', N'(highway + dual carriageway) / intercity total', N'silver.roads_region_year', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: density / intercity lengths = 2022 workbook sheets 12 / 7, 2023 sheets 20 / 15, 2024 sheets 7-5 / 7-2, 2025 sheets 7-2 / 7-1-2', N'[year] = 2021', N'the GASTAT road-network tables start with the 2022 workbook: no 2021 values are published (13 regions x 12 months = 156 rows)'),
(53, N'response_within_s', 'service', 'context', N'seconds', N'ambulance response time within cities, seconds (GASTAT 2025; same on every row of the region)', N'ambulance response time inside cities, 2025 value on every row of the region', N'silver.region_service_2025', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2025 workbook sheets 5-11 (response time) and 4-1-2 (registered vehicles)', NULL, NULL),
(54, N'response_outside_s', 'service', 'feature', N'seconds', N'ambulance response time outside cities, seconds (GASTAT 2025)', N'ambulance response time outside cities, 2025 value on every row of the region', N'silver.region_service_2025', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2025 workbook sheets 5-11 (response time) and 4-1-2 (registered vehicles)', NULL, NULL),
(55, N'registered_vehicles_2025', 'service', 'context', N'vehicles', N'vehicles registered in the region (GASTAT 2025)', N'vehicles registered in the region in 2025', N'silver.region_service_2025', N'bronze.gastat_cells', N'Data/raw/gastat/GASTAT_*_tables.xlsx: 2025 workbook sheets 5-11 (response time) and 4-1-2 (registered vehicles)', NULL, NULL),
(56, N'av_uncovered_share', 'av_evidence', 'context', N'share 0-1', N'share of hours without any US AV evidence (dust)', N'dust hours / hours observed: time spent in a condition with no US AV evidence', N'prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(57, N'av_uncovered_share_cons', 'av_evidence', 'context', N'share 0-1', N'conservative uncovered share: dust + dry haze', N'(dust + haze_dry hours) / hours observed (conservative: Saudi dry haze is mineral dust)', N'prep.saudi_region_month', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(58, N'av_crash_multiplier', 'av_evidence', 'context', N'ratio', N'1 + sum over used conditions of share x (RR - 1); today rain only (NHTSA RR)', N'1 + sum over used conditions of share x (RR - 1); today only rain passes the evidence rule (NHTSA, >= 30 crashes, CI low > 1)', N'prep.saudi_region_month (Saudi hours) + prep.av_relative_risk (NHTSA rows used by the evidence rule) <- silver.nhtsa_crash + US station-hours of prep.weather_station_hour', N'bronze.noaa_hourly (Saudi + US stations), bronze.nhtsa_sgo_ads', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations); Data/raw/noaa_global_hourly/ US stations (LAX, SFO, PHX, AUS); Data/raw/nhtsa_sgo/NHTSA_SGO_ADS_*.csv', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(59, N'env_readiness', 'av_evidence', 'feature', N'share 0-1', N'share of hours inside the US AV evidence envelope: sum share x weight, dust 0, rain 1/RR_rain, other covered conditions 1', N'(normal + rain / RR_rain + fog_moist / RR_fog + haze_dry / RR_haze) hours / hours observed; dust weight 0; computed from hour counts', N'prep.saudi_region_month (Saudi hours) + prep.av_relative_risk (NHTSA rows used by the evidence rule) <- silver.nhtsa_crash + US station-hours of prep.weather_station_hour', N'bronze.noaa_hourly (Saudi + US stations), bronze.nhtsa_sgo_ads', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations); Data/raw/noaa_global_hourly/ US stations (LAX, SFO, PHX, AUS); Data/raw/nhtsa_sgo/NHTSA_SGO_ADS_*.csv', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(60, N'env_readiness_cons', 'av_evidence', 'feature', N'share 0-1', N'env_readiness with dry haze weight 0 (Saudi dry haze is mineral dust; California''s is mostly smoke)', N'env_readiness with dry haze weight 0 (environment pillar of the readiness score)', N'prep.saudi_region_month (Saudi hours) + prep.av_relative_risk (NHTSA rows used by the evidence rule) <- silver.nhtsa_crash + US station-hours of prep.weather_station_hour', N'bronze.noaa_hourly (Saudi + US stations), bronze.nhtsa_sgo_ads', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations); Data/raw/noaa_global_hourly/ US stations (LAX, SFO, PHX, AUS); Data/raw/nhtsa_sgo/NHTSA_SGO_ADS_*.csv', N'month_start >= ''2025-09-01''', N'NOAA stopped updating ISD after 24 Aug 2025: no station reports for Sep-Dec 2025 (13 regions x 4 months = 52 rows)'),
(61, N'src_weather', 'lineage', 'lineage', NULL, N'weather lineage', N'text ''NOAA NCEI Global Hourly station '' + station id', N'silver.dim_station', N'bronze.noaa_hourly', N'Data/raw/noaa_global_hourly/<station>__SA_<region>_<name>.csv (NOAA NCEI Global Hourly / ISD, 13 Saudi stations)', NULL, NULL),
(62, N'src_accidents', 'lineage', 'lineage', NULL, N'accident lineage (workbooks)', N'workbooks the accident values came from (silver.accidents_region_year.source_files)', N'silver.accidents_region_year', N'bronze.gastat_cells (source_file)', N'Data/raw/gastat/GASTAT_*_tables.xlsx', NULL, NULL),
(63, N'src_traffic', 'lineage', 'lineage', NULL, N'GASTAT workbook and sheet of the traffic value', N'workbook and sheet of the traffic value', N'silver.traffic_region_month (source_file, source_sheet)', N'bronze.gastat_cells (source_file, sheet_name)', N'Data/raw/gastat/GASTAT_*_tables.xlsx', NULL, NULL),
(64, N'src_av', 'lineage', 'lineage', NULL, N'which AV evidence produced the av_* columns (prep.av_relative_risk v2: NHTSA state-month MH; DMV month x weekday MH)', N'which AV evidence produced the av_* and env_* columns', N'prep.av_relative_risk', N'bronze.noaa_hourly (Saudi + US stations), bronze.nhtsa_sgo_ads, bronze.dmv_disengagements, bronze.dmv_mileage', N'Data/raw/nhtsa_sgo/, Data/raw/ca_dmv_disengagements/, Data/raw/ca_dmv_mileage/', NULL, NULL),
(65, N'gold_batch_id', 'lineage', 'lineage', NULL, N'Gold load batch', N'NEWID() of the gold.load_gold run; same id in audit.load_log', N'gold.load_gold', N'-', N'-', NULL, NULL),
(66, N'gold_loaded_at', 'lineage', 'lineage', NULL, N'time Gold was loaded', N'SYSDATETIME() default when the row was loaded', N'gold.load_gold', N'-', N'-', NULL, NULL);
GO

-- ------------------------------------------------------------------------------ table-level lineage (every hop)
INSERT metadata.lineage_tables (edge_id, step, layer_from, source_object, layer_to, target_object, via,
       join_type, join_key, cardinality, rule_text) VALUES
(1, 1, 'raw', N'Data/raw/noaa_global_hourly/*.csv (90 files: 13 Saudi + 4 US stations x years)', 'bronze', N'bronze.noaa_hourly', N'python/00_land_raw.py -> Data/landing/*.tsv -> bronze.load_bronze (BULK INSERT through bronze.v_*_load)', N'-', N'-', N'file : rows', N'format only: no cleaning, no dropped columns; source_file + source_row_num + load_batch_id added for traceability; one row per weather report; all 26 source fields kept as text'),
(2, 1, 'raw', N'Data/raw/gastat/*.xlsx (4 workbooks)', 'bronze', N'bronze.gastat_cells', N'python/00_land_raw.py -> Data/landing/*.tsv -> bronze.load_bronze (BULK INSERT through bronze.v_*_load)', N'-', N'-', N'file : rows', N'format only: no cleaning, no dropped columns; source_file + source_row_num + load_batch_id added for traceability; one row per non-empty spreadsheet cell (file, sheet, row, column, value)'),
(3, 1, 'raw', N'Data/raw/gastat_population/*.csv (1 file)', 'bronze', N'bronze.gastat_population', N'python/00_land_raw.py -> Data/landing/*.tsv -> bronze.load_bronze (BULK INSERT through bronze.v_*_load)', N'-', N'-', N'file : rows', N'format only: no cleaning, no dropped columns; source_file + source_row_num + load_batch_id added for traceability; census table 2010-2022 by region, nationality, gender'),
(4, 1, 'raw', N'Data/raw/ca_dmv_disengagements/*.csv (8 files)', 'bronze', N'bronze.dmv_disengagements', N'python/00_land_raw.py -> Data/landing/*.tsv -> bronze.load_bronze (BULK INSERT through bronze.v_*_load)', N'-', N'-', N'file : rows', N'format only: no cleaning, no dropped columns; source_file + source_row_num + load_batch_id added for traceability; one row per reported disengagement'),
(5, 1, 'raw', N'Data/raw/ca_dmv_mileage/*.csv (8 files)', 'bronze', N'bronze.dmv_mileage', N'python/00_land_raw.py -> Data/landing/*.tsv -> bronze.load_bronze (BULK INSERT through bronze.v_*_load)', N'-', N'-', N'file : rows', N'format only: no cleaning, no dropped columns; source_file + source_row_num + load_batch_id added for traceability; one row per vehicle and reporting period, monthly miles as text'),
(6, 1, 'raw', N'Data/raw/nhtsa_sgo/NHTSA_SGO_ADS_*.csv (2 files)', 'bronze', N'bronze.nhtsa_sgo_ads', N'python/00_land_raw.py -> Data/landing/*.tsv -> bronze.load_bronze (BULK INSERT through bronze.v_*_load)', N'-', N'-', N'file : rows', N'format only: no cleaning, no dropped columns; source_file + source_row_num + load_batch_id added for traceability; one row per ADS crash report version'),
(7, 2, 'reference', N'sql/02_silver.sql (reference data written in the script)', 'silver', N'silver.dim_region', N'sql/02_silver.sql (reference data written in the script)', N'-', N'-', N'-', N'13 GASTAT administrative regions (code, English and Arabic name)'),
(8, 2, 'reference', N'sql/02_silver.sql (reference data written in the script)', 'silver', N'silver.dim_station', N'sql/02_silver.sql (reference data written in the script)', N'-', N'-', N'-', N'one NOAA station per Saudi region + the US analog stations (LAX, SFO, PHX, AUS)'),
(9, 2, 'reference', N'sql/02_silver.sql (reference data written in the script)', 'silver', N'silver.dim_condition', N'sql/02_silver.sql (reference data written in the script)', N'-', N'-', N'-', N'condition vocabulary v2: dust > haze_dry > fog_moist > rain > normal (+ NHTSA codes), with rule text and US AV coverage'),
(10, 2, 'reference', N'sql/02_silver.sql (reference data written in the script)', 'silver', N'silver.region_alias', N'sql/02_silver.sql (reference data written in the script)', N'-', N'-', N'-', N'every spelling of a region name met in the GASTAT workbooks -> region_code'),
(11, 2, 'reference', N'sql/02_silver.sql (reference data written in the script)', 'silver', N'silver.gastat_sheet_map', N'sql/02_silver.sql (reference data written in the script)', N'-', N'-', N'-', N'which workbook / sheet / column / rows hold each GASTAT metric and year'),
(12, 2, 'reference', N'sql/02_silver.sql (reference data written in the script)', 'silver', N'silver.gastat_traffic_map', N'sql/02_silver.sql (reference data written in the script)', N'-', N'-', N'-', N'layout of the monthly traffic sheets per year'),
(13, 3, 'bronze', N'bronze.noaa_hourly', 'silver', N'silver.weather_obs', N'silver.load_silver', N'INNER JOIN silver.dim_station', N'station_id = LTRIM(RTRIM(STATION))', N'n : 1', N'parse DATE / TMP / DEW / WND / VIS / MW / AW / AU1, discard quality codes 2/3/6/7, local time, solar elevation (silver.tvf_solar_elevation), condition flags; unparseable dates -> silver.reject_log'),
(14, 3, 'bronze', N'bronze.gastat_cells', 'silver', N'silver.accidents_region_year', N'silver.load_silver', N'JOIN silver.gastat_sheet_map, LEFT JOIN silver.region_alias', N'file_key + sheet_name; alias_key = silver.fn_region_key(label)', N'cells -> 1 row per region-year', N'pick the mapped cells, map the region label to region_code, pivot to one row per region-year; unmapped label or non-number -> silver.reject_log'),
(15, 3, 'bronze', N'bronze.gastat_cells', 'silver', N'silver.roads_region_year', N'silver.load_silver', N'JOIN silver.gastat_sheet_map, LEFT JOIN silver.region_alias', N'file_key + sheet_name; alias_key', N'cells -> 1 row per region-year', N'density and intercity lengths; divided share = (highway + dual) / total; 2022-2025 only (not published for 2021)'),
(16, 3, 'bronze', N'bronze.gastat_cells', 'silver', N'silver.traffic_region_month', N'silver.load_silver', N'JOIN silver.gastat_traffic_map, LEFT JOIN silver.region_alias', N'file_key + sheet_name; alias_key', N'cells -> 1 row per region-month', N'two GASTAT definitions (2021-2022 average per count point; 2023-2025 total / points / days) + traffic_month_index'),
(17, 3, 'bronze', N'bronze.gastat_cells', 'silver', N'silver.region_service_2025', N'silver.load_silver', N'JOIN silver.gastat_sheet_map, LEFT JOIN silver.region_alias', N'file_key + sheet_name; alias_key', N'cells -> 1 row per region', N'2025 ambulance response times and registered vehicles'),
(18, 3, 'bronze', N'bronze.gastat_population', 'silver', N'silver.population_region_year', N'silver.load_silver', N'LEFT JOIN silver.region_alias', N'alias_key = silver.fn_region_key(Region)', N'rows -> 1 row per region-year', N'census table 2010-2022 (population_basis = census_2022_table)'),
(19, 3, 'bronze', N'bronze.gastat_cells', 'silver', N'silver.population_region_year', N'silver.load_silver', N'JOIN silver.gastat_sheet_map, LEFT JOIN silver.accidents_region_year', N'region_code + data_year', N'1 : 1', N'2023-2025: GASTAT own denominator = count x 100,000 / published rate (population_basis = gastat_rate_implied)'),
(20, 3, 'bronze', N'bronze.dmv_disengagements', 'silver', N'silver.dmv_disengagement', N'silver.load_silver', N'-', N'-', N'1 : 1', N'typed date, manufacturer, cause category (keyword rules, first match wins); bad dates -> silver.reject_log'),
(21, 3, 'bronze', N'bronze.dmv_mileage', 'silver', N'silver.dmv_mileage_monthly', N'silver.load_silver', N'-', N'-', N'1 vehicle row -> 12 month rows', N'unpivot the monthly miles columns to one row per vehicle-month'),
(22, 3, 'bronze', N'bronze.nhtsa_sgo_ads', 'silver', N'silver.nhtsa_crash', N'silver.load_silver', N'-', N'latest version of each Report ID', N'n versions : 1', N'keep the latest report version, map weather to silver.dim_condition (weather_bucket), lighting to is_night, in_scope = CA / AZ / TX 2021-2025'),
(23, 3, 'bronze', N'bronze.* (all six)', 'silver', N'silver.reject_log', N'silver.load_silver', N'-', N'-', N'-', N'every row that fails a Silver rule is logged with its reason (not loaded)'),
(24, 4, 'silver', N'silver.weather_obs', 'prep', N'prep.weather_station_hour', N'gold.load_gold', N'GROUP BY', N'station_id + local clock hour', N'n reports : 1 hour', N'several reports per hour -> one hour; hour_bucket = dust > haze_dry > fog_moist > rain > normal (FK silver.dim_condition)'),
(25, 4, 'prep', N'prep.weather_station_hour', 'prep', N'prep.weather_station_day', N'gold.load_gold', N'GROUP BY + silver.fn_day_type', N'station_id + local_date', N'24 hours : 1 day', N'day type: dust + haze_dry + fog_moist hours >= 3 -> largest of the three; else rain if >= 1 rain hour; else normal'),
(26, 4, 'prep', N'prep.weather_station_hour + prep.weather_station_day', 'prep', N'prep.saudi_region_month', N'gold.load_gold', N'JOIN silver.dim_station (country = SA)', N'station_id -> region_code + month_start', N'hours / days : 1 region-month', N'hours and days per condition for each Saudi region-month'),
(27, 4, 'silver', N'silver.nhtsa_crash + prep.weather_station_hour (US stations)', 'prep', N'prep.av_relative_risk', N'gold.load_gold', N'strata JOIN', N'us_state + incident month (CA = LAX + SFO, AZ = PHX, TX = AUS)', N'crashes and station-hours : 1 row per condition', N'Mantel-Haenszel relative risk of an AV crash in each condition vs normal, 95 % CI; used in Gold only if >= 30 crashes and CI low > 1'),
(28, 4, 'silver', N'silver.dmv_disengagement + silver.dmv_mileage_monthly + prep.weather_station_day (CA)', 'prep', N'prep.av_relative_risk', N'gold.load_gold', N'strata JOIN', N'California date; month x weekday class; fleet miles of the month', N'events and miles : 1 row per condition', N'disengagement relative risks: reported as evidence, never applied as Gold weights'),
(29, 5, 'silver', N'silver.dim_region + silver.dim_station', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'INNER JOIN + CROSS JOIN calendar', N's.region_code = r.region_code; years 2021-2025 x months 1-12', N'13 x 60 = 780 rows', N'the calendar fixes the grain: one row per Saudi region per month'),
(30, 5, 'prep', N'prep.saudi_region_month', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'LEFT JOIN', N'region_code + month_start', N'1 : 0..1', N'weather shares, day counts, coverage; av_uncovered_share and env_readiness from hour counts; NULL for Sep-Dec 2025 (no NOAA data)'),
(31, 5, 'prep', N'prep.av_relative_risk', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'scalar (no join)', N'@rr_rain / @rr_fog / @rr_haze = MAX(rr_adjusted) WHERE used_in_index = 1', N'1 value : all rows', N'evidence-backed ratios applied to every region-month: av_crash_multiplier, env_readiness'),
(32, 5, 'silver', N'silver.traffic_region_month', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'LEFT JOIN', N'region_code + month_start', N'1 : 1', N'monthly intercity traffic'),
(33, 5, 'silver', N'silver.accidents_region_year', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'LEFT JOIN', N'region_code + data_year = year', N'12 months : 1 year', N'annual accidents repeated on the 12 months (aggregate with MAX per region-year)'),
(34, 5, 'silver', N'silver.population_region_year', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'LEFT JOIN', N'region_code + data_year = year', N'12 months : 1 year', N'same-year population and rates per 100,000'),
(35, 5, 'silver', N'silver.roads_region_year', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'LEFT JOIN', N'region_code + data_year = year', N'12 months : 0..1 year', N'road network 2022-2025; NULL for 2021 (not published)'),
(36, 5, 'silver', N'silver.region_service_2025', 'gold', N'gold.av_readiness_region_month', N'gold.load_gold', N'LEFT JOIN', N'region_code', N'60 months : 1 region', N'2025 response times and registered vehicles on every row of the region'),
(37, 6, 'gold', N'gold.av_readiness_region_month', 'semantic', N'semantic.v_conditions_region_season', N'sql/06_semantic.sql (view)', N'-', N'-', N'-', N'mean of complete months per region x season'),
(38, 6, 'gold', N'gold.av_readiness_region_month', 'semantic', N'semantic.v_safety_region_year', N'sql/06_semantic.sql (view)', N'-', N'-', N'-', N'one row per region-year (annual values taken once with MAX)'),
(39, 6, 'gold', N'gold.av_readiness_region_month', 'semantic', N'semantic.v_safety_national_year', N'sql/06_semantic.sql (view)', N'-', N'-', N'-', N'national totals and rates per year (from semantic.v_safety_region_year)'),
(40, 6, 'gold', N'gold.av_readiness_region_month', 'semantic', N'semantic.v_ml_region_month_features', N'sql/06_semantic.sql (view)', N'-', N'-', N'-', N'complete months, feature and label columns only (what the models read)');
GO

-- ------------------------------------------------------------------------------ descriptions on the Gold table itself
CREATE OR ALTER PROCEDURE metadata.apply_gold_descriptions
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @tid INT = OBJECT_ID('gold.av_readiness_region_month'), @col SYSNAME, @txt NVARCHAR(3700), @n INT = 0;
    DECLARE @tbl NVARCHAR(3700) = N'Gold: the ONE analytical table. Grain: one Saudi administrative region x one calendar month, '
        + N'2021-2025 (13 x 60 = 780 rows), key (region_code, month_start). Built by gold.load_gold from prep / Silver. '
        + N'Meaning, rule and lineage of every column: metadata.v_gold_feature_description and metadata.v_gold_lineage; '
        + N'NULLs and their reasons: metadata.v_gold_null_profile.';
    IF EXISTS (SELECT 1 FROM sys.extended_properties WHERE major_id = @tid AND minor_id = 0 AND name = N'MS_Description')
        EXEC sys.sp_updateextendedproperty @name = N'MS_Description', @value = @tbl, @level0type = N'SCHEMA', @level0name = N'gold',
             @level1type = N'TABLE', @level1name = N'av_readiness_region_month';
    ELSE
        EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = @tbl, @level0type = N'SCHEMA', @level0name = N'gold',
             @level1type = N'TABLE', @level1name = N'av_readiness_region_month';

    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT g.column_name,
               LEFT(CONCAT(g.meaning, IIF(g.unit IS NULL, N'', N' [' + g.unit + N']'), N' | rule: ', g.rule_text,
                           N' | lineage: ', g.prep_silver_source, N' <- ', g.bronze_source, N' <- ', g.raw_source,
                           IIF(g.null_expected_when IS NULL, N' | never NULL',
                               N' | NULL when ' + g.null_expected_when + N': ' + g.null_reason)), 3700)
        FROM metadata.gold_columns g
        JOIN sys.columns sc ON sc.object_id = @tid AND sc.name = g.column_name;
    OPEN c;
    FETCH NEXT FROM c INTO @col, @txt;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF EXISTS (SELECT 1 FROM sys.extended_properties ep JOIN sys.columns sc ON sc.object_id = ep.major_id AND sc.column_id = ep.minor_id
                   WHERE ep.major_id = @tid AND sc.name = @col AND ep.name = N'MS_Description')
            EXEC sys.sp_updateextendedproperty @name = N'MS_Description', @value = @txt, @level0type = N'SCHEMA', @level0name = N'gold',
                 @level1type = N'TABLE', @level1name = N'av_readiness_region_month', @level2type = N'COLUMN', @level2name = @col;
        ELSE
            EXEC sys.sp_addextendedproperty @name = N'MS_Description', @value = @txt, @level0type = N'SCHEMA', @level0name = N'gold',
                 @level1type = N'TABLE', @level1name = N'av_readiness_region_month', @level2type = N'COLUMN', @level2name = @col;
        SET @n += 1;
        FETCH NEXT FROM c INTO @col, @txt;
    END
    CLOSE c; DEALLOCATE c;
    PRINT CONCAT('  MS_Description written on gold.av_readiness_region_month and ', @n, ' of its columns');
END
GO

-- ------------------------------------------------------------------------------ column profile of every layer
CREATE OR ALTER PROCEDURE metadata.profile_columns
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @batch UNIQUEIDENTIFIER = NEWID(), @t0 DATETIME2 = SYSDATETIME(), @log BIGINT, @sql NVARCHAR(MAX) = N'';
    INSERT audit.load_log (batch_id, layer, source_name, target_table, start_time, status)
    VALUES (@batch, 'metadata', 'bronze.*, silver.*, prep.*, gold.*', 'metadata.column_profile', @t0, 'RUNNING');
    SET @log = SCOPE_IDENTITY();
    BEGIN TRY
        DELETE FROM metadata.column_profile;
        -- one INSERT ... SELECT per column (one scan each); text values are compared as NVARCHAR(400)
        SELECT @sql += N'INSERT metadata.column_profile (layer, table_name, column_id, column_name, data_type, row_count, '
             + N'null_count, blank_count, distinct_count, min_value, max_value) SELECT '
             + QUOTENAME(s.name, '''') + N', ' + QUOTENAME(t.name, '''') + N', ' + CAST(c.column_id AS NVARCHAR(10)) + N', '
             + QUOTENAME(c.name, '''') + N', ' + QUOTENAME(x.data_type, '''') + N', COUNT_BIG(*), COUNT_BIG(*) - COUNT_BIG('
             + QUOTENAME(c.name) + N'), '
             + CASE WHEN x.is_text = 1
                    THEN N'ISNULL(SUM(CASE WHEN ' + QUOTENAME(c.name) + N' IS NOT NULL AND LTRIM(RTRIM(CAST(' + QUOTENAME(c.name)
                         + N' AS NVARCHAR(400)))) = N'''' THEN 1 ELSE 0 END), 0), '
                    ELSE N'NULL, ' END
             + CASE WHEN x.expr IS NULL THEN N'NULL, NULL, NULL'
                    WHEN x.kind = 'float' THEN N'COUNT_BIG(DISTINCT ' + x.expr + N'), '
                         + N'COALESCE(CONVERT(NVARCHAR(200), TRY_CAST(MIN(' + x.expr + N') AS DECIMAL(38,6))), CONVERT(NVARCHAR(200), MIN(' + x.expr + N'))), '
                         + N'COALESCE(CONVERT(NVARCHAR(200), TRY_CAST(MAX(' + x.expr + N') AS DECIMAL(38,6))), CONVERT(NVARCHAR(200), MAX(' + x.expr + N')))'
                    WHEN x.kind = 'date' THEN N'COUNT_BIG(DISTINCT ' + x.expr + N'), CONVERT(NVARCHAR(200), MIN(' + x.expr + N'), 121), '
                         + N'CONVERT(NVARCHAR(200), MAX(' + x.expr + N'), 121)'
                    ELSE N'COUNT_BIG(DISTINCT ' + x.expr + N'), LEFT(CONVERT(NVARCHAR(400), MIN(' + x.expr + N')), 200), '
                         + N'LEFT(CONVERT(NVARCHAR(400), MAX(' + x.expr + N')), 200)' END
             + N' FROM ' + QUOTENAME(s.name) + N'.' + QUOTENAME(t.name) + N';' + NCHAR(10)
        FROM sys.tables t
        JOIN sys.schemas s ON s.schema_id = t.schema_id
        JOIN sys.columns c ON c.object_id = t.object_id
        JOIN sys.types ty ON ty.user_type_id = c.user_type_id
        CROSS APPLY (SELECT
            CASE WHEN ty.name IN ('char', 'varchar', 'nchar', 'nvarchar') THEN 1 ELSE 0 END AS is_text,
            CASE WHEN ty.name IN ('float', 'real') THEN 'float'
                 WHEN ty.name IN ('date', 'datetime', 'datetime2', 'smalldatetime', 'datetimeoffset', 'time') THEN 'date'
                 ELSE 'other' END AS kind,
            CASE WHEN ty.name = 'bit' THEN N'CAST(' + QUOTENAME(c.name) + N' AS TINYINT)'
                 WHEN ty.name = 'uniqueidentifier' THEN N'CAST(' + QUOTENAME(c.name) + N' AS CHAR(36))'
                 WHEN ty.name IN ('char', 'varchar', 'nchar', 'nvarchar') THEN N'CAST(' + QUOTENAME(c.name) + N' AS NVARCHAR(400))'
                 WHEN ty.name IN ('text', 'ntext', 'image', 'xml', 'varbinary', 'binary', 'timestamp', 'rowversion',
                                  'sql_variant', 'geography', 'geometry', 'hierarchyid') THEN NULL
                 ELSE QUOTENAME(c.name) END AS expr,
            CAST(CASE WHEN ty.name IN ('varchar', 'char', 'varbinary', 'binary')
                      THEN ty.name + '(' + IIF(c.max_length = -1, 'MAX', CAST(c.max_length AS VARCHAR(10))) + ')'
                      WHEN ty.name IN ('nvarchar', 'nchar')
                      THEN ty.name + '(' + IIF(c.max_length = -1, 'MAX', CAST(c.max_length / 2 AS VARCHAR(10))) + ')'
                      WHEN ty.name IN ('decimal', 'numeric')
                      THEN ty.name + '(' + CAST(c.precision AS VARCHAR(5)) + ',' + CAST(c.scale AS VARCHAR(5)) + ')'
                      ELSE ty.name END AS VARCHAR(40)) AS data_type) x
        WHERE s.name IN ('bronze', 'silver', 'prep', 'gold')
          AND c.is_computed = 0;

        -- ANSI_WARNINGS OFF only inside this batch: silences "Null value is eliminated by an aggregate" x 386
        SET @sql = N'SET ANSI_WARNINGS OFF;' + NCHAR(10) + @sql;
        EXEC sys.sp_executesql @sql;
        DECLARE @n INT = (SELECT COUNT(*) FROM metadata.column_profile);
        UPDATE audit.load_log SET end_time = SYSDATETIME(), rows_loaded = @n, status = 'SUCCESS' WHERE load_id = @log;
        PRINT CONCAT('  metadata.column_profile: ', @n, ' columns profiled in ', DATEDIFF(SECOND, @t0, SYSDATETIME()), ' s');
    END TRY
    BEGIN CATCH
        UPDATE audit.load_log SET end_time = SYSDATETIME(), status = 'FAILED', message = LEFT(ERROR_MESSAGE(), 2000)
        WHERE load_id = @log;
        THROW;
    END CATCH;
END
GO

-- ------------------------------------------------------------------------------ views for reading
-- Gold feature description (data catalog): one row per Gold column
CREATE VIEW metadata.v_gold_feature_description AS
SELECT g.column_order, g.column_name, p.data_type, g.unit, g.column_group, g.ml_role, g.meaning, g.rule_text,
       p.null_pct, p.distinct_count, p.min_value, p.max_value
FROM metadata.gold_columns g
LEFT JOIN metadata.column_profile p ON p.layer = 'gold' AND p.table_name = 'av_readiness_region_month' AND p.column_name = g.column_name;
GO

-- Gold column lineage: raw file -> Bronze -> Silver / prep -> Gold column
CREATE VIEW metadata.v_gold_lineage AS
SELECT g.column_order, g.column_name AS gold_column, g.column_group, g.raw_source, g.bronze_source,
       g.prep_silver_source, N'gold.av_readiness_region_month.' + g.column_name AS gold_target, g.rule_text
FROM metadata.gold_columns g;
GO

-- Gold NULLs with the documented reason (sql/quality/05_metadata_checks.sql proves NULLs occur exactly where documented)
CREATE VIEW metadata.v_gold_null_profile AS
SELECT g.column_order, g.column_name, g.column_group, p.row_count, p.null_count, p.null_pct,
       g.null_expected_when, g.null_reason,
       CASE WHEN p.null_count = 0 THEN 'no NULLs'
            WHEN g.null_expected_when IS NOT NULL THEN 'documented'
            ELSE 'NOT DOCUMENTED' END AS null_status
FROM metadata.gold_columns g
JOIN metadata.column_profile p ON p.layer = 'gold' AND p.table_name = 'av_readiness_region_month' AND p.column_name = g.column_name;
GO

-- NULL cells per table and per layer (GROUPING SETS: table rows + one total row per layer)
CREATE VIEW metadata.v_null_summary AS
SELECT layer,
       CASE WHEN GROUPING(table_name) = 1 THEN N'(all tables of the layer)' ELSE table_name END AS table_name,
       COUNT(*) AS columns_n,
       SUM(CASE WHEN null_count > 0 THEN 1 ELSE 0 END) AS columns_with_nulls,
       SUM(row_count) AS cells,
       SUM(null_count) AS null_cells,
       CAST(100.0 * SUM(null_count) / NULLIF(SUM(row_count), 0) AS DECIMAL(6,2)) AS null_cells_pct
FROM metadata.column_profile
GROUP BY GROUPING SETS ((layer, table_name), (layer));
GO

PRINT 'metadata schema ready: gold_columns, lineage_tables, column_profile + procedures and views.';
GO
