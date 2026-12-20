#!/usr/bin/env bash
set -euo pipefail
umask 077

config=${1:?Usage: configure-audit-layout.sh LOG_CONF}
if [[ ! -s "$config" ]]; then
    printf 'Missing or empty audit log configuration: %s\n' "$config" >&2
    exit 1
fi
stage=$(mktemp -d -- "$(dirname -- "$config")/.audit-layout.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
cp -p -- "$config" "$stage/log.conf"

# OpenXPKI ships this layout for audit calls with structured arguments.
perl -0777 -pe '
    my $native = "OpenXPKI::Server::Log::Layout::Audit";
    my %patterns = (
        AuditDBI  => "%m",
        AuditFile => "%d %c.%p %m [pid=%P|%i]%n",
    );
    for my $appender (qw(AuditDBI AuditFile)) {
        my $key = "log4perl.appender.$appender.layout";
        my @layouts = /^\h*\Q$key\E\h*=\h*(\S+)\h*$/mg;
        die "Expected one active $key in $ARGV\n" unless @layouts == 1;
        next if $layouts[0] eq $native;
        die "Unexpected layout $layouts[0] for $appender in $ARGV\n"
            unless $layouts[0] eq "Log::Log4perl::Layout::JSON";
        s/^\h*\Q$key\E\.(?:field\.\S+|include_mdc|ConversionPattern)\h*=[^\n]*\n?//mg;
        s/^\h*\Q$key\E\h*=[^\n]*/$key = $native\n$key.ConversionPattern = $patterns{$appender}/m;
    }
' "$config" > "$stage/log.conf"

if ! cmp -s -- "$config" "$stage/log.conf"; then
    mv -T -- "$stage/log.conf" "$config"
    printf '%s\n' 'OpenXPKI audit layout updated for AuditDBI and AuditFile'
fi
