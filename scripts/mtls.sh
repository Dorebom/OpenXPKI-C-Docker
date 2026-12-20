#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
    cat >&2 <<EOF
Usage:
  $0 gw-csr DIR GW_DNS_NAME
  $0 device-csr DIR DEVICE_SERIAL
  $0 gw-serve DIR GW_DNS_NAME GW_IPV4 [PORT]
  $0 device-test DIR GW_DNS_NAME GW_IPV4 [PORT]
EOF
    exit 2
}

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

check_name() {
    local label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    [[ $1 =~ ^($label\.)+$label$ && ${#1} -le 253 ]] ||
        fail 'Supply a fully qualified DNS name with valid DNS labels.'
}

check_address() {
    local octet value
    [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ && $1 != 0.0.0.0 ]] ||
        fail 'Supply a specific IPv4 address on the test network.'
    IFS=. read -r -a octet <<< "$1"
    for value in "${octet[@]}"; do
        (( 10#$value <= 255 )) || fail 'Invalid IPv4 address.'
    done
    [[ $2 =~ ^[1-9][0-9]{3,4}$ ]] && (( $2 >= 1024 && $2 <= 65535 )) ||
        fail 'Supply a TCP port from 1024 through 65535.'
}

create_csr() {
    local target=$1 basename=$2 subject=$3 san=${4:-}
    local -a extensions=()
    [[ ! -e $target && ! -L $target ]] || fail "Key directory already exists: $target"
    stage=$(mktemp -d -- "$target.new.XXXXXX")
    trap 'rm -rf -- "$stage"' EXIT
    if [[ -n $san ]]; then
        extensions=(-addext "subjectAltName=DNS:$san")
    fi
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 \
        -pkeyopt ec_param_enc:named_curve -out "$stage/$basename.key"
    openssl req -new -sha256 -key "$stage/$basename.key" -subj "$subject" \
        "${extensions[@]}" -out "$stage/$basename.csr"
    openssl req -in "$stage/$basename.csr" -noout -verify -subject
    mv -T --no-clobber -- "$stage" "$target"
    test ! -e "$stage"
    trap - EXIT
    printf 'CSR: %s/%s.csr\n' "$target" "$basename"
}

check_key() {
    local file=$1 key=$2 public_from_cert public_from_key
    public_from_cert=$(openssl x509 -in "$file" -noout -pubkey)
    public_from_key=$(openssl pkey -in "$key" -pubout)
    [[ -n $public_from_cert && $public_from_cert == "$public_from_key" ]] ||
        fail 'The certificate and private key do not match.'
}

check_certificate_profile() {
    local file info
    for file in "$@"; do
        info=$(LC_ALL=C openssl x509 -in "$file" -noout -text)
        grep -Eq '^[[:space:]]*Signature Algorithm: ecdsa-with-SHA256$' <<< "$info" \
            || fail "Expected ecdsa-with-SHA256: $file"
        grep -Eq '^[[:space:]]*ASN1 OID: (prime256v1|secp256r1)$' <<< "$info" \
            || fail "Expected an EC P-256 public key: $file"
    done
}

serve_gateway() {
    local dir=$1 name=$2 address=$3 port=${4:-8443}
    check_name "$name"
    check_address "$address" "$port"
    cd -- "$dir"
    check_certificate_profile root-ca.crt issuing-ca.crt gw.crt
    openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
        -untrusted issuing-ca.crt -purpose sslserver -verify_hostname "$name" gw.crt
    check_key gw.crt gw.key
    exec openssl s_server -accept "$address:$port" -tls1_3 -www \
        -sigalgs ecdsa_secp256r1_sha256 \
        -cert gw.crt -key gw.key -cert_chain issuing-ca.crt \
        -CAfile root-ca.crt -verifyCAfile root-ca.crt -no-CApath -no-CAstore \
        -Verify 2 -verify_return_error
}

test_device() {
    local dir=$1 name=$2 address=$3 port=${4:-8443} http_code status
    local wrong_name=wrong-name.spk-gw-sec.test
    check_name "$name"
    check_address "$address" "$port"
    cd -- "$dir"
    check_certificate_profile root-ca.crt issuing-ca.crt device.crt
    openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
        -untrusted issuing-ca.crt -purpose sslclient device.crt
    check_key device.crt device.key
    stage=$(mktemp -d)
    trap 'rm -rf -- "$stage"' EXIT
    # Re-encode each PEM block so its ending line is separated from the next header.
    openssl x509 -in device.crt -outform PEM > "$stage/device-chain.pem"
    openssl x509 -in issuing-ca.crt -outform PEM >> "$stage/device-chain.pem"
    local -a options=(--noproxy '*' --connect-timeout 5 --max-time 10 --fail --silent --show-error
        --tlsv1.3 --tls-max 1.3 --cacert root-ca.crt)
    local -a credentials=(--cert "$stage/device-chain.pem" --key device.key)
    http_code=$(curl "${options[@]}" "${credentials[@]}" --resolve "$name:$port:$address" \
        --output /dev/null --write-out '%{http_code}' "https://$name:$port/")
    [[ $http_code == 200 ]] || fail "Expected HTTP 200, received $http_code"
    printf '%s\n' 'PASS: mTLS with a valid device certificate returned HTTP 200.'

    status=0
    curl "${options[@]}" --resolve "$name:$port:$address" --output /dev/null "https://$name:$port/" \
        2>"$stage/no-cert.log" || status=$?
    if [[ $status == 0 ]] || ! grep -Eiq 'certificate required|peer did not return a certificate' "$stage/no-cert.log"; then
        cat "$stage/no-cert.log" >&2
        fail 'Could not confirm rejection for an omitted client certificate; inspect the gateway log.'
    fi
    printf '%s\n' 'PASS: the gateway rejected a missing client certificate.'

    if [[ $name == "$wrong_name" ]]; then
        wrong_name=other-name.spk-gw-sec.test
    fi
    status=0
    curl "${options[@]}" "${credentials[@]}" --resolve "$wrong_name:$port:$address" \
        --output /dev/null "https://$wrong_name:$port/" 2>"$stage/wrong-name.log" || status=$?
    if [[ $status != 60 ]] || ! grep -Eiq 'subject name|hostname.*(mismatch|match)' "$stage/wrong-name.log"; then
        cat "$stage/wrong-name.log" >&2
        fail 'Could not confirm rejection for a mismatched server DNS name.'
    fi
    printf '%s\n' 'PASS: the device rejected a mismatched server DNS name.'
}

case ${1:-} in
    gw-csr)
        [[ $# == 3 ]] || usage
        check_name "$3"
        create_csr "$2" gw "/CN=$3" "$3"
        ;;
    device-csr)
        [[ $# == 3 ]] || usage
        [[ $3 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$ ]] || fail 'Invalid device serial.'
        create_csr "$2" device "/serialNumber=$3"
        ;;
    gw-serve) [[ $# == 4 || $# == 5 ]] || usage; shift; serve_gateway "$@" ;;
    device-test) [[ $# == 4 || $# == 5 ]] || usage; shift; test_device "$@" ;;
    *) usage ;;
esac
