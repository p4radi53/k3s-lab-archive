# Decisions

Only the choices that aren't obvious from the code. How things work is in the code and the tools' docs.

## How to write one

Add an entry only if **all three** are true:

1. There was a real alternative that we considered seriously.
2. The reason can't be seen in the code or the tool's docs.
3. Undoing it later would cost something: money, a rebuild, a migration or security.

Not a decision: versions, sizes, file paths, config values, rollout steps or status, incident
stories, how a PR was split. A trap tied to one setting goes in a one-line comment next to that setting.

```
- **<What we chose>.** <Why, one sentence>. Not <alternative> (<why not, a few words>).
```

When a decision changes, edit or delete its entry. Git keeps the history.

## Platform

- **Hetzner fsn1: main on a CX23, worker-1 on a CX33, the Minecraft node on a CX33.** Cheapest x86 that
  fits €12–25/month. worker-1 carries the platform and observability, so it gets 8 GB; main stays
  at 4 GB, which shapes most other choices there. The Minecraft node needs 8 GB for the NeoForge
  modpack (Create and friends) on top of the JVM. Not Arm CAX (image issues, out of stock).
- **Minecraft gets its own node, tainted `workload=minecraft`.** The game's tick loop is
  single-threaded and lags when a neighbour takes the CPU or memory; a Prometheus or Argo CD spike
  on worker-1 would be felt by players. Not worker-1 (shared with observability), nor a bigger
  worker-1 (same noisy neighbours, more per month).
- **The Minecraft node exists only while someone plays: Cluster Autoscaler creates it for the
  pending server pod and deletes it once empty.** The game runs a few hours a week; an always-on
  CX33 costs €10.44/month, hourly billing about €0.017 per hour played. Not an always-on node (paid
  while idle), nor Cluster Autoscaler owning worker-1 too (it could delete the node that runs Argo
  CD and observability, and a rebuild would need it first). Accepted: a wake that has to create a
  node takes minutes.
- **One script builds every worker: cloud-init runs `worker.sh` on Cluster Autoscaler nodes, Ansible
  on worker-1.** Cluster Autoscaler can only build nodes through cloud-init; one definition can't
  drift. Not Ansible tasks plus a cloud-init copy (two definitions), `ansible-pull` at boot (Galaxy
  on every wake), nor a Packer image (a pipeline, stale snapshots).
- **Workers join with an agent token, not the server token.** The token sits in Cluster Autoscaler's
  Secret and in every node's user-data; the agent token can only join agents, the server token
  unlocks the cluster CA keys. Pods can't reach the metadata service that serves the user-data
  (only hcloud CSI and CCM need it). Not the server token (a leak loses the cluster), nor
  expiring bootstrap tokens (Cluster Autoscaler's config is static).
- **Admin access only over Tailscale; 22 and 6443 never public.** Needs no inbound port. Not public
  SSH with fail2ban, nor a bastion.
- **Firewalls attach by label.** Workers that Terraform never sees are covered from creation.
- **Node traffic on the private network; no k3s without a 10.0.1.x IP.** Keeps pod traffic off the
  public NIC. Not a netplan workaround (a node that boots without its private IP is replaced).
- **k3s with the built-in cloud controller and servicelb off.** One process with SQLite fits 4 GB;
  Hetzner's CCM replaces both. Not kubeadm or RKE2 (more memory and parts).
- **Terraform → Ansible → Argo CD.** Each tool owns one layer; Git is the source of truth for the
  cluster. Not Terraform's Helm/Kubernetes providers, nor Ansible for everything.
- **The system-upgrade Plans own the k3s version; Ansible reads it from them.** One place to bump,
  and a rebuild installs the version the cluster runs. Ansible only installs (`creates:`). Not
  Ansible upgrading k3s (a hand-run playbook per bump), nor two copies kept in sync by hand.
  `worker.sh` holds a copy that Renovate bumps with the Plans and CI compares.
- **Minecraft nodes are replaced, not patched: no k3s Plan, no kured.** A node lives a few hours;
  each wake installs the current k3s and Hetzner's current Ubuntu image. Not in-place upgrades (the
  Plan cordons every new node on join, kured could reboot it mid-game).
- **kured reboots after unattended-upgrades, 03:00–05:00 Berlin, one node at a time, not while
  alerts fire.** Accepted: rebooting main takes the API and public Traefik down for a few minutes.
  Not unattended-upgrades' own reboots (no lock, both nodes at once), nor reboots by hand (forgotten).
- **Main is tainted `CriticalAddonsOnly`: only Traefik, the CCM, Cluster Autoscaler, k3s's own
  add-ons and node DaemonSets run there.** Unpinned pods (Argo CD) landed on main and ran it out of memory, because
  the scheduler counts requests, not use. Not a `nodeSelector` per app (one forgotten pin is enough),
  nor `NoExecute` (evicts DaemonSets that don't tolerate it). Accepted: when the worker is down,
  nothing moves to main.
- **k3s upgrades and kured reboots cordon but don't drain.** Pinned pods can't move off the worker,
  and the rest can't move to main; a k3s restart keeps containers running and shutdown sends them
  SIGTERM. Not a full drain, nor PDBs (single replicas).
- **kured and the upgrade Jobs run privileged in `privileged` PodSecurity namespaces.** Rebooting
  and swapping the k3s binary need the host. Not reboots over SSH from outside (keys off-cluster).
- **NetworkPolicies with k3s's built-in enforcer: default-deny ingress in every namespace (Kyverno
  generates it, so new namespaces start closed), pods inside it trust each other.** In-cluster
  callers skip the UIs' login, so the network guards Prometheus, Alertmanager and Loki.
  kube-system and tailscale stay open (CoreDNS, hostPort, WireGuard). Not Cilium or Calico
  cluster-wide tiers (CNI swap means a rebuild, more RAM), nor per-pod rules inside a namespace
  (brittle, little gain).
- **Pods reachable from the internet start with default-deny egress plus explicit allows; the
  rest keep open egress.** A public pod is the likely way in, and egress is what an attacker
  needs next (tools, exfiltration, the Hetzner or k3s API). Internal pods need SaaS endpoints
  whose IPs change, and k3s's NetworkPolicy has no FQDN rules, so their allow-lists would be
  `0.0.0.0/0:443` anyway. Not Cilium `toFQDNs` for now (see above).
- **Restricted pods carry `lab.p4radi53.com/egress: restricted`; Kyverno's `block-cloud-metadata`
  skips them and a generated `restricted-egress` denies all their egress; Kyverno rejects pods
  without it in tenant namespaces, `minecraft` and `traefik-public`.** NetworkPolicy has no deny
  rule, so blocking the metadata IP means allowing everything else, and that allow outranks any
  per-namespace default-deny. Tenants' own NetworkPolicies may only allow ingress
  (`tenant-guardrails`): policies add up, so one egress rule of theirs would undo the restriction.
  Not a node firewall (outside Git) or AdminNetworkPolicy (k3s doesn't enforce it); with Cilium,
  one cluster-wide deny replaces this.
- **Admission rules are Kyverno ValidatingPolicies that Kyverno renders into native
  ValidatingAdmissionPolicies; node agents' namespaces and node-exporter are exempt.** The API
  server enforces them, so a Kyverno outage can't block pods. The cost: Kyverno makes no
  PolicyReports for rendered policies, so check running resources with `kyverno apply --cluster`
  before switching one to Deny. Not Kyverno's own webhooks (`Fail` blocks pods, `Ignore` admits
  anything), nor PodSecurity `baseline` labels (whole-namespace exemptions, opt-in per namespace).
  `:latest` stays a plain VAP.
- **Pods must spell out the restricted settings (`runAsNonRoot`, `drop: [ALL]`, no privilege
  escalation, seccomp `RuntimeDefault`); Kyverno rejects a pod that leaves one out, it doesn't fill
  them in.** Missing fields default to the unsafe value, and only validation keeps Git equal to
  what runs. Not Kyverno mutation (Argo CD diffs, a second source of truth). Pods on the `default`
  ServiceAccount must also turn off the token mount; controllers use their own accounts.
- **CI runs static checks only.** No cluster credentials in GitHub.
- **jj, one workspace per agent.** jj snapshots the working copy, so two agents in one folder would
  mix their changes.
- **`main` only through PRs with green CI; no admin bypass.** Agents use the user's credentials, so
  a bypass would be theirs too. Not required approvals (you can't approve your own PR), nor bot
  PRs (PRs opened with `GITHUB_TOKEN` don't trigger the checks).
- **The demo app and its image tag bumps live in `p4radi53/k3s-lab-demo`; its Argo CD AppProject
  allows only workload, networking and scaling kinds in `demo` (no Secrets or RBAC).** The `k3s-lab-bot`
  app commits each new tag there, past that repo's ruleset; a leaked bot key then reaches only
  `demo`. Not the bump in this repo: no bypass can be limited to one file, so the bot could have
  rewritten any manifest. Not the GitHub Actions app as the bypass: any workflow pushed to any
  branch acts as it.
- **Tenant namespaces belong to the platform (`kubernetes/tenants/`, `charts/tenant/`), not to the tenant's repo.**
  The namespace, its labels, ResourceQuota and LimitRange are what fence a tenant in, so the tenant
  must not be able to change them; its AppProject allows no cluster-scoped kinds. Not
  `CreateNamespace=true` in the tenant's Application (an unmanaged namespace with no quota).
- **Tenants are one file each, rendered by an ApplicationSet through a local Helm chart.** Every
  tenant gets the same guardrails from `charts/tenant/`; onboarding is one small file. Not
  Kustomize (per-tenant names spread over six resources make poor patches, and its namespace
  override would move the AppProject out of `argocd`), nor hand-copied folders (they drift).
- **The ApplicationSet controller never deletes Applications (`create-update`).** A glob typo or
  an edited ApplicationSet must not delete every tenant; offboarding is two steps (remove the file,
  then `argocd app delete tenant-<name>`). The ApplicationSet also has `Prune=false,Delete=false`
  and `preserveResourcesOnDeletion`, so deleting it keeps the tenants. Not `sync`: Argo CD has no
  minimum-count guard.
- **The `bitwarden` ClusterSecretStore serves only namespaces labelled `lab.p4radi53.com/platform`.**
  It reads (and can write) every platform secret, so a tenant must never reach it; tenants will
  get their own Bitwarden project and a namespaced SecretStore. An allowlist, so a namespace
  nobody labelled fails closed. Not "no tenant label" (a namespace that forgot the label would
  get everything), nor a list of names in the store.
- **Renovate through Mend's hosted GitHub App for now; every PR merged by hand.** One config covers
  Argo CD charts and their copies in CI, k3s and the Tailscale apt pin, and an App's PRs trigger
  CI. Not Dependabot (no Argo CD or regex managers). Self-host it later, in Actions as our own
  GitHub App (TODO in `.github/renovate.json`); not with `GITHUB_TOKEN` (its PRs don't trigger
  checks) or a PAT (long-lived, all the owner's rights).

## Bootstrap

- **Ansible installs only what Argo CD can't start without:** the CCM (no pod schedules before it),
  Argo CD with the `root` app, and the starting Secrets (`hcloud`, `grafana-admin`, the Bitwarden
  token). Everything else comes from Git.
- **One Hetzner token for Terraform, the CCM and CSI.** One token to manage. Not a scoped CCM token.
- **CCM with routes and load balancers off.** Flannel does pod routing; there is no paid load balancer.
- **Argo CD trimmed (no bundled Dex or notifications), app of apps.** Saves memory;
  adding an app is one file in `kubernetes/argocd/`.

## Ingress and TLS

- **Public Traefik from the upstream chart in `traefik-public`, on hostPort 80/443 on main; k3s's
  bundled Traefik is disabled.** A Hetzner load balancer costs money. In `kube-system` Traefik sat
  next to the Hetzner tokens and couldn't watch its own namespace (for the Ingress status) without
  reading them. The `traefik-public` app owns the traefik.io CRDs. Accepted: ingress is a single
  point of failure.
- **Public Traefik reads Secrets only in the namespaces it serves (`demo`) and `traefik-public`,
  which holds its middlewares; our own RBAC replaces the chart's.** The chart's ClusterRole reads
  every Secret, and `kube-system` holds the Hetzner tokens. Not the chart's `rbac.namespaced`: it
  can't read IngressClasses, so Ingresses with `ingressClassName` would be ignored.
- **A public Ingress serves exactly `<namespace>.lab.p4radi53.com`; Kyverno rejects any other host,
  a rule without a host and a `defaultBackend`.** Whoever can write to one namespace (the demo repo)
  must not take over another app's hostname or catch all traffic. A namespace name is already a
  valid DNS label, so it needs no conversion. Not a per-namespace allow-list (one more list to keep).
- **A second Traefik for the tailnet, behind one Tailscale LoadBalancer, with one `*.int.lab`
  wildcard certificate.** One proxy pod for any number of UIs, our own domain, and only the wildcard
  in CT logs. Not a Tailscale Ingress per app (one pod and one `ts.net` name each), split DNS (needs
  our own nameserver), or one Traefik with two entrypoints (the public one would serve internal hosts).
- **Let's Encrypt: HTTP-01 for public names, DNS-01 (Cloudflare token scoped to the zone) for the
  wildcard.** Tailnet names can't be validated over HTTP. No ACME email.
- **Minecraft enters through mc-router on worker-1's hostPort 25565, not on worker-2.** The game
  node stays free of public ports and can come and go (scale-to-zero later); mc-router reads the
  hostname in the Minecraft handshake and drops scanners. Not hostPort on worker-2 (needs a
  Primary IP, blocks autoscaling), nor a TCP entrypoint on Traefik (blind forward through main).
- **Cloudflare records set by hand.** There are only three. They change on a rebuild; automate them
  (Primary IP, external-dns) if that starts to hurt.
- **No login on Prometheus, Alertmanager or the traefik-internal dashboard.** Accepted while the
  tailnet holds only the admin's devices.
- **Demo app: CI builds the image, a bot commits the tag, Argo CD deploys.** CI needs no cluster
  credentials. Not `latest`, nor `kubectl set image` from CI.

## Observability

- **kube-prometheus-stack, Loki (single binary, 7 days) and Alloy, the heavy parts on the worker.**
  Not Loki's scalable modes (object storage, more pods), nor Promtail (deprecated).
- **Grafana is disposable: no PVC, dashboards and datasources from Git.**
- **Alloy reads pod logs through the Kubernetes API; a second Alloy on main tails the API server's
  audit log as root, with only that directory mounted read-only.** No privileged pod or hostPath for
  pod logs. The audit log is a root-only file on main, so its reader needs root; it sits in
  `kube-system` with no API token, no RBAC and all capabilities dropped. Not the audit webhook
  backend (one more endpoint the API server depends on; the file stays the record when Loki is down).
- **Our own alerts for Argo CD, cert-manager, node pressure and OOM kills; Loki's ruler sends to
  the same Alertmanager.** The chart's defaults don't cover these.

## Tailscale

- **The operator only exposes traefik-internal (and anything that needs its own device); proxies use
  ProxyClass `worker-small`.**
- **MagicDNS and HTTPS on; names end up in CT logs.** Only the names are public; 100.x addresses
  don't route on the internet. Never Funnel; no sensitive words in device names.

## Secrets

- **Bitwarden Secrets Manager + External Secrets; Git holds only `ExternalSecret`s.** Nothing
  secret, even encrypted, in a public repo; rotation happens in one place; a rebuild needs one token.
  Not Sealed Secrets or SOPS (encrypted blobs in a public repo), Vault (RAM, unseal work), or
  Infisical (Bitwarden is already in use).
- **The Bitwarden SDK server from its own chart.** The copy bundled with ESO logs in on every request
  and gets rate-limited (429).
- **ESO without webhook or cert-controller.** Two fewer pods; the CRD schemas still validate.

## SSO

- **Standalone Dex with GitHub org teams as groups.** A small stateless pod; users already have
  GitHub. Not Keycloak or Authentik (a database, hundreds of MiB), nor Argo CD's bundled Dex
  (the identity provider would move with Argo CD upgrades).
- **Two teams for everything: `k3s-lab-admin` and `k3s-lab-viewer`.** One place to grant or revoke
  access. Not per-app teams.
- **Gate twice: Dex issues tokens only to those teams, and each app denies groups it can't map.** An
  app with a wrong config still can't let a stranger in.
- **Pods and the API server call Dex at its tailnet URL.** One issuer URL; kube-proxy routes the
  LB VIP inside the cluster. Not a CoreDNS rewrite.
- **kubectl through kubelogin and a structured `AuthenticationConfiguration`.** Per-person identity
  and rights in Git; the config reloads without a restart. Not `--oidc-*` flags (no CEL, a restart
  per change), the Tailscale API proxy (tailnet identity, not teams), Pinniped or Teleport.
- **Tokens: 1h ID tokens, a new login after 24h idle or 7 days.** Removing someone from a team takes
  effect within an hour.
- **Argo CD logs in through Dex; its config stays in `ansible/bootstrap.yml`.** Moving Argo CD under
  its own management means removing its k3s HelmChart, which uninstalls it. Not Argo CD's bundled
  Dex (a second Dex), nor patching argocd-cm from Git (helm-controller and Argo CD would fight).
- **Break-glass: `k3s kubectl` on main over SSH, plus the local Grafana admin over the API.** They
  need only Tailscale, not Dex, GitHub or Bitwarden. Grafana hides its login form and goes straight
  to Dex, so the admin password works only for API calls; basic auth stays on because the
  dashboard and datasource sidecars reload Grafana with it. Not the admin-cert kubeconfig on the
  Mac: a copied file is a year of `system:masters` that only a CA rotation revokes; an SSH key
  comes off `authorized_keys`. No local Argo CD admin: its password skipped SSO and 2FA, argocd-server
  accepts traffic from every pod, and kubectl can do anything it could.
- **OAuth secret names: `<issuer>-oauth-client-<part>`** (e.g. `dex-grafana-oauth-client-secret`).
  The name says where the client is registered.

## Backups

- **Velero to Cloudflare R2, daily, kept 30 days.** Restores per namespace through the API. Not a
  systemd timer copying k3s `state.db` with restic (all or nothing, no volumes), nor CSI snapshots
  (Hetzner's driver has none). Accepted: `state.db` and the k3s token are not backed up; a lost
  cluster is rebuilt from Git, then Velero restores what Git doesn't hold.
- **Volume data opt-in (kopia file-system backup), node-agent only on the worker.** Prometheus and
  Loki history is disposable, and copying it live is neither consistent nor cheap on 4 GB nodes.
- **Secrets are left out of backups.** Velero stores objects unencrypted in the bucket, and every
  Secret comes back from Bitwarden or Ansible. Accepted: a restore re-creates Tailscale devices and
  re-issues certificates.
- **R2, not Hetzner Object Storage.** Another provider survives losing the Hetzner account, and it
  is free at our size. Not Hetzner (same failure domain, €6.49/month flat).
- **Bucket in Terraform, its access key made by hand.** A key made by Terraform would sit in the
  plain local state, and Terraform's token would need to mint tokens.
