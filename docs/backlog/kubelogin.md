# kubectl login through Dex (kubelogin + API server OIDC)

Status: in PR, rollout pending · Added: 2026-12-26 · Item 3 of backlog/sso.md ·
Decisions: decisions/sso.md (2026-12-26, kubectl/token lifetimes/break-glass) · Runbook: runbooks/break-glass.md

One PR (owner's choice): the Dex client and token lifetimes, RBAC and the k3s config together. Until
`k3s.yml` runs, the new Dex client and bindings are unused, so merging is safe; Argo CD syncs them.

## In the PR

- `kubernetes/dex/values.yaml`: public client `kubelogin` (localhost:8000/18000) and `expiry`
  (ID 1h, refresh 24h idle / 168h absolute, for every client).
- `kubernetes/rbac/` + `kubernetes/argocd/rbac.yaml`: admin → `cluster-admin`, viewer → `view`.
- `ansible/k3s.yml`: `authentication-config.yaml`, `kube-apiserver-arg`, restart handler; the Mac gets
  `~/.kube/k3s-lab.yaml` (kubelogin) and `~/.kube/k3s-lab-break-glass.yaml` (admin cert).
- Docs: decision entries, `runbooks/break-glass.md`, gap #11 in `runbooks/rebuild.md`.

## Rollout (owner, after merge)

1. Argo CD synced: `kubectl get clusterrolebinding oidc-k3s-lab-admin oidc-k3s-lab-viewer`; the Dex
   pod restarted (config checksum); a Grafana login still works.
2. Keep the current admin kubeconfig until the end: `cp ~/.kube/k3s-lab.yaml ~/.kube/k3s-lab-old.yaml`.
3. Install kubelogin (runbooks/break-glass.md).
4. From `ansible/`: `ansible-playbook k3s.yml --limit k3s_main --check --diff`, then without
   `--check`. k3s restarts once (seconds without API; pods keep running). If the API server doesn't
   come back, no kubeconfig helps: ssh to main, `journalctl -u k3s -n 100` for the reason, remove the
   `kube-apiserver-arg` lines from `/etc/rancher/k3s/config.yaml`, `systemctl restart k3s`.
5. Tests:
   - `kubectl get nodes` → browser login; `kubectl auth whoami` → `oidc:<email>`, both prefixed groups;
     `kubectl auth can-i '*' '*'` → yes.
   - Viewer (a coworker or test account in `k3s-lab-viewer`): `get pods -A` works, `get secrets` refused.
   - Org member in neither team: Dex refuses the login.
   - Break-glass: `KUBECONFIG=~/.kube/k3s-lab-break-glass.yaml kubectl auth whoami` → `system:admin`.
   - Dex down (break-glass kubeconfig): pause Argo CD so selfHeal doesn't undo the test,
     `kubectl -n argocd scale statefulset argocd-application-controller --replicas=0`, then
     `kubectl -n dex scale deploy dex --replicas=0`; restart k3s on main; `/readyz` ok, break-glass
     works, OIDC fails. Then scale the controller back to 1: Argo CD brings Dex back.
6. Delete `~/.kube/k3s-lab-old.yaml`. Record the results (and "API server starts with Dex down")
   in decisions/sso.md.

## Follow-ups

- Encrypt the break-glass file (`age`, or the macOS keychain) and keep an offline backup; decide where
  the key lives.
- Alert or reminder 60 days before the admin cert's end date (2027-12-22 for the current one).
- Ansible/Terraform from CI over Tailscale with an approval gate (today: by hand from the Mac).
- Tailscale operator API proxy as a second, Dex-free way in.
