#!/usr/bin/env bash
# Inbound filtering (before MX cutover). Wires SpamAssassin + OpenDMARC as Postfix
# milters so messages that arrive on port 25 for relay_domains pick up spam and DMARC
# headers, then continue to the authenticated upstream relay.
#
# Does not change DNS / MX. Safe to re-run. Run as root on mx1.
#
# Note: external reachability of port 25 is a provider concern (Interserver currently
# drops inbound TCP/25 before it hits this host). This script only configures the host.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

MAIL_FQDN="${MAIL_FQDN:-mx1.digitalfingers.co.za}"
DOMAIN="${DOMAIN:-digitalfingers.co.za}"

echo "== packages"
apt-get update -qq
apt-get -y -qq install spamass-milter opendmarc spamassassin spamd

echo "== spamassassin / spamd"
if ! grep -q 'Digital Fingers mail gateway' /etc/spamassassin/local.cf 2>/dev/null; then
  cat >> /etc/spamassassin/local.cf <<'EOF'

# Digital Fingers mail gateway (pilot): headers only
report_safe 0
required_score 5.0
rewrite_header Subject ***SPAM***
EOF
fi
systemctl enable --now spamd
systemctl restart spamd

echo "== spamass-milter"
# Package places the socket in the Postfix spool so smtpd can reach it.
# -m body updates; -r 15 reject only extreme scores (pilot prefers headers).
cat > /etc/default/spamass-milter <<'EOF'
OPTIONS="-u spamass-milter -m -r 15"
EOF
systemctl enable --now spamass-milter
systemctl restart spamass-milter
sleep 1
SPAM_SOCK=/var/spool/postfix/spamass/spamass.sock
[ -S "$SPAM_SOCK" ] || { echo "missing $SPAM_SOCK"; systemctl status spamass-milter --no-pager; exit 1; }

echo "== opendmarc"
install -d -o opendmarc -g opendmarc /run/opendmarc
# RejectFailures false: pilot records results; live DMARC is p=none.
cat > /etc/opendmarc.conf <<EOF
AuthservID ${MAIL_FQDN}
TrustedAuthservIDs ${MAIL_FQDN}
RejectFailures false
IgnoreAuthenticatedClients true
RequiredHeaders true
Socket local:/run/opendmarc/opendmarc.sock
UMask 007
UserID opendmarc
PidFile /run/opendmarc/opendmarc.pid
Syslog true
SyslogFacility mail
EOF
usermod -a -G opendmarc postfix || true
systemctl enable --now opendmarc
systemctl restart opendmarc
sleep 1
[ -S /run/opendmarc/opendmarc.sock ] || { echo "opendmarc socket missing"; exit 1; }
chmod 660 /run/opendmarc/opendmarc.sock
chown opendmarc:postfix /run/opendmarc/opendmarc.sock

echo "== postfix milters"
# Ubuntu 24.04 Postfix defaults smtp/inet to chroot=y, which breaks absolute
# milter paths. Force chroot off (same as Ubuntu 26) and use absolute sockets.
postconf -F "smtp/inet/chroot=n"
# Prefer sockets under /var/spool/postfix so both layouts work.
mkdir -p /var/spool/postfix/opendmarc
chown opendmarc:opendmarc /var/spool/postfix/opendmarc
if grep -q '^Socket ' /etc/opendmarc.conf; then
  sed -i 's|^Socket .*|Socket local:/var/spool/postfix/opendmarc/opendmarc.sock|' /etc/opendmarc.conf
else
  echo 'Socket local:/var/spool/postfix/opendmarc/opendmarc.sock' >> /etc/opendmarc.conf
fi
systemctl restart opendmarc
sleep 1
chmod 660 /var/spool/postfix/opendmarc/opendmarc.sock
chown opendmarc:postfix /var/spool/postfix/opendmarc/opendmarc.sock
postconf -e "milter_default_action = accept"
postconf -e "milter_protocol = 6"
postconf -e "smtpd_milters = unix:${SPAM_SOCK} unix:/var/spool/postfix/opendmarc/opendmarc.sock"
postconf -e "non_smtpd_milters ="
postfix check
systemctl restart postfix
sleep 2

echo "== status"
systemctl is-active postfix spamd spamass-milter opendmarc
postconf smtpd_milters milter_default_action
ss -tlnp | grep ':25 ' || true
echo "Host milters ready. Confirm inbound TCP/25 from the public internet separately."
echo "done"
