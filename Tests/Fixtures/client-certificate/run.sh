#!/bin/zsh
# Runs the client-certificate suite: throwaway authorities and certificates in a throwaway keychain, servers that ask for
# them (server.mjs), then the specs. The keychain search list is put back, and the keychain deleted, at the end.
#   DEW_APP=<Dew.app> Tests/Fixtures/client-certificate/run.sh ["<suite>/<name glob>"]
# The proxy's specs need a launch of their own: PROXY=1 … "client-certificate-proxy". NETLOG=1 writes Chromium's net log.
set -eu
spec=${1:-client-certificate}
app=${DEW_APP:?the app to test}
out=$PWD/artifacts; mkdir -p "$out"
export DEW_E2E_BACKGROUND=1
here=${0:A:h}
root=${CLIENT_CERTIFICATE_TMP:-${TMPDIR:-/tmp}}; mkdir -p "$root"
dir=$(mktemp -d "${root%/}/client-certificate.XXXXXX"); [[ -d $dir ]]
keychain=$dir/test.keychain-db; password=throwaway; ssl=/usr/bin/openssl
typeset -a before
before=("${(@f)$(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')}")
print -l "search list before:" $before | tee "$out/keychain.txt"
server=
cleanup() {
  [[ -n $server ]] && kill $server 2>/dev/null || true
  security list-keychains -d user -s $before || true
  security delete-keychain "$keychain" || true
  { print "search list after:"; security list-keychains -d user; } >> "$out/keychain.txt"
  cp "$dir/server.log" "$out/server.log" 2>/dev/null || true
  [[ $dir == */client-certificate.* ]] && rm -rf -- "$dir"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

authority() { $ssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/O=Acme/CN=$2" -keyout $dir/$1.key -out $dir/$1.crt 2>/dev/null; }
authority ca "Acme Employee CA"
authority other-ca "Somebody Else CA"
authority ca3 "Acme Corporation Contractors And Temporary Staff Issuing CA 2"
print "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=clientAuth" > $dir/client.ext
print "basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage=emailProtection" > $dir/mail.ext
print "subjectAltName=DNS:localhost,IP:127.0.0.1\nextendedKeyUsage=serverAuth" > $dir/server.ext
certificate() { # file, name, extensions, serial, days, authority
  $ssl req -newkey rsa:2048 -nodes -subj "/O=Acme/CN=$2" -keyout $dir/$1.key -out $dir/$1.csr 2>/dev/null
  $ssl x509 -req -in $dir/$1.csr -CA $dir/${6:-ca}.crt -CAkey $dir/${6:-ca}.key -set_serial $4 -days $5 -extfile $dir/$3.ext -out $dir/$1.crt 2>/dev/null
}
certificate server localhost server 10 30
certificate one "Alex Rivera" client 11 300
certificate two "Alex Rivera (Admin)" client 12 90
certificate three "Alex Rivera" client 13 200 ca3
certificate mail "Alex Rivera (Mail)" mail 14 250

security create-keychain -p $password "$keychain"
security set-keychain-settings "$keychain"
security unlock-keychain -p $password "$keychain"
for name in one two three mail; do
  $ssl pkcs12 -export -inkey $dir/$name.key -in $dir/$name.crt -name "$name" -passout pass:$password -out $dir/$name.p12
  security import $dir/$name.p12 -k "$keychain" -P $password -A >/dev/null
done
# The keys' partition list lets this build sign with them without macOS asking.
signed=$(codesign -dvvv "$app" 2>&1)
hash=$(print -r -- $signed | sed -n 's/^CDHash=//p'); team=$(print -r -- $signed | sed -n 's/^TeamIdentifier=//p')
security set-key-partition-list -S "apple-tool:,apple:,unsigned:,cdhash:$hash,teamid:$team" -s -k $password "$keychain" >/dev/null
security list-keychains -d user -s $before "$keychain"

port=$(( 20000 + RANDOM % 20000 ))
node $here/server.mjs $dir $port & server=$!
for i in {1..100}; do [[ -f $dir/ready ]] && break; sleep 0.1; done
[[ -f $dir/ready ]]
export DEW_E2E_APP_ENV="CLIENT_CERTIFICATE_PORT=$port CLIENT_CERTIFICATE_LOG=$dir/server.log${DEW_E2E_APP_ENV:+ $DEW_E2E_APP_ENV}"
typeset -a extra; extra=()
[[ ${PROXY:-0} == 1 ]] && extra+=(--extra "--proxy-server=https://localhost:$((port + 43))" --extra "--ignore-certificate-errors")
[[ ${NETLOG:-0} == 1 ]] && extra+=(--extra "--log-net-log=$out/netlog.json")
rc=0
scripts/run-e2e.sh "$spec" --app "$app" $extra || rc=$?
pgrep -lx SecurityAgent >> "$out/keychain.txt" || print "no SecurityAgent at the end" >> "$out/keychain.txt"
exit $rc
