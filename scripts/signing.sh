#!/bin/bash
# Shared by build-app.sh and package-app.sh. Local signing is always explicit.
if [[ $# -gt 1 || ( $# -eq 1 && "$1" != --ad-hoc ) ]]; then
  printf 'Usage: %s [--ad-hoc]\n' "$0" >&2
  exit 2
fi
requirement='identifier "local.study.qilan"'
identity_file="$PWD/.qilan-signing-identity"
if [[ "${1:-}" == --ad-hoc ]]; then
  if [[ -e "$identity_file" ]]; then
    printf '%s\n' 'KeenBar has a pinned signing identity. Omit --ad-hoc to keep the same macOS privacy identity.' >&2
    exit 1
  fi
  if [[ -n "${QILAN_CODE_SIGN_IDENTITY:-}" ]]; then
    printf '%s\n' 'Unset QILAN_CODE_SIGN_IDENTITY before requesting ad hoc signing.' >&2
    exit 1
  fi
  identity=-
  printf '%s\n' 'Local ad hoc build only. macOS may request permissions again.' >&2
  return 0
fi
if [[ ! -r "$identity_file" ]]; then
  printf '%s\n' 'No fixed identity configured. For initial local setup use scripts/setup-local-signing.sh. For an existing installation restore its original certificate and fingerprint.' >&2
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
