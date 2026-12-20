#!/usr/bin/env bash
# Runs as pkiadm in a temporary directory in the OpenXPKI server's tmpfs.
set -euo pipefail

certsign_row() {
    local realm=$1 response
    # Read alias records without loading a signing backend for the offline root.
    if ! response=$(oxi --json api list_aliases --realm "$realm" -- group=ca-signer revoked=1); then
        printf 'Could not query CA aliases in %s\n' "$realm" >&2
        return 1
    fi
    perl -MJSON::PP -0777 -e '
        my $data = decode_json(<STDIN>);
        my $aliases = $data->{result};
        die "Expected an alias list\n" unless ref $aliases eq "ARRAY";
        die "Multiple signing aliases exist. Use the manual rollover procedure.\n" if @$aliases > 1;
        exit unless @$aliases;

        my $entry = $aliases->[0];
        die "The signing certificate status is not ISSUED\n"
            unless ($entry->{status} // "") eq "ISSUED";
        my $alias = $entry->{alias} // die "Missing CA alias\n";
        my $id = $entry->{identifier} // die "Missing CA certificate identifier\n";
        print "$alias $id\n";
    ' <<< "$response"
}

register_certsign() {
    local realm=$1 certificate=$2 signing_key=${3:-}
    local row alias identifier expected existing key_state
    row=$(certsign_row "$realm")
    if [[ -z $row ]]; then
        if [[ -n $signing_key ]]; then
            oxi token add --realm "$realm" --type certsign --cert "$certificate" --key "$signing_key" >&2
        else
            oxi token add --realm "$realm" --type certsign --cert "$certificate" >&2
        fi
        row=$(certsign_row "$realm")
    fi

    read -r alias identifier <<< "$row"
    [[ -n $alias && -n $identifier ]]
    expected=$(openssl x509 -in "$certificate" -noout -fingerprint -sha256)
    existing=$(oxi certificate show --identifier "$identifier" --certonly |
        openssl x509 -noout -fingerprint -sha256)
    if [[ $existing != "$expected" ]]; then
        printf 'The signing alias %s in %s contains a different certificate.\n' "$alias" "$realm" >&2
        return 1
    fi

    if [[ -n $signing_key ]]; then
        key_state=$(oxi --json token show --realm "$realm" --alias "$alias" --status |
            perl -MJSON::PP -0777 -ne 'print decode_json($_)->{key_status} // ""')
        if [[ $key_state != online ]]; then
            # Restore a missing key after an interrupted add, without replacing an existing key.
            oxi token update --realm "$realm" --alias "$alias" --key "$signing_key" >&2
            oxi --json token show --realm "$realm" --alias "$alias" --status |
                perl -MJSON::PP -0777 -ne 'die "Signing key is not online\n" unless (decode_json($_)->{key_status} // "") eq "online"'
        fi
    fi
    printf '%s: verified %s\n' "$realm" "$alias"
}

openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore -CAfile root-ca.crt issuing-ca.crt
register_certsign rootca root-ca.crt
register_certsign democa issuing-ca.crt issuing-ca.key
