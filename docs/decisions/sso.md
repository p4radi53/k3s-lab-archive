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
