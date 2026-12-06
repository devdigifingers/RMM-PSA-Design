#!/usr/bin/env bash
# Mail stack (Part B2). Installs Postfix, OpenDMARC, OpenDKIM, SpamAssassin, ClamAV.
# Listens on loopback only until 03-pilot-relay opens inet_interfaces=all.
# Safe to re-run. Run as root on Ubuntu 24.04 (Contabo) after 01-baseline + DNS A for mx1.

set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

MAIL_FQDN="${MAIL_FQDN:-mx1.digitalfingers.co.za}"
DOMAIN="${DOMAIN:-digitalfingers.co.za}"
UPSTREAM_MX="${UPSTREAM_MX:-mail.digitalfingers.co.za}"

echo "== packages"
apt-get update -qq
apt-get -y -qq install postfix opendmarc opendkim spamassassin clamav-daemon clamav-freshclam \
  swaks ca-certificates certbot

echo "== postfix (loopback only for now)"
cp -a /etc/postfix/main.cf /etc/postfix/main.cf.df-backup
postconf -e "myhostname = ${MAIL_FQDN}"
postconf -e "myorigin = ${DOMAIN}"
postconf -e "mydestination = localhost.localdomain, localhost"
postconf -e "mydomain = ${DOMAIN}"
postconf -e "inet_interfaces = loopback-only"
postconf -e "mynetworks = 127.0.0.0/8 [::ffff:127.0.0.0]/104"
postconf -e "relay_domains ="
postconf -e "relayhost = "
postconf -e "smtpd_relay_restrictions = permit_mynetworks, reject_unauth_destination"
postconf -e "smtpd_banner = \$myhostname ESMTP"
postconf -e "message_size_limit = 26214400"
systemctl enable postfix
systemctl restart postfix
postfix check

echo "== opendmarc (filtering off until cutover)"
mkdir -p /run/opendmarc
systemctl stop opendmarc 2>/dev/null || true
# OpenDMARC stays installed but disabled until B3.

echo "== spamassassin"
systemctl enable --now spamd || true

echo "== clamav (signature download may take a while on this small box)"
systemctl stop clamav-freshclam 2>/dev/null || true
freshclam || true
systemctl enable --now clamav-daemon clamav-freshclam || true

echo "== Let's Encrypt (needs A record for mx1 + UFW 80)"
if [ ! -f "/etc/letsencrypt/live/${MAIL_FQDN}/fullchain.pem" ]; then
  certbot certonly --standalone -d "${MAIL_FQDN}" --non-interactive --agree-tos \
    --register-unsafely-without-email --preferred-challenges http
fi
postconf -e "smtpd_tls_cert_file = /etc/letsencrypt/live/${MAIL_FQDN}/fullchain.pem"
postconf -e "smtpd_tls_key_file = /etc/letsencrypt/live/${MAIL_FQDN}/privkey.pem"
postconf -e "smtpd_tls_security_level = may"
systemctl reload postfix

echo "== versions"
postconf mail_version
opendmarc -V 2>&1 | head -1 || true
spamassassin --version 2>&1 | head -1 || true
clamdscan --version 2>&1 | head -1 || true

echo "== listening ports (expect 25 on loopback only)"
ss -tlnp | grep -E ':(25|587|465)\b' || true
systemctl is-active postfix spamassassin clamav-daemon || true
echo "done"
