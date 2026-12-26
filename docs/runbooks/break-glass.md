# Break-glass: getting in when SSO is down

Daily logins go through Dex → GitHub (decisions/sso.md). This page is for when Dex, Traefik,
GitHub or Bitwarden is broken. Everything here still needs the Mac on Tailscale.

## kubectl

| | Daily | Break-glass |
|---|---|---|
| File | `~/.kube/k3s-lab.yaml` | `~/.kube/k3s-lab-break-glass.yaml` |
| Login | kubelogin → Dex → GitHub (browser) | k3s admin client certificate |
| Rights | from GitHub team (`kubernetes/rbac/`) | `system:masters`: everything, RBAC can't limit or revoke it |
| Lifetime | ID token 1h; log in again after 24h idle or 7 days | the cert's end date (about 1 year), printed by `k3s.yml` |
| Needs | Dex, traefik-internal, GitHub | only the API server |

Both files are written by `ansible-playbook k3s.yml` (from `ansible/`). Neither is in Git.

### Use it

```sh
KUBECONFIG=~/.kube/k3s-lab-break-glass.yaml kubectl get nodes
```

Use it only to fix the problem (e.g. Dex below), not for everyday work.

### Refresh it

After a rebuild (new CA), or before the end date `k3s.yml` prints:

```sh
ansible-playbook k3s.yml --limit k3s_main --tags break-glass
```

k3s renews its own certificates on start when they're close to expiry; the copy on the Mac keeps
working until its own end date, so refreshing once a year is enough.

### Test it (monthly, and after each rebuild)

```sh
KUBECONFIG=~/.kube/k3s-lab-break-glass.yaml kubectl auth whoami   # system:admin, system:masters
openssl x509 -noout -enddate -in <(grep client-certificate-data ~/.kube/k3s-lab-break-glass.yaml \
  | awk '{print $2}' | base64 -d)
```

### If the break-glass file is lost

Over SSH as `ops` (Tailscale): `ansible-playbook k3s.yml --limit k3s_main --tags break-glass`
writes it again from `/etc/rancher/k3s/k3s.yaml` on main.

## Daily kubectl setup (kubelogin)

kubelogin v1.36.5 (int128/kubelogin), installed as the kubectl plugin `kubectl-oidc_login`:

```sh
cd "$(mktemp -d)"
curl -fsSLO https://github.com/int128/kubelogin/releases/download/v1.36.5/kubelogin_darwin_arm64.zip
echo "59cd4f301122eeee5804db81d0d85d312f5aee5bdd65cb7265f742103a3acad7  kubelogin_darwin_arm64.zip" | shasum -a 256 -c -
unzip kubelogin_darwin_arm64.zip kubelogin
install -m 0755 kubelogin ~/.local/bin/kubectl-oidc_login   # any directory on PATH
```

First `kubectl get nodes` opens the browser (Dex → GitHub). Tokens are cached in the macOS
keychain. To log out: `kubectl oidc-login clean`. Check who you are: `kubectl auth whoami` shows
`oidc:<email>` and groups `oidc:p4radi53-lab:k3s-lab-*`.

## Other apps

- **Grafana:** the `grafana-admin` user on the login form. Password:
  `kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d | pbcopy`
- **Argo CD:** kubectl (break-glass above) works for everything Argo CD does. Until the local admin
  is disabled, its password: `kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d | pbcopy`

## Is Dex the problem?

With the break-glass kubeconfig:

```sh
kubectl -n dex get pods,externalsecret
kubectl -n dex logs deploy/dex --tail=50
curl -sS https://dex.int.lab.p4radi53.com/.well-known/openid-configuration | head -c 200
```

- ExternalSecret not `SecretSynced`: Bitwarden or the machine account token (decisions/secrets.md).
- Login fails at GitHub with no groups: the org's third-party OAuth app access (decisions/sso.md).
- The API server rejects valid tokens: `journalctl -u k3s | grep -i -E 'oidc|jwt|authenticat'` on main.
- Turn OIDC off for kubectl: remove the `kube-apiserver-arg` line from `/etc/rancher/k3s/config.yaml`
  on main and `systemctl restart k3s` (or revert it in `ansible/k3s.yml` and re-run). The admin cert
  works the whole time.
