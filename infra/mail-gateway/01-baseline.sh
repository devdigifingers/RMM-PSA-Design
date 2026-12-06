#!/usr/bin/env bash
# Mail gateway baseline (Part A). Safe to re-run.
# Target: Ubuntu 24.04 LTS (Contabo). Also ran on Ubuntu 26.04 (InterServer, abandoned).
# Run as root.

#   MAIL_FQDN   mail hostname for this box (default mx1.digitalfingers.co.za)
#   PUBLIC_IP   this server's public IPv4 (default: detected)
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

MAIL_FQDN="${MAIL_FQDN:-mx1.digitalfingers.co.za}"
SHORT="${MAIL_FQDN%%.*}"
PUBLIC_IP="${PUBLIC_IP:-$(ip -4 route get 1.1.1.1 | awk '{for(i=1;i<=NF;i++) if($i=="src") print $(i+1)}')}"

echo "== hostname ${MAIL_FQDN} (${PUBLIC_IP})"
hostnamectl set-hostname "${MAIL_FQDN}"
sed -i '/^127\.0\.1\.1 /d;/ # df-mail$/d' /etc/hosts
echo "${PUBLIC_IP} ${MAIL_FQDN} ${SHORT} # df-mail" >> /etc/hosts
echo "127.0.1.1 ${SHORT}" >> /etc/hosts

echo "== time zone"
timedatectl set-timezone Africa/Johannesburg

echo "== packages"
apt-get update -qq
apt-get -y -qq full-upgrade
apt-get -y -qq install ufw fail2ban unattended-upgrades chrony curl dnsutils swaks \
  ca-certificates gnupg jq htop logrotate

echo "== swap (2 GB file in addition to the 1 GB partition)"
if ! swapon --show=NAME --noheadings | grep -q '^/swapfile'; then
  fallocate -l 2G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
cat > /etc/sysctl.d/90-df-mail.conf <<'EOF'
vm.swappiness = 20
EOF
sysctl -q -p /etc/sysctl.d/90-df-mail.conf

echo "== unattended security updates"
cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
systemctl enable --now unattended-upgrades >/dev/null 2>&1 || true

echo "== chrony"
systemctl enable --now chrony >/dev/null 2>&1 || true

echo "== firewall (ufw)"
ufw --force reset >/dev/null
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw allow 22/tcp comment 'ssh' >/dev/null
ufw allow 25/tcp comment 'smtp inbound' >/dev/null
ufw allow 80/tcp comment 'certificate validation' >/dev/null
ufw --force enable >/dev/null
ufw status verbose | head -12

echo "== fail2ban"
cat > /etc/fail2ban/jail.d/df-mail.local <<'EOF'
[DEFAULT]
bantime  = 1h
findtime = 10m
maxretry = 5
backend  = systemd

[sshd]
enabled = true
EOF
systemctl enable --now fail2ban >/dev/null 2>&1
systemctl restart fail2ban

echo "== ssh hardening (key only)"
# keep one copy of each key
for f in /root/.ssh/authorized_keys; do
  [ -f "$f" ] && awk '!seen[$0]++' "$f" > "$f.tmp" && cat "$f.tmp" > "$f" && rm -f "$f.tmp"
done
cat > /etc/ssh/sshd_config.d/01-df-hardening.conf <<'EOF'
PermitRootLogin prohibit-password
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
MaxAuthTries 4
EOF
sshd -t
systemctl reload ssh

echo "== done"
hostnamectl --static
