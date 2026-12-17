SHELL := /bin/bash
.DEFAULT_GOAL := help

INVENTORY := ansible/inventory/hosts.yml
TAILSCALE ?= /Applications/Tailscale.app/Contents/MacOS/Tailscale
TAILNET = $(shell yq '.all.vars.site.tailnet' $(INVENTORY))
OWNER = $(shell yq '.all.vars.site.registry' $(INVENTORY) | cut -d/ -f2)
REGISTRY = ghcr.io/$(shell git remote get-url origin | sed -E 's|^.*github\.com[:/]([^/]+)/.*$$|\1|' | tr '[:upper:]' '[:lower:]')
BAO = BAO_ADDR=https://bao.$(TAILNET) bao
PLAYBOOK = cd ansible && uv run ansible-playbook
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
bootstrap: ## Seed both clusters and hand them to Argo CD; REVISION=<git ref> follows a branch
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
kubeconfig: ## Add the hub and workloads contexts to ~/.kube/config
	$(TAILSCALE) configure kubeconfig hub-api
	$(TAILSCALE) configure kubeconfig workloads-api
	kubectl config rename-context hub-api.$(TAILNET) hub
	kubectl config rename-context workloads-api.$(TAILNET) workloads

.PHONY: status
status: ## Show the nodes and every Argo CD application
	kubectl --context hub get nodes
	kubectl --context workloads get nodes
	kubectl --context hub -n argocd get applications \
		-o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'

.PHONY: deploy
deploy: ## Deploy APP=<app> at VERSION=<X.Y.Z or X.Y.Z-snapshot.N>
	@test -n "$(APP)" -a -n "$(VERSION)" || { echo "APP=<app> VERSION=<version> are required"; exit 1; }
	gh workflow run promote.yml -R $(OWNER)/homelab-infra -f app=$(APP) -f version=$(VERSION)

.PHONY: login
login: ## Sign in to OpenBao with Keycloak
	$(BAO) login -method=oidc

.PHONY: secret-set
secret-set: ## Store KEYS="<key> ..." at SECRET=<cluster>/<path>, asking each value
	@test -n "$(SECRET)" -a -n "$(KEYS)" || { echo 'SECRET=<path> KEYS="<key> ..." are required'; exit 1; }
	@pairs=(); for key in $(KEYS); do read -rsp "$$key: " value; echo; pairs+=("$$key=$$value"); done; \
	if $(BAO) kv get -mount=kv $(SECRET) >/dev/null 2>&1; then $(BAO) kv patch -mount=kv $(SECRET) "$${pairs[@]}"; \
	else $(BAO) kv put -mount=kv $(SECRET) "$${pairs[@]}"; fi

.PHONY: secret-rotate
secret-rotate: ## Give KEY (default password) at SECRET=<path> a new random value
	@test -n "$(SECRET)" || { echo 'SECRET=<path> is required'; exit 1; }
	@$(BAO) kv patch -mount=kv $(SECRET) $(or $(KEY),password)="$$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40)"

.PHONY: user-add
user-add: ## Create USER=<name> in GROUP=<homelab-users|homelab-admins>, asking a first password
	@test -n "$(USER)" || { echo 'USER=<name> is required'; exit 1; }
	@read -rsp "first password for $(USER): " password; echo; \
	kubectl --context workloads -n identity exec -i deploy/keycloak -- sh -ec '\
		kc="/opt/keycloak/bin/kcadm.sh"; cfg=/tmp/kcadm-$$$$.config; \
		$$kc config credentials --config $$cfg --server http://localhost:8080 --realm master \
			--user "$$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$$KC_BOOTSTRAP_ADMIN_PASSWORD"; \
		$$kc create users --config $$cfg -r homelab -s username="$$1" -s enabled=true \
			-s "groups=[\"$$2\"]" -s "requiredActions=[\"UPDATE_PASSWORD\",\"CONFIGURE_TOTP\"]"; \
		$$kc set-password --config $$cfg -r homelab --username "$$1" --new-password "$$(cat)" --temporary' \
		sh "$(USER)" "$(or $(GROUP),homelab-users)" <<<"$$password"

.PHONY: user-disable
user-disable: ## Disable USER=<name>
	@test -n "$(USER)" || { echo 'USER=<name> is required'; exit 1; }
	kubectl --context workloads -n identity exec deploy/keycloak -- sh -ec '\
		kc="/opt/keycloak/bin/kcadm.sh"; cfg=/tmp/kcadm-$$$$.config; \
		$$kc config credentials --config $$cfg --server http://localhost:8080 --realm master \
			--user "$$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$$KC_BOOTSTRAP_ADMIN_PASSWORD"; \
		id=$$($$kc get users --config $$cfg -r homelab -q exact=true -q username="$$1" --fields id --format csv --noquotes); \
		$$kc update users/$$id --config $$cfg -r homelab -s enabled=false' sh "$(USER)"

.PHONY: kafka-consume
kafka-consume: ## Print the messages of TOPIC=<topic>, read as the app APP=<app>
	@test -n "$(TOPIC)" -a -n "$(APP)" || { echo 'TOPIC=<topic> APP=<app> are required'; exit 1; }
	@kubectl --context workloads -n kafka get secret kafka-user-$(APP) -o jsonpath='{.data.password}' | base64 -d | \
	kubectl --context workloads -n kafka exec -i kafka-combined-0 -- sh -ec '\
		config=/tmp/consumer-$$$$.properties; \
		printf "security.protocol=SASL_PLAINTEXT\nsasl.mechanism=SCRAM-SHA-512\nsasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username=\"%s\" password=\"%s\";\n" "$$1" "$$(cat)" > $$config; \
		/opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9092 --consumer.config $$config \
			--topic "$$2" --from-beginning --timeout-ms 10000' sh "$(APP)" "$(TOPIC)"

.PHONY: render
render: ## Render every component of both clusters into .cache/render, with the released charts from this repository's registry
	uv run python tools/render.py --registry $(REGISTRY)

.PHONY: lint
lint: ## Lint the YAML, the playbooks, the charts and the tools
	uv run yamllint -c .yamllint ansible gitops/values tailscale .github
	cd ansible && uv run ansible-lint
	uv run ruff format --check tools
	uv run ruff check tools
	uv run ty check tools
	@for chart in gitops/local/*/; do helm dependency build "$$chart" >/dev/null; done
	@for chart in gitops/local/*/; do helm lint "$$chart" -f gitops/site.example.yaml -f tools/lint-values.yaml >/dev/null || exit 1; done
	helm lint gitops -f gitops/versions.yaml -f gitops/site.example.yaml

.PHONY: validate
validate: render ## Validate the rendered manifests and the tailnet policy
	$(KUBECONFORM) .cache/render
	helm template homelab gitops -f gitops/versions.yaml -f gitops/site.example.yaml \
		-f <(yq '{"releases": ([.apps | to_entries[] | {(.value.chart // .key): "0.0.0"}] | .[] as $$i ireduce ({}; . * $$i))}' gitops/values.yaml) \
		| $(KUBECONFORM)
	uv run python tools/policy.py tailscale/policy.hujson

.PHONY: check
check: lint validate ## Run every check CI runs
