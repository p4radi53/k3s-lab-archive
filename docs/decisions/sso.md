# SSO: Dex with GitHub for internal UIs

Internal users (the owner and coworkers on the tailnet) log in to internal UIs with their GitHub
account. Dex is the OIDC issuer at https://dex.int.lab.p4radi53.com (tailnet only, through
traefik-internal); GitHub org `p4radi53-lab` is its upstream, and its teams are the groups. Grafana is
the first consumer. Code: `kubernetes/dex/`, `kubernetes/argocd/dex.yaml`,
`kubernetes/external-secrets/manifests/{dex-github,dex-clients,grafana-oauth}.yaml`, the `grafana`
section of `kubernetes/monitoring/values.yaml`. Follow-ups: `docs/backlog/sso.md`.

```
browser ──tailnet──▶ traefik-internal ──▶ Grafana ─┐ redirect
   │                                               ▼
   └──────────tailnet──▶ traefik-internal ──▶ Dex ──▶ GitHub (org p4radi53-lab, teams)
Grafana pod ──https://dex.int.lab…──▶ 100.72.x (LB VIP, kube-proxy) ──▶ traefik-internal ──▶ Dex
```

## Decisions

### 2026-12-26 · Standalone Dex (chart 0.26.0, Dex v2.46.0) with the GitHub connector
- **Decision:** Dex from its own Helm chart in namespace `dex`, one replica on the worker
  (10m/32Mi request, 96Mi limit), storage in Kubernetes CRDs, no local password DB. GitHub OAuth app
  as the only connector. One static client per app with native OIDC (`grafana` now).
- **Why:** Dex is one small stateless pod; GitHub is where the owner and coworkers already have
  accounts, and org teams give group membership without running a user directory. CRD storage
  needs no database or volume: losing it only logs everyone out.
- **Rejected:** Keycloak and Authentik (a JVM or Python app plus PostgreSQL/Redis: hundreds of MiB on
  4 GB nodes, and a user store we'd have to run); Firebase Auth (customer identity for apps, not
  workforce SSO with groups); the Dex bundled with Argo CD (Grafana would depend on Argo CD's
  install and its config, which `bootstrap.yml` owns, and Argo CD upgrades would move the IdP).

### 2026-12-26 · Naming: org `p4radi53-lab`, teams `k3s-lab-admin` / `k3s-lab-viewer`
- **Decision:** two flat, visible GitHub teams that apply cluster-wide, named `<system>-<persona>` with
  singular personas. Dex sends team slugs (`teamNameField: slug`), so groups read
  `p4radi53-lab:k3s-lab-admin`. Every app maps these two; an app-specific team (e.g. `grafana-editor`)
  only for an exception. No middle persona (`editor`) until someone needs it.
- **Why:** with a handful of users, one pair of teams is one place to give or take access. Slugs are
  lowercase and only change on a rename, which then breaks mappings visibly. Flat teams avoid relying
  on whether inherited (parent) teams show up in Dex's groups; Grafana checks `admin` first, so admins
  don't also need `viewer`. Org and team names aren't secret (they're in this public repo).
- **Rejected:** per-app teams for every app (a new pair and more clicks per coworker per app); layer
  personas (`platform-admin`, `observability-viewer`, …: several teams per person for the same result);
  org `k3s-lab` (groups `k3s-lab:k3s-lab-admin` repeat themselves).

### 2026-12-26 · Gate twice: Dex team filter and deny-by-default in each app
- **Decision:** the connector's `orgs[].teams` lists the two teams, so an org member in neither gets no
  token. Each app also maps groups to roles and denies the rest: Grafana uses `role_attribute_strict`
  with no default role.
- **Why:** the company pattern is "app assigned to groups in the IdP" plus app RBAC. Dex has no
  per-app assignment, only one connector filter, so the filter answers "may use internal SSO at all"
  and each app answers "which role". A future app that forgets its deny setting still can't let a
  stranger in.

### 2026-12-26 · OAuth app owned by the personal account, for now
- **Decision:** the GitHub OAuth app (callback `https://dex.int.lab.p4radi53.com/callback`) belongs to
  the owner's personal account, not the org.
- **Why:** the owner's choice; it can be transferred to the org later (app → Transfer ownership, then
  accept under the org's pending transfers). GitHub doesn't document whether the client ID/secret
  survive a transfer; if they change, only the Bitwarden values change.
- **Gotcha:** new orgs restrict third-party OAuth apps by default (org-owned apps are exempt). An org
  owner must grant the app access to `p4radi53-lab` once (the "Grant" button on the first login, or
  Org → Settings → Third-party access); until then Dex can't see team membership and everyone is denied.

### 2026-12-26 · Secret names follow the vault's `<issuer>-oauth-client-<part>` convention
- **Decision:** Bitwarden names start with the issuer the client is registered at, as for
  `ts-oauth-client-*` (a client at Tailscale): `github-oauth-client-id` / `-secret` for Dex's app at
  GitHub, and `dex-<client>-oauth-client-secret` for each Dex static client
  (`dex-grafana-oauth-client-secret`: a random string we generate; later
  `dex-argocd-oauth-client-secret` etc.). Kubernetes: `dex/dex-github`, `dex/dex-clients` (one key per
  client) and a copy for each app (`monitoring/grafana-oauth`). Dex reads them as env vars (`$VAR` in
  the connector, `secretEnv` for clients); its rendered config Secret holds only the references.
- **Why:** one convention for every OAuth client in the vault; the name says where the client lives,
  and all Dex clients sort together. Dex needs every client's secret, so in Kubernetes they're
  gathered in `dex/dex-clients`; each app reads only its own copy.
- **Rejected:** `dex-client-<client>` (breaks the vault's existing naming); `grafana-oauth-client-secret`
  (reads as a client registered at Grafana); secrets inline in `config` (the chart puts `config` into
  a Secret rendered from this public repo).
- **Gotcha:** Dex and Grafana read the values only at start: after creating or rotating a secret,
  restart both pods. Grafana's reference is `optional`, so a missing Secret disables SSO instead of
  stopping Grafana.

### 2026-12-26 · Pods reach the issuer through the tailnet LB IP: no CoreDNS rewrite
- **Decision:** Grafana's backend calls `https://dex.int.lab.p4radi53.com` (token, userinfo) at the same
  URL as the browser. No `coredns-custom` rewrite, no internal service URL.
- **Why:** checked on 2026-12-26 from the Grafana pod on the worker (which has no host Tailscale):
  the public record resolves to `100.72.119.100`, and HTTPS to it works, while main's own tailnet IP
  times out. The address is the `traefik-internal` Service's LoadBalancer ingress with
  `ipMode: VIP`, so kube-proxy routes it to the Traefik pod inside the cluster. TLS uses the real
  wildcard certificate, so the issuer URL and certificate match with no extra config.
- **Rejected:** a CoreDNS rewrite to the `traefik-internal` Service (works, but adds a k3s-specific
  ConfigMap that duplicates what kube-proxy already does); internal `token_url`/`api_url` on
  `dex.dex.svc:5556` (plain HTTP inside, and two URLs for the same issuer).
- **Gotcha:** this relies on the Cloudflare record `*.int.lab` matching the current tailnet IP (which
  users need anyway) and on the Tailscale operator keeping `ipMode: VIP`. If it ever reports
  `ipMode: Proxy`, kube-proxy stops short-circuiting and pods can't reach Dex: add the CoreDNS rewrite
  then.

### 2026-12-26 · Grafana: generic OAuth against Dex, local admin as break-glass
- **Decision:** `auth.generic_oauth` with PKCE and refresh tokens; `k3s-lab-admin` → Admin,
  `k3s-lab-viewer` → Viewer, anything else `''` with `role_attribute_strict = true` (denied).
  `allow_assign_grafana_admin = false`; the login form and the `grafana-admin` user stay.
  `server.root_url` is set so the redirect URI matches the one Dex has registered.
- **Why:** server admin stays with the break-glass account, which doesn't depend on Dex, GitHub or
  Bitwarden.

### 2026-12-26 · kubectl through Dex: kubelogin + structured API server authentication
- **Decision:** the API server trusts Dex as a JWT issuer through a structured
  `AuthenticationConfiguration` (`/etc/rancher/k3s/authentication-config.yaml`, written by
  `ansible/k3s.yml`, passed with `kube-apiserver-arg: authentication-config=…`). Audience `kubelogin`, a
  public Dex client (PKCE, no secret). Username from `email`, groups from `groups`, both prefixed
  `oidc:`; CEL rules again require one of the two teams and refuse `system:` names. RBAC in Git
  (`kubernetes/rbac/`, Argo CD app `rbac`): `oidc:p4radi53-lab:k3s-lab-admin` → `cluster-admin`,
  `oidc:p4radi53-lab:k3s-lab-viewer` → `view` (no Secrets). kubelogin v1.36.5 on the Mac, tokens in
  the macOS keychain.
- **Why:** the k3s admin certificate is `system:masters` (RBAC can't limit or revoke it), valid a year,
  and was used every day. OIDC gives per-person identity, short tokens and rights in Git, with the same
  GitHub teams as every other app. Structured config is GA on k3s 1.37, adds CEL validation, and the
  API server reloads it when the file changes, so only adding the flag restarts k3s.
- **Rejected:** `--oidc-*` flags (no CEL, every change restarts k3s); the Tailscale operator's API
  server proxy (less work, but identity is the tailnet login, not GitHub teams; maybe later as a second
  way in); Pinniped (two components, built for clusters where you can't set API server flags);
  Teleport (hundreds of MiB, the good parts are paid); short-lived certificates from Vault/step-ca
  (another system to run).
- **Reaching the issuer:** the API server is a host process on main, not a pod. Checked from the host:
  `dex.int.lab.p4radi53.com` → `100.72.119.100`, and nat `OUTPUT → KUBE-SERVICES` routes that LB IP to
  the traefik-internal pod, so discovery works from the host with the system trust store. Same caveat
  as the pods (`ipMode: VIP`, the `*.int.lab` record).
- **When Dex is down:** the JWT authenticator fetches Dex's keys in the background, so the API server
  starts and serves certificate and service-account requests; only OIDC logins fail. To be confirmed
  in the rollout test (Dex scaled to 0, k3s restarted).

### 2026-12-26 · Token lifetimes: ID tokens 1h, log in again after 24h idle or 7 days
- **Decision:** Dex `expiry`: `idTokens: 1h`, `refreshTokens.validIfNotUsedFor: 24h`,
  `absoluteLifetime: 168h`. For all clients (Grafana too).
- **Why:** before, Dex's defaults (24h ID tokens, no absolute limit) let an active session refresh
  forever, which companies don't allow for admin access. A refresh re-reads GitHub teams, so removing
  someone takes effect within an hour. Logging in again is usually one click, as GitHub keeps its own
  browser session. 7 days rather than a company-style 24h: a one-person lab, not a compliance target.

### 2026-12-26 · Break-glass: the admin kubeconfig in its own file, out of daily use
- **Decision:** `k3s.yml` writes the admin certificate kubeconfig to `~/.kube/k3s-lab-break-glass.yaml`
  (0600) and the daily, credential-free kubelogin kubeconfig to `~/.kube/k3s-lab.yaml`. It prints the
  certificate's end date; `--tags break-glass` refreshes it. Runbook: `docs/runbooks/break-glass.md`.
- **Why:** it needs none of Dex, Traefik, GitHub or Bitwarden, only Tailscale. It doesn't need SSH to
  main either, which the owner wants out of daily use. A restart doesn't change it; a rebuild (new CA)
  or the yearly renewal does, and both go through `k3s.yml` anyway.
- **Rejected for now:** encrypting the file (`age`, not installed; where its key lives is undecided);
  a Bitwarden note (writing it from Ansible needs a Bitwarden token that can write, kept on the Mac);
  `ssh main sudo k3s kubectl` as the only way (depends on SSH); a Hetzner console password for `ops`.

### 2026-12-26 · Gotcha: a CEL rule that doesn't compile stops the API server
- **What happened:** the first rollout used `claims.?groups.orValue([]).exists(...)`. Claim values are
  typed `any`, so it doesn't compile, and kube-apiserver exits at start with "invalid authentication
  configuration": k3s crash-looped for about 2 minutes (pods kept running). Fixed on main by hand,
  then in `ansible/k3s.yml`: `has(claims.groups) && dyn(claims.groups).exists(...)`.
- **How to test a change safely:** while the API server runs, it checks the file on every change and
  keeps the old config if the new one is invalid. Edit the file on main, wait about a minute, and
  check `journalctl -u k3s | grep 'authentication config'` ("reloaded" vs "failed to validate") or
  the metric `apiserver_authentication_config_controller_automatic_reloads_total{status=...}`. Only
  restart k3s (or run `k3s.yml` with a `config.yaml` change) once it says "reloaded".

### 2026-12-26 · Argo CD logs in through Dex; config stays in bootstrap.yml
- **Decision:** Argo CD's `oidc.config` against the cluster's Dex (client `argocd`, PKCE plus a
  client secret from Bitwarden `dex-argocd-oauth-client-secret`, read as `$argocd-oidc:client-secret`).
  RBAC: `k3s-lab-admin` → `role:admin`, `k3s-lab-viewer` → `role:readonly`, `policy.default: ""`.
  `global.domain` sets argocd-cm `url` (the redirect URI). The local `admin` stays until SSO is
  tested, then a follow-up PR sets `admin.enabled: false`.
- **Where the config lives:** in the Argo CD HelmChart in `ansible/bootstrap.yml`
  (`--tags argocd`), not in Git through Argo CD. Moving Argo CD under its own management means
  removing that HelmChart, and k3s's helm-controller uninstalls a chart whose HelmChart goes away, so
  it is its own migration (backlog/sso.md), not part of the SSO change.
- **Rejected:** Argo CD's bundled Dex (a second Dex with its own GitHub app); patching argocd-cm from
  Git (helm-controller and Argo CD would overwrite each other); a CLI client (`cliClientID`): kubectl
  already does everything the CLI would.
