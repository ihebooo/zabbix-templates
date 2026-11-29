# zabbix-templates

[![CI](https://github.com/ihebooo/zabbix-templates/actions/workflows/ci.yml/badge.svg)](https://github.com/ihebooo/zabbix-templates/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

**Two small Zabbix 7.0 templates for things that cause real outages: TLS certificates that
expire, and PostgreSQL replication that silently falls behind.**

Every push imports both templates into a **real Zabbix 7.0 server** in CI, links them to hosts,
waits for real values (a live certificate, a PostgreSQL primary and hot standby) and checks that
an orphan replication slot really raises the alert.

| Template | File | Agent | What it watches |
|---|---|---|---|
| TLS certificates by Zabbix agent 2 | [`templates/tls_certificates_by_zabbix_agent2.yaml`](templates/tls_certificates_by_zabbix_agent2.yaml) | agent 2 (built-in key) | many endpoints per host: days left, validity, issuer |
| PostgreSQL replication by Zabbix agent | [`templates/postgresql_replication_by_zabbix_agent.yaml`](templates/postgresql_replication_by_zabbix_agent.yaml) | agent or agent 2 + [UserParameters](userparameters/userparameter_pg_replication.conf) | role, replay lag, standbys, inactive slots, retained WAL |

## Import

*Data collection → Templates → Import* → choose the `.yaml` file → *Import*.
Or with the API: `configuration.import` with `format: "yaml"` (see [`tests/e2e.sh`](tests/e2e.sh)).

## TLS certificates by Zabbix agent 2

Link it to any host with Zabbix agent 2 that can reach the endpoints (often the Zabbix server
or a proxy host itself), and list the endpoints in one macro:

```text
{$CERT.ENDPOINTS} = www.example.com, api.example.com:8443, mail.example.com:465
```

A discovery rule turns the list into one set of items per endpoint, so ten certificates do not
need ten hosts.

| Item (per endpoint) | From |
|---|---|
| raw data | `web.certificate.get[host,port]` (Zabbix agent 2, JSON, kept 1 day) |
| days left | `not_after` minus now, in days |
| validation result | `valid`, `invalid` or `valid-but-self-signed` |
| issuer | the CA that signed it (only stored when it changes, or once a day) |

| Trigger | Severity |
|---|---|
| expires in less than `{$CERT.EXPIRY.HIGH}` (7) days | High |
| expires in less than `{$CERT.EXPIRY.WARN}` (21) days — hidden while the High one is active | Warning |
| is not valid (expired, wrong name, untrusted, self-signed) | High |
| no data for `{$CERT.NODATA}` (3h) — endpoint down, DNS, firewall, handshake | Average |

21 days is on purpose: ACME clients (certbot, …) renew at 30 days left, so the warning means
the automatic renewal has failed for over a week.

| Macro | Default |
|---|---|
| `{$CERT.ENDPOINTS}` | `www.example.com:443` |
| `{$CERT.EXPIRY.WARN}` / `{$CERT.EXPIRY.HIGH}` | `21` / `7` |
| `{$CERT.CHECK.INTERVAL}` / `{$CERT.DISCOVERY.INTERVAL}` | `1h` / `1h` |
| `{$CERT.NODATA}` | `3h` |

## PostgreSQL replication by Zabbix agent

Link it to each PostgreSQL server, primary and standbys alike — the template works out the role.

### Setup on the database server

1. A read-only monitoring login:

   ```sql
   CREATE ROLE zbx_monitor LOGIN PASSWORD '...' CONNECTION LIMIT 5;
   GRANT pg_monitor TO zbx_monitor;
   ```

   and in `pg_hba.conf`: `host  postgres  zbx_monitor  127.0.0.1/32  scram-sha-256`
   (then `SELECT pg_reload_conf();`).
2. The password for the agent, in the home of the `zabbix` user:

   ```bash
   echo '127.0.0.1:5432:postgres:zbx_monitor:...' | sudo -u zabbix tee ~zabbix/.pgpass >/dev/null
   sudo chmod 600 ~zabbix/.pgpass
   ```

3. `psql` installed, and the UserParameters for the agent:

   ```bash
   sudo cp userparameters/userparameter_pg_replication.conf /etc/zabbix/zabbix_agentd.d/   # agent
   # or /etc/zabbix/zabbix_agent2.d/ for agent 2
   sudo systemctl restart zabbix-agent
   zabbix_agentd -t 'pg.repl.is_standby[127.0.0.1,5432,zbx_monitor,postgres]'           # -> [t|0] on a primary
   ```

### Items and triggers

| Item | Meaning |
|---|---|
| role | 0 = primary, 1 = standby (value map) |
| replication lag | standby: seconds since the last replayed transaction; 0 when everything received is replayed (an idle primary is not lag) |
| streaming standbys | rows in `pg_stat_replication` with state `streaming` |
| inactive replication slots | slots nobody uses — they keep WAL forever |
| WAL retained by slots | largest amount of WAL one slot holds back |

| Trigger | Severity |
|---|---|
| standby more than `{$PG.REPL.LAG.HIGH}` (15m) behind, for 5 minutes | High |
| standby more than `{$PG.REPL.LAG.WARN}` (5m) behind — hidden while the High one is active | Warning |
| a replication slot inactive for `{$PG.REPL.SLOT.INACTIVE.TIME}` (15m) | Warning |
| a slot retains more than `{$PG.REPL.SLOT.RETAINED.MAX}` (10G) of WAL — `pg_wal` will fill the disk | High |
| no replication data for `{$PG.REPL.NODATA}` (10m) — PostgreSQL down, wrong login, psql missing | Average |
| role changed (failover or switchover) — close it by hand once checked | Info |

Connection macros: `{$PG.HOST}` (`127.0.0.1`), `{$PG.PORT}` (`5432`), `{$PG.USER}`
(`zbx_monitor`), `{$PG.DB}` (`postgres`); interval `{$PG.REPL.INTERVAL}` (`1m`).

The queries are read-only and need nothing beyond `pg_monitor`. They are in
[`userparameters/userparameter_pg_replication.conf`](userparameters/userparameter_pg_replication.conf),
one line each, so you can read exactly what runs on your server.

## How it is tested

| Job | What it proves |
|---|---|
| lint | ShellCheck, and [`tests/validate.py`](tests/validate.py): UUIDv4 format and uniqueness, every trigger points at an item of its own template, every macro is defined, every UserParameter exists |
| zabbix | [`tests/compose.yaml`](tests/compose.yaml) starts Zabbix server + frontend 7.0, agent 2 with psql, and a PostgreSQL 16 primary with a hot standby. The UserParameters are run on the agent, then [`tests/e2e.sh`](tests/e2e.sh) imports both templates twice, creates hosts, waits for real values (github.com's certificate, both PostgreSQL roles, lag, standbys, slots) and creates an orphan slot to check the alert fires |

## Related

- [monitoring-in-a-box](https://github.com/ihebooo/monitoring-in-a-box) — the same alerts with Prometheus and Grafana
- [linux-ops-runbooks](https://github.com/ihebooo/linux-ops-runbooks) — runbooks for certificate renewal and PostgreSQL standbys

## License

[MIT](LICENSE)
