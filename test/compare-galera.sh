#!/usr/bin/env bash
# Separate fresh sandboxes on the same host. Never bootstrap after the cut.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 2
export MARIADUET_IMAGE="docker.io/library/mariadb@sha256:f9c8e1499321d4fef75cd16828bfa6e64a108710ab50c27a27e27812f22afc24"
if [ "$#" -eq 0 ]; then
  bash test/compare-galera.sh gtid && bash test/compare-galera.sh galera
  exit $?
fi
[[ $# == 1 && ( $1 == gtid || $1 == galera ) ]] || exit 2
. test/lib.sh
env_header
if [[ $1 == gtid ]]; then
  rig_up || exit 1
  image_header
else
  "$CT" network create --subnet "$LINK_SUBNET" "${RIG}-link" >/dev/null || exit 1
  for node in a b; do
    "$CT" network create --internal "${RIG}-lan-$node" >/dev/null || exit 1
  done
fi
python3 test/compare_galera.py "$WORK" "$1" "$IP_A" "$IP_B" "$IMG" || exit 1
echo "$1 comparison passed"
