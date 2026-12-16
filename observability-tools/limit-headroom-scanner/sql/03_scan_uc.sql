-- limit-tracking: scan Unity Catalog usage from system.information_schema (read-only).
-- information_schema only returns objects the caller can see. Each row records whether the caller
-- is the metastore owner (full_visibility); when FALSE, counts are lower bounds.
-- Counted catalogs: every catalog except Databricks-managed ones (system, hive_metastore,
-- samples, __databricks_internal*). Foreign and Delta Sharing catalogs are counted.
-- Connections: system-managed (MANAGED_*) types are excluded; whether they count toward the
-- quota is unverified.
-- Runs as one SQL scripting block and only reads metadata until a single, atomic INSERT. Before
-- scanning it fails if the metastore cloud is unrecognized or a scanned limit_id has no
-- limits_reference row; the INSERT itself raise_error()s on a missing row as a backstop.
-- If information_schema.connections or abac_policy_definitions errors (either can fail on its own
-- while every other view works), the scan skips those limits, writes the rest, then fails so the
-- job's failure email fires.
-- Parameters: :catalog, :schema.
BEGIN
  DECLARE v_prefix STRING DEFAULT
    '`' || replace(:catalog, '`', '``') || '`.`' || replace(:schema, '`', '``') || '`';
  -- Every limit_id this scan emits (tests check it matches the usage CTE and the 02 seed).
  DECLARE v_scanned_ids ARRAY<STRING> DEFAULT array(
      'uc_catalogs_per_metastore',
      'uc_tables_per_metastore',
      'uc_volumes_per_metastore',
      'uc_connections_per_metastore',
      'uc_external_locations_per_metastore',
      'uc_credentials_per_metastore',
      'sharing_providers_per_metastore',
      'sharing_recipients_per_metastore',
      'sharing_shares_per_metastore',
      'uc_schemas_per_catalog',
      'uc_tables_per_schema',
      'uc_volumes_per_schema',
      'uc_functions_per_schema',
      'uc_columns_per_table',
      'uc_tag_assignments_per_securable',
      'sharing_tables_per_share',
      'uc_column_tag_assignments_per_table',
      'uc_privileges_per_parent_object',
      'uc_privileges_per_object',
      'uc_policies_per_metastore',
      'uc_policies_per_catalog',
      'uc_policies_per_schema',
      'uc_policies_per_table',
      'uc_principals_per_policy'
  );
  DECLARE v_ts TIMESTAMP DEFAULT current_timestamp();
  DECLARE v_cloud STRING;
  DECLARE v_admin BOOLEAN;
  DECLARE v_missing STRING;
  DECLARE v_connections BIGINT;
  DECLARE v_skipped STRING DEFAULT '';
  DECLARE v_err STRING;
  DECLARE v_policies_ok BOOLEAN DEFAULT true;

  SET (v_cloud, v_admin) = (
    SELECT cloud, metastore_admin FROM IDENTIFIER(v_prefix || '.scan_context')
  );
  IF v_cloud IS NULL OR v_cloud NOT IN ('aws', 'azure', 'gcp') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'limit-tracking: cannot read a recognized cloud from system.information_schema.metastores';
  END IF;

  SET v_missing = (
    SELECT array_join(array_sort(collect_set(id)), ', ')
    FROM (SELECT explode(v_scanned_ids) AS id) ids
    LEFT ANTI JOIN IDENTIFIER(v_prefix || '.limits_reference') r ON r.limit_id = ids.id
  );
  IF v_missing <> '' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'limit-tracking: no limits_reference row for: ' || v_missing || ' (run 02 first); nothing written';
  END IF;

  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
      BEGIN
        GET DIAGNOSTICS CONDITION 1 v_err = MESSAGE_TEXT;
        SET v_skipped = 'uc_connections_per_metastore (' || v_err || ')';
      END;
    SET v_connections = (
      SELECT count(*) FROM system.information_schema.connections
      WHERE coalesce(connection_type, '') NOT LIKE 'MANAGED%'
    );
  END;

  -- ABAC policies outside Databricks-managed catalogs (metastore-level ones have no catalog). Staged
  -- in a session view so the INSERT never names abac_policy_definitions: if it errors, the view is
  -- replaced by an empty one of the same shape and the policy limits are skipped.
  BEGIN
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
      BEGIN
        GET DIAGNOSTICS CONDITION 1 v_err = MESSAGE_TEXT;
        SET v_policies_ok = false;
        SET v_skipped = v_skipped || CASE WHEN v_skipped = '' THEN '' ELSE '; ' END
          || 'ABAC policy limits (' || v_err || ')';
        CREATE OR REPLACE TEMPORARY VIEW lt_policies AS
        SELECT CAST(NULL AS STRING) AS policy_name, CAST(NULL AS STRING) AS catalog_name,
               CAST(NULL AS STRING) AS schema_name, CAST(NULL AS STRING) AS securable_name,
               CAST(NULL AS STRING) AS on_securable_type, CAST(NULL AS ARRAY<STRING>) AS to_principals,
               CAST(NULL AS ARRAY<STRING>) AS except_principals
        WHERE false;
      END;
    CREATE OR REPLACE TEMPORARY VIEW lt_policies AS
    SELECT policy_name, catalog_name, schema_name, securable_name, on_securable_type, to_principals, except_principals
    FROM system.information_schema.abac_policy_definitions
    WHERE catalog_name IS NULL OR (
      catalog_name NOT IN ('system', 'hive_metastore', 'samples')
      AND catalog_name NOT LIKE '\\_\\_databricks\\_internal%');
    SET v_err = (SELECT CAST(count(*) AS STRING) FROM lt_policies);  -- surfaces a view error here
  END;

  -- Single INSERT: Delta commits all rows or none. A NULL or 0 limit for this cloud keeps the row
  -- with NULL pct_used.
  INSERT INTO IDENTIFIER(v_prefix || '.limit_usage')
    (scan_ts, limit_id, cloud, parent_name, workspace_id, usage_count, limit_value, pct_used, scanned_by, full_visibility, source, limit_source)
  WITH
    uc_catalogs AS (
      SELECT catalog_name FROM system.information_schema.catalogs
      WHERE catalog_name NOT IN ('system', 'hive_metastore', 'samples')
        AND catalog_name NOT LIKE '\\_\\_databricks\\_internal%'
    ),
    tables_per_schema AS (
      SELECT table_catalog || '.' || table_schema AS parent_name, count(*) AS n
      FROM system.information_schema.tables
      WHERE table_catalog IN (SELECT catalog_name FROM uc_catalogs) AND table_schema <> 'information_schema'
      GROUP BY table_catalog, table_schema
    ),
    volumes_per_schema AS (
      SELECT volume_catalog || '.' || volume_schema AS parent_name, count(*) AS n
      FROM system.information_schema.volumes
      WHERE volume_catalog IN (SELECT catalog_name FROM uc_catalogs)
      GROUP BY volume_catalog, volume_schema
    ),
    policies AS (SELECT * FROM lt_policies),
    usage AS (
      -- metastore-wide counts
      SELECT 'uc_catalogs_per_metastore' AS limit_id, CAST(NULL AS STRING) AS parent_name, count(*) AS usage_count FROM uc_catalogs
      UNION ALL SELECT 'uc_tables_per_metastore', NULL, coalesce(sum(n), 0) FROM tables_per_schema
      UNION ALL SELECT 'uc_volumes_per_metastore', NULL, coalesce(sum(n), 0) FROM volumes_per_schema
      UNION ALL SELECT 'uc_connections_per_metastore', NULL, v_connections WHERE v_connections IS NOT NULL
      UNION ALL SELECT 'uc_external_locations_per_metastore', NULL, count(*) FROM system.information_schema.external_locations
      UNION ALL SELECT 'uc_credentials_per_metastore', NULL, count(*) FROM system.information_schema.credentials
      UNION ALL SELECT 'sharing_providers_per_metastore', NULL, count(*) FROM system.information_schema.providers
      UNION ALL SELECT 'sharing_recipients_per_metastore', NULL, count(*) FROM system.information_schema.recipients
      UNION ALL SELECT 'sharing_shares_per_metastore', NULL, count(*) FROM system.information_schema.shares
      -- per-parent counts
      UNION ALL SELECT 'uc_schemas_per_catalog', catalog_name, count(*) FROM system.information_schema.schemata
                WHERE catalog_name IN (SELECT catalog_name FROM uc_catalogs) AND schema_name <> 'information_schema'
                GROUP BY catalog_name
      UNION ALL SELECT 'uc_tables_per_schema', parent_name, n FROM tables_per_schema
      UNION ALL SELECT 'uc_volumes_per_schema', parent_name, n FROM volumes_per_schema
      UNION ALL SELECT 'uc_functions_per_schema', routine_catalog || '.' || routine_schema, count(*) FROM system.information_schema.routines
                WHERE routine_catalog IN (SELECT catalog_name FROM uc_catalogs) GROUP BY routine_catalog, routine_schema
      UNION ALL SELECT 'uc_columns_per_table', table_catalog || '.' || table_schema || '.' || table_name, count(*) FROM system.information_schema.columns
                WHERE table_catalog IN (SELECT catalog_name FROM uc_catalogs) AND table_schema <> 'information_schema'
                GROUP BY table_catalog, table_schema, table_name
      UNION ALL SELECT 'uc_tag_assignments_per_securable', securable, count(*) FROM (
                  SELECT catalog_name AS c, 'catalog ' || catalog_name AS securable FROM system.information_schema.catalog_tags
                  UNION ALL SELECT catalog_name, 'schema ' || catalog_name || '.' || schema_name FROM system.information_schema.schema_tags
                    WHERE schema_name <> 'information_schema'
                  UNION ALL SELECT catalog_name, 'table ' || catalog_name || '.' || schema_name || '.' || table_name FROM system.information_schema.table_tags
                    WHERE schema_name <> 'information_schema'
                  UNION ALL SELECT catalog_name, 'volume ' || catalog_name || '.' || schema_name || '.' || volume_name FROM system.information_schema.volume_tags
                ) t WHERE c IN (SELECT catalog_name FROM uc_catalogs) GROUP BY securable
      UNION ALL SELECT 'sharing_tables_per_share', share_name, count(*) FROM system.information_schema.table_share_usage
                GROUP BY share_name
      UNION ALL SELECT 'uc_column_tag_assignments_per_table', catalog_name || '.' || schema_name || '.' || table_name, count(*) FROM system.information_schema.column_tags
                WHERE catalog_name IN (SELECT catalog_name FROM uc_catalogs) AND schema_name <> 'information_schema'
                GROUP BY catalog_name, schema_name, table_name
      -- Privileges: direct grants only (inherited_from = 'NONE'); one row per grantee and privilege.
      UNION ALL SELECT 'uc_privileges_per_parent_object', obj, count(*) FROM (
                  SELECT 'metastore' AS obj FROM system.information_schema.metastore_privileges WHERE inherited_from = 'NONE'
                  UNION ALL SELECT 'catalog ' || catalog_name FROM system.information_schema.catalog_privileges
                    WHERE inherited_from = 'NONE' AND catalog_name IN (SELECT catalog_name FROM uc_catalogs)
                  UNION ALL SELECT 'schema ' || catalog_name || '.' || schema_name FROM system.information_schema.schema_privileges
                    WHERE inherited_from = 'NONE' AND schema_name <> 'information_schema'
                      AND catalog_name IN (SELECT catalog_name FROM uc_catalogs)
                ) p GROUP BY obj
      UNION ALL SELECT 'uc_privileges_per_object', obj, count(*) FROM (
                  SELECT 'table ' || table_catalog || '.' || table_schema || '.' || table_name AS obj FROM system.information_schema.table_privileges
                    WHERE inherited_from = 'NONE' AND table_schema <> 'information_schema'
                      AND table_catalog IN (SELECT catalog_name FROM uc_catalogs)
                  UNION ALL SELECT 'volume ' || volume_catalog || '.' || volume_schema || '.' || volume_name FROM system.information_schema.volume_privileges
                    WHERE inherited_from = 'NONE' AND volume_catalog IN (SELECT catalog_name FROM uc_catalogs)
                  UNION ALL SELECT 'function ' || routine_catalog || '.' || routine_schema || '.' || routine_name FROM system.information_schema.routine_privileges
                    WHERE inherited_from = 'NONE' AND routine_catalog IN (SELECT catalog_name FROM uc_catalogs)
                  UNION ALL SELECT 'share ' || share_name FROM system.information_schema.share_recipient_privileges
                  UNION ALL SELECT 'connection ' || connection_name FROM system.information_schema.connection_privileges
                    WHERE inherited_from = 'NONE'
                  UNION ALL SELECT 'external location ' || external_location_name FROM system.information_schema.external_location_privileges
                    WHERE inherited_from = 'NONE'
                  UNION ALL SELECT 'credential ' || credential_name FROM system.information_schema.credential_privileges
                    WHERE inherited_from = 'NONE'
                ) p GROUP BY obj
      -- ABAC policies, by the securable each is defined on
      UNION ALL SELECT 'uc_policies_per_metastore', NULL, count(*) FROM policies HAVING v_policies_ok
      UNION ALL SELECT 'uc_policies_per_catalog', catalog_name, count(*) FROM policies
                WHERE on_securable_type = 'CATALOG' GROUP BY catalog_name
      UNION ALL SELECT 'uc_policies_per_schema', catalog_name || '.' || schema_name, count(*) FROM policies
                WHERE on_securable_type = 'SCHEMA' GROUP BY catalog_name, schema_name
      UNION ALL SELECT 'uc_policies_per_table', catalog_name || '.' || schema_name || '.' || securable_name, count(*) FROM policies
                WHERE on_securable_type = 'TABLE' GROUP BY catalog_name, schema_name, securable_name
      -- The limit applies to the TO and EXCEPT clauses each, so the larger one is what counts.
      UNION ALL SELECT 'uc_principals_per_policy',
                  coalesce(nullif(concat_ws('.', catalog_name, schema_name, securable_name), ''), 'metastore') || ' ' || policy_name,
                  greatest(coalesce(size(to_principals), 0), coalesce(size(except_principals), 0))
                FROM policies
    ),
  ranked AS (
    SELECT *, row_number() OVER (PARTITION BY limit_id ORDER BY usage_count DESC) AS rn FROM usage
    -- A per-parent limit with no parents left gets a 0 row, so latest_usage stops showing old rows.
    -- A skipped limit gets no row, so its previous rows stay (until they age out of latest_usage).
    UNION ALL
    SELECT id, CAST(NULL AS STRING), 0, 1
    FROM (SELECT explode(v_scanned_ids) AS id) ids
    WHERE id NOT IN (SELECT limit_id FROM usage)
      AND NOT (id = 'uc_connections_per_metastore' AND v_connections IS NULL)
      AND NOT (id IN ('uc_policies_per_metastore', 'uc_policies_per_catalog', 'uc_policies_per_schema',
                      'uc_policies_per_table', 'uc_principals_per_policy') AND NOT v_policies_ok)
  ),
  lim AS (
    SELECT limit_id,
           CASE v_cloud WHEN 'aws' THEN limit_aws WHEN 'azure' THEN limit_azure ELSE limit_gcp END AS limit_value
    FROM IDENTIFIER(v_prefix || '.limits_reference')
  ),
  -- Granted increases: one for this parent wins over one for every parent, which wins over the docs.
  ov AS (
    SELECT limit_id, parent_name, limit_value FROM IDENTIFIER(v_prefix || '.limit_overrides')
    QUALIFY row_number() OVER (PARTITION BY limit_id, parent_name ORDER BY granted_on DESC NULLS LAST) = 1
  )
  SELECT v_ts,
         CASE WHEN l.limit_id IS NULL
              THEN raise_error('limit-tracking: no limits_reference row for ' || u.limit_id || '; nothing written')
              ELSE u.limit_id END,
         v_cloud, u.parent_name, CAST(NULL AS STRING), u.usage_count,
         coalesce(op.limit_value, oa.limit_value, l.limit_value),
         round(100.0 * try_divide(u.usage_count, coalesce(op.limit_value, oa.limit_value, l.limit_value)), 2),
         current_user(), v_admin, 'information_schema',
         CASE WHEN coalesce(op.limit_value, oa.limit_value) IS NOT NULL THEN 'override' ELSE 'docs' END
  FROM ranked u
  LEFT JOIN lim l ON l.limit_id = u.limit_id
  LEFT JOIN ov op ON op.limit_id = u.limit_id AND op.parent_name = u.parent_name
  LEFT JOIN ov oa ON oa.limit_id = u.limit_id AND oa.parent_name IS NULL
  WHERE u.rn <= 100;

  IF v_skipped <> '' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      'limit-tracking: wrote the scan but skipped ' || v_skipped;
  END IF;
END;
