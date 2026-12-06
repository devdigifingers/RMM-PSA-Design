#!/usr/bin/env bash
# Pilot relay (Part B3 server side). Makes the gateway accept mail for
# digitalfingers.co.za (or a pilot subdomain via relay_domains) on port 25 and
# relay it to the current mail server over submission port 587 with SASL auth.
# Relay target: mail.digitalfingers.co.za:587 (not outbound :25).
#
# Credentials are read from /root/.relay-creds on the server (never in this repo):
#   [mail.digitalfingers.co.za]:587  relay@digitalfingers.co.za  <password>
# Create that file in the provider console, chmod 600, then run this script.
# Run as root.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

DOMAIN="${DOMAIN:-digitalfingers.co.za}"
# Comma-separated relay destinations (pilot subdomain + apex). Override with RELAY_DOMAINS=...
RELAY_DOMAINS="${RELAY_DOMAINS:-${DOMAIN}, pilot.${DOMAIN}}"
UPSTREAM="${UPSTREAM:-mail.digitalfingers.co.za}"
CREDS=/root/.relay-creds

[ -f "$CREDS" ] || { echo "Missing $CREDS — create it first (see header)."; exit 1; }
chmod 600 "$CREDS"

echo "== delivery over submission (587 + SASL)"
postconf -e "relayhost = [${UPSTREAM}]:587"
postconf -e "smtp_sasl_auth_enable = yes"
postconf -e "smtp_sasl_password_maps = hash:/etc/postfix/relay_sasl"
postconf -e "smtp_sasl_security_options = noanonymous"
postconf -e "smtp_tls_security_level = encrypt"
postconf -e "smtp_sasl_mechanism_filter = plain, login"
# $CREDS is:  [host]:587  user  password   (space-separated, 3 fields)
# Postfix smtp_sasl_password_maps needs the value in user:password form,
# otherwise the whole value is taken as the username with an empty password
# and every AUTH attempt fails with 535. Rebuild the map in the right form.
awk 'NF>=3 {print $1"  "$2":"$3}' "$CREDS" > /etc/postfix/relay_sasl
chown root:postfix /etc/postfix/relay_sasl
chmod 640 /etc/postfix/relay_sasl
postmap /etc/postfix/relay_sasl
chown root:postfix /etc/postfix/relay_sasl.db
chmod 640 /etc/postfix/relay_sasl.db
postconf -e "inet_interfaces = all"
postconf -e "relay_domains = ${RELAY_DOMAINS}"
postconf -e "defer_transports ="
postfix check
systemctl restart postfix
sleep 2
ss -tlnp | grep :25
echo "Gateway accepts mail for ${RELAY_DOMAINS} on port 25 and relays via ${UPSTREAM}:587."
echo "Do not change production MX until the pilot Gmail test passes."
