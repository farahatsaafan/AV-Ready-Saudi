-- ==============================================================================
-- AV-Ready-Saudi - metadata checks: catalog, lineage and NULL profile
--   * the Gold catalog (metadata.gold_columns) describes every Gold column, and only those
--   * every Gold column carries its description + lineage on the table (MS_Description)
--   * the table lineage names only objects that exist, and every Bronze / Silver / prep table is in it
--   * the column profile covers every column of bronze / silver / prep / gold
--   * every NULL in Gold is explained: NULLs occur EXACTLY where the documented rule says, nowhere else
-- Results go to audit.dq_result (layer 'metadata') and are printed.
-- ==============================================================================
USE av_ready_saudi_dw;
GO
SET NOCOUNT ON;
DECLARE @r TABLE (check_name VARCHAR(200), expected NVARCHAR(200), actual NVARCHAR(200), passed BIT);
DECLARE @tid INT = OBJECT_ID('gold.av_readiness_region_month');

-- catalog
INSERT @r SELECT 'catalog: metadata.gold_columns describes every Gold column and only those', '66 columns, 0 missing, 0 extra',
       CONCAT((SELECT COUNT(*) FROM sys.columns WHERE object_id = @tid), ' columns, ',
              (SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = @tid AND NOT EXISTS (SELECT 1 FROM metadata.gold_columns g WHERE g.column_name = c.name)), ' missing, ',
              (SELECT COUNT(*) FROM metadata.gold_columns g WHERE NOT EXISTS (SELECT 1 FROM sys.columns c WHERE c.object_id = @tid AND c.name = g.column_name)), ' extra'),
       IIF((SELECT COUNT(*) FROM sys.columns c WHERE c.object_id = @tid AND NOT EXISTS (SELECT 1 FROM metadata.gold_columns g WHERE g.column_name = c.name)) = 0
           AND (SELECT COUNT(*) FROM metadata.gold_columns g WHERE NOT EXISTS (SELECT 1 FROM sys.columns c WHERE c.object_id = @tid AND c.name = g.column_name)) = 0, 1, 0);
INSERT @r SELECT 'catalog: every Gold column has meaning, rule and lineage to a raw source', '0 incomplete',
       CONCAT(COUNT(*), ' incomplete'), IIF(COUNT(*) = 0, 1, 0)
FROM metadata.gold_columns
WHERE LEN(meaning) = 0 OR LEN(rule_text) = 0 OR LEN(prep_silver_source) = 0 OR LEN(bronze_source) = 0 OR LEN(raw_source) = 0;
INSERT @r SELECT 'descriptions on the Gold table: MS_Description on the table and on every column', '1 + 66',
       CONCAT(SUM(IIF(minor_id = 0, 1, 0)), ' + ', SUM(IIF(minor_id > 0, 1, 0))),
       IIF(SUM(IIF(minor_id = 0, 1, 0)) = 1 AND SUM(IIF(minor_id > 0, 1, 0)) = (SELECT COUNT(*) FROM sys.columns WHERE object_id = @tid), 1, 0)
FROM sys.extended_properties WHERE major_id = @tid AND class = 1 AND name = N'MS_Description';

-- table lineage
INSERT @r SELECT 'lineage: every database object named in metadata.lineage_tables exists', '0 missing',
       CONCAT(COUNT(*), ' missing'), IIF(COUNT(*) = 0, 1, 0)
FROM (SELECT LTRIM(RTRIM(sp.value)) AS obj
      FROM metadata.lineage_tables l
      CROSS APPLY (VALUES (l.source_object, l.layer_from), (l.target_object, l.layer_to)) v(obj_list, layer)
      CROSS APPLY STRING_SPLIT(REPLACE(v.obj_list, N' + ', N'+'), N'+') sp
      WHERE v.layer NOT IN ('raw', 'reference')) x
WHERE x.obj NOT LIKE N'bronze.*%'
  AND OBJECT_ID(LEFT(x.obj, CHARINDEX(N' ', x.obj + N' ') - 1)) IS NULL;
INSERT @r SELECT 'lineage: every Bronze / Silver / prep table appears in metadata.lineage_tables', '0 tables missing',
       CONCAT(COUNT(*), ' tables missing'), IIF(COUNT(*) = 0, 1, 0)
FROM sys.tables t
WHERE SCHEMA_NAME(t.schema_id) IN ('bronze', 'silver', 'prep', 'gold')
  AND NOT EXISTS (SELECT 1 FROM metadata.lineage_tables l
                  WHERE l.source_object LIKE N'%' + SCHEMA_NAME(t.schema_id) + N'.' + t.name + N'%'
                     OR l.target_object LIKE N'%' + SCHEMA_NAME(t.schema_id) + N'.' + t.name + N'%');
INSERT @r SELECT 'lineage: all six raw source families reach Bronze, and Gold has 8 incoming hops', '6 raw hops, 8 Gold hops',
       CONCAT(SUM(IIF(step = 1, 1, 0)), ' raw hops, ', SUM(IIF(step = 5, 1, 0)), ' Gold hops'),
       IIF(SUM(IIF(step = 1, 1, 0)) = 6 AND SUM(IIF(step = 5, 1, 0)) = 8, 1, 0)
FROM metadata.lineage_tables;

-- profile
INSERT @r SELECT 'profile: metadata.column_profile covers every column of bronze / silver / prep / gold', CAST(s.n AS NVARCHAR),
       CAST(p.n AS NVARCHAR), IIF(s.n = p.n, 1, 0)
FROM (SELECT COUNT(*) AS n FROM sys.columns c JOIN sys.tables t ON t.object_id = c.object_id
      WHERE SCHEMA_NAME(t.schema_id) IN ('bronze', 'silver', 'prep', 'gold') AND c.is_computed = 0) s
CROSS JOIN (SELECT COUNT(*) AS n FROM metadata.column_profile) p;
INSERT @r SELECT 'profile: row counts in the profile equal the table row counts', '0 tables off',
       CONCAT(COUNT(*), ' tables off'), IIF(COUNT(*) = 0, 1, 0)
FROM (SELECT p.layer, p.table_name, MAX(p.row_count) AS prof_rows,
             MAX(ps.rows_n) AS real_rows
      FROM metadata.column_profile p
      CROSS APPLY (SELECT SUM(pt.rows) AS rows_n FROM sys.partitions pt
                   WHERE pt.object_id = OBJECT_ID(p.layer + '.' + p.table_name) AND pt.index_id IN (0, 1)) ps
      GROUP BY p.layer, p.table_name) x
WHERE prof_rows <> real_rows;

-- NULLs in Gold: exactly where documented
DECLARE @nulls TABLE (column_name SYSNAME, null_count INT, unexplained INT, expected_but_filled INT);
DECLARE @sql NVARCHAR(MAX) = N'';
SELECT @sql += N'SELECT ' + QUOTENAME(g.column_name, '''') + N', SUM(IIF(' + QUOTENAME(g.column_name) + N' IS NULL, 1, 0)), '
     + N'SUM(IIF(' + QUOTENAME(g.column_name) + N' IS NULL AND NOT (' + ISNULL(g.null_expected_when, N'1 = 0') + N'), 1, 0)), '
     + N'SUM(IIF(' + QUOTENAME(g.column_name) + N' IS NOT NULL AND (' + ISNULL(g.null_expected_when, N'1 = 0') + N'), 1, 0)) '
     + N'FROM gold.av_readiness_region_month UNION ALL '
FROM metadata.gold_columns g;
SET @sql = LEFT(@sql, LEN(@sql) - LEN(N' UNION ALL'));
INSERT @nulls EXEC sys.sp_executesql @sql;
INSERT @r SELECT 'Gold NULLs: no NULL outside its documented rule (keys, lineage and other columns never NULL)', '0 unexplained NULL cells',
       CONCAT(SUM(unexplained), ' unexplained NULL cells'), IIF(SUM(unexplained) = 0, 1, 0) FROM @nulls;
INSERT @r SELECT 'Gold NULLs: every documented NULL rule matches the data (no value where the rule says none exists)', '0 cells',
       CONCAT(SUM(expected_but_filled), ' cells'), IIF(SUM(expected_but_filled) = 0, 1, 0) FROM @nulls;
INSERT @r SELECT 'Gold NULL cells: share of all Gold cells (informational: three documented causes)', '< 10 %',
       CONCAT(CAST(100.0 * SUM(null_count) / (780.0 * COUNT(*)) AS DECIMAL(5,2)), ' % (', SUM(null_count), ' of ', 780 * COUNT(*), ')'),
       IIF(100.0 * SUM(null_count) / (780.0 * COUNT(*)) < 10, 1, 0) FROM @nulls;

INSERT audit.dq_result (layer, check_name, expected, actual, passed)
SELECT 'metadata', check_name, expected, actual, passed FROM @r;
SELECT check_name, expected, actual, IIF(passed = 1, 'PASS', 'FAIL') AS result FROM @r;

-- the answer to "how many NULLs, and why?" (Gold)
SELECT null_reason, COUNT(*) AS columns_n, MAX(null_count) AS null_rows_per_column, SUM(null_count) AS null_cells,
       CAST(100.0 * MAX(null_count) / 780 AS DECIMAL(5,2)) AS pct_of_rows
FROM metadata.v_gold_null_profile WHERE null_count > 0
GROUP BY null_reason ORDER BY null_cells DESC;
SELECT * FROM metadata.v_null_summary WHERE table_name LIKE N'(%' ORDER BY layer;
GO
