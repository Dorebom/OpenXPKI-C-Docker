#!/usr/bin/env bash
set -euo pipefail
umask 077

usage() {
    cat >&2 <<EOF
Usage:
  $0 root-init IMAGE_ID OFFLINE_STORE
  $0 root-sign IMAGE_ID OFFLINE_STORE ISSUER_CSR

IMAGE_ID must be the verified local sha256 image ID.
OFFLINE_STORE must be an existing, operator-owned directory with mode 0700.
The local Docker socket defaults to /var/run/docker.sock.
Set SPK_OFFLINE_DOCKER_SOCKET for a different local UNIX socket.
EOF
    exit 2
}

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

check_mount_path() {
    case $1 in
        *','*|*'"'*|*$'\n'*|*$'\r'*) fail 'Use bind-mount paths without commas, quotes or line breaks.' ;;
    esac
}

case ${1:-} in
    root-init) [[ $# == 3 ]] || usage ;;
    root-sign) [[ $# == 4 ]] || usage ;;
    *) usage ;;
esac

action=$1
image_id=$2
[[ $image_id =~ ^sha256:[0-9a-f]{64}$ ]] || fail 'Use a verified local sha256 image ID.'
store=$(realpath -e -- "$3")
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ca_script="$script_dir/ca.sh"
test -f "$ca_script"
check_mount_path "$store"
check_mount_path "$ca_script"

uid=$(id -u)
gid=$(id -g)
[[ -d $store && $(stat -c '%u:%a' -- "$store") == "$uid:700" ]] \
    || fail 'The offline store must be owned by the operator and have mode 0700.'

socket=${SPK_OFFLINE_DOCKER_SOCKET:-/var/run/docker.sock}
[[ $socket == /* && -S $socket ]] || fail 'A local Docker UNIX socket is required.'
unset DOCKER_CONTEXT DOCKER_HOST
docker_local=(docker --host "unix://$socket")
[[ $("${docker_local[@]}" image inspect --format '{{.Id}}' "$image_id") == "$image_id" ]] \
    || fail 'Load and verify the image on this offline host first.'

security=$("${docker_local[@]}" info --format '{{json .SecurityOptions}}')
run_user="$uid:$gid"
if [[ $security == *name=rootless* ]]; then
    # Container UID 0 is mapped to the rootless Docker account on the host.
    run_user=0:0
elif [[ $security == *name=userns* ]]; then
    fail 'This wrapper supports rootful Docker with direct UID mapping, or rootless Docker.'
fi

mounts=(--mount "type=bind,source=$store,target=/offline"
        --mount "type=bind,source=$ca_script,target=/work/ca.sh,readonly")
args=("$action" /offline/ca)
if [[ $action == root-sign ]]; then
    csr=$(realpath -e -- "$4")
    [[ -f $csr ]] || fail 'Specify a regular CSR file.'
    check_mount_path "$csr"
    mounts+=(--mount "type=bind,source=$csr,target=/work/issuing-ca.csr,readonly")
    args+=(/work/issuing-ca.csr)
fi

exec "${docker_local[@]}" run --rm -it --platform linux/amd64 \
    --network none --pull never --read-only \
    --cap-drop ALL --security-opt no-new-privileges \
    --tmpfs /tmp:rw,noexec,nosuid,nodev,size=32m,mode=1777 \
    --user "$run_user" --workdir /tmp \
    "${mounts[@]}" --entrypoint /bin/bash "$image_id" /work/ca.sh "${args[@]}"
