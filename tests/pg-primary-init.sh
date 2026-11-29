#!/usr/bin/env bash
# Runs once when the test primary is created: a replication login for the standby
# and the read-only monitoring login the template uses (replicated to the standby).
set -euo pipefail

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" <<'SQL'
CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD 'replicator';
CREATE ROLE zbx_monitor WITH LOGIN PASSWORD 'zbx-ci-only' CONNECTION LIMIT 5;
GRANT pg_monitor TO zbx_monitor;
SQL

echo "host replication replicator all scram-sha-256" >> "$PGDATA/pg_hba.conf"
