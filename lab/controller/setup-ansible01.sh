#!/usr/bin/env bash
# LAB ONLY. Prepares the RHEL lab controller (ansible01) for WinRM + Kerberos to lab.internal.
#
# Idempotent. Needs sudo for: dnf, /etc/krb5.conf.d drop-in, /etc/hosts block.
# Does NOT change the system DNS resolver of ansible01 (it is shared with other labs);
# lab names are resolved through a marked /etc/hosts block instead.
#
# Usage (on ansible01):
#   git clone -b phase/01-02-connection-precheck https://github.com/akdenizfaa/MSSQL_Server_Deployment.git ~/MSSQL_Server_Deployment
#   bash ~/MSSQL_Server_Deployment/lab/controller/setup-ansible01.sh
set -euo pipefail

REALM="LAB.INTERNAL"
DOMAIN="lab.internal"
DC_FQDN="labdc01.lab.internal"
REPO_DIR="$(cd "$(dirname "$0")/../.." && pwd)"

declare -A LAB_HOSTS=(
  [192.168.100.10]="labdc01.lab.internal labdc01"
  [192.168.100.21]="sqltstn01.lab.internal sqltstn01"
)

say() { printf '\n== %s\n' "$*"; }

say "1/6 Existing Ansible"
if ! command -v ansible >/dev/null; then
  echo "ansible not found in PATH. Install ansible-core first (sudo dnf install ansible-core)."; exit 1
fi
ansible --version | head -n 1
# The Python interpreter Ansible itself runs on (pywinrm must be importable there)
ANSIBLE_PY="$(ansible --version | sed -n 's/.*python version = .*\[\(.*\)\].*/\1/p' | head -n 1)"
ANSIBLE_PY="${ANSIBLE_PY:-/usr/bin/python3}"
echo "ansible python: ${ANSIBLE_PY}"

say "2/6 OS packages (sudo)"
sudo dnf install -y krb5-workstation git python3-pip >/dev/null
rpm -q krb5-workstation git | sed 's/^/  /'

say "3/6 pywinrm[kerberos] for ${ANSIBLE_PY}"
if "${ANSIBLE_PY}" -c 'import winrm, spnego, krb5' 2>/dev/null; then
  echo "already present"
else
  # --user: do not touch system site-packages owned by RPMs
  "${ANSIBLE_PY}" -m pip install --user --quiet 'pywinrm[kerberos]>=0.4.3'
fi
"${ANSIBLE_PY}" - <<'PY'
import winrm, spnego, krb5
print("  pywinrm", getattr(winrm, "__version__", "ok"), "| pyspnego", spnego.__version__ if hasattr(spnego, "__version__") else "ok", "| krb5 ok")
PY

say "4/6 Kerberos realm ${REALM} (sudo, /etc/krb5.conf.d/lab-internal.conf)"
sudo tee /etc/krb5.conf.d/lab-internal.conf >/dev/null <<EOF
# Managed by MSSQL_Server_Deployment/lab/controller/setup-ansible01.sh (LAB ONLY)
[libdefaults]
  default_realm = ${REALM}
  forwardable = true

[realms]
  ${REALM} = {
    kdc = ${DC_FQDN}
    admin_server = ${DC_FQDN}
  }

[domain_realm]
  .${DOMAIN} = ${REALM}
  ${DOMAIN} = ${REALM}
EOF
grep -q '^includedir /etc/krb5.conf.d/' /etc/krb5.conf && echo "  includedir present in /etc/krb5.conf" \
  || { echo "  WARNING: /etc/krb5.conf has no 'includedir /etc/krb5.conf.d/' line"; }

say "5/6 /etc/hosts lab block (sudo)"
tmp="$(mktemp)"
sed '/# BEGIN sql-lab/,/# END sql-lab/d' /etc/hosts > "${tmp}"
{
  echo "# BEGIN sql-lab (managed by setup-ansible01.sh)"
  for ip in "${!LAB_HOSTS[@]}"; do echo "${ip} ${LAB_HOSTS[$ip]}"; done | sort
  echo "# END sql-lab"
} >> "${tmp}"
sudo cp "${tmp}" /etc/hosts && rm -f "${tmp}"
sed -n '/# BEGIN sql-lab/,/# END sql-lab/p' /etc/hosts | sed 's/^/  /'

say "6/6 Collections and connectivity"
cd "${REPO_DIR}"
ansible-galaxy collection install -r collections/requirements.yml >/dev/null
ansible-galaxy collection list ansible.windows 2>/dev/null | grep ansible.windows | sed 's/^/  /'
timeout 3 bash -c "</dev/tcp/${DC_FQDN}/88" 2>/dev/null \
  && echo "  ${DC_FQDN}:88 (KDC) open" || echo "  ${DC_FQDN}:88 (KDC) CLOSED - is LABDC01 running?"
for p in 5985 5986; do
  timeout 3 bash -c "</dev/tcp/sqltstn01.lab.internal/${p}" 2>/dev/null \
    && echo "  sqltstn01:${p} open" || echo "  sqltstn01:${p} closed"
done

say "Done. Run tests with: lab/controller/run.sh 00   (or 01 -e sql_version=2025)"
