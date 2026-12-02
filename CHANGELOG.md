# Changelog

Format: [Keep a Changelog](https://keepachangelog.com/) · versions: [Semantic Versioning](https://semver.org/).

## [0.1.0] — 2026-12-02

First release. Templates for Zabbix 7.0.

### Added
- **TLS certificates by Zabbix agent 2**: discovers every `host:port` in `{$CERT.ENDPOINTS}` and,
  for each one, collects days left, validation result and issuer. Triggers: expires in under 21 days
  (warning) and 7 days (high), certificate not valid, no data.
- **PostgreSQL replication by Zabbix agent**: role (primary/standby), connected standbys, replay lag
  in bytes and seconds, inactive replication slots; six triggers. UserParameters in
  `userparameters/userparameter_pg_replication.conf`.
- CI: YAML validation, then a real Zabbix 7.0 server, a PostgreSQL primary and a standby in Docker
  Compose. Both templates are imported through the API, and CI checks that the alerts fire.

[0.1.0]: https://github.com/ihebooo/zabbix-templates/releases/tag/v0.1.0
