#!/bin/bash
# Shared by build-app.sh and package-app.sh. Local signing is always explicit.
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --ad-hoc ) ]]; then
  printf 'Usage: %s [--ad-hoc]\n' "$0" >&2
  exit 2
fi
requirement='identifier "local.study.qilan"'
if [[ "${1:-}" == --ad-hoc ]]; then
  if [[ -n "${QILAN_CODE_SIGN_IDENTITY:-}" ]]; then
    printf '%s\n' 'Unset QILAN_CODE_SIGN_IDENTITY before requesting ad hoc signing.' >&2
    exit 1
  fi
  identity=-
  printf '%s\n' 'Local ad hoc build only. macOS may request permissions again.' >&2
  return 0
fi
identity_file="$PWD/.qilan-signing-identity"
if [[ ! -r "$identity_file" ]]; then
  printf '%s\n' 'No fixed signing identity is configured. Restore .qilan-signing-identity and its original Keychain certificate before building.' >&2
  exit 1
fi
identity=$(/usr/bin/tr -d '\r\n' < "$identity_file")
if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
  printf '%s\n' 'Expected a certificate SHA-1 fingerprint in .qilan-signing-identity.' >&2
  exit 1
fi
if [[ -n "${QILAN_CODE_SIGN_IDENTITY:-}" && "$QILAN_CODE_SIGN_IDENTITY" != "$identity" ]]; then
  printf '%s\n' 'QILAN_CODE_SIGN_IDENTITY conflicts with the fixed signing identity.' >&2
  exit 1
fi
requirement+=" and certificate leaf = H\"$identity\""
