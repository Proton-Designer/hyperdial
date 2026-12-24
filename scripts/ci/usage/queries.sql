-- name: database
select pg_database_size(current_database()) as bytes, current_setting('server_version') as version, now() as now;
-- name: schemas
select n.nspname, sum(pg_total_relation_size(c.oid))::bigint as bytes from pg_class c join pg_namespace n on n.oid = c.relnamespace where c.relkind in ('r','m','p') group by 1 order by 2 desc limit 15;
-- name: tables
select n.nspname || '.' || c.relname as rel, pg_total_relation_size(c.oid) as total, pg_relation_size(c.oid) as heap, pg_indexes_size(c.oid) as idx, c.reltuples::bigint as est_rows, s.n_live_tup as live, s.n_dead_tup as dead, s.n_tup_ins as ins, s.n_tup_upd as upd, s.n_tup_del as del, s.last_autovacuum, s.last_vacuum from pg_class c join pg_namespace n on n.oid = c.relnamespace left join pg_stat_all_tables s on s.relid = c.oid where c.relkind in ('r','m') order by 2 desc limit 40;
-- name: indexes
select indexrelid::regclass::text as idx, relid::regclass::text as rel, pg_relation_size(indexrelid) as bytes, idx_scan from pg_stat_all_indexes order by 3 desc limit 25;
-- name: cron_jobs
select jobid, jobname, schedule, active from cron.job order by jobid;
-- name: cron_runs
select jobid, status, count(*) as n, min(start_time) as first, max(start_time) as last from cron.job_run_details group by 1, 2 order by 3 desc;
-- name: pg_net
select count(*) as n, min(created) as first, max(created) as last, (select count(*) from net.http_request_queue) as queued from net._http_response;
-- name: log_settings
select name, setting, unit from pg_settings where name in ('log_statement','log_min_duration_statement','log_min_messages','log_connections','log_disconnections','log_autovacuum_min_duration','pgaudit.log','cron.log_statement','cron.log_run','default_transaction_read_only') order by 1;
