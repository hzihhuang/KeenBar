#!/bin/bash
# One-time setup. Never rotate a configured identity during a build or reinstall.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
name='KeenBar Local Code Signing (local.study.qilan)'
identity_file="$PWD/.qilan-signing-identity"
identities=$(/usr/bin/security find-identity -p codesigning)
if [[ -e "$identity_file" ]]; then
  source scripts/signing.sh
  if ! /usr/bin/awk -v id="$identity" '$2==id {found=1} END{exit !found}' <<<"$identities"; then
    echo 'Configured key unavailable. Restore the original identity instead of generating a new one.' >&2
    exit 1
  fi
  echo 'Keeping the configured signing identity.'
  exit 0
fi
existing=$(/usr/bin/awk -v label="\"$name\"" 'index($0,label) {print $2}' <<<"$identities" | /usr/bin/sort -u)
if [[ -n "$existing" ]]; then
  [[ "$existing" =~ ^[0-9A-Fa-f]{40}$ ]] || { echo 'Multiple local signing identities. Select a fingerprint manually.' >&2; exit 1; }
  fingerprint=$existing
else
  keychain="$HOME/Library/Keychains/login.keychain-db"
  if /usr/bin/security find-certificate -c "$name" "$keychain" >/dev/null 2>&1; then
    echo 'The local certificate exists but its signing key is unavailable. Check the login keychain.' >&2
    exit 1
  fi
  work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/keenbar-signing.XXXXXXXX")
  trap '/bin/rm -f "$work/key.pem" "$work/cert.pem" "$work/local.p12" "$work/openssl.cnf"; /bin/rmdir "$work"' EXIT
  cat > "$work/openssl.cnf" <<EOF
[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = $name
[signing]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF
  export KB_TEMP_PASS="$(/usr/bin/openssl rand -hex 32)"
  /usr/bin/openssl req -new -x509 -config "$work/openssl.cnf" -newkey rsa:3072 -sha256 -days 3650 \
    -keyout "$work/key.pem" -passout env:KB_TEMP_PASS -out "$work/cert.pem"
  fingerprint=$(/usr/bin/openssl x509 -in "$work/cert.pem" -noout -sha1 -fingerprint | /usr/bin/cut -d= -f2 | /usr/bin/tr -d :)
  [[ "$fingerprint" =~ ^[0-9A-Fa-f]{40}$ ]]
  /usr/bin/openssl pkcs12 -export -name "$name" -in "$work/cert.pem" -inkey "$work/key.pem" \
    -passin env:KB_TEMP_PASS -passout env:KB_TEMP_PASS -out "$work/local.p12"
  /usr/bin/security import "$work/local.p12" -k "$keychain" -f pkcs12 -x -T /usr/bin/codesign -P "$KB_TEMP_PASS"
  unset KB_TEMP_PASS
fi
# Only the public fingerprint is pinned. No root or certificate trust settings are installed.
(set -o noclobber; printf '%s\n' "$fingerprint" > "$identity_file")
echo 'Pinned the local code signing certificate for KeenBar.'
