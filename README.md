# k3s-lab

A two-node k3s cluster on Hetzner Cloud (Terraform → Ansible → Argo CD), built to learn DevOps
hands-on. Everything is rebuilt from this repo plus a few secrets in `~/.env`.

```
                         internet
                            │ 80/443 only (Hetzner firewall)
                            ▼
 ┌──────────── Hetzner fsn1, private network 10.0.1.0/24 ────────────┐
 │  k3s-lab-main (CX23)                  k3s-lab-worker-1 (CX23)     │
 │  k3s server · Traefik (hostPort)      monitoring · Loki · operator│
 │  Argo CD · cert-manager · CCM/CSI     demo app · traefik-internal │
 │                                       external-secrets            │
 └───────────────▲───────────────────────────────▲──────────────────┘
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
- `~/.kube/k3s-lab-break-glass.yaml`: see below.

## Break-glass

When Dex, GitHub or Bitwarden is down (still needs Tailscale):

- **kubectl:** `KUBECONFIG=~/.kube/k3s-lab-break-glass.yaml kubectl ...` (k3s admin cert,
  `system:masters`, about a year). Refresh after a rebuild or before it expires:
  `ansible-playbook k3s.yml --limit k3s_main --tags break-glass`.
- **Grafana:** user `grafana-admin`, password from the `monitoring/grafana-admin` Secret.
- **Argo CD:** kubectl does everything; until the local admin is disabled, its password is in
  `argocd/argocd-initial-admin-secret`.
- **Turn off OIDC for kubectl:** remove the `kube-apiserver-arg` line from
  `/etc/rancher/k3s/config.yaml` on main and `systemctl restart k3s`.

## Rebuild

Not run yet. Terraform runs only from `/Users/p4radi53/repos/k8s` (state lives there).

1. `kubectl get pvc -A`: CSI volumes survive `terraform destroy` unless their PVCs are deleted first.
2. `terraform plan -destroy`, then `terraform destroy`.
3. Tailscale admin console: remove the `k3s-lab-main`, `k3s-lab-operator` and `k3s-lab-ingress-int`
   devices; create a new one-off auth key tagged `tag:k3s`.
4. `terraform apply`; then point the `*.lab` Cloudflare record at main's new IP.
5. `ssh-keygen -R k3s-lab-main; ssh-keygen -R 10.0.1.20`.
6. From `ansible/`: `harden.yml -e ansible_user=root`, `preflight.yml`, `k3s.yml`, `bootstrap.yml`.
   If preflight finds no private IP, `terraform apply -replace='hcloud_server.node["<name>"]'`.
7. Point `*.int.lab` at traefik-internal's new tailnet IP
   (`kubectl -n traefik-internal get svc traefik-internal -o jsonpath='{.status.loadBalancer.ingress[0].ip}'`).
   Use the break-glass kubeconfig until Dex is up.
