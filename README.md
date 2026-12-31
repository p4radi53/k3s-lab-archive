# k3s-lab

> [!NOTE]
> **Archived snapshot.** This repository is kept only for learning, templating and portfolio
> purposes. It is no longer maintained, and the live configuration has moved to a private
> repository. Treat it as a reference, not as a description of a running system.

A k3s cluster on Hetzner Cloud (Terraform → Ansible → Argo CD): two nodes, plus a Minecraft node
that Cluster Autoscaler creates only while someone plays. Built to learn DevOps hands-on.
Everything is rebuilt from this repo plus a few secrets in `~/.env`.

```
                         internet
                            │ 80/443 only (Hetzner firewall)
                            ▼
 ┌───────────────── Hetzner fsn1, private network 10.0.1.0/24 ─────────────────┐
 │  k3s-lab-main (CX23)   k3s-lab-worker-1 (CX33)       minecraft node (CX33)  │
 │  k3s server · CCM      Argo CD · cert-manager        only while playing     │
 │  Traefik (hostPort)    monitoring · Loki · CSI       workload=minecraft     │
 │  Cluster Autoscaler    demo app · traefik-internal                          │
 │                        external-secrets                                     │
 └───────────────▲─────────────────────────────────▲───────────────────────────┘
                 │ Tailscale (admin: SSH, kubectl)│ Tailscale (*.int.lab → traefik-internal)
                 └────────────── your Mac ────────┘
```

| Layer | Tool | Where |
|---|---|---|
| Servers, network, firewalls | Terraform | `terraform/` |
| Hardening, k3s, cluster bootstrap | Ansible | `ansible/` |
| Everything inside the cluster | Argo CD (app of apps) | `kubernetes/` |
| App secrets | Bitwarden Secrets Manager + External Secrets | `kubernetes/external-secrets/` |
| SSO | Dex + GitHub org teams | `kubernetes/dex/` |
| Backups | Velero → Cloudflare R2 (bucket in Terraform) | `kubernetes/velero/`, `terraform/r2.tf` |
| Checks, `main` protection | GitHub Actions, repository ruleset | `.github/` |

Why things are the way they are: [`docs/decisions.md`](docs/decisions.md).

## kubectl

`ansible-playbook k3s.yml` writes two kubeconfigs (neither is in Git):

- `~/.kube/k3s-lab.yaml`: daily use, logs in through Dex → GitHub. Needs kubelogin on `PATH`:
  ```sh
  cd "$(mktemp -d)"
  curl -fsSLO https://github.com/int128/kubelogin/releases/download/v1.36.5/kubelogin_darwin_arm64.zip
  echo "59cd4f301122eeee5804db81d0d85d312f5aee5bdd65cb7265f742103a3acad7  kubelogin_darwin_arm64.zip" | shasum -a 256 -c -
  unzip kubelogin_darwin_arm64.zip kubelogin && install -m 0755 kubelogin ~/.local/bin/kubectl-oidc_login
  ```

## Break-glass

When Dex, GitHub or Bitwarden is down (still needs Tailscale):

- **kubectl:** `ssh ops@k3s-lab-main sudo k3s kubectl ...` (k3s admin; no admin cert on the Mac).
- **Grafana:** API only (the login form is hidden): user `grafana-admin`, password from the
  `monitoring/grafana-admin` Secret.
- **Argo CD:** no local admin; use the break-glass kubectl on its Applications.
- **Turn off OIDC for kubectl:** remove the `kube-apiserver-arg` line from
  `/etc/rancher/k3s/config.yaml` on main and `systemctl restart k3s`.

## Add a tenant

A tenant is a team with its own repo, deploying into one namespace.

1. Create the GitHub team `k3s-lab-<name>` in `p4radi53-lab` and add it to Dex's team list
   (`kubernetes/dex/values.yaml`).
2. Add `kubernetes/tenants/<name>.yaml` (optional: `team`, `path`, `revision`, `quota`):
   ```yaml
   repo: https://github.com/<owner>/<repo>.git
   ```
3. Public app: add `<name>` to `kubernetes.namespaces` in `kubernetes/traefik-public/values.yaml`.
4. Open a PR. After merge the `tenants` ApplicationSet creates `tenant-<name>`, which creates the
   namespace, quota, RBAC, the `<name>` AppProject and the `<name>` Application syncing their repo.
   The team can view their namespace with kubectl and get, sync and read logs of `<name>` in Argo CD.

The tenant's repo may hold Deployments, StatefulSets, Jobs, CronJobs, Services (ClusterIP),
ConfigMaps, ServiceAccounts, Ingresses, NetworkPolicies, PodDisruptionBudgets and
HorizontalPodAutoscalers. Not Secrets (public repos), Roles or RoleBindings (a tenant could bind
`admin` and edit its own quota), PVCs (quota 0) or DaemonSets. Kyverno's `tenant-guardrails`
also rejects extra tolerations, `nodeName`, `priorityClassName`, egress rules in NetworkPolicies,
any Ingress class but `traefik`, and `tailscale.com/` annotations or labels.

**Remove a tenant:** delete the file in a PR, then `argocd app delete tenant-<name>`. The
ApplicationSet never deletes a tenant by itself.

## Reboots and k3s upgrades

- **OS updates:** unattended-upgrades installs them; kured reboots a node that needs it between
  03:00 and 05:00 Europe/Berlin, one at a time, not while alerts fire. Rebooting main stops the
  API, Argo CD and the public demo for a few minutes; the tailnet UIs (on the worker) stay up.
  kured posts each step to Slack `#alerts`. Status: `kubectl -n kured logs ds/kured`. `KuredRebootPending` fires after two missed windows.
- **Reboot now** (outside the window): `kubectl cordon <node>`, `ssh <node> sudo systemctl reboot`,
  then `kubectl uncordon <node>`. Worker first; main last.
- **Upgrade k3s** (one minor at a time; read the release notes):
  1. Get the image digest: `docker buildx imagetools inspect rancher/k3s-upgrade:<v1.x.y-k3s1>`.
  2. In `kubernetes/system-upgrade-plans/k3s.yaml` set both `version`s and all three image
     tag@digests; open a PR. Ansible reads the version from there, nothing else to change.
  3. After the merge: `kubectl -n system-upgrade get plans,jobs -w`. Main goes first (API away
     for about a minute, pods keep running), then the worker. `kubectl get nodes` shows the version.

## Backups

Velero backs up all API objects except Secrets, Events and Leases daily at 01:00 UTC to the R2
bucket `k3s-lab-velero`, kept 30 days. Volume data only for pods annotated
`backup.velero.io/backup-volumes: <volume>` (kopia, encrypted with `velero-repo-password` from
Bitwarden; keep a copy of it outside the cluster). Such pods must run on `k3s-lab-worker-1`
(the only node-agent). k3s `state.db` and its token are not backed up: a lost cluster is rebuilt.

- **Status:** `kubectl -n velero get backups,bsl`; alerts `VeleroBackup*` go to Slack.
- **Restore a namespace:** `kubectl -n velero create -f -` with a `Restore` naming
  `backupName: <velero-daily-...>` and `includedNamespaces: [<ns>]`. Existing objects are skipped.

**Restore test** (run after the first install and after Velero upgrades; a 10 GB volume for a
few minutes, cents):

```sh
kubectl create ns restore-test
kubectl -n restore-test apply -f - <<'YAML'
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: data}
spec: {accessModes: [ReadWriteOnce], storageClassName: hcloud-volumes, resources: {requests: {storage: 10Gi}}}
---
apiVersion: v1
kind: Pod
metadata: {name: writer, annotations: {backup.velero.io/backup-volumes: data}}
spec:
  nodeSelector: {kubernetes.io/hostname: k3s-lab-worker-1}
  containers:
    - {name: c, image: busybox:1.37, command: [sh, -c, '[ -f /data/proof ] || date > /data/proof; sleep 1d'], volumeMounts: [{name: data, mountPath: /data}]}
  volumes: [{name: data, persistentVolumeClaim: {claimName: data}}]
YAML
kubectl -n restore-test wait pod/writer --for=condition=Ready --timeout=3m
kubectl -n restore-test exec writer -- cat /data/proof
kubectl -n velero create -f - <<'YAML'
apiVersion: velero.io/v1
kind: Backup
metadata: {name: restore-test}
spec: {includedNamespaces: [restore-test], ttl: 24h}
YAML
kubectl -n velero wait backup/restore-test --for=jsonpath='{.status.phase}'=Completed --timeout=10m
kubectl delete ns restore-test   # also deletes the volume
kubectl -n velero create -f - <<'YAML'
apiVersion: velero.io/v1
kind: Restore
metadata: {name: restore-test}
spec: {backupName: restore-test}
YAML
kubectl -n velero wait restore/restore-test --for=jsonpath='{.status.phase}'=Completed --timeout=10m
kubectl -n restore-test exec writer -- cat /data/proof   # same timestamp as before = pass
kubectl delete ns restore-test; kubectl -n velero delete restore restore-test
```

The test backup expires after 24h. A `PartiallyFailed` phase means the volume wasn't copied: see
`kubectl -n velero get podvolumebackups,podvolumerestores` and the node-agent logs.

## Rebuild

Terraform runs only from `/Users/p4radi53/repos/k8s` (state lives there) and needs
`HCLOUD_TOKEN`, `CLOUDFLARE_API_TOKEN` and `TF_VAR_cloudflare_account_id` from `~/.env`.

1. `kubectl get pvc -A`: CSI volumes survive `terraform destroy` unless their PVCs are deleted first.
2. Delete any `k3s-lab-minecraft-*` server in the Hetzner console (Cluster Autoscaler's, not in
   the state). Destroy only the Hetzner resources; the R2 bucket (`prevent_destroy`) keeps the backups:
   `terraform destroy $(terraform state list | grep '^hcloud_' | sed 's/^/-target=/')`.
3. Tailscale admin console: remove the `k3s-lab-main`, `k3s-lab-operator` and `k3s-lab-ingress-int`
   devices; create a new one-off auth key tagged `tag:k3s`.
4. `terraform apply`; then point the `*.lab` Cloudflare record at main's new IP.
5. `ssh-keygen -R k3s-lab-main; ssh-keygen -R 10.0.1.20`.
6. From `ansible/`: `harden.yml -e ansible_user=root`, `preflight.yml`, `k3s.yml` (needs
   `K3S_AGENT_TOKEN`), `bootstrap.yml`. If preflight finds no private IP,
   `terraform apply -replace='hcloud_server.node["<name>"]'`. The new cluster CA changes the agent
   token's secure form: copy `/var/lib/rancher/k3s/server/agent-token` from main into Bitwarden
   `k3s-agent-token`, or Minecraft nodes can't join.
7. Point `*.int.lab` at traefik-internal's new tailnet IP
   (`kubectl -n traefik-internal get svc traefik-internal -o jsonpath='{.status.loadBalancer.ingress[0].ip}'`).
   Use the break-glass kubectl until Dex is up.
8. Once Argo CD has synced Velero, restore what isn't in Git, per namespace (Secrets come back
   from Bitwarden, not from the backup): see Backups below.
