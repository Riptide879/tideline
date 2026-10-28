#!/bin/bash
# Gives this Mac a code-signing identity for Tideline and names it in
# Config/Local.mk, once (`make setup` runs this).
#
# macOS keys the Screen Recording and Accessibility grants to an app's code
# signature. Signed with the same identity every build, Tideline keeps them;
# signed ad hoc, it loses them each time the binary changes.
#
# The identity is a self-signed certificate in your login keychain, trusted
# for code signing only. macOS asks for your password once, to trust it.
#
#     tools/setup-signing.sh ["Identity Name"]
set -euo pipefail

cd "$(dirname "$0")/.."
NAME="${1:-Tideline Local Signing}"
LOCAL=Config/Local.mk
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

has_identity() { security find-identity -v -p codesigning | grep -qF "\"$1\""; }

# Already set up: Local.mk names an identity this Mac has.
if [[ -f $LOCAL ]]; then
    current=$(sed -n 's/^SIGN_ID *:= *//p' "$LOCAL" | tail -1)
    if [[ -n $current && $current != "-" ]] && has_identity "$current"; then
        echo "Already set up: Tideline is signed with \"$current\" ($LOCAL)."
        exit 0
    fi
fi

# One made earlier, by this script or for Glimpse, is reused.
for existing in "$NAME" "Glimpse Local Signing"; do
    if has_identity "$existing"; then
        echo "SIGN_ID := $existing" > "$LOCAL"
        echo "Found \"$existing\" in your keychain; $LOCAL now signs with it."
        exit 0
    fi
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cat > "$work/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

# macOS's own LibreSSL, whose .p12 files `security import` can read (a
# Homebrew OpenSSL 3 earlier in PATH writes ones it cannot).
/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -config "$work/cert.cnf" -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
password=$(/usr/bin/openssl rand -hex 16)
/usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
    -name "$NAME" -out "$work/identity.p12" -passout "pass:$password"

# codesign may use the private key without asking each time.
security import "$work/identity.p12" -k "$KEYCHAIN" -P "$password" -T /usr/bin/codesign >/dev/null
echo "Trusting \"$NAME\" for code signing: macOS asks for your password."
security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$work/cert.pem"

if ! has_identity "$NAME"; then
    echo "error: \"$NAME\" is in your keychain but is not yet a valid signing identity." >&2
    echo "       In Keychain Access, open it and set Trust > Code Signing to Always Trust." >&2
    exit 1
fi
echo "SIGN_ID := $NAME" > "$LOCAL"
echo "Created \"$NAME\"; $LOCAL now signs with it. Next: make install"
