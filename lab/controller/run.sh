#!/usr/bin/env bash
# LAB ONLY. Pulls the latest code and runs a playbook against the lab inventory.
#
#   lab/controller/run.sh 00                       -> playbooks/00_connectivity_check.yml
#   lab/controller/run.sh 01 -e sql_version=2025   -> playbooks/01_precheck.yml
#
# The WinRM password of svc_ansible is asked once by --ask-pass (typed by the operator).
# Output is also written to lab/logs/<timestamp>-<playbook>.log (git-ignored).
set -euo pipefail
cd "$(dirname "$0")/../.."

git pull --ff-only --quiet || echo "WARN: git pull failed, running local copy"

case "${1:-}" in
  00) pb=playbooks/00_connectivity_check.yml ;;
  01) pb=playbooks/01_precheck.yml ;;
  *)  echo "usage: $0 00|01 [ansible-playbook args]"; exit 2 ;;
esac
shift

mkdir -p lab/logs
log="lab/logs/$(date +%Y%m%d-%H%M%S)-$(basename "${pb}" .yml).log"
echo "commit: $(git rev-parse --short HEAD)  playbook: ${pb}  log: ${log}"
ANSIBLE_FORCE_COLOR=0 ansible-playbook -i inventories/lab/hosts.yml "${pb}" --ask-pass "$@" 2>&1 | tee "${log}"
exit "${PIPESTATUS[0]}"
