# Zabbix agent 2 with psql and the PostgreSQL replication UserParameters, for the CI test bench.
FROM zabbix/zabbix-agent2:alpine-7.0-latest
USER root
RUN apk add --no-cache postgresql-client
COPY userparameters/userparameter_pg_replication.conf /etc/zabbix/zabbix_agent2.d/
USER 1997
