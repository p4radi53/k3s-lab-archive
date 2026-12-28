#!/usr/bin/env bash
# Builds a k3s worker. Cloud-init runs it on Cluster Autoscaler nodes; ansible/k3s.yml runs it on
# worker-1. Both fill in the agent token placeholder below; nothing else differs.
set -euo pipefail

K3S_VERSION=v1.37.4+k3s1
K3S_SERVER=https://10.0.1.10:6443
K3S_TOKEN='@@K3S_AGENT_TOKEN@@'
PRIVATE_IFACE=enp7s0
ADMIN_USER=ops

log() { echo "== $* =="; }

log "private network"
private_ip=""
for _ in $(seq 60); do
  private_ip=$(ip -4 -o addr show dev "$PRIVATE_IFACE" 2>/dev/null \
    | awk '{split($4, a, "/")} a[1] ~ /^10\.0\.1\./ {print a[1]; exit}' || true)
  [ -n "$private_ip" ] && break
  sleep 5
done
if [ -z "$private_ip" ]; then
  echo "no 10.0.1.x address on $PRIVATE_IFACE after 5 minutes: not joining" >&2
  exit 1
fi

log "admin user"
id "$ADMIN_USER" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash --groups sudo "$ADMIN_USER"
install -d -m 700 -o "$ADMIN_USER" -g "$ADMIN_USER" "/home/$ADMIN_USER/.ssh"
if [ -s /root/.ssh/authorized_keys ]; then
  install -m 600 -o "$ADMIN_USER" -g "$ADMIN_USER" /root/.ssh/authorized_keys "/home/$ADMIN_USER/.ssh/authorized_keys"
fi
echo "$ADMIN_USER ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/90-$ADMIN_USER"
chmod 440 "/etc/sudoers.d/90-$ADMIN_USER"
visudo -cf "/etc/sudoers.d/90-$ADMIN_USER"

log "sshd"
cat > /etc/ssh/sshd_config.d/10-hardening.conf <<EOF
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowUsers $ADMIN_USER
EOF
sshd -t
systemctl restart ssh

log "updates without reboots"
cat > /etc/apt/apt.conf.d/52unattended-upgrades-local <<'EOF'
Unattended-Upgrade::Automatic-Reboot "false";
EOF

log "k3s agent $K3S_VERSION"
node_labels='[]'
node_taints='[]'
case "$(hostname)" in
  k3s-lab-minecraft-*)   # the pool name in kubernetes/cluster-autoscaler/values.yaml
    node_labels='["workload=minecraft"]'
    node_taints='["workload=minecraft:NoSchedule"]'
    ;;
esac
install -d -m 755 /etc/rancher/k3s
install -m 600 /dev/null /etc/rancher/k3s/config.yaml
cat > /etc/rancher/k3s/config.yaml <<EOF
server: $K3S_SERVER
token: "$K3S_TOKEN"
node-ip: $private_ip
flannel-iface: $PRIVATE_IFACE
node-label: $node_labels
node-taint: $node_taints
kubelet-arg:
  - cloud-provider=external
EOF

curl -sfL --retry 5 -o /usr/local/bin/k3s-install.sh \
  "https://raw.githubusercontent.com/k3s-io/k3s/${K3S_VERSION/+/%2B}/install.sh"
chmod 755 /usr/local/bin/k3s-install.sh
# The agent reports "started" only after the CCM removes the uninitialized taint: don't wait for it.
INSTALL_K3S_VERSION="$K3S_VERSION" INSTALL_K3S_SKIP_START=true /usr/local/bin/k3s-install.sh agent
systemctl enable k3s-agent
systemctl start --no-block k3s-agent

log "remove local copies of the user-data"
rm -f /var/lib/cloud/instance/user-data.txt /var/lib/cloud/instance/user-data.txt.i \
  /var/lib/cloud/instance/scripts/part-001
