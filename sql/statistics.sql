\set ON_ERROR_STOP on
\pset null '(нет)'
\echo 'Таблицы и витрины retail: heap, индексы, полный размер'
SELECT
    c.relname AS relation,
    pg_size_pretty(pg_relation_size(c.oid)) AS heap,
    pg_size_pretty(pg_indexes_size(c.oid)) AS indexes,
    pg_size_pretty(pg_total_relation_size(c.oid)) AS total,
    pg_total_relation_size(c.oid) AS total_bytes
FROM pg_class AS c
JOIN pg_namespace AS n ON n.oid = c.relnamespace
WHERE n.nspname = 'retail' AND c.relkind IN ('r', 'm')
ORDER BY total_bytes DESC, relation;

\echo 'Счётчики таблиц и витрин retail'
SELECT
    relname, seq_scan, idx_scan, n_live_tup, n_dead_tup,
    n_tup_ins, n_tup_upd, n_tup_del, last_analyze, last_autoanalyze
FROM pg_stat_user_tables
WHERE schemaname = 'retail'
ORDER BY relname;

\echo 'Использование и размер индексов retail'
SELECT
    s.relname, s.indexrelname, s.idx_scan, s.last_idx_scan,
    s.idx_tup_read, s.idx_tup_fetch, io.idx_blks_hit, io.idx_blks_read,
    pg_size_pretty(pg_relation_size(s.indexrelid)) AS size
FROM pg_stat_user_indexes AS s
JOIN pg_statio_user_indexes AS io USING (indexrelid)
WHERE s.schemaname = 'retail'
ORDER BY s.idx_scan DESC, s.indexrelname;

SELECT
    COALESCE((
        SELECT n.nspname
        FROM pg_extension AS e
        JOIN pg_namespace AS n ON n.oid = e.extnamespace
        WHERE e.extname = 'pg_stat_statements'
    ), '') AS pgss_schema,
    EXISTS (SELECT FROM pg_extension WHERE extname = 'pg_stat_statements') AS pgss_ready
\gset

\if :pgss_ready
    \echo 'Период сбора pg_stat_statements'
    SELECT stats_reset, dealloc FROM :"pgss_schema".pg_stat_statements_info;

    \echo 'Частые запросы текущей БД'
    SELECT
        userid::regrole AS role, queryid, calls, rows,
        round(mean_exec_time::numeric, 3) AS mean_ms,
        shared_blks_hit, shared_blks_read,
        left(regexp_replace(query, '[[:space:]]+', ' ', 'g'), 300) AS query_excerpt
    FROM :"pgss_schema".pg_stat_statements
    WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
    ORDER BY calls DESC, total_exec_time DESC, queryid
    LIMIT 15;

    \echo 'Запросы текущей БД по общему времени выполнения'
    SELECT
        userid::regrole AS role, queryid, calls,
        round(total_exec_time::numeric, 3) AS total_ms,
        round(mean_exec_time::numeric, 3) AS mean_ms,
        shared_blks_read, temp_blks_written,
        left(regexp_replace(query, '[[:space:]]+', ' ', 'g'), 300) AS query_excerpt
    FROM :"pgss_schema".pg_stat_statements
    WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
    ORDER BY total_exec_time DESC, calls DESC, queryid
    LIMIT 15;
\else
    \echo 'Для статистики запросов нужно загрузить и создать расширение pg_stat_statements. См. docs/administration.md.'
\endif
