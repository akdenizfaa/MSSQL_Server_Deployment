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

echo "== 4) Phase 4 install akışı (mock) =="
I=playbooks/03_install.yml
SA="-e sql_sa_password=Mock-Sa-Pw-9x7q"
run_case inst_2025         good      "-e sql_version=2025 $PW $SA"                              0 $I
run_case inst_2022         good      "-e sql_version=2022 $PW $SA"                              0 $I
run_case inst_2019_rtm     good      "-e sql_version=2019 -e sql_update=RTM $PW $SA"            0 $I
run_case inst_already      installed "-e sql_version=2022 $PW $SA"                              0 $I
run_case inst_reboot       reboot    "-e sql_version=2025 $PW $SA"                              0 $I
run_case inst_cleanup      good      "-e sql_version=2025 -e sql_media_cleanup_after_install=true $PW $SA" 0 $I
run_case inst_pending       pending   "-e sql_version=2025 $PW $SA"                              0 $I
run_case inst_pending_noreb pending   "-e sql_version=2025 -e sql_install_reboot_allowed=false $PW $SA" 2 $I
run_case inst_bad_coll     good      "-e sql_version=2025 -e sql_collation=Turkish-CI $PW $SA"   2 $I
run_case inst_weak_pw      good      "-e sql_version=2025 $PW -e sql_sa_password=short"          2 $I
run_case inst_no_pw        good      "-e sql_version=2025 $PW"                                  2 $I
run_case inst_long_gmsa    good      "-e sql_version=2025 -e sql_service_gmsa=srv_TCorpXSQLGMSA $PW $SA" 2 $I
run_case inst_no_gmsa      nogmsa    "-e sql_version=2025 $PW $SA"                              2 $I
run_case inst_setup_fail   setupfail "-e sql_version=2025 $PW $SA"                              2 $I
chk() { if grep -q -- "$2" "/tmp/mock_$1.log"; then echo "PASS  $1: $3"; else echo "FAIL  $1: $3"; FAILED=1; fi; }
chk inst_2025       "features=SQLENGINE,IS;"                 "2025 özellikleri = SQLENGINE,IS"
chk inst_2022       "features=SQLENGINE,IS,DQC;"             "2022 özellikleri = SQLENGINE,IS,DQC"
chk inst_2019_rtm   "features=SQLENGINE,IS,BC,CONN,SDK,SNAC_SDK,DQC; update=-;" "2019 RTM: tüm özellikler, slipstream yok" 
chk inst_2025       "update=.*2025-CU11"                     "latest -> 2025-CU11 slipstream klasörü"
chk inst_2025       "CORP.GT_SQLTeam, CORP.svc_ansible"      "sysadmin = DBA grubu + Ansible hesabı"
chk inst_2025       "sa -> maximus"                          "sa -> maximus"
chk inst_already    "install=PASSED[A-Z_]* *skip" "aynı sürüm kurulu -> setup atlandı"
chk inst_reboot     "Restart when setup requires it"          "3010 -> reboot"
if grep -A1 "Restart before setup when Windows has pending operations" /tmp/mock_inst_pending.log | grep -q "^changed"; then echo "PASS  inst_pending: kurulum öncesi bekleyen reboot -> reboot"; else echo "FAIL  inst_pending: reboot yok"; FAILED=1; fi
chk inst_pending_noreb "sql_install_reboot_allowed=false"      "reboot izni yoksa setup'tan önce durur"
chk inst_cleanup    "IN-120"                                  "prod medya temizliği"
chk inst_setup_fail "Dismount ISO"                            "setup hata verse de ISO dismount"
chk inst_long_gmsa  "en fazla 15 karakter"                    "gMSA adı > 15 karakter"
if cat /tmp/mock_inst_*.log | grep -q "Mock-Sa-Pw-9x7q"; then echo "FAIL  sa şifresi çıktıda görünüyor"; FAILED=1; else echo "PASS  sa şifresi hiçbir çıktıda yok"; fi

echo "== 5) Survey <-> katalog tutarlılığı =="
python3 - <<'PY' || FAILED=1
import json, yaml, sys
cat = yaml.safe_load(open('playbooks/group_vars/all/sql_update_catalog.yml'))['sql_update_catalog']
ids = sorted(k for v in cat.values() for k in v['updates'])
bad = [f"{v}: latest={c['latest']}" for v, c in cat.items() if c['latest'] not in c['updates'] or not c['latest'].startswith(v + '-')]
bad += [k for v, c in cat.items() for k in c['updates'] if not k.startswith(v + '-')]
for sv in ('aap/surveys/02_media.json', 'aap/surveys/03_install.json'):
    q = next(q for q in json.load(open(sv))['spec'] if q['variable'] == 'sql_update')
    choices = sorted(c for c in q['choices'] if c not in ('latest', 'RTM'))
    if choices != ids: bad.append(f"{sv}: {choices} != katalog {ids}")
print("FAIL  " + "; ".join(bad) if bad else f"PASS  survey/katalog ({len(ids)} güncelleme)")
sys.exit(1 if bad else 0)
PY
exit $FAILED
