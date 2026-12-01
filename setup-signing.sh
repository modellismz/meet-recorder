#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
IDENTITY_NAME='Meet Recorder Local Signing'
mkdir -p signing
if [[ -s signing/identity.sha1 ]]; then
    print 'Signing identity is already configured. It will not be replaced.'
    exit 0
fi
if security find-certificate -c "$IDENTITY_NAME" -p > signing/certificate.pem 2>/dev/null; then
    openssl x509 -in signing/certificate.pem -noout -fingerprint -sha1 | sed 's/.*=//;s/://g' > signing/identity.sha1
    print 'Recovered the existing certificate fingerprint; no new identity was created.'
    exit 0
fi
WORK_DIR="$(mktemp -d)"
chmod 700 "$WORK_DIR"
trap 'rm -rf -- "$WORK_DIR"' EXIT
cat > "$WORK_DIR/cert.cnf" <<'CONF'
[req]
distinguished_name = subject
x509_extensions = extensions
prompt = no
[subject]
CN = Meet Recorder Local Signing
[extensions]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
CONF
openssl req -new -newkey rsa:3072 -nodes -x509 -days 7300 -config "$WORK_DIR/cert.cnf" -keyout "$WORK_DIR/key.pem" -out "$WORK_DIR/cert.pem" 2>/dev/null
openssl rand -hex 24 > "$WORK_DIR/password"
openssl pkcs12 -export -legacy -inkey "$WORK_DIR/key.pem" -in "$WORK_DIR/cert.pem" -name "$IDENTITY_NAME" -passout "file:$WORK_DIR/password" -out "$WORK_DIR/identity.p12"
# The temporary unencrypted key exists only in this private directory, then is removed.
# The permanent key is protected by the login Keychain and restricted to codesign.
security import "$WORK_DIR/identity.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$(<"$WORK_DIR/password")" -T /usr/bin/codesign
cp "$WORK_DIR/cert.pem" signing/certificate.pem
openssl x509 -in signing/certificate.pem -noout -fingerprint -sha1 | sed 's/.*=//;s/://g' > signing/identity.sha1
print 'Persistent identity imported into the login Keychain. Only the public certificate is saved in the project.'
