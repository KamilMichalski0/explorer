#!/bin/zsh
# One-time: a local code signing certificate "Explorer Local" in the login keychain.
# It keeps the permissions (Accessibility, Screen Recording) across rebuilds.
set -e
if security find-certificate -c "Explorer Local" >/dev/null 2>&1; then
  echo "Certificate already exists."; exit 0
fi
D=$(mktemp -d); trap 'rm -rf $D' EXIT
cat > $D/c.cnf <<'CNF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Explorer Local
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout $D/k.pem -out $D/c.pem -days 3650 -config $D/c.cnf 2>/dev/null
P=$(openssl rand -hex 12)
openssl pkcs12 -export -inkey $D/k.pem -in $D/c.pem -out $D/c.p12 -passout pass:$P -legacy 2>/dev/null \
  || openssl pkcs12 -export -inkey $D/k.pem -in $D/c.pem -out $D/c.p12 -passout pass:$P
security import $D/c.p12 -k ~/Library/Keychains/login.keychain-db -P $P -T /usr/bin/codesign
echo "Done: certificate Explorer Local created."
