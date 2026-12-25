# Homelab DevOps guide

Every job as numbered steps. Each `make` command is followed by the raw commands it runs. `<tailnet>` is the tailnet's DNS name, `<server>` a server's tailnet host name and `<owner>` the GitHub owner. The README explains how it all works.

- [Set up Tailscale](#set-up-tailscale)
- [Set up GitHub](#set-up-github)
- [Prepare a server](#prepare-a-server)
- [Build the homelab from zero](#build-the-homelab-from-zero)
- [Check the homelab](#check-the-homelab)
- [Open a platform UI](#open-a-platform-ui)
- [Deploy an app](#deploy-an-app)
- [Deploy a snapshot](#deploy-a-snapshot)
- [Roll back an app](#roll-back-an-app)
- [Change the platform](#change-the-platform)
- [Roll back the platform](#roll-back-the-platform)
- [Upgrade k3s](#upgrade-k3s)
- [Add a server](#add-a-server)
- [Rebuild a server](#rebuild-a-server)
- [Manage accounts](#manage-accounts)
- [Manage secrets](#manage-secrets)
- [Connect to a database](#connect-to-a-database)
- [Read a Kafka topic](#read-a-kafka-topic)
- [Read an app's logs](#read-an-apps-logs)
- [Restart an app](#restart-an-app)
- [Check the backups](#check-the-backups)
- [Restore PostgreSQL](#restore-postgresql)
- [Restore OpenBao](#restore-openbao)
- [Restore etcd](#restore-etcd)
- [Reset the homelab](#reset-the-homelab)
- [Troubleshooting](#troubleshooting)

## Set up Tailscale

1. In the admin console, DNS: turn on MagicDNS and HTTPS certificates.
2. In Access controls, paste `tailscale/policy.hujson` and save.
3. In Settings, OAuth clients, create the **operator** client: scopes `Devices Core` (write), `Auth Keys` (write) and `Services` (write), tag `tag:k8s-operator`. Keep its ID and secret in your password manager.
4. Create the **policy** client: scope `Policy File` (write). Keep its ID and secret for GitHub.

## Set up GitHub

1. Create the repository with two branches, `main` and `develop`.
2. Create a GitHub App for the release bot with `Actions`, `Contents` and `Pull requests` set to read and write, and install it on the repository.
3. Under Settings, Secrets and variables, Actions, add these secrets:

   | Secret | Value |
   |---|---|
   | `TS_POLICY_OAUTH_CLIENT_ID` | the policy client's ID |
   | `TS_POLICY_OAUTH_SECRET` | the policy client's secret |
   | `TS_TAILNET` | the tailnet's name |
   | `RELEASE_APP_PRIVATE_KEY` | the GitHub App's private key |

4. Add the variable `RELEASE_APP_CLIENT_ID`, set to the GitHub App's client ID.
5. Under Settings, General, turn on "Allow auto-merge" and "Allow GitHub Actions to create and approve pull requests".
6. Under Settings, Rules, create the ruleset "Protect main" on `main`. Block deletion and force pushes, require a pull request, and require the checks `Lint and validate` and `Test the tailnet policy`.
7. In each app's repository, add the secrets `RELEASE_APP_CLIENT_ID` and `RELEASE_APP_PRIVATE_KEY` of the same GitHub App, so a release tag can start the promote workflow here.

   ```bash
   gh secret set RELEASE_APP_CLIENT_ID -R <owner>/<app>
   gh secret set RELEASE_APP_PRIVATE_KEY -R <owner>/<app> < <private-key.pem>
   ```

## Prepare a server

1. Install Ubuntu Server 26.04 with your user account. For a laptop, set the BIOS to power on when AC power returns.
2. Install Tailscale:

   ```bash
   curl -fsSL https://tailscale.com/install.sh | sh
   ```

3. Join the tailnet with SSH and the server tag:

   ```bash
   sudo tailscale up --ssh --advertise-tags=tag:server
   ```

4. From the Mac, check that you can reach it as root:

   ```bash
   ssh root@<server>.<tailnet> hostname
   ```

## Build the homelab from zero

1. Install the tools of this repository:

   ```bash
   make deps
   ```

   ```bash
   uv sync
   uv run ansible-galaxy collection install -r ansible/requirements.yml -p ansible/collections
   ```

2. Copy the inventory, then fill in the site and the two servers:

   ```bash
   cp ansible/inventory/hosts.example.yml ansible/inventory/hosts.yml
   ```

3. Configure both servers:

   ```bash
   make servers
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/servers.yml
   ```

4. Check that both nodes are `Ready`:

   ```bash
   ssh root@<server>.<tailnet> kubectl get nodes
   ```

5. Put the operator client in the environment, without echo:

   ```bash
   read -rsp "operator client ID: " TS_OAUTH_CLIENT_ID; echo; export TS_OAUTH_CLIENT_ID
   ```

   ```bash
   read -rsp "operator client secret: " TS_OAUTH_CLIENT_SECRET; echo; export TS_OAUTH_CLIENT_SECRET
   ```

6. Seed the cluster:

   ```bash
   make bootstrap
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/bootstrap.yml -e 'cluster_bootstrap_revision=*'
   ```

7. Remove the operator client from the environment:

   ```bash
   unset TS_OAUTH_CLIENT_ID TS_OAUTH_CLIENT_SECRET
   ```

8. Wait until `homelab-api` shows online under Services in the Tailscale admin console, then add the kubectl context:

   ```bash
   make kubeconfig
   ```

   ```bash
   /Applications/Tailscale.app/Contents/MacOS/Tailscale configure kubeconfig homelab-api
   kubectl config rename-context homelab-api.<tailnet> homelab
   ```

9. Wait until every application is `Synced`, except the apps and the components that wait for secrets you give later:

   ```bash
   make status
   ```

   ```bash
   kubectl --context homelab get nodes
   kubectl --context homelab -n argocd get applications -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'
   ```

10. Initialise and configure OpenBao:

    ```bash
    make openbao
    ```

    ```bash
    cd ansible && uv run ansible-playbook playbooks/openbao.yml
    ```

11. Move `~/.homelab/openbao-init.json` into your password manager, then delete it:

    ```bash
    rm ~/.homelab/openbao-init.json
    ```

12. Create your administrator account and set a first password:

    ```bash
    make user-add USER=<name> GROUP=homelab-admins
    ```

    ```bash
    kubectl --context homelab -n identity exec -it deploy/keycloak -- sh -c 'kc=/opt/keycloak/bin/kcadm.sh; $kc config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD" && $kc create users -r homelab -s username=<name> -s enabled=true -s "groups=[\"homelab-admins\"]" -s "requiredActions=[\"UPDATE_PASSWORD\",\"CONFIGURE_TOTP\"]" && $kc set-password -r homelab --username <name> --temporary'
    ```

13. Open `https://homelab.<tailnet>`, sign in, set your password and your TOTP.
14. Run the OpenBao configuration again, now that Keycloak runs:

    ```bash
    make openbao
    ```

    ```bash
    cd ansible && uv run ansible-playbook playbooks/openbao.yml
    ```

15. Sign in to OpenBao:

    ```bash
    make login
    ```

    ```bash
    BAO_ADDR=https://bao.<tailnet> bao login -method=oidc
    ```

16. In Grafana, under Administration, Service accounts, create `mcp` with the Viewer role and add a token.
17. Store each secret only you can give, following [Manage secrets](#manage-secrets):

    ```bash
    make secret-set SECRET=alerting KEYS="smtpHost smtpUsername smtpPassword emailFrom emailTo slackWebhook slackChannel healthchecksUrl"
    ```

    ```bash
    make secret-set SECRET=apps/notification-service KEYS="SLACK_BOT_TOKEN SMTP_HOST SMTP_USERNAME SMTP_PASSWORD SMTP_SENDER"
    ```

    ```bash
    make secret-set SECRET=llm-gateway KEYS="NVIDIA_API_KEY GROQ_API_KEY GEMINI_API_KEY"
    ```

    ```bash
    make secret-set SECRET=mcp/grafana KEYS="token"
    ```

18. Check that every application is `Synced` and `Healthy`:

    ```bash
    make status
    ```

## Check the homelab

1. Show the nodes and the applications:

   ```bash
   make status
   ```

   ```bash
   kubectl --context homelab get nodes
   kubectl --context homelab -n argocd get applications -o custom-columns='NAME:.metadata.name,SYNC:.status.sync.status,HEALTH:.status.health.status,REVISION:.status.sync.revision'
   ```

2. Show the deployed version of every application:

   ```bash
   make show-versions
   ```

   ```bash
   kubectl --context homelab -n argocd get applications -o json | uv run python tools/versions.py
   ```

3. List the pods that are not running:

   ```bash
   kubectl --context homelab get pods -A | grep -vE 'Running|Completed'
   ```

4. List the secrets that cannot be read:

   ```bash
   kubectl --context homelab get externalsecrets -A | grep -v SecretSynced
   ```

5. Open `https://grafana.<tailnet>`, Alerting, Alert rules, or `https://alertmanager.<tailnet>` for the firing alerts and silences.

## Open a platform UI

1. Once per control plane, let the Kubernetes API trust Keycloak, which Headlamp needs. k3s restarts:

   ```bash
   make servers LIMIT=control_plane
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/servers.yml --limit control_plane
   ```

2. Check that the API server reads the authentication configuration:

   ```bash
   ssh root@<server>.<tailnet> grep authentication-config /etc/rancher/k3s/config.yaml
   ```

3. Open `https://homelab.<tailnet>/platform` with an account in `homelab-admins`, and pick a card. Each one opens `https://<name>.<tailnet>` and signs you in with Keycloak.

4. Check that every UI answers:

   ```bash
   for name in chat headlamp kafka-ui prometheus alertmanager alloy alloy-receiver llm llm-gateway; do curl -s -o /dev/null -w "$name %{http_code}\n" https://$name.<tailnet>/; done
   ```

   Each prints `302` (to Keycloak) or `200`.

5. Check what an account of `homelab-users` gets: `403 Forbidden` from the consoles, no role in Kafka UI, and no access in Headlamp.


1. Tag the release on the app's `main`:

   ```bash
   git fetch origin && git tag vX.Y.Z origin/main && git push origin vX.Y.Z
   ```

2. Wait for the app's release workflow: it publishes the image and the chart on GHCR, then starts homelab-infra's promote workflow by itself.

   ```bash
   gh run list -R <owner>/<app> --workflow ci.yml --limit 1
   ```

3. Wait for the pull request `deploy(<chart>): <X.Y.Z>` to merge itself:

   ```bash
   gh pr list -R <owner>/homelab-infra --search "deploy(<chart>)"
   ```

4. Wait for the Slack messages `Deployed homelab-infra <vX.Y.Z>` and `Deployed <app> <X.Y.Z>`, then check the app:

   ```bash
   make show-versions
   ```

   ```bash
   kubectl --context homelab -n argocd get application <app>
   ```

## Talk with the agents

1. Open `https://ai.<tailnet>` and pick **Continue with Keycloak**. The first sign-in makes your Open WebUI account, admin for `homelab-admins`.

2. Check that Open WebUI and chat-bridge run:

   ```bash
   kubectl --context homelab -n chat get pods
   kubectl --context homelab -n apps get pods -l app.kubernetes.io/name=chat-bridge
   ```

3. Check that chat-bridge lists the agents:

   ```bash
   kubectl --context homelab -n apps port-forward svc/chat-bridge 18006:80
   ```

   ```bash
   curl -s http://127.0.0.1:18006/v1/models
   ```

   Each agent is one model: `supervisor`, `observation`, …

4. Pick an agent in the model list and ask it something. Its progress shows as **Thinking**, then the answer streams.

5. Open the chat's controls and pick a **Model** and a **Thinking** level for the agent; the next message uses them.

## Use the LLM gateway

1. Check that agent-llm runs and that both client keys are registered:

   ```bash
   kubectl --context homelab -n apps get pods -l app.kubernetes.io/name=agent-llm
   ```

   ```bash
   kubectl --context homelab -n apps logs job/$(kubectl --context homelab -n apps get jobs -o name | grep agent-llm-clients | tail -1 | cut -d/ -f2)
   ```

   The last line reads `Client keys: agents kept, open-webui kept`.

2. List the models with Open WebUI's key:

   ```bash
   kubectl --context homelab -n apps port-forward svc/agent-llm 14000:80
   ```

   ```bash
   KEY=$(kubectl --context homelab -n apps get secret agent-llm-keys -o jsonpath='{.data.LLM_KEY_OPEN_WEBUI}' | base64 -d)
   curl -s -H "Authorization: Bearer $KEY" http://127.0.0.1:14000/v1/models
   ```

3. Ask a model with thinking on, and see which provider answered:

   ```bash
   curl -s -D - -H "Authorization: Bearer $KEY" -H 'Content-Type: application/json' -d '{"model": "groq/gpt-oss-20b", "reasoning_effort": "high", "messages": [{"role": "user", "content": "17*23?"}]}' http://127.0.0.1:14000/v1/chat/completions | grep -i -e x-litellm-model-api-base -e reasoning_tokens
   ```

4. Read the admin UI's password, then open `https://llm-gateway.<tailnet>/ui/` and sign in as `admin`:

   ```bash
   make login
   ```

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao kv get -mount=kv -field=UI_PASSWORD apps/agent-llm
   ```

5. Change a provider key:

   ```bash
   make secret-set SECRET=llm-gateway KEYS="GROQ_API_KEY"
   ```

   ```bash
   kubectl --context homelab -n apps annotate externalsecret agent-llm-keys force-sync=$(date +%s) --overwrite
   ```

   Reloader restarts agent-llm.

6. Give a client a new key, starting with `sk-`; for Open WebUI, use `open-webui/llm-client`:

   ```bash
   make login
   ```

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao kv patch -mount=kv apps/llm-client LLM_GATEWAY_API_KEY="sk-$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40)"
   ```

   The next run of `agent-llm-clients` replaces the old key, and Reloader restarts the agents.

## Deploy a snapshot

1. Tag a snapshot on the app's `develop` and wait for its image and chart on GHCR:

   ```bash
   git fetch origin && git tag vX.Y.Z-snapshot.N origin/develop && git push origin vX.Y.Z-snapshot.N
   ```

2. Deploy it:

   ```bash
   make deploy APP=<chart> VERSION=<X.Y.Z-snapshot.N>
   ```

   ```bash
   gh workflow run promote.yml -R <owner>/homelab-infra -f app=<chart> -f version=<X.Y.Z-snapshot.N>
   ```

3. Follow steps 3 and 4 of [Deploy an app](#deploy-an-app).

## Roll back an app

1. Deploy the previous version:

   ```bash
   make deploy APP=<chart> VERSION=<previous X.Y.Z>
   ```

   ```bash
   gh workflow run promote.yml -R <owner>/homelab-infra -f app=<chart> -f version=<previous X.Y.Z>
   ```

2. If the previous version needs an older database schema, [restore PostgreSQL](#restore-postgresql) first.

## Change the platform

1. Branch from develop:

   ```bash
   git switch develop && git pull && git switch -c feature/<name>
   ```

2. Make the change and run every check:

   ```bash
   make check
   ```

   ```bash
   make lint && make render && kubeconform -strict -summary -kubernetes-version 1.37.0 -ignore-missing-schemas -schema-location default -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' .cache/render && uv run python tools/policy.py tailscale/policy.hujson
   ```

3. Open a pull request to develop and merge it when CI passes:

   ```bash
   gh pr create --base develop
   ```

4. To try it on the cluster before releasing, deploy develop:

   ```bash
   make pin VERSION=develop
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/pin.yml -e 'cluster_bootstrap_revision=develop'
   ```

5. For a server change, apply it:

   ```bash
   make servers
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/servers.yml
   ```

6. For an OpenBao change, apply it:

   ```bash
   make openbao
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/openbao.yml
   ```

7. Bump `version` in `pyproject.toml` for anything beyond a fix, then lock:

   ```bash
   uv lock
   ```

8. Open the release pull request and merge it when CI passes:

   ```bash
   gh pr create --base main --head develop --title "Release <X.Y.Z>"
   ```

9. Follow the newest release again, and wait for the Slack message `Deployed homelab-infra <vX.Y.Z>`:

   ```bash
   make unpin
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/pin.yml -e 'cluster_bootstrap_revision=*'
   ```

## Roll back the platform

1. Deploy the last good release:

   ```bash
   make pin VERSION=<vX.Y.Z>
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/pin.yml -e 'cluster_bootstrap_revision=<vX.Y.Z>'
   ```

2. Fix the cause on develop and release it, following [Change the platform](#change-the-platform).
3. Follow the newest release again:

   ```bash
   make unpin
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/pin.yml -e 'cluster_bootstrap_revision=*'
   ```

## Upgrade k3s

1. Set `k3s_version` in `ansible/inventory/group_vars/all.yml` to the new release.
2. Upgrade the control plane, then the workers:

   ```bash
   make servers
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/servers.yml
   ```

3. Reboot the worker:

   ```bash
   ssh root@<worker>.<tailnet> systemctl reboot
   ```

4. Wait until it is `Ready`, then reboot the control plane:

   ```bash
   ssh root@<control-plane>.<tailnet> systemctl reboot
   ```

5. Check the version of every node:

   ```bash
   kubectl --context homelab get nodes -o wide
   ```

6. Release the change, following [Change the platform](#change-the-platform).

## Add a server

1. Prepare it, following [Prepare a server](#prepare-a-server).
2. Add it under `workers:` in `ansible/inventory/hosts.yml`, with `ansible_host`, `power_profile` and `garage_capacity`.
3. Configure every server:

   ```bash
   make servers
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/servers.yml
   ```

4. Check that it is `Ready`:

   ```bash
   kubectl --context homelab get nodes
   ```

## Rebuild a server

1. For a worker, drain it and remove it from the cluster:

   ```bash
   kubectl --context homelab drain <worker> --ignore-daemonsets --delete-emptydir-data
   ```

   ```bash
   kubectl --context homelab delete node <worker>
   ```

2. Stop k3s and reboot:

   ```bash
   ssh root@<server>.<tailnet> 'systemctl disable --now k3s && systemctl reboot'
   ```

3. Remove the cluster state:

   ```bash
   ssh root@<server>.<tailnet> 'rm -rf /var/lib/rancher/k3s /etc/rancher/k3s /var/lib/kubelet /var/lib/cni /run/flannel /run/k3s'
   ```

4. Configure it again:

   ```bash
   make servers LIMIT=<server>
   ```

   ```bash
   cd ansible && uv run ansible-playbook playbooks/servers.yml --limit <server>
   ```

A rebuilt control plane is a new cluster: follow [Reset the homelab](#reset-the-homelab) instead.

## Manage accounts

1. Create an account. `GROUP` is `homelab-users` or `homelab-admins`. The first password needs 12 characters or more:

   ```bash
   make user-add USER=<name> GROUP=homelab-users
   ```

   ```bash
   read -rsp "first password for <name>: " password; echo
   PASSWORD="$password" NAME=<name> GROUP=homelab-users yq -n -o=json '{"username": strenv(NAME), "enabled": true, "groups": [strenv(GROUP)], "requiredActions": ["UPDATE_PASSWORD", "CONFIGURE_TOTP"], "credentials": [{"type": "password", "value": strenv(PASSWORD), "temporary": true}]}' | kubectl --context homelab -n identity exec -i deploy/keycloak -- sh -ec 'kc=/opt/keycloak/bin/kcadm.sh; $kc config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD"; $kc create users -r homelab -f -'
   ```

2. Give the person the temporary password. At first sign-in on `https://homelab.<tailnet>` or `https://keycloak.<tailnet>/realms/homelab/account`, they set their own password and TOTP.
3. Disable an account:

   ```bash
   make user-disable USER=<name>
   ```

   ```bash
   kubectl --context homelab -n identity exec deploy/keycloak -- sh -ec 'kc=/opt/keycloak/bin/kcadm.sh; $kc config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD"; id=$($kc get users -r homelab -q exact=true -q username=<name> --fields id --format csv --noquotes); $kc update users/$id -r homelab -s enabled=false'
   ```

4. Delete an account created by mistake:

   ```bash
   make user-delete USER=<name>
   ```

   ```bash
   kubectl --context homelab -n identity exec deploy/keycloak -- sh -ec 'kc=/opt/keycloak/bin/kcadm.sh; $kc config credentials --server http://localhost:8080 --realm master --user "$KC_BOOTSTRAP_ADMIN_USERNAME" --password "$KC_BOOTSTRAP_ADMIN_PASSWORD"; id=$($kc get users -r homelab -q exact=true -q username=<name> --fields id --format csv --noquotes); $kc delete users/$id -r homelab'
   ```

## Manage secrets

1. Sign in to OpenBao:

   ```bash
   make login
   ```

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao login -method=oidc
   ```

2. Store or change values. Each value is asked for without echo:

   ```bash
   make secret-set SECRET=<path> KEYS="<key> <key>"
   ```

   ```bash
   export BAO_ADDR=https://bao.<tailnet>
   bao token lookup >/dev/null
   pairs=(); for key in <key> <key>; do read -rsp "$key: " value; echo; pairs+=("$key=$value"); done
   bao kv put -mount=kv -cas=0 <path> "${pairs[@]}" 2>/dev/null || bao kv patch -mount=kv <path> "${pairs[@]}"
   ```

3. Give a generated password a new value, for example `postgres/<consumer>` or `kafka/<app>`:

   ```bash
   make secret-rotate SECRET=<path>
   ```

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao kv patch -mount=kv <path> password="$(openssl rand -base64 48 | tr -dc 'A-Za-z0-9' | head -c 40)"
   ```

4. Sync the Secret that reads it:

   ```bash
   kubectl --context homelab get externalsecrets -A | grep <name>
   ```

   ```bash
   kubectl --context homelab -n <namespace> annotate externalsecret <name> force-sync=$(date +%s) --overwrite
   ```

5. Read a value:

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao kv get -mount=kv <path>
   ```

## Connect to a database

1. List the databases:

   ```bash
   kubectl --context homelab -n databases exec -it postgres-1 -c postgres -- psql -c '\l'
   ```

2. Open a shell on one. Names use underscores, for example `tasker_service`:

   ```bash
   kubectl --context homelab -n databases exec -it postgres-1 -c postgres -- psql -d <database>
   ```

3. Forward the primary to the Mac:

   ```bash
   kubectl --context homelab -n databases port-forward svc/postgres-rw 5432:5432
   ```

## Read a Kafka topic

1. Print the messages of a topic, read with an app's credentials:

   ```bash
   make kafka-consume TOPIC=<topic> APP=<app>
   ```

   ```bash
   kubectl --context homelab -n kafka get secret kafka-user-<app> -o jsonpath='{.data.password}' | base64 -d | kubectl --context homelab -n kafka exec -i kafka-combined-0 -- sh -ec 'config=/tmp/consumer-$$.properties; printf "security.protocol=SASL_PLAINTEXT\nsasl.mechanism=SCRAM-SHA-512\nsasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username=\"<app>\" password=\"%s\";\n" "$(cat)" > $config; /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9092 --consumer.config $config --topic <topic> --from-beginning --timeout-ms 10000'
   ```

2. List the topics:

   ```bash
   kubectl --context homelab -n kafka get kafkatopics
   ```

3. Or open `https://kafka-ui.<tailnet>`, Topics, `<topic>`, Messages.

## Read an app's logs

1. Follow the logs of a Deployment, StatefulSet, DaemonSet or pod, from its last lines:

   ```bash
   make logs APP=<name> LINES=200
   ```

   ```bash
   kubectl --context homelab get deployments,statefulsets,daemonsets,pods -A --field-selector metadata.name=<name>
   kubectl --context homelab -n <namespace> logs <kind>/<name> --all-containers --prefix --tail=200 -f
   ```

2. Stop with `Ctrl-C`.

3. Read the logs of a pod's previous run, after a restart:

   ```bash
   kubectl --context homelab -n <namespace> logs <pod> --all-containers --previous
   ```

## Restart an app

1. Restart one or more Deployments, StatefulSets or DaemonSets by their names, and wait for each:

   ```bash
   make restart APP="<name> <name>" TIMEOUT=180s
   ```

   ```bash
   kubectl --context homelab get deployments,statefulsets,daemonsets -A --field-selector metadata.name=<name>
   kubectl --context homelab -n <namespace> rollout restart <kind>/<name>
   kubectl --context homelab -n <namespace> rollout status <kind>/<name> --timeout=180s
   ```

2. If it ends with `not back: <name>`, read why:

   ```bash
   make logs APP=<name>
   ```

   ```bash
   kubectl --context homelab -n <namespace> get pods
   kubectl --context homelab -n <namespace> logs <pod> --all-containers --previous
   ```

## Check the backups

1. List the PostgreSQL backups:

   ```bash
   kubectl --context homelab -n databases get backups
   ```

2. Take a PostgreSQL backup now:

   ```bash
   kubectl --context homelab -n databases create -f - <<'YAML'
   apiVersion: postgresql.cnpg.io/v1
   kind: Backup
   metadata:
     generateName: manual-
   spec:
     cluster:
       name: postgres
     method: plugin
     pluginConfiguration:
       name: barman-cloud.cloudnative-pg.io
   YAML
   ```

3. List the OpenBao snapshot runs:

   ```bash
   kubectl --context homelab -n openbao get jobs
   ```

4. Take an OpenBao snapshot now:

   ```bash
   kubectl --context homelab -n openbao create job --from=cronjob/openbao-snapshot openbao-snapshot-manual-$(date +%s)
   ```

5. List the etcd snapshots:

   ```bash
   ssh root@<control-plane>.<tailnet> k3s etcd-snapshot list
   ```

## Restore PostgreSQL

1. List the backups and note the `ID` of the one to restore:

   ```bash
   kubectl --context homelab -n databases get backups -o custom-columns='NAME:.metadata.name,PHASE:.status.phase,ID:.status.backupId,STOPPED:.status.stoppedAt'
   ```

2. Note the folder the cluster writes to now, `<folder>`:

   ```bash
   kubectl --context homelab -n databases get cluster postgres -o jsonpath='{.spec.plugins[0].parameters.serverName}'
   ```

3. Branch from the newest release:

   ```bash
   git fetch --tags && git switch -c fix/postgres-restore "$(git tag --list 'v*' --sort=-v:refname | head -1)"
   ```

4. In `gitops/local/postgres/values.yaml`, set a new folder and the backup to restore:

   ```yaml
   backup:
     serverName: <new folder>
   restore:
     enabled: true
     serverName: <folder>
     backupID: "<ID>"
   ```

   To restore a moment instead, set `targetTime: "<YYYY-MM-DDTHH:MM:SSZ>"` and leave `backupID` empty. To restore everything archived, leave both empty.

5. Run every check:

   ```bash
   make check
   ```

   ```bash
   make lint && make render && kubeconform -strict -summary -kubernetes-version 1.37.0 -ignore-missing-schemas -schema-location default -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' .cache/render && uv run python tools/policy.py tailscale/policy.hujson
   ```

6. Commit and push:

   ```bash
   git commit -am "fix(postgres): restore <ID>" && git push -u origin fix/postgres-restore
   ```

7. Pause Argo CD for PostgreSQL:

   ```bash
   kubectl --context homelab -n argocd annotate application postgres argocd.argoproj.io/skip-reconcile=true
   ```

8. Delete the cluster:

   ```bash
   kubectl --context homelab -n databases delete cluster postgres
   ```

9. Check that its volume `postgres-1` is gone:

   ```bash
   kubectl --context homelab -n databases get pvc
   ```

10. Deploy the branch:

    ```bash
    make pin VERSION=fix/postgres-restore
    ```

    ```bash
    cd ansible && uv run ansible-playbook playbooks/pin.yml -e 'cluster_bootstrap_revision=fix/postgres-restore'
    ```

11. Wait until the `postgres` application shows `fix/postgres-restore` and `skip-reconcile` is still `true`:

    ```bash
    kubectl --context homelab -n argocd get application postgres -o jsonpath='{.spec.source.targetRevision} {.metadata.annotations.argocd\.argoproj\.io/skip-reconcile}{"\n"}'
    ```

12. Resume Argo CD for PostgreSQL:

    ```bash
    kubectl --context homelab -n argocd annotate application postgres argocd.argoproj.io/skip-reconcile-
    ```

13. Wait until the cluster is `Cluster in healthy state`:

    ```bash
    kubectl --context homelab -n databases get cluster postgres -w
    ```

14. Check the databases:

    ```bash
    kubectl --context homelab -n databases exec -it postgres-1 -c postgres -- psql -c '\l'
    ```

15. Take a backup now, as in step 2 of [Check the backups](#check-the-backups).
16. In `gitops/local/postgres/values.yaml`, set `restore.enabled: false` and keep `backup.serverName: <new folder>`. Commit and push:

    ```bash
    git commit -am "fix(postgres): end the restore" && git push
    ```

17. Open a pull request to develop and merge it when CI passes:

    ```bash
    gh pr create --base develop --head fix/postgres-restore
    ```

18. Release, following step 8 of [Change the platform](#change-the-platform).
19. Follow the newest release again:

    ```bash
    make unpin
    ```

    ```bash
    cd ansible && uv run ansible-playbook playbooks/pin.yml -e 'cluster_bootstrap_revision=*'
    ```

20. Once `<new folder>` holds 30 days of backups, write the pod that deletes `<folder>` to `/tmp/purge-pod.json`. Use the node-local Garage address from `garage_s3_port` and `internal_ip` in the inventory:

    ```bash
    cat > /tmp/purge-pod.json <<'JSON'
    {"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":65534,"seccompProfile":{"type":"RuntimeDefault"}},
    "containers":[{"name":"purge","image":"docker.io/rclone/rclone:1.76.1","command":["rclone","purge","garage:postgres/<folder>"],
    "env":[{"name":"RCLONE_CONFIG_GARAGE_TYPE","value":"s3"},{"name":"RCLONE_CONFIG_GARAGE_PROVIDER","value":"Other"},
    {"name":"RCLONE_CONFIG_GARAGE_ENDPOINT","value":"http://<internal-ip>:3900"},{"name":"RCLONE_CONFIG_GARAGE_REGION","value":"garage"},
    {"name":"RCLONE_CONFIG_GARAGE_FORCE_PATH_STYLE","value":"true"},{"name":"HOME","value":"/tmp"},
    {"name":"RCLONE_CONFIG_GARAGE_ACCESS_KEY_ID","valueFrom":{"secretKeyRef":{"name":"postgres-backup-s3","key":"accessKeyId"}}},
    {"name":"RCLONE_CONFIG_GARAGE_SECRET_ACCESS_KEY","valueFrom":{"secretKeyRef":{"name":"postgres-backup-s3","key":"secretAccessKey"}}}],
    "securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}
    JSON
    ```

21. Run it, read its log, and remove it:

    ```bash
    kubectl --context homelab -n databases run purge --restart=Never --image=docker.io/rclone/rclone:1.76.1 --overrides="$(cat /tmp/purge-pod.json)"
    ```

    ```bash
    kubectl --context homelab -n databases logs -f purge
    ```

    ```bash
    kubectl --context homelab -n databases delete pod purge
    ```

## Restore OpenBao

1. Write the pod that reads the `openbao` bucket to `/tmp/snapshot-pod.json`. Use the node-local Garage address from `garage_s3_port` and `internal_ip` in the inventory:

   ```bash
   cat > /tmp/snapshot-pod.json <<'JSON'
   {"spec":{"securityContext":{"runAsNonRoot":true,"runAsUser":65534,"seccompProfile":{"type":"RuntimeDefault"}},
   "containers":[{"name":"snapshots","image":"docker.io/rclone/rclone:1.76.1","command":["sh","-c","rclone copy garage:openbao /tmp/snapshots && sleep 600"],
   "envFrom":[{"secretRef":{"name":"openbao-backup-s3"}}],
   "env":[{"name":"RCLONE_CONFIG_GARAGE_TYPE","value":"s3"},{"name":"RCLONE_CONFIG_GARAGE_PROVIDER","value":"Other"},
   {"name":"RCLONE_CONFIG_GARAGE_ENDPOINT","value":"http://<internal-ip>:3900"},{"name":"RCLONE_CONFIG_GARAGE_REGION","value":"garage"},
   {"name":"RCLONE_CONFIG_GARAGE_FORCE_PATH_STYLE","value":"true"},{"name":"HOME","value":"/tmp"}],
   "securityContext":{"allowPrivilegeEscalation":false,"capabilities":{"drop":["ALL"]}}}]}}
   JSON
   ```

2. Start it:

   ```bash
   kubectl --context homelab -n openbao run snapshots --restart=Never --image=docker.io/rclone/rclone:1.76.1 --overrides="$(cat /tmp/snapshot-pod.json)"
   ```

3. List the snapshots:

   ```bash
   kubectl --context homelab -n openbao exec snapshots -- ls -l /tmp/snapshots
   ```

4. Copy the one to restore to the Mac:

   ```bash
   kubectl --context homelab -n openbao cp snapshots:/tmp/snapshots/<snapshot>.snap ./<snapshot>.snap
   ```

5. Remove the pod:

   ```bash
   kubectl --context homelab -n openbao delete pod snapshots
   ```

6. Sign in with the root token from your password manager, without echo:

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao login -
   ```

7. Restore it:

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao operator raft snapshot restore -force ./<snapshot>.snap
   ```

8. Check that it is unsealed:

   ```bash
   BAO_ADDR=https://bao.<tailnet> bao status
   ```

## Restore etcd

1. List the snapshots and pick one:

   ```bash
   ssh root@<control-plane>.<tailnet> k3s etcd-snapshot list
   ```

2. Stop k3s on every server, workers first:

   ```bash
   ssh root@<server>.<tailnet> systemctl stop k3s
   ```

3. Reset the control plane to the snapshot:

   ```bash
   ssh root@<control-plane>.<tailnet> k3s server --cluster-reset --cluster-reset-restore-path=<snapshot>
   ```

4. Start k3s on the control plane, then on the workers:

   ```bash
   ssh root@<server>.<tailnet> systemctl start k3s
   ```

5. Check the nodes and the applications:

   ```bash
   make status
   ```

## Reset the homelab

1. Stop the Argo CD application controller:

   ```bash
   kubectl --context homelab -n argocd scale statefulset argo-cd-argocd-application-controller --replicas 0
   ```

2. Delete the Ingresses and the proxy groups:

   ```bash
   kubectl --context homelab delete ingress -A --all
   ```

   ```bash
   kubectl --context homelab delete proxygroups --all
   ```

3. Wait until the Services are gone from the Tailscale admin console.
4. On every server, stop k3s and reboot:

   ```bash
   ssh root@<server>.<tailnet> 'systemctl disable --now k3s && systemctl reboot'
   ```

5. On every server, remove the cluster state:

   ```bash
   ssh root@<server>.<tailnet> 'rm -rf /var/lib/rancher/k3s /etc/rancher/k3s /var/lib/kubelet /var/lib/cni /run/flannel /run/k3s'
   ```

6. Remove the dead kubectl context:

   ```bash
   kubectl config delete-context homelab
   ```

7. Build it again, from step 3 of [Build the homelab from zero](#build-the-homelab-from-zero).

## Troubleshooting

| Symptom | Look | Fix |
|---|---|---|
| An address does not answer | `kubectl --context homelab get ingress -A`; the Service in the Tailscale admin console | The host must be `<name>.<tailnet>`. The Ingress needs the `lib.ingress` annotations. Delete the Ingress, and Argo CD recreates it |
| A Service waits for approval | Tailscale admin console, Services | The policy's `autoApprovers.services` must list its tag; release the policy |
| An application is `Degraded` | `kubectl --context homelab -n argocd get application <app> -o jsonpath='{.status.health}'` | Usually a missing secret: [Manage secrets](#manage-secrets) |
| `CreateContainerConfigError` | `kubectl --context homelab -n <ns> describe pod <pod>` | The Secret it names is missing: `kubectl --context homelab get externalsecrets -A` |
| `ExternalSecret` fails | `kubectl --context homelab -n <ns> get externalsecret <name> -o jsonpath='{.status.conditions[0].message}'` | Store the path in OpenBao, then force a sync |
| The toolbox logs `MCPError: Server returned an error response` for an MCP server | `kubectl --context homelab -n apps port-forward svc/agent-toolbox 18001:80`, then `curl -s http://127.0.0.1:18001/actuator/health` | The server refuses the Host header (`403 forbidden: host not allowed`): its `--allowed-hosts` in `gitops/local/mcp/templates/mcp.yaml` must list `<name>.<namespace>.svc:<port>` |
| `invalid_request: Missing parameter: code_challenge_method` on signing in | `kubectl --context homelab -n identity logs deploy/keycloak --since=1h \| grep LOGIN_ERROR` | Keycloak requires PKCE from every platform client: the tool must send it. After a client changes, clear the tool's cookies or use a private window |
| `You don't have access to this` on a portal page | `kubectl --context homelab -n identity logs job/keycloak-realm --tail=20` | The role exists once the realm job has run; sign out of the portal and in again to get it |
| No Slack message after a deployment | `kubectl --context homelab -n argocd logs deploy/argo-cd-argocd-notifications-controller --since=1h` | The secret `argocd-notifications-secret` must be synced from `alerting` `slackWebhook`. The root application needs its label `homelab/kind=root`: `make unpin` |
| `sign in to OpenBao first`, or `403 permission denied` from `bao` | `BAO_ADDR=https://bao.<tailnet> bao token lookup` | The sign-in lasts 1 hour: `make login` |
| `PushSecret` fails with 403 | `kubectl --context homelab -n external-secrets logs deploy/external-secrets` | Apply the OpenBao policies: `make openbao` |
| The secret store is not ready | `kubectl --context homelab get clustersecretstore openbao` | OpenBao must be initialised and configured: `make openbao` |
| `Invalid username or password` on Keycloak | The address bar shows `/admin/master/` | Sign in at `https://keycloak.<tailnet>/realms/homelab/account` or on the portal |
| OpenBao is sealed | `BAO_ADDR=https://bao.<tailnet> bao status` | Check the Secret `openbao-seal` in `openbao`; restart `openbao-0` |
| PostgreSQL never starts, `Permission denied` on stop | `dmesg \| grep 'apparmor="DENIED"'` on the node | k3s must ship a containerd with the stacked AppArmor fix: [Upgrade k3s](#upgrade-k3s), then reboot |
| A node is `NotReady` | `ssh root@<server>.<tailnet> journalctl -u k3s -n 100` | Check `tailscale status` on it; `make servers LIMIT=<server>` |
| A worker cannot join | `make servers` output | The control plane must be `Ready` first; run `make servers` again |
| A console answers `403 Forbidden` after signing in | `kubectl --context homelab -n consoles logs deploy/<name> --since=1h` | The account must be in `homelab-admins`. Sign out of Keycloak and in again, so the token carries the group |
| Headlamp signs in but lists nothing, or says `Unauthorized` | `ssh root@<server>.<tailnet> journalctl -u k3s --since '10 min ago' \| grep -i 'jwt\|oidc'` | The API server must trust Keycloak: [Open a platform UI](#open-a-platform-ui), step 1 |
| Kafka UI shows the cluster offline | `kubectl --context homelab -n kafka get kafkauser kafka-ui` | The KafkaUser must be `Ready` and its Secret `kafka-user-kafka-ui` synced; restart Kafka UI: `make restart APP=kafka-ui` |
| Open WebUI answers `400` on signing in | `kubectl --context homelab -n chat logs statefulset/open-webui --since=10m \| grep -i oauth` | The account must be in `homelab-users` or `homelab-admins`; the secret `open-webui` must be synced from `oidc/open-webui` |
| The chat lists no model | `kubectl --context homelab -n chat logs statefulset/open-webui --since=10m \| grep -i 'connection error'` | chat-bridge must be running in `apps`, and its NetworkPolicy must admit `chat`: `make restart APP=chat-bridge` |
| An agent answers `no role` in the chat | Keycloak, the account's groups | Give the account the role `agent:<name>` through its group, then sign out of Open WebUI and in again |
| Pods cannot resolve tailnet names | `kubectl --context homelab -n kube-system get configmap coredns-custom -o yaml` | The `tailscale-config` application must be synced |
