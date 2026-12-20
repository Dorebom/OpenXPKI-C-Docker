#!/usr/bin/env bash
set -euo pipefail
umask 077

kit=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
runtime="$kit/runtime"
issuer_subject='/O=SPK-GW-SEC/CN=SPK-GW-SEC Dev Docker ECDSA Issuing CA 01'
issuer_rfc2253='subject=CN=SPK-GW-SEC Dev Docker ECDSA Issuing CA 01,O=SPK-GW-SEC'

usage() {
    cat >&2 <<EOF
Usage:
  $0 root-init OFFLINE_DIR
  $0 root-sign OFFLINE_DIR ISSUER_CSR
  $0 issuer-csr ROOT_CERT EXPECTED_SHA256_FINGERPRINT
  $0 prepare-web SIGNED_ISSUER_CERT
EOF
    exit 2
}

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

fingerprint() {
    openssl x509 -in "$1" -noout -fingerprint -sha256
}

normalize_fingerprint() {
    local value=${1##*=}
    value=$(printf '%s' "$value" | tr -d '[:space:]:')
    printf '%s' "${value^^}"
}

require_p256() {
    LC_ALL=C openssl pkey -pubin -text_pub -noout |
        grep -E '^[[:space:]]*ASN1 OID: (prime256v1|secp256r1)$' >/dev/null \
        || fail "Expected an EC P-256 public key: $1"
}

require_ecdsa_certificate() {
    local cert=$1
    openssl x509 -in "$cert" -noout -pubkey | require_p256 "$cert"
    LC_ALL=C openssl x509 -in "$cert" -noout -text |
        grep -E '^[[:space:]]*Signature Algorithm: ecdsa-with-SHA256$' >/dev/null \
        || fail "Expected ecdsa-with-SHA256: $cert"
}

require_ecdsa_runtime() {
    grep -qxF 'SPK_PKI_PROFILE=ecdsa-p256-sha256' "$runtime/compose.env" 2>/dev/null \
        || fail 'Run prepare-compose.sh in a fresh copy of the ECDSA kit.'
}

root_init() {
    local target=$1
    [[ ! -e $target && ! -L $target ]] || fail "Root directory already exists: $target"
    stage=$(mktemp -d -- "$target.new.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
        -aes-256-cbc -out "$stage/root-ca.key"
    openssl req -new -x509 -config /dev/null -sha256 -days 3650 \
        -key "$stage/root-ca.key" -subj '/O=SPK-GW-SEC/CN=SPK-GW-SEC Dev ECDSA Root CA' \
        -addext 'basicConstraints=critical,CA:TRUE,pathlen:1' \
        -addext 'keyUsage=critical,keyCertSign,cRLSign' \
        -addext 'subjectKeyIdentifier=hash' -out "$stage/root-ca.crt"
    openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
        -CAfile "$stage/root-ca.crt" "$stage/root-ca.crt"
    require_ecdsa_certificate "$stage/root-ca.crt"
    openssl x509 -in "$stage/root-ca.crt" -noout -subject -issuer -serial -dates
    fingerprint "$stage/root-ca.crt" | tee "$stage/root-ca-fingerprint.txt"
    mv -T --no-clobber -- "$stage" "$target"
    test ! -e "$stage"
    trap - EXIT
    printf 'Public root certificate: %s/root-ca.crt\n' "$target"
}

root_sign() {
    local root_dir=$1 csr=$2
    local target="$root_dir/docker-issuing-ca.crt"
    [[ ! -e $target && ! -L $target ]] || fail "Issuing certificate already exists: $target"
    require_ecdsa_certificate "$root_dir/root-ca.crt"
    openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
        -CAfile "$root_dir/root-ca.crt" "$root_dir/root-ca.crt"
    openssl x509 -in "$root_dir/root-ca.crt" -checkend "$((825 * 24 * 60 * 60))" -noout \
        || fail 'The offline root must remain valid for the 825-day issuing CA lifetime.'
    openssl req -in "$csr" -noout -verify
    openssl req -in "$csr" -noout -pubkey | require_p256 "$csr"
    [[ $(openssl req -in "$csr" -noout -subject -nameopt RFC2253) == "$issuer_rfc2253" ]] \
        || fail 'The CSR subject does not match the development issuing CA.'
    stage=$(mktemp -d -- "$root_dir/.issuer.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    cat > "$stage/issuing-ca.ext" <<'EOF'
[issuing_ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
    openssl x509 -req -in "$csr" -CA "$root_dir/root-ca.crt" -CAkey "$root_dir/root-ca.key" \
        -set_serial "0x$(openssl rand -hex 16)" -days 825 -sha256 \
        -extfile "$stage/issuing-ca.ext" -extensions issuing_ca -out "$stage/issuing-ca.crt"
    openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
        -CAfile "$root_dir/root-ca.crt" "$stage/issuing-ca.crt"
    require_ecdsa_certificate "$stage/issuing-ca.crt"
    openssl x509 -in "$stage/issuing-ca.crt" -noout -issuer -serial -dates
    fingerprint "$stage/issuing-ca.crt"
    ln -- "$stage/issuing-ca.crt" "$target"
    printf 'Signed issuing certificate: %s\n' "$target"
}

issuer_csr() {
    local root_cert=$1 expected_fingerprint
    require_ecdsa_runtime
    expected_fingerprint=$(normalize_fingerprint "$2")
    [[ $expected_fingerprint =~ ^[0-9A-F]{64}$ ]] || fail 'Enter a SHA-256 certificate fingerprint.'
    [[ $(normalize_fingerprint "$(fingerprint "$root_cert")") == "$expected_fingerprint" ]] \
        || fail 'The root certificate fingerprint differs from the independently verified value.'
    require_ecdsa_certificate "$root_cert"
    openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
        -CAfile "$root_cert" "$root_cert"
    test -s "$runtime/input/issuing-key.pass" || fail 'Run prepare-compose.sh first.'
    [[ ! -e $runtime/issuer && ! -L $runtime/issuer ]] || fail 'Issuing CA preparation already exists.'

    stage=$(mktemp -d -- "$runtime/.csr.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
        -aes-256-cbc -pass "file:$runtime/input/issuing-key.pass" -out "$stage/issuing-ca.key"
    openssl req -new -sha256 -key "$stage/issuing-ca.key" -passin "file:$runtime/input/issuing-key.pass" \
        -subj "$issuer_subject" -out "$stage/issuing-ca.csr"
    openssl req -in "$stage/issuing-ca.csr" -noout -verify -subject
    install -m 0600 -- "$root_cert" "$stage/root-ca.crt"
    mv -T --no-clobber -- "$stage" "$runtime/issuer"
    test ! -e "$stage"
    trap - EXIT
    printf 'Send this CSR to the offline root CA operator: %s/issuer/issuing-ca.csr\n' "$runtime"
}

prepare_web() {
    local signed_cert=$1 root_cert="$runtime/issuer/root-ca.crt"
    require_ecdsa_runtime
    [[ ! -e $runtime/web && ! -L $runtime/web ]] || fail 'WebUI TLS materials already exist.'
    require_ecdsa_certificate "$root_cert"
    require_ecdsa_certificate "$signed_cert"
    openssl verify -x509_strict -no-CApath -no-CAstore -CAfile "$root_cert" "$signed_cert"
    cmp <(openssl x509 -in "$signed_cert" -noout -pubkey) \
        <(openssl pkey -in "$runtime/issuer/issuing-ca.key" -passin "file:$runtime/input/issuing-key.pass" -pubout)
    openssl x509 -in "$signed_cert" -checkend "$((90 * 24 * 60 * 60))" -noout \
        || fail 'The issuing CA must remain valid for the 90-day WebUI certificate lifetime.'

    stage=$(mktemp -d -- "$runtime/.web.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    mkdir -p "$stage/site/tls/"{endentity,chain,private}
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
        -out "$stage/site/tls/private/openxpki.pem"
    openssl req -new -sha256 -key "$stage/site/tls/private/openxpki.pem" \
        -subj '/CN=localhost' -out "$stage/pki-web.csr"
    cat > "$stage/pki-web.ext" <<'EOF'
[web_tls]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
subjectAltName = DNS:localhost,IP:127.0.0.1
EOF
    openssl x509 -req -in "$stage/pki-web.csr" -CA "$signed_cert" -CAkey "$runtime/issuer/issuing-ca.key" \
        -passin "file:$runtime/input/issuing-key.pass" -set_serial "0x$(openssl rand -hex 16)" \
        -days 90 -sha256 -extfile "$stage/pki-web.ext" -extensions web_tls -out "$stage/pki-web.crt"
    openssl verify -x509_strict -no-CApath -no-CAstore -CAfile "$root_cert" \
        -untrusted "$signed_cert" -purpose sslserver -verify_ip 127.0.0.1 "$stage/pki-web.crt"
    require_ecdsa_certificate "$stage/pki-web.crt"
    openssl x509 -in "$stage/pki-web.crt" -noout -serial -dates -fingerprint -sha256 \
        > "$stage/site/web-certificate-record.txt"
    cat "$stage/pki-web.crt" "$signed_cert" > "$stage/site/tls/endentity/openxpki.crt"
    install -m 0644 -- "$root_cert" "$stage/site/tls/chain/spk-dev-root.crt"
    openssl rehash "$stage/site/tls/chain"
    sed -E 's/^([[:space:]]*)SSLVerifyClient[[:space:]]+optional_no_ca/\1SSLVerifyClient none/' \
        "$runtime/upstream-config/contrib/apache2-openxpki-site.conf" > "$stage/site/apache.conf"
    grep -qE '^[[:space:]]*SSLVerifyClient none$' "$stage/site/apache.conf"
    install -m 0600 -- "$signed_cert" "$stage/site/issuing-ca.crt"
    mv -T --no-clobber -- "$stage/site" "$runtime/web"
    test ! -e "$stage/site"
    printf 'WebUI TLS materials prepared. Next: %s/scripts/compose.sh up\n' "$kit"
}

case ${1:-} in
    root-init)   [[ $# == 2 ]] || usage; root_init "$2" ;;
    root-sign)   [[ $# == 3 ]] || usage; root_sign "$2" "$3" ;;
    issuer-csr)  [[ $# == 3 ]] || usage; issuer_csr "$2" "$3" ;;
    prepare-web) [[ $# == 2 ]] || usage; prepare_web "$2" ;;
    *) usage ;;
esac
