#!/usr/bin/env bash
# LAB ONLY. Pulls the latest code and runs a playbook against the lab inventory.
#
#   lab/controller/run.sh 00                       -> playbooks/00_connectivity_check.yml
#   lab/controller/run.sh 01 -e sql_version=2025   -> playbooks/01_precheck.yml
#   lab/controller/run.sh 02 -e sql_version=2025 -e sql_update=RTM   -> playbooks/02_media.yml
#   lab/controller/run.sh 03 -e sql_version=2025 -e sql_update=latest -> playbooks/03_install.yml
#
# The WinRM password of svc_ansible is asked once by --ask-pass (typed by the operator).
# 03 also asks the sa password (same /dev/shm handling) and exports collation lists to lab/logs.
# 02 also asks the media share password (AKDENIZF\svc_sqlmedia). It goes to a mode-600 vars
# file in /dev/shm (RAM, not disk) that is deleted when the run ends - never on the command line.
# Inventory: inventories/lab/nonprod (default). LAB_ENV=prod lab/controller/run.sh ... -> inventories/lab/prod
# Output is also written to lab/logs/<timestamp>-<playbook>.log (git-ignored).
set -euo pipefail
cd "$(dirname "$0")/../.."
inv="inventories/lab/${LAB_ENV:-nonprod}/hosts.yml"
[ -f "${inv}" ] || { echo "no inventory: ${inv}"; exit 2; }

git pull --ff-only --quiet || echo "WARN: git pull failed, running local copy"

case "${1:-}" in
  00) pb=playbooks/00_connectivity_check.yml ;;
  01) pb=playbooks/01_precheck.yml ;;
  02) pb=playbooks/02_media.yml ;;
  03) pb=playbooks/03_install.yml ;;
  *)  echo "usage: $0 00|01|02|03 [ansible-playbook args]"; exit 2 ;;
esac
shift

extra=()
if [ "${pb}" = playbooks/02_media.yml ] || [ "${pb}" = playbooks/03_install.yml ]; then
  umask 077
  secret=$(mktemp -p /dev/shm sqlrun.XXXXXX)
  trap 'rm -f "${secret}"' EXIT
  read -rsp "Media share password (AKDENIZF\\svc_sqlmedia): " mpw; echo
  sapw=""
  if [ "${pb}" = playbooks/03_install.yml ]; then
    read -rsp "sa password (min 12, 3 of: upper/lower/digit/symbol): " sapw; echo
  fi
  MPW="${mpw}" SAPW="${sapw}" python3 -c 'import json,os; d={"sql_media_share_password": os.environ["MPW"]}; d.update({"sql_sa_password": os.environ["SAPW"]} if os.environ["SAPW"] else {}); print(json.dumps(d))' >"${secret}"
  unset mpw sapw
  extra=(-e "@${secret}")
  [ "${pb}" = playbooks/03_install.yml ] && extra+=(-e "sql_install_collation_export_dir=$(pwd)/lab/logs")
  umask 022
fi

mkdir -p lab/logs
log="lab/logs/$(date +%Y%m%d-%H%M%S)-$(basename "${pb}" .yml).log"
echo "commit: $(git rev-parse --short HEAD)  inventory: ${inv}  playbook: ${pb}  log: ${log}"
ANSIBLE_FORCE_COLOR=0 ansible-playbook -i "${inv}" "${pb}" --ask-pass "${extra[@]}" "$@" 2>&1 | tee "${log}"
exit "${PIPESTATUS[0]}"
