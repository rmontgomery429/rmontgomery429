#!/bin/bash
#
# Route this Mac's local mail (cron failure notices, mostly) through Gmail's
# SMTP relay so it reaches a real inbox instead of /var/mail.
#
# Postfix here is local-delivery only. Without a relay, mail addressed to
# gmail.com is sent straight to Google's MX from a residential IP and gets
# rejected -- no reverse DNS, no SPF alignment. This configures an
# authenticated relay through smtp.gmail.com instead.
#
# Requires a Gmail App Password (needs 2-Step Verification enabled):
#   https://myaccount.google.com/apppasswords
# A normal account password will not authenticate -- Google dropped that in 2022.
#
# Safe to re-run; macOS updates occasionally reset /etc/postfix/main.cf.
#
#   sudo ./setup-gmail-relay.sh
#
set -euo pipefail

GMAIL_ADDRESS="rmontgomery429@gmail.com"
MAIN_CF="/etc/postfix/main.cf"
SASL_PASSWD="/etc/postfix/sasl_passwd"
SENDER_CANONICAL="/etc/postfix/sender_canonical"
MARKER_BEGIN="# BEGIN gmail relay (setup-gmail-relay.sh)"
MARKER_END="# END gmail relay (setup-gmail-relay.sh)"

if [ "$(id -u)" -ne 0 ]; then
  echo "Must run as root: sudo $0" >&2
  exit 1
fi

LOCAL_USER="${SUDO_USER:-}"
if [ -z "$LOCAL_USER" ] || [ "$LOCAL_USER" = "root" ]; then
  echo "Run via sudo from your normal account so the crontab update targets it." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# App password. Read straight from the terminal so it never lands in shell
# history or process arguments. Google displays it in groups of four; the
# spaces are presentation only and must be stripped before use.
# ---------------------------------------------------------------------------
printf 'Gmail app password for %s (input hidden): ' "$GMAIL_ADDRESS"
read -rs APP_PASSWORD
printf '\n'
APP_PASSWORD="${APP_PASSWORD// /}"

if [ -z "$APP_PASSWORD" ]; then
  echo "No password entered; aborting." >&2
  exit 1
fi
if [ ${#APP_PASSWORD} -ne 16 ]; then
  echo "Warning: app passwords are normally 16 characters, got ${#APP_PASSWORD}." >&2
  printf 'Continue anyway? [y/N] '
  read -r reply
  [ "$reply" = "y" ] || exit 1
fi

# ---------------------------------------------------------------------------
# Back up main.cf once per run, then replace any previously-added block so
# re-running does not accumulate duplicate settings.
# ---------------------------------------------------------------------------
BACKUP="${MAIN_CF}.backup-$(date +%Y%m%d-%H%M%S)"
cp "$MAIN_CF" "$BACKUP"
echo "Backed up $MAIN_CF -> $BACKUP"

if grep -qF "$MARKER_BEGIN" "$MAIN_CF"; then
  sed -i '' "/^${MARKER_BEGIN}$/,/^${MARKER_END}$/d" "$MAIN_CF"
  echo "Removed previous relay block."
fi

cat >> "$MAIN_CF" <<EOF
$MARKER_BEGIN
relayhost = [smtp.gmail.com]:587
smtp_sasl_auth_enable = yes
smtp_sasl_password_maps = hash:$SASL_PASSWD
smtp_sasl_security_options = noanonymous
# Gmail advertises XOAUTH2, PLAIN-CLIENTTOKEN and OAUTHBEARER alongside PLAIN
# and LOGIN, and macOS ships Cyrus plugins for all of them. Left alone, SASL
# picks an OAuth mechanism, has no token, and fails with "generic failure"
# without ever sending the password. Restrict it to the password mechanisms.
smtp_sasl_mechanism_filter = plain, login
smtp_tls_security_level = encrypt
smtp_tls_CAfile = /etc/ssl/cert.pem
# Gmail rejects mail whose sender is not the authenticated account. Local mail
# is from ryanmontgomery@MacBookPro.router971fd4.com, so rewrite it.
sender_canonical_maps = hash:$SENDER_CANONICAL
$MARKER_END
EOF
echo "Wrote relay settings to $MAIN_CF"

# ---------------------------------------------------------------------------
# Credentials and sender rewriting.
# ---------------------------------------------------------------------------
umask 077
printf '[smtp.gmail.com]:587 %s:%s\n' "$GMAIL_ADDRESS" "$APP_PASSWORD" > "$SASL_PASSWD"
chmod 600 "$SASL_PASSWD"
chown root:wheel "$SASL_PASSWD"
postmap "hash:$SASL_PASSWD"
chmod 600 "${SASL_PASSWD}.db"
unset APP_PASSWORD
echo "Wrote $SASL_PASSWD (0600) and its map."

umask 022
cat > "$SENDER_CANONICAL" <<EOF
$LOCAL_USER $GMAIL_ADDRESS
root $GMAIL_ADDRESS
EOF
postmap "hash:$SENDER_CANONICAL"
echo "Wrote $SENDER_CANONICAL and its map."

# ---------------------------------------------------------------------------
# Apply. Postfix on macOS is launchd on-demand, so it may not be running.
# ---------------------------------------------------------------------------
if postfix status >/dev/null 2>&1; then
  postfix reload
  echo "Reloaded postfix."
else
  postfix start
  echo "Started postfix."
fi

# ---------------------------------------------------------------------------
# Test send, as the local user so sender_canonical applies the same way it
# will for cron mail.
# ---------------------------------------------------------------------------
# Retry anything left over from an earlier failed attempt, so the queue check
# below reflects the current config rather than a stale message.
if [ -n "$(mailq 2>/dev/null | grep -v 'Mail queue is empty' || true)" ]; then
  echo "Retrying mail queued from an earlier attempt ..."
  postqueue -f || true
  sleep 5
fi

echo
echo "Sending test message to $GMAIL_ADDRESS ..."
printf 'Relay configured on %s at %s.\n\nIf you are reading this in Gmail, cron failure mail will reach you.\n' \
  "$(hostname)" "$(date)" \
  | sudo -u "$LOCAL_USER" mail -s "cleanup.rb relay test" "$GMAIL_ADDRESS"

sleep 5
if [ -n "$(mailq 2>/dev/null | grep -v 'Mail queue is empty' || true)" ]; then
  echo
  echo "Message is still queued -- delivery did not complete cleanly:"
  mailq
  echo
  echo "Check the reason with:"
  echo "  log show --last 5m --predicate 'process == \"smtp\"' --info | tail -40"
  echo
  echo "Crontab left unchanged. Re-run this script once the send succeeds."
  exit 1
fi

echo "Queue is empty -- Gmail accepted the message."

# ---------------------------------------------------------------------------
# Only now point cron at the external address.
# ---------------------------------------------------------------------------
CURRENT_CRON="$(sudo -u "$LOCAL_USER" crontab -l 2>/dev/null || true)"
if printf '%s\n' "$CURRENT_CRON" | grep -q '^MAILTO='; then
  UPDATED_CRON="$(printf '%s\n' "$CURRENT_CRON" | sed "s|^MAILTO=.*|MAILTO=$GMAIL_ADDRESS|")"
else
  UPDATED_CRON="$(printf 'MAILTO=%s\n%s\n' "$GMAIL_ADDRESS" "$CURRENT_CRON")"
fi
printf '%s\n' "$UPDATED_CRON" | sudo -u "$LOCAL_USER" crontab -
echo "Set MAILTO=$GMAIL_ADDRESS in ${LOCAL_USER}'s crontab:"
echo
sudo -u "$LOCAL_USER" crontab -l
echo
echo "Done. Check your inbox for the test message."
