#!/usr/bin/python
import json, os
from datetime import datetime, timezone
from ansible.module_utils.basic import AnsibleModule
m = AnsibleModule(argument_spec=dict(script=dict(), parameters=dict(type='dict'),
                                     sensitive_parameters=dict(type='list', elements='dict', no_log=False, default=[])), supports_check_mode=True)
s = m.params['script'] or ''
fx = os.environ.get('MOCK_FIXTURE', 'good')
if 'Get-SessionInfo' in s or 'AuthenticationType' in s:
    r = dict(computer_name='SQLSRV01', dns_host_name='sqlsrv01', domain='corp.example.com', part_of_domain=True,
             fqdn='sqlsrv01.corp.example.com', user='CORP\\svc_ansible', authentication_type='NTLM' if fx=='ntlm' else 'Kerberos',
             is_admin=True, ps_version='5.1.20348.2849', os_caption='Microsoft Windows Server 2022 Datacenter', os_build=20348,
             winrm_listeners=['HTTPS/5986'], utc_now=datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'))
elif 'Sync-MediaFile' in s:
    # roles/sql_media/files/Sync-SqlMedia.ps1
    pol = json.loads(m.params['parameters']['PolicyJson'])
    creds = [p for p in m.params['sensitive_parameters'] if p.get('name') == 'MediaCredential']
    who = creds[0]['username'] if creds else 'session'
    upd = pol['cu'] if pol['cu'] else None
    stg = pol['staging_dir']
    C = lambda i, n, st, e, a, msg='': dict(id=i, name=n, status=st, expected=e, actual=a, message=msg)
    checks = [C('MD-002', 'Media share access', 'PASS', 'readable', pol['share'] + ' as ' + who),
              C('MD-003', 'Source ISO present', 'PASS', pol['iso']['file'], '1.10 GB')]
    facts = {}
    if fx == 'nomedia' and upd:
        checks.append(C('MD-004', 'Source update package present', 'FAIL', upd['id'], 'missing'))
    else:
        checks.append(C('MD-004', 'Source update package present', 'PASS' if upd else 'SKIPPED', upd['id'] if upd else 'RTM', '-'))
        checks += [C('MD-005', 'Staging free space (C:)', 'PASS', '>= 3 GB', '18 GB'),
                   C('MD-006', 'ISO staged', 'PASS', stg, 'present'),
                   C('MD-007', 'ISO SHA256', 'PASS' if pol['iso']['sha256'] else ('FAIL' if pol['require_checksum'] else 'WARN'), pol['iso']['sha256'] or '-', 'AB' * 32)]
        facts = dict(iso_local_path=stg + '\\' + pol['iso']['file'], iso_sha256='AB' * 32)
        if upd:
            d = stg + '\\Updates\\' + upd['id']
            facts.update(update_local_dir=d, update_local_path=d + '\\' + upd['file'])
            checks += [C('MD-008', 'Update package staged', 'PASS', d, 'present'),
                       C('MD-009', 'Update signature', 'PASS', 'Valid', 'Valid'),
                       C('MD-010', 'Update file version', 'PASS', upd['build'], upd['file_version'])]
    r = dict(checks=checks, facts=facts, policy_seen=pol)
elif 'Dismount-DiskImage' in s:
    # roles/sql_media/files/Mount-SqlMedia.ps1
    prm = m.params['parameters']
    C = lambda i, n, st, e, a, msg='': dict(id=i, name=n, status=st, expected=e, actual=a, message=msg)
    checks, ver = [], '%s.0.1000.6' % prm.get('ExpectedMajor', 0)
    if prm.get('Mode') != 'Dismount':
        ok = fx != 'wrongiso'
        ver = ver if ok else '13.0.1601.5'
        checks = [C('MD-012', 'Orphaned ISO mount', 'PASS', 'not attached', 'not attached'),
                  C('MD-013', 'ISO mount + setup.exe', 'PASS', 'setup.exe', 'E:\\setup.exe'),
                  C('MD-014', 'setup.exe major version', 'PASS' if ok else 'FAIL', str(prm.get('ExpectedMajor')), ver)]
        if prm.get('Mode') == 'Verify':
            checks.append(C('MD-015', 'ISO dismounted after check', 'PASS', 'not attached', 'not attached'))
    r = dict(checks=checks, facts=dict(iso_path=prm['IsoPath'], drive_letter='E', setup_path='E:\\setup.exe', setup_version=ver, mounted=False))
elif 'NetIsServiceAccount' in s:
    # roles/sql_install/files/Test-SqlInstallTarget.ps1
    pol = json.loads(m.params['parameters']['PolicyJson'])
    C = lambda i, n, st, e, a, msg='': dict(id=i, name=n, status=st, expected=e, actual=a, message=msg)
    action = 'skip' if fx == 'installed' else 'install'
    r = dict(checks=[C('IN-005', 'gMSA usable on host', 'FAIL' if fx == 'nogmsa' else 'PASS', pol['service_account'], 'mock'),
                     C('IN-006', 'Sysadmin accounts resolve', 'PASS', ', '.join(pol['sysadmins']), 'ok'),
                     C('IN-007', 'Instance', 'INFO' if action == 'skip' else 'PASS', 'not installed', action),
                     C('IN-008', 'Data/log/tempdb drives', 'PASS', 'D,L,T', 'present')],
             facts=dict(action=action, installed_version='16.0.4325.4' if action == 'skip' else '',
                        pending_reboot=['CBS'] if fx == 'pending' else []), policy_seen=pol)
elif 'SQLSYSADMINACCOUNTS' in s:
    # roles/sql_install/files/Invoke-SqlSetup.ps1
    pol = json.loads(m.params['parameters']['PolicyJson'])
    sp = [p for p in m.params['sensitive_parameters'] if p.get('name') == 'SaPassword']
    C = lambda i, n, st, e, a, msg='': dict(id=i, name=n, status=st, expected=e, actual=a, message=msg)
    code = 1 if fx == 'setupfail' else (3010 if fx == 'reboot' else 0)
    ok = code in (0, 3010) and sp and sp[0].get('value')
    r = dict(checks=[C('IN-010', 'SQL Server setup', 'PASS' if ok else 'FAIL', 'exit 0 / 3010', 'exit %d; features=%s; update=%s; pid=%s' % (code, ','.join(pol['features']), pol['update_dir'] or '-', pol['pid'] or '-')),
                     C('IN-011', 'Setup final result', 'PASS' if ok else 'FAIL', 'Passed', 'Passed' if ok else 'Failed')],
             facts=dict(exit_code=code, reboot_required=code == 3010, final_result='Passed', log_folder='C:\\x', config_file=pol['config_dir'] + '\\ConfigurationFile.ini'),
             changed=True)
    m.exit_json(changed=True, result=r, output=[], error=[], host_out='', host_err='')
elif 'fn_helpcollations' in s:
    # roles/sql_install/files/Set-SqlPostInstall.ps1
    pol = json.loads(m.params['parameters']['PolicyJson'])
    C = lambda i, n, st, e, a, msg='': dict(id=i, name=n, status=st, expected=e, actual=a, message=msg)
    r = dict(checks=[C('IN-100', 'Connect to instance', 'PASS', '.', 'ok'),
                     C('IN-101', 'Product version', 'PASS', pol['expected_build'], pol['expected_build']),
                     C('IN-103', 'Server collation', 'PASS', pol['collation'], pol['collation']),
                     C('IN-105', 'sysadmin members', 'PASS', ', '.join(pol['sysadmins']), 'ok'),
                     C('IN-109', 'sa renamed', 'PASS', pol['sa_new_name'], 'sa -> ' + pol['sa_new_name'])],
             facts=dict(version=pol['expected_build'], collations=['Latin1_General_CI_AS', 'Turkish_CI_AS']))
elif 'Invoke-SqlPrecheck' in s or 'PolicyJson' in json.dumps(m.params['parameters'] or {}):
    pol = json.loads(m.params['parameters']['PolicyJson'])
    checks = [dict(id='PC-001',name='Supported operating system',status='PASS',expected='Windows Server 2019 / 2022 / 2025',actual='Windows Server 2022 Datacenter (20348.2849)',message='')]
    if fx == 'bad':
        checks += [dict(id='PC-016',name='Drive T: present (tempdb)',status='FAIL',expected='local fixed disk',actual='missing',message='Standart gereği T: zorunlu.'),
                   dict(id='PC-012',name='Drive D: allocation unit',status='WARN',expected='64 KB',actual='4 KB',message='64 KB önerilir.')]
    r = dict(facts=dict(cpu=dict(logical_processors=8), memory_mb=32768, policy_seen=pol), checks=checks)
else:
    r = dict(ok=True, error='')
m.exit_json(changed=False, result=r, output=[], error=[])
