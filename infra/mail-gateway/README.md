# Mail gateway (`mx1`)

Inbound filter + authenticated relay for the Digital Fingers mail / DMARC module.

**Status (6 Dec 2026):** InterServer VPS `162.35.96.37` cancelled / abandoned — they drop inbound TCP/25 at the edge and restrict SMTP until the account is a month old. Rebuild on **Contabo** (inbound and outbound 25 confirmed open; PTR is self-service). Do not change the MX for `digitalfingers.co.za` or touch Kanprinters without Shafiek’s OK. Pilot proof uses a **test subdomain** (e.g. `pilot.digitalfingers.co.za`) with its MX at `mx1`.

Target OS for Contabo: **Ubuntu 24.04 LTS** (scripts also ran on Ubuntu 26.04 on InterServer; prefer 24.04 going forward). Suggested size: 2+ vCPU, 4–6 GB RAM, EU region.

## Run order

On a fresh Contabo Ubuntu 24.04 box, as root:

1. **`01-baseline.sh`** — hostname, timezone, updates, swap, UFW (22/25/80), fail2ban, SSH key-only, chrony.
2. **DNS / PTR (manual)** — Shafiek sets `mx1.digitalfingers.co.za` A → Contabo IP and the Contabo-panel PTR to `mx1.digitalfingers.co.za`. Confirm forward and reverse match before continuing.
3. **`02-mailstack.sh`** — Postfix, OpenDMARC, OpenDKIM, SpamAssassin/`spamd`, ClamAV, Let’s Encrypt for `mx1…` (needs A record + port 80).
4. **Secrets (manual)** — create `/root/.relay-creds` (see below). Never commit this file.
5. **`03-pilot-relay.sh`** — accept mail for the pilot domain(s) on port 25; relay via authenticated submission to the current mail host.
6. **`04-inbound-filter.sh`** — SpamAssassin milter + OpenDMARC milter (baseline spam + DMARC headers).
7. **`05-mf0-hardening.sh`** — SPF (`postfix-policyd-spf-python` → Authentication-Results), OpenDKIM **verify-only**, ClamAV milter, milter order DKIM→ClamAV→SpamAssassin→OpenDMARC, `relay_recipient_maps` (unknown RCPT rejected at SMTP, no bounce).

Then prove inbound from outside with a **test subdomain** MX at `mx1`, a real Gmail message showing `Authentication-Results` with `spf=pass`, `dkim=pass`, `dmarc=pass`, plus EICAR reject / GTUBE spam / open-relay refuse — before any production MX change.

**Recipient allow-list:** edit `/etc/postfix/relay_recipients` (or set `RELAY_RECIPIENTS` when running `05`) and `postmap` — required because the upstream host may be catch-all (so SMTP address-verify alone cannot reject unknowns).

## Secrets (not in this repo)

| Secret | Where to put it | Format / notes |
|--------|-----------------|----------------|
| Upstream relay mailbox password | `/root/.relay-creds` (`chmod 600`) | One line, space-separated: `[mail.digitalfingers.co.za]:587  relay@digitalfingers.co.za  <password>` |
| Postfix SASL map | Built by `03-pilot-relay.sh` from the file above | Script converts to `user:password` in `/etc/postfix/relay_sasl` — **required** form for Postfix |
| Let’s Encrypt private key | `/etc/letsencrypt/live/mx1.digitalfingers.co.za/` | Issued by `certbot` in `02-mailstack.sh`; not stored in git |
| SSH authorized keys | `/root/.ssh/authorized_keys` | Install your key before disabling password login |

Do **not** commit: `/root/.relay-creds`, `/etc/postfix/relay_sasl`, `*.db`, Let’s Encrypt material, or any mailbox password.

## Authenticated relay (important)

The gateway does **not** deliver outbound on port 25 to the internet for customer mail in the pilot design. It relays to:

- **Host:** `mail.digitalfingers.co.za` (current upstream: `192.64.80.67`)
- **Port:** **587** (submission + STARTTLS + SASL)
- **User:** `relay@digitalfingers.co.za`

So Contabo must allow **outbound TCP/587** to that upstream (and inbound **TCP/25** from the internet for receiving). Outbound 25 is still useful later (direct SMTP / diagnostics) and Contabo has confirmed it is open; the **working pilot path is 587 to `mail.digitalfingers.co.za`**.

## Config snapshots

Under `config/` — copies of what was live on the InterServer box (sanitized; no passwords). Scripts are the source of truth; snapshots are reference for Contabo rebuild / diffs.

| Path | Purpose |
|------|---------|
| `config/postfix/main.cf` | Postfix main (relay + milters) |
| `config/postfix/master.cf` | Uncommented active services |
| `config/opendmarc/opendmarc.conf` | OpenDMARC milter |
| `config/spamass-milter/spamass-milter` | `/etc/default/spamass-milter` |
| `config/spamassassin/local.cf` | SA local overrides (headers-only pilot) |
| `config/fail2ban/df-mail.local` | SSH jail |
| `config/ufw/rules.txt` | Expected UFW rules |
| `config/ssh/01-df-hardening.conf` | Key-only SSH |
| `config/sysctl/90-df-mail.conf` | Swappiness |

## Leftovers on InterServer (safe to cancel)

The box was a wiped old Tactical RMM VPS. Nothing else needed for the platform:

- No Tactical packages or `/opt/tactical*`
- Empty `/opt`, empty `/home`
- Only gateway artifacts: scripts under `/root`, `/root/.relay-creds`, Let’s Encrypt for `mx1`, Postfix/milter stack, ClamAV, OpenDKIM package (enabled unit but not configured for signing yet)

Cancel the InterServer VPS after this tree is committed.
