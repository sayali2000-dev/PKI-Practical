#!/usr/bin/env bash
set -euo pipefail
umask 077
read -rp 'Enter website domain (e.g. pkiaug26.com): ' DOMAIN
DOMAIN=${DOMAIN,,}
if [[ ! $DOMAIN =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]]; then
  echo 'Invalid domain'; exit 1
fi
if [[ $DOMAIN == www.* ]]; then BASE=${DOMAIN#www.}; else BASE=$DOMAIN; fi
DOMAIN=$BASE
WWW="www.$DOMAIN"
PKI="$HOME/pki"
SUBJ='/C=IN/ST=MH/L=PUNE/O=CDAC/OU=ACTS'
if [[ -e $PKI ]]; then
  echo "$PKI already exists. Move it to a backup before running this script."; exit 1
fi
sudo -v
sudo apt update
sudo apt install -y openssl apache2 tree curl
mkdir -p "$PKI"/{rootca,subca,web}/{certs,csr,private} "$PKI/export"
chmod 700 "$PKI"/{rootca,subca,web}/private

echo '[1/7] Root CA'
cd "$PKI/rootca"
openssl genrsa -traditional -out private/Rootca.key 2048
openssl req -new -key private/Rootca.key -out csr/Rootca.csr -subj "$SUBJ/CN=Rootca/emailAddress=tp@cdac.in"
cat > rootca_ext.cnf <<'CONF'
basicConstraints = critical, CA:TRUE
subjectKeyIdentifier = hash
authorityKeyIdentifier = none
keyUsage = critical, keyCertSign, cRLSign
nsCertType = sslCA, emailCA, objCA
nsComment = "xca certificate"
CONF
openssl x509 -req -in csr/Rootca.csr -signkey private/Rootca.key -out certs/Rootca.crt -days 3653 -sha256 -extfile rootca_ext.cnf

echo '[2/7] Subordinate CA'
cd "$PKI/subca"
openssl genrsa -traditional -out private/subca.key 2048
openssl req -new -key private/subca.key -out csr/subca.csr -subj "$SUBJ/CN=subca/emailAddress=tp@cdac.in"
cat > subca_ext.cnf <<'CONF'
basicConstraints = critical, CA:TRUE,pathlen:0
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
keyUsage = critical, keyCertSign, cRLSign
nsCertType = sslCA, emailCA, objCA
nsComment = "xca certificate"
CONF
openssl x509 -req -in csr/subca.csr -CA ../rootca/certs/Rootca.crt -CAkey ../rootca/private/Rootca.key -CAcreateserial -out certs/subca.crt -days 1826 -sha256 -extfile subca_ext.cnf
openssl verify -CAfile ../rootca/certs/Rootca.crt certs/subca.crt

echo '[3/7] Web certificate'
cd "$PKI/web"
openssl genrsa -traditional -out "private/$DOMAIN.key" 2048
openssl req -new -key "private/$DOMAIN.key" -out "csr/$DOMAIN.csr" -subj "$SUBJ/CN=$DOMAIN/emailAddress=tp@cdac.in"
cat > server_ext.cnf <<CONF
basicConstraints = critical, CA:FALSE
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid
keyUsage = critical, digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @alt_names
nsCertType = server
nsComment = "xca certificate"
[alt_names]
DNS.1 = $DOMAIN
DNS.2 = $WWW
CONF
openssl x509 -req -in "csr/$DOMAIN.csr" -CA ../subca/certs/subca.crt -CAkey ../subca/private/subca.key -CAcreateserial -out "certs/$DOMAIN.crt" -days 365 -sha256 -extfile server_ext.cnf
chmod 600 "$PKI/rootca/private/Rootca.key" "$PKI/subca/private/subca.key" "private/$DOMAIN.key"

echo '[4/7] Certificate chains and verification'
cat "certs/$DOMAIN.crt" ../subca/certs/subca.crt > certs/chain.crt
cat certs/chain.crt ../rootca/certs/Rootca.crt > certs/fullchain.crt
openssl verify -purpose sslserver -verify_hostname "$DOMAIN" -CAfile ../rootca/certs/Rootca.crt -untrusted ../subca/certs/subca.crt "certs/$DOMAIN.crt"

echo '[5/7] Apache HTTPS'
sudo install -m 644 certs/chain.crt "/etc/ssl/certs/$DOMAIN-chain.crt"
sudo install -m 600 "private/$DOMAIN.key" "/etc/ssl/private/$DOMAIN.key"
DOCROOT="/var/www/pki-$DOMAIN"
sudo mkdir -p "$DOCROOT"
printf '<html><body><h1>Welcome to %s</h1><p>PKI HTTPS Lab - CDAC ACTS</p></body></html>\n' "$DOMAIN" | sudo tee "$DOCROOT/index.html" >/dev/null
sudo tee "/etc/apache2/sites-available/$DOMAIN-ssl.conf" >/dev/null <<CONF
<VirtualHost *:443>
    ServerName $DOMAIN
    ServerAlias $WWW
    DocumentRoot $DOCROOT
    SSLEngine on
    SSLCertificateFile /etc/ssl/certs/$DOMAIN-chain.crt
    SSLCertificateKeyFile /etc/ssl/private/$DOMAIN.key
</VirtualHost>
CONF
sudo a2enmod ssl
sudo a2ensite "$DOMAIN-ssl.conf"
sudo apache2ctl configtest
sudo systemctl restart apache2

echo '[6/7] Local hostname resolution and HTTPS test'
# Replace only a previous entry created by this script for this domain.
sudo sed -i "\\|# pki-lab:$DOMAIN\$|d" /etc/hosts
printf '127.0.0.1 %s %s # pki-lab:%s\n' "$DOMAIN" "$WWW" "$DOMAIN" | sudo tee -a /etc/hosts >/dev/null
openssl s_client -connect 127.0.0.1:443 -servername "$DOMAIN" -CAfile "$PKI/rootca/certs/Rootca.crt" -verify_hostname "$DOMAIN" -verify_return_error </dev/null
curl --noproxy '*' --cacert "$PKI/rootca/certs/Rootca.crt" --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/"

echo '[7/7] Export public certificates'
cp "$PKI/rootca/certs/Rootca.crt" "$PKI/subca/certs/subca.crt" "certs/$DOMAIN.crt" certs/chain.crt certs/fullchain.crt "$PKI/export/"
tree "$PKI"
printf '\nImport %s/export/Rootca.crt into Firefox Authorities.\nOpen https://%s/\n' "$PKI" "$DOMAIN"
