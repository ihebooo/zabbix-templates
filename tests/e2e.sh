#!/usr/bin/env bash
# End-to-end test against the bench in tests/compose.yaml:
#   1. import both templates into a real Zabbix 7.0 (twice: the second import must be a no-op update)
#   2. create hosts that use them, with short intervals
#   3. wait until real values arrive and check them
#   4. create an orphan replication slot and check the alert fires
# Needs: curl, jq, docker compose. Exit 0 = all good.
#
# Zabbix macros such as '{$CERT.ENDPOINTS}' are single-quoted on purpose (no shell expansion).
# shellcheck disable=SC2016
set -euo pipefail
cd "$(dirname "$0")/.."

API=${ZABBIX_API:-http://127.0.0.1:8080/api_jsonrpc.php}
TOKEN=""
fail() { echo "FAIL: $*" >&2; exit 1; }

# api METHOD PARAMS_JSON -> prints .result, fails on .error
api() {
    local hdr=(-H 'Content-Type: application/json-rpc')
    [ -n "$TOKEN" ] && hdr+=(-H "Authorization: Bearer $TOKEN")
    local out
    out=$(jq -nc --arg m "$1" --argjson p "$2" '{jsonrpc:"2.0", method:$m, params:$p, id:1}' \
          | curl -fsS "${hdr[@]}" --data-binary @- "$API")
    if jq -e '.error' >/dev/null <<<"$out"; then
        echo "API error in $1: $(jq -c .error <<<"$out")" >&2
        return 1
    fi
    jq -c '.result' <<<"$out"
}

echo "== waiting for the Zabbix API"
for _ in $(seq 1 90); do
    api apiinfo.version '{}' >/dev/null 2>&1 && break
    sleep 2
done
VERSION=$(api apiinfo.version '{}' | jq -r .)
echo "Zabbix $VERSION"
TOKEN=$(api user.login '{"username":"Admin","password":"zabbix"}' | jq -r .)

echo "== importing templates"
RULES='{
  "template_groups": {"createMissing": true, "updateExisting": true},
  "templates":       {"createMissing": true, "updateExisting": true},
  "items":           {"createMissing": true, "updateExisting": true, "deleteMissing": true},
  "triggers":        {"createMissing": true, "updateExisting": true, "deleteMissing": true},
  "discoveryRules":  {"createMissing": true, "updateExisting": true, "deleteMissing": true},
  "valueMaps":       {"createMissing": true, "updateExisting": true, "deleteMissing": true}
}'
for pass in 1 2; do
    for f in templates/*.yaml; do
        api configuration.import "$(jq -n --rawfile src "$f" --argjson rules "$RULES" \
            '{format: "yaml", source: $src, rules: $rules}')" >/dev/null || fail "import of $f (pass $pass)"
        echo "imported $f (pass $pass)"
    done
done

tid() { api template.get "$(jq -nc --arg n "$1" '{output:["templateid"], filter:{host:[$n]}}')" | jq -r '.[0].templateid'; }
TLS_T=$(tid 'TLS certificates by Zabbix agent 2')
PG_T=$(tid 'PostgreSQL replication by Zabbix agent')
[ "$TLS_T" != null ] && [ "$PG_T" != null ] || fail "templates not found after import"

count() { api "$1" "$(jq -nc --arg t "$2" '{templateids:[$t], countOutput:true}')" | jq -r .; }
echo "TLS template:  $(count discoveryrule.get "$TLS_T") discovery rule, $(count itemprototype.get "$TLS_T") item prototypes, $(count triggerprototype.get "$TLS_T") trigger prototypes"
echo "PG template:   $(count item.get "$PG_T") items, $(count trigger.get "$PG_T") triggers"
[ "$(count discoveryrule.get "$TLS_T")" = 1 ] && [ "$(count itemprototype.get "$TLS_T")" = 4 ] \
    && [ "$(count triggerprototype.get "$TLS_T")" = 4 ] || fail "TLS template content"
[ "$(count item.get "$PG_T")" = 5 ] && [ "$(count trigger.get "$PG_T")" = 6 ] || fail "PG template content"

echo "== creating test hosts"
GID=$(api hostgroup.create '{"name":"CI"}' | jq -r '.groupids[0]')
# mkhost NAME TEMPLATEID MACROS_JSON -> hostid ; all hosts poll the same agent container
mkhost() {
    api host.create "$(jq -nc --arg h "$1" --arg g "$GID" --arg t "$2" --argjson m "$3" '{
        host: $h, groups: [{groupid: $g}], templates: [{templateid: $t}], macros: $m,
        interfaces: [{type: 1, main: 1, useip: 0, ip: "", dns: "agent", port: "10050"}]}')" \
      | jq -r '.hostids[0]'
}
m() { jq -nc '$ARGS.positional as $a | [range(0; $a | length; 2) | {macro: $a[.], value: $a[. + 1]}]' --args "$@"; }

H_TLS=$(mkhost ci-tls "$TLS_T" "$(m '{$CERT.ENDPOINTS}' 'github.com:443, example.com' \
    '{$CERT.DISCOVERY.INTERVAL}' 20s '{$CERT.CHECK.INTERVAL}' 20s)")
PGM=(\{\$PG.USER\} zbx_monitor \{\$PG.DB\} postgres \{\$PG.REPL.INTERVAL\} 15s \{\$PG.REPL.SLOT.INACTIVE.TIME\} 30s)
H_PRI=$(mkhost ci-pg-primary "$PG_T" "$(m '{$PG.HOST}' pg-primary "${PGM[@]}")")
H_STB=$(mkhost ci-pg-standby "$PG_T" "$(m '{$PG.HOST}' pg-standby "${PGM[@]}")")
echo "hosts: tls=$H_TLS primary=$H_PRI standby=$H_STB"

# value HOSTID KEY_SUBSTRING -> lastvalue once the item has data, "" otherwise
value() {
    api item.get "$(jq -nc --arg h "$1" --arg k "$2" \
        '{hostids:[$h], search:{key_:$k}, output:["key_","lastvalue","lastclock","state","error"]}')" \
      | jq -r '[.[] | select(.lastclock != "0")][0].lastvalue // ""'
}
# wait_value HOSTID KEY_SUBSTRING -> waits up to 4 minutes
wait_value() {
    local v=""
    for _ in $(seq 1 80); do
        v=$(value "$1" "$2"); [ -n "$v" ] && { echo "$v"; return 0; }
        sleep 3
    done
    echo "no data for $2 on host $1; items:" >&2
    api item.get "$(jq -nc --arg h "$1" '{hostids:[$h], output:["key_","state","error","lastclock"]}')" | jq . >&2
    return 1
}

echo "== waiting for real data"
days=$(wait_value "$H_TLS" 'tls.cert.days_left[github.com,443]') || fail "certificate days left"
valid=$(wait_value "$H_TLS" 'tls.cert.validation[github.com,443]') || fail "certificate validation"
issuer=$(wait_value "$H_TLS" 'tls.cert.issuer[github.com,443]') || fail "certificate issuer"
ex=$(wait_value "$H_TLS" 'tls.cert.days_left[example.com,443]') || fail "default port 443"
echo "github.com: ${days} days left, ${valid}, issuer: ${issuer}"
echo "example.com: ${ex} days left (port 443 by default)"
awk -v d="$days" 'BEGIN{exit !(d > 0 && d < 400)}' || fail "days left out of range: $days"
[ "$valid" = valid ] || fail "validation result: $valid"

role_p=$(wait_value "$H_PRI" pg.repl.is_standby) || fail "primary role"
role_s=$(wait_value "$H_STB" pg.repl.is_standby) || fail "standby role"
lag=$(wait_value "$H_STB" pg.repl.lag_seconds) || fail "standby lag"
stb=$(wait_value "$H_PRI" pg.repl.standbys) || fail "streaming standbys"
slots=$(wait_value "$H_PRI" pg.repl.slots_inactive) || fail "inactive slots"
ret=$(wait_value "$H_PRI" pg.repl.slots_retained_bytes) || fail "retained WAL"
echo "primary: role=$role_p standbys=$stb inactive_slots=$slots retained=${ret}B"
echo "standby: role=$role_s lag=${lag}s"
[ "$role_p" = 0 ] && [ "$role_s" = 1 ] || fail "roles"
[ "$stb" = 1 ] || fail "expected 1 streaming standby, got $stb"
[ "$slots" = 0 ] || fail "expected no inactive slot, got $slots"

echo "== orphan replication slot must raise the alert"
docker compose -f tests/compose.yaml exec -T pg-primary \
    psql -qAtX -U postgres -c "SELECT pg_create_physical_replication_slot('ci_orphan', true)" >/dev/null
fired=""
for _ in $(seq 1 60); do
    fired=$(api problem.get "$(jq -nc --arg h "$H_PRI" '{hostids:[$h], output:["name","severity"]}')" \
            | jq -r '.[] | select(.name | test("replication slot inactive")) | .name')
    [ -n "$fired" ] && break
    sleep 3
done
[ -n "$fired" ] || fail "inactive slot alert did not fire"
echo "problem raised: $fired"
# real certificates may be close to renewal, so only "not valid" / "no data" count as failures here
open=$(api problem.get "$(jq -nc --arg h "$H_TLS" '{hostids:[$h], output:["name"]}')" \
       | jq -r '.[].name | select(test("not valid|no data"))')
[ -z "$open" ] || fail "unexpected problems on the TLS host: $open"

echo "OK: both templates import cleanly and work end to end on Zabbix $VERSION"
