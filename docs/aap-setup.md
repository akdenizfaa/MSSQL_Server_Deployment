# Ansible Automation Platform kurulumu (Faz 1–3)

## 1. Execution Environment

Kerberos ile WinRM için EE içinde şunlar olmalıdır:

- `ansible.windows` collection'ı
- `pywinrm` ve Kerberos desteği (`pykerberos`; ansible-core winrm eklentisi `import kerberos` arar)
- Kerberos istemci kütüphaneleri (`krb5-workstation` / `krb5-libs`)

**Önce hazır image'ı kontrol edin.** Red Hat'in `ee-supported` image'ı bunları zaten içeriyorsa custom build gerekmez:

```bash
podman run --rm registry.redhat.io/ansible-automation-platform-26/ee-supported-rhel9:latest \
  bash -c "ansible-galaxy collection list ansible.windows; \
           python3 -c 'import winrm, kerberos' && echo winrm-kerberos-ok; which kinit"
```

Bu çıktıda collection listelenmiyor, `import` hata veriyor veya `kinit` bulunamıyorsa repo'daki `execution-environment.yml` ile custom EE build edin:

```bash
podman login registry.redhat.io
ansible-builder build -f execution-environment.yml -t <private-automation-hub>/sql-automation-ee:1.0.0
podman push <private-automation-hub>/sql-automation-ee:1.0.0
```

AAP'te: **Automation Execution → Infrastructure → Execution Environments → Create**. Image olarak yukarıdaki tag'i seçin, Pull = *Always* veya *Missing*.

## 2. krb5.conf

`krb5.conf` image'a gömülmez, çünkü realm ve KDC bilgisi ortama özeldir. Red Hat'in önerdiği iki yol:

| Seçenek | Nasıl | Not |
|---|---|---|
| **Mount (önerilen)** | Controller/execution node'lara `/etc/krb5.conf` dosyasını koyun. Ardından **Settings → Job Settings → Paths to expose to isolated jobs** alanına `/etc/krb5.conf` ekleyin (`includedir` kullanılıyorsa `/etc/krb5.conf.d` de eklenmeli). | Realm değişikliği image rebuild gerektirmez |
| Image'a eklemek | ansible-builder `additional_build_files` ile kopyalamak | Her değişiklikte rebuild gerekir |

Minimal örnek (değerler size ait, IR-14):

```ini
[libdefaults]
  default_realm = CORP.EXAMPLE.COM
  dns_lookup_kdc = true
  dns_lookup_realm = false
  forwardable = true       # Faz 3'te Kerberos delegation (double-hop) için gerekecek
  rdns = false
  # Container içinden host keyring'e erişilemez; dosya tabanlı cache kullanılmalı
  default_ccache_name = FILE:/tmp/krb5cc_%{uid}
```

> `krb5.conf.d` içindeki `includedir` satırları, EE'nin göremediği dizinleri gösteriyorsa Kerberos sessizce başarısız olur. Red Hat'in troubleshooting notu da bu konuda uyarıyor.

## 3. Credential

| Tür | Alan | Değer |
|---|---|---|
| Machine | Username | `svc_ansible@CORP.EXAMPLE.COM` (**realm büyük harf**) |
| Machine | Password | hesap şifresi |

**Neden survey değil de Machine credential?** WinRM giriş şifresi AAP'te şifreli saklanır, job çıktısına ve `extra_vars`'a hiç düşmez. Ayrıca RBAC ile kimin kullanabileceği yönetilir. SQL servis hesabı ve SA şifreleri (Faz 4) için survey `password` alanları kullanılacak.

Collection'ların proje sync'te inmesi için organizasyona bir **Ansible Galaxy / Automation Hub credential** tanımlı olmalıdır (Access Management → Organizations → Galaxy Credentials).

## 4. Project ve Inventory

- **Project:** bu Git repository'si. Source Control Branch = `main` (onaylanmış fazlar).
- **Inventory:** domain başına iki inventory (`nonprod`, `prod`). Source = *Sourced from a Project*, dosya = `inventories/<domain>/<nonprod|prod>/hosts.yml`. Yeni domain: `inventories/_template/` kopyalanır. Yanındaki `group_vars/sql_targets.yml` otomatik yüklenir.
- `playbooks/group_vars/all/sql_version_matrix.yml` playbook'un yanında olduğu için her job'da otomatik yüklenir.

## 5. Job Template'ler

| Ad | Playbook | Survey | Limit |
|---|---|---|---|
| SQL - 00 Connectivity Check | `playbooks/00_connectivity_check.yml` | `aap/surveys/00_connectivity_check.json` | *Prompt on launch* |
| SQL - 01 Precheck | `playbooks/01_precheck.yml` | `aap/surveys/01_precheck.json` | *Prompt on launch* |
| SQL - 02 Media | `playbooks/02_media.yml` | `aap/surveys/02_media.json` | *Prompt on launch* |
| SQL - 03 Install | `playbooks/03_install.yml` | `aap/surveys/03_install.json` | *Prompt on launch* |

Ortak ayarlar: Execution Environment = §1, Credential = Machine (§3), Verbosity = 0 (Normal).
"SQL - 02 Media" ve "SQL - 03 Install" ayrıca **SQL Media Share** credential'ını (§7) ister. 03 Install survey'inde sa şifresi `password` tipinde bir alandır (AAP şifreli saklar, job çıktısında `$encrypted$`).

Survey'i API ile yüklemek için (AAP 2.5+ gateway yolu):

```bash
curl -X POST -H "Authorization: Bearer $TOKEN" -H "Content-Type: application/json" \
  -d @aap/surveys/01_precheck.json \
  https://<aap>/api/controller/v2/job_templates/<id>/survey_spec/
```

Survey'deki **SQL Server sürümü** alanı zorunludur ve default değeri yoktur. Operatör her çalıştırmada sürümü bilinçli olarak seçer.

`sql_precheck_fail_on_warning` bilinçli olarak survey'de **yok**. Survey değişkenleri en yüksek önceliğe sahiptir; bu ayar survey'de olsaydı PROD'daki katı politika launch anında kapatılabilirdi.

## 6. Job artifact

Her iki playbook da sonunda `set_stats` ile `sql_execution_id` ve host bazlı özet yayınlar. Bir AAP workflow'unda sonraki node bu değişkenleri doğrudan okuyabilir (ör. precheck PASSED olmayan hostu install node'una göndermemek için).

## 7. Medya paylaşımı credential'ı (Faz 3, karar D-1)

Hedef sunucu, WinRM oturumu içinden medya paylaşımına kendi kimliğiyle erişemez (Kerberos double-hop).
Kerberos delegasyonu açmak yerine **ayrı, salt-okuma bir medya hesabı** kullanılır:

1. Dosya sunucusunda hesap: medya paylaşımında yalnızca **Read** (Share + NTFS). Başka yetkisi olmamalı.
2. **Credential Types → Create**: `aap/credential_types/sql_media_share.yml` içindeki `inputs` ve `injectors`.
3. Bu tipte bir credential oluşturun (`DOMAIN\kullanici` + şifre) ve "SQL - 02 Media" job template'ine Machine credential'ın yanına ekleyin.

Credential `sql_media_share_username` / `sql_media_share_password` değişkenlerini enjekte eder. Rol şifreyi
`win_powershell` `sensitive_parameters` ile PSCredential olarak geçirir. Şifre job çıktısına yazılmaz, hedefte
kalıcı bir bağlantı (`net use /persistent`) oluşturulmaz. Paylaşım yalnızca script çalıştığı sürece bağlı kalır.

Ortam inventory'sinde (`group_vars/sql_targets.yml`):

```yaml
sql_media_share: '\\fileserver.corp.example.com\SQLMedia$'
sql_media_iso:
  "2022": { file: "SQLServer2022-x64-ENU-Ent.iso", sha256: "<64 hex>" }
sql_media_require_checksum: true   # UAT/PROD
```

Paylaşım yerleşimi:

```
\\fileserver\SQLMedia$\
  SQLServer2019-...iso  SQLServer2022-...iso  SQLServer2025-...iso
  Updates\2019\SQLServer2019-KB5132745-x64.exe
  Updates\2022\SQLServer2022-KB5125472-x64.exe
  Updates\2025\SQLServer2025-KB5129223-x64.exe
```

CU seçimi survey'deki **SQL Server güncellemesi** alanından yapılır (`latest`, `RTM` veya `<sürüm>-CU<n>`).
Yeni CU geldiğinde `playbooks/group_vars/all/sql_update_catalog.yml` ve `aap/surveys/02_media.json`
birlikte güncellenir (mock testleri ikisinin uyumunu kontrol eder) ve survey AAP'e yeniden yüklenir.

Job artifact: `sql_media_summary` (host başına `iso_local_path`, `update_local_dir`, seçilen CU). Faz 4 install bunu kullanır.
