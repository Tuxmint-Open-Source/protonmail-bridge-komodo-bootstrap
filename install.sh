#!/usr/bin/env bash
set -euo pipefail

IMAGE="${IMAGE:-dancwilliams/protonmail-bridge:latest}"
STACK_DIR="${STACK_DIR:-$PWD}"
VOLUME_NAME="${VOLUME_NAME:-protonmail}"
SMTP_BIND="${SMTP_BIND:-1025:25/tcp}"
ENABLE_IMAP="${ENABLE_IMAP:-0}"
IMAP_BIND="${IMAP_BIND:-1143:143/tcp}"
RUN_INIT="${RUN_INIT:-1}"
FORCE_RESET="${FORCE_RESET:-0}"

cd "$STACK_DIR"
mkdir -p scripts

if [ ! -r /dev/tty ]; then
  echo "This installer needs /dev/tty for secure passphrase input and Proton login." >&2
  echo "Run it from a Komodo Server Terminal, not from a non-interactive job." >&2
  exit 2
fi

if [ -f .env ] && [ "$FORCE_RESET" != "1" ]; then
  echo ".env already exists. Keeping it. Set FORCE_RESET=1 to overwrite generated files." >&2
else
  printf 'KEYRING_PASSPHRASE: ' > /dev/tty
  stty -echo < /dev/tty
  IFS= read -r passphrase < /dev/tty
  stty echo < /dev/tty
  printf '\n' > /dev/tty
  if [ -z "$passphrase" ]; then
    echo "Passphrase must not be empty." >&2
    exit 2
  fi
  umask 077
  printf 'KEYRING_PASSPHRASE=%s\n' "$passphrase" > .env
  unset passphrase
fi

if [ -f compose.yaml ] && [ "$FORCE_RESET" != "1" ]; then
  echo "compose.yaml already exists. Keeping it. Set FORCE_RESET=1 to overwrite." >&2
else
  cat > compose.yaml <<YAML
services:
  protonmail-bridge:
    image: ${IMAGE}
    container_name: protonmail-bridge
    restart: unless-stopped
    volumes:
      - protonmail:/root
    ports:
      - "${SMTP_BIND}"
YAML
  if [ "$ENABLE_IMAP" = "1" ]; then
    cat >> compose.yaml <<YAML
      - "${IMAP_BIND}"
YAML
  fi
  cat >> compose.yaml <<'YAML'
    environment:
      - KEYRING_PASSPHRASE=${KEYRING_PASSPHRASE}

volumes:
  protonmail:
    name: ${VOLUME_NAME:-protonmail}
YAML
fi

cat > scripts/secure-init-with-keyring-passphrase.sh <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
: "${KEYRING_PASSPHRASE:?KEYRING_PASSPHRASE must be set}"
mkdir -p /root/.gnupg
chmod 700 /root/.gnupg
rm -f /root/.gnupg/S.gpg-agent*
if ! grep -q "allow-preset-passphrase" /root/.gnupg/gpg-agent.conf 2>/dev/null; then
  echo "allow-preset-passphrase" >> /root/.gnupg/gpg-agent.conf
fi
gpgconf --launch gpg-agent
gpg-connect-agent reloadagent /bye >/dev/null
if ! gpg --list-secret-keys pass-key >/dev/null 2>&1; then
  passphrase_config="$(printf 'Passphrase: %s\n' "$KEYRING_PASSPHRASE")"
  sed "s/^<PASSPHRASE_CONFIG>\$/${passphrase_config}/" < /protonmail/gpgparams \
    | gpg --batch --pinentry-mode loopback --generate-key
fi
if [ ! -d /root/.password-store ]; then
  pass init pass-key
fi
keygrip="$(gpg --list-keys --with-keygrip pass-key 2>/dev/null | awk '/Keygrip/ {print $3; exit}')"
if [ -n "$keygrip" ]; then
  /usr/lib/gnupg2/gpg-preset-passphrase -P "$KEYRING_PASSPHRASE" -c "$keygrip"
fi
pkill -f proton-bridge || true
exec /protonmail/proton-bridge --cli init
SCRIPT
chmod +x scripts/secure-init-with-keyring-passphrase.sh

cat > scripts/init.sh <<'SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
docker compose run --rm \
  --entrypoint bash \
  -v "$PWD/scripts/secure-init-with-keyring-passphrase.sh:/protonmail/secure-init-with-keyring-passphrase.sh:ro" \
  protonmail-bridge \
  /protonmail/secure-init-with-keyring-passphrase.sh
SCRIPT
chmod +x scripts/init.sh

echo "Wrote compose.yaml, .env, and scripts/init.sh in: $STACK_DIR"
echo
if [ "$RUN_INIT" = "1" ]; then
  echo "Starting secure Proton Bridge init. In the Bridge shell run: login, info, exit"
  echo
  exec ./scripts/init.sh < /dev/tty > /dev/tty
else
  echo "Next steps:"
  echo "  ./scripts/init.sh"
  echo "  docker compose up -d"
fi
