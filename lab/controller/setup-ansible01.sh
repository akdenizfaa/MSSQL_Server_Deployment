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
# The Python interpreter Ansible itself runs on (pywinrm must be importable there).
# Most reliable source: the shebang of the ansible executable (e.g. "#!/usr/bin/python3.12 -s").
ANSIBLE_PY="$(head -n 1 "$(command -v ansible)" | sed -n 's|^#! *\([^ ]*\).*|\1|p')"
case "${ANSIBLE_PY}" in */env) ANSIBLE_PY="$(command -v python3)";; esac
ANSIBLE_PY="${ANSIBLE_PY:-/usr/bin/python3}"
echo "ansible python: ${ANSIBLE_PY} ($("${ANSIBLE_PY}" -V 2>&1))"

say "2/6 OS packages"
# Only install what is missing. A RHEL host without a valid subscription cannot reach the
# Red Hat CDN (HTTP 403); in that case continue with what is installed.
missing=""
# gcc / krb5-devel / python3-devel: Linux has no prebuilt wheel for pykerberos; pip compiles it.
PKGS="krb5-libs krb5-workstation krb5-devel gcc python3-devel git python3-pip"
for p in ${PKGS}; do rpm -q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
if [ -n "${missing}" ]; then
  echo "  missing:${missing}"
  if ! dnf_out="$(sudo dnf install -y ${missing} 2>&1)"; then
    echo "  WARN: dnf install failed (RHEL subscription / repo access?). Last lines:"
    printf '%s\n' "${dnf_out}" | tail -n 6 | sed 's/^/    /'
  fi
fi
for p in ${PKGS}; do
  rpm -q "$p" >/dev/null 2>&1 && echo "  ok      $p" || echo "  MISSING $p"
done
for p in krb5-libs krb5-workstation; do
  rpm -q "$p" >/dev/null 2>&1 || { echo "$p is required (kinit is used by Ansible's managed Kerberos mode). Aborting."; exit 1; }
done
if ! "${ANSIBLE_PY}" -c 'import kerberos' 2>/dev/null; then
  for p in gcc krb5-devel python3-devel; do
    rpm -q "$p" >/dev/null 2>&1 || { echo "$p is required to build the Kerberos Python bindings. Aborting."; exit 1; }
  done
fi
if ! "${ANSIBLE_PY}" -m pip --version >/dev/null 2>&1; then
  echo "  pip not available for ${ANSIBLE_PY}; trying ensurepip"
  "${ANSIBLE_PY}" -m ensurepip --user >/dev/null 2>&1 \
    || { echo "No pip for ${ANSIBLE_PY}. Install python3-pip (needs repo access). Aborting."; exit 1; }
fi

say "3/6 pywinrm[kerberos] for ${ANSIBLE_PY}"
if "${ANSIBLE_PY}" -c 'import winrm, kerberos' 2>/dev/null; then
  echo "already present"
else
  # --user: do not touch system site-packages owned by RPMs
  # The kerberos extra installs pykerberos (module 'kerberos'), which ansible-core's winrm
  # connection plugin imports to enable the kerberos transport. It is compiled from source.
  "${ANSIBLE_PY}" -m pip install --user --quiet 'pywinrm[kerberos]>=0.5.0'
fi
"${ANSIBLE_PY}" - <<'PY'
import importlib.metadata as md, winrm, kerberos
print("  pywinrm", md.version("pywinrm"), "| pykerberos", md.version("pykerberos"), "| import kerberos ok")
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
