# Homelab Q&A

Short answers. The README explains the whole design and the DevOps guide gives every job as steps.

## Design

**Why two servers with different jobs?**
Each one fails on its own terms. The control plane keeps delivery, secrets and observation, so it can still see and report when the worker breaks. The worker carries the heavy load: data services, the LLM and the apps. Its failure does not take the eyes down with it.

**Why one cluster and not one per server?**
One cluster means one Argo CD, one set of secrets, one API and one place to look. Placement comes from a node taint and node selectors, not from separate clusters to keep in step.

**Why does the control plane carry a taint?**
So nothing lands there by accident. A component that belongs there says so with a node selector and a toleration. Everything else goes to the worker.

**Why do the nodes talk over Tailscale?**
The servers can sit on any network. Their Kubernetes addresses, the pod network (flannel over `tailscale0`) and Garage replication all use the tailnet, and the firewall drops everything else.

**Why does Garage run on the hosts and not in the cluster?**
Backups must outlive the cluster. etcd snapshots need S3 before the cluster exists, and a lost cluster must not take its own backups with it. Garage keeps every bucket on both disks.

**Why OpenBao?**
Every credential has one source, one policy, an audit trail and a backup. Apps only see Kubernetes Secrets that External Secrets writes from it, and no secret lives in git.

**Why do the Ingresses also answer on port 80?**
Port 80 only redirects to HTTPS. It lets the Tailscale proxy advertise the Service at once, so the policy approves it and the certificate follows. Without it, an HTTPS-only Service waits for a certificate that waits for the approval.

**Why oauth2-proxy in front of some UIs?**
Prometheus, Alertmanager, Alloy and llama-swap have no sign-in. One small oauth2-proxy per UI puts Keycloak in front of each, with one shared client and the same rule everywhere: only `homelab-admins` gets through. UIs that sign in with Keycloak themselves (Argo CD, Grafana, OpenBao, Kafka UI, Headlamp) keep their own.

**Why Open WebUI for the chat?**
It is a complete chat interface, kept up by its own project. chat-bridge only turns the agents into an OpenAI-compatible API, so the agents stay as they are and the chat can follow Open WebUI's releases.

**What happens when the control plane is down?**
The API, Argo CD, OpenBao, CoreDNS and observation stop. Running pods on the worker keep running, but new connections by Service name fail until it is back. Bring it back first.

**What happens when the worker is down?**
The apps and their data services stop. The control plane keeps watching: the probes fail, and Alertmanager tells you by email and Slack.

## Delivery

**How does a change reach the cluster?**
A pull request to develop, then develop to main. The release workflow tags `vX.Y.Z`, and Argo CD follows the newest tag.

**How do I deploy a new version of an app?**
Tag `vX.Y.Z` on the app's main. Its release workflow publishes the image and the chart, then starts the promote workflow here, which opens a pull request that changes `gitops/releases/<chart>.yaml` and merges itself when CI passes. `make deploy APP=<chart> VERSION=<version>` starts the same workflow by hand, for a snapshot or a rollback.

**Why does deploying an app make a homelab-infra release?**
Argo CD deploys tags, not branches. Each merge to main is tagged, so every deployment is a version you can name and roll back to.

**How do I know a version reached the cluster?**
Slack says so: `Deployed <app> <X.Y.Z>` for an app and `Deployed homelab-infra <vX.Y.Z>` for a release, once Argo CD has synced it and it is healthy. `make show-versions` lists what runs now.

**How do I try a branch before releasing it?**
`make pin VERSION=develop`, then `make unpin` once it is released.

**How are third-party chart versions kept current?**
Renovate opens pull requests against `gitops/versions.yaml`. The k3s and Garage versions in `ansible/inventory/group_vars/all.yml` are changed by hand: [Upgrade k3s](devops_guide.md#upgrade-k3s).

## Running it

**Where is a password?**
In OpenBao, at the path in the README's secrets table. `make login`, then `bao kv get -mount=kv <path>`.

**Why are some applications `Degraded` after a fresh build?**
They wait for the secrets only you can give: `alerting`, `apps/notification-service`, `apps/agent-runtime` and `mcp/grafana`.

**How do I restart an app?**
`make restart APP="<name> <name>"`. It restarts each one and waits for it, and it fails naming any that did not come back. `make logs APP=<name>` shows why.

**How do I reach the Kubernetes API?**
`make kubeconfig` adds the context `homelab`. It goes through `homelab-api.<tailnet>`, and only tailnet admins get in.

**Where are Prometheus, Alertmanager, Kafka UI and Headlamp?**
On the portal's Platform page, for `homelab-admins`. Each card opens `https://<name>.<tailnet>` and asks for Keycloak; an account of `homelab-users` is refused.

**How does the chat know who I am?**
Open WebUI signs you in with Keycloak and sends your own access token with each message. chat-bridge passes it to the agent, which checks that you have its role `agent:<name>`, as it does for every caller.

**Where do I report a problem with a UI?**
On its card on the portal's Platform page: **Issues** opens the GitHub issues of the repository behind it.

**How does Headlamp act as me?**
It sends your Keycloak ID token to the Kubernetes API, which trusts the realm `homelab` for the audience `headlamp` once `make servers` has run. You appear as `oidc:<username>`, and the group `oidc:homelab-admins` is bound to `cluster-admin`. Headlamp's own service account has no rights.

**How do I get a shell on a server?**
`ssh root@<server>.<tailnet>`. It is Tailscale SSH for tailnet admins; OpenSSH is off.

**Where are the logs and traces?**
In Grafana, under Explore: Loki for logs and Tempo for traces. Apps send OTLP to `k8s-monitoring-alloy-receiver.telemetry.svc` on `4317` or `4318`.

**Why must k3s be v1.37.4 or newer on Ubuntu 26.04?**
Ubuntu stacks AppArmor profiles for containers. Older containerd profiles then stop processes in one container from signalling each other, and PostgreSQL cannot stop its own processes. containerd 2.3.8 allows it.
