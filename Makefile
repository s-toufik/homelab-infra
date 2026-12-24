SHELL := /bin/bash
.DEFAULT_GOAL := help

INVENTORY := ansible/inventory/hosts.yml
TAILSCALE ?= /Applications/Tailscale.app/Contents/MacOS/Tailscale
TAILNET = $(shell yq '.all.vars.site.tailnet' $(INVENTORY))
OWNER = $(shell yq '.all.vars.site.registry' $(INVENTORY) | cut -d/ -f2)
REGISTRY = ghcr.io/$(shell git remote get-url origin | sed -E 's|^.*github\.com[:/]([^/]+)/.*$$|\1|' | tr '[:upper:]' '[:lower:]')
BAO = BAO_ADDR=https://bao.$(TAILNET) bao
BAO_SIGNED_IN = $(BAO) token lookup >/dev/null 2>&1 || { echo 'sign in to OpenBao first: make login (a sign-in lasts 1 hour)' >&2; exit 1; }
PLAYBOOK = cd ansible && uv run ansible-playbook
KEYCLOAK = kubectl --context homelab -n identity exec -i deploy/keycloak -- sh -ec
KCADM_LOGIN = kc=/opt/keycloak/bin/kcadm.sh; cfg=/tmp/kcadm-$$$$.config; \
	$$kc config credentials --config $$cfg --server http://localhost:8080 --realm master \
	--user "$$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$$KC_BOOTSTRAP_ADMIN_PASSWORD"
KCADM_USER_ID = id=$$($$kc get users --config $$cfg -r homelab -q exact=true -q username="$$1" --fields id --format csv --noquotes); \
	test -n "$$id" || { echo "no account $$1" >&2; exit 1; }
KEYCLOAK_USER = {"username": strenv(NAME), "enabled": true, "groups": [strenv(GROUP)], \
	"requiredActions": ["UPDATE_PASSWORD", "CONFIGURE_TOTP"], \
	"credentials": [{"type": "password", "value": strenv(PASSWORD), "temporary": true}]}
LIMIT ?=
REVISION ?= *
KUBECONFORM = kubeconform -strict -summary -kubernetes-version 1.37.0 -ignore-missing-schemas \
	-schema-location default \
	-schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'

.PHONY: help
help: ## List the targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

.PHONY: deps
deps: ## Install the Python tools and the Ansible collections of this repository
	uv sync
	uv run ansible-galaxy collection install -r ansible/requirements.yml -p ansible/collections

.PHONY: servers
servers: ## Configure every server, or only LIMIT=<host>
	$(PLAYBOOK) playbooks/servers.yml $(if $(LIMIT),--limit $(LIMIT))

.PHONY: bootstrap
bootstrap: ## Seed the cluster and hand it to Argo CD; REVISION=<git ref> follows a branch
	$(PLAYBOOK) playbooks/bootstrap.yml -e 'cluster_bootstrap_revision=$(REVISION)'

.PHONY: openbao
openbao: ## Initialise OpenBao once, then apply its configuration
	$(PLAYBOOK) playbooks/openbao.yml

.PHONY: pin
pin: ## Deploy homelab-infra at VERSION=vA.B.C (or any git ref) instead of the newest tag
	@test -n "$(VERSION)" || { echo "VERSION=vA.B.C is required"; exit 1; }
	$(PLAYBOOK) playbooks/pin.yml -e 'cluster_bootstrap_revision=$(VERSION)'

.PHONY: unpin
unpin: ## Follow the newest homelab-infra tag again
	$(PLAYBOOK) playbooks/pin.yml -e 'cluster_bootstrap_revision=*'

.PHONY: kubeconfig
kubeconfig: ## Add the homelab context to ~/.kube/config
	$(TAILSCALE) configure kubeconfig homelab-api
	kubectl config rename-context homelab-api.$(TAILNET) homelab

.PHONY: status
status: ## Show the nodes and every Argo CD application
	kubectl --context homelab get nodes
	kubectl --context homelab -n argocd get applications \
		-o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'

.PHONY: show-versions
show-versions: ## Show the deployed version, sync, health and images of every Argo CD application
	@kubectl --context homelab -n argocd get applications -o json | uv run python tools/versions.py

.PHONY: deploy
deploy: ## Deploy APP=<app> at VERSION=<X.Y.Z or X.Y.Z-snapshot.N>
	@test -n "$(APP)" -a -n "$(VERSION)" || { echo "APP=<app> VERSION=<version> are required"; exit 1; }
	gh workflow run promote.yml -R $(OWNER)/homelab-infra -f app=$(APP) -f version=$(VERSION)

.PHONY: login
login: ## Sign in to OpenBao with Keycloak
	$(BAO) login -method=oidc

.PHONY: secret-set
secret-set: ## Store KEYS="<key> ..." at SECRET=<path>, asking each value
	@test -n "$(SECRET)" -a -n "$(KEYS)" || { echo 'SECRET=<path> KEYS="<key> ..." are required'; exit 1; }
	@$(BAO_SIGNED_IN)
	@pairs=(); for key in $(KEYS); do read -rsp "$$key: " value; echo; pairs+=("$$key=$$value"); done; \
	$(BAO) kv put -mount=kv -cas=0 $(SECRET) "$${pairs[@]}" 2>/dev/null || $(BAO) kv patch -mount=kv $(SECRET) "$${pairs[@]}"

.PHONY: secret-rotate
secret-rotate: ## Give KEY (default password) at SECRET=<path> a new random value
	@test -n "$(SECRET)" || { echo 'SECRET=<path> is required'; exit 1; }
	@$(BAO_SIGNED_IN)
	@$(BAO) kv patch -mount=kv $(SECRET) $(or $(KEY),password)="$$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40)"

.PHONY: user-add
user-add: ## Create USER=<name> in GROUP=<homelab-users|homelab-admins>, asking a first password of 12 characters or more
	@test -n "$(USER)" || { echo 'USER=<name> is required'; exit 1; }
	@read -rsp "first password for $(USER): " password; echo; \
	PASSWORD="$$password" NAME="$(USER)" GROUP="$(or $(GROUP),homelab-users)" yq -n -o=json '$(KEYCLOAK_USER)' | \
	$(KEYCLOAK) '$(KCADM_LOGIN); $$kc create users --config $$cfg -r homelab -f -'

.PHONY: user-disable
user-disable: ## Disable USER=<name>
	@test -n "$(USER)" || { echo 'USER=<name> is required'; exit 1; }
	@$(KEYCLOAK) '$(KCADM_LOGIN); $(KCADM_USER_ID); \
		$$kc update users/$$id --config $$cfg -r homelab -s enabled=false' sh "$(USER)"

.PHONY: user-delete
user-delete: ## Delete USER=<name>, an account created by mistake
	@test -n "$(USER)" || { echo 'USER=<name> is required'; exit 1; }
	@$(KEYCLOAK) '$(KCADM_LOGIN); $(KCADM_USER_ID); \
		$$kc delete users/$$id --config $$cfg -r homelab' sh "$(USER)"

.PHONY: logs
logs: ## Follow the logs of APP=<name>, a Deployment, StatefulSet, DaemonSet or pod, from its last LINES=<n> (default 200)
	@test -n "$(APP)" || { echo 'APP=<name> is required'; exit 1; }
	@target=$$(kubectl --context homelab get deployments,statefulsets,daemonsets,pods -A --field-selector metadata.name=$(APP) \
		-o jsonpath='{range .items[*]}{.metadata.namespace} {.kind}{"\n"}{end}' | head -1); \
	test -n "$$target" || { echo 'no Deployment, StatefulSet, DaemonSet or pod named $(APP)' >&2; exit 1; }; \
	set -- $$target; \
	kubectl --context homelab -n $$1 logs $$(echo $$2 | tr '[:upper:]' '[:lower:]')/$(APP) --all-containers --prefix --tail=$(or $(LINES),200) -f

.PHONY: restart
restart: ## Restart APP="<name> ...", Deployments, StatefulSets or DaemonSets, one by one, waiting up to TIMEOUT=<duration> (default 180s) for each
	@test -n "$(APP)" || { echo 'APP="<name> ..." is required'; exit 1; }
	@failed=; \
	for name in $(APP); do \
		target=$$(kubectl --context homelab get deployments,statefulsets,daemonsets -A --field-selector metadata.name=$$name \
			-o jsonpath='{range .items[*]}{.metadata.namespace} {.kind}{"\n"}{end}' | head -1); \
		if [ -z "$$target" ]; then echo "no Deployment, StatefulSet or DaemonSet named $$name" >&2; failed="$$failed $$name"; continue; fi; \
		set -- $$target; workload=$$(echo $$2 | tr '[:upper:]' '[:lower:]')/$$name; \
		kubectl --context homelab -n $$1 rollout restart $$workload && \
		kubectl --context homelab -n $$1 rollout status $$workload --timeout=$(or $(TIMEOUT),180s) || failed="$$failed $$name"; \
	done; \
	test -z "$$failed" || { echo "not back:$$failed" >&2; exit 1; }

.PHONY: kafka-consume
kafka-consume: ## Print the messages of TOPIC=<topic>, read as the app APP=<app>
	@test -n "$(TOPIC)" -a -n "$(APP)" || { echo 'TOPIC=<topic> APP=<app> are required'; exit 1; }
	@kubectl --context homelab -n kafka get secret kafka-user-$(APP) -o jsonpath='{.data.password}' | base64 -d | \
	kubectl --context homelab -n kafka exec -i kafka-combined-0 -- sh -ec '\
		config=/tmp/consumer-$$$$.properties; \
		printf "security.protocol=SASL_PLAINTEXT\nsasl.mechanism=SCRAM-SHA-512\nsasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username=\"%s\" password=\"%s\";\n" "$$1" "$$(cat)" > $$config; \
		/opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9092 --consumer.config $$config \
			--topic "$$2" --from-beginning --timeout-ms 10000' sh "$(APP)" "$(TOPIC)"

.PHONY: render
render: ## Render every component and app into .cache/render, with the released charts from this repository's registry
	uv run python tools/render.py --registry $(REGISTRY)

.PHONY: lint
lint: ## Lint the YAML, the playbooks, the charts and the tools
	uv run yamllint -c .yamllint ansible gitops/values tailscale .github
	cd ansible && uv run ansible-lint
	uv run ruff format --check tools gitops/local
	uv run ruff check tools gitops/local
	uv run ty check tools gitops/local
	@for chart in gitops/local/*/; do helm dependency build "$$chart" >/dev/null; done
	@for chart in gitops/local/*/; do helm lint "$$chart" -f gitops/site.example.yaml -f tools/lint-values.yaml >/dev/null || exit 1; done
	helm lint gitops -f gitops/versions.yaml -f gitops/site.example.yaml

.PHONY: validate
validate: render ## Validate the rendered manifests and the tailnet policy
	$(KUBECONFORM) .cache/render
	uv run python tools/policy.py tailscale/policy.hujson

.PHONY: check
check: lint validate ## Run every check CI runs
