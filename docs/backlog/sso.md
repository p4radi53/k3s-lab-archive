# SSO follow-ups (Dex + GitHub)

Status: Grafana and kubectl done, Argo CD in PR · Added: 2026-12-26 · Decision: decisions/sso.md

Each item is its own PR. Every consumer maps the same two groups, `p4radi53-lab:k3s-lab-admin` and
`p4radi53-lab:k3s-lab-viewer`, and denies the rest. Client secrets go in Bitwarden as
`dex-<client>-oauth-client-secret`, with a key in `dex/dex-clients` plus a copy in the app's namespace.

## 1. Argo CD SSO, then disable the local admin
Status: SSO in PR (config in `ansible/bootstrap.yml`, see decisions/sso.md). Rollout after merge:
1. Before merging: Bitwarden secret `dex-argocd-oauth-client-secret` (`openssl rand -hex 32`) in
   project `k3s-lab`. Without it `dex-clients` can't sync and Dex's new env var has no key.
2. After merging: `kubectl -n argocd get externalsecret argocd-oidc` SecretSynced; the Dex pod restarted.
3. From `ansible/`: `ansible-playbook bootstrap.yml --tags argocd --check --diff`, then without `--check`.
4. Test: "Log in via GitHub (Dex)" as admin (can sync) and as viewer (read-only); admin password still works.
5. Follow-up PR: `admin.enabled: "false"`; delete `argocd-initial-admin-secret`.
Later: Argo CD manages itself (own Application + values in Git). Needs a plan for handing the release
over from k3s's helm-controller without an uninstall.
- Argo CD's `oidc.config` against Dex (not its bundled Dex), client `argocd`, Bitwarden
  `dex-argocd-oauth-client-secret`. RBAC: `g, p4radi53-lab:k3s-lab-admin, role:admin` and
  `g, p4radi53-lab:k3s-lab-viewer, role:readonly`; `policy.default: ""`.
- Argo CD is installed by `ansible/bootstrap.yml`, so its ConfigMaps change there (or Argo CD starts
  managing itself first).
- Once SSO works: `admin.enabled: "false"`. Break-glass is then kubectl (item 3), not a password.
- Gotcha: Argo CD's server calls Dex from a pod, like Grafana; the LB-VIP path from decisions/sso.md
  covers it.

## 2. oauth2-proxy for UIs without OIDC
- One shared oauth2-proxy (~20 MiB) as a Traefik `forwardAuth` middleware on traefik-internal, client
  `oauth2-proxy`, Bitwarden `dex-oauth2-proxy-oauth-client-secret` plus its cookie secret.
- For the Traefik dashboard, Prometheus and Alertmanager. Group per route (e.g. the Traefik dashboard
  only for `k3s-lab-admin`): check in the oauth2-proxy docs that `allowed_groups` on the auth URL works
  before relying on it.

## 3. kubectl through Dex (kubelogin, API server OIDC)
Status: in PR, see `backlog/kubelogin.md` (rollout and follow-ups).
- Separate from the UI work: the **API server** trusts Dex. It's k3s server config on main
  (structured `AuthenticationConfiguration` via `kube-apiserver-arg`), changed by Ansible with a k3s
  restart, not by Argo CD.
- Client `kubelogin` is **public** (PKCE on the Mac), so it has no client secret. Username/group claim
  prefix `oidc:`; ClusterRoleBindings `oidc:p4radi53-lab:k3s-lab-admin` → `cluster-admin`,
  `oidc:p4radi53-lab:k3s-lab-viewer` → `view` (in Git, through Argo CD).
- Risk: the API server trusts an issuer that runs inside the same cluster. With Dex down only the
  certificate kubeconfig works, so that kubeconfig stays as break-glass and must never be lost.
- Needs its own rollback plan (restore the previous k3s config, restart).

## 4. Break-glass runbook
Status: written with item 3 (`runbooks/break-glass.md`); extend it for Argo CD after item 1.
`docs/runbooks/break-glass.md`: what to use when Dex, GitHub or Bitwarden is down.
- Grafana: the `grafana-admin` user (password from `monitoring/grafana-admin`, copy with `pbcopy`).
- Argo CD: kubectl with the certificate kubeconfig (after item 1 disables the local admin).
- kubectl: the k3s admin kubeconfig over Tailscale.
- How to check Dex: pod logs, `kubectl -n dex get externalsecret`, GitHub org's OAuth app access.

## 5. Smaller items
- Transfer the OAuth app from the personal account to org `p4radi53-lab`, then check whether the
  client ID/secret changed (update Bitwarden if so).
- Dex metrics (port 5558) with a ServiceMonitor, plus an alert if Dex is down.
- Reloader (or a checksum annotation) so Dex and Grafana restart when their Secrets rotate.
