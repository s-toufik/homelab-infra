# homelab-infra

Everything that builds and runs the homelab. Two Ubuntu servers join a Tailscale tailnet. Ansible configures them from a Mac, and they run one k3s cluster. Argo CD keeps that cluster in step with this repository's newest release tag.

- [Using homelab-infra](#using-homelab-infra): what you get, what you need, how to build it and run it.
- [Working on homelab-infra](#working-on-homelab-infra): how it is built, where things live, how to extend it.
- [devops_guide.md](devops_guide.md): every job as numbered steps.
- [Q&A.md](Q&A.md): short answers to common questions.

## Using homelab-infra

### What you get

```text
                              your tailnet
 ┌──────────┐     ┌──────────────────────────────────────────────────────────────────────┐
 │   Mac    │     │  https://homelab.<tailnet>     the apps, behind one name             │
 │          │     │  https://ai.<tailnet>          talk with the agents (Open WebUI)     │
 │          │     │  https://argocd.<tailnet>      what is deployed, and its state       │
 │ make     ├────►│  https://grafana.<tailnet>     metrics, logs, traces, alerts         │
 │ kubectl  │     │  https://keycloak.<tailnet>    accounts and sign-in                  │
 │ bao      │     │  https://bao.<tailnet>         secrets (OpenBao)                     │
 └──────────┘     │  https://headlamp.<tailnet>    the cluster, acting as you            │
                  │  https://kafka-ui.<tailnet>    topics and messages, read only        │
                  │  https://<console>.<tailnet>   Prometheus, Alertmanager, Alloy, LLM  │
                  │  https://llm-gateway.<tailnet> models, keys, spend (agent-llm)      │
                  │  homelab-api.<tailnet>         Kubernetes API, for admins            │
                  └──────────────────────────────────────────────────────────────────────┘
```

Nothing is published on the internet. Every address is a Tailscale Service with a Tailscale certificate. Plain HTTP on port 80 only redirects to HTTPS.

One server is the **control plane**: it runs the cluster, delivery, secrets and observation. The other is the **worker**: it runs the data services and the apps.

```text
┌──────────────── control plane ─────────────────┐   ┌──────────────────── worker ─────────────────────┐
│ k3s server, etcd, taint: control-plane         │   │ k3s agent                                       │
│                                                │   │                                                 │
│ Argo CD             OpenBao                    │   │ PostgreSQL (CloudNativePG)   Kafka (Strimzi)    │
│ Prometheus          Alertmanager    Grafana    │   │ Keycloak                     External Secrets   │
│ Loki                Tempo           blackbox   │   │ cert-manager                 Reloader           │
│ Alloy receiver      Alloy singleton            │   │ LLM (llama-swap)             MCP servers        │
│ Tailscale operator  ingress and API proxies    │   │ Headlamp                     Kafka UI           │
│                                                │   │ consoles (oauth2-proxy)      Open WebUI         │
│                                                │   │ the apps: homelab-ui, agent-llm, agents …       │
├────────────────────────────────────────────────┤   ├─────────────────────────────────────────────────┤
│ every node: node-exporter, Alloy logs, Garage  │   │ every node: node-exporter, Alloy logs, Garage   │
└────────────────────────────────────────────────┘   └─────────────────────────────────────────────────┘
```

| Address | What | Who |
|---|---|---|
| `https://homelab.<tailnet>` | the portal: homelab-ui at `/`, Tasker at `/tasker/`, Kitchen at `/kitchen/`, each app's API under `/api/…` | every tailnet member, then a Keycloak account |
| `https://ai.<tailnet>` | Open WebUI: conversations with the agents, through chat-bridge | Keycloak, group `homelab-users` or `homelab-admins` |
| `https://argocd.<tailnet>` | Argo CD | Keycloak, group `homelab-admins` |
| `https://grafana.<tailnet>` | Grafana | Keycloak: `homelab-admins` as Admin, everyone else as Viewer |
| `https://keycloak.<tailnet>/realms/homelab/account` | your account: password, TOTP, sessions | every tailnet member, then a Keycloak account |
| `https://keycloak.<tailnet>` | Keycloak's admin console, realm `master` | the bootstrap administrator, `keycloak/admin` in OpenBao |
| `https://bao.<tailnet>` | OpenBao UI and API | Keycloak, group `homelab-admins` |
| `https://headlamp.<tailnet>` | Headlamp: workloads, logs and events, acting as you on the Kubernetes API | Keycloak, group `homelab-admins` |
| `https://kafka-ui.<tailnet>` | Kafka UI: topics, messages and consumer groups, read only | Keycloak, group `homelab-admins` |
| `https://prometheus.<tailnet>`, `alertmanager`, `alloy`, `alloy-receiver`, `llm` | Prometheus, Alertmanager, the two Alloy pipelines and llama-swap, each behind a Keycloak sign-in | Keycloak, group `homelab-admins` |
| `https://llm-gateway.<tailnet>/ui/` | agent-llm's admin UI: models, client keys, spend and request logs; sign in to it as `admin` with `UI_PASSWORD` from `apps/agent-llm` | Keycloak, group `homelab-admins` |
| `homelab-api.<tailnet>` | Kubernetes API | tailnet admins, as cluster admin |

### What you need

- Two machines with Ubuntu Server 26.04, on any network that reaches the internet. One becomes the control plane, the other the worker.
- A Tailscale tailnet with MagicDNS and HTTPS certificates turned on.
- A GitHub repository for this project, and the GHCR registry of its owner. The app images and charts are published there.
- On the Mac: the Tailscale app, `uv`, `kubectl`, `helm`, `yq`, `gh`, `bao` (OpenBao CLI), `kubeconform` and `openssl`.

### Configure

| What | Where | Holds |
|---|---|---|
| Inventory | `ansible/inventory/hosts.yml`, from `hosts.example.yml`; git-ignored | `site.tailnet`, `site.repository`, `site.registry`; one host in `control_plane` and one or more in `workers`, each with `ansible_host`, `power_profile` (`minipc` or `laptop`) and `garage_capacity` |
| Shared server settings | `ansible/inventory/group_vars/all.yml` | k3s and Garage versions, Garage ports and buckets |
| Per group | `ansible/inventory/group_vars/control_plane.yml`, `workers.yml` | the nightly reboot window of each group |
| Platform | `gitops/values.yaml` | the components, the apps registry, pod security per namespace |
| Chart versions | `gitops/versions.yaml` | the third-party charts and images; Renovate keeps them current |
| App versions | `gitops/releases/<chart>.yaml` | the deployed version of each app chart |
| Tailnet policy | `tailscale/policy.hujson` | tags, grants, Tailscale SSH, auto-approved Services |
| GitHub secrets | repository settings | `TS_POLICY_OAUTH_CLIENT_ID`, `TS_POLICY_OAUTH_SECRET`, `TS_TAILNET`, `RELEASE_APP_PRIVATE_KEY` |
| GitHub variable | repository settings | `RELEASE_APP_CLIENT_ID` |
| Operator credentials | environment of the first `make bootstrap` only | `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_CLIENT_SECRET` |

### Build it

The full scenario, with every command, is [Build the homelab from zero](devops_guide.md#build-the-homelab-from-zero). In short:

```text
make deps ──► make servers ──► make bootstrap ──► make kubeconfig ──► make openbao ──► make user-add ──► make openbao ──► make secret-set
 tools         both servers     Argo CD takes      kubectl context     OpenBao          your account     Keycloak         the secrets only
               join k3s         over the cluster                       initialised                       sign-in          you can give
```

### Run it

| Command | Does |
|---|---|
| `make status` | the nodes and every Argo CD application |
| `make show-versions` | every application with its deployed version, sync, health and images |
| `make deploy APP=<chart> VERSION=<X.Y.Z>` | opens the deployment pull request of an app, for a snapshot or a rollback (a release tag opens it by itself); it merges itself when CI passes |
| `make pin VERSION=<git ref>` | deploys homelab-infra at a branch or tag instead of the newest release |
| `make unpin` | follows the newest release tag again |
| `make servers [LIMIT=<host>]` | applies the server configuration again |
| `make login` | signs you in to OpenBao with Keycloak, for 1 hour |
| `make secret-set SECRET=<path> KEYS="<key> …"` | stores secret values, asking each one without echo; on an existing path it changes only the keys you give |
| `make secret-rotate SECRET=<path> [KEY=<key>]` | gives a key a new random value |
| `make user-add USER=<name> GROUP=<homelab-users\|homelab-admins>` | creates a Keycloak account with a temporary password of 12 characters or more; a refused password creates nothing |
| `make user-disable USER=<name>` | disables an account |
| `make user-delete USER=<name>` | deletes an account created by mistake |
| `make logs APP=<name> [LINES=<n>]` | follows the logs of a Deployment, StatefulSet, DaemonSet or pod by its name, in any namespace, from its last 200 lines; one pod of a Deployment with several |
| `make restart APP="<name> …" [TIMEOUT=<duration>]` | restarts Deployments, StatefulSets or DaemonSets by their names, one by one, waiting up to 180s for each; fails and names the ones that did not come back |
| `make kafka-consume TOPIC=<topic> APP=<app>` | prints a topic's messages, read with an app's credentials |
| `make check` | every check CI runs |

### Secrets you give

Every password, key and client secret inside the cluster is generated there. Only these come from you, with `make secret-set`:

| Path | Keys | Used by |
|---|---|---|
| `alerting` | `smtpHost`, `smtpUsername`, `smtpPassword`, `emailFrom`, `emailTo`, `slackWebhook`, `slackChannel`, `healthchecksUrl` | Alertmanager; Argo CD's deployment messages use `slackWebhook` |
| `apps/notification-service` | `SLACK_BOT_TOKEN`, `SMTP_HOST`, `SMTP_USERNAME`, `SMTP_PASSWORD`, `SMTP_SENDER` | notification-service |
| `llm-gateway` | `NVIDIA_API_KEY`, `GROQ_API_KEY`, `GEMINI_API_KEY` | agent-llm, the LLM gateway |
| `mcp/grafana` | `token`: a Grafana service account token with the Viewer role | the Grafana MCP server |

Until a path exists, the apps that read it stay `Degraded` in Argo CD.

## Working on homelab-infra

### How it fits together

```text
 Mac
  │ make servers      Ansible, over Tailscale SSH
  ├──────────────────► every server: base · firewall · power · tailscale · garage · k3s
  │
  │ make bootstrap    Ansible, on the control plane
  ├──────────────────► seeds: namespaces · monitoring CRDs · Argo CD · operator credentials
  │                           · OpenBao seal key · root application "homelab"
  │                                          │
  │                                          ▼
  │                     Argo CD renders gitops/ at the newest v* tag
  │                     ┌────────────────────┴─────────────────────┐
  │                     ▼                                          ▼
  │            one Application per component             one Application per app
  │            gitops/values.yaml components:            gitops/values.yaml apps:
  │            third-party charts + gitops/local/*       charts from ghcr.io/<owner>/charts
  │                                                      at gitops/releases/<chart>.yaml
  │ make openbao      Ansible, against https://bao.<tailnet>
  └──────────────────► OpenBao: KV engine · policies · Kubernetes login · Garage keys · Keycloak sign-in
```

Three tools, three jobs:

- **Ansible** owns the servers and the one-time seeding.
- **Argo CD** owns everything inside the cluster, including itself.
- **Ansible**, from the Mac, owns OpenBao's configuration, because OpenBao must already run before it can be configured.

### Servers

| Role | Does |
|---|---|
| `base` | packages, UTC clock, unattended upgrades with a reboot window per group, journal cap, kernel settings, a software watchdog fed by systemd, no swap, the `internal0` interface for node-local services |
| `firewall` | nftables: trusts `lo`, `tailscale0`, `cni0` and `flannel.1`, accepts Tailscale's UDP port, drops the rest |
| `power` | never sleeps; for `laptop`, ignores the lid and limits the battery charge to 80 % where the firmware exposes `charge_control_end_threshold`; otherwise set the limit in the BIOS |
| `tailscale` | Tailscale SSH and auto-update, restarts `tailscaled` on failure, a health check that restarts it and reboots as a last resort, turns OpenSSH off |
| `garage` | Garage S3 on the host, both nodes in one layout with replication factor 2, one bucket and key per consumer |
| `k3s` | the k3s server on the control plane and an agent on each worker, both on their Tailscale address; the API server also accepts Keycloak ID tokens (see [Platform UIs](#platform-uis)) |

`make servers` runs three plays in order: every server gets `base`, `firewall`, `power`, `tailscale` and `garage`; then the control plane gets `k3s`; then the workers join it. A worker waits for the control plane's join token, then waits until its node is `Ready`.

### Network

```text
                                     tailnet
 ┌────────────────────────────────────────────────────────────────────────────────┐
 │   control plane (tag:server)                          worker (tag:server)       │
 │   ┌──────────────────────┐  6443 API · 10250 kubelet   ┌──────────────────────┐ │
 │   │ tailscale0           │◄───────────────────────────►│ tailscale0           │ │
 │   │ flannel.1 ◄──────────┼──── 8472/udp pod network ───┼──► flannel.1         │ │
 │   │ garage :3901 ◄───────┼──── 3901 Garage replication ┼──► garage :3901      │ │
 │   │ internal0 S3 :3900   │                             │ internal0 S3 :3900   │ │
 │   └──────────────────────┘                             └──────────────────────┘ │
 │   ingress proxies (tag:k8s-ingress) ◄── 443, 80 ── every member                  │
 │   API proxy (tag:k8s-api)           ◄── 443 ────── admins, as system:masters     │
 └────────────────────────────────────────────────────────────────────────────────┘
```

- Each node's Kubernetes address is its Tailscale address, and flannel runs its VXLAN over `tailscale0`. The two servers can sit on different networks.
- `internal0` is a dummy interface with the same private address `<internal-ip>` on every node. Node-local clients (etcd snapshots, PostgreSQL and OpenBao backups) reach the local Garage at `<internal-ip>:3900` and never cross the tailnet.
- Pods resolve tailnet names: CoreDNS forwards `<tailnet>` to Tailscale's resolver, and the node's `tailscaled` carries the traffic.
- The Tailscale operator exposes two proxy groups, both on the control plane. `ingress` serves every Ingress as a Tailscale Service, and `api` serves the Kubernetes API as `homelab-api`.
- An Ingress carries three annotations (from the `lib.ingress` template): proxy group `ingress`, tag `tag:k8s-ingress`, and HTTP redirect. The redirect makes the proxy advertise its Service at once. The policy approves it automatically, and the certificate follows.
- An Ingress host is the full name, `<name>.<tailnet>`. The operator ignores a short name.

The tailnet policy, `tailscale/policy.hujson`, is applied by the release workflow:

| From | To | Ports |
|---|---|---|
| admins | `tag:k8s-api` | 443, impersonating `system:masters` |
| members | `tag:k8s-ingress` | 443, 80 |
| `tag:server` | `tag:k8s-ingress` | 443 (the blackbox probes) |
| `tag:server` | `tag:server` | 6443, 10250, 8472/udp, 9100, 3901 |
| admins | `tag:server` | 22 (Tailscale SSH as root), ICMP |

### Delivery

```text
 feature/… ─┐
 fix/…     ─┼──► develop ──pull request──► main ──► release workflow
 docs/…    ─┘       ▲                                 ├─ applies the tailnet policy
                    │                                 ├─ tags vX.Y.Z
                    └──────── merges main back ◄──────┘
                                                      ▼
                                    Argo CD follows the newest v* tag (targetRevision "*")

 app repository: tag vX.Y.Z ──► release workflow: image + chart on GHCR ──► promote workflow
     ──► pull request "deploy(<chart>): X.Y.Z" on main, auto-merged ──► release ──► Argo CD
make deploy APP=<chart> VERSION=<version> ──► promote workflow ──► …   (a snapshot, or a rollback)
```

- `main` is protected: pull requests only, and the checks `Lint and validate` and `Test the tailnet policy` must pass.
- The release tag is the version in `pyproject.toml` when it is newer than the last tag. Otherwise it is the next patch, so a deployment pull request also makes a release.
- A deployment pull request changes only `gitops/releases/<chart>.yaml`. Two deployments of different apps never conflict, and a newer deployment of the same app closes the older pull request.
- `make pin VERSION=<ref>` points the root application at a branch or tag, for example `develop` to try a change before releasing it. `make unpin` returns to `*`.

**Deployment messages.** Argo CD Notifications posts to the Slack webhook of `alerting` once a new version is synced and healthy:

| Application | Selected by | Trigger | Message |
|---|---|---|---|
| every app of the registry | `homelab/kind=app` | `on-deployed` | `Deployed <app> <chart version>` |
| the root application `homelab` | `homelab/kind=root` | `on-released` | `Deployed homelab-infra <tag>`, or the short commit when no tag points at it |

- Each message links to the application in Argo CD and is sent once per synced revision (`oncePer`). The controller records what it sent in the application's annotation `notified.notifications.argoproj.io`.
- Components are not selected: a local chart's revision is the homelab-infra commit, so they would speak at every release. The `on-released` message covers them.
- The triggers, templates and subscriptions live in `gitops/values/argo-cd.yaml` under `notifications`. The secret `argocd-notifications-secret` is an ExternalSecret of the same file.
- The root application gets its label from `ansible/roles/cluster_bootstrap/tasks/root.yml`. `make bootstrap`, `make pin` and `make unpin` apply it.
- To add a message: a trigger under `notifications.triggers`, a template under `notifications.templates` written as a Helm raw string (`` {{`…`}} ``), and a subscription with a label selector.

### The gitops chart

`gitops/` is a Helm chart that renders only Argo CD objects: the AppProjects `platform` and `apps`, and one Application per component and per app.

| File | Holds |
|---|---|
| `values.yaml` `components:` | name (never an app's name: Argo CD names each Application after it, and the chart refuses a name used twice) → `namespace`, `wave`, `chart: local` for a chart of `gitops/local/`, `keepOnDelete` for data the cluster must not lose when its Application goes, `map` for its boxes on the portal's Map |
| `values.yaml` `databases:` | the PostgreSQL databases of what is not an app (Keycloak, Open WebUI) and the readers of another app's database (`connectTo`); each app with `database: true` gets one too |
| `values.yaml` `map:` | the Map's settings: the group nodes of the databases and topics, the nodes every app links to for sign-in, secrets and telemetry, and the services outside the cluster |
| `values.yaml` `apps:` | the apps registry, below |
| `values.yaml` `podSecurity:` | the Pod Security level of a namespace; `restricted` unless listed |
| `versions.yaml` | `charts:` repository and version of each third-party chart, `images:` of the local charts |
| `values/<component>.yaml` | values of a third-party chart, rendered with `tpl`, so `{{ .site.tailnet }}` and `{{ .site.registry }}` work |
| `local/<chart>/` | the homelab's own charts; each receives `global.site`, `global.apps`, `global.consoles`, `global.databases`, `global.images` and `global.namespaces` |
| `releases/<chart>.yaml` | the deployed version of an app chart |
| `templates/_helpers.tpl` | the shared source, values and sync policy of every Application |

Every Application syncs automatically, prunes, heals drift, applies server-side and retries forever with backoff. Waves order the first sync:

| Wave | Components |
|---|---|
| −50 … −25 | namespaces, monitoring CRDs, Argo CD, Tailscale operator, tailnet proxies |
| −20 … −10 | External Secrets, Reloader, cert-manager, OpenBao, the secret store |
| 0 … 5 | Prometheus stack, Loki, Tempo, blackbox exporter, CloudNativePG, Strimzi, PostgreSQL, Kafka, alerting, Alloy, OpenBao backups |
| 10 … 15 | Keycloak, LLM, MCP servers, portal, agent-llm's keys |
| apps | every app, once the platform is there |

The local charts:

| Chart | Owns |
|---|---|
| `namespaces` | every namespace and its Pod Security level |
| `tailscale-config` | the proxy groups, their placement, and tailnet name resolution in CoreDNS |
| `secret-store` | the `openbao` ClusterSecretStore and the password generator |
| `postgres` | the PostgreSQL cluster, its backups, one database and role per consumer, with the extensions it lists |
| `kafka` | the Kafka cluster, its topics, one SCRAM user per app |
| `keycloak` | Keycloak and the `homelab` realm as code |
| `observability` | alert rules, Alertmanager routes, tailnet probes |
| `openbao-backup` | the daily OpenBao snapshot to Garage |
| `llm` | llama-swap, loading local models on demand |
| `agent-llm-keys` | the keys of agent-llm and of each client it serves, generated in OpenBao, and the Secret `agent-llm-keys` that gathers them with your provider keys |
| `mcp` | the Grafana and PostgreSQL MCP servers |
| `portal` | the `homelab` Ingress routing each path to its app, and the apps' own secrets |
| `chat` | Open WebUI's secrets and its `chat` Ingress |
| `lib` | shared templates: Ingress, ExternalSecret, PushSecret |

### The apps registry

An app is a key under `apps:` in `gitops/values.yaml`. Each field gives it something:

| Field | Gives the app |
|---|---|
| `path` | a route on `https://homelab.<tailnet><path>` |
| `role` | a Keycloak realm role that callers need |
| `extraRoles` | more Keycloak realm roles the app checks itself, for some of its routes |
| `description`, `kind`, `calls` | its box on the portal's Map: what it does, its lane (`app` by default, or `ui`, `agent`, `tool`, `platform`), and the apps it calls over HTTP |
| `map` | more for the Map: under the app's own name, `links` (arrows from its box) and `api` (the label of arrows into it when it has no `path`); under another name, a box its chart brings, like agent-llm's job `agent-llm-clients` |
| `database: true` | a PostgreSQL database and role, as the Secret `<app>-postgres` |
| `kafka.read`, `kafka.write`, `kafka.groups` | a SCRAM user with those ACLs, as the Secret `<app>-kafka` |
| `client.roles` | a Keycloak service account with those roles, as the Secret `<app>-oidc` |
| `secrets: true` or `secrets: <name>` | the Secret `<app>-secrets` or `<name>-secrets`, from OpenBao `apps/<app>` or `apps/<name>` |
| `chart` | the chart to use when its name differs from the app's: the agents share `agent-runtime` |
| `values` | extra values for the app's chart; `{{ .site.tailnet }}`, the other `site` fields, `{{ include "homelab.github" . }}` (the GitHub owner of `site.repository`) and `{{ include "homelab.map" . }}` can be used in them |

Each app's chart receives `global.site`, `global.cluster` and `global.app`.

The portal reads two lists from homelab-ui's environment, in `apps.homelab-ui.values.env`:

- `PORTAL_LINKS`, the Platform page's cards: a JSON list where each card has a `label`, an `https` `url`, a `group`, a `description`, `issues` (the GitHub issues of the repository behind it) and, for the admins' tools, `"adminOnly": true`. The cards of the group `Apps` (Chat, Tasker, Kitchen) are also the portal's apps in its sidebar, on Today and on Center. To add a card, add one object to the list.
- `PORTAL_MAP`, the Map page, rendered by `homelab.map` from the registry:

```text
 apps.<name> ─────────────────────────► a box per app, in the lane of its kind, namespace apps
   calls ─────────────────────────────►   call arrows, labelled with the target's path or api
   client.roles ──────────────────────►   call arrows to the app owning each role, a sign-in arrow to map.identity
   database ──────────────────────────►   a box in the map.databases group, a data arrow to it
   kafka.read, write ─────────────────►   a box per topic in the map.topics group, data arrows to them
   secrets ───────────────────────────►   a secret arrow to map.secrets
   (every app) ───────────────────────►   a telemetry arrow to map.telemetry
 components.<name>.map.<node> ────────► a box per node: label, kind, description, group, links
 apps.<name>.map.<node> ──────────────► the same, for an app's extra boxes and arrows
 databases[] ─────────────────────────► a box per database of its own, a data arrow from the node of its name
 consoles.<name> ─────────────────────► a call arrow from map.consoles to the console's node
 map.outside.<id> ────────────────────► a box per service outside the cluster
```

| Arrow kind | For |
|---|---|
| `call` (the default of a link) | an HTTP or A2A call |
| `data` | a database, a topic, a backup |
| `sign-in` | a sign-in or a service token from Keycloak |
| `telemetry` | logs, metrics, traces, alerts |
| `secret` | a secret read or written |
| `delivery` | a deploy, a message to Slack or email |
| `runs` | what an operator runs or puts on the tailnet |

The portal shows calls and data at first, and the others on demand. The helper fails the render, so `make check` too, when an arrow names no node, a kind is unknown or a name is used twice. A new app appears on the Map once its entry is in the registry; a new component, once it has a `map` entry.

### Secrets

```text
  PushSecret + Password generator ──┐                 make secret-set (you) ──┐
  (database, Kafka, OIDC passwords) │                                          │
                                    ▼                                          ▼
                          OpenBao  kv/<path>  ◄──────────── policies, Kubernetes JWT login
                                    │
                    ExternalSecret  │  ClusterSecretStore "openbao"
                                    ▼
                          Kubernetes Secret ──► pod   (Reloader restarts it when the Secret changes)
```

| Path | Holds | Written by |
|---|---|---|
| `postgres/<consumer>` | database password | the cluster |
| `kafka/<user>` | SCRAM password of an app, or of `kafka-ui` | the cluster |
| `oidc/<client>` | the Keycloak client secret of each client that is not public | the cluster |
| `consoles/cookie` | the key of the consoles' session cookies | the cluster |
| `open-webui/secret-key` | Open WebUI's session signing key | the cluster |
| `apps/agent-llm` | agent-llm's master key `LITELLM_MASTER_KEY` and its admin UI password `UI_PASSWORD` | the cluster |
| `apps/llm-client`, `open-webui/llm-client` | `LLM_GATEWAY_API_KEY`: the agents' and Open WebUI's keys to agent-llm | the cluster |
| `keycloak/admin`, `grafana/admin` | bootstrap administrators | the cluster |
| `garage/cnpg`, `garage/openbao` | Garage keys of the backups | `make openbao` |
| `alerting`, `apps/<name>`, `mcp/grafana` | what only you can give | you |

- OpenBao runs on the control plane with Raft storage and a static seal key. `make bootstrap` creates the key as the Secret `openbao-seal`, so OpenBao unseals itself after a restart.
- `make openbao` initialises OpenBao once. It writes the recovery keys and the root token to `~/.homelab/openbao-init.json` on the Mac; move them to a password manager.
- A generated value can carry a prefix: `prefix: sk-` on an entry of `agent-llm-keys` makes keys LiteLLM accepts. The PushSecret's template adds it before the value reaches OpenBao.
- External Secrets signs in with its service account token (`jwt` auth, role `external-secrets`). It may create, read and update `kv/*` and nothing else.
- OpenBao writes its audit log to standard output, so it lands in Loki.

### Identity

Keycloak's realm `homelab` is rendered from the apps registry:

- one realm role per app `role:` and per entry of its `extraRoles:`;
- the group `homelab-admins`, which has every role, and the group `homelab-users`, which has the roles in `gitops/local/keycloak/values.yaml` `userRoles`;
- the public client `portal`, which homelab-ui's three apps use, back at `/`, `/tasker/` or `/kitchen/`;
- one service-account client per app with `client:`;
- the platform clients in `gitops/local/keycloak/values.yaml` `platformClients`, such as `argocd`, `grafana`, `openbao`, `kafka-ui`, `headlamp` and `open-webui`. Each lists its `hosts` and `redirects` and requires PKCE; `scopes` adds client scopes to its tokens. A client with `public: true` has no secret: Argo CD's UI signs in from the browser with `enablePKCEAuthentication`, and Kafka UI and Headlamp send the PKCE verifier from their server;
- the client `consoles`, made from the `consoles:` registry with one redirect per console.

### The chat

```text
 Browser ── https://ai.<tailnet> ────► Open WebUI (namespace chat) ── sign-in ──► Keycloak, client open-webui
                                           │  your access token (audience homelab-api, your roles)
                                           │  X-OpenWebUI-Chat-Id, agent_model, agent_thinking, agent_auto_approve
                                           ▼
                              chat-bridge.apps.svc /v1 ── api2a ──► agent-<name>.apps.svc ── checks agent:<name>
                                                                        │ model, reasoning_effort
                                                                        ▼
 Open WebUI ── speech (whisper, voice) ─────────────────────────► agent-llm.apps.svc /v1
```

- Open WebUI signs in as the Keycloak client `open-webui` and makes `homelab-admins` its admins and `homelab-users` its users; nobody else gets in. It has no password sign-in.
- Its one chat connection is chat-bridge, with **OAuth** authentication: every request carries your own access token, so each agent sees you and checks your role itself. Every agent is listed for everyone; one you were not given answers with the reason.
- Each agent has two menus in the chat's controls: **Model**, the models agent-llm serves, and **Thinking**: Off, Low, Medium, High. The cron job `open-webui-models-sync` writes them every 30 minutes from agent-llm's model list and `menus` in `gitops/local/chat/values.yaml`; a model added to agent-llm appears there by itself.
- The same job installs the chat filters of `filters` in `gitops/local/chat/values.yaml` (their code in `files/filters/`) and attaches them to every agent. **Auto-approve** is a toggle under the message box: switched on, it sends `agent_auto_approve: true` and a plan runs without waiting for your yes. **Answered by** shows the models that answered (chat-bridge's `agent_answered_by`) as the message's status, so a fallback is visible.
- The job signs in with an API key that reaches only `/api/v1/models` and `/api/v1/functions` (`API_KEYS_ALLOWED_ENDPOINTS`). It saves the menus before the filters, so a filter that fails never stops the menus.
- Speech to text and text to speech go to agent-llm's `whisper` and `voice` with Open WebUI's own key, `open-webui/llm-client`.
- The settings come from `gitops/values/open-webui.yaml` at every start (`ENABLE_PERSISTENT_CONFIG=false`): what an admin changes in its admin panel lasts until the next restart. Title, tag, follow-up and autocomplete generation are off, so the agents only answer what you write.
- Its API answers only its own page (`CORS_ALLOW_ORIGIN` is the chat's address), so no other site open in your browser can read it.
- Conversations live in its PostgreSQL database `open_webui` (with `pgvector`), the rest on a 2 GiB volume. It runs as a non-root user, so the files it prepares at start (`STATIC_DIR`) go on that volume too, not in its read-only code.

### The LLM gateway

```text
 agents ──── key apps/llm-client ─────┐
 Open WebUI ─ key open-webui/llm-client ┤
                                      ▼
                       agent-llm.apps.svc  (LiteLLM, its own database)
                       one address, every model, fallbacks, thinking on demand
                ┌──────────────┬──────────────┼──────────────┬──────────────┐
                ▼              ▼              ▼              ▼              ▼
            NVIDIA          Groq          Google        llama-swap      admin UI
                                                       (llm.llm.svc)  https://llm-gateway.<tailnet>/ui/
```

- agent-llm is an app of the registry (its own repository, image and chart); its keys are the component `agent-llm-keys`. Its models, providers, fallbacks and client names live in its repository's `config/catalog.yml`.
- Each client has its own key, generated in OpenBao and registered in agent-llm by its cron job `agent-llm-clients` every 5 minutes, so a client is turned off by its key alone and its spend is counted apart.
- A caller picks the thinking with the standard `reasoning_effort` (`none`, `low`, `medium`, `high`); agent-llm turns it into what each provider understands, fallbacks included.
- Each answer names the model that answered in the header `x-agent-llm-model`, a fallback included; the agents report it as `answered_by`, and the chat as **Answered by**.
- Its PostgreSQL database keeps keys, spend and request logs (30 days), never prompts; its schema is migrated by a job before each sync.

New accounts must change their first password and set up TOTP. Sessions last eight hours.

Accounts live in the realm `homelab`: they sign in on the portal or at `https://keycloak.<tailnet>/realms/homelab/account`. The bare `https://keycloak.<tailnet>` opens the admin console of the realm `master`, where only the bootstrap administrator exists.

`make user-add` sends the account and its temporary password to Keycloak in one request, on standard input. Keycloak applies the realm's password policy (12 characters or more, not the username, none of the last 5) and creates nothing when it refuses the password.

### Platform UIs

```text
 you, in homelab-admins, on the portal's Platform page
        │ opens https://<name>.<tailnet>
        ▼
 ┌─ their own Keycloak sign-in ─────────────┐   ┌─ behind the consoles chart ───────────────┐
 │ Argo CD · Grafana · OpenBao              │   │ oauth2-proxy per UI, client consoles      │
 │ Kafka UI   reads Kafka as kafka-ui       │   │   prometheus      ► Prometheus            │
 │ Headlamp   calls the API with your token │   │   alertmanager    ► Alertmanager          │
 └──────────────────────┬───────────────────┘   │   alloy           ► Alloy singleton       │
                        │                       │   alloy-receiver  ► Alloy receiver        │
                        │                       │   llm             ► llama-swap            │
                        │                       │   llm-gateway     ► agent-llm             │
                        │                       └─────────────────────┬─────────────────────┘
                        └────────────► Keycloak realm homelab ◄───────┘
                                       PKCE, group homelab-admins

 Headlamp ── ID token (audience headlamp) ──► Kubernetes API ──► user oidc:<username>
                                                                 group oidc:homelab-admins ──► cluster-admin
```

**Kafka UI** signs in as the public Keycloak client `kafka-ui` and maps the `groups` claim to its role `homelab-admins`, which may view topics, messages, consumer groups, ACLs and the configuration. It shows the cluster read only. It reads Kafka as the KafkaUser `kafka-ui` (SCRAM, `kafka/kafka-ui` in OpenBao), declared under `users:` in `gitops/local/kafka/values.yaml`: describe the cluster, read and describe every topic, describe every consumer group.

**Headlamp** signs in as the public client `headlamp` and has no rights of its own: its service account has no role binding. It sends your ID token to the Kubernetes API, which acts as you:

- The k3s role writes `/etc/rancher/k3s/authentication.yaml` from `k3s_oidc_*` in `ansible/roles/k3s/defaults/main.yml`: the issuer `https://keycloak.<tailnet>/realms/homelab`, the audience `headlamp`, `preferred_username` as the user name and `groups` as the groups, both prefixed `oidc:`. `make servers` applies it and restarts k3s.
- The ClusterRoleBinding `keycloak-homelab-admins` gives `oidc:homelab-admins` the role `cluster-admin`. It comes from `kubernetes.clusterRoles` in `gitops/local/keycloak/values.yaml`, whose `kubernetes.prefix` matches `k3s_oidc_prefix`.
- The API audit log names `oidc:<username>`.

**The consoles** are the UIs with no sign-in of their own. The local chart `consoles` reads the `consoles:` registry in `gitops/values.yaml`; each entry gives:

- an oauth2-proxy Deployment, Service and Ingress at `https://<name>.<tailnet>`, in the namespace `consoles`;
- an upstream at `http://<service>.<namespace>.svc:<port>`;
- a redirect `https://<name>.<tailnet>/oauth2/callback` on the confidential Keycloak client `consoles`, which they share.

Each proxy uses PKCE and admits only `homelab-admins`. Its session cookie lasts 8 hours and is refreshed with Keycloak every 5 minutes, so a sign-out or a removed group ends access within 5 minutes. The client secret is `oidc/consoles` and the cookie key `consoles/cookie`, both generated in OpenBao.

Prometheus's and Alertmanager's external URLs are their console addresses, so the links in alerts open there. Loki and Tempo are read in Grafana; Garage, CloudNativePG, Strimzi, cert-manager and Reloader have no UI.

### Data and backups

| Data | Lives on | Backed up to Garage | When | Kept |
|---|---|---|---|---|
| PostgreSQL | worker | bucket `postgres`, with continuous WAL | daily at 03:00 | 30 days |
| OpenBao | control plane | bucket `openbao` | daily at 02:30 | 30 days |
| etcd | control plane | bucket `etcd` | every 6 hours | 28 snapshots |
| Kafka | worker | not backed up: topics are a transport, not a record | | |

Garage runs on both servers with a replication factor of 2, so every bucket is on both disks.

PostgreSQL writes to a folder of its bucket, named by `backup.serverName` in `gitops/local/postgres/values.yaml`. A restore is a values change: with `restore.enabled`, the chart bootstraps the Cluster from a folder instead of an empty `initdb`, and the restored Cluster writes to a new one.

```text
 bucket postgres
 ├── <folder>/       ── base backup + WAL up to the target ──► Cluster postgres (bootstrap.recovery)
 └── <new folder>/   ◄── WAL and daily backups ─────────────────────────┘
```

| Value | Means |
|---|---|
| `backup.serverName` | the folder the Cluster writes its WAL and backups to |
| `restore.enabled` | bootstrap the Cluster from the bucket; a Cluster that already exists ignores it |
| `restore.serverName` | the folder to read; it must differ from `backup.serverName` |
| `restore.backupID` | restore exactly that backup, the `ID` column of `kubectl get backups` |
| `restore.targetTime` | restore that moment, in RFC 3339; with neither, everything archived is restored |

- CloudNativePG refuses to write to a folder that holds another cluster's WAL, so each restore starts a new folder. Retention no longer prunes the old one, which is deleted by hand once the new one holds 30 days of backups.
- The Cluster keeps its name, so `postgres-rw`, the consumers' Secrets and their passwords stay the same. The new Cluster sets every role's password again from its `role-<consumer>` Secret, so the passwords are the ones in OpenBao, not the ones in the backup.
- Every database comes back to the same moment, Keycloak's included.
- The steps are in the DevOps guide, "Restore PostgreSQL".

### Observability

| Signal | Path | Kept |
|---|---|---|
| Metrics | node-exporter, kube-state-metrics and ServiceMonitors ► Prometheus | 15 days, at most 18 GB |
| Logs | Alloy on every node ► Loki | 30 days |
| Traces | apps send OTLP to `k8s-monitoring-alloy-receiver.telemetry.svc` on `4317` (gRPC) or `4318` (HTTP) ► Tempo | 7 days |
| Probes | blackbox exporter calls each address over the tailnet; a 2xx, a redirect (301, 302, 303, 307, 308), 401 or 403 counts as an answer | |

| Alert | Fires when |
|---|---|
| `EndpointDown` | an address does not answer |
| `ApplicationOutOfSync`, `ApplicationUnhealthy` | an Argo CD application drifts or degrades |
| `ExternalSecretFailing` | a Secret cannot be read from OpenBao |
| `OpenBaoSealed` | OpenBao is sealed |
| `GarageNodeDown` | a Garage node is unreachable |
| `PostgresBackupStale`, `OpenBaoSnapshotStale` | a backup is overdue |

Alertmanager sends to email and Slack, and pings a healthchecks.io heartbeat. If the heartbeat stops, the outside service tells you the homelab is down.

- `PostgresBackupStale` reads the barman-cloud plugin's `barman_cloud_cloudnative_pg_io_last_available_backup_timestamp`. CloudNativePG's own `cnpg_collector_last_available_backup_timestamp` stays at 0 when backups go through the plugin.
- `KubeCPUOvercommit` and `KubeMemoryOvercommit` are off (`defaultRules.disabled` in the kube-prometheus-stack values). They ask whether the pods would still fit after losing the biggest node; with one worker for every app, the answer is always no.
- To add an alert, add a rule to `gitops/local/observability/templates/rules.yaml`; to turn off one of the stack's rules, add its name under `defaultRules.disabled`.

### Security

- Reachable only on the tailnet; HTTPS everywhere, with Tailscale certificates.
- No OpenSSH: admins use Tailscale SSH. The firewall drops whatever does not come over the tailnet or the cluster network.
- Pod Security `restricted` everywhere except `tailscale`, `monitoring` and `telemetry`, which need host access.
- k3s encrypts Secrets at rest and writes an API audit log.
- Every credential inside the cluster is generated, stored in OpenBao and handed to one consumer. OpenBao policies are least-privilege.
- Keycloak requires TOTP. Argo CD, OpenBao, Headlamp, Kafka UI and the consoles admit only `homelab-admins`; Open WebUI admits `homelab-users` and `homelab-admins`.
- chat-bridge admits calls from the `chat` namespace only, and holds no credential: the agents check the caller's own token.
- The Kubernetes API accepts Keycloak ID tokens for the audience `headlamp` only, under the prefix `oidc:`, so they never collide with `system:` names.

### Repository layout

```text
ansible/
  inventory/           hosts.example.yml · group_vars/{all,control_plane,workers}.yml
  playbooks/           servers · bootstrap · openbao · pin
  roles/               base · firewall · power · tailscale · garage · k3s · cluster_bootstrap · openbao
gitops/
  values.yaml          components, apps registry, pod security
  versions.yaml        third-party charts and images
  values/              one file per third-party chart
  local/               the homelab's own charts
  releases/            one version file per app chart
  templates/           projects, components, apps, shared helpers
tailscale/policy.hujson
tools/                 render.py · policy.py · versions.py · lint-values.yaml
.github/workflows/     check · release · promote
Makefile
```

### Extend it

**Add an app**

1. Publish its image and chart to `ghcr.io/<owner>` from the app's repository.
2. Add it under `apps:` in `gitops/values.yaml` with the fields it needs, a `description` for the Map, and `map.<name>.links` for what it reaches that its fields do not say (an outside service, a non-app node).
3. Its first release adds `gitops/releases/<chart>.yaml` through the promote pull request; until then Argo CD skips it.
4. If it has `secrets:`, store them with `make secret-set SECRET=apps/<name> KEYS="…"`.
5. Open a pull request to develop, then release.

**Add a component**

1. Third-party chart: add its repository and version under `charts:` in `gitops/versions.yaml`, and its values in `gitops/values/<name>.yaml`. Local chart: add `gitops/local/<name>/` and set `chart: local`.
2. Add it under `components:` with its namespace and wave.
3. A new namespace goes in the `namespaces` chart, and it needs a `podSecurity` entry if `restricted` is too strict.
4. Pods that must run on the control plane need `nodeSelector` `node-role.kubernetes.io/control-plane: "true"` and a toleration of its taint.
5. Give it a `map:` entry: a node per thing it runs, with its `label`, `kind`, `description` and `links`, so it appears on the Map. A database of its own goes under `databases:`.

**Add an outside service to the Map**

1. Add it under `map.outside` in `gitops/values.yaml`, with a `label` and a `description`.
2. Add a link to it from the node that reaches it, with its `kind`.

**Add a homelab UI to the Platform page**

1. Add its card to `PORTAL_LINKS`, with its group, its description, its `issues` (`{{ include "homelab.github" . }}/<repository>/issues`) and, for admins' tools, `"adminOnly": true`. A card in the group `Apps` is also one of the portal's apps.
2. Open a pull request to develop, then release.

**Add a console**

1. Add `<name>:` under `consoles:` in `gitops/values.yaml`, with the `namespace`, `service` and `port` of the UI.
2. Add its card to `PORTAL_LINKS`, with `"adminOnly": true` and its `issues`.
3. Open a pull request to develop, then release. The client `consoles` gains the redirect when Keycloak syncs.

**Add a server**

1. Install Ubuntu, then join it to the tailnet with `tag:server`.
2. Add it under `workers:` in `ansible/inventory/hosts.yml`.
3. Run `make servers`.

### Checks

`make check` runs what CI runs:

| Step | Checks |
|---|---|
| `make lint` | yamllint, ansible-lint (production profile), ruff, ty, `helm lint` of every local chart and of `gitops/` |
| `make render` | renders every component and app into `.cache/render` with `tools/render.py`, using the released charts |
| `make validate` | kubeconform on the rendered manifests, and that every tag in the tailnet policy has an owner |

CI runs `make check` on every pull request and on develop. On a pull request to main, Tailscale also runs the policy's `tests` against the live tailnet.
