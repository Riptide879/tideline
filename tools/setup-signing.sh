#!/bin/bash
# Gives this Mac a code-signing identity for Tideline and names it in
# Config/Local.mk, once (`make setup` runs this). Running it again is safe: it
# checks what is there and fixes only what is missing.
#
# macOS keys the Screen Recording and Accessibility grants to an app's code
# signature. Signed with the same identity every build, Tideline keeps them;
# signed ad hoc, it loses them each time the binary changes.
#
# The identity is a self-signed certificate in your login keychain, trusted
# for code signing only. macOS asks for your password to trust it, and the
# keychain asks for it once more so that codesign may use the key without
# asking at every build.
#
#     tools/setup-signing.sh ["Identity Name"]
set -euo pipefail

cd "$(dirname "$0")/.."
NAME="${1:-Tideline Local Signing}"
LOCAL=Config/Local.mk
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

has_identity() { security find-identity -v -p codesigning | grep -qF "\"$1\""; }

# The partition list of the private key named $1 in the login keychain, such
# as "apple-tool:,apple:", or nothing if the key is not there. codesign may use
# a key without asking only when "apple:" is in it.
key_partitions() {
    security dump-keychain -a "$KEYCHAIN" 2>/dev/null | awk -v label="0x00000001 <blob>=\"$1\"" '
        /^keychain: /             { key = 0; mine = 0; partition = 0 }
        /^class: 0x00000010/      { key = 1 }
        key && index($0, label)   { mine = 1 }
        mine && /partition_id/    { partition = 1; next }
        partition && /description:/ { sub(/.*description: /, ""); print; exit }
    '
}

# `security import` puts the key in the "apple-tool:" partition only, so the
# first time each build runs codesign, macOS shows a dialog asking for your
# password and `make install` waits on it, looking stuck. Adding "apple:"
# here, once, means it never asks.
allow_codesign() {
    local partitions
    partitions=$(key_partitions "$1")
    if [[ -z $partitions ]]; then
        echo "note: the key for \"$1\" is not in your login keychain, so its access was left as it is."
        echo "      If macOS asks whether codesign may use it during a build, choose Always Allow."
        return 0
    fi
    case ",$partitions," in *,apple:,*) return 0 ;; esac

    echo "Letting codesign use the key for \"$1\" without asking at each build."
    echo "Enter your Mac login password when asked (the keychain's password):"
    if ! security set-key-partition-list -S "$partitions,apple:" -s -t private -l "$1" "$KEYCHAIN" >/dev/null; then
        echo "error: the keychain did not accept that. Run \`make setup\` again to retry." >&2
        exit 1
    fi
}

# Writes Config/Local.mk to sign with $1.
use_identity() {
    echo "SIGN_ID := $1" > "$LOCAL"
}

name=""

# Already set up: Local.mk names an identity this Mac has.
if [[ -f $LOCAL ]]; then
    current=$(sed -n 's/^SIGN_ID *:= *//p' "$LOCAL" | tail -1)
    if [[ -n $current && $current != "-" ]] && has_identity "$current"; then
        name=$current
        echo "Tideline is signed with \"$name\" ($LOCAL)."
    fi
fi

# One made earlier, by this script or for Glimpse, is reused.
if [[ -z $name ]]; then
    for existing in "$NAME" "Glimpse Local Signing"; do
        if has_identity "$existing"; then
            name=$existing
            use_identity "$name"
            echo "Found \"$name\" in your keychain; $LOCAL now signs with it."
            break
        fi
    done
fi

if [[ -z $name ]]; then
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

    # codesign is on the key's access list...
    security import "$work/identity.p12" -k "$KEYCHAIN" -P "$password" -T /usr/bin/codesign >/dev/null
    echo "Trusting \"$NAME\" for code signing: macOS asks for your password."
    security add-trusted-cert -p codeSign -k "$KEYCHAIN" "$work/cert.pem"

    if ! has_identity "$NAME"; then
        echo "error: \"$NAME\" is in your keychain but is not yet a valid signing identity." >&2
        echo "       In Keychain Access, open it and set Trust > Code Signing to Always Trust." >&2
        exit 1
    fi
    name=$NAME
    use_identity "$name"
    echo "Created \"$name\"; $LOCAL now signs with it."
fi

# ...and in its partition list, which an identity made by an older version of
# this script, or for Glimpse, may lack.
allow_codesign "$name"

echo "Signing is set up. Next: make install"
