#!/usr/bin/env bash
source "$(dirname "$0")/_common.sh"
require_cluster

errors=0
fail() { red "  ✗ $*"; errors=$((errors + 1)); }
ok()   { green "  ✓ $*"; }
note() { yellow "  ! $*"; }
expect() {
  local description="$1"; shift
  if "$@" >/dev/null 2>&1; then ok "$description"; else fail "$description"; fi
}

domain="$(local_value domain)"
address="$(local_value tailscaleIP)"
site="https://${domain}"
signin="https://${domain}:8443"

http_status() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@" || true; }
redirect_to() { curl -s -o /dev/null -w '%{redirect_url}' --max-time 10 "$@" || true; }
contains() { [[ "$1" == *"$2"* ]]; }
equals() { [[ "$1" == "$2" ]]; }
not() { ! "$@"; }
inside() { k exec deploy/caddy -c caddy -- wget -q -T 5 -O - "$@" 2>/dev/null || true; }
toolbox_token() {
  k exec deploy/caddy -c caddy -- wget -q -T 10 -O - --header 'Content-Type: application/json' \
    --post-data '{"username":"verify"}' http://agent-toolbox:8001/auth/token 2>/dev/null |
    jq -r '.access_token // empty' 2>/dev/null || true
}
toolbox_bearer=""
mcp_tools() {
  k exec deploy/caddy -c caddy -- wget -q -T 20 -O - \
    --header 'Content-Type: application/json' --header 'Accept: application/json, text/event-stream' \
    --header "Authorization: Bearer ${toolbox_bearer}" \
    --post-data '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "http://agent-toolbox:8001/mcp${1:-}" 2>/dev/null || true
}
mcp_without_token() {
  k exec deploy/caddy -c caddy -- wget -q -T 20 -O /dev/null \
    --header 'Content-Type: application/json' --header 'Accept: application/json, text/event-stream' \
    --post-data '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' "http://agent-toolbox:8001/mcp${1:-}" 2>&1 || true
}
series() { inside "http://prometheus:9090/api/v1/query?query=$(jq -rn --arg q "$1" '$q | @uri')" | jq -r '.data.result | length' 2>/dev/null || echo 0; }
value() { inside "http://prometheus:9090/api/v1/query?query=$(jq -rn --arg q "$1" '$q | @uri')" | jq -r '.data.result[0].value[1] // empty' 2>/dev/null || true; }
positive() { [[ "$1" =~ ^[0-9]+$ ]] && (( $1 > 0 )); }
psql_in() { local database="$1"; shift; k exec -i "$(postgres_primary)" -c postgres -- psql -d "$database" -X -q -tA -v ON_ERROR_STOP=1 "$@"; }
psql_homelab() { psql_in homelab "$@"; }
can_reach() {
  k exec "deploy/$1" -c "$1" -- python -c \
    "import socket, sys; socket.create_connection((sys.argv[1], int(sys.argv[2])), 3)" "$2" "$3" >/dev/null 2>&1
}
node_can_reach() {
  k exec "deploy/$1" -c "$1" -- node -e \
    "require('net').connect(+process.argv[2], process.argv[1]).setTimeout(3000, () => process.exit(1))
       .on('connect', () => process.exit(0)).on('error', () => process.exit(1))" "$2" "$3" >/dev/null 2>&1
}

echo "==> platform: operators and pods"
expect "the PostgreSQL operator runs (cnpg-system)" kubectl -n cnpg-system wait --for=condition=Available deploy --all --timeout=10s
expect "Reloader runs: pods restart when their Secrets change (reloader)" kubectl -n reloader wait --for=condition=Available deploy --all --timeout=10s
not_ready="$(k get pods --field-selector=status.phase!=Succeeded \
  -o jsonpath='{range .items[*]}{.metadata.name}{" "}{range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' |
  awk '$2 != "True" { print $1 }' | paste -sd ' ' -)"
expect "every pod in namespace $NAMESPACE is Ready${not_ready:+ (not ready: $not_ready)}" equals "$not_ready" ""

echo "==> repository: PostgreSQL, PostgREST, MongoDB"
expect "PostgreSQL is Ready" \
  equals "$(k get clusters.postgresql.cnpg.io postgres -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)" "True"
expect "its roles match their declaration" \
  equals "$(k get clusters.postgresql.cnpg.io postgres -o jsonpath='{.status.managedRolesStatus.cannotReconcile}' 2>/dev/null)" ""
roles="$(psql_homelab -c "SELECT string_agg(rolname || ':' || rolcanlogin::int || rolsuper::int || rolbypassrls::int, ' ' ORDER BY rolname)
  FROM pg_roles WHERE rolname IN ('agent_runtime', 'keycloak', 'notification_service', 'postgrest', 'tasker_service')" 2>/dev/null || true)"
expect "agent_runtime, keycloak, notification_service, postgrest and tasker_service log in without superuser rights" \
  equals "$roles" "agent_runtime:100 keycloak:100 notification_service:100 postgrest:100 tasker_service:100"
for database in keycloak agent-runtime; do
  expect "the ${database} database exists" \
    equals "$(k get databases.postgresql.cnpg.io "postgres-${database}" -o jsonpath='{.status.applied}' 2>/dev/null)" "true"
done
files="$(ls repository/db-migrate/migrations/*.sql | wc -l | tr -d ' ')"
applied="$(psql_homelab -c 'SELECT count(*) FROM public.schema_migrations' 2>/dev/null || true)"
expect "every migration is applied ($applied of $files)" equals "$applied" "$files"
expect "MongoDB answers" \
  equals "$(k exec mongodb-0 -- mongosh --quiet --eval "db.adminCommand('ping').ok" 2>/dev/null || true)" "1"
mongo_image="$(k get statefulset mongodb -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null || true)"
expect "MongoDB runs 7.0 (${mongo_image:-no mongodb StatefulSet})" contains "$mongo_image" "mongo:7.0"
for db in postgres mongodb; do
  expect "the nightly $db backup is scheduled" k get cronjob "backups-$db"
  last="$(k get cronjob "backups-$db" -o jsonpath='{.status.lastSuccessfulTime}' 2>/dev/null || true)"
  if [[ -z "$last" ]]; then
    note "no $db backup has run yet (make backup runs one now)"
  else
    age=$(( $(date +%s) - $(date -d "$last" +%s) ))
    expect "the last $db backup is less than 26 hours old ($last)" test "$age" -lt 93600
  fi
done

echo "==> message-broker: Kafka, Kafka UI"
expect "Kafka answers" k exec kafka-0 -- /opt/kafka/bin/kafka-broker-api-versions.sh --bootstrap-server localhost:9092
expect "Kafka UI is up" contains "$(inside http://kafka-ui:8080/actuator/health)" '"UP"'

echo "==> observability: Prometheus, Loki, Tempo, Alloy, Grafana"
targets="$(inside http://prometheus:9090/api/v1/targets)"
down="$(jq -r '[.data.activeTargets[] | select(.health != "up") | .labels.job] | unique | join(" ")' <<<"$targets" 2>/dev/null || echo "?")"
expect "every Prometheus target is up${down:+ (down: $down)}" equals "$down" ""
jobs="$(jq -r '[.data.activeTargets[].labels.job] | unique | join(" ")' <<<"$targets" 2>/dev/null || true)"
for job in prometheus postgres postgrest loki tempo alloy grafana mongodb-exporter llama-cpp; do
  expect "Prometheus scrapes $job" contains " $jobs " " $job "
done
twice="$(jq -r '[.data.activeTargets[].scrapeUrl] | group_by(.) | map(select(length > 1) | .[0]) | join(" ")' <<<"$targets" 2>/dev/null || echo "?")"
expect "Prometheus scrapes each endpoint once${twice:+ (twice: $twice)}" equals "$twice" ""
expect "Alloy sends the server's metrics" positive "$(series node_memory_MemTotal_bytes)"
expect "Alloy sends the server's network traffic (its own network, not a pod's)" \
  positive "$(series 'node_network_receive_bytes_total{device=~"en.*|wl.*|eth.*"}')"
expect "Alloy sends every container's metrics" \
  positive "$(series 'container_memory_working_set_bytes{namespace="homelab", container="caddy"}')"
expect "Alloy sends Kafka's metrics" positive "$(series 'up{job="kafka"} == 1 and on() kafka_brokers > 0')"
expect "the server's and Kafka's metrics arrive once (no duplicate series)" \
  equals "$(series 'count(node_memory_MemTotal_bytes) > 1 or count by (topic, partition) (kafka_topic_partition_current_offset) > 1')" "0"
otlp_pods="$(k exec deploy/caddy -c caddy -- wget -S -q -O /dev/null --header 'Content-Type: application/json' \
  --post-data '{}' http://alloy:4318/v1/logs 2>&1 || true)"
expect "Alloy takes OTLP from the pods (alloy:4318)" contains "$otlp_pods" " 200 "
expect "Alloy takes OTLP from the tailnet (${address}:4318)" \
  equals "$(http_status -H 'Content-Type: application/json' -d '{}' "http://${address}:4318/v1/logs")" "200"
logs="$(inside "http://loki:3100/loki/api/v1/query?query=$(jq -rn '"sum(count_over_time({namespace=\"homelab\"}[10m]))" | @uri')" |
  jq -r '.data.result[0].value[1] // 0' 2>/dev/null || echo 0)"
expect "Loki receives the pods' logs ($logs lines in 10 minutes)" positive "${logs%%.*}"
expect "Tempo is ready" equals "$(inside http://tempo:3200/ready)" "ready"
expect "Grafana is up" contains "$(inside http://grafana:3000/api/health)" '"database": "ok"'

echo "==> storage: every volume persistent, retention applied"
expect "the data volumes are bound (Prometheus, Loki, Tempo, Alloy, Grafana)" \
  k wait --for=jsonpath='{.status.phase}'=Bound --timeout=10s \
  pvc/data-data-prometheus-0 pvc/data-data-loki-0 pvc/data-data-tempo-0 pvc/alloy-data pvc/grafana-data
expect "Prometheus has a time and a size limit" \
  positive "$(series 'prometheus_tsdb_retention_limit_seconds > 0 and prometheus_tsdb_retention_limit_bytes > 0')"
expect "Prometheus drops data past its time limit (oldest sample)" \
  positive "$(series 'time() - prometheus_tsdb_lowest_timestamp / 1000 < prometheus_tsdb_retention_limit_seconds * 1.1 + 86400')"
expect "Prometheus stays under its size limit" \
  positive "$(series 'prometheus_tsdb_storage_blocks_bytes < prometheus_tsdb_retention_limit_bytes')"
loki_retention="$(value 'max(loki_compactor_apply_retention_last_successful_run_timestamp_seconds) > 0')"
if [[ -z "$loki_retention" ]]; then
  note "Loki's compactor hasn't applied its retention yet (every 10 minutes once started)"
else
  expect "Loki's compactor applied its retention less than an hour ago" \
    test "$(( $(date +%s) - ${loki_retention%%.*} ))" -lt 3600
fi
if [[ "$(value 'sum(tempodb_retention_duration_seconds_count) > 0')" == "" ]]; then
  note "Tempo hasn't applied its retention yet (every few minutes once started)"
else
  expect "Tempo applies its retention without errors" equals "$(value 'sum(tempodb_retention_errors_total)')" "0"
fi

echo "==> gateway: Caddy, Keycloak, oauth2-proxy"
expect "HTTPS answers with a trusted certificate ($site)" \
  equals "$(curl -fsS --max-time 10 "$site/healthz" 2>/dev/null || true)" "OK"
expect "plain HTTP is refused" equals "$(http_status "http://${domain}:443/")" "400"
bindings="$(kubectl get pods -A -o json | jq -r '.items[] | select(.spec.hostNetwork != true) | .spec.containers[].ports[]? | select(.hostPort) | "\(.hostIP // ""):\(.hostPort)"' | sort -u)"
others="$(grep -v "^${address}:" <<<"$bindings" | paste -sd ' ' - || true)"
expect "every published port listens on the Tailscale address ${address} only${others:+ (also: $others)}" equals "$others" ""
expect "signed out, the APIs answer 401: health" equals "$(http_status "$site/api/health/caddy")" "401"
expect "signed out, the APIs answer 401: Tasker" equals "$(http_status "$site/api/tasker/v1/workflows")" "401"
expect "signed out, the APIs answer 401: agent" equals "$(http_status "$site/api/agent/v1/models")" "401"
for api in prometheus/api/v1/targets loki/loki/api/v1/labels tempo/api/search/tags alloy/api/v0/web/components \
  kafka/api/clusters llm/running toolbox/mcp account/ kube/api/v1/namespaces; do
  expect "signed out, the APIs answer 401: /api/${api%%/*}" equals "$(http_status "$site/api/$api")" "401"
done
expect "kube-api reaches the Kubernetes API" equals "$(inside http://kube-api:8001/readyz)" "ok"
expect "only Caddy and Headlamp reach kube-api" not can_reach agent-supervisor kube-api 8001
expect "Headlamp answers" contains "$(inside http://headlamp:4466/)" "Headlamp"
for port in 9090 8080 12345 3100 3200 6274 4466 8100; do
  expect "port $port sends signed-out visitors to the sign-in page" \
    contains "$(redirect_to "https://${domain}:${port}/")" "$site/oauth2/sign_in"
done
expect "Grafana answers over HTTPS" equals "$(http_status "https://${domain}:3000/api/health")" "200"
expect "Grafana signs in with Keycloak" \
  contains "$(redirect_to "https://${domain}:3000/login/generic_oauth")" "$signin/realms/homelab/protocol/openid-connect/auth"
expect "the LLM playground sends signed-out visitors to the sign-in page" \
  contains "$(redirect_to "https://${domain}:8090/ui")" "$site/oauth2/sign_in"
expect "the LLM API refuses calls without the API key or a session (401)" \
  equals "$(http_status "https://${domain}:8090/v1/models")" "401"
llm_with_key="$(printf 'header = "Authorization: Bearer %s"\n' \
  "$(k get secret llm-gateway -o jsonpath='{.data.api-key}' | base64 -d)" |
  curl -s -o /dev/null -w '%{http_code}' --max-time 10 -K - "https://${domain}:8090/v1/models" || true)"
expect "the LLM API accepts the API key" equals "$llm_with_key" "200"
expect "inside the cluster, the Tailscale name reaches the gateway (sign-in checks need it)" \
  k exec deploy/caddy -c caddy -- wget -q -T 5 -O /dev/null "$signin/realms/homelab/.well-known/openid-configuration"
issuer="$(curl -fsS --max-time 10 "$signin/realms/homelab/.well-known/openid-configuration" 2>/dev/null |
  jq -r .issuer 2>/dev/null || true)"
expect "Keycloak publishes the realm at $signin/realms/homelab" equals "$issuer" "$signin/realms/homelab"
expect "the Keycloak admin console is blocked" equals "$(http_status "$signin/admin/")" "403"
expect "the last Keycloak realm sync succeeded" \
  equals "$(k get job keycloak-sync -o jsonpath='{.status.succeeded}' 2>/dev/null)" "1"
realm="$(kcadm get realms/homelab --fields passwordPolicy,bruteForceProtected,registrationAllowed 2>/dev/null |
  jq -r '"policy=\(.passwordPolicy) brute_force=\(.bruteForceProtected) registration=\(.registrationAllowed)"' 2>/dev/null || true)"
expect "passwords expire after 90 days" contains "$realm" "forceExpiredPasswordChange(90)"
expect "passwords need 12 characters and differ from the last 5" contains "$realm" "length(12) and passwordHistory(5)"
expect "repeated wrong passwords lock the account" contains "$realm" "brute_force=true"
expect "nobody can register an account from the web" contains "$realm" "registration=false"
roles="$(kcadm get roles -r homelab --fields name --format csv --noquotes 2>/dev/null || true)"
missing="$(grep -vxF -f <(printf '%s\n' "$roles") gateway/keycloak/pages.txt | tr '\n' ' ')"
expect "every homelab-ui page has its role${missing:+ (missing: $missing)}" equals "$missing" ""
admin_grants="$(kcadm get roles/admin/composites/clients/"$(kcadm get clients -r homelab -q clientId=realm-management --fields id --format csv --noquotes 2>/dev/null)" -r homelab --fields name --format csv --noquotes 2>/dev/null | sort | tr '\n' ' ' || true)"
expect "the admin role can manage accounts from homelab-ui" equals "$admin_grants" "manage-users query-users view-users "
expect "accounts can keep their own theme" \
  contains "$(kcadm get users/profile -r homelab 2>/dev/null || true)" '"unmanagedAttributePolicy" : "ENABLED"'
expect "the People API refuses signed-out callers (401)" equals "$(http_status "$site/api/people/users")" "401"

echo "==> llm: LLM, llm-sd, MCP Inspector"
expect "the LLM serves qwen3-8b (always on)" contains "$(inside http://llm:8080/v1/models)" '"qwen3-8b"'
expect "llm-sd lists the loaded models for Prometheus" contains "$(inside http://llm-sd:8000/targets)" '"qwen3-8b"'
expect "the MCP Inspector reaches agent-toolbox" node_can_reach mcp-inspector agent-toolbox 8001
expect "the MCP Inspector can't reach PostgreSQL" not node_can_reach mcp-inspector postgres-rw 5432

echo "==> apps: homelab-ui, Tasker, notifications, the agents, agent-toolbox"
expect "homelab-ui answers behind the gateway" contains "$(inside http://homelab-ui:8080/)" "<app-root"
expect "homelab-ui sends signed-out visitors to the sign-in page" contains "$(redirect_to "$site/")" "/oauth2/sign_in"
without_secret() { k exec deploy/caddy -c caddy -- wget -S -q -O /dev/null "$1" 2>&1 || true; }
without_user() {
  k exec deploy/caddy -c caddy -- sh -c "wget -S -q -O /dev/null --header \"X-Gateway-Secret: \$$1\" $2" 2>&1 || true
}
expect "tasker-service is ready" contains "$(inside http://tasker-service:8003/actuator/health/readiness)" '"UP"'
expect "tasker-service refuses requests that skip the gateway (401)" \
  contains "$(without_secret http://tasker-service:8003/v1/workflows)" " 401 "
expect "tasker-service refuses gateway requests without a signed-in user (401)" \
  contains "$(without_user TASKER_GATEWAY_SECRET http://tasker-service:8003/v1/workflows)" " 401 "
expect "notification-service is ready" \
  contains "$(inside http://notification-service:8004/actuator/health/readiness)" '"UP"'
expect "notification-service refuses requests that skip the gateway (401)" \
  contains "$(without_secret http://notification-service:8004/v1/notifications)" " 401 "
expect "notification-service refuses gateway requests without a signed-in user (401)" \
  contains "$(without_user NOTIFICATION_GATEWAY_SECRET http://notification-service:8004/v1/notifications)" " 401 "
expect "tasker-service reaches Kafka" can_reach tasker-service kafka 9092
expect "notification-service can't reach agent-supervisor" not can_reach notification-service agent-supervisor 8000
expect "the Tasker and notification tables exist" \
  equals "$(psql_homelab -c "SELECT count(to_regclass(t)) FROM unnest(ARRAY['tasker.workflows', 'tasker.schedules', 'tasker.runs', 'tasker.run_steps', 'tasker.favorite_cards', 'tasker.outbox', 'notification.notifications']) AS t" 2>/dev/null || true)" "7"
agents="$(sed -n 's/^agents: \[\(.*\)\]$/\1/p' environments/default.yaml | tr -d ' ' | tr ',' ' ')"
expect "the supervisor answers on http://${domain}:8000" \
  equals "$(http_status "http://${domain}:8000/actuator/health")" "200"
llm_url="$(k get deploy agent-supervisor -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="HOMELAB_LLM_BASE_URL")].value}')"
llm_hostport="${llm_url#*://}"; llm_hostport="${llm_hostport%%/*}"
llm_host="${llm_hostport%%:*}"; llm_port="${llm_hostport##*:}"
[[ "$llm_port" == "$llm_hostport" ]] && llm_port=80
a2a_host="$(k get deploy agent-supervisor -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="DB_POSTGRES_A2A_HOST")].value}')"
for agent in $agents; do
  release="agent-${agent}"
  expect "${release} is ready and its card names it ${agent}" \
    contains "$(inside "http://${release}:8000/.well-known/agent-card.json")" "\"name\":\"${agent}\""
  expect "${release} reaches its LLM provider (${llm_host}:${llm_port})" can_reach "$release" "$llm_host" "$llm_port"
  expect "${release} reaches agent-toolbox" can_reach "$release" agent-toolbox 8001
  if [[ -n "$a2a_host" ]]; then
    expect "${release} keeps its A2A tasks in PostgreSQL (table tasks_${agent})" \
      equals "$(psql_in agent_runtime -c "SELECT to_regclass('public.tasks_${agent}') IS NOT NULL" 2>/dev/null || true)" "t"
  fi
done
[[ -n "$a2a_host" ]] || note "the agents have no DB_POSTGRES_A2A_HOST: their A2A tasks are in SQLite"
listed="$(inside http://agent-supervisor:8000/v1/agents | jq -r '.agents | length' 2>/dev/null || echo 0)"
expect "the supervisor knows every agent (${listed} of $(wc -w <<<"$agents" | tr -d ' '))" \
  equals "$listed" "$(wc -w <<<"$agents" | tr -d ' ')"
expect "agent-toolbox answers on http://${domain}:8001 (its host name is allowed)" \
  equals "$(http_status "http://${domain}:8001/actuator/health")" "200"
expect "agent-toolbox reaches the internet" can_reach agent-toolbox integrate.api.nvidia.com 443
expect "agent-toolbox can't reach PostgreSQL" not can_reach agent-toolbox postgres-rw 5432
expect "agent-toolbox can't reach MongoDB" not can_reach agent-toolbox mongodb 27017
expect "agent-toolbox can't reach Kafka" not can_reach agent-toolbox kafka 9092
expect "agent-toolbox can't reach the server itself (its Kubernetes API)" not can_reach agent-toolbox 10.250.0.1 6443
expect "agent-toolbox reaches Grafana's MCP server" can_reach agent-toolbox grafana-mcp 8000
expect "agent-toolbox reaches MongoDB's MCP server" can_reach agent-toolbox mongodb-mcp 3000
expect "agent-toolbox reaches PostgreSQL's MCP server" can_reach agent-toolbox postgres-mcp 8000
toolbox_bearer="$(toolbox_token)"
expect "agent-toolbox issues a token at POST /auth/token" not equals "$toolbox_bearer" ""
expect "agent-toolbox refuses /mcp without a token (401)" contains "$(mcp_without_token)" "401"
expect "agent-toolbox refuses /mcp/kitchen without a token (401)" contains "$(mcp_without_token /kitchen)" "401"
expect "the agents, Caddy and the MCP Inspector have the toolbox token (Secrets agent-toolbox-token, mcp-inspector-servers)" \
  ./scripts/secrets.sh check agent-toolbox-token mcp-inspector-servers
toolbox_tools="$(mcp_tools)"
for tool in grafana_search_dashboards mongodb_find postgres_execute_sql; do
  expect "agent-toolbox offers $tool" contains "$toolbox_tools" "\"$tool\""
done
observation_tools="$(mcp_tools /observation)"
expect "the observation scope offers Grafana's tools" \
  contains "$observation_tools" '"grafana_search_dashboards"'
expect "the observation scope doesn't offer python_executor (not in its tools)" \
  not contains "$observation_tools" '"python_executor"'
expect "the analysis scope has its own python_executor" contains "$(mcp_tools /analysis)" '"python_executor"'
expect "the observation scope doesn't offer PostgreSQL's tools" \
  not contains "$observation_tools" '"postgres_execute_sql"'
kitchen_tools="$(mcp_tools /kitchen)"
expect "the kitchen scope offers its recipe tools" contains "$kitchen_tools" '"recipes_find"'
expect "the kitchen scope doesn't offer raw SQL" not contains "$kitchen_tools" '"postgres_execute_sql"'

echo
if (( errors > 0 )); then red "$errors check(s) failed."; exit 1; fi
green "All checks passed."
