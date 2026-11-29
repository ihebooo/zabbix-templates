# Zabbix agent 2 with psql and the PostgreSQL replication UserParameters, for the CI test bench.
FROM zabbix/zabbix-agent2:alpine-7.0-latest
USER root
RUN apk add --no-cache postgresql-client
# The image's include directory is not the one the packages use; put the file in both,
# then show which directory the generated agent configuration includes.
COPY userparameters/userparameter_pg_replication.conf /etc/zabbix/zabbix_agentd.d/
COPY userparameters/userparameter_pg_replication.conf /etc/zabbix/zabbix_agent2.d/
USER 1997
