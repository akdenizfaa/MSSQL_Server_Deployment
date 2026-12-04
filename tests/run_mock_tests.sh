#!/usr/bin/env bash
# Windows sunucusu olmadan mantık testleri.
#  1) PowerShell precheck script'i mock Windows verisiyle (pwsh gerekir)
#  2) Ansible akışı mock ansible.windows modülleriyle (sahte WinRM listener 5986)
# Kullanım: tests/run_mock_tests.sh   (repo kökünden)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

FAILED=0
echo "== 1) PowerShell parse + mock run =="
if command -v pwsh >/dev/null; then
  pwsh -NoProfile -File tests/powershell/Invoke-SqlPrecheck.Mock.ps1 -Script "$ROOT/roles/sql_precheck/files/Invoke-SqlPrecheck.ps1" | tail -1
  pwsh -NoProfile -File tests/powershell/Sync-SqlMedia.Mock.ps1 -Script "$ROOT/roles/sql_media/files/Sync-SqlMedia.ps1" | grep -v "^What if" | tail -12 || FAILED=1
  for f in roles/*/files/*.ps1 lab/host/*.ps1 lab/windows/*.ps1; do
    pwsh -NoProfile -Command "\$e=\$null; [void][System.Management.Automation.Language.Parser]::ParseFile('$ROOT/$f',[ref]\$null,[ref]\$e); if (\$e) { 'PARSE FAIL $f'; \$e | % { \$_.ToString() }; exit 1 }" || FAILED=1
  done
  echo "PowerShell parse: tamam"
else
  echo "pwsh yok, atlandı"
fi

echo "== 2) Ansible akışı (mock) =="
grep -q "sqlsrv01.corp.example.com" /etc/hosts || { echo "Gerekli: /etc/hosts içine '127.0.0.1 sqlsrv01.corp.example.com'"; exit 1; }
python3 -c "import socket,sys;s=socket.socket();s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1);s.bind(('127.0.0.1',5986));s.listen(50)
while True: c,_=s.accept();c.close()" &
LPID=$!; trap 'kill $LPID' EXIT
export ANSIBLE_COLLECTIONS_PATH="$ROOT/tests/mock/collections:${ANSIBLE_COLLECTIONS_PATH:-$HOME/.ansible/collections}"
# fixture | extra-vars | beklenen rc
run_case() {
  local name=$1 fx=$2 extra=$3 want=$4 pb=${5:-playbooks/01_precheck.yml}
  set +e
  MOCK_FIXTURE=$fx ansible-playbook -i tests/mock/inventory.yml "$pb" $extra >"/tmp/mock_${name}.log" 2>&1
  local rc=$?; set -e
  if [ "$rc" = "$want" ]; then echo "PASS  $name (rc=$rc)"; else echo "FAIL  $name (rc=$rc, beklenen $want) -> /tmp/mock_${name}.log"; FAILED=1; fi
}
run_case good_2019   good "-e sql_version=2019" 0
run_case good_2022   good "-e sql_version=2022" 0
run_case good_2025   good "-e sql_version=2025" 0
run_case no_version  good ""                    2
run_case bad_version good "-e sql_version=2017" 2
run_case disk_fail   bad  "-e sql_version=2025" 2
run_case ntlm        ntlm "-e sql_version=2025" 2

echo "== 3) Phase 3 media akışı (mock) =="
M=playbooks/02_media.yml
PW="-e sql_media_share_password=Zq7-mock-secret"
run_case media_2022_latest   good     "-e sql_version=2022 -e sql_update=latest $PW"    0 $M
run_case media_2019_rtm      good     "-e sql_version=2019 -e sql_update=RTM $PW"       0 $M
run_case media_2025_cu10     good     "-e sql_version=2025 -e sql_update=2025-CU10 $PW" 0 $M
run_case media_default_upd   good     "-e sql_version=2025 $PW"                         0 $M
run_case media_cross_version good     "-e sql_version=2022 -e sql_update=2025-CU11 $PW" 2 $M
run_case media_unknown_cu    good     "-e sql_version=2022 -e sql_update=CU99 $PW"      2 $M
run_case media_no_version    good     "$PW"                                             2 $M
run_case media_no_password   good     "-e sql_version=2022"                             2 $M
run_case media_missing_file  nomedia  "-e sql_version=2022 $PW"                         2 $M
run_case media_wrong_iso     wrongiso "-e sql_version=2022 $PW"                         2 $M
run_case media_strict_hash   good     "-e sql_version=2025 -e sql_media_require_checksum=true $PW" 2 $M
run_case media_check_mode    good     "-e sql_version=2022 $PW --check"                 0 $M
# Kanıt kontrolleri: çözülen CU ve credential'ın script'e PSCredential olarak gittiği
grep -q "KB5125472" /tmp/mock_media_2022_latest.log && echo "PASS  latest->2022-CU28 (KB5125472)" || { echo "FAIL  latest çözümü"; FAILED=1; }
grep -q "as CORP\\\\svc_sqlmedia" /tmp/mock_media_2022_latest.log && echo "PASS  media credential -> MediaCredential" || { echo "FAIL  credential geçişi"; FAILED=1; }
if cat /tmp/mock_media_*.log | grep -q "Zq7-mock-secret"; then echo "FAIL  şifre job çıktısında görünüyor"; FAILED=1; else echo "PASS  şifre job çıktısında yok"; fi

echo "== 4) Survey <-> katalog tutarlılığı =="
python3 - <<'PY' || FAILED=1
import json, yaml, sys
cat = yaml.safe_load(open('playbooks/group_vars/all/sql_update_catalog.yml'))['sql_update_catalog']
ids = sorted(k for v in cat.values() for k in v['updates'])
bad = [f"{v}: latest={c['latest']}" for v, c in cat.items() if c['latest'] not in c['updates'] or not c['latest'].startswith(v + '-')]
bad += [k for v, c in cat.items() for k in c['updates'] if not k.startswith(v + '-')]
q = next(q for q in json.load(open('aap/surveys/02_media.json'))['spec'] if q['variable'] == 'sql_update')
choices = sorted(c for c in q['choices'] if c not in ('latest', 'RTM'))
if choices != ids: bad.append(f"survey {choices} != katalog {ids}")
print("FAIL  " + "; ".join(bad) if bad else f"PASS  survey/katalog ({len(ids)} güncelleme)")
sys.exit(1 if bad else 0)
PY
exit $FAILED
