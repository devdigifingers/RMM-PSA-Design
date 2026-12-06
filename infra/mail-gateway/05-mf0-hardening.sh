#!/usr/bin/env bash
# MF0 hardening: SPF (policyd) + OpenDKIM verify-only before OpenDMARC,
# ClamAV milter in the path, reject unknown recipients at RCPT, keep open-relay closed.
# Run as root after 01–04. Does not change DNS / production MX.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

MAIL_FQDN="${MAIL_FQDN:-mx1.digitalfingers.co.za}"
DOMAIN="${DOMAIN:-digitalfingers.co.za}"

echo "== packages"
apt-get update -qq
apt-get -y -qq install postfix-policyd-spf-python opendkim opendkim-tools \
  clamav-milter clamav-daemon spamass-milter opendmarc

echo "== SPF policy (Authentication-Results)"
install -d /etc/postfix-policyd-spf-python
cat > /etc/postfix-policyd-spf-python/policyd-spf.conf <<EOF
# Digital Fingers mail gateway — emit Auth-Results for OpenDMARC
debugLevel = 1
TestOnly = 0
HELO_reject = Fail
Mail_From_reject = Fail
PermError_reject = False
TempError_Defer = False
skip_addresses = 127.0.0.0/8,::ffff:127.0.0.0/104,::1
Header_Type = AR
Authserv_Id = ${MAIL_FQDN}
EOF
# master.cf policyd-spf service (idempotent)
if ! grep -q '^policyd-spf' /etc/postfix/master.cf; then
  cat >> /etc/postfix/master.cf <<'EOF'

# SPF policy (MF0)
policyd-spf  unix  -       n       n       -       0       spawn
  user=policyd-spf argv=/usr/bin/policyd-spf
EOF
fi

echo "== OpenDKIM verify-only"
install -d -o opendkim -g opendkim /var/spool/postfix/opendkim
cat > /etc/opendkim.conf <<EOF
Syslog                  yes
SyslogSuccess           yes
LogWhy                  yes
Mode                    v
Canonicalization        relaxed/simple
SignatureAlgorithm      rsa-sha256
AuthservID              ${MAIL_FQDN}
UserID                  opendkim
Socket                  local:/var/spool/postfix/opendkim/opendkim.sock
PidFile                 /run/opendkim/opendkim.pid
UMask                   007
On-Default              accept
On-BadSignature         accept
On-DNSError             accept
On-KeyNotFound          accept
On-NoSignature          accept
On-InternalError        accept
EOF
usermod -a -G opendkim postfix || true
systemctl enable --now opendkim
systemctl restart opendkim
sleep 1
chmod 660 /var/spool/postfix/opendkim/opendkim.sock
chown opendkim:postfix /var/spool/postfix/opendkim/opendkim.sock

echo "== OpenDMARC (trust AuthservID from SPF + DKIM)"
install -d -o opendmarc -g opendmarc /var/spool/postfix/opendmarc
cat > /etc/opendmarc.conf <<EOF
AuthservID ${MAIL_FQDN}
TrustedAuthservIDs ${MAIL_FQDN}
RejectFailures false
IgnoreAuthenticatedClients true
RequiredHeaders true
Socket local:/var/spool/postfix/opendmarc/opendmarc.sock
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
chmod 660 /var/spool/postfix/opendmarc/opendmarc.sock
chown opendmarc:postfix /var/spool/postfix/opendmarc/opendmarc.sock

echo "== ClamAV milter"
install -d -o clamav -g clamav /var/spool/postfix/clamav
# Debian/Ubuntu clamav-milter default often uses /var/run/clamav/…
cat > /etc/clamav/clamav-milter.conf <<EOF
MilterSocket /var/spool/postfix/clamav/clamav-milter.sock
FixStaleSocket true
User clamav
AllowSupplementaryGroups true
ReadTimeout 120
Foreground false
PidFile /run/clamav/clamav-milter.pid
ClamdSocket unix:/var/run/clamav/clamd.ctl
OnClean Accept
OnInfected Reject
OnFail Accept
AddHeader Replace
LogSyslog true
LogFacility LOG_MAIL
LogVerbose false
LogInfected Basic
TemporaryDirectory /tmp
EOF
usermod -a -G clamav postfix || true
systemctl enable --now clamav-daemon clamav-milter
systemctl restart clamav-daemon clamav-milter
sleep 2
# Ensure socket group-accessible to postfix
if [ -S /var/spool/postfix/clamav/clamav-milter.sock ]; then
  chmod 660 /var/spool/postfix/clamav/clamav-milter.sock
  chown clamav:postfix /var/spool/postfix/clamav/clamav-milter.sock
elif [ -S /var/run/clamav/clamav-milter.ctl ]; then
  # Fall back to package socket path and point postfix there
  CLAM_SOCK=/var/run/clamav/clamav-milter.ctl
  chmod 660 "$CLAM_SOCK" || true
  chgrp postfix "$CLAM_SOCK" || true
fi
CLAM_SOCK="${CLAM_SOCK:-/var/spool/postfix/clamav/clamav-milter.sock}"
[ -S "$CLAM_SOCK" ] || { echo "clamav-milter socket missing"; systemctl status clamav-milter --no-pager; exit 1; }

echo "== spamass-milter"
cat > /etc/default/spamass-milter <<'EOF'
OPTIONS="-u spamass-milter -m -r 15"
EOF
systemctl enable --now spamass-milter spamd
systemctl restart spamass-milter
SPAM_SOCK=/var/spool/postfix/spamass/spamass.sock
[ -S "$SPAM_SOCK" ] || { echo "missing $SPAM_SOCK"; exit 1; }

echo "== Postfix: restrictions + milter order"
postconf -F "smtp/inet/chroot=n"
# Known recipients only (upstream may be catch-all; reject unknowns at RCPT — no bounce).
RELAY_RECIPIENTS="${RELAY_RECIPIENTS:-clam@pilot.${DOMAIN} dmarc@${DOMAIN}}"
: > /etc/postfix/relay_recipients
for addr in ${RELAY_RECIPIENTS}; do
  echo "${addr} OK" >> /etc/postfix/relay_recipients
done
postmap /etc/postfix/relay_recipients
postconf -e "relay_recipient_maps = hash:/etc/postfix/relay_recipients"
# SPF at RCPT; refuse foreign domains (not an open relay).
postconf -e "smtpd_delay_reject = yes"
postconf -e "smtpd_relay_restrictions = permit_mynetworks, reject_unauth_destination"
postconf -e "smtpd_recipient_restrictions = permit_mynetworks, reject_unauth_destination, check_policy_service unix:private/policyd-spf"
postconf -e "soft_bounce = no"
# Milter order: DKIM → ClamAV → SpamAssassin → OpenDMARC
postconf -e "milter_default_action = accept"
postconf -e "milter_protocol = 6"
postconf -e "smtpd_milters = unix:/var/spool/postfix/opendkim/opendkim.sock unix:${CLAM_SOCK} unix:${SPAM_SOCK} unix:/var/spool/postfix/opendmarc/opendmarc.sock"
postconf -e "non_smtpd_milters ="
postconf -e "smtp_sasl_auth_enable = yes"

postfix check
systemctl restart postfix
sleep 2

echo "== status"
systemctl is-active postfix opendkim opendmarc spamass-milter spamd clamav-daemon clamav-milter
postconf smtpd_milters smtpd_recipient_restrictions
ss -tlnp | grep ':25 ' || true
echo "MF0 hardening applied."
echo "done"
